import Foundation
import WhaleCoreBindings

/// Codable mirror of `FfiTrack`.
///
/// UniFFI records are not `Codable`, so every persisted payload (last playback, cloud playlist
/// cache) converts through this DTO. Keeping the DTO field-for-field identical to the FFI record
/// means an older cache written by a previous build still decodes cleanly.
struct TrackDTO: Codable, Hashable {
    var uid: String
    var pluginId: String
    var rawId: String
    var title: String
    var artist: String
    var album: String?
    var durationSec: Double?
    var artworkUrl: String?
    var extraJson: String

    init(_ track: FfiTrack) {
        uid = track.uid
        pluginId = track.pluginId
        rawId = track.rawId
        title = track.title
        artist = track.artist
        album = track.album
        durationSec = track.durationSec
        artworkUrl = track.artworkUrl
        extraJson = track.extraJson
    }

    func toFfi() -> FfiTrack {
        FfiTrack(
            uid: uid,
            pluginId: pluginId,
            rawId: rawId,
            title: title,
            artist: artist,
            album: album,
            durationSec: durationSec,
            artworkUrl: artworkUrl,
            extraJson: extraJson
        )
    }
}

/// Codable mirror of `FfiMusicSheet` used by the cloud-playlist disk cache.
struct MusicSheetDTO: Codable, Hashable {
    var pluginId: String
    var rawId: String
    var title: String
    var artist: String?
    var coverUrl: String?
    var description: String?
    var playCount: UInt64?
    var tracks: [TrackDTO]
    var extraJson: String

    init(_ sheet: FfiMusicSheet) {
        pluginId = sheet.pluginId
        rawId = sheet.rawId
        title = sheet.title
        artist = sheet.artist
        coverUrl = sheet.coverUrl
        description = sheet.description
        playCount = sheet.playCount
        tracks = sheet.tracks.map(TrackDTO.init)
        extraJson = sheet.extraJson
    }

    func toFfi() -> FfiMusicSheet {
        FfiMusicSheet(
            pluginId: pluginId,
            rawId: rawId,
            title: title,
            artist: artist,
            coverUrl: coverUrl,
            description: description,
            playCount: playCount,
            tracks: tracks.map { $0.toFfi() },
            extraJson: extraJson
        )
    }
}

/// Snapshot restored on launch so the app reopens exactly where the user left off.
struct LastPlaybackPayload: Codable {
    var track: TrackDTO?
    var queue: [TrackDTO]
    var queueIndex: Int
    var positionMs: Double
    var durationMs: Double
    var loopMode: Int
    var showTranslation: Bool?
}

/// Cloud playlist cache for exactly one platform account.
/// Switching platform or logging out releases it (memory + disk) so no stale account data leaks.
struct CloudPlaylistCachePayload: Codable {
    // 缺少该标记的旧缓存无法证明详情归属，读取时丢弃。
    var accountScoped: Bool? = true
    var platformId: String
    var userId: String
    var sheets: [MusicSheetDTO]
    /// Keyed by the sheet's `extraJson`, matching how the detail page addresses a cloud sheet.
    var details: [String: MusicSheetDTO]
}

/// Per-track lyric sync offset in milliseconds (positive = lyrics earlier).
/// Stored as an array of pairs because JSON dictionaries lose ordering guarantees on some platforms.
struct LyricOffsetEntry: Codable, Hashable {
    var uid: String
    var offsetMs: Int
}

struct LyricPrefsPayload: Codable {
    var sizeLevel: Int?
    var showTranslation: Bool?
}

/// Serializes writes to a single JSON file.
///
/// Multiple features persist on different cadences (progress every few seconds, prefs on every
/// tweak). A serial queue keeps concurrent writers from truncating each other's file, which is the
/// same reason the HarmonyOS store chains its `fileIo` writes.
final class JSONFileStore {
    private let queue = DispatchQueue(label: "com.whalemusic.macos.jsonstore")
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return encoder
    }()
    private let decoder = JSONDecoder()

    /// - Parameter synchronous: when true the write completes before returning. Small preference
    ///   payloads use this so a relaunched process never reads a stale file; high-frequency
    ///   payloads (playback progress, cloud cache) stay asynchronous to keep the UI responsive.
    func write<T: Encodable>(_ value: T, to url: URL, synchronous: Bool = false) {
        let body = { [encoder] in
            guard let data = try? encoder.encode(value) else { return }
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: url, options: .atomic)
        }
        if synchronous {
            queue.sync(execute: body)
        } else {
            queue.async(execute: body)
        }
    }

    func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        queue.sync {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(type, from: data)
        }
    }

    func remove(_ url: URL) {
        queue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
