import XCTest

/// Every destination must appear at once after a tap: its first frame shows
/// what is already known, with placeholders for the rest (time to first
/// display). The app's debug build publishes each route kind's latest time
/// as the label of an invisible `ttfd.<kind>` element (`NavigationTimingMarker`);
/// this holds each to the budget.
///
/// Sections need nothing loaded; the test first checks that the app laid
/// every section out ahead of time (`sections-prepared`), which it does right
/// after its first frame. Content, channel and playlist pages need a source:
/// the test serves a fixed fixture plugin from its own process over loopback
/// (`FixturePluginServer`), so nothing depends on the network or DNS, and
/// opens each kind of card from Home.
final class NavigationTTFDUITests: XCTestCase {
    /// `NavigationTiming.budget` in the app.
    private let budgetMilliseconds = 200

    @MainActor
    func testSectionsAppearWithinBudget() throws {
        let app = IsolatedApp.launch()
        waitForSectionPreparation(in: app)
        for (section, kind) in [("Search", "search"), ("Library", "library"), ("Sources", "sources"),
                                ("Subscriptions", "subscriptions"), ("Home", "home"), ("Settings", "settings")] {
            openNewTab(named: section, in: app)
            assertWithinBudget(kind, in: app)
        }
    }

    @MainActor
    func testSeededPagesAppearWithinBudget() async throws {
        let server = try FixturePluginServer.start()
        defer { server.stop() }
        // The fixture must be reachable before the app is asked to install it,
        // so an unreachable server fails here, plainly, not as a missing button.
        let (config, _) = try await URLSession.shared.data(from: try XCTUnwrap(URL(string: server.configURL)))
        XCTAssertTrue(String(decoding: config, as: UTF8.self).contains("TTFD Fixture"), "the fixture server answers")
        let app = IsolatedApp.launch()
        openNewTab(named: "Sources", in: app)
        XCTAssertTrue(install(server.configURL, in: app), "the fixture plugin installs")

        for (kind, route) in [("video", "content"), ("channel", "channel"), ("playlist", "playlist")] {
            openNewTab(named: "Home", in: app)
            let card = app.buttons.matching(identifier: "content-row.\(kind)").firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 30), "Home shows the fixture's \(kind)")
            card.tap()
            assertWithinBudget(route, in: app)
        }
    }

    /// Waits until the app has laid out all six sections ahead of time.
    @MainActor
    private func waitForSectionPreparation(in app: XCUIApplication) {
        let marker = app.descendants(matching: .any)["sections-prepared"].firstMatch
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if marker.exists, marker.label == "6" { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTFail("the sections were not prepared ahead of time (prepared: \(marker.exists ? marker.label : "none"))")
    }

    @MainActor
    private func assertWithinBudget(_ kind: String, in app: XCUIApplication,
                                    file: StaticString = #filePath, line: UInt = #line) {
        // Accessibility queries run on the app's main thread, so asking while the
        // page is built would slow the frame being timed. The marker keeps the time.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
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
        let split = marker.value as? String ?? ""
        XCTContext.runActivity(named: "ttfd \(kind) \(milliseconds) ms (\(split))") { _ in }
        XCTAssertLessThanOrEqual(milliseconds, budgetMilliseconds, "\(kind) took \(milliseconds) ms to appear",
                                 file: file, line: line)
    }

    @MainActor
    /// Installs the plugin whose config is at `url` (unsigned fixtures ask for
    /// "Install anyway") and waits for its row in Sources.
    private func install(_ url: String, in app: XCUIApplication) -> Bool {
        let add = app.buttons["Add source"].firstMatch
        guard add.waitForExistence(timeout: 10) else { return false }
        add.tap()
        let field = app.textFields["https://…/Config.json"]
        guard field.waitForExistence(timeout: 5) else { return false }
        type(url, into: field, in: app)
        app.buttons["Continue"].tap()
        let install = app.buttons["Install"]
        let installAnyway = app.buttons["Install anyway"]
        guard install.waitForExistence(timeout: 60) || installAnyway.waitForExistence(timeout: 1) else { return false }
        (install.exists ? install : installAnyway).tap()
        // The installed source's row (a button whose label includes its name).
        return app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "TTFD Fixture")).firstMatch
            .waitForExistence(timeout: 30)
    }

    /// Types into `field` once it has keyboard focus. Under load the first tap
    /// can land before the field is ready to take focus, so it is tapped again
    /// until it has focus (the hardware keyboard may be attached, so the
    /// software keyboard is no sign).
    @MainActor
    private func type(_ text: String, into field: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<3 {
            field.tap()
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline, (field.value(forKey: "hasKeyboardFocus") as? Bool) != true {
                RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            }
            if (field.value(forKey: "hasKeyboardFocus") as? Bool) == true { break }
        }
        field.typeText(text)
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
