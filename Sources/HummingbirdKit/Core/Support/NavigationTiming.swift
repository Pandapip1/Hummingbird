import Foundation
import os
import Synchronization

/// Times each navigation from the tap to the destination's first frame
/// (time to first display): a `Navigate` signpost interval (category
/// `performance`) and a `ttfd route=<kind> ms=…` log entry. Destinations
/// must appear at once, with placeholders for whatever is still loading;
/// this is how that is checked.
enum NavigationTiming {
    /// The longest a destination may take to appear.
    static let budget: Duration = .milliseconds(200)

    private struct Pending: Sendable {
        let start: ContinuousClock.Instant
        let interval: OSSignpostIntervalState
        /// When SwiftUI reported the destination appearing, before its frame is drawn.
        var onAppear: ContinuousClock.Instant?
        /// The main queue's next turn after that, the end point used before the
        /// frame on screen was: kept to show how far that was off.
        var nextMainTurn: ContinuousClock.Instant?
    }

    /// One navigation's time to first display, with the points it passed on
    /// the way, in milliseconds from the tap (-1 where a point was not seen).
    struct Measurement: Sendable {
        /// Until the frame was on screen: the time to first display.
        let milliseconds: Int
        /// Until SwiftUI reported the page appearing.
        let onAppear: Int
        /// Until the main queue's next turn after that, the end point used
        /// before the frame on screen was.
        let nextMainTurn: Int
    }

    private static let pending = Mutex<[String: Pending]>([:])

    /// A navigation to `route` was requested.
    static func began(_ route: Route) {
        let kind = route.timingKind
        let signposter = OSSignposter.performance
        let interval = signposter.beginInterval("Navigate", id: signposter.makeSignpostID(), "\(kind, privacy: .public)")
        let replaced = pending.withLock { $0.updateValue(Pending(start: .now, interval: interval), forKey: kind) }
        if let replaced { signposter.endInterval("Navigate", replaced.interval, "superseded") }
    }

    /// SwiftUI reported the destination for `route` appearing; its first frame
    /// follows. Splits the time to first display into reaching the page and
    /// drawing it.
    static func appearing(_ route: Route) {
        let now = ContinuousClock.now
        pending.withLock { $0[route.timingKind]?.onAppear = now }
    }

    /// The main queue's next turn after the destination appeared.
    static func nextMainTurn(_ route: Route) {
        let now = ContinuousClock.now
        pending.withLock { $0[route.timingKind]?.nextMainTurn = now }
    }

    /// The destination for `route` is on screen. Returns its time to first
    /// display, or nil if no navigation to it was pending.
    @discardableResult
    static func appeared(_ route: Route) -> Measurement? {
        let kind = route.timingKind
        guard let started = pending.withLock({ $0.removeValue(forKey: kind) }) else { return nil }
        let elapsed = ContinuousClock.now - started.start
        let milliseconds = Self.milliseconds(elapsed)
        let reached = started.onAppear.map { Self.milliseconds($0 - started.start) } ?? -1
        let turn = started.nextMainTurn.map { Self.milliseconds($0 - started.start) } ?? -1
        let overBudget = elapsed > budget
        OSSignposter.performance.endInterval("Navigate", started.interval, "ms=\(milliseconds)\(overBudget ? " over-budget" : "")")
        if overBudget {
            Logger.performance.error("ttfd route=\(kind, privacy: .public) ms=\(milliseconds, privacy: .public) on-appear=\(reached, privacy: .public) next-turn=\(turn, privacy: .public) over-budget")
        } else {
            Logger.performance.notice("ttfd route=\(kind, privacy: .public) ms=\(milliseconds, privacy: .public) on-appear=\(reached, privacy: .public) next-turn=\(turn, privacy: .public)")
        }
        return Measurement(milliseconds: milliseconds, onAppear: reached, nextMainTurn: turn)
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        Int((Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15).rounded())
    }
}

extension Route {
    /// The kind of destination, without anything that names what was opened.
    var timingKind: String {
        switch self {
        case .home: "home"
        case .subscriptions: "subscriptions"
        case .manageSubscriptions: "manageSubscriptions"
        case .search: "search"
        case .library: "library"
        case .sources: "sources"
        case .content: "content"
        case .channel: "channel"
        case .playlist: "playlist"
        case .plugin: "plugin"
        case .settings: "settings"
        case .syncSettings: "syncSettings"
        case .parentalControls: "parentalControls"
        case .discoverSources: "discoverSources"
        case .oauthAuthorization: "oauthAuthorization"
        }
    }
}
