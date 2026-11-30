import Foundation
import SwiftOpenUI

// MARK: - Channel

@MainActor
struct ChannelView: View {
    /// What the opener knew, drawn in the first frame while the channel loads.
    let seed: ChannelSeed
    let tab: TabContext
    @Environment(AppModel.self) private var app
    @State private var phase: PagePhase<ChannelSeed, Loaded>
    @State private var feed: FeedModel?
    @State private var caps = ResultCapabilities()
    /// What the feed shows. Changes only once the plugin has delivered it.
    @State private var selection = ChannelFeedSelection()
    /// A type or sort the feed is loading; the controls are pending meanwhile.
    @State private var pending: ChannelFeedSelection?
    /// Identifies the latest type/sort request; an older one finishing never settles the controls.
    @State private var requestToken = 0
    @State private var expanded = false

    struct Loaded { let runtime: PluginRuntime; let info: ChannelInfo }

    init(seed: ChannelSeed, tab: TabContext) {
        self.seed = seed
        self.tab = tab
        _phase = State(wrappedValue: .seeded(seed))
    }

    private var url: String { seed.url }

    var body: some View {
        Group {
            switch phase {
            case .seeded(let seed): SeededLoadingPage(seed: seed).navigationTitle(seed.name ?? "Channel")
            case .failed(_, let m): LoadingErrorView(message: m) { Task { await load() } }
            case .loaded(let loaded): content(loaded.runtime, loaded.info)
            }
        }
        .detailNavigationStyle()
        .browserTaskOnceVisible(id: url) { await load() }
    }

    @ViewBuilder
    private func content(_ rt: PluginRuntime, _ info: ChannelInfo) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header(rt, info)
                let pickerTypes = ChannelFeedPlan.pickerTypes(advertised: caps.types)
                if pickerTypes.count > 2 || !caps.sorts.isEmpty {
                    HStack {
                        if pickerTypes.count > 2 {
                            Picker("Type", selection: Binding(
                                get: { selection.type },
                                set: { type in
                                    var next = selection
                                    next.type = type
                                    guard next != selection else { return }
                                    Task { await apply(next, rt, info) }
                                }
                            )) {
                                ForEach(pickerTypes, id: \.self) { Text(Self.label(for: $0)).tag($0) }
                            }
                            .pickerStyle(.menu)
                            .disabled(pending != nil)
                        }
                        Spacer()
                        if pending != nil { ProgressView() }
                        if !caps.sorts.isEmpty {
                            Menu {
                                ForEach(caps.sorts, id: \.self) { s in
                                    Button {
                                        var next = selection
                                        next.order = s
                                        guard next != selection else { return }
                                        Task { await apply(next, rt, info) }
                                    } label: {
                                        if s == selection.order {
                                            Label(Self.label(for: s), systemImage: "checkmark")
                                        } else {
                                            Text(Self.label(for: s))
                                        }
                                    }
                                }
                            } label: { Label(selection.order.map(Self.label(for:)) ?? "Sort", systemImage: "arrow.up.arrow.down") }
                            .disabled(pending != nil)
                        }
                    }
                }

                if let feed {
                    FeedGrid(feed: feed, tab: tab)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle(info.name)
    }

