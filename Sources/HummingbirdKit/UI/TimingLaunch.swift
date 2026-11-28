import Foundation
import PlatformSupport
import os
import SwiftOpenUI

#if DEBUG || HUMMINGBIRD_PROFILING
/// Debug and profiling builds: a launch with `HUMMINGBIRD_TIMING_ROUTE` opens
/// one `TimingRoute` once the app has prepared its sections, through the same
/// paths a tap takes (the new-tab menu for sections, a card for the rest),
/// and writes its time to first display to a file, so it can be measured on
/// a device or a Mac with no UI automation attached.
@MainActor
enum TimingLaunch {
    static let requested = ProcessInfo.processInfo.environment[TimingRoute.environmentKey]
        .flatMap(TimingRoute.init(rawValue:))

    /// Where the result is written: the launch's own caches directory, inside
    /// its isolated data root, so no earlier launch's result can be read.
    private static var resultURL: URL?

    static func open(_ timingRoute: TimingRoute, in app: AppModel) {
        resultURL = app.stores.cachesDirectory.appendingPathComponent(TimingRoute.resultFileName)
        switch timingRoute {
        case .home: app.openSection(.home, title: "Home")
        case .subscriptions: app.openSection(.subscriptions, title: "Subscriptions")
        case .search: app.openSection(.search, title: "Search")
        case .library: app.openSection(.library, title: "Library")
        case .sources: app.openSection(.sources, title: "Sources")
        case .settings: app.openSection(.settings, title: "Settings")
        case .channel:
            tap(.channel(ChannelSeed(url: "timing://channel", name: "Timing channel", subscribers: 1_000)), in: app)
        case .playlist:
            tap(.playlist(PlaylistSeed(url: "timing://playlist", name: "Timing playlist", author: "Timing", videoCount: 12)), in: app)
        case .content:
            let card = Data(#"{"contentType":1,"name":"Timing video","url":"timing://video","duration":600}"#.utf8)
            guard let item = try? JSONDecoder().decode(ContentItem.self, from: card) else { return }
            tap(.content(ContentSeed(item)), in: app)
        }
    }

    /// Opens `route` in the active tab, as tapping a card there does.
    private static func tap(_ route: Route, in app: AppModel) {
        let tab = app.activeTab
        OpenRouteAction { route, title in tab.push(route, title: title) }(route)
    }

    /// Writes the measurement of the requested route, replacing the file whole.
    static func record(_ route: Route, _ measurement: NavigationTiming.Measurement) {
        guard let resultURL else { return }
        let line = "\(route.timingKind) ms=\(measurement.milliseconds) on-appear=\(measurement.onAppear) next-turn=\(measurement.nextMainTurn)\n"
        do {
            try FileManager.default.createDirectory(at: resultURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try AtomicFile.write(Data(line.utf8), to: resultURL)
        } catch {
            Logger.performance.error("timing launch result not written: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Opens the requested `TimingRoute` once every section has been prepared,
/// as a person would tap only after the app had settled.
private struct TimingLaunchModifier: ViewModifier {
    let app: AppModel
    @State private var opened = false

    func body(content: Content) -> some View {
        content
            .onAppear { openIfReady(SectionPreparation.prepared.count) }
            .onChange(of: SectionPreparation.prepared.count) { _, count in openIfReady(count) }
    }

    private func openIfReady(_ preparedCount: Int) {
        guard !opened, let route = TimingLaunch.requested, preparedCount >= AppSection.allCases.count else { return }
        opened = true
        Task {
            try? await Task.sleep(for: .seconds(1))
            TimingLaunch.open(route, in: app)
        }
    }
}
#endif

extension View {
    /// Debug and profiling builds: opens a launch's `TimingRoute`.
    func timingLaunch(_ app: AppModel) -> some View {
        #if DEBUG || HUMMINGBIRD_PROFILING
        modifier(TimingLaunchModifier(app: app))
        #else
        self
        #endif
    }
}
