import XCTest

/// Every destination must appear at once after a tap: its first frame shows
/// what is already known, with placeholders for the rest (time to first
/// display). The app's debug build publishes each route kind's latest time
/// as the label of an invisible `ttfd.<kind>` element (`NavigationTimingMarker`);
/// this holds each to the budget.
///
/// Sections need nothing loaded. Content, channel and playlist pages need a
/// source: the test installs the YouTube plugin into its isolated data and
/// opens cards from Home and from a search. Those steps need the network;
/// without it they are reported and skipped, not failed.
final class NavigationTTFDUITests: XCTestCase {
    /// `NavigationTiming.budget` in the app.
    private let budgetMilliseconds = 200
    private let pluginURL = "https://plugins.grayjay.app/Youtube/YoutubeConfig.json"

    @MainActor
    func testSectionsAppearWithinBudget() throws {
        let app = IsolatedApp.launch()
        for (section, kind) in [("Search", "search"), ("Library", "library"), ("Sources", "sources"),
                                ("Subscriptions", "subscriptions"), ("Home", "home"), ("Settings", "settings")] {
            openNewTab(named: section, in: app)
            assertWithinBudget(kind, in: app)
        }
    }

    @MainActor
    func testSeededPagesAppearWithinBudget() throws {
        let app = IsolatedApp.launch()
        openNewTab(named: "Sources", in: app)
        guard installYouTube(in: app) else {
            throw XCTSkip("Could not install the YouTube plugin (no network?)")
        }

        // A video from Home.
        openNewTab(named: "Home", in: app)
        let video = app.buttons.matching(identifier: "content-row.video").firstMatch
        if video.waitForExistence(timeout: 60) {
            video.tap()
            assertWithinBudget("content", in: app)
        } else {
            XCTContext.runActivity(named: "Home showed no videos; content route not measured") { _ in }
        }

        // A channel and, when the results have one, a playlist from a search.
        openNewTab(named: "Search", in: app)
        let field = app.searchFields.firstMatch.exists ? app.searchFields.firstMatch
            : app.textFields["Search or paste a link"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("music playlist\n")
        let channel = app.buttons.matching(identifier: "content-row.channel").firstMatch
        if channel.waitForExistence(timeout: 60) {
            channel.tap()
            assertWithinBudget("channel", in: app)
            app.navigationBars.buttons.firstMatch.tap()
        } else {
            XCTContext.runActivity(named: "The search found no channels; channel route not measured") { _ in }
        }
        let playlist = app.buttons.matching(identifier: "content-row.playlist").firstMatch
        if playlist.waitForExistence(timeout: 10) {
            playlist.tap()
            assertWithinBudget("playlist", in: app)
        } else {
            XCTContext.runActivity(named: "The search found no playlists; playlist route not measured") { _ in }
        }
    }

    @MainActor
    private func assertWithinBudget(_ kind: String, in app: XCUIApplication,
                                    file: StaticString = #filePath, line: UInt = #line) {
        let marker = app.descendants(matching: .any)["ttfd.\(kind)"].firstMatch
        let deadline = Date().addingTimeInterval(20)
        var label = ""
        while Date() < deadline {
            if marker.exists { label = marker.label }
            if !label.isEmpty { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        guard let milliseconds = Int(label) else {
            XCTFail("No time to first display recorded for \(kind)", file: file, line: line)
            return
        }
        XCTContext.runActivity(named: "ttfd \(kind) \(milliseconds) ms") { _ in }
        XCTAssertLessThanOrEqual(milliseconds, budgetMilliseconds, "\(kind) took \(milliseconds) ms to appear",
                                 file: file, line: line)
    }

    @MainActor
    private func installYouTube(in app: XCUIApplication) -> Bool {
        let add = app.buttons["Add source"].firstMatch
        guard add.waitForExistence(timeout: 10) else { return false }
        add.tap()
        let field = app.textFields["https://…/Config.json"]
        guard field.waitForExistence(timeout: 5) else { return false }
        field.tap()
        field.typeText(pluginURL)
        app.buttons["Continue"].tap()
        let install = app.buttons["Install"]
        let installAnyway = app.buttons["Install anyway"]
        guard install.waitForExistence(timeout: 60) || installAnyway.waitForExistence(timeout: 1) else { return false }
        (install.exists ? install : installAnyway).tap()
        // The installed source's row (a button whose label includes its name).
        return app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "YouTube")).firstMatch
            .waitForExistence(timeout: 30)
    }

    @MainActor
    private func openNewTab(named section: String, in app: XCUIApplication) {
        let menu = app.buttons["Open section in new tab"].firstMatch
        // The first launch on a fresh simulator can take a while.
        XCTAssertTrue(menu.waitForExistence(timeout: 90))
        menu.tap()
        let action = app.buttons[section].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        action.tap()
    }
}
