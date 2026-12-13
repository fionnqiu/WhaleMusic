import Foundation
import SwiftUI
import WhaleCoreBindings

/// Queue advancement modes. The raw values intentionally match HarmonyOS `LOOP_*`
/// constants (0 顺序 / 1 单曲 / 2 列表 / 3 随机) so persisted state stays portable
/// between shells and `MPRemoteCommandCenter` mapping stays trivial.
enum LoopMode: Int, CaseIterable, Identifiable {
    case sequence = 0
    case single = 1
    case list = 2
    case shuffle = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .sequence: return "顺序播放"
        case .single: return "单曲循环"
        case .list: return "列表循环"
        case .shuffle: return "随机播放"
        }
    }

    var symbolName: String {
        switch self {
        case .sequence: return "arrow.right.to.line"
        case .single: return "repeat.1"
        case .list: return "repeat"
        case .shuffle: return "shuffle"
        }
    }

    /// Cycles in the same order as the HarmonyOS shell so both ends feel identical.
    func next() -> LoopMode {
        switch self {
        case .list: return .single
        case .single: return .sequence
        case .sequence: return .shuffle
        case .shuffle: return .list
        }
    }
}

/// Sleep-timer lifecycle: idle, counting down, or expired but waiting for the current track to finish.
enum SleepTimerMode: String, CaseIterable, Identifiable {
    case off
    case countdown
    case waitingTrackEnd

    var id: String { rawValue }
}

/// Per-collection ordering preference. Persisted per sort key so re-entering a playlist
/// restores exactly what the user last chose (mirrors HarmonyOS `PlaylistSortMode`).
enum PlaylistSortMode: String, CaseIterable, Identifiable {
    case `default`
    case title
    case artist
    case reverse

    var id: String { rawValue }

    var title: String {
        switch self {
        case .default: return "默认顺序"
        case .title: return "按歌名排序"
        case .artist: return "按歌手排序"
        case .reverse: return "倒序排列"
        }
    }
}

/// Appearance preference. `system` follows macOS; the explicit modes pin `NSApp.appearance`
/// so the Liquid Glass layers and semantic surfaces stay consistent.
enum ThemeMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色模式"
        case .dark: return "深色模式"
        }
    }

    /// SF Symbol so the segmented control can show the mode at a glance.
    var symbolName: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }
}

/// Four-step lyric font scale shared with the HarmonyOS lyric drawer (`小 / 标准 / 大 / 特大`).
enum LyricSizeLevel: Int, CaseIterable, Identifiable {
    case small = 0
    case medium = 1
    case large = 2
    case extraLarge = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .small: return "小"
        case .medium: return "标准"
        case .large: return "大"
        case .extraLarge: return "特大"
        }
    }

    /// SF Symbol whose glyph grows with the level, so the size step reads without parsing text.
    var symbolName: String {
        switch self {
        case .small: return "textformat.size.smaller"
        case .medium: return "textformat.size"
        case .large: return "textformat.size.larger"
        case .extraLarge: return "textformat.size.larger"
        }
    }

    /// Base point size for an inactive lyric line at this level.
    var baseFontSize: CGFloat {
        switch self {
        case .small: return 15
        case .medium: return 17
        case .large: return 20
        case .extraLarge: return 23
        }
    }

    /// Point size for the highlighted line; the active line is always emphasized.
    var activeFontSize: CGFloat {
        baseFontSize + 5
    }

    var translationFontSize: CGFloat {
        max(11, baseFontSize - 4)
    }
}

/// Kinds of collection the unified detail container can render.
enum CollectionDetailKind: String, Hashable {
    case sheet
    case cloudSheet
    case topList
    case album
    case artist
    /// Self-created / imported local playlist stored in `whale-core` SQLite.
    case library
}

/// Navigation route for the unified detail container. Carrying a preloaded sheet lets the
/// detail page render instantly from search/home results while still refreshing from core.
struct CollectionDetailRoute: Identifiable, Hashable {
    let kind: CollectionDetailKind
    let pluginId: String
    let rawId: String
    let title: String
    var coverUrl: String?
    var extraJson: String
    /// Local playlist id when `kind == .library`; remote raw id otherwise.
    var playlistId: String?
    var preloaded: FfiMusicSheet?

    var id: String {
        "\(kind.rawValue)::\(pluginId)::\(playlistId ?? rawId)::\(extraJson)"
    }

