import ATAppSync
import Foundation
import os

/// Routes URLs and feed requests to the right plugin runtimes.
@MainActor
final class PlatformService {
    private struct CachedDetails: Codable {
        let payload: Data
        let runtimeFingerprint: String
    }

    let plugins: PluginManager
    private var capabilityCache: [String: ResultCapabilities] = [:]
    private var routeCache: [String: String] = [:]
    private var detailsCache: [String: CachedDetails]
    private var detailsCacheWasUsed = false
    /// The stored cache couldn't be read (before the first unlock): this
    /// process never saves over it.
    private var detailsCacheUnreadable = false
    private var detailsCacheSaveTask: Task<Void, Never>?
    private let storage: Storage
    private let detailsCacheStorageName: String
    private static let detailsCacheLimit = 20
    private static let maximumCachedDetailBytes = 2 * 1_024 * 1_024

    init(plugins: PluginManager, storage: Storage, detailsCacheStorageName: String = "details_cache") {
        self.plugins = plugins
        self.storage = storage
        self.detailsCacheStorageName = detailsCacheStorageName
        detailsCache = [:]
        // This cache can contain large plugin responses. Loading and decoding it
        // synchronously delayed iOS's first frame by several seconds.
        Task { [weak self] in
            let read = await storage.read([String: CachedDetails].self, name: detailsCacheStorageName)
            guard let self else { return }
            let loaded: [String: CachedDetails]
            switch read {
            case .value(let stored): loaded = stored
            case .missing: loaded = [:]
            case .unavailable:
                self.detailsCacheUnreadable = true
                return
            }
            guard !self.detailsCacheWasUsed else { return }
            let trimmed = Self.trimmedDetailsCache(loaded)
            self.detailsCache = trimmed
            if trimmed.count != loaded.count || trimmed.values.reduce(0, { $0 + $1.payload.count }) != loaded.values.reduce(0, { $0 + $1.payload.count }) {
                self.scheduleDetailsCacheSave()
            }
        }
    }

    // MARK: errors

    /// Records login / captcha demands so the UI can offer the right flow. Returns a message for display.
    func surface(_ reportable: ReportableError, pluginID: String) -> String {
        let error = reportable.error
        if let e = error as? PluginError {
            switch e {
            case .captchaRequired(let url, let body):
                plugins.pendingCaptcha = PluginManager.CaptchaRequest(pluginID: pluginID, url: url, body: body)
            case .loginRequired:
                plugins.pendingLogin = pluginID
            default: break
            }
        }
        return error.localizedDescription
    }

    /// Runs `op`; if the plugin asks to be reloaded, restarts it (exposing `__reloadData`) and tries once more.
    /// A call whose session another call's reload ended (it reports a cancellation although
    /// its own task wasn't cancelled) is tried once more too, in the restarted session.
    func withReload<T>(_ rt: PluginRuntime, _ op: () async throws -> T) async throws -> T {
        do { return try await op() }
        catch let PluginError.reloadRequired(_, data) {
            await rt.reload(reloadData: data)
            return try await op()
        } catch is CancellationError where !Task.isCancelled {
            Logger.plugin.notice("call_session_ended_retry plugin=\(rt.id, privacy: .public)")
            return try await op()
        }
    }

    /// Tells the user about `error` unless it is a cancellation (see `surface`).
    private func note(_ error: any Error, pluginID: String) {
        if let reportable = ReportableError(error) { _ = surface(reportable, pluginID: pluginID) }
    }

    // MARK: URL routing

    private func route(url: String, check: String, requires: [String] = []) async -> PluginRuntime? {
        let key = check + "|" + url
        if let id = routeCache[key], let rt = await plugins.runtime(for: id), plugins.plugin(id)?.enabled == true { return rt }
        for p in plugins.enabledPlugins {
            guard let rt = await plugins.runtime(for: p.id) else { continue }
            if (try? await rt.enable()) == nil { continue }
            if !requires.allSatisfy({ rt.has($0) }) { continue }
            if let yes = try? await rt.call(check, [url], as: Bool.self), yes {
                routeCache[key] = p.id
                return rt
            }
        }
        return nil
    }

