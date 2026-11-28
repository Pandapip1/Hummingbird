import Foundation
import Network

/// Serves a small fixed plugin over loopback from the UI test runner itself,
/// so tests that need content (a video, a channel, a playlist) don't depend on
/// the network or DNS. The Simulator shares the host's loopback, so the app
/// installs it from `http://127.0.0.1:<port>/TTFDFixture.json`; loopback never
/// needs the local-network permission.
final class FixturePluginServer {
    let port: UInt16
    private let listener: NWListener

    /// Starts listening on a free loopback port and waits until it is ready.
    static func start() throws -> FixturePluginServer {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { connection in serve(connection) }
        listener.start(queue: DispatchQueue(label: "fixture-plugin-server"))
        guard ready.wait(timeout: .now() + 10) == .success, let port = listener.port?.rawValue else {
            listener.cancel()
            throw URLError(.cannotConnectToHost)
        }
        return FixturePluginServer(port: port, listener: listener)
    }

    private init(port: UInt16, listener: NWListener) {
        self.port = port
        self.listener = listener
    }

    var configURL: String { "http://127.0.0.1:\(port)/TTFDFixture.json" }

    func stop() { listener.cancel() }

    /// Answers one request with the file it names, then closes.
    private static func serve(_ connection: NWConnection) {
        connection.start(queue: DispatchQueue(label: "fixture-plugin-connection"))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, _, _ in
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            var port: UInt16 = 0
            if case .hostPort(_, let local)? = connection.currentPath?.localEndpoint { port = local.rawValue }
            let (status, type, body) = response(for: path, port: port)
            var head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.utf8.count)\r\n"
            head += "Connection: close\r\n\r\n"
            connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }

    private static func response(for path: String, port: UInt16) -> (String, String, String) {
        switch path {
        case "/TTFDFixture.json": ("200 OK", "application/json", config(port: port))
        case "/TTFDFixture.js": ("200 OK", "application/javascript", script(port: port))
        default: ("404 Not Found", "text/plain", "not found")
        }
    }

    private static func config(port: UInt16) -> String {
        """
        {
          "name": "TTFD Fixture",
          "description": "Fixed content served from the UI test runner over loopback.",
          "author": "Hummingbird tests",
          "authorUrl": "http://127.0.0.1:\(port)/channel",
          "platformUrl": "http://127.0.0.1:\(port)",
          "sourceUrl": "http://127.0.0.1:\(port)/TTFDFixture.json",
          "scriptUrl": "./TTFDFixture.js",
          "version": 1,
          "id": "hummingbird-ttfd-fixture",
          "allowEval": false,
          "allowUrls": ["127.0.0.1"],
          "packages": [],
          "enableInHome": true,
          "enableInSearch": true,
          "enableInShorts": false
        }
        """
    }

    /// One video, one channel and one playlist on Home; each opens its own page.
    private static func script(port: UInt16) -> String {
        """
        var BASE = "http://127.0.0.1:\(port)";
        var PLUGIN_ID = "hummingbird-ttfd-fixture";
        function pid(value) { return new PlatformID("TTFDFixture", value, PLUGIN_ID); }
        function author() { return new PlatformAuthorLink(pid("channel"), "Fixture Channel", BASE + "/channel", null); }
        function video() {
            return new PlatformVideo({ id: pid("video"), name: "Fixture video", thumbnails: new Thumbnails([]),
                author: author(), datetime: 0, duration: 10, viewCount: 0, url: BASE + "/watch/1", isLive: false });
        }
        function playlist() {
            return new PlatformPlaylist({ id: pid("playlist"), name: "Fixture playlist", author: author(),
                url: BASE + "/playlist/1", videoCount: 1 });
        }
        function channelCard() {
            return new PlatformContent({ id: pid("channel"), name: "Fixture Channel", url: BASE + "/channel" }, 60);
        }
        source.enable = function (conf, settings, savedState) {};
        source.disable = function () {};
        source.getHome = function () { return new ContentPager([video(), channelCard(), playlist()], false); };
        source.search = function (query) { return new ContentPager([video()], false); };
        source.searchSuggestions = function (query) { return []; };
        source.getSearchCapabilities = function () { return { types: [], sorts: [], filters: [] }; };
        source.isChannelUrl = function (url) { return url.indexOf(BASE + "/channel") === 0; };
        source.getChannel = function (url) {
            return new PlatformChannel({ id: pid("channel"), name: "Fixture Channel", thumbnail: "", banner: "",
                subscribers: 0, description: "Fixture", url: BASE + "/channel" });
        };
        source.getChannelContents = function (url) { return new VideoPager([video()], false); };
        source.isPlaylistUrl = function (url) { return url.indexOf(BASE + "/playlist") === 0; };
        source.getPlaylist = function (url) {
            return new PlatformPlaylistDetails({ id: pid("playlist"), name: "Fixture playlist", author: author(),
                url: BASE + "/playlist/1", videoCount: 1, contents: new VideoPager([video()], false) });
        };
        source.isContentDetailsUrl = function (url) { return url.indexOf(BASE + "/watch/") === 0; };
        source.getContentDetails = function (url) {
            return new PlatformVideoDetails({ id: pid("video"), name: "Fixture video", thumbnails: new Thumbnails([]),
                author: author(), datetime: 0, duration: 10, viewCount: 0, url: BASE + "/watch/1", isLive: false,
                description: "Fixture", video: new VideoSourceDescriptor([]) });
        };
        """
    }
}
