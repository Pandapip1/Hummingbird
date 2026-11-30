import ATAppSync
import XCTest
@testable import HummingbirdKit

final class ModelAndLogicTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    @MainActor
    func testAppStartsWithDurableLocalProfileBeforeLogin() async throws {
        let model = makeTestAppModel()
        XCTAssertFalse(model.localNetworkSync.isEnabled)
        XCTAssertNil(model.profileAccount.account)
        let changes = try XCTUnwrap(model.profileChanges.mutationLog)

        _ = model.library.createPlaylist(name: "Local only")
        await model.profileChanges.flush()

        XCTAssertEqual(changes.pending().last?.collection, HummingbirdProfileSchema.playlist)
    }

    @MainActor
    func testBrowserTabManagementCreatesSelectsAndClosesTabs() {
        let model = makeTestAppModel()
        let home = model.activeTab
        XCTAssertEqual(home.current, .home)
        XCTAssertEqual(home.title, "Home")

        model.openInNewTab(.content(ContentSeed(url: "first")), title: "First")
        let first = model.activeTab
        model.openInNewTab(.content(ContentSeed(url: "second")), title: "Second")
        let second = model.activeTab
        XCTAssertEqual(model.contentTabs.map(\.id), [home.id, first.id, second.id])

        model.activeTabID = first.id
        model.closeTab(first.id)
        XCTAssertEqual(model.contentTabs.map(\.id), [home.id, second.id])
        XCTAssertEqual(model.activeTabID, second.id)
        model.closeTab(second.id)
        XCTAssertEqual(model.activeTabID, home.id)
        model.closeTab(home.id)
        XCTAssertEqual(model.contentTabs.count, 1)
        XCTAssertEqual(model.activeTab.current, .home,
                       "closing the last tab must restore a useful destination")
    }

    @MainActor
    func testLoginRequiredErrorRequestsLoginForItsPlugin() throws {
        let model = makeTestAppModel()

        _ = model.platform.surface(
            try XCTUnwrap(ReportableError(PluginError.loginRequired("Sign in required"))),
            pluginID: "nebula"
        )

        XCTAssertEqual(model.plugins.pendingLogin, "nebula")
    }

    func testLoginBrowserIdentityIncludesOriginatingTab() {
        let firstTab = UUID()
        let secondTab = UUID()

        let first = LoginTarget(pluginID: "nebula", tabID: firstTab)
        let second = LoginTarget(pluginID: "nebula", tabID: secondTab)

        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(first.id, second.id)
    }

    @MainActor
    func testSettingsSubmenuUsesBrowserHistory() {
        let tab = BrowserTab.hummingbirdTab()
        tab.push(.settings, title: "Settings")
        tab.push(.syncSettings, title: "Sync")

        XCTAssertEqual(tab.current, .syncSettings)
        XCTAssertTrue(tab.canGoBack)
        tab.goBack()
        XCTAssertEqual(tab.current, .settings)
        XCTAssertTrue(tab.canGoForward)
        tab.goForward()
        XCTAssertEqual(tab.current, .syncSettings)
    }

    @MainActor
    func testBrowserSessionRestoresEveryTabAndItsHistoryPosition() {
        let firstID = UUID(), secondID = UUID()
        let snapshot = AppPersistenceSnapshot(
            plugins: [], library: .empty, legacyPlaybackQueue: nil, searchHistory: [],
            browserSession: PersistedBrowserSession(
                tabs: [
                    .init(
                        id: firstID, title: "Settings", history: [.home, .settings, .syncSettings],
                        historyIndex: 1
                    ),
                    .init(
                        id: secondID, title: "Search", history: [.search], historyIndex: 0
                    ),
                ],
                activeTabID: secondID
            )
        )

        let model = makeTestAppModel(persistence: snapshot)

        XCTAssertEqual(model.contentTabs.map(\.id), [firstID, secondID])
        XCTAssertEqual(model.activeTabID, secondID)
        XCTAssertEqual(model.contentTabs[0].current, .settings)
        XCTAssertTrue(model.contentTabs[0].canGoBack)
        XCTAssertTrue(model.contentTabs[0].canGoForward)
        model.contentTabs[0].goForward()
        XCTAssertEqual(model.contentTabs[0].current, .syncSettings)
    }

    @MainActor
    func testDynamicTabRestorationClampsHistoryIndexAndReportsMutations() {
        var changes = 0
        let tab = BrowserTab.hummingbirdTab(
            history: [.home, .settings], historyIndex: 99,
            didChange: { changes += 1 }
        )

        XCTAssertEqual(tab.current, .settings)
        tab.goBack()
        tab.goForward()
        tab.reportTitle("Restored")

        XCTAssertEqual(changes, 3)
        XCTAssertEqual(tab.title, "Restored")
    }

    @MainActor
    func testSearchHistoryDeduplicatesLimitsAndPersists() {
        var saved: [[String]] = []
        let history = SearchHistory(limit: 3, load: { ["Existing"] }, save: { saved.append($0) })
        history.record("  first  ")
        history.record("existing")
        history.record("second")
        history.record("third")

        XCTAssertEqual(history.queries, ["third", "second", "existing"])
        history.remove("second")
        XCTAssertEqual(history.queries, ["third", "existing"])
        history.clear()
        XCTAssertEqual(history.queries, [])
        XCTAssertEqual(saved.last, [])
    }

    func testStorageDatabasePersistsAndOverwritesValues() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HummingbirdStorageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("storage.sqlite3")

        do {
            let database = StorageDatabase(url: url, protectedData: UnprotectedDataAvailability(), atRest: testAtRestKeyring)
            XCTAssertNil(database.load(name: "history"))
            XCTAssertTrue(database.save(Data("first".utf8), name: "history"))
            XCTAssertEqual(database.load(name: "history"), Data("first".utf8))
            XCTAssertTrue(database.save(Data("second".utf8), name: "history"))
        }

        let reopened = StorageDatabase(url: url, protectedData: UnprotectedDataAvailability(), atRest: testAtRestKeyring)
        XCTAssertEqual(reopened.load(name: "history"), Data("second".utf8))
    }

    func testStorageBackendImportsLegacyJSON() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HummingbirdStorageMigration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacyURL = directory.appendingPathComponent("history.json")
        try JSONEncoder().encode(["legacy", "value"]).write(to: legacyURL)

        let backend = StorageBackend(directory: directory, queue: nil, protectedData: UnprotectedDataAvailability(), atRest: testAtRestKeyring)
        let imported: [String]? = backend.load([String].self, name: "history")
        XCTAssertEqual(imported, ["legacy", "value"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))

        let database = StorageDatabase(url: directory.appendingPathComponent("storage.sqlite3"), protectedData: UnprotectedDataAvailability(), atRest: testAtRestKeyring)
        let stored = database.load(name: "history").flatMap { try? JSONDecoder().decode([String].self, from: $0) }
        XCTAssertEqual(stored, imported)
    }

    func testStorageBackendReadsFallbackAfterDatabaseFailure() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HummingbirdStorageFallback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // A directory at the database path makes sqlite3_open_v2 fail without
        // making the surrounding storage directory unwritable.
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("storage.sqlite3"),
            withIntermediateDirectories: false
        )

        let backend = StorageBackend(directory: directory, queue: nil, protectedData: UnprotectedDataAvailability(), atRest: testAtRestKeyring)
        backend.save(["newest"], name: "history")
        let loaded: [String]? = backend.load([String].self, name: "history")
        XCTAssertEqual(loaded, ["newest"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("history.json").path))
    }

    func testStorageEncodesOffMainAndPreservesSubmissionOrder() async throws {
        let storage = Storage.inMemory()
        let encoded = expectation(description: "encoded away from main thread")

        struct Value: Encodable, Sendable {
            let number: Int
            let encoded: @Sendable () -> Void
            enum CodingKeys: String, CodingKey { case number }
            func encode(to encoder: Encoder) throws {
                XCTAssertFalse(Thread.isMainThread)
                encoded()
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(number, forKey: .number)
            }
        }

        storage.save(Value(number: 1, encoded: { encoded.fulfill() }), name: "ordered")
        storage.save(Value(number: 2, encoded: {}), name: "ordered")
        await fulfillment(of: [encoded], timeout: 1)
        await storage.flush()

        let restored: [String: Int]? = await storage.load([String: Int].self, name: "ordered")
        XCTAssertEqual(restored?["number"], 2)
    }

    @MainActor
    func testAppModelHydratesFromPreparedSnapshot() throws {
        let video = SavedVideo(try decode(ContentItem.self,
            #"{"contentType":1,"id":{"pluginId":"test","value":"saved"},"name":"Saved","url":"https://test/saved"}"#))
        let snapshot = AppPersistenceSnapshot(
            plugins: [],
            library: LibraryPersistenceSnapshot(
                subscriptions: [], playlists: [], watchLater: [video], history: [],
                feedCache: [:], homeCache: [video]
            ),
            legacyPlaybackQueue: LegacyPlaybackQueue(
                queue: PersistedPlaybackQueue(items: [video], currentID: video.id, repeatMode: .all, nextIndexHint: nil),
                storeName: "playback_queue"
            ),
            searchHistory: ["prepared query"],
            browserSession: nil
        )

        let model = makeTestAppModel(persistence: snapshot)

        XCTAssertEqual(model.library.watchLater, [video])
        XCTAssertEqual(model.library.homeCache, [video])
        XCTAssertEqual(model.activeTabQueue.current, video, "the profile's old queue went to the active tab")
        XCTAssertEqual(model.activeTabQueue.repeatMode, .all)
        XCTAssertEqual(model.searchHistory.queries, ["prepared query"])
    }

    @MainActor
    func testPlaybackQueuePersistsOrderingAndRepeatState() async throws {
        func video(_ name: String) throws -> SavedVideo {
            SavedVideo(try decode(ContentItem.self,
                #"{"contentType":1,"id":{"pluginId":"test","value":"\#(name)"},"name":"\#(name)","url":"https://test/\#(name)"}"#))
        }
        let one = try video("one"), two = try video("two"), three = try video("three")

        let queue = PlaybackQueue()
        queue.beginPlaying(one)
        queue.enqueue(three)
        queue.playNext(two)
        XCTAssertEqual(queue.items.map(\.name), ["one", "two", "three"])
        XCTAssertEqual(queue.advanceAfterPlayback()?.name, "two")
        queue.moveDown(two)
        queue.cycleRepeatMode()

        let restored = PlaybackQueue(restored: queue.persisted)
        XCTAssertEqual(restored.items.map(\.name), ["one", "three", "two"])
        XCTAssertEqual(restored.current?.name, "two")
        XCTAssertEqual(restored.repeatMode, .all)
        XCTAssertEqual(restored.advanceAfterPlayback()?.name, "one")

        let removalQueue = PlaybackQueue()
        removalQueue.beginPlaying(one)
        removalQueue.enqueue(two)
        removalQueue.enqueue(three)
        removalQueue.beginPlaying(two)
        removalQueue.remove(two)
        XCTAssertEqual(removalQueue.advanceAfterPlayback()?.name, "three")
        removalQueue.remove(three)
        XCTAssertNil(removalQueue.advanceAfterPlayback())

        let firstRemoval = PlaybackQueue()
        firstRemoval.beginPlaying(one)
        firstRemoval.enqueue(two)
        firstRemoval.remove(one)
        XCTAssertEqual(firstRemoval.advanceAfterPlayback()?.name, "two")

        let multipleRemoval = PlaybackQueue()
        multipleRemoval.beginPlaying(one)
        multipleRemoval.enqueue(two)
        multipleRemoval.enqueue(three)
        multipleRemoval.beginPlaying(two)
        multipleRemoval.remove(at: IndexSet([0, 1]))
        let restoredRemoval = PlaybackQueue(restored: multipleRemoval.persisted)
        XCTAssertEqual(restoredRemoval.advanceAfterPlayback()?.name, "three")

        let subsequentRemoval = PlaybackQueue()
        subsequentRemoval.beginPlaying(one)
        subsequentRemoval.enqueue(two)
        subsequentRemoval.enqueue(three)
        subsequentRemoval.beginPlaying(two)
        subsequentRemoval.remove(two)
        subsequentRemoval.remove(one)
        XCTAssertEqual(subsequentRemoval.advanceAfterPlayback()?.name, "three")
    }

    func testContentItemToleratesLooseTypes() throws {
        let item = try decode(ContentItem.self, """
        {"contentType":1,"plugin_type":"PlatformVideo","id":{"platform":"P","pluginId":"plug","value":"1"},
         "name":"Hello","url":"https://x/1","datetime":1700000000.0,"duration":"125","viewCount":12.0,
         "thumbnails":{"sources":[{"url":"https://x/a.jpg","quality":1},{"url":"https://x/b.jpg","quality":9}]},
         "author":{"id":{"platform":"P","pluginId":"plug","value":"c"},"name":"Chan","url":"https://x/c","thumbnail":null,"subscribers":"1500"},
         "isLive":false}
        """)
        XCTAssertEqual(item.kind, .video)
        XCTAssertEqual(item.duration, 125)
        XCTAssertEqual(item.viewCount, 12)
        XCTAssertEqual(item.author?.subscribers, 1500)
        XCTAssertEqual(item.thumbnailURL?.absoluteString, "https://x/b.jpg")
        XCTAssertEqual(item.id, "plug|https://x/1")
    }

    func testLossyDecodingSkipsBadItems() throws {
        let payload = try decode(PagerPayload<ContentItem>.self, #"{"pager":1,"hasMore":true,"results":[{"name":"ok","url":"u"},"garbage",{"name":"ok2","url":"u2"}]}"#)
        XCTAssertEqual(payload.results.compactMap { $0.value }.count, 2)
    }

    func testVideoDetailsAndHandles() throws {
        let d = try decode(VideoDetails.self, """
        {"contentType":1,"name":"V","url":"https://x/v","id":{"pluginId":"p","value":"v"},"description":"d","__handle":7,
         "has_getComments":true,
         "video":{"isUnMuxed":true,
           "videoSources":[{"plugin_type":"VideoUrlSource","url":"https://x/v.mp4","height":720,"width":1280,"container":"video/mp4","requestModifier":{"handle":3,"allowByteSkip":false}}],
           "audioSources":[{"plugin_type":"AudioUrlSource","url":"https://x/a.m4a","container":"audio/mp4","bitrate":128000,"language":"en"}]},
         "subtitles":[{"name":"English","url":"https://x/s.vtt","format":"text/vtt"}]}
        """)
        XCTAssertEqual(d.handle, 7)
        XCTAssertTrue(d.hasComments)
        XCTAssertTrue(d.isUnmuxed)
        XCTAssertEqual(d.videoSources.first?.requestModifier?.handle, 3)
        XCTAssertEqual(d.videoSources.first?.requestModifier?.allowByteSkip, false)
        XCTAssertEqual(d.subtitles.count, 1)
    }

    func testPlaybackSelection() throws {
        let d = try decode(VideoDetails.self, """
        {"contentType":1,"name":"V","url":"u","id":{"pluginId":"p","value":"v"},"description":"",
         "video":{"isUnMuxed":true,
           "videoSources":[
             {"plugin_type":"VideoUrlSource","url":"https://x/1080.mp4","height":1080,"container":"video/mp4"},
             {"plugin_type":"VideoUrlSource","url":"https://x/720.mp4","height":720,"container":"video/mp4"},
             {"plugin_type":"VideoUrlSource","url":"https://x/4k.webm","height":2160,"container":"video/webm"}],
           "audioSources":[
             {"plugin_type":"AudioUrlSource","url":"https://x/lo.m4a","container":"audio/mp4","bitrate":64000,"language":"en"},
             {"plugin_type":"AudioUrlSource","url":"https://x/hi.m4a","container":"audio/mp4","bitrate":192000,"language":"en"},
             {"plugin_type":"AudioUrlSource","url":"https://x/op.webm","container":"audio/webm","bitrate":256000,"language":"en"}]}}
        """)
        let options = PlaybackSelector.options(for: d)
        XCTAssertEqual(options.count, 3, "WebM video is offered (remuxed like MP4)")
        XCTAssertTrue(options.allSatisfy { $0.audio?.url == "https://x/hi.m4a" }, "MP4 audio is preferred over WebM")
        XCTAssertEqual(PlaybackSelector.best(options, maxHeight: 1080)?.height, 1080)
        XCTAssertEqual(PlaybackSelector.best(options, maxHeight: 4320)?.height, 1080,
                       "an MP4 file is the default while there is one; WebM is chosen from the menu")
        let webmOnly = options.filter { $0.video.container == "video/webm" }
        XCTAssertEqual(PlaybackSelector.best(webmOnly, maxHeight: 4320)?.height, 2160, "WebM plays when it is all there is")
        XCTAssertEqual(PlaybackSelector.best(options, maxHeight: 720)?.height, 720)
        XCTAssertEqual(PlaybackSelector.best(options, maxHeight: 480)?.height, 720, "falls back to the smallest if all are too tall")
    }

    func testAudioSelectionPrefersViewerLanguageBeforeOriginalTrack() throws {
        let d = try decode(VideoDetails.self, """
        {"contentType":1,"name":"V","url":"u","id":{"pluginId":"p","value":"v"},
         "video":{"isUnMuxed":true,
           "videoSources":[{"plugin_type":"VideoUrlSource","url":"https://x/v.mp4","height":1080,"container":"video/mp4"}],
           "audioSources":[
             {"plugin_type":"AudioUrlSource","url":"https://x/es.m4a","container":"audio/mp4","bitrate":192000,"language":"es","original":true},
             {"plugin_type":"AudioUrlSource","url":"https://x/en-low.m4a","container":"audio/mp4","bitrate":64000,"language":"en"},
             {"plugin_type":"AudioUrlSource","url":"https://x/en-high.m4a","container":"audio/mp4","bitrate":192000,"language":"en"}]}}
        """)
        let audio = try XCTUnwrap(PlaybackSelector.bestAudio(d.audioSources, language: "en-US"))
        XCTAssertEqual(audio.url, "https://x/en-high.m4a")
        XCTAssertEqual(PlaybackSelector.playableAudioSources(d.audioSources).count, 3)
        XCTAssertEqual(PlaybackSelector.audioChoices(d.audioSources).count, 2)
    }

    func testFilesPreferredOverHLSAndHLSUsedWhenAlone() throws {
        let d = try decode(VideoDetails.self, """
        {"contentType":1,"name":"V","url":"u","id":{"pluginId":"p","value":"v"},"description":"",
         "video":{"isUnMuxed":false,"videoSources":[
            {"plugin_type":"VideoUrlSource","url":"https://x/720.mp4","height":720,"container":"video/mp4"},
            {"plugin_type":"HLSSource","url":"https://x/master.m3u8","name":"HLS"}]}}
        """)
        let options = PlaybackSelector.options(for: d)
        XCTAssertEqual(PlaybackSelector.best(options, maxHeight: 1080)?.kind, .progressive)
        let hlsOnly = options.filter { $0.kind == .hls }
        XCTAssertEqual(PlaybackSelector.best(hlsOnly, maxHeight: 1080)?.kind, .hls)
    }

    func testGeneratedPlaybackSelectionOffersWebMAndPrefersMP4() throws {
        let d = try decode(VideoDetails.self, """
        {"contentType":1,"name":"V","url":"u","id":{"pluginId":"p","value":"v"},"description":"",
         "video":{"isUnMuxed":true,"videoSources":[
            {"plugin_type":"DashManifestRawSource","__handle":1,"hasGenerate":true,"height":720,"container":"video/mp4","codec":"avc1.64001f"},
            {"plugin_type":"DashManifestRawSource","__handle":2,"hasGenerate":true,"height":720,"container":"video/mp4","codec":"avc1.64001f"},
            {"plugin_type":"DashManifestRawSource","__handle":3,"hasGenerate":true,"height":1080,"container":"video/mp4","codec":"avc1.640028"},
            {"plugin_type":"DashManifestRawSource","__handle":4,"hasGenerate":true,"height":2160,"container":"video/webm","codec":"vp9"}]}}
        """)
        let options = PlaybackSelector.options(for: d)
        XCTAssertEqual(options.map(\.height).sorted(), [720, 1080, 2160], "generated WebM is offered (remuxed as it is served)")
        XCTAssertTrue(options.allSatisfy { $0.kind == .generated })
        XCTAssertEqual(PlaybackSelector.best(options, maxHeight: 720)?.height, 720)
        XCTAssertEqual(PlaybackSelector.best(options, maxHeight: 4320)?.height, 1080, "MP4 stays the default")
    }

    func testGeneratedPlaybackPairsSeparateGeneratedAudio() throws {
        let d = try decode(VideoDetails.self, """
        {"contentType":1,"name":"V","url":"u","id":{"pluginId":"p","value":"v"},
         "video":{"isUnMuxed":true,
           "videoSources":[{"plugin_type":"DashManifestRawSource","__handle":1,"hasGenerate":true,"height":1080,"container":"video/mp4","codec":"avc1"}],
           "audioSources":[
             {"plugin_type":"DashManifestRawAudioSource","__handle":2,"hasGenerate":true,"container":"audio/mp4","codec":"mp4a","bitrate":128000,"language":"en"},
             {"plugin_type":"DashManifestRawAudioSource","__handle":3,"hasGenerate":true,"container":"audio/mp4","codec":"mp4a","bitrate":192000,"language":"es","original":true}]}}
        """)
        let option = try XCTUnwrap(PlaybackSelector.options(for: d, preferredLanguage: "en-US").first)
        XCTAssertEqual(option.audio?.handle, 2)
        XCTAssertEqual(PlaybackSelector.generatedAudioChoices(in: d.audioSources).count, 2)
    }

    func testGeneratedPlaybackKeepsLanguagesAndDefaultsToViewerLanguage() throws {
        let d = try decode(VideoDetails.self, """
        {"contentType":1,"name":"V","url":"u","id":{"pluginId":"p","value":"v"},
         "video":{"isUnMuxed":false,"videoSources":[
            {"plugin_type":"DashManifestRawSource","__handle":1,"hasGenerate":true,"height":1080,"container":"video/mp4","codec":"avc1","language":"es","original":true},
            {"plugin_type":"DashManifestRawSource","__handle":2,"hasGenerate":true,"height":1080,"container":"video/mp4","codec":"avc1","language":"en"},
            {"plugin_type":"DashManifestRawSource","__handle":3,"hasGenerate":true,"height":720,"container":"video/mp4","codec":"avc1","language":"es","original":true},
            {"plugin_type":"DashManifestRawSource","__handle":4,"hasGenerate":true,"height":720,"container":"video/mp4","codec":"avc1","language":"en"}]}}
        """)
        let options = PlaybackSelector.options(for: d, preferredLanguage: "en-US")
        XCTAssertEqual(options.count, 2)
        XCTAssertTrue(options.allSatisfy { $0.video.language == "en" })
        let selected = try XCTUnwrap(options.first(where: { $0.height == 1080 }))
        XCTAssertTrue(PlaybackSelector.generatedAudioChoices(in: d.audioSources).isEmpty)
        let equivalent = d.videoSources.filter { PlaybackSelector.isSameGeneratedSource($0, as: selected.video) }
        XCTAssertEqual(equivalent.count, 1)
        XCTAssertEqual(equivalent.first?.language, "en")
        var clonedSource = selected.video
        clonedSource.handle = 99
        XCTAssertTrue(PlaybackSelector.isSameGeneratedSource(clonedSource, as: selected.video),
                      "runtime-local handles are not part of source identity")
    }

    func testGeneratedDashTimelineConvertsToSeekableHLS() throws {
        let mpd = """
        <MPD><Period>
          <AdaptationSet contentType="video"><Representation codecs="avc1.64001f" bandwidth="1000000" width="1280" height="720">
            <SegmentTemplate timescale="1000" startNumber="7" initialization="https://grayjay.internal/video/internal/init.mp4" media="https://grayjay.internal/video/internal/segment.mp4?segIndex=$Number$">
              <SegmentTimeline><S t="0" d="2500" r="2"/><S d="1000"/></SegmentTimeline>
            </SegmentTemplate></Representation></AdaptationSet>
          <AdaptationSet contentType="audio"><Representation codecs="mp4a.40.2" bandwidth="128000">
            <SegmentTemplate timescale="1000" startNumber="7" initialization="https://grayjay.internal/audio/internal/init.mp4" media="https://grayjay.internal/audio/internal/segment.mp4?segIndex=$Number$">
              <SegmentTimeline><S t="0" d="2500" r="2"/><S d="1000"/></SegmentTimeline>
            </SegmentTemplate></Representation></AdaptationSet>
        </Period></MPD>
        """
        let playlists = try DashToHLS.convert(mpd, baseURL: "http://127.0.0.1:1234/presentation")
        XCTAssertTrue(playlists.master.contains("CODECS=\"avc1.64001f,mp4a.40.2\""))
        XCTAssertTrue(playlists.master.contains("AUDIO=\"audio\""))
        let video = try XCTUnwrap(playlists.video)
        XCTAssertTrue(video.contains("#EXT-X-MEDIA-SEQUENCE:7"))
        XCTAssertEqual(video.components(separatedBy: "#EXTINF:").count - 1, 4)
        XCTAssertTrue(video.contains("segIndex=7"))
        XCTAssertTrue(video.contains("segIndex=10"))
        XCTAssertTrue(video.hasSuffix("#EXT-X-ENDLIST\n"))
    }

    func testGeneratedAudioOnlyDashConvertsToHLS() throws {
        let mpd = """
        <MPD><Period><AdaptationSet contentType="audio"><Representation codecs="mp4a.40.2" bandwidth="128000">
          <SegmentTemplate timescale="1000" initialization="https://grayjay.internal/audio/internal/init.mp4" media="https://grayjay.internal/audio/internal/segment.mp4?segIndex=$Number$">
            <SegmentTimeline><S d="2000" r="1"/></SegmentTimeline>
          </SegmentTemplate></Representation></AdaptationSet></Period></MPD>
        """
        let playlists = try DashToHLS.convert(mpd, baseURL: "http://127.0.0.1:1234/audio")
        XCTAssertNil(playlists.video)
        XCTAssertNotNil(playlists.audio)
        XCTAssertTrue(playlists.master.contains("/audio.m3u8"))
        XCTAssertEqual(playlists.resources.count, 3)
    }

    func testUMPCacheVersionCleanupRemovesOnlyOlderCacheDirectories() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        for name in ["UMP", "UMP-v1", "UMP-v2", "unrelated"] {
            try FileManager.default.createDirectory(
                at: parent.appendingPathComponent(name), withIntermediateDirectories: true
            )
        }

        try UMPMediaCache.removeObsoleteCacheDirectories(in: parent, keeping: "UMP-v2")

        let remaining = try Set(FileManager.default.contentsOfDirectory(atPath: parent.path))
        XCTAssertEqual(remaining, ["UMP-v2", "unrelated"])
    }

    func testSubtitleParsing() {
        let vtt = "WEBVTT\n\n00:00:01.000 --> 00:00:03.500\nHello <b>world</b>\n\n1\n00:01:02,000 --> 00:01:04,000 align:start\nSecond\nline\n"
        let cues = SubtitleParser.parse(vtt)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].text, "Hello world")
        XCTAssertEqual(cues[0].start, 1.0, accuracy: 0.001)
        XCTAssertEqual(cues[0].end, 3.5, accuracy: 0.001)
        XCTAssertEqual(cues[1].start, 62.0, accuracy: 0.001)
        XCTAssertEqual(cues[1].text, "Second\nline")
    }

    func testSubscriptionMergeOrdersAndDedupes() throws {
        let now = Int(Date().timeIntervalSince1970)
        func item(_ plugin: String, _ name: String, _ offset: Int) throws -> ContentItem {
            try decode(ContentItem.self, #"{"contentType":1,"id":{"pluginId":"\#(plugin)","value":"\#(name)"},"name":"\#(name)","url":"https://\#(plugin)/\#(name)","datetime":\#(now - offset)}"#)
        }
        let merged = SubscriptionFeed.merge([
            try item("a", "Old", 86_400 * 10),
            try item("a", "New", 60),
            try item("b", "New", 3_600),          // same title an hour apart on another plugin: duplicate
            try item("b", "Middle", 86_400 * 3),
        ])
        XCTAssertEqual(merged.map(\.name), ["New", "Middle", "Old"])
        XCTAssertEqual(merged.first?.platformID.pluginId, "a")
    }

    func testFormatting() {
        XCTAssertEqual(Fmt.duration(65), "1:05")
        XCTAssertEqual(Fmt.duration(3_725), "1:02:05")
        XCTAssertEqual(Fmt.count(999), "999")
        XCTAssertEqual(Fmt.count(1_500), "1.5K")
        XCTAssertEqual(Fmt.count(2_500_000), "2.5M")
    }

    func testPluginErrorMapping() throws {
        func map(_ json: String) throws -> PluginError {
            PluginError(payload: try JSONDecoder().decode(PluginError.Payload.self, from: Data(json.utf8)))
        }
        guard case .loginRequired = try map(#"{"type":"ScriptLoginRequiredException","msg":"x"}"#) else { return XCTFail("login") }
        guard case .captchaRequired(let url, _) = try map(#"{"type":"CaptchaRequiredException","url":"https://c"}"#) else { return XCTFail("captcha") }
        XCTAssertEqual(url, "https://c")
        guard case .execution = try map(#"{"type":"WhoKnows","msg":"x"}"#) else { return XCTFail("fallback") }
    }
}
