import Foundation
import XCTest
@testable import WhaleMusic
import WhaleCoreBindings

final class WhaleMusicTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhaleMusicTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTrack(
        uid: String,
        pluginId: String = "wy",
        rawId: String? = nil,
        title: String = "测试歌曲",
        artist: String = "测试歌手",
        album: String? = "测试专辑",
        durationSec: Double? = 180,
        artworkUrl: String? = nil,
        extraJson: String = "{}"
    ) -> FfiTrack {
        FfiTrack(
            uid: uid,
            pluginId: pluginId,
            rawId: rawId ?? uid,
            title: title,
            artist: artist,
            album: album,
            durationSec: durationSec,
            artworkUrl: artworkUrl,
            extraJson: extraJson
        )
    }

    private func makeSheet(
        pluginId: String = "wy",
        rawId: String = "sheet-1",
        title: String = "测试歌单",
        tracks: [FfiTrack] = []
    ) -> FfiMusicSheet {
        FfiMusicSheet(
            pluginId: pluginId,
            rawId: rawId,
            title: title,
            artist: nil,
            coverUrl: nil,
            description: nil,
            playCount: nil,
            tracks: tracks,
            extraJson: "{\"id\":\"\(rawId)\"}"
        )
    }

    // MARK: - FFI Roundtrip

    func testFfiEnginePingAndVersion() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = try FfiWhaleEngine(dataDir: tempDir.path)
        let pong = engine.ping()
        let ver = engine.version()

        XCTAssertFalse(pong.isEmpty)
        XCTAssertFalse(ver.isEmpty)
    }

    func testEngineWithSecretKeyPersistsEncryptedUserVars() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let key = String(repeating: "a1", count: 32)
        let engine = try FfiWhaleEngine.newWithSecretKey(dataDir: tempDir.path, secretKeyHex: key)
        XCTAssertFalse(engine.version().isEmpty)

        // A cookie saved under a secret key must round-trip through the encrypted column.
        try engine.setPluginUserVars(pluginId: "wy", vars: ["cookie": "MUSIC_U=demo-value"])
        let plugins = try engine.listPlugins()
        let wy = plugins.first { $0.id == "wy" }
        XCTAssertEqual(wy?.userVarsValues["cookie"], "MUSIC_U=demo-value")

        // Reopening with the same key must still decrypt the stored cookie.
        let reopened = try FfiWhaleEngine.newWithSecretKey(dataDir: tempDir.path, secretKeyHex: key)
        let reopenedWy = try reopened.listPlugins().first { $0.id == "wy" }
        XCTAssertEqual(reopenedWy?.userVarsValues["cookie"], "MUSIC_U=demo-value")
    }

    func testLxSourceInstallPrioritySettingsAndPlaylistRoundtrip() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = try FfiWhaleEngine(dataDir: tempDir.path)

        // Built-in platforms (`wy`, `tx`) are registered on startup.
        let initialPlugins = try engine.listPlugins()
        XCTAssertTrue(initialPlugins.contains(where: { $0.id == "wy" && $0.sourceKind == "builtin_platform" }))
        XCTAssertTrue(initialPlugins.contains(where: { $0.id == "tx" && $0.sourceKind == "builtin_platform" }))

        // Minimal LX custom source script exercising `inited` and `musicUrl`.
        let lxCode = """
        /**
         * @name TestMockLX
         * @version 1.0.0
         * @author WhaleTest
         */
        const { EVENT_NAMES, on, send } = globalThis.lx;
        on(EVENT_NAMES.request, async ({ source, action, info }) => {
          if (action === "musicUrl") {
            return "https://example.com/" + source + "/" + info.musicInfo.songmid + ".mp3";
          }
          return null;
        });
        send(EVENT_NAMES.inited, {
          openDevTools: false,
          sources: {
            wy: { name: "网易云音乐", type: "music", actions: ["musicUrl"], qualitys: ["128k", "320k"] },
            tx: { name: "QQ音乐", type: "music", actions: ["musicUrl"], qualitys: ["128k", "320k"] }
          }
        });
        """

        let meta = try await engine.installPluginFromCode(code: lxCode, srcUrl: nil)
        XCTAssertEqual(meta.name, "TestMockLX")
        XCTAssertEqual(meta.sourceKind, "lx_source")
        XCTAssertEqual(meta.lxSupportedPlatforms, ["tx", "wy"])
        XCTAssertTrue(meta.enabled)

        try engine.reorderLxSources(orderedIds: [meta.id])

        // Debug invocation against LX custom source
        let debugRes = try await engine.debugPlugin(
            pluginId: meta.id,
            method: "musicUrl",
            argsJson: "[\"wy\", {\"type\":\"320k\",\"musicInfo\":{\"songmid\":\"track-1\"}}]"
        )
        XCTAssertTrue(debugRes.ok)
        XCTAssertTrue(debugRes.rawJson?.contains("https://example.com/wy/track-1.mp3") == true)

        // Settings roundtrip including the cache-limit fields added to the UniFFI record.
        var settings = try engine.getSettings()
        settings.preferredQuality = .super
        settings.writeSiblingLrc = false
        settings.streamCacheLimitMode = .count
        settings.streamCacheMaxTracks = 200
        try engine.saveSettings(settings: settings)
        let reloadedSettings = try engine.getSettings()
        XCTAssertEqual(reloadedSettings.preferredQuality, .super)
        XCTAssertFalse(reloadedSettings.writeSiblingLrc)
        XCTAssertEqual(reloadedSettings.streamCacheLimitMode, .count)
        XCTAssertEqual(reloadedSettings.streamCacheMaxTracks, 200)

        // Playlist roundtrip with canonical `wy` track
        let track = makeTrack(uid: "wy:track-1", rawId: "track-1", title: "Test Song", artist: "Test Artist")
        let playlist = try engine.createPlaylist(name: "Favorites Mix")
        try engine.addTracksToPlaylist(playlistId: playlist.id, tracks: [track])
        let playlistTracks = try engine.getPlaylistTracks(playlistId: playlist.id)
        XCTAssertEqual(playlistTracks.count, 1)
        XCTAssertEqual(playlistTracks[0].uid, track.uid)
    }

    func testBatchFavoritesAndPlaylistRemovalRoundtrip() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = try FfiWhaleEngine(dataDir: tempDir.path)
        // Distinct title/artist pairs: core dedups playlist entries by song identity, so identical
        // metadata would collapse into a single row and mask the removal assertions.
        let tracks = (1...3).map {
            makeTrack(
                uid: "wy:batch-\($0)",
                rawId: "batch-\($0)",
                title: "批量测试歌曲\($0)",
                artist: "批量测试歌手\($0)"
            )
        }

        // Core counts only the rows it actually inserted, which must match what the store holds.
        let added = try engine.addFavoritesBatch(tracks: tracks)
        XCTAssertEqual(added, 3)
        XCTAssertEqual(try engine.listFavorites().count, 3)
        // Re-adding the same uids must be a no-op because favorites are unique by uid.
        XCTAssertEqual(try engine.addFavoritesBatch(tracks: tracks), 0)
        XCTAssertEqual(try engine.listFavorites().count, 3)

        let removed = try engine.removeFavoritesBatch(trackUids: [tracks[0].uid, tracks[1].uid])
        XCTAssertEqual(removed, 2)
        XCTAssertEqual(try engine.listFavorites().count, 1)

        let playlist = try engine.createPlaylist(name: "批量移除测试")
        try engine.addTracksToPlaylist(playlistId: playlist.id, tracks: tracks)
        XCTAssertEqual(try engine.getPlaylistTracks(playlistId: playlist.id).count, 3)
        XCTAssertEqual(try engine.removeTracksFromPlaylist(playlistId: playlist.id, trackUids: [tracks[2].uid]), 1)
        XCTAssertEqual(try engine.getPlaylistTracks(playlistId: playlist.id).count, 2)

        // `getTrack` must resolve a stored track so download tasks can map back to the online song.
        let stored = try engine.getTrack(trackUid: tracks[0].uid)
        XCTAssertEqual(stored?.uid, tracks[0].uid)
    }

    // MARK: - Lyric Synchronization

    func testLyricLineTimeIndexing() {
        let lines = [
            FfiLyricLine(timeMs: 1_000, text: "Line 1", translation: "第一行"),
            FfiLyricLine(timeMs: 4_500, text: "Line 2", translation: "第二行"),
            FfiLyricLine(timeMs: 10_000, text: "Line 3", translation: nil)
        ]

        XCTAssertNil(LyricTimeIndex.activeLineIndex(in: [], atTimeMs: 2_000))
        XCTAssertNil(LyricTimeIndex.activeLineIndex(in: lines, atTimeMs: 500))
        XCTAssertEqual(LyricTimeIndex.activeLineIndex(in: lines, atTimeMs: 1_000), 0)
        XCTAssertEqual(LyricTimeIndex.activeLineIndex(in: lines, atTimeMs: 4_499), 0)
        XCTAssertEqual(LyricTimeIndex.activeLineIndex(in: lines, atTimeMs: 4_500), 1)
        XCTAssertEqual(LyricTimeIndex.activeLineIndex(in: lines, atTimeMs: 9_999), 1)
        XCTAssertEqual(LyricTimeIndex.activeLineIndex(in: lines, atTimeMs: 25_000), 2)
    }

    func testLyricLineTimeIndexingWithOffsetAndLead() {
        let lines = [
            FfiLyricLine(timeMs: 1_000, text: "A", translation: nil),
            FfiLyricLine(timeMs: 3_000, text: "B", translation: nil)
        ]

        // A positive offset (lyrics earlier) advances the highlighted line.
        XCTAssertEqual(LyricTimeIndex.activeLineIndex(in: lines, atTimeMs: 2_000, leadMs: 1_500), 1)
        // A negative offset (lyrics later) holds the previous line.
        XCTAssertEqual(LyricTimeIndex.activeLineIndex(in: lines, atTimeMs: 3_200, leadMs: -1_000), 0)
        // A large negative offset must clamp instead of wrapping around on UInt64.
        XCTAssertNil(LyricTimeIndex.activeLineIndex(in: lines, atTimeMs: 100, leadMs: -5_000))
        // The 120 ms lead used by playback makes the highlight land with the vocal onset.
        XCTAssertEqual(LyricTimeIndex.activeLineIndex(in: lines, atTimeMs: 2_900, leadMs: 120), 1)
    }

    func testLyricSizeLevelScaling() {
        XCTAssertEqual(LyricSizeLevel.allCases.count, 4)
        for level in LyricSizeLevel.allCases {
            XCTAssertGreaterThan(level.activeFontSize, level.baseFontSize)
            XCTAssertGreaterThanOrEqual(level.translationFontSize, 11)
        }
        // Levels must increase monotonically so the picker reads 小 → 特大.
        let sizes = LyricSizeLevel.allCases.map(\.baseFontSize)
        XCTAssertEqual(sizes, sizes.sorted())
    }

    // MARK: - Aggregation & Dedup Rules

    func testCrossSourceDedupKeyIgnoresFeaturingArtistsAndWhitespace() {
        let a = makeTrack(uid: "wy:1", title: "晴天", artist: "周杰伦 / 温岚")
        let b = makeTrack(uid: "tx:2", title: " 晴天 ", artist: "周杰伦、派伟俊")
        XCTAssertEqual(TrackListLogic.dedupKey(a), TrackListLogic.dedupKey(b))
        XCTAssertNotEqual(a.uid, b.uid)

        let different = makeTrack(uid: "wy:3", title: "晴天", artist: "陈奕迅")
        XCTAssertNotEqual(TrackListLogic.dedupKey(a), TrackListLogic.dedupKey(different))
    }

    func testAppendUniqueSkipsBothUidAndTitleArtistDuplicates() {
        var existing: [FfiTrack] = []
        var uids = Set<String>()
        var keys = Set<String>()

        let first = makeTrack(uid: "wy:1", title: "晴天", artist: "周杰伦")
        let sameUid = makeTrack(uid: "wy:1", title: "晴天", artist: "周杰伦")
        let sameSongOtherSource = makeTrack(uid: "tx:2", title: "晴天", artist: "周杰伦")
        let newSong = makeTrack(uid: "kg:3", title: "七里香", artist: "周杰伦")

        XCTAssertEqual(TrackListLogic.appendUnique([first], to: &existing, seenUids: &uids, seenKeys: &keys), 1)
        XCTAssertEqual(
            TrackListLogic.appendUnique(
                [sameUid, sameSongOtherSource, newSong],
                to: &existing,
                seenUids: &uids,
                seenKeys: &keys
            ),
            1
        )
        XCTAssertEqual(existing.map(\.uid), ["wy:1", "kg:3"])
    }

    func testVisibleTracksAppliesFilterThenSort() {
        let tracks = [
            makeTrack(uid: "1", title: "B 歌", artist: "歌手乙", album: "专辑一"),
            makeTrack(uid: "2", title: "A 歌", artist: "歌手甲", album: "专辑二"),
            makeTrack(uid: "3", title: "C 歌", artist: "歌手丙", album: "专辑一")
        ]

        XCTAssertEqual(TrackListLogic.visible(tracks, query: "", sort: .default).map(\.uid), ["1", "2", "3"])
        XCTAssertEqual(TrackListLogic.visible(tracks, query: "", sort: .reverse).map(\.uid), ["3", "2", "1"])
        XCTAssertEqual(TrackListLogic.visible(tracks, query: "", sort: .title).map(\.uid), ["2", "1", "3"])

        // Filtering matches title, artist, and album case-insensitively.
        XCTAssertEqual(TrackListLogic.visible(tracks, query: "专辑一", sort: .default).map(\.uid), ["1", "3"])
        XCTAssertEqual(TrackListLogic.visible(tracks, query: "歌手甲", sort: .default).map(\.uid), ["2"])
        XCTAssertTrue(TrackListLogic.visible(tracks, query: "不存在", sort: .default).isEmpty)
    }

    func testSearchResultPagingDedupByPrimaryKey() {
        // 调用实际分页合并逻辑，覆盖同标识改名、跨源别名和同页重复。
        let tracks = [makeTrack(uid: "wy:1", title: "夜曲", artist: "甲")]
        let nextPage = [
            makeTrack(uid: "wy:1", title: "改名"),
            makeTrack(uid: "tx:2", title: "夜 曲（现场）", artist: "甲 feat. 乙"),
            makeTrack(uid: "tx:3", title: "夜曲", artist: "乙"),
            makeTrack(uid: "kg:4", title: "夜曲", artist: "乙、甲")
        ]
        let merged = AppState.mergeSearch(tracks, nextPage, id: \.uid) {
            AppState.searchMusicKey($0.title, $0.artist)
        }
        XCTAssertEqual(merged.map(\.uid), ["wy:1", "tx:3"])
    }

    @MainActor
    func testSearchEditsInvalidatePagesAndPendingRetry() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(dataDir: dir, enableSystemOverlays: false)
        state.searchQuery = "甲"
        state.searchTracks = [makeTrack(uid: "wy:1")]
        state.searchCanLoadMore = true
        state.searchRetryPage = 2
        state.isSearching = true
        // 改回同一个词也必须重新提交，不能沿用旧页或旧加载标记。
        state.searchQuery = "乙"
        state.searchQuery = "甲"
        XCTAssertFalse(state.isSearching)
        XCTAssertTrue(state.searchTracks.isEmpty)
        XCTAssertNil(state.searchRetryPage)
        XCTAssertFalse(state.searchCanLoadMore)
        state.searchCanLoadMore = true
        state.searchType = .artist
        XCTAssertFalse(state.searchCanLoadMore)
        state.searchCanLoadMore = true
        state.searchSortSource = "tx"
        XCTAssertFalse(state.searchCanLoadMore)
    }

    @MainActor
    func testSearchHistoryKeepsNewestTwelveUnique() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        state.searchHistory = []

        for index in 1...14 {
            state.recordSearchHistory("关键词\(index)")
        }
        XCTAssertEqual(state.searchHistory.count, 12)
        XCTAssertEqual(state.searchHistory.first, "关键词14")
        XCTAssertFalse(state.searchHistory.contains("关键词1"))

        // Re-searching an existing keyword moves it to the front without growing the list.
        state.recordSearchHistory("关键词10")
        XCTAssertEqual(state.searchHistory.first, "关键词10")
        XCTAssertEqual(state.searchHistory.count, 12)

        state.clearSearchHistory()
        XCTAssertTrue(state.searchHistory.isEmpty)
    }

    // MARK: - Queue & Loop Mode

    func testLoopModeCyclesThroughFourModes() {
        var mode = LoopMode.list
        var visited: [LoopMode] = [mode]
        for _ in 0..<3 {
            mode = mode.next()
            visited.append(mode)
        }
        XCTAssertEqual(visited, [.list, .single, .sequence, .shuffle])
        XCTAssertEqual(mode.next(), .list)
        XCTAssertEqual(LoopMode.allCases.count, 4)
        // Raw values must match the HarmonyOS LOOP_* constants so persisted state stays portable.
        XCTAssertEqual(LoopMode.sequence.rawValue, 0)
        XCTAssertEqual(LoopMode.single.rawValue, 1)
        XCTAssertEqual(LoopMode.list.rawValue, 2)
        XCTAssertEqual(LoopMode.shuffle.rawValue, 3)
    }

    @MainActor
    func testQueueInsertionAndRemovalSemantics() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        state.clearQueue()
        XCTAssertTrue(state.queue.isEmpty)
        XCTAssertNil(state.currentIndex)

        let a = makeTrack(uid: "wy:a", title: "A")
        let b = makeTrack(uid: "wy:b", title: "B")
        let c = makeTrack(uid: "wy:c", title: "C")

        state.playTrack(a, inList: [a, b])
        XCTAssertEqual(state.queue.map(\.uid), ["wy:a", "wy:b"])
        XCTAssertEqual(state.currentIndex, 0)

        // `enqueueNext` inserts directly after the current track.
        state.enqueueNext(c)
        XCTAssertEqual(state.queue.map(\.uid), ["wy:a", "wy:c", "wy:b"])

        // Removing a row before the current one must shift the index so the same song keeps playing.
        state.currentIndex = 2
        state.removeFromQueue(at: 0)
        XCTAssertEqual(state.queue.map(\.uid), ["wy:c", "wy:b"])
        XCTAssertEqual(state.currentIndex, 1)

        // Appending to the queue skips tracks already present.
        XCTAssertEqual(state.addTracksToQueue([b, makeTrack(uid: "wy:d", title: "D")]), 1)
        XCTAssertEqual(state.queue.map(\.uid), ["wy:c", "wy:b", "wy:d"])

        state.clearQueue()
        XCTAssertTrue(state.queue.isEmpty)
        XCTAssertNil(state.currentIndex)
        XCTAssertNil(state.currentTrack)
    }

    @MainActor
    func testAddTracksToQueueStartsPlaybackWhenIdle() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        state.clearQueue()

        let tracks = [makeTrack(uid: "wy:1"), makeTrack(uid: "wy:1"), makeTrack(uid: "wy:2")]
        // Duplicated uids collapse, and an idle player starts playing the selection.
        XCTAssertEqual(state.addTracksToQueue(tracks), 2)
        XCTAssertEqual(state.queue.map(\.uid), ["wy:1", "wy:2"])
        XCTAssertEqual(state.currentIndex, 0)
    }

    @MainActor
    func testSequentialLoopStopsAtQueueEnd() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        state.queue = [makeTrack(uid: "wy:1"), makeTrack(uid: "wy:2")]
        state.currentIndex = 1
        state.loopMode = .sequence

        // Sequential playback must stop at the end of the list instead of wrapping around.
        state.playNext(fromEnd: true)
        XCTAssertEqual(state.currentIndex, 1)
        XCTAssertFalse(state.isPlaying)

        // List loop wraps to the beginning.
        state.loopMode = .list
        state.playNext(fromEnd: true)
        XCTAssertEqual(state.currentIndex, 0)
    }

    // MARK: - Favorites

    @MainActor
    func testFavoritesBatchOptimisticUpdateAndRollback() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        let tracks = [makeTrack(uid: "wy:1"), makeTrack(uid: "wy:2")]

        XCTAssertEqual(state.addFavoritesBatch(tracks), 2)
        XCTAssertTrue(state.favoriteIds.contains("wy:1"))
        XCTAssertEqual(state.favorites.count, 2)

        // Already-favorited tracks are skipped rather than duplicated.
        XCTAssertEqual(state.addFavoritesBatch(tracks), 0)
        XCTAssertEqual(state.favorites.count, 2)

        XCTAssertEqual(state.removeFavoritesBatch(["wy:1"]), 1)
        XCTAssertFalse(state.favoriteIds.contains("wy:1"))
        XCTAssertEqual(state.favorites.count, 1)

        // Removing uids that are not favorited reports zero.
        XCTAssertEqual(state.removeFavoritesBatch(["wy:missing"]), 0)
    }

    // MARK: - Downloads

    func testDownloadTaskStateLabelsAndPlayability() throws {
        let directory = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audio = directory.appendingPathComponent("歌\"曲.flac")
        try Data(repeating: 1, count: 100).write(to: audio)
        XCTAssertEqual(FfiDownloadState.pending.displayName, "等待中")
        XCTAssertEqual(FfiDownloadState.downloading.displayName, "下载中")
        XCTAssertEqual(FfiDownloadState.paused.displayName, "已暂停")
        XCTAssertEqual(FfiDownloadState.completed.displayName, "已完成")
        XCTAssertEqual(FfiDownloadState.failed.displayName, "下载失败")
        XCTAssertEqual(FfiDownloadState.cancelled.displayName, "已取消")

        XCTAssertTrue(FfiDownloadState.pending.isActive)
        XCTAssertTrue(FfiDownloadState.downloading.isActive)
        XCTAssertFalse(FfiDownloadState.paused.isActive)
        XCTAssertFalse(FfiDownloadState.completed.isActive)

        let completed = FfiDownloadTask(
            id: "task-1",
            trackUid: "wy:1",
            title: "晴天",
            artist: "周杰伦",
            album: "叶惠美",
            durationSec: 269,
            artworkUrl: nil,
            quality: .super,
            state: .completed,
            receivedBytes: 100,
            totalBytes: 100,
            tempPath: "/tmp/a.part",
            finalPath: audio.path,
            errorMsg: nil,
            createdAt: 0,
            updatedAt: 0
        )
        XCTAssertTrue(completed.isPlayable)
        let mapped = completed.asPlayableTrack()
        XCTAssertEqual(mapped.pluginId, "local")
        XCTAssertEqual(mapped.rawId, audio.path)
        let extra = try JSONDecoder().decode([String: String].self, from: Data(mapped.extraJson.utf8))
        XCTAssertEqual(extra["localPath"], audio.path)
        XCTAssertEqual(extra["downloadQuality"], FfiAudioQuality.super.rawKey)

        var unfinished = completed
        unfinished.state = .downloading
        XCTAssertFalse(unfinished.isPlayable)
        try Data().write(to: audio)
        XCTAssertFalse(completed.isPlayable)
        unfinished.state = .completed
        unfinished.finalPath = directory.path
        XCTAssertFalse(unfinished.isPlayable)
    }

    @MainActor
    func testDownloadTierStateAndUpgradeRanking() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let audio = tempDir.appendingPathComponent("a.mp3")
        try Data([1]).write(to: audio)
        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        state.downloads = [
            FfiDownloadTask(
                id: "t1", trackUid: "wy:1", title: "晴天", artist: "周杰伦", album: nil,
                durationSec: nil, artworkUrl: nil, quality: .standard, state: .completed,
                receivedBytes: 1, totalBytes: 1, tempPath: "", finalPath: audio.path,
                errorMsg: nil, createdAt: 0, updatedAt: 0
            ),
            FfiDownloadTask(
                id: "t2", trackUid: "wy:1", title: "晴天", artist: "周杰伦", album: nil,
                durationSec: nil, artworkUrl: nil, quality: .super, state: .downloading,
                receivedBytes: 1, totalBytes: 10, tempPath: "", finalPath: nil,
                errorMsg: nil, createdAt: 0, updatedAt: 0
            )
        ]

        XCTAssertEqual(state.downloadState(for: "wy:1", tier: .standard), .completed)
        XCTAssertEqual(state.downloadState(for: "wy:1", tier: .super), .active)
        XCTAssertEqual(state.downloadState(for: "wy:1", tier: .low), .none)
        XCTAssertEqual(state.highestDownloadedTier(for: "wy:1"), .standard)
        XCTAssertEqual(state.completedDownloadCount, 1)
        XCTAssertFalse(AppState.DownloadAction.resume.accepts(state.downloads[0]))
        // 模拟 Finder 移走文件，任务仍为完成态时也应释放对应档位。
        try FileManager.default.moveItem(at: audio, to: tempDir.appendingPathComponent("moved.mp3"))
        XCTAssertEqual(state.downloadState(for: "wy:1", tier: .standard), .none)
        XCTAssertNil(state.highestDownloadedTier(for: "wy:1"))
        XCTAssertEqual(state.completedDownloadCount, 0)
        XCTAssertTrue(AppState.DownloadAction.resume.accepts(state.downloads[0]))

        XCTAssertLessThan(
            TrackListLogic.qualityRank(.standard),
            TrackListLogic.qualityRank(.super)
        )
        XCTAssertEqual(TrackListLogic.qualityRank(.low), 0)
    }

    @MainActor
    func testDownloadProgressEventUpdatesInPlace() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        state.downloads = [
            FfiDownloadTask(
                id: "t1", trackUid: "wy:1", title: "晴天", artist: "周杰伦", album: nil,
                durationSec: nil, artworkUrl: nil, quality: .high, state: .pending,
                receivedBytes: 0, totalBytes: nil, tempPath: "", finalPath: nil,
                errorMsg: nil, createdAt: 0, updatedAt: 0
            )
        ]

        state.handleEngineEvent(.downloadProgress(taskId: "t1", receivedBytes: 512, totalBytes: 1024, speedBps: 128))
        XCTAssertEqual(state.downloads[0].receivedBytes, 512)
        XCTAssertEqual(state.downloads[0].totalBytes, 1024)
        XCTAssertEqual(state.downloads[0].state, .downloading)
        XCTAssertEqual(state.downloadSpeeds["t1"], 128)
        // 重试或取消附近可能迟到旧进度，不能借此重新启动终态任务。
        for status in [FfiDownloadState.cancelled, .paused, .completed, .failed] {
            state.downloads[0].state = status
            state.downloadSpeeds.removeAll()
            state.handleEngineEvent(.downloadProgress(taskId: "t1", receivedBytes: 900, totalBytes: 1024, speedBps: 99))
            XCTAssertEqual(state.downloads[0].state, status)
            XCTAssertEqual(state.downloads[0].receivedBytes, 512)
            XCTAssertNil(state.downloadSpeeds["t1"])
        }
    }

    @MainActor
    func testDownloadBatchCountsAndSelectionBeyondForty() {
        let tasks = (0..<41).map { index in
            FfiDownloadTask(
                id: "t\(index)", trackUid: "wy:\(index)", title: "歌曲", artist: "歌手", album: nil,
                durationSec: nil, artworkUrl: nil, quality: .standard, state: .pending,
                receivedBytes: 0, totalBytes: nil, tempPath: "", finalPath: nil,
                errorMsg: nil, createdAt: 0, updatedAt: 0
            )
        }
        let selection = TrackSelectionModel()
        selection.enter()
        selection.toggleSelectAll(tasks.map(\.id))
        let selected = tasks.filter { selection.isSelected($0.id) }
        XCTAssertEqual(selected.filter(AppState.DownloadAction.pause.accepts).count, 41)
        XCTAssertTrue(selected.filter(AppState.DownloadAction.resume.accepts).isEmpty)

        // 首条已存在，末条在本批内重复提交，另有空结果和失效的完成记录。
        var summary = AppState.DownloadEnqueueSummary(existing: [tasks[0]])
        for task in selected { summary.record(task) }
        summary.record(tasks[40])
        summary.record(nil)
        var missing = tasks[0]
        missing.state = .completed
        summary.record(missing)
        XCTAssertEqual(summary.added, 40)
        XCTAssertEqual(summary.reused, 2)
        XCTAssertEqual(summary.failed, 2)
    }

    func testImportPreservesBothVersionsAndSurvivesCopyFailure() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("ImportedAudio")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("同名.mp3")
        try Data([1]).write(to: source)
        let first = try AppState.stageAudioFile(source, in: staging)
        try Data([2]).write(to: source)
        let second = try AppState.stageAudioFile(source, in: staging)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try AppState.stageAudioFile(source, in: staging), second)
        try FileManager.default.removeItem(at: source)
        XCTAssertThrowsError(try AppState.stageAudioFile(source, in: staging))
        XCTAssertEqual(try Data(contentsOf: first), Data([1]))
        XCTAssertEqual(try Data(contentsOf: second), Data([2]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path).count, 2)
    }

    @MainActor
    func testSequentialScansKeepFullLibraryAndStableIdentifiers() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(dataDir: root, enableSystemOverlays: false)
        let folders = ["MusicBackup", "Music"].map { root.appendingPathComponent($0) }
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // 扫描器支持缺失标签时回退到文件名。
            try Data([1, 2]).write(to: folder.appendingPathComponent("歌手 - 歌名.mp3"))
        }
        var firstID: String?
        for folder in folders + [folders[0]] {
            state.scanLocalDirectory(folder.path)
            for _ in 0..<500 {
                if !state.isScanningLocal { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertFalse(state.isScanningLocal)
            let original = try XCTUnwrap(state.localTracks.first { $0.filePath.hasPrefix(folders[0].path + "/") })
            if let firstID {
                XCTAssertEqual(original.id, firstID)
                XCTAssertEqual(state.localTracks.count, 2)
            } else {
                firstID = original.id
            }
        }
        let items = state.localTracks
        XCTAssertTrue(state.removeLocalTracks(items, deleteFile: false).isEmpty)
        XCTAssertTrue(state.localTracks.isEmpty)
        XCTAssertTrue(items.allSatisfy { FileManager.default.fileExists(atPath: $0.filePath) })

        // 用同名目录模拟无法删除的文件，即使测试进程权限较高也能稳定触发失败。
        for folder in folders { _ = try state.engine.scanLocalDirectory(dirPath: folder.path) }
        state.refreshLocalTracks()
        let restored = state.localTracks
        let blocked = try XCTUnwrap(restored.first)
        try FileManager.default.removeItem(atPath: blocked.filePath)
        try FileManager.default.createDirectory(atPath: blocked.filePath, withIntermediateDirectories: false)
        let failed = state.removeLocalTracks(restored, deleteFile: true)
        XCTAssertEqual(failed, [blocked.asFfiTrack().uid])
        XCTAssertEqual(state.localTracks.map(\.id), [blocked.id])
    }

    @MainActor
    func testDownloadBookmarkMigrationRetainsBothDirectories() throws {
        let root = try makeTempDir()
        let suite = "WhaleMusicBookmarkTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let manager = BookmarkManager(defaults: defaults)
        defer {
            manager.stopAllBookmarks()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let second = root.appendingPathComponent("Second", isDirectory: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        let legacy = try root.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set(legacy, forKey: "whale.bookmark.downloadDir")
        manager.restoreBookmarks()
        try manager.saveDirectory(second, download: true)
        try manager.saveDirectory(second, download: true)
        manager.stopAllBookmarks()
        manager.restoreBookmarks()
        XCTAssertNil(defaults.data(forKey: "whale.bookmark.downloadDir"))
        let records = try XCTUnwrap(defaults.array(forKey: "whale.bookmark.downloadDirs") as? [Data])
        XCTAssertEqual(records.count, 2)
        XCTAssertFalse(manager.needsDownloadAuthorization)
    }

    // MARK: - Settings Read/Write

    func testQualityAndPolicyLabelsAreUnifiedChinese() {
        XCTAssertEqual(FfiAudioQuality.low.displayName, "标准")
        XCTAssertEqual(FfiAudioQuality.standard.displayName, "高品质")
        XCTAssertEqual(FfiAudioQuality.high.displayName, "极高")
        XCTAssertEqual(FfiAudioQuality.super.displayName, "无损")

        XCTAssertEqual(FfiFallbackPolicy.sameSourceQualityFirst.displayName, "同源降低音质")
        XCTAssertEqual(FfiFallbackPolicy.losslessOverOriginal.displayName, "同音质换源")
        XCTAssertEqual(FfiStreamCacheLimitMode.bytes.displayName, "按最大缓存空间")
        XCTAssertEqual(FfiStreamCacheLimitMode.count.displayName, "按最大缓存歌曲数")
    }

    @MainActor
    func testSettingsRoundtripThroughAppState() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        state.settings.preferredQuality = .high
        state.settings.downloadQuality = .super
        state.settings.fallbackPolicy = .losslessOverOriginal
        state.settings.preferLocalPlayback = false
        state.settings.filenameTemplate = "{title} - {artist}.{ext}"
        state.settings.streamCacheLimitMode = .count
        state.settings.streamCacheMaxTracks = 500
        state.saveSettings()

        let reopened = AppState(dataDir: tempDir, enableSystemOverlays: false)
        XCTAssertEqual(reopened.settings.preferredQuality, .high)
        XCTAssertEqual(reopened.settings.downloadQuality, .super)
        XCTAssertEqual(reopened.settings.fallbackPolicy, .losslessOverOriginal)
        XCTAssertFalse(reopened.settings.preferLocalPlayback)
        XCTAssertEqual(reopened.settings.filenameTemplate, "{title} - {artist}.{ext}")
        XCTAssertEqual(reopened.settings.streamCacheLimitMode, .count)
        XCTAssertEqual(reopened.settings.streamCacheMaxTracks, 500)
    }

    func testCacheCapLabelFormatting() {
        XCTAssertEqual(WhaleFormat.cacheCapLabel(bytes: 256 * 1024 * 1024), "256 MB")
        XCTAssertEqual(WhaleFormat.cacheCapLabel(bytes: 1024 * 1024 * 1024), "1 GB")
        XCTAssertEqual(WhaleFormat.cacheCapLabel(bytes: 5 * 1024 * 1024 * 1024), "5 GB")
    }

    // MARK: - Persistence

    func testTrackAndSheetDTORoundtrip() {
        let track = makeTrack(
            uid: "wy:1",
            title: "晴天",
            artist: "周杰伦",
            album: "叶惠美",
            durationSec: 269,
            artworkUrl: "https://example.com/a.jpg",
            extraJson: "{\"songmid\":\"1\"}"
        )
        let restored = TrackDTO(track).toFfi()
        XCTAssertEqual(restored, track)

        let sheet = makeSheet(tracks: [track])
        let restoredSheet = MusicSheetDTO(sheet).toFfi()
        XCTAssertEqual(restoredSheet.title, sheet.title)
        XCTAssertEqual(restoredSheet.tracks, sheet.tracks)
        XCTAssertEqual(restoredSheet.extraJson, sheet.extraJson)
    }

    func testJSONFileStoreRoundtripAndRemoval() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = JSONFileStore()
        let url = dir.appendingPathComponent("nested/payload.json")
        let payload = LastPlaybackPayload(
            track: TrackDTO(makeTrack(uid: "wy:1")),
            queue: [TrackDTO(makeTrack(uid: "wy:1"))],
            queueIndex: 0,
            positionMs: 12_000,
            durationMs: 269_000,
            loopMode: LoopMode.shuffle.rawValue,
            showTranslation: false
        )
        store.write(payload, to: url)

        // The store serializes writes, so an immediate read must see the completed write.
        var loaded: LastPlaybackPayload?
        for _ in 0..<20 where loaded == nil {
            loaded = store.read(LastPlaybackPayload.self, from: url)
            if loaded == nil { Thread.sleep(forTimeInterval: 0.02) }
        }
        XCTAssertEqual(loaded?.queueIndex, 0)
        XCTAssertEqual(loaded?.loopMode, LoopMode.shuffle.rawValue)
        XCTAssertEqual(loaded?.track?.uid, "wy:1")

        store.remove(url)
        var removed = false
        for _ in 0..<20 where !removed {
            removed = store.read(LastPlaybackPayload.self, from: url) == nil
            if !removed { Thread.sleep(forTimeInterval: 0.02) }
        }
        XCTAssertTrue(removed)
    }

    @MainActor
    func testPerCollectionSortPreferencePersistence() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        XCTAssertEqual(state.playlistSortMode(for: "wy:sheet:{}"), .default)

        state.setPlaylistSortMode(.title, for: "wy:sheet:{}")
        state.setPlaylistSortMode(.artist, for: "library:playlist-1")
        XCTAssertEqual(state.playlistSortMode(for: "wy:sheet:{}"), .title)
        XCTAssertEqual(state.playlistSortMode(for: "library:playlist-1"), .artist)

        // Sort preferences are per collection and survive a relaunch.
        let reopened = AppState(dataDir: tempDir, enableSystemOverlays: false)
        XCTAssertEqual(reopened.playlistSortMode(for: "wy:sheet:{}"), .title)
        XCTAssertEqual(reopened.playlistSortMode(for: "library:playlist-1"), .artist)

        // Reverting to the default order drops the stored entry entirely.
        reopened.setPlaylistSortMode(.default, for: "wy:sheet:{}")
        XCTAssertEqual(reopened.playlistSortMode(for: "wy:sheet:{}"), .default)
    }

    @MainActor
    func testLyricPreferencesAndOffsetsPersistPerTrack() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        state.setLyricSizeLevel(.extraLarge)
        state.setShowTranslation(false)

        // Offset is stored per track and only applies to the track that was playing.
        state.queue = [makeTrack(uid: "wy:offset")]
        state.currentIndex = 0
        state.adjustLyricOffset(deltaMs: 500)
        state.adjustLyricOffset(deltaMs: 100)
        XCTAssertEqual(state.lyricOffsetMs, 600)
        XCTAssertEqual(state.lyricOffsetLabel, "快 0.6 秒")

        let reopened = AppState(dataDir: tempDir, enableSystemOverlays: false)
        XCTAssertEqual(reopened.lyricSizeLevel, .extraLarge)
        XCTAssertFalse(reopened.showTranslation)

        // The offset survives a relaunch and is addressed by track uid.
        XCTAssertEqual(reopened.lyricOffset(forTrackUid: "wy:offset"), 600)
        // Another track has no offset of its own.
        XCTAssertEqual(reopened.lyricOffset(forTrackUid: "wy:other"), 0)

        reopened.queue = [makeTrack(uid: "wy:other")]
        reopened.currentIndex = 0
        reopened.lyricOffsetMs = 0
        reopened.adjustLyricOffset(deltaMs: -200)
        XCTAssertEqual(reopened.lyricOffsetMs, -200)
        XCTAssertEqual(reopened.lyricOffsetLabel, "慢 0.2 秒")

        reopened.resetLyricOffset()
        XCTAssertEqual(reopened.lyricOffsetMs, 0)
    }

    @MainActor
    func testLyricOffsetClampedToFifteenSeconds() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        state.queue = [makeTrack(uid: "wy:clamp")]
        state.currentIndex = 0

        state.adjustLyricOffset(deltaMs: 20_000)
        XCTAssertEqual(state.lyricOffsetMs, 15_000)
        state.adjustLyricOffset(deltaMs: -40_000)
        XCTAssertEqual(state.lyricOffsetMs, -15_000)
    }

    // MARK: - Cloud Playlist Cache

    @MainActor
    func testCloudPlaylistCacheReleasesOnPlatformSwitch() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        let sheets = [makeSheet(pluginId: "wy", rawId: "s1", title: "我喜欢")]

        state.saveCachedCloudPlaylists(platformId: "wy", userId: "u1", sheets: sheets)
        XCTAssertEqual(state.cachedCloudPlaylists(platformId: "wy", userId: "u1")?.count, 1)
        // A different account on the same platform must not read the cached list.
        XCTAssertNil(state.cachedCloudPlaylists(platformId: "wy", userId: "u2"))
        XCTAssertNil(state.cachedCloudPlaylists(platformId: "tx", userId: "u1"))

        state.saveCachedCloudSheetDetail(
            platformId: "wy",
            userId: "u1",
            detailKey: "{\"id\":\"s1\"}",
            sheet: makeSheet(pluginId: "wy", rawId: "s1", title: "我喜欢")
        )
        let key = sheets[0].extraJson
        XCTAssertNotNil(state.cachedCloudSheetDetail(platformId: "wy", userId: "u1", detailKey: key))
        XCTAssertNil(state.cachedCloudSheetDetail(platformId: "wy", userId: "u2", detailKey: key))
        XCTAssertNil(state.cachedCloudSheetDetail(platformId: "tx", userId: "u1", detailKey: key))

        // 跨平台公共歌单与个人详情即使共用同一个原始 ID，也不能相互覆盖。
        let publicSheet = makeSheet(pluginId: "tx", rawId: "s1", title: "公开")
        state.openMusicSheet(publicSheet)
        let route = try XCTUnwrap(state.collectionRoute)
        state.savePublicSheet(publicSheet, for: route)
        XCTAssertEqual(state.cachedPublicSheet(route)?.title, "公开")
        XCTAssertEqual(state.cachedCloudSheetDetail(platformId: "wy", userId: "u1", detailKey: key)?.title, "我喜欢")

        // 同平台换号后，即使旧账号的详情晚到也不能写进新账号。
        state.saveCachedCloudPlaylists(platformId: "wy", userId: "u2", sheets: sheets)
        state.saveCachedCloudSheetDetail(platformId: "wy", userId: "u1", detailKey: key, sheet: sheets[0])
        XCTAssertNil(state.cachedCloudSheetDetail(platformId: "wy", userId: "u2", detailKey: key))
        XCTAssertNil(state.cachedCloudSheetDetail(platformId: "wy", userId: "u1", detailKey: key))
        state.saveCachedCloudSheetDetail(platformId: "wy", userId: "u2", detailKey: key, sheet: sheets[0])
        XCTAssertNotNil(state.cachedCloudSheetDetail(platformId: "wy", userId: "u2", detailKey: key))

        // Switching platform or logging out must drop both the list and the detail cache.
        state.releaseCloudPlaylistCache()
        XCTAssertNil(state.cachedCloudPlaylists(platformId: "wy", userId: "u2"))
        XCTAssertNil(state.cachedCloudSheetDetail(platformId: "wy", userId: "u2", detailKey: key))
    }

    @MainActor
    func testCloudCopyOpensLocallyWithNoAccount() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(dataDir: dir, enableSystemOverlays: false)
        // 既有 cloud: 副本沿用原始本地标识，退出账号后仍可打开。
        var copy = try state.engine.createPlaylist(name: "同步副本")
        try state.engine.addTracksToPlaylist(playlistId: copy.id, tracks: [makeTrack(uid: "wy:123")])
        copy.sourceUrl = "cloud:wy:s1"
        state.playlists = [copy]
        state.releaseCloudPlaylistCache()
        XCTAssertNil(state.currentAccount)
        state.openLocalPlaylist(try XCTUnwrap(state.syncedCloudPlaylists.first))
        XCTAssertEqual(state.collectionRoute?.kind, .library)
        XCTAssertEqual(state.collectionRoute?.playlistId, copy.id)
        XCTAssertEqual(state.collectionRoute?.preloaded?.tracks.first?.uid, "wy:123")
    }

    @MainActor
    func testLikedCloudPlaylistsSortFirst() {
        let sheets = [
            makeSheet(rawId: "1", title: "普通歌单"),
            makeSheet(rawId: "2", title: "我喜欢的音乐"),
            makeSheet(rawId: "3", title: "另一个歌单"),
            makeSheet(rawId: "4", title: "我喜欢")
        ]
        let sorted = AppState.sortLikedCloudFirst(sheets)
        XCTAssertEqual(sorted.map(\.rawId), ["2", "4", "1", "3"])
    }

    @MainActor
    func testCustomPlaylistsExcludeCloudMirrors() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        let cloud = try state.engine.createPlaylist(name: "云端镜像")
        state.playlists = [
            FfiPlaylist(id: cloud.id, name: "本地歌单", coverUrl: nil, sourceUrl: nil, sortOrder: 0, trackCount: 0, updatedAt: 0),
            FfiPlaylist(id: "cloud-1", name: "云端镜像", coverUrl: nil, sourceUrl: "cloud:wy:1", sortOrder: 1, trackCount: 0, updatedAt: 0)
        ]
        XCTAssertEqual(state.customPlaylists.map(\.id), [cloud.id])
        XCTAssertEqual(state.syncedCloudPlaylists.map(\.id), ["cloud-1"])
    }

    // MARK: - Platform Identity & Detail Routes

    func testPlatformIdentityMapping() {
        XCTAssertTrue(PlatformIdentity.isBuiltin("wy"))
        XCTAssertTrue(PlatformIdentity.isBuiltin("TX"))
        XCTAssertTrue(PlatformIdentity.isBuiltin("kg"))
        XCTAssertFalse(PlatformIdentity.isBuiltin("kw"))
        XCTAssertFalse(PlatformIdentity.isBuiltin("lx_custom"))

        XCTAssertEqual(PlatformIdentity.displayName("tx"), "QQ音乐")
        XCTAssertEqual(PlatformIdentity.displayName("wy"), "网易云音乐")
        XCTAssertEqual(PlatformIdentity.shortName("kg"), "酷狗")
        XCTAssertEqual(PlatformIdentity.badgeCharacter("kg"), "狗")

        // `kg` has no login support in core, so it must never appear in login menus.
        XCTAssertTrue(PlatformIdentity.loginUnsupportedIds.contains("kg"))
    }

    func testCollectionRouteSortKeyAndIdentity() {
        let sheetRoute = CollectionDetailRoute(
            kind: .cloudSheet,
            pluginId: "wy",
            rawId: "s1",
            title: "歌单",
            coverUrl: nil,
            extraJson: "{\"id\":\"s1\"}",
            playlistId: nil,
            preloaded: nil
        )
        XCTAssertEqual(sheetRoute.sortStorageKey, "wy:cloudSheet:{\"id\":\"s1\"}")
        XCTAssertEqual(sheetRoute.kindLabel, "歌单")

        let libraryRoute = CollectionDetailRoute(
            kind: .library,
            pluginId: "library",
            rawId: "pl-1",
            title: "本地歌单",
            coverUrl: nil,
            extraJson: "{}",
            playlistId: "pl-1",
            preloaded: nil
        )
        XCTAssertEqual(libraryRoute.sortStorageKey, "library:pl-1")
        XCTAssertEqual(libraryRoute.kindLabel, "自建歌单")

        // Two routes addressing the same collection must be equal so SwiftUI keeps one page.
        XCTAssertEqual(sheetRoute, sheetRoute)
        XCTAssertNotEqual(sheetRoute.id, libraryRoute.id)
    }

    func testParsedArtistsSplitsAndAttachesPlatformId() {
        let track = makeTrack(
            uid: "wy:1",
            artist: "周杰伦 / 温岚",
            extraJson: "{\"singerMid\":\"0025NhlN1yRbqH\"}"
        )
        let parsed = AppState.parsedArtists(of: track)
        XCTAssertEqual(parsed.map(\.name), ["周杰伦", "温岚"])
        XCTAssertEqual(parsed[0].id, "0025NhlN1yRbqH")
        XCTAssertTrue(parsed[1].id.isEmpty)

        let unknown = makeTrack(uid: "wy:2", artist: "未知歌手")
        XCTAssertTrue(AppState.parsedArtists(of: unknown).isEmpty)
    }

    func testExtraJsonIdExtractionToleratesNumbers() {
        let payload = AppState.jsonObject("{\"albumMid\": 12345, \"albumId\": \"\"}")
        XCTAssertEqual(AppState.firstNonEmpty(payload["albumId"], payload["albumMid"]), "12345")
        XCTAssertEqual(AppState.firstNonEmpty(payload["missing"]), "")
    }

    // MARK: - Navigation

    @MainActor
    func testNavigationGlobalSearchAndBrandIconFactory() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        XCTAssertEqual(state.selectedDestination, .discover)
        XCTAssertFalse(state.isGlobalSearchActive)

        state.activateGlobalSearch()
        XCTAssertTrue(state.isGlobalSearchActive)

        state.openSettings(tab: .playback)
        XCTAssertEqual(state.selectedDestination, .settings)
        XCTAssertEqual(state.selectedSettingsTab, .playback)
        XCTAssertFalse(state.isGlobalSearchActive)

        let iconImage = WhaleDockIconFactory.makeIconImage(pixelSize: 256)
        XCTAssertEqual(iconImage.size.width, 256)
        XCTAssertEqual(iconImage.size.height, 256)
        XCTAssertGreaterThan(iconImage.representations.count, 0)
    }

    @MainActor
    func testCollectionRouteOpenAndClose() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        XCTAssertNil(state.collectionRoute)

        state.openMusicSheet(makeSheet(pluginId: "wy", rawId: "s1"))
        XCTAssertEqual(state.collectionRoute?.kind, .sheet)
        XCTAssertEqual(state.collectionRoute?.pluginId, "wy")
        state.closeCollection()

        state.openMusicSheet(makeSheet(pluginId: "lx_custom", rawId: "s2"))
        XCTAssertEqual(state.collectionRoute?.kind, .sheet)

        state.closeCollection()
        XCTAssertNil(state.collectionRoute)
    }

    @MainActor
    func testSleepTimerLifecycle() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        XCTAssertEqual(state.sleepTimerMode, .off)
        XCTAssertEqual(state.sleepTimerSummary, "未开启")

        state.setSleepTimerMinutes(30)
        XCTAssertEqual(state.sleepTimerMode, .countdown)
        XCTAssertEqual(state.sleepTimerSelectedMin, 30)
        XCTAssertTrue(state.sleepTimerSummary.hasPrefix("剩余"))

        // Minutes are clamped to the same 1…1440 range the HarmonyOS shell uses.
        state.setSleepTimerMinutes(5000)
        XCTAssertEqual(state.sleepTimerSelectedMin, 1440)
        state.setSleepTimerMinutes(0)
        XCTAssertEqual(state.sleepTimerSelectedMin, 1)

        state.cancelSleepTimer(silent: true)
        XCTAssertEqual(state.sleepTimerMode, .off)
        XCTAssertEqual(state.sleepTimerRemainSec, 0)
        XCTAssertEqual(state.sleepTimerSelectedMin, 0)
    }

    func testSleepTimerClockFormatting() {
        XCTAssertEqual(WhaleFormat.remainClock(0), "00:00")
        XCTAssertEqual(WhaleFormat.remainClock(65), "01:05")
        XCTAssertEqual(WhaleFormat.remainClock(-5), "00:00")
    }

    @MainActor
    func testPlatformSourceScoresIsolationAndReset() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(dataDir: tempDir, enableSystemOverlays: false)
        state.refreshSourceScores()
        XCTAssertEqual(state.platformSourceScores.map(\.platformId), ["wy", "tx", "kg"])

        // 仅展示 LX 音源（不含内置官方直链 wy/tx/kg）
        for group in state.platformSourceScores {
            XCTAssertFalse(group.sources.isEmpty)
            XCTAssertTrue(group.sources.allSatisfy { !["wy", "tx", "kg"].contains($0.sourceId) })
        }

        // 上报某 LX 音源在网易云的播放失败：仅扣减该音源在 wy 的分数，tx 保持不变
        let targetId = try XCTUnwrap(state.platformSourceScores.first(where: { $0.platformId == "wy" })?.sources.first?.sourceId)
        let beforeWy = try XCTUnwrap(state.platformSourceScores.first(where: { $0.platformId == "wy" })?.sources.first(where: { $0.sourceId == targetId })?.totalScore)
        let beforeTx = try XCTUnwrap(state.platformSourceScores.first(where: { $0.platformId == "tx" })?.sources.first(where: { $0.sourceId == targetId })?.totalScore)

        state.engine.reportPlaybackFailure(trackUid: "wy:score_test_1", pluginId: targetId)
        state.refreshSourceScores()

        let afterWy = try XCTUnwrap(state.platformSourceScores.first(where: { $0.platformId == "wy" })?.sources.first(where: { $0.sourceId == targetId })?.totalScore)
        let afterTx = try XCTUnwrap(state.platformSourceScores.first(where: { $0.platformId == "tx" })?.sources.first(where: { $0.sourceId == targetId })?.totalScore)
        XCTAssertLessThan(afterWy, beforeWy)
        XCTAssertEqual(afterTx, beforeTx, accuracy: 0.01)

        // 重置评分后 wy 分数恢复初始基准
        state.resetSourceScores(platformId: "wy")
        let resetWy = try XCTUnwrap(state.platformSourceScores.first(where: { $0.platformId == "wy" })?.sources.first(where: { $0.sourceId == targetId })?.totalScore)
        XCTAssertEqual(resetWy, beforeWy, accuracy: 0.01)
    }
}
