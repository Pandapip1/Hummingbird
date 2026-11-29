import Foundation
import XCTest

/// XPC calls its handlers on its own queues. A handler written in a service's top-level code is
/// main-actor code, and Swift 6 traps when it runs there (`dispatch_assert_queue`): the plugin host
/// did so on its first connection, so every plugin call hung until its deadline. XPC handlers are
/// therefore only set up inside SwiftOpenUI's `HelperProcess`, which takes `@Sendable` closures.
final class XPCServiceLintTests: XCTestCase {
    private static let banned = #"\b(xpc_main|xpc_connection_set_event_handler)\s*[({]"#

    func testXPCHandlersAreOnlySetUpByHelperProcess() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let pattern = try NSRegularExpression(pattern: Self.banned)
        var violations: [String] = []
        for directory in ["Sources", "Apps", "Packages/ATAppSync/Sources"] {
            let base = root.appendingPathComponent(directory)
            guard let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else {
                return XCTFail("Could not read \(base.path)")
            }
            for case let file as URL in files where file.pathExtension == "swift" {
                let relative = String(file.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
                let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: .newlines)
                for (index, line) in lines.enumerated() {
                    let code = line.trimmingCharacters(in: .whitespaces)
                    guard !code.hasPrefix("//"),
                          pattern.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil else { continue }
                    violations.append("\(relative):\(index + 1)")
                }
            }
        }
        XCTAssertEqual(violations, [], "Serve XPC with HelperProcess.serveXPCService (SwiftOpenUI PlatformSupport)")
    }

    func testTheLintFlagsRawXPCHandlers() throws {
        let pattern = try NSRegularExpression(pattern: Self.banned)
        func flagged(_ code: String) -> Bool {
            pattern.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil
        }
        XCTAssertTrue(flagged("xpc_main { connection in"))
        XCTAssertTrue(flagged("xpc_connection_set_event_handler(connection) { event in"))
        XCTAssertFalse(flagged("HelperProcess.serveXPCService(stackSize: 8 << 20) { fd in"))
    }
}
