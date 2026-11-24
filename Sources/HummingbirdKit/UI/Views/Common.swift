import Foundation
import os
import SwiftOpenUI

/// A remote image.
///
/// `.fill` never sizes the layout: a filled image on its own reports the size
/// it needs to fill (a 6:1 banner given a 100 pt height asks for ~600 pt of
/// width), which widens every container above it past the screen. So a
/// clear placeholder takes exactly the offered size and the image is drawn
/// over it, cropped. Callers must therefore give a filled image a size (a
/// frame or an aspect ratio). `.fit` keeps the image's own proportions; it
/// never exceeds the space offered.
@MainActor
struct RemoteImage: View {
    let url: URL?
    /// Required: `.fill` takes exactly the offered size, so a caller choosing
    /// it must give the image a size (a frame or an aspect ratio).
    let contentMode: ContentMode

    init(url: URL?, contentMode: ContentMode) {
        self.url = url
        self.contentMode = contentMode
    }

    var body: some View {
        switch contentMode {
        case .fill:
            Color.clear
                .overlay { image }
                .clipped()
        case .fit:
            image
        }
    }

    private var image: some View {
        DecodedAsyncImage(url: url) { phase in
            switch phase {
            case .success(let image): image.resizable().aspectRatio(contentMode: contentMode)
            case .failure: Color.secondary.opacity(0.15).overlay(Image(systemName: "photo").foregroundStyle(.secondary))
            default: Color.secondary.opacity(0.1)
            }
        }
    }
}