    func details(url: String) async throws -> (PluginRuntime, ContentDetails) {
        Logger.routing.info("content_details host=\(LogRedaction.redact(URL(string: url)?.host ?? "unknown"), privacy: .public)")
        let started = ContinuousClock.now
        guard let rt = await route(url: url, check: "isContentDetailsUrl") else { throw PluginError.notInstalled }
        let routed = ContinuousClock.now
        do {
            let data = try await withReload(rt) { try await rt.callRaw("getContentDetails", [url], kind: "details") }
            Logger.routing.notice("details_timing plugin=\(rt.id, privacy: .public) route_ms=\(Self.milliseconds(started.duration(to: routed))) details_ms=\(Self.milliseconds(routed.duration(to: .now)))")
            detailsCacheWasUsed = true
            if data.count <= Self.maximumCachedDetailBytes {
                detailsCache[url] = CachedDetails(payload: data.data, runtimeFingerprint: rt.detailsCacheFingerprint)
            }
            detailsCache = Self.trimmedDetailsCache(detailsCache)
            scheduleDetailsCacheSave()
            return (rt, try await PluginRuntime.decodeOffMain(ContentDetails.self, from: data))
        } catch { note(error, pluginID: rt.id); throw error }
    }

    private static func milliseconds(_ duration: Duration) -> Int64 {
        duration.components.seconds * 1_000 + duration.components.attoseconds / 1_000_000_000_000_000
    }

    private static func trimmedDetailsCache(_ cache: [String: CachedDetails]) -> [String: CachedDetails] {
        let eligible = cache.filter { $0.value.payload.count <= maximumCachedDetailBytes }
        guard eligible.count > detailsCacheLimit else { return eligible }
        return Dictionary(uniqueKeysWithValues: eligible.suffix(detailsCacheLimit))
    }

