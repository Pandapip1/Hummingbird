import Foundation
import XCTest

/// Nothing before the splash's first frame may ask a system service, a
/// daemon, the keychain or a permission API: the splash (and our own
/// explainers after it) come first, and permission work starts only on a
/// person's action. This reads the launch path up to the splash, the app's
/// `init` and `LaunchGate`'s `init` and `body`, leaving out what runs after
/// the first frame (`.task` blocks) or only when someone taps (button
/// actions), and fails on any call that reaches one of those services.
final class LaunchPathTests: XCTestCase {
    private let forbidden = [
        "AppDataStores.live", "requiresExplicitUnlock", "requestUnlock", "CredentialStorageDecision.pending",
        "CredentialVault", "Keychain", "SecItem", "LAContext", "LocalAuthentication",
        "AgeRange", "ProfileAgeRange", "SystemParentalControls", "PermissionKit", "AskCenter", "AskTo",
        "requestAuthorization", "LocalNotifications", "ProtectedData",
    ]

    func testNothingBeforeTheSplashAsksASystemServiceOrPermission() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Apps/iOS/HummingbirdApp.swift")
        let source = try String(contentsOf: file, encoding: .utf8)

        let appInit = try XCTUnwrap(Self.block(after: "struct HummingbirdApp: App {", then: "init() {", in: source))
        let gateInit = try XCTUnwrap(Self.block(after: "private struct LaunchGate: View {", then: "init(", in: source))
        let gateBody = try XCTUnwrap(Self.block(after: "private struct LaunchGate: View {", then: "var body: some View {", in: source))
        // The scan reads what it means to: the app's setup and the splash.
        XCTAssertTrue(appInit.contains("PluginExecutionSetup.install()"))
        XCTAssertTrue(gateBody.contains("HummingbirdSplash"))

        let beforeFirstFrame = [appInit, gateInit, gateBody]
            .map { Self.removingBlocks(opening: [".task", "Button("], from: $0) }
            .joined(separator: "\n")
        XCTAssertFalse(beforeFirstFrame.contains(".task"))
        let offenders = forbidden.filter { beforeFirstFrame.contains($0) }
        XCTAssertEqual(offenders, [], "start this from a .task (after the first frame) or from a person's action")
    }

    /// The braces-delimited block that follows `marker`, searching from `anchor`.
    private static func block(after anchor: String, then marker: String, in source: String) -> String? {
        guard let anchorRange = source.range(of: anchor),
              let markerRange = source.range(of: marker, range: anchorRange.upperBound..<source.endIndex),
              let open = source[markerRange.lowerBound...].firstIndex(of: "{") else { return nil }
        return matched(from: open, in: source).map { String(source[$0]) }
    }

    /// `source` without each block (and its closure) that follows one of `openings`.
    private static func removingBlocks(opening openings: [String], from source: String) -> String {
        var text = source
        for opening in openings {
            while let start = text.range(of: opening),
                  let open = text[start.upperBound...].firstIndex(of: "{"),
                  let block = matched(from: open, in: text) {
                text.removeSubrange(start.lowerBound..<block.upperBound)
            }
        }
        return text
    }

    /// The range from `open` (a `{`) through its matching `}`.
    private static func matched(from open: String.Index, in text: String) -> Range<String.Index>? {
        var depth = 0
        var index = open
        while index < text.endIndex {
            switch text[index] {
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return open..<text.index(after: index) }
            default: break
            }
            index = text.index(after: index)
        }
        return nil
    }
}