/// A feed entry. Opens the right screen for the kind of content.
@MainActor
struct ContentRow: View {
    let item: ContentItem
    @Environment(AppModel.self) private var app
    /// The queue of the tab this row is in.
    @Environment(PlaybackQueue.self) private var queue
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        Group {
            switch item.kind {
            case .locked:
                if let u = item.unlockURL { ExternalURLLink(destination: u) { card } } else { card }
            case .channel:
                Button {
                    Logger.routing.info("content_row_open kind=channel")
                    openRoute(.page(for: item), title: item.name)
                } label: { channelCard }
                .accessibilityIdentifier("content-row.channel")
            case .playlist:
                Button { openRoute(.page(for: item), title: item.name) } label: { card }
                    .accessibilityIdentifier("content-row.playlist")
            default:
                ZStack(alignment: .topTrailing) {
                    Button {
                        Logger.routing.info("content_row_open kind=\(String(describing: item.kind), privacy: .public)")
                        openRoute(.page(for: item), title: item.name)
                    } label: { card }
                    .accessibilityIdentifier("content-row.\(String(describing: item.kind))")
                    if item.kind == .video {
                        Menu {
                            Button("Play next") { queue.playNext(SavedVideo(item)) }
                            Button("Add to queue") { queue.enqueue(SavedVideo(item)) }
                        } label: {
                            Image(systemName: "ellipsis.circle.fill")
                                .font(.title2)
                                .padding(8)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            RemoteImage(url: item.thumbnailURL, contentMode: .fill)
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .bottomTrailing) { badge.padding(6) }
            HStack(alignment: .top, spacing: 10) {
                if let a = item.author, let t = a.thumbnail, let u = URL(string: t) {
                    RemoteImage(url: u, contentMode: .fill).frame(width: 34, height: 34).clipShape(Circle())
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(meta).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 4)
    }

    private var channelCard: some View {
        HStack(spacing: 12) {
            RemoteImage(url: item.thumbnailURL, contentMode: .fill).frame(width: 52, height: 52).clipShape(Circle())
            VStack(alignment: .leading) {
                Text(item.name).font(.headline)
                if let s = item.subscribers, s > 0 { Text("\(Fmt.count(s)) subscribers").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder private var badge: some View {
        if item.isLive {
            Text("LIVE").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2).background(.red, in: RoundedRectangle(cornerRadius: 4)).foregroundStyle(.white)
        } else if let d = item.duration, d > 0 {
            Text(Fmt.duration(d)).font(.caption2.monospacedDigit().bold()).padding(.horizontal, 6).padding(.vertical, 2)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4)).foregroundStyle(.white)
        } else if item.kind == .playlist, let n = item.videoCount, n >= 0 {
            Label("\(n)", systemImage: "list.bullet").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4)).foregroundStyle(.white)
        }
    }

    private var meta: String {
        var parts: [String] = []
        if let n = item.author?.name, !n.isEmpty { parts.append(n) }
        if let v = item.viewCount, v >= 0, item.kind == .video { parts.append("\(Fmt.count(v)) views") }
        if let d = item.date { parts.append(Fmt.relative(d)) }
        return parts.joined(separator: " · ")
    }
}

/// An adaptive collection of media cards for surfaces where entries are
/// previews rather than compact navigation rows (for example, creator pages).
@MainActor
struct ContentPreviewGrid: View {
    let items: [ContentItem]
    let loadMore: (ContentItem) async -> Void

    init(items: [ContentItem], loadMore: @escaping (ContentItem) async -> Void = { _ in }) {
        self.items = items
        self.loadMore = loadMore
    }

    var body: some View {
        AdaptiveGrid(items, minimumWidth: 240) { item in
            ContentRow(item: item)
                .loadsNextPageWhenLast(item.id == items.last?.id) { await loadMore(item) }
        }
    }
}

@MainActor
struct NoSourcesView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        ContentUnavailableView {
            Label("No sources yet", systemImage: "puzzlepiece.extension")
        } description: {
            Text("Hummingbird gets its content from plugins. Add a source by pasting its URL or scanning its QR code.")
        } actions: {
            Button("Add a source") { app.openSection(.sources, title: "Sources") }
                .buttonStyle(.borderedProminent)
        }
    }
}

/// The screen a `Route` opens. Each is a self-contained browser-tab page —
/// unlike the old single shared `NavigationStack`, there's nothing above this
/// to supply chrome, so every one of these is responsible for its own.
@MainActor
struct RouteContent: View {
    let route: Route
    let player: PlayerModel
    let browserToolbar: BrowserToolbarContext?
    let shouldKeepPlaybackWhenHidden: () -> Bool
    var body: some View {
        Group {
            switch route {
            case .home: SectionPage(section: .home, browserToolbar: browserToolbar)
            case .subscriptions: SectionPage(section: .subscriptions, browserToolbar: browserToolbar)
            case .manageSubscriptions: ManageSubscriptionsView()
            case .search: SectionPage(section: .search, browserToolbar: browserToolbar)
            case .library: SectionPage(section: .library, browserToolbar: browserToolbar)
            case .sources: SectionPage(section: .sources, browserToolbar: browserToolbar)
            case .content(let seed):
                VideoDetailView(url: seed.url, preview: seed.preview, player: player,
                                shouldKeepPlaybackWhenHidden: shouldKeepPlaybackWhenHidden)
            case .channel(let seed): ChannelView(seed: seed)
            case .playlist(let seed): PlaylistView(seed: seed)
            case .plugin(let id): PluginDetailView(pluginID: id)
            case .settings: SectionPage(section: .settings, browserToolbar: browserToolbar)
            case .syncSettings:
                NavigationStack {
                    SyncSettingsView()
                }
            case .parentalControls:
                NavigationStack {
                    ParentalControlsView()
                }
            case .discoverSources:
                NavigationStack {
                    DiscoverSourcesView()
                }
            case .oauthAuthorization(let id): OAuthAuthorizationView(id: id)
            }
        }
        // The destination's first frame: the end of its time to first display.
        .onAppear {
            let route = route
            DispatchQueue.main.async {
                guard let milliseconds = NavigationTiming.appeared(route) else { return }
                MainActor.assumeIsolated {
                    NavigationTimingRecord.shared.record(route, milliseconds: milliseconds)
                }
            }
        }
        .background(NavigationTimingMarker(kind: route.timingKind))
    }
}

/// The app's top-level sections, the destinations of the new-tab menu.
enum AppSection: CaseIterable {
    case home, subscriptions, search, library, sources, settings

