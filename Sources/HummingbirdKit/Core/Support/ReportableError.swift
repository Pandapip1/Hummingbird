import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An error worth telling someone about. Every place that shows an error
/// takes this type, and it can't be made from a cancellation: work that was
/// stopped (the page went away, a newer request replaced it) didn't fail.
struct ReportableError: Sendable {
    let error: any Error

    /// Nil for a cancellation, or for any error thrown by work whose task
    /// was cancelled.
    init?(_ error: any Error) {
        guard !Task.isCancelled, !Self.isCancellation(error) else { return nil }
        self.error = error
    }

    /// The text to show.
    var message: String { error.localizedDescription }

    /// The text to show for `error`; nil for a cancellation, which shows
    /// nothing. Views show error text only through this (or `message`):
    /// `ErrorTextLintTests` rejects raw `localizedDescription` in the UI.
    static func message(for error: any Error) -> String? { ReportableError(error)?.message }

    static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let url = error as? URLError, url.code == .cancelled { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }
}