    private func header(_ rt: PluginRuntime, _ info: ChannelInfo) -> some View {
        let channelURL = info.url.isEmpty ? url : info.url
        return VStack(alignment: .leading, spacing: 10) {
            if let b = info.banner, let u = URL(string: b) {
                RemoteImage(url: u, contentMode: .fill).frame(height: 100).frame(maxWidth: .infinity).clipped()
            }
            HStack(spacing: 12) {
                RemoteImage(url: info.thumbnail.flatMap(URL.init(string:)), contentMode: .fill).frame(width: 64, height: 64).clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.name).font(.title3.bold())
                    if let s = info.subscribers, s > 0 { Text("\(Fmt.count(s)) subscribers").font(.caption).foregroundStyle(.secondary) }
                    Text(rt.config.name).font(.caption2).foregroundStyle(.tertiary)
                }
                Spacer()
                Button {
                    if app.library.isSubscribed(channelURL) { app.library.unsubscribe(channelURL) }
                    else {
                        var i = info; i.url = channelURL
                        app.library.subscribe(channel: i, pluginId: rt.id)
                    }
                } label: {
                    Text(app.library.isSubscribed(channelURL) ? "Subscribed" : "Subscribe")
                }
                .buttonStyle(.borderedProminent)
                .tint(app.library.isSubscribed(channelURL) ? .gray : .accentColor)
                if app.library.isSubscribed(channelURL) {
                    NewVideoNotificationButton(channelURL: channelURL)
                }
            }
            .padding(.horizontal)
            if let d = info.description, !d.isEmpty {
                Text(d).font(.footnote).lineLimit(expanded ? nil : 3).padding(.horizontal)
                    .onTapGesture { expanded.toggle() }
            }
            if !info.links.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(info.links.sorted(by: { $0.key < $1.key }), id: \.key) { name, link in
                            ExternalURLLink(destination: link) { Text(name) }.font(.caption).buttonStyle(.bordered)
                        }
                    }.padding(.horizontal)
                }
            }
        }
    }

    private func load() async {
        phase = .seeded(seed)
        do {
            let (rt, info) = try await app.platform.channel(url: url)
            var capsFailure: SourceFailure?
            do { caps = try await app.platform.channelCapabilities(rt) }
            catch {
                caps = ResultCapabilities()
                capsFailure = capabilitiesFailure(rt, error)
            }
            selection = ChannelFeedSelection()
            phase = .loaded(Loaded(runtime: rt, info: info))
            await apply(selection, rt, info)
            // Without capabilities the feed is the plugin's default and the type and
            // sort controls are missing; say so, and offer to ask again.
            if let capsFailure, let feed {
                feed.record(capsFailure) { await retryCapabilities(rt, info) }
            }
        } catch { if let message = ReportableError.message(for: error) { phase = .failed(seed, message) } }
    }

    private func capabilitiesFailure(_ rt: PluginRuntime, _ error: Error) -> SourceFailure? {
        ReportableError.message(for: error).map {
            .record(pluginID: rt.id, sourceKey: "\(rt.id)|capabilities", label: rt.config.name,
                    message: $0, stage: .capabilities)
        }
    }

    private func retryCapabilities(_ rt: PluginRuntime, _ info: ChannelInfo) async -> SourceFailure? {
        do {
            caps = try await app.platform.channelCapabilities(rt)
        } catch {
            return capabilitiesFailure(rt, error)
        }
        // The default feed may now be several types merged.
        await apply(ChannelFeedSelection(), rt, info)
        return nil
    }

    /// Loads `next`; the controls show it only once it has loaded. On failure they
    /// keep the previous choice, whose items stay on screen under the failure, and
    /// that failure's Retry comes back here, so a retried change is applied (or
    /// not) the same way. Only the latest request settles `pending`.
    private func apply(_ next: ChannelFeedSelection, _ rt: PluginRuntime, _ info: ChannelInfo) async {
        requestToken &+= 1
        let token = requestToken
        pending = next
        let outcome = await reloadFeed(rt, info, next)
        guard token == requestToken else { return }
        if outcome == .refreshed { selection = next }
        pending = nil
    }

    @discardableResult
    private func reloadFeed(_ rt: PluginRuntime, _ info: ChannelInfo, _ choice: ChannelFeedSelection) async -> FeedReloadOutcome {
        let f = feed ?? app.makeFeed()
        feed = f
        let channelURL = info.url.isEmpty ? url : info.url
        let types = ChannelFeedPlan.types(advertised: caps.types, selection: choice.type)
        let sources = types.map { type in
            app.platform.channelSource(
                runtime: rt, url: channelURL, type: type, order: choice.order,
                label: types.count > 1 ? "\(rt.config.name) (\(Self.label(for: type ?? ChannelFeedPlan.all)))" : nil
            )
        }
        return await f.reload(sources: sources, order: ChannelFeedPlan.feedOrder(sourceCount: sources.count, sort: choice.order),
                              retryAll: { await apply(choice, rt, info) })
    }

    static func label(for token: String) -> String {
        switch token {
        case ChannelFeedPlan.all: return "All"
        case "VIDEOS": return "Videos"
        case "STREAMS": return "Streams"
        case "LIVE": return "Live"
        case "POSTS": return "Posts"
        case "MIXED": return "All"
        case "SHORTS": return "Shorts"
        case "SUBSCRIPTIONS": return "Subscriptions"
        case "CHRONOLOGICAL": return "Newest first"
        default:
            let cleaned = token.replacingOccurrences(of: "^", with: "").replacingOccurrences(of: "_", with: " ")
            return cleaned.prefix(1).uppercased() + cleaned.dropFirst().lowercased()
        }
    }
}