    var title: String {
        switch self {
        case .home: "Home"
        case .subscriptions: "Subscriptions"
        case .search: "Search"
        case .library: "Library"
        case .sources: "Sources"
        case .settings: "Settings"
        }
    }
}

/// A section's page. `RouteContent` shows it in a tab, and
/// `SectionPreparation` lays the same page out off screen ahead of time.
@MainActor
struct SectionPage: View {
    let section: AppSection
    let browserToolbar: BrowserToolbarContext?
    /// The section's own content has been built. Until then its first frame is
    /// a light skeleton (the title and placeholder rows): building a section
    /// (its navigation stack, list or form, and rows) costs hundreds of
    /// milliseconds per new tab, which the first frame must not wait for.
    /// Tabs stay mounted, so this happens once per tab.
    @State private var built = false

    @ViewBuilder
    var body: some View {
        if built {
            content
        } else {
            SectionSkeleton(title: section.title)
                .onAppear {
                    // After the skeleton's frame has been committed.
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { built = true }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch section {
        case .home: HomeView(browserToolbar: browserToolbar)
        case .subscriptions: SubscriptionsView(browserToolbar: browserToolbar)
        case .search: SearchView(browserToolbar: browserToolbar)
        case .library: LibraryView(browserToolbar: browserToolbar)
        case .sources: SourcesView(browserToolbar: browserToolbar)
        case .settings:
            NavigationStack {
                AppSettingsView(browserToolbar: browserToolbar)
            }
        }
    }
}

/// Makes the first opening of every section as fast as the next ones.
///
/// The first time a view type is drawn costs far more than later times
/// (SwiftUI reflects over each new type), which made a section's first
/// opening take several hundred milliseconds. Right after the interface's first
/// frame, each section's page is laid out once off screen
/// (`browserPageOffscreen`: never visible, no input, not in the accessibility
/// tree, and its once-visible work, such as loading a feed, doesn't start), at
/// background priority and one section per frame, so the user who taps at
/// once is helped too. It continues after the user's first navigation (the
/// sections not yet opened still benefit) and does nothing while the device
/// is saving energy.
@MainActor
struct SectionPreparation: View {
    /// Whether non-urgent work should wait (saving energy, running hot); then
    /// nothing is prepared. Set from the app's background-work policy.
    static var defersWork: @MainActor () -> Bool = { false }
    /// The pause between sections: one frame's layout each, then the main
    /// thread is free again.
    private static let step: Duration = .milliseconds(50)
    /// How many sections have been laid out, for `SectionPreparationMarker`.
    static let prepared = SectionPreparationProgress()

    @State private var preparing: AppSection?

    var body: some View {
        ZStack {
            if let preparing {
                SectionPage(section: preparing, browserToolbar: nil)
                    .browserPageOffscreen()
            }
        }
        .task(priority: .background) { await prepareAll() }
        .background(SectionPreparationMarker())
    }

    private func prepareAll() async {
        do {
            for section in AppSection.allCases {
                guard !Self.defersWork() else { break }
                preparing = section
                try await Task.sleep(for: Self.step)
                Self.prepared.count += 1
            }
        } catch {
            // Cancelled with the window.
        }
        preparing = nil
    }
}

@MainActor
struct LoadingErrorView: View {
    let message: String
    var retry: (() -> Void)?
    var body: some View {
        ContentUnavailableView {
            Label("Something went wrong", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
        } description: {
            Text(message)
                .foregroundStyle(.secondary)
        } actions: {
            if let retry { Button("Try again", action: retry) }
        }
    }
}

/// Stands in for a section whose data is still loading: an indeterminate
/// spinner and what is being loaded. Never a fake value.
@MainActor
struct SectionLoadingPlaceholder: View {
    let title: String
    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(title).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
    }
}

/// A section's first frame: its title and placeholder rows, drawn at once
/// while the section's own content is built.
@MainActor
struct SectionSkeleton: View {
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.largeTitle.bold())
            ForEach(0..<6, id: \.self) { _ in
                HStack(spacing: 12) {
                    LoadingPlaceholder(width: 120, height: 68, cornerRadius: 8)
                    VStack(alignment: .leading, spacing: 6) {
                        LoadingPlaceholder(height: 14)
                        LoadingPlaceholder(width: 140, height: 12)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityLabel("Loading \(title)")
    }
}
