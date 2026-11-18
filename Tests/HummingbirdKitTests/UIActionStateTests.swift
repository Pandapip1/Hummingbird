import Foundation
import XCTest

/// Every interaction must visibly change the UI. A button that starts a task
/// and shows nothing while it runs is the mistake this catches: such buttons
/// are `PendingButton`s (or pending toggles and pickers), whose action is
/// async and which show that they are running until the result is in.
final class UIActionStateTests: XCTestCase {
    /// Lines still to convert, owned by another branch. Remove each once it is a `PendingButton`.
    private let pending: Set<String> = [
        // The playback branch owns VideoDetailView.
        "VideoDetailView.swift: replies",
    ]

    func testButtonsThatStartWorkShowThatItIsRunning() throws {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/HummingbirdKit/UI")
        var offenders: [String] = []
        let enumerator = FileManager.default.enumerator(at: views, includingPropertiesForKeys: nil)
        while let file = enumerator?.nextObject() as? URL {
            guard file.pathExtension == "swift" else { continue }
            let source = try String(contentsOf: file, encoding: .utf8)
            let lines = source.components(separatedBy: "\n")
            for (index, line) in lines.enumerated() {
                // `Button { Task {` on one line, or `Button {` with `Task {` opening the next.
                let sameLine = line.range(of: #"\bButton\b[^\n]*\{\s*Task\s*\{"#, options: .regularExpression) != nil
                let nextLine = line.range(of: #"\bButton\b[^\n]*\{\s*$"#, options: .regularExpression) != nil
                    && index + 1 < lines.count
                    && lines[index + 1].trimmingCharacters(in: .whitespaces).hasPrefix("Task {")
                guard sameLine || nextLine else { continue }
                let key = pending.first { entry in
                    let parts = entry.components(separatedBy: ": ")
                    return file.lastPathComponent == parts[0] && line.contains(parts[1])
                }
                if key == nil { offenders.append("\(file.lastPathComponent):\(index + 1)") }
            }
        }
        XCTAssertEqual(offenders, [], "start slow work from a PendingButton, which shows it is running")
    }
}
