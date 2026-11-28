import Foundation

// What the opener of a page already knows about it. A route to a channel,
// playlist or piece of content carries one of these instead of a bare URL, so
// the page can draw it in its first frame (with placeholders for the rest)
// instead of waiting for the plugin. A link typed or pasted by hand knows only
// its URL; a card, a subscription or an author link knows a name and a picture.
//
// Two seeds for the same URL are the same page: equality and hashing use the
// URL only, so history and route matching don't depend on how much the opener
// knew.

/// A channel page's seed.
struct ChannelSeed: Hashable, Sendable {
    let url: String
    var name: String?
    var thumbnail: String?
    var subscribers: Int?

    init(url: String, name: String? = nil, thumbnail: String? = nil, subscribers: Int? = nil) {
        self.url = url
        self.name = name.flatMap { $0.isEmpty ? nil : $0 }
        self.thumbnail = thumbnail
        self.subscribers = subscribers
    }

    /// A channel card.
    init(_ item: ContentItem) {
        self.init(url: item.url, name: item.name, thumbnail: item.thumbnailURL?.absoluteString,
                  subscribers: item.subscribers)
    }

    /// A video's author.
    init(_ author: AuthorLink) {
        self.init(url: author.url, name: author.name, thumbnail: author.thumbnail, subscribers: author.subscribers)
    }

    /// A subscription.
    init(_ subscription: Subscription) {
        self.init(url: subscription.channelURL, name: subscription.name, thumbnail: subscription.thumbnail,
                  subscribers: subscription.subscribers)
    }

    static func == (l: ChannelSeed, r: ChannelSeed) -> Bool { l.url == r.url }
    func hash(into h: inout Hasher) { h.combine(url) }
}

/// A playlist page's seed.
struct PlaylistSeed: Hashable, Sendable {
    let url: String
    var name: String?
    var thumbnail: String?
    var author: String?
    var videoCount: Int?

    init(url: String, name: String? = nil, thumbnail: String? = nil, author: String? = nil, videoCount: Int? = nil) {
        self.url = url
        self.name = name.flatMap { $0.isEmpty ? nil : $0 }
        self.thumbnail = thumbnail
        self.author = author.flatMap { $0.isEmpty ? nil : $0 }
        self.videoCount = videoCount
    }

    /// A playlist card.
    init(_ item: ContentItem) {
        self.init(url: item.url, name: item.name, thumbnail: item.thumbnailURL?.absoluteString,
                  author: item.author?.name, videoCount: item.videoCount)
    }

    static func == (l: PlaylistSeed, r: PlaylistSeed) -> Bool { l.url == r.url }
    func hash(into h: inout Hasher) { h.combine(url) }
}

/// A content (video, post, stream) page's seed: its details URL and, when it
/// was opened from a card, that card's item.
struct ContentSeed: Hashable, Sendable {
    let url: String
    let preview: ContentItem?

    /// A link that only names its URL.
    init(url: String) {
        self.url = url
        self.preview = nil
    }

    /// A card (feed entry, saved video).
    init(_ item: ContentItem) {
        self.url = item.openURL
        self.preview = item
    }

    static func == (l: ContentSeed, r: ContentSeed) -> Bool { l.url == r.url }
    func hash(into h: inout Hasher) { h.combine(url) }
}

extension Route {
    /// The page for a card: its channel, playlist or content, seeded with the card.
    static func page(for item: ContentItem) -> Route {
        switch item.kind {
        case .channel: .channel(ChannelSeed(item))
        case .playlist: .playlist(PlaylistSeed(item))
        default: .content(ContentSeed(item))
        }
    }

    /// The title a tab shows for this route before its page has loaded.
    var seededTitle: String? {
        switch self {
        case .content(let seed): seed.preview.flatMap { $0.name.isEmpty ? nil : $0.name }
        case .channel(let seed): seed.name
        case .playlist(let seed): seed.name
        default: nil
        }
    }
}
