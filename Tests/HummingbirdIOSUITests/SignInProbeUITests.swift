import XCTest

/// Google's answer to the YouTube plugin's sign-in sheet, by the identity the
/// sheet presents. With a test account in the runner's environment
/// (`PROBE_ACCOUNT`, `PROBE_SECRET`, read from the gitignored .env at run time, never
/// stored), the account signs in and the sheet must reach "Credentials
/// ready" (the plugin's completion URL). Without one, the run records only
/// the first page. Screenshots are never taken while a password is typed in,
/// and the reports replace the address.
final class SignInProbeUITests: XCTestCase {
    /// The plugin's Android Chrome user agent as it is: refused on iOS.
    @MainActor
    func testRequestedIdentityAsIs() throws { try probe("as-requested") }

    /// What ships: an identity coherent with the engine.
    @MainActor
    func testCoherentIdentity() throws { try probe("coherent") }

    @MainActor
    private func probe(_ identity: String) throws {
        let environment = ProcessInfo.processInfo.environment
        let app = IsolatedApp.make(scene: .signInProbe)
        app.launchEnvironment["HUMMINGBIRD_DEBUG_PROBE_UA"] = identity
        app.launchEnvironment["HUMMINGBIRD_DEBUG_PROBE_ACCOUNT"] = environment["PROBE_ACCOUNT"] ?? ""
        app.launchEnvironment["HUMMINGBIRD_DEBUG_PROBE_SECRET"] = environment["PROBE_SECRET"] ?? ""
        IsolatedApp.start(app)
        let report = app.staticTexts["sign-in-probe-report"]
        let done = app.buttons["Done"]
        var reports: [String] = []
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            let label = report.exists ? report.label : ""
            if !label.isEmpty, reports.last != label { reports.append(label) }
            if done.exists { break }
        }
        let ready = done.exists
        if ready {
            done.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            reports.append(report.label)
        }
        for (index, line) in reports.enumerated() { print("PROBE[\(identity)] \(index): \(line)") }
        print("PROBE[\(identity)] credentials-ready=\(ready)")
        if !(reports.last ?? "").contains(#""passwordFilled":true"#) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "sign-in probe (\(identity))"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }
}
