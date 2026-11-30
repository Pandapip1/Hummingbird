import Foundation
import Observation
import SwiftOpenUI

/// Builds the subscriptions feed: fetches the first page of each subscribed channel (newest first), respects each
/// plugin's rate limit by falling back to cached results, and merges everything chronologically.
@MainActor
@Observable
final class SubscriptionFeed {
    // Items and failures are fileprivate: `SubscriptionFeedList` below is the
    // only way to show them, and it lists failed channels first.
    fileprivate private(set) var items: [ContentItem] = []
    private(set) var isRefreshing = false
    private(set) var lastRefresh: Date?
    fileprivate private(set) var failures: [SourceFailure] = []
    fileprivate private(set) var retrying: Set<String> = []
    fileprivate var visibleCount = 30

    fileprivate var visibleItems: [ContentItem] { Array(items.prefix(visibleCount)) }
    fileprivate var hasMoreToShow: Bool { visibleCount < items.count }
    fileprivate func showMore() { visibleCount += 30 }

    /// The feed's items as data, always with the channels that failed.
    var content: FeedModel.Content {
        FeedModel.Content(failures: failures, items: items, isComplete: failures.isEmpty)
    }

    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let plugins: PluginManager
    @ObservationIgnored private let platform: PlatformService
    @ObservationIgnored private let preferences: PreferencesDomain
    private static let maxConcurrent = 6

    init(library: LibraryStore, plugins: PluginManager, platform: PlatformService, preferences: PreferencesDomain) {
        self.library = library; self.plugins = plugins; self.platform = platform
        self.preferences = preferences
        // Show cached items immediately on launch.
        items = Self.merge(library.feedCache.values.flatMap { $0 }.map { ContentItem(saved: $0) })
    }

    /// The refresh in progress. It belongs to the feed, not to whoever asked:
    /// a page that goes away, or a pull to refresh that ends, doesn't stop it.
    @ObservationIgnored private var running: Task<Void, Never>?

    /// Refreshes the feed; a call while a refresh runs waits for that one.
    func refresh() async {
        if let running { return await running.value }
        let task = Task { [self] in
            await load()
            running = nil
        }
        running = task
        await task.value
    }

    private func load() async {
        isRefreshing = true
        failures = []
        defer { isRefreshing = false }

        let userLimit = preferences.defaults.integer(forKey: PlaybackPreferenceKey.subscriptionFetchLimit)   // 0 = unlimited
        var jobs: [Subscription] = []
        var cached: [ContentItem] = []

        // Per plugin: oldest-fetched channels first, up to the rate limit; the rest are served from cache.
        for (pluginID, subs) in Dictionary(grouping: library.subscriptions, by: \.pluginId) {
            guard let plugin = plugins.plugin(pluginID), plugin.enabled else { continue }
            let limits = [plugin.config.subscriptionRateLimit, userLimit > 0 ? userLimit : nil].compactMap { $0 }.filter { $0 > 0 }
            let budget = limits.min() ?? Int.max
            let ordered = subs.sorted { ($0.lastFetched ?? .distantPast) < ($1.lastFetched ?? .distantPast) }
            jobs.append(contentsOf: ordered.prefix(budget))
            for s in ordered.dropFirst(budget) { cached.append(contentsOf: (library.feedCache[s.channelURL] ?? []).map { ContentItem(saved: $0) }) }
        }

        var fetched: [ContentItem] = []
        await withTaskGroup(of: (Subscription, SourceAttempt<[ContentItem]>).self) { group in
            var iterator = jobs.makeIterator()
            func addNext() {
                guard let sub = iterator.next() else { return }
                group.addTask { [self] in (sub, await attempt { try await self.fetchChannel(sub) }) }
            }
            for _ in 0..<Self.maxConcurrent { addNext() }
            for await (sub, result) in group {
                switch result {
                case .success(let list):
                    fetched.append(contentsOf: list)
                    let saved = list.prefix(30).map { SavedVideo($0) }
                    library.updateSubscription(sub.channelURL, fetched: Date(), newest: list.compactMap(\.datetime).max(), cache: Array(saved))
                case .failure(let e):
                    failures.append(failure(sub, e))
                    // Fall back to whatever we last saw for this channel.
                    cached.append(contentsOf: (library.feedCache[sub.channelURL] ?? []).map { ContentItem(saved: $0) })
                case .cancelled:
                    cached.append(contentsOf: (library.feedCache[sub.channelURL] ?? []).map { ContentItem(saved: $0) })
                }
                addNext()
            }
        }
        library.persistSubscriptionState()
        items = Self.merge(fetched + cached)
        visibleCount = 30
        lastRefresh = Date()
    }

    private func failure(_ sub: Subscription, _ error: ReportableError) -> SourceFailure {
        .record(pluginID: sub.pluginId, sourceKey: sub.channelURL, label: sub.name,
                message: platform.surface(error, pluginID: sub.pluginId), stage: .firstPage)
    }