/// The type and sort a channel feed shows.
struct ChannelFeedSelection: Equatable {
    var type = ChannelFeedPlan.all
    var order: String?
}

/// Which content types make up a channel's feed.
enum ChannelFeedPlan {
    /// The picker's "All": the channel's main feed.
    static let all = ""

    /// Types to load for `selection`; nil asks the plugin for its default feed.
    /// "All" uses the plugin's mixed feed when it has one. Otherwise it merges the
    /// types a channel's main feed is expected to hold, videos and streams (live
    /// only when there are no streams), and falls back to the first advertised
    /// type when the plugin offers none of those (posts or shorts only).
    static func types(advertised: [String], selection: String) -> [String?] {
        if selection != all { return [selection == "MIXED" ? nil : selection] }
        if advertised.isEmpty || advertised.contains("MIXED") { return [nil] }
        var main = advertised.filter { $0 == "VIDEOS" || $0 == "STREAMS" }
        if !advertised.contains("STREAMS"), advertised.contains("LIVE") { main.append("LIVE") }
        return main.isEmpty ? [advertised[0]] : main
    }

    /// Picker entries: "All" first, then each advertised type to narrow to.
    static func pickerTypes(advertised: [String]) -> [String] {
        [all] + advertised.filter { $0 != "MIXED" }
    }

    /// Several types merge into one newest-first timeline unless the user picked a
    /// sort other than chronological, which only the plugin can apply.
    static func feedOrder(sourceCount: Int, sort: String?) -> FeedOrder {
        sourceCount > 1 && (sort == nil || sort == "CHRONOLOGICAL") ? .newestFirst : .interleaved
    }
}

// MARK: - Remote playlist

@MainActor
struct PlaylistView: View {
    /// What the opener knew, drawn in the first frame while the playlist loads.
    let seed: PlaylistSeed
    let tab: TabContext
    @Environment(AppModel.self) private var app
    @State private var phase: PagePhase<PlaylistSeed, Loaded>
    @State private var saving = false
    @State private var saveNote: String?

    struct Loaded { let header: ContentItem; let feed: FeedModel }

    init(seed: PlaylistSeed, tab: TabContext) {
        self.seed = seed
        self.tab = tab
        _phase = State(wrappedValue: .seeded(seed))
    }

    var body: some View {
        Group {
            switch phase {
            case .seeded(let seed): SeededLoadingPage(seed: seed)
            case .failed(_, let message): LoadingErrorView(message: message) { Task { await load() } }
            case .loaded(let loaded): content(loaded.header, loaded.feed)
            }
        }
        .navigationTitle(phase.loaded?.header.name ?? seed.name ?? "Playlist")
        .detailNavigationStyle()
        .browserTaskOnceVisible(id: seed.url) { await load() }
    }

