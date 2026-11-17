import Foundation

/// The state of a page that loads from a plugin (a channel, a playlist).
///
/// Every case has something to draw. Until the load finishes the page holds
/// its seed (what the opener already knew), so its first frame is that seed
/// with placeholders, never a spinner on an empty screen and never a wait for
/// the plugin. There is deliberately no seedless "loading" case, and such a
/// page's only initializer takes its seed and starts in `.seeded`, so a page
/// cannot be built that has nothing to show before its data arrives.
enum PagePhase<Seed, Loaded> {
    /// Loading: draw the seed and placeholders.
    case seeded(Seed)
    case loaded(Loaded)
    /// The load failed; shown in place with a retry.
    case failed(Seed, String)

    var loaded: Loaded? {
        if case .loaded(let value) = self { return value }
        return nil
    }
}