    /// Coalesce bursts of detail requests into one bounded background write.
    /// Previously every request rewrote and checkpointed the entire cache.
    private func scheduleDetailsCacheSave() {
        guard !detailsCacheUnreadable else { return }
        detailsCacheSaveTask?.cancel()
        let cacheSnapshot = detailsCache
        detailsCacheSaveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, !self.detailsCacheUnreadable else { return }
            await Task.detached(priority: .utility) {
                self.storage.save(cacheSnapshot, name: self.detailsCacheStorageName)
            }.value
        }
    }

    /// Returns display/playback data from the last successful fetch. Runtime-bound
    /// handles are cleared because they belong to the JavaScript context that created them.
    func cachedDetails(url: String) async -> (PluginRuntime, ContentDetails)? {
        guard let entry = detailsCache[url],
              let rt = await route(url: url, check: "isContentDetailsUrl") else { return nil }
        guard entry.runtimeFingerprint == rt.detailsCacheFingerprint else {
            detailsCache.removeValue(forKey: url)
            scheduleDetailsCacheSave()
            return nil
        }
        guard var details = try? await PluginRuntime.decodeOffMain(ContentDetails.self, from: PluginResult(data: entry.payload, context: rt.outputContext)) else { return nil }
        if case .video(var video) = details {
            video.handle = 0
            video.hasComments = false
            video.hasTracker = false
            video.hasRecommendations = false
            details = .video(video)
        }
        return (rt, details)
    }

    func channel(url: String) async throws -> (PluginRuntime, ChannelInfo) {
        Logger.routing.info("channel host=\(LogRedaction.redact(URL(string: url)?.host ?? "unknown"), privacy: .public)")
        guard let rt = await route(url: url, check: "isChannelUrl") else { throw PluginError.notInstalled }
        do {
            let info = try await withReload(rt) { try await rt.call("getChannel", [url], as: ChannelInfo.self) }
            return (rt, info)
        } catch { note(error, pluginID: rt.id); throw error }
    }

    func playlist(url: String) async throws -> (PluginRuntime, PlaylistDetailsPayload, PluginPager<ContentItem>) {
        Logger.routing.info("playlist host=\(LogRedaction.redact(URL(string: url)?.host ?? "unknown"), privacy: .public)")
        guard let rt = await route(url: url, check: "isPlaylistUrl", requires: ["getPlaylist", "isPlaylistUrl"]) else { throw PluginError.notInstalled }
        do {
            let data = try await withReload(rt) { try await rt.callRaw("getPlaylist", [url], kind: "playlist") }
            let payload = try await PluginRuntime.decodeOffMain(PlaylistDetailsPayload.self, from: data)
            return (rt, payload, PluginPager(runtime: rt, payload: payload.contents))
        } catch { note(error, pluginID: rt.id); throw error }
    }

    /// Resolves intent only at the manual URL-entry boundary. Navigation from
    /// content UI passes an explicit Route and never calls this method.
    func recognizedRoutes(for url: String) async -> [Route] {
        var matches: [Route] = []
        if await route(url: url, check: "isContentDetailsUrl") != nil { matches.append(.content(ContentSeed(url: url))) }
        if await route(url: url, check: "isChannelUrl") != nil { matches.append(.channel(ChannelSeed(url: url))) }
        if await route(url: url, check: "isPlaylistUrl", requires: ["getPlaylist", "isPlaylistUrl"]) != nil {
            matches.append(.playlist(PlaylistSeed(url: url)))
        }
        return matches
    }

    // MARK: capabilities

    /// A plugin's capabilities. A plugin without the method has none; one whose
    /// method throws reports that (and nothing is cached, so the next call asks again).
    private func capabilities(_ rt: PluginRuntime, method: String) async throws -> ResultCapabilities {
        let key = rt.id + "|" + method
        if let c = capabilityCache[key] { return c }
        try await rt.enable()
        var caps = ResultCapabilities()
        if rt.has(method) {
            do { caps = try await rt.call(method, [], as: ResultCapabilities.self) }
            catch { note(error, pluginID: rt.id); throw error }
        }
        capabilityCache[key] = caps
        return caps
    }
    func channelCapabilities(_ rt: PluginRuntime) async throws -> ResultCapabilities { try await capabilities(rt, method: "getChannelCapabilities") }
    func searchCapabilities(_ rt: PluginRuntime) async throws -> ResultCapabilities { try await capabilities(rt, method: "getSearchCapabilities") }

    // MARK: feeds

    func homeSources() async -> [FeedSource] {
        var result: [FeedSource] = []
        for p in plugins.enabledPlugins where p.config.enableInHome {
            guard let rt = await plugins.runtime(for: p.id) else { continue }
            result.append(FeedSource(runtime: rt, label: p.config.name) { [self] in
                try await withReload(rt) { try await rt.pager("getHome", [], as: ContentItem.self) }
            })
        }
        return result
    }

    func searchSources(query: String, type: String?, order: String?) async -> [FeedSource] {
        // Plugins echo the query into their own logs and errors later on.
        LogRedaction.remember([query])
        var result: [FeedSource] = []
        for p in plugins.enabledPlugins where p.config.enableInSearch {
            guard let rt = await plugins.runtime(for: p.id) else { continue }
            result.append(FeedSource(runtime: rt, label: p.config.name, sensitiveTerms: [query]) { [self] in
                try await withReload(rt) {
                    try await rt.pager("search", [query, type ?? NSNull(), order ?? NSNull(), NSNull()], as: ContentItem.self)
                }
            })
        }
        return result
    }

    /// One content type of a channel. `label` names it in failure rows when a
    /// channel feed merges several types from the same plugin.
    func channelSource(runtime rt: PluginRuntime, url: String, type: String?, order: String?,
                       filters: [String: [String]]? = nil, label: String? = nil) -> FeedSource {
        FeedSource(runtime: rt, label: label ?? rt.config.name, key: "\(rt.id)|\(type ?? "default")") { [self] in
            try await withReload(rt) {
                try await rt.pager("getChannelContents", [url, type ?? NSNull(), order ?? NSNull(), filters ?? NSNull()], as: ContentItem.self)
            }
        }
    }

    /// Related content: the details object's own recommendations, falling back to
    /// the source-level call. Throws when the call that decides the result fails.
    func recommendations(runtime rt: PluginRuntime, details: VideoDetails) async throws -> PluginPager<ContentItem>? {
        let hasSourceCall = rt.has("getContentRecommendations")
        if details.hasRecommendations {
            do {
                return try await rt.handlePager(details.handle, "getContentRecommendations", [], as: ContentItem.self)
            } catch where hasSourceCall {
                Logger.plugin.notice("recommendations_fallback plugin=\(rt.id, privacy: .public) error=\(LogRedaction.redact(error.localizedDescription), privacy: .public)")
            }
        }
        guard hasSourceCall else { return nil }
        do {
            return try await rt.pager("getContentRecommendations", [details.item.url, NSNull()], as: ContentItem.self)
        } catch { note(error, pluginID: rt.id); throw error }
    }

    func comments(runtime rt: PluginRuntime, details: VideoDetails) async throws -> PluginPager<PluginComment>? {
        if details.hasComments { return try await rt.handlePager(details.handle, "getComments", [], as: PluginComment.self) }
        if rt.has("getComments") { return try await rt.pager("getComments", [details.item.url], as: PluginComment.self) }
        return nil
    }

    struct ChannelSearch {
        var channels: [(PluginRuntime, ContentItem)] = []
        var failures: [SourceFailure] = []
    }

    /// Channel search across sources. A source that fails is reported, never
    /// skipped silently; `pluginID` limits the search to one source (retry).
    func searchChannels(query: String, pluginID: String? = nil) async -> ChannelSearch {
        var out = ChannelSearch()
        for p in plugins.enabledPlugins where p.config.enableInSearch && (pluginID == nil || p.id == pluginID) {
            guard let rt = await plugins.runtime(for: p.id) else { continue }
            do {
                try await rt.enable()
                guard rt.has("searchChannels") else { continue }
                let pager = try await withReload(rt) { try await rt.pager("searchChannels", [query], as: ContentItem.self) }
                // The API method supplies the semantic type even when an older
                // plugin omits PlatformChannel's contentType discriminator.
                // Preserve that explicit intent all the way into tab routing.
                out.channels.append(contentsOf: pager.initial.map { item in
                    var channel = item
                    channel.contentType = 60
                    return (rt, channel)
                })
            } catch {
                guard let reportable = ReportableError(error) else { continue }
                out.failures.append(.record(pluginID: p.id, label: p.config.name,
                                            message: surface(reportable, pluginID: p.id), stage: .channels,
                                            sensitiveTerms: [query]))
            }
        }
        return out
    }

    struct SuggestionSearch {
        var values: [String] = []
        var failures: [SourceFailure] = []
    }

    func searchSuggestions(query: String) async -> SuggestionSearch {
        var out = SuggestionSearch()
        var seen = Set<String>()
        for plugin in plugins.enabledPlugins where plugin.config.enableInSearch {
            guard !Task.isCancelled else { return SuggestionSearch() }
            guard let runtime = await plugins.runtime(for: plugin.id) else { continue }
            let values: [String]
            do {
                try await runtime.enable()
                guard runtime.has("searchSuggestions") else { continue }
                values = try await runtime.call("searchSuggestions", [query], as: [PluginLine].self).map(\.text)
            } catch {
                guard let reportable = ReportableError(error) else { return SuggestionSearch() }
                out.failures.append(.record(pluginID: plugin.id, label: plugin.config.name,
                                            message: surface(reportable, pluginID: plugin.id), stage: .suggestions,
                                            sensitiveTerms: [query]))
                continue
            }
            guard !Task.isCancelled else { return SuggestionSearch() }
            for value in values {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let key = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                if seen.insert(key).inserted { out.values.append(trimmed) }
                if out.values.count == 10 { return out }
            }
        }
        return out
    }
}