    private func content(_ header: ContentItem, _ feed: FeedModel) -> some View {
        FeedList(feed: feed, tab: tab, leadingIsEmpty: false) {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(header.name).font(.title3.bold())
                    if let a = header.author { Text(a.name).font(.subheadline).foregroundStyle(.secondary) }
                    if let n = header.videoCount, n >= 0 { Text("\(n) videos").font(.caption).foregroundStyle(.secondary) }
                    PendingButton { await save(feed, header) } label: {
                        Label(saving ? "Saving…" : "Save to library", systemImage: "square.and.arrow.down")
                    }.buttonStyle(.bordered)
                    if let saveNote { Text(saveNote).font(.caption).foregroundStyle(.secondary) }
                }
            }.hiddenListRowSeparator()
        }
    }

    private func load() async {
        phase = .seeded(seed)
        do {
            let (rt, payload, pager) = try await app.platform.playlist(url: seed.url)
            let f = app.makeFeed()
            phase = .loaded(Loaded(header: payload.header, feed: f))
            await f.reload(sources: [FeedSource(runtime: rt, label: rt.config.name) { pager }])
        } catch { if let message = ReportableError.message(for: error) { phase = .failed(seed, message) } }
    }

    /// Saves the whole playlist. If part of it failed to load, nothing is saved:
    /// the failure is listed above with a retry, and saving can be tried again.
    private func save(_ feed: FeedModel, _ header: ContentItem) async {
        saving = true
        defer { saving = false }
        let loaded = await feed.loadAll(maxRounds: 25)
        guard loaded.failures.isEmpty else {
            saveNote = "Not saved: part of this playlist failed to load. Retry it above, then save again."
            return
        }
        let videos = loaded.items.filter { $0.kind == .video || $0.kind == .nested }.map { SavedVideo($0) }
        app.library.createPlaylist(name: header.name, videos: videos)
        saveNote = loaded.isComplete ? "Saved \(videos.count) videos." : "Saved the first \(videos.count) videos; the playlist is longer than can be saved at once."
    }
}

/// What a seed shows before its page has loaded.
protocol PageSeedPreview {
    var previewTitle: String? { get }
    var previewImage: URL? { get }
    var previewSubtitle: String? { get }
    /// A round image (a channel's avatar) rather than a wide thumbnail.
    var previewIsAvatar: Bool { get }
}

extension ChannelSeed: PageSeedPreview {
    var previewTitle: String? { name }
    var previewImage: URL? { thumbnail.flatMap(URL.init(string:)) }
    var previewSubtitle: String? { subscribers.flatMap { $0 > 0 ? "\(Fmt.count($0)) subscribers" : nil } }
    var previewIsAvatar: Bool { true }
}

extension PlaylistSeed: PageSeedPreview {
    var previewTitle: String? { name }
    var previewImage: URL? { thumbnail.flatMap(URL.init(string:)) }
    var previewSubtitle: String? {
        let count = videoCount.flatMap { $0 >= 0 ? "\($0) videos" : nil }
        let parts = [author, count].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    var previewIsAvatar: Bool { false }
}

/// A page whose content is still loading: what the opener already knew (its
/// image and title) and placeholders for the rest, so the page appears at
/// once instead of a spinner on an empty screen.
@MainActor
struct SeededLoadingPage<Seed: PageSeedPreview>: View {
    let seed: Seed

    var body: some View {
        let avatar = seed.previewIsAvatar
        List {
            HStack(alignment: .center, spacing: 12) {
                Group {
                    if let image = seed.previewImage {
                        RemoteImage(url: image, contentMode: .fill)
                    } else {
                        LoadingPlaceholder(height: avatar ? 64 : 72)
                    }
                }
                .frame(width: avatar ? 64 : 128, height: avatar ? 64 : 72)
                .clipShape(RoundedRectangle(cornerRadius: avatar ? 32 : 8))
                VStack(alignment: .leading, spacing: 6) {
                    if let name = seed.previewTitle {
                        Text(name).font(.title3.bold()).lineLimit(2)
                    } else {
                        LoadingPlaceholder(width: 180, height: 20)
                    }
                    if let subtitle = seed.previewSubtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    } else {
                        LoadingPlaceholder(width: 120, height: 14)
                    }
                }
            }
            .hiddenListRowSeparator()
            FeedPlaceholderRows()
        }
        .listStyle(.plain)
        .accessibilityLabel(seed.previewTitle.map { "Loading \($0)" } ?? "Loading")
    }
}

/// Rows standing in for a feed's first page while it loads.
@MainActor
struct FeedPlaceholderRows: View {
    var count = 6

    var body: some View {
        ForEach(0..<count, id: \.self) { _ in
            HStack(spacing: 12) {
                LoadingPlaceholder(width: 120, height: 68, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 6) {
                    LoadingPlaceholder(height: 14)
                    LoadingPlaceholder(width: 140, height: 12)
                }
            }
            .hiddenListRowSeparator()
        }
    }
}
