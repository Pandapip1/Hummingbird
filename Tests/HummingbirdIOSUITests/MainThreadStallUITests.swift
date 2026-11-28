import XCTest

/// Drives the screens where people felt stalls: Sources (with a plugin
/// installed, pull to refresh), Home (a feed of thumbnails, scrolling) and
/// peer verification by code. The app's debug-build watchdog records any
/// main-thread stall as a `render_stall` log entry; read them afterwards with
///
///     xcrun simctl spawn <device> log show --predicate 'subsystem == "com.eightybps.hummingbird" AND eventMessage BEGINSWITH "render_stall"'
///
/// The app runs against the data directory in `HUMMINGBIRD_UI_TEST_DATA_ROOT`
/// (pass it to xcodebuild as `TEST_RUNNER_HUMMINGBIRD_UI_TEST_DATA_ROOT`), so
/// nothing touches the device's own Hummingbird data. Without it, the test is
/// skipped.
final class MainThreadStallUITests: XCTestCase {
    private let pluginURL = "https://plugins.grayjay.app/Youtube/YoutubeConfig.json"

    @MainActor
    func testSourcesHomeAndPeerVerification() throws {
        guard let root = ProcessInfo.processInfo.environment["HUMMINGBIRD_UI_TEST_DATA_ROOT"], !root.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_HUMMINGBIRD_UI_TEST_DATA_ROOT to an isolated data directory.")
        }
        let app = IsolatedApp.make(dataRoot: root)
        IsolatedApp.start(app)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))

        // Sources: install a plugin, then pull to refresh a few times.
        openNewTab(named: "Sources", in: app)
        installYouTubeIfNeeded(in: app)
        for _ in 0..<3 {
            app.swipeDown(velocity: .slow)
            RunLoop.current.run(until: Date().addingTimeInterval(3))
        }

        // Home: wait for thumbnails, then scroll.
        openNewTab(named: "Home", in: app)
        _ = app.images.firstMatch.waitForExistence(timeout: 30)
        for _ in 0..<3 {
            for _ in 0..<4 { app.swipeUp(velocity: .fast) }
            for _ in 0..<2 { app.swipeDown(velocity: .fast) }
        }

        // Peer verification by code starts from an instance row's
        // "Verify Directly" menu, which only reachable, not-yet-trusted
        // instances have. Without one nearby, this step is skipped.
        openNewTab(named: "Settings", in: app)
        let sync = app.buttons["Sync"].firstMatch
        XCTAssertTrue(sync.waitForExistence(timeout: 10))
        sync.tap()
        let verify = app.buttons["Verify Directly"].firstMatch
        guard verify.waitForExistence(timeout: 10) else {
            XCTContext.runActivity(named: "No reachable instance to verify; verification skipped") { _ in }
            return
        }
        verify.tap()
        let enter = app.buttons["Enter Its Code"].firstMatch
        XCTAssertTrue(enter.waitForExistence(timeout: 5))
        enter.tap()
        let field = app.textFields["Code"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("hbv1-0000000000000000000000000000000000000000000000000000000000000000")
        app.buttons["Verify"].firstMatch.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(3))
    }

    /// Task 68's two stalls, for tracing: pulling Home to refresh, and tapping
    /// the search field. Pauses mark each step in a trace (`STEP` markers in
    /// the test log); the watchdog's render_stall entries give the numbers.
    @MainActor
    func testHomeRefreshAndSearchFieldTap() throws {
        guard let root = ProcessInfo.processInfo.environment["HUMMINGBIRD_UI_TEST_DATA_ROOT"], !root.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_HUMMINGBIRD_UI_TEST_DATA_ROOT to an isolated data directory.")
        }
        let app = IsolatedApp.make(dataRoot: root)
        IsolatedApp.start(app)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        openNewTab(named: "Sources", in: app)
        installYouTubeIfNeeded(in: app)

        openNewTab(named: "Home", in: app)
        XCTAssertTrue(app.buttons.matching(identifier: "content-row.video").firstMatch.waitForExistence(timeout: 60))
        RunLoop.current.run(until: Date().addingTimeInterval(5))
        for round in 1...3 {
            NSLog("STEP home-refresh \(round)")
            app.swipeDown(velocity: .slow)
            RunLoop.current.run(until: Date().addingTimeInterval(6))
        }

        openNewTab(named: "Search", in: app)
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        for round in 1...3 {
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            NSLog("STEP search-tap \(round)")
            field.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(4))
            if app.buttons["Cancel"].firstMatch.exists { app.buttons["Cancel"].firstMatch.tap() }
            RunLoop.current.run(until: Date().addingTimeInterval(2))
        }
    }

    @MainActor
    private func installYouTubeIfNeeded(in app: XCUIApplication) {
        if app.staticTexts["YouTube"].waitForExistence(timeout: 2) { return }
        let add = app.buttons["Add source"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let field = app.textFields["https://…/Config.json"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(pluginURL)
        app.buttons["Continue"].tap()
        let install = app.buttons["Install"]
        let installAnyway = app.buttons["Install anyway"]
        XCTAssertTrue(install.waitForExistence(timeout: 60) || installAnyway.waitForExistence(timeout: 1))
        (install.exists ? install : installAnyway).tap()
        _ = app.staticTexts["YouTube"].waitForExistence(timeout: 20)
    }

    @MainActor
    private func openNewTab(named section: String, in app: XCUIApplication) {
        guard let menu = hittableButton("Open section in new tab", in: app, timeout: 15) else {
            XCTFail("Missing the new-tab menu")
            return
        }
        menu.tap()
        guard let action = hittableButton(section, in: app, timeout: 5) else {
            XCTFail("Missing the new-tab action \(section)")
            return
        }
        action.tap()
    }

    @MainActor
    private func hittableButton(_ label: String, in app: XCUIApplication, timeout: TimeInterval) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let element = app.buttons.matching(identifier: label).allElementsBoundByIndex.first(where: \.isHittable) {
                return element
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < deadline
        return nil
    }
}