    /// Fetches one failed channel again. Its row stays pending until this finishes,
    /// then disappears (the channel's new items merged in) or shows the new error.
    fileprivate func retry(_ failed: SourceFailure) async {
        guard !retrying.contains(failed.id),
              let sub = library.subscriptions.first(where: { $0.channelURL == failed.sourceKey }) else { return }
        retrying.insert(failed.id)
        defer { retrying.remove(failed.id) }
        switch await attempt({ [self] in try await self.fetchChannel(sub) }) {
        case .success(let list):
            library.updateSubscription(sub.channelURL, fetched: Date(), newest: list.compactMap(\.datetime).max(),
                                       cache: Array(list.prefix(30).map { SavedVideo($0) }))
            library.persistSubscriptionState()
            items = Self.merge(list + items)
            failures.removeAll { $0.id == failed.id }
        case .failure(let error):
            let again = failure(sub, error)
            if let i = failures.firstIndex(where: { $0.id == failed.id }) { failures[i] = again }
        case .cancelled:
            break
        }
    }

    /// First page(s) of one channel. A call the plugin's session ended under
    /// it (the plugin restarted for new settings, credentials or policy, or
    /// another call's reload) reports a cancellation although nobody
    /// cancelled it: that one is asked again, of the plugin as it is now.
    func fetchChannel(_ sub: Subscription) async throws -> [ContentItem] {
        do { return try await fetchChannelOnce(sub) }
        catch is CancellationError where !Task.isCancelled {
            return try await fetchChannelOnce(sub)
        }
    }

    /// First page(s) of one channel, newest first. Plugins that cannot mix content types get one call per type.
    private func fetchChannelOnce(_ sub: Subscription) async throws -> [ContentItem] {
        guard let rt = await plugins.runtime(for: sub.pluginId) else { throw PluginError.notInstalled }
        try await rt.enable()
        let caps = try await platform.channelCapabilities(rt)
        let wanted = ["VIDEOS", "STREAMS", "POSTS", "LIVE"]
        let types: [String?]
        if caps.types.isEmpty || caps.types.contains("MIXED") { types = [nil] }
        else if caps.types.contains("SUBSCRIPTIONS") { types = ["SUBSCRIPTIONS"] }
        else { types = caps.types.filter { wanted.contains($0) } }
        if types.isEmpty { return [] }

        var all: [ContentItem] = []
        for t in types {
            let pager = try await platform.withReload(rt) {
                try await rt.pager("getChannelContents", [sub.channelURL, t ?? NSNull(), "CHRONOLOGICAL", NSNull()], as: ContentItem.self)
            }
            all.append(contentsOf: pager.initial)
        }
        return all.filter { [.video, .nested, .post, .article].contains($0.kind) }
    }

    /// Newest first; items with unknown dates sort last. Near-duplicates (same title around the same time, e.g. the
    /// same upload mirrored by two plugins) are collapsed to the first one seen.
    nonisolated static func merge(_ items: [ContentItem]) -> [ContentItem] {
        var byName: [String: [ContentItem]] = [:]
        var order: [ContentItem] = []
        for item in items {
            let key = item.name.lowercased()
            if let dates = byName[key], let d = item.datetime {
                let ageDays = abs(Date().timeIntervalSince1970 - Double(d)) / 86_400
                let window = max(2.0, ageDays / 1.5)
                let isDup = dates.contains { other in
                    guard let od = other.datetime else { return false }
                    return abs(Double(od - d)) / 86_400 < window && other.id != item.id
                }
                if isDup { continue }
            }
            byName[key, default: []].append(item)
            order.append(item)
        }
        var seen = Set<String>()
        return order.filter { seen.insert($0.id).inserted }.sorted { ($0.datetime ?? Int.min) > ($1.datetime ?? Int.min) }
    }
}

/// The subscriptions feed: channels that failed to refresh first, each with a
/// retry, then the merged items.
@MainActor
struct SubscriptionFeedList: View {
    let feed: SubscriptionFeed
    let tab: TabContext

    var body: some View {
        List {
            if !feed.failures.isEmpty {
                Section("Some channels failed") {
                    ForEach(feed.failures) { failure in
                        SourceFailureRow(failure: failure, isRetrying: feed.retrying.contains(failure.id)) {
                            Task { await feed.retry(failure) }
                        }
                    }
                }
            }
            ForEach(feed.visibleItems) { item in
                ContentRow(item: item, tab: tab).hiddenListRowSeparator()
                    .onAppear { if item.id == feed.visibleItems.last?.id, feed.hasMoreToShow { feed.showMore() } }
            }
            if feed.isRefreshing { ProgressView().frame(maxWidth: .infinity) }
        }
        .listStyle(.plain)
        .refreshable { await feed.refresh() }
    }
}
