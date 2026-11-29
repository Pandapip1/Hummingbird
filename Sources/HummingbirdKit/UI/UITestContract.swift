/// Names the app and its UI tests share. The UI test targets compile this
/// file too (project.yml), so a scene or identifier that is renamed or
/// removed breaks the tests' build instead of failing them at run time.

/// One piece of UI shown on its own instead of the app
/// (`HUMMINGBIRD_DEBUG_SCENE`, see `DebugSceneSelection`).
enum DebugScene: String, CaseIterable, Sendable {
    /// A player with a generated clip, playing, that can go full screen.
    case playerFullscreen = "player-fullscreen"
    /// Generated WebM over the plugin media proxy (debug builds).
    case playerWebMDash = "player-webm-dash"
    /// The player controls over a model with a fixed position.
    case playerSeek = "player-seek"
    /// An install preview with many allowed URLs.
    case installPreview = "install-preview"
    /// A plugin's web sign-in page as the identity provider sees it (debug builds).
    case signInProbe = "sign-in-probe"
    /// One script run through the plugin host this platform uses (its own process where there
    /// is one), with the result shown and logged as `plugin_host_probe`.
    case pluginHost = "plugin-host"

    static let environmentKey = "HUMMINGBIRD_DEBUG_SCENE"
}

/// A page a timing launch opens, the way a tap would, once the app has
/// prepared its sections (`HUMMINGBIRD_TIMING_ROUTE`, see `TimingLaunch`).
/// Its time to first display is written to `resultFileName` in the caches
/// directory of the launch's isolated data root, so it can be measured on a device or a Mac without
/// UI automation.
enum TimingRoute: String, CaseIterable, Sendable {
    case home, subscriptions, search, library, sources, settings
    /// Pages opened from a card, seeded with what the card knows.
    case channel, playlist, content

    static let environmentKey = "HUMMINGBIRD_TIMING_ROUTE"
    static let resultFileName = "ttfd-result.txt"
}

/// Accessibility identifiers UI tests find elements by.
enum UITestIdentifier {
    static func installPreviewURL(_ index: Int) -> String { "install-preview-url-\(index)" }
    static let pluginHostResult = "plugin-host-result"
}
