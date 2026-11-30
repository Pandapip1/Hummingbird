import Foundation
import XCTest

/// Views show an error's text only through `ReportableError`, which can't be
/// made from a cancellation: a request that was stopped (the page went away,
/// a newer one replaced it) is never shown as a failure. The reported bug:
/// "Some channels failed: … (Swift.CancellationError error 1)". This fails
/// on any `localizedDescription` in the UI outside a log statement.
final class ErrorTextLintTests: XCTestCase {
    static func isViolation(_ line: String) -> Bool {
        let code = line.trimmingCharacters(in: .whitespaces)
        guard !code.hasPrefix("//"), code.contains("localizedDescription") else { return false }
        return !code.contains("Logger.")
    }

    func testRuleCatchesRawErrorTextAndAllowsLogs() {
        XCTAssertTrue(Self.isViolation(#"} catch { message = error.localizedDescription }"#))
        XCTAssertTrue(Self.isViolation(#"status = "failed: \(error.localizedDescription)""#))
        XCTAssertFalse(Self.isViolation(#"Logger.player.error("failed message=\(error.localizedDescription)")"#))
        XCTAssertFalse(Self.isViolation(#"} catch { message = ReportableError.message(for: error) }"#))
    }

    func testViewsShowErrorTextOnlyThroughReportableError() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let base = root.appendingPathComponent("Sources/HummingbirdKit/UI")
        guard let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else {
            return XCTFail("Could not read \(base.path)")
        }
        var violations: [String] = []
        var scanned = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            scanned += 1
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: .newlines)
            for (index, line) in lines.enumerated() where Self.isViolation(line) {
                violations.append("\(file.lastPathComponent):\(index + 1): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertGreaterThan(scanned, 20, "the UI sources were not found")
        XCTAssertTrue(violations.isEmpty,
                      "Show errors with ReportableError.message(for:), never localizedDescription:\n"
                      + violations.joined(separator: "\n"))
    }
}