// MARK: - Navigation

enum Route: Hashable {
    case home
    case subscriptions
    case manageSubscriptions
    case search
    case library
    case sources
    // Pages that load from a plugin carry what the opener already knows
    // (RouteSeeds.swift), which the page draws in its first frame.
    case content(ContentSeed)
    case channel(ChannelSeed)
    case playlist(PlaylistSeed)
    case plugin(String)
    case settings
    case syncSettings
    case parentalControls
    case discoverSources
    /// An atproto sign-in page, shown while that authorization is pending.
    case oauthAuthorization(UUID)
}

extension Route {
    /// The symbol for what a tab shows, beside its title in the tab overview;
    /// the sections use the same symbols as the new-tab menu.
    static func systemImage(for route: Route?) -> String {
        switch route {
        case .home: "house"
        case .subscriptions, .manageSubscriptions: "rectangle.stack.person.crop"
        case .search: "magnifyingglass"
        case .library: "books.vertical"
        case .sources, .plugin: "puzzlepiece.extension"
        case .settings: "gearshape"
        case .syncSettings: "arrow.triangle.2.circlepath"
        case .parentalControls: "lock.shield"
        case .discoverSources: "sparkle.magnifyingglass"
        case .content: "play.rectangle"
        case .channel: "person.crop.square"
        case .playlist: "list.bullet.rectangle"
        case .oauthAuthorization: "person.badge.key"
        case nil: "plus.square"
        }
    }
}
