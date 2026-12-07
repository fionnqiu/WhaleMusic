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

    func testFfiEnginePingAndVersion() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = try FfiWhaleEngine(dataDir: tempDir.path)
        let pong = engine.ping()
        let ver = engine.version()

        XCTAssertFalse(pong.isEmpty)
        XCTAssertFalse(ver.isEmpty)
    }

    func testPluginInstallSearchLyricSettingsAndPlaylistRoundtrip() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = try FfiWhaleEngine(dataDir: tempDir.path)

        // Minimal MusicFree-compatible JS plugin fixture exercising search, media source, and lyrics.
        let pluginCode = """
        module.exports = {
          platform: "TestMockSource",
          version: "1.0.0",
          author: "WhaleTest",
          supportedSearchType: ["music"],
          search: async function(query, page, type) {
            return {
              isEnd: true,
              data: [{
                id: "track-1",
                title: "Test Song " + query,
                artist: "Test Artist",
                album: "Test Album",
                duration: 215
              }]
            };
          },
          getMediaSource: async function(musicItem, quality) {
            return { url: "https://example.com/audio.mp3" };
          },
          getLyric: async function(musicItem) {
            return {
              rawLrc: "[00:01.00]First line\\n[00:05.50]Second line",
              translation: "[00:01.00]第一行\\n[00:05.50]第二行"
            };
          }
        };
        """

        let meta = try await engine.installPluginFromCode(code: pluginCode, srcUrl: nil)
        XCTAssertEqual(meta.name, "TestMockSource")
        XCTAssertTrue(meta.enabled)

        let searchResult = try await engine.search(
            pluginId: meta.id,
            query: "Whale",
            page: 1,
            searchType: .music
        )
        XCTAssertEqual(searchResult.tracks.count, 1)
        let track = searchResult.tracks[0]
        XCTAssertEqual(track.title, "Test Song Whale")

        let lyric = try await engine.getLyric(track: track)
        XCTAssertEqual(lyric.lines.count, 2)
        XCTAssertEqual(lyric.lines[0].text, "First line")
        XCTAssertEqual(lyric.lines[0].translation, "第一行")

        // Settings roundtrip
        var settings = try engine.getSettings()
        settings.preferredQuality = .super
        settings.writeSiblingLrc = false
        try engine.saveSettings(settings: settings)
        let reloadedSettings = try engine.getSettings()
        XCTAssertEqual(reloadedSettings.preferredQuality, .super)
        XCTAssertFalse(reloadedSettings.writeSiblingLrc)

        // Playlist roundtrip
        let playlist = try engine.createPlaylist(name: "Favorites Mix")
        try engine.addTracksToPlaylist(playlistId: playlist.id, tracks: [track])
        let playlistTracks = try engine.getPlaylistTracks(playlistId: playlist.id)
        XCTAssertEqual(playlistTracks.count, 1)
        XCTAssertEqual(playlistTracks[0].uid, track.uid)
    }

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
}
