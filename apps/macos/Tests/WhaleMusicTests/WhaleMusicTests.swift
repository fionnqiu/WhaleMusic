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

        // Settings roundtrip
        var settings = try engine.getSettings()
        settings.preferredQuality = .super
        settings.writeSiblingLrc = false
        try engine.saveSettings(settings: settings)
        let reloadedSettings = try engine.getSettings()
        XCTAssertEqual(reloadedSettings.preferredQuality, .super)
        XCTAssertFalse(reloadedSettings.writeSiblingLrc)

        // Playlist roundtrip with canonical `wy` track
        let track = FfiTrack(
            uid: "wy:track-1",
            pluginId: "wy",
            rawId: "track-1",
            title: "Test Song",
            artist: "Test Artist",
            album: "Test Album",
            durationSec: 215,
            artworkUrl: nil,
            extraJson: "{\"source\":\"wy\",\"songmid\":\"track-1\"}"
        )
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
