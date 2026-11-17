import XCTest
@testable import HummingbirdKit

/// Routes carry what their opener knew, so a page can draw it in its first frame.
final class RouteSeedTests: XCTestCase {
    private func item(kind contentType: Int, name: String = "Name", url: String = "https://example.com/x") throws -> ContentItem {
        let json = """
            {"contentType": \(contentType), "name": "\(name)", "url": "\(url)",
             "thumbnail": "https://example.com/t.jpg", "videoCount": 12,
             "author": {"name": "Author", "url": "https://example.com/a"}}
            """
        return try JSONDecoder().decode(ContentItem.self, from: Data(json.utf8))
    }

    func testCardsOpenTheirPageWithTheCardAsSeed() throws {
        guard case .channel(let channel) = Route.page(for: try item(kind: 60, name: "A channel")) else {
            return XCTFail("a channel card opens a channel")
        }
        XCTAssertEqual(channel.name, "A channel")
        XCTAssertEqual(channel.thumbnail, "https://example.com/t.jpg")

        guard case .playlist(let playlist) = Route.page(for: try item(kind: 4, name: "A playlist")) else {
            return XCTFail("a playlist card opens a playlist")
        }
        XCTAssertEqual(playlist.name, "A playlist")
        XCTAssertEqual(playlist.author, "Author")
        XCTAssertEqual(playlist.videoCount, 12)

        guard case .content(let content) = Route.page(for: try item(kind: 1, name: "A video")) else {
            return XCTFail("a video card opens content")
        }
        XCTAssertEqual(content.preview?.name, "A video")
        XCTAssertEqual(content.url, "https://example.com/x")
    }

    func testSeedsForTheSameURLAreTheSamePage() throws {
        XCTAssertEqual(Route.channel(ChannelSeed(url: "u")), Route.channel(ChannelSeed(url: "u", name: "Named")))
        XCTAssertEqual(Set([Route.playlist(PlaylistSeed(url: "u")), .playlist(PlaylistSeed(url: "u", name: "N"))]).count, 1)
        XCTAssertNotEqual(Route.channel(ChannelSeed(url: "u")), Route.playlist(PlaylistSeed(url: "u")))
        XCTAssertNil(ChannelSeed(url: "u", name: "").name, "an empty name is unknown, not a title")
    }

    func testPersistedRoutesKeepTheURL() throws {
        let routes: [Route] = [.content(ContentSeed(try item(kind: 1))), .channel(ChannelSeed(url: "c", name: "C")),
                               .playlist(PlaylistSeed(url: "p"))]
        for route in routes {
            XCTAssertEqual(PersistedRoute(route)?.route, route)
        }
    }

    @MainActor
    func testATabTitlesItselfFromTheSeed() throws {
        let tab = BrowserTab.hummingbirdTab()
        tab.push(.channel(ChannelSeed(url: "c", name: "Known channel")))
        XCTAssertEqual(tab.title, "Known channel")
        tab.push(.playlist(PlaylistSeed(url: "p")))
        XCTAssertEqual(tab.title, "Playlist")
    }

    func testEveryRouteKindIsTimed() throws {
        XCTAssertEqual(Route.page(for: try item(kind: 60)).timingKind, "channel")
        XCTAssertEqual(Route.page(for: try item(kind: 4)).timingKind, "playlist")
        XCTAssertEqual(Route.page(for: try item(kind: 1)).timingKind, "content")
    }
}
