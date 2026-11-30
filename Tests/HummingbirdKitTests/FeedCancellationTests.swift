import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import HummingbirdKit

/// A request that was stopped didn't fail: no feed lists it as a failed
/// source. The reported bug: the Subscriptions feed showed "Some channels
/// failed: … (Swift.CancellationError error 1)".
@MainActor
final class FeedCancellationTests: XCTestCase {
    /// Every channel answers after a moment, except `…/reload`, which first
    /// asks the plugin to be reloaded (as YouTube's plugin does when its
    /// session data goes stale).
    private let channelScript = #"""
    source.enable = function () {};
    source.getChannelContents = function (url, type, order, filters) {
        if (url.indexOf('reload') >= 0 && (typeof __reloadData === 'undefined' || !__reloadData)) {
            throw new ReloadRequiredException('session expired', 'fresh');
        }
        return new Promise(function (resolve) {
            setTimeout(function () {
                resolve(new VideoPager([new PlatformVideo({
                    id: new PlatformID('Fake', url, 'feed-cancel-fixture'), name: 'Latest from ' + url,
                    url: url + '/latest', uploadDate: 1700000000
                })], false, {}));
            }, 400);
        });
    };
    """#

    private let channels = ["https://fake.test/one", "https://fake.test/two", "https://fake.test/reload"]

    private func makeFeed() throws -> (SubscriptionFeed, LibraryStore) {
        let stores = makeTestStores()
        let config = try JSONDecoder().decode(PluginConfig.self, from: Data(#"""
        {"name":"Fake","id":"feed-cancel-fixture","version":1,"scriptUrl":"./script.js",
         "sourceUrl":"https://plugins.example/Fake/FakeConfig.json"}
        """#.utf8))
        let plugins = PluginManager(installed: [InstalledPlugin(config: config, script: channelScript)],
                                    storage: stores.storage, credentialStore: stores.credentialStore,
                                    policy: makeTestPolicy())
        let library = LibraryStore(storage: stores.storage)
        for url in channels { library.subscribe(url: url, pluginId: config.id, name: url, thumbnail: nil) }
        let platform = PlatformService(plugins: plugins, storage: stores.storage)
        let feed = SubscriptionFeed(library: library, plugins: plugins, platform: platform, preferences: stores.preferences)
        return (feed, library)
    }

    /// The cause: one channel's plugin reload ended the session the other
    /// channels' calls were running in, and each reported a cancellation.
    func testAReloadEndsTheCallsRunningBesideIt() async throws {
        let config = try JSONDecoder().decode(PluginConfig.self, from: Data(#"""
        {"name":"Fake","id":"feed-cancel-fixture","version":1,"scriptUrl":"./script.js"}
        """#.utf8))
        let rt = PluginRuntime(approval: testLoadApproval(config), config: config,
                               script: try ScriptSignature.check(channelScript, for: config),
                               settings: [:], auth: nil, captcha: nil)
        let call = Task {
            try await rt.pager("getChannelContents", ["https://fake.test/one", NSNull(), NSNull(), NSNull()],
                               as: ContentItem.self)
        }
        try await Task.sleep(for: .milliseconds(150))
        await rt.reload(reloadData: "fresh")
        do {
            _ = try await call.value
            XCTFail("the call's session ended")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
            XCTAssertFalse(call.isCancelled)
        }
        await rt.stop()
    }

    /// Every channel loads although one channel's reload ended the others'
    /// calls part way: those are asked again, and nothing shows as failed.
    func testChannelsBesideAReloadStillLoadAndNothingFails() async throws {
        let (feed, _) = try makeFeed()
        await feed.refresh()
        let content = feed.content
        XCTAssertEqual(content.failures.map(\.message), [])
        XCTAssertEqual(Set(content.items.map(\.url)), Set(channels.map { $0 + "/latest" }))
    }

    /// The page that started a refresh going away (its task cancelled)
    /// neither stops the refresh nor fails its channels.
    func testLeavingThePageDoesNotFailTheRefresh() async throws {
        let (feed, _) = try makeFeed()
        let page = Task { await feed.refresh() }
        try await Task.sleep(for: .milliseconds(100))
        page.cancel()
        await feed.refresh()
        let content = feed.content
        XCTAssertTrue(content.failures.isEmpty, "\(content.failures.map(\.message))")
        XCTAssertEqual(Set(content.items.map(\.url)), Set(channels.map { $0 + "/latest" }))
        XCTAssertNotNil(feed.lastRefresh)
    }

    /// A feed reload whose task is cancelled ends as cancelled: no failures,
    /// and what was shown stays.
    func testCancelledFeedReloadShowsNoFailure() async throws {
        let config = try JSONDecoder().decode(PluginConfig.self, from: Data(#"""
        {"name":"Fake","id":"feed-cancel-fixture","version":1,"scriptUrl":"./script.js"}
        """#.utf8))
        let rt = PluginRuntime(approval: testLoadApproval(config), config: config,
                               script: try ScriptSignature.check(channelScript, for: config),
                               settings: [:], auth: nil, captcha: nil)
        let feed = FeedModel { error, _ in error.localizedDescription }
        let source = FeedSource(runtime: rt, label: "Fake", key: "fake") {
            try await rt.pager("getChannelContents", ["https://fake.test/one", NSNull(), NSNull(), NSNull()],
                               as: ContentItem.self)
        }
        let reload = Task { await feed.reload(sources: [source]) }
        try await Task.sleep(for: .milliseconds(100))
        reload.cancel()
        let outcome = await reload.value
        XCTAssertEqual(outcome, .cancelled)
        let content = await feed.loadAll(maxRounds: 0)
        XCTAssertTrue(content.failures.isEmpty, "\(content.failures.map(\.message))")
        await rt.stop()
    }

    /// Only errors that aren't cancellations can be shown.
    func testCancellationsAreNotReportable() {
        XCTAssertNil(ReportableError(CancellationError()))
        XCTAssertNil(ReportableError(URLError(.cancelled)))
        XCTAssertNil(ReportableError(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)))
        XCTAssertNotNil(ReportableError(URLError(.timedOut)))
        XCTAssertNotNil(ReportableError(PluginError.notInstalled))
    }
}