    /// Stable key for per-collection sort persistence.
    var sortStorageKey: String {
        switch kind {
        case .library:
            let trimmed = (playlistId ?? rawId).trimmingCharacters(in: .whitespaces)
            return "library:\(trimmed.isEmpty ? title : trimmed)"
        default:
            return "\(pluginId):\(kind.rawValue):\(extraJson)"
        }
    }

    /// Label shown next to the title so the user knows what kind of collection they opened.
    var kindLabel: String {
        switch kind {
        case .artist: return "歌手作品"
        case .album: return "专辑"
        case .topList: return "精选榜单"
        case .library: return "自建歌单"
        case .cloudSheet, .sheet: return "歌单"
        }
    }

    static func == (lhs: CollectionDetailRoute, rhs: CollectionDetailRoute) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

/// Pure helpers shared by every list view and covered by unit tests.
enum TrackListLogic {
    /// Filters by title / artist / album, matching the HarmonyOS detail-page search semantics
    /// (case-insensitive substring on any of the three fields).
    static func filter(_ tracks: [FfiTrack], query: String) -> [FfiTrack] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return tracks }
        return tracks.filter { track in
            track.title.lowercased().contains(q)
                || track.artist.lowercased().contains(q)
                || (track.album ?? "").lowercased().contains(q)
        }
    }

    /// Applies filter + sort in one pass so views never display an intermediate ordering.
    static func visible(_ tracks: [FfiTrack], query: String, sort: PlaylistSortMode) -> [FfiTrack] {
        var list = filter(tracks, query: query)
        switch sort {
        case .default:
            break
        case .title:
            list.sort { $0.title.localizedCompare($1.title) == .orderedAscending }
        case .artist:
            list.sort { $0.artist.localizedCompare($1.artist) == .orderedAscending }
        case .reverse:
            list.reverse()
        }
        return list
    }

    /// Cross-source dedup key used when appending paged home-feed batches: the same song
    /// served by two platforms must not appear twice even if its `uid` differs.
    static func dedupKey(_ track: FfiTrack) -> String {
        let primaryArtist = track.artist
            .split(whereSeparator: { $0 == "/" || $0 == "," || $0 == "&" || $0 == "、" || $0 == "，" })
            .first
            .map(String.init) ?? ""
        return "\(normalize(track.title))::\(normalize(primaryArtist))"
    }

    static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
    }

    /// Appends `incoming` to `existing`, dropping entries already present by `uid` or dedup key.
    /// Returns the appended count so callers can decide whether more pages are worth fetching.
    @discardableResult
    static func appendUnique(
        _ incoming: [FfiTrack],
        to existing: inout [FfiTrack],
        seenUids: inout Set<String>,
        seenKeys: inout Set<String>
    ) -> Int {
        var appended = 0
        for track in incoming {
            let key = dedupKey(track)
            if seenUids.contains(track.uid) || seenKeys.contains(key) { continue }
            seenUids.insert(track.uid)
            seenKeys.insert(key)
            existing.append(track)
            appended += 1
        }
        return appended
    }

    /// Quality tier ranking used to decide whether a download is an "upgrade" over what exists.
    static func qualityRank(_ quality: FfiAudioQuality) -> Int {
        switch quality {
        case .low: return 0
        case .standard: return 1
        case .high: return 2
        case .super: return 3
        }
    }
}

/// Binary-search lyric indexing kept pure so tests and the 100 ms playback observer share exact semantics.
public enum LyricTimeIndex {
    /// Returns the index of the latest lyric line whose timestamp has already been reached,
    /// or `nil` when `lines` is empty or playback hasn't reached the first timestamp.
    ///
    /// - Parameter leadMs: how far ahead of the playback position to treat a line as "current".
    ///   The HarmonyOS shell highlights 120 ms early so the highlight lands with the vocal onset;
    ///   callers that need exact semantics pass the default `0`.
    public static func activeLineIndex(
        in lines: [FfiLyricLine],
        atTimeMs timeMs: UInt64,
        leadMs: Int64 = 0
    ) -> Int? {
        guard !lines.isEmpty else { return nil }
        // Clamp at zero so a negative per-track offset can never wrap around on `UInt64`.
        let effective = max(0, Int64(timeMs) + leadMs)
        if effective < Int64(lines[0].timeMs) { return nil }

        var low = 0
        var high = lines.count - 1
        var answer = 0
        while low <= high {
            let mid = low + (high - low) / 2
            if Int64(lines[mid].timeMs) <= effective {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }
}
