import Foundation
import XCTest
@testable import WhaleMusic
import WhaleCoreBindings

/// 用独立数据库、临时静音文件和真实播放器覆盖队列、进度与系统中断的组合路径。
final class PlaybackRegressionTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("WhalePlayback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func track(_ name: String, file: URL? = nil) -> FfiTrack {
        FfiTrack(uid: "local:\(name)", pluginId: "local", rawId: file?.path ?? name,
                 title: name, artist: "测试歌手", album: nil, durationSec: 8, artworkUrl: nil, extraJson: "{}")
    }

    /// 8 kHz 单声道 16 位 PCM。测试不会向用户的输出设备播放可听声音。
    private func writeSilence(to url: URL) throws {
        let bytes = 8 * 8000 * 2
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        append(UInt32(36 + bytes))
        data.append(Data("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(8000))
        append(UInt32(16000))
        append(UInt16(2))
        append(UInt16(16))
        data.append(Data("data".utf8))
        append(UInt32(bytes))
        data.append(Data(count: bytes))
        try data.write(to: url)
    }

    @MainActor
    private func waitForPlayback(_ state: AppState, position: Double = 0) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while !state.isPlaying || state.currentTimeSec < position {
            if let error = state.playbackError { throw NSError(domain: error, code: 1) }
            guard ContinuousClock.now < deadline else {
                XCTFail("等待起播或跳转超时，当前曲目 \(state.currentTrack?.title ?? "空")，进度 \(state.currentTimeSec)")
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    @MainActor
    func testMoveEarlierSongNextDoesNotChangePlayingIdentity() throws {
        let state = AppState(dataDir: try temporaryDirectory(), enableSystemOverlays: false)
        let songs = [track("A"), track("B"), track("C")]
        state.queue = songs
        state.currentIndex = 1
        state.enqueueNext(songs[0])
        XCTAssertEqual(state.queue.map(\.title), ["B", "A", "C"])
        XCTAssertEqual(state.currentTrack?.title, "B")
        state.enqueueNext(songs[1])
        XCTAssertEqual(state.queue.map(\.title), ["B", "A", "C"])
        XCTAssertEqual(state.currentIndex, 0)
        state.clearQueue()
    }

    @MainActor
    func testPeriodicProgressSavedAndExplicitEmptySurvivesHistory() throws {
        let directory = try temporaryDirectory()
        let state = AppState(dataDir: directory, enableSystemOverlays: false)
        let song = track("B")
        state.queue = [song]
        state.currentIndex = 0
        try state.engine.recordPlayHistory(track: song)
        state.updatePlaybackProgress(currentTimeSec: 4.25, durationSec: 8)
        // 等待同一串行存储队列完成第一次周期写入，期间没有暂停和强制保存。
        let snapshot = directory.appendingPathComponent("last_playback.json")
        let deadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: snapshot.path) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        let restored = AppState(dataDir: directory, enableSystemOverlays: false)
        XCTAssertEqual(restored.currentTimeSec, 4.25)
        restored.removeFromQueue(at: 0)
        let cleared = AppState(dataDir: directory, enableSystemOverlays: false)
        XCTAssertFalse(cleared.playHistory.isEmpty)
        XCTAssertTrue(cleared.queue.isEmpty)
        XCTAssertNil(cleared.currentTrack)
    }

    @MainActor
    func testPauseBeforeResolveAndFastSwitchWithRealPlayer() async throws {
        let root = try temporaryDirectory()
        let state = AppState(dataDir: root, enableSystemOverlays: false)
        state.audioPlayer.volume = 0
        defer { state.clearQueue() }
        let first = root.appendingPathComponent("曲目 # 1.wav")
        let second = root.appendingPathComponent("曲目 # 2.wav")
        try writeSilence(to: first)
        try writeSilence(to: second)
        let songs = [track("A", file: first), track("B", file: second)]
        state.playTrack(songs[0], inList: songs)
        state.pausePlayback()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(state.currentSource)
        XCTAssertFalse(state.isPlaying)
        XCTAssertTrue(state.playHistory.isEmpty)
        state.resumePlayback()
        state.playNext()
        try await waitForPlayback(state, position: 0.1)
        XCTAssertEqual(state.currentTrack?.title, "B")
        XCTAssertEqual(state.currentSource?.uri, second.path)
        XCTAssertEqual(state.playHistory.map(\.title), ["B"])
        state.enqueueNext(songs[0])
        XCTAssertEqual(state.currentTrack?.title, "B")
        XCTAssertEqual(state.currentSource?.uri, second.path)
        state.seek(to: 1)
        state.seek(to: 4)
        try await waitForPlayback(state, position: 4)
        state.handleSystemSleep()
        XCTAssertFalse(state.isPlaying)
        state.handleSystemWake()
        try await waitForPlayback(state, position: 4)
        state.handleSystemSleep()
        state.pauseForOutputChange()
        state.handleSystemWake()
        XCTAssertFalse(state.wantsPlayback)
        XCTAssertFalse(state.isPlaying)
        XCTAssertGreaterThanOrEqual(state.currentTimeSec, 4)
    }

    @MainActor
    func testNaturalEndSkipsBrokenTrackAndStopsAtLastSong() async throws {
        let root = try temporaryDirectory()
        let state = AppState(dataDir: root, enableSystemOverlays: false)
        state.audioPlayer.volume = 0
        defer { state.clearQueue() }
        let audio = root.appendingPathComponent("连播.wav")
        try writeSilence(to: audio)
        let songs = [track("A", file: audio), track("坏曲", file: root.appendingPathComponent("缺失.wav")),
                     track("B", file: audio)]
        state.setLoopMode(.sequence)
        state.playTrack(songs[0], inList: songs)
        try await waitForPlayback(state, position: 0.1)
        // 让 AVPlayer 自然产生结束通知，覆盖暂停回调与曲终通知两种到达顺序。
        state.seek(to: 7.6)
        let nextDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while state.currentIndex != 2 && ContinuousClock.now < nextDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(state.currentIndex, 2)
        try await waitForPlayback(state, position: 0.1)
        XCTAssertEqual(state.playHistory.map(\.title), ["B", "A"])
        state.seek(to: 7.6)
        let endDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while state.wantsPlayback && ContinuousClock.now < endDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(state.wantsPlayback)
        XCTAssertFalse(state.isPlaying)
        XCTAssertNil(state.activeLyricIndex)
        XCTAssertEqual(state.currentTimeSec, 0)
    }

    @MainActor
    func testLargeQueueSnapshotKeepsCurrentSongAndPosition() throws {
        let directory = try temporaryDirectory()
        let state = AppState(dataDir: directory, enableSystemOverlays: false)
        let tracks = (0..<10_000).map { track("曲目 \($0)") }
        state.queue = tracks
        state.currentIndex = 9_989
        state.currentTimeSec = 5.75
        state.enqueueNext(tracks[15])
        state.saveLastPlaybackState(force: true, synchronous: true)
        let restored = AppState(dataDir: directory, enableSystemOverlays: false)
        XCTAssertEqual(restored.currentTrack?.uid, tracks[9_989].uid)
        XCTAssertEqual(restored.currentTimeSec, 5.75)
        XCTAssertEqual(restored.queue.count, 100)
        XCTAssertEqual(restored.queue[try XCTUnwrap(restored.currentIndex) + 1].uid, tracks[15].uid)
        XCTAssertEqual(TrackListLogic.visible(tracks, query: "曲目 999", sort: .reverse).count, 11)
    }

    @MainActor
    func testMissingLocalTrackNeverAddedToHistory() async throws {
        let directory = try temporaryDirectory()
        let state = AppState(dataDir: directory, enableSystemOverlays: false)
        state.playTrack(track("缺失", file: directory.appendingPathComponent("missing.wav")))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNotNil(state.playbackError)
        XCTAssertTrue(state.playHistory.isEmpty)
        XCTAssertFalse(state.isBuffering)
        XCTAssertFalse(state.isPlaying)
    }

    @MainActor
    func testSearchAndPlayerReturnToTheirOwnOrigin() async throws {
        let state = AppState(dataDir: try temporaryDirectory(), enableSystemOverlays: false)
        state.searchQuery = "歌手"
        state.activateGlobalSearch()
        let sheet = FfiMusicSheet(pluginId: "wy", rawId: "s1", title: "搜索结果", artist: nil, coverUrl: nil,
                                 description: nil, playCount: nil, tracks: [], extraJson: "{}")
        state.openMusicSheet(sheet)
        XCTAssertFalse(state.isGlobalSearchActive)
        XCTAssertTrue(state.hasSearchBehindDetail)
        let previous = state.collectionRoute
        state.showNowPlaying = true
        state.queue = [FfiTrack(uid: "tx:A", pluginId: "tx", rawId: "A", title: "合唱", artist: "甲 / 乙",
                               album: nil, durationSec: 60, artworkUrl: nil,
                               extraJson: #"{"artists":[{"name":"甲","mid":"one"},{"name":"乙","mid":"two"}]}"#)]
        state.currentIndex = 0
        await state.openArtistForCurrentTrack(explicitName: "乙")
        XCTAssertEqual(state.collectionRoute?.rawId, "two")
        XCTAssertFalse(state.showNowPlaying)
        state.closeCollection()
        XCTAssertTrue(state.showNowPlaying)
        XCTAssertEqual(state.collectionRoute, previous)
        state.showNowPlaying = false
        state.closeCollection()
        XCTAssertTrue(state.isGlobalSearchActive)
        XCTAssertNil(state.collectionRoute)
        XCTAssertEqual(state.searchQuery, "歌手")
    }

    @MainActor
    func testBatchCountsReflectActualWrites() async throws {
        let state = AppState(dataDir: try temporaryDirectory(), enableSystemOverlays: false)
        let songs = [track("A"), track("B")]
        let added = await state.persistFavoritesBatch(tracks: songs, adding: true)
        let repeated = await state.persistFavoritesBatch(tracks: songs, adding: true)
        let removed = await state.persistFavoritesBatch(tracks: songs, adding: false)
        XCTAssertEqual(added, 2)
        XCTAssertEqual(repeated, 0)
        XCTAssertEqual(removed, 2)
        XCTAssertTrue(state.favoriteIds.isEmpty)
    }
}
