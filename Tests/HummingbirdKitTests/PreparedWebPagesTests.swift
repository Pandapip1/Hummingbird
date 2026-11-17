#if canImport(WebKit) && !BACKEND_GTK && os(macOS)
import Foundation
import SwiftOpenUI
import WebKit
import XCTest
@testable import HummingbirdKit

/// Web views made ahead of time stay isolated: each is handed out once, with
/// its own new, non-persistent store, and the kind's configuration applied.
@MainActor
final class PreparedWebPagesTests: XCTestCase {
    func testPreparedViewsAreSingleUseAndIsolated() {
        let kind = SwiftOpenUI.WebPage.Kind("test-\(UUID().uuidString)")
        let pool = PreparedWebViews.shared
        pool.register(kind) { $0.suppressesIncrementalRendering = true }
        pool.prepareNow(kind)
        XCTAssertTrue(pool.isPrepared(kind))

        let first = pool.take(kind)
        XCTAssertFalse(pool.isPrepared(kind), "a prepared view is handed out once")
        let second = pool.take(kind)

        XCTAssertFalse(first === second)
        XCTAssertFalse(first.configuration.websiteDataStore.isPersistent)
        XCTAssertFalse(second.configuration.websiteDataStore.isPersistent)
        XCTAssertFalse(first.configuration.websiteDataStore === second.configuration.websiteDataStore,
                       "every view has a store of its own")
        XCTAssertTrue(first.configuration.suppressesIncrementalRendering, "the kind's configuration applies")
    }

    func testPreparedPagesHaveTheirOwnStoreAndScripts() {
        let kind = SwiftOpenUI.WebPage.Kind("test-\(UUID().uuidString)")
        SwiftOpenUI.WebPage.prepare(kind)
        let script = WKUserScript(source: "1", injectionTime: .atDocumentStart, forMainFrameOnly: true)
        let page = SwiftOpenUI.WebPage(prepared: kind, userScripts: [script])
        let other = SwiftOpenUI.WebPage(prepared: kind)
        XCTAssertFalse(page.websiteDataStore.isPersistent)
        XCTAssertFalse(page.websiteDataStore === other.websiteDataStore)
        XCTAssertFalse(page.websiteDataStore === WKWebsiteDataStore.default())
    }
}
#endif
