import Foundation
import SwiftUI
import WhaleCoreBindings

/// macOS sidebar destinations: 3 top-level domains (`发现`, `我的曲库` with 4 level-2 sub-items, `设置`).
/// Search is integrated globally in the window toolbar, and Downloads lives in a standalone popover entry.
enum SidebarDestination: String, CaseIterable, Hashable, Identifiable {
    case discover
    case favorites
    case playlists
    case history
    case localMusic
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .discover: return "发现"
        case .favorites: return "喜欢的音乐"
        case .playlists: return "歌单"
        case .history: return "最近播放"
        case .localMusic: return "本地音乐"
        case .settings: return "设置"
        }
    }

    var symbolName: String {
        switch self {
        case .discover: return "sparkles.rectangle.stack"
        case .favorites: return "heart.fill"
        case .playlists: return "music.note.list"
        case .history: return "clock"
        case .localMusic: return "folder"
        case .settings: return "gearshape"
        }
    }
}

/// Sections inside the unified macOS Settings view (audio sources integrated directly into Settings).
enum SettingsTab: String, CaseIterable, Identifiable {
    case plugins = "音源中心"
    case playback = "播放与音质"
    case storageLyrics = "下载与歌词"
    case syncBackup = "同步与备份"

    var id: String { rawValue }
}

/// Queue advancement modes supported by the playback engine.
enum LoopMode: String, CaseIterable, Identifiable {
    case sequential
    case repeatOne
    case shuffle

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sequential: return "列表循环"
        case .repeatOne: return "单曲循环"
        case .shuffle: return "随机播放"
        }
    }

    var symbolName: String {
        switch self {
        case .sequential: return "repeat"
        case .repeatOne: return "repeat.1"
        case .shuffle: return "shuffle"
        }
    }

    func next() -> LoopMode {
        switch self {
        case .sequential: return .repeatOne
        case .repeatOne: return .shuffle
        case .shuffle: return .sequential
        }
    }
}

/// Binary-search lyric indexing helper kept pure so tests and the 100ms observer share exact semantics.
public enum LyricTimeIndex {
    /// Returns the index of the latest lyric line whose `timeMs <= currentTimeMs`,
    /// or `nil` when `lines` is empty or playback hasn't reached the first timestamp.
    public static func activeLineIndex(in lines: [FfiLyricLine], atTimeMs timeMs: UInt64) -> Int? {
        guard !lines.isEmpty else { return nil }
        if timeMs < lines[0].timeMs { return nil }

        var low = 0
        var high = lines.count - 1
        var answer = 0
        while low <= high {
            let mid = low + (high - low) / 2
            if lines[mid].timeMs <= timeMs {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }
}

/// Formatting and display helpers for FFI models.
enum WhaleFormat {
    static func duration(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds.rounded(.down))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    static func bytes(_ count: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: count), countStyle: .file)
    }

    static func speed(_ bps: UInt64) -> String {
        guard bps > 0 else { return "0 B/s" }
        return "\(ByteCountFormatter.string(fromByteCount: Int64(clamping: bps), countStyle: .file))/s"
    }

    static func timestamp(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }
}

extension FfiAudioQuality: CaseIterable, Identifiable {
    public static var allCases: [FfiAudioQuality] { [.low, .standard, .high, .super] }
    public var id: String { rawKey }

    var rawKey: String {
        switch self {
        case .low: return "low"
        case .standard: return "standard"
        case .high: return "high"
        case .super: return "super"
        }
    }

    var displayName: String {
        switch self {
        case .low: return "标准"
        case .standard: return "高品质"
        case .high: return "极高"
        case .super: return "无损"
        }
    }

    var shortLabel: String {
        switch self {
        case .low: return "标准"
        case .standard: return "高品质"
        case .high: return "极高"
        case .super: return "无损"
        }
    }
}

extension FfiQualityOption: Identifiable {
    /// 不同音质档位对应的 SF Symbol 图标与主题色调，用于播控音质入口直观区分档位。
    static func visualSpec(forQualityId rawId: String, isLocal: Bool = false) -> (symbol: String, tint: Color) {
        if isLocal {
            return ("internaldrive.fill", .green)
        }
        switch rawId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "master":
            return ("crown.fill", Color(red: 0.96, green: 0.78, blue: 0.37))
        case "atmos_plus", "atmosplus":
            return ("dot.radiowaves.left.and.right", Color(red: 0.58, green: 0.77, blue: 0.99))
        case "atmos", "atmos_2", "spatial":
            return ("wave.3.right.circle.fill", Color(red: 0.40, green: 0.91, blue: 0.98))
        case "hires", "hi-res", "hi_res":
            return ("sparkles", Color(red: 0.98, green: 0.75, blue: 0.14))
        case "flac24bit", "sq24", "hr":
            return ("hifispeaker.fill", Color(red: 0.99, green: 0.90, blue: 0.54))
        case "flac", "super", "lossless", "sq":
            return ("waveform.circle.fill", Color(red: 0.43, green: 0.91, blue: 0.72))
        case "320k", "high", "hq":
            return ("waveform", Color(red: 0.56, green: 0.84, blue: 1.0))
        case "192k", "standard":
            return ("music.note", .primary)
        case "128k", "low":
            return ("speaker.wave.1", .secondary)
        default:
            return ("waveform.circle", .secondary)
        }
    }

    var qualitySymbolName: String {
        Self.visualSpec(forQualityId: id).symbol
    }

    var qualityTintColor: Color {
        Self.visualSpec(forQualityId: id).tint
    }
}

extension FfiPlayableSource {
    /// 兼容旧版或本地音源未填写细分音质 ID 时的兜底映射。
    var resolvedQualityId: String {
        if let qualityId, !qualityId.isEmpty {
            return qualityId
        }
        switch quality {
        case .low: return "128k"
        case .standard: return "192k"
        case .high: return "320k"
        case .super: return "flac"
        }
    }

    /// 返回当前解析流实际生效的中文音质标签，优先使用内核细分层级名。
    var resolvedQualityLabel: String {
        if let qualityLabel, !qualityLabel.isEmpty {
            return qualityLabel
        }
        return quality.shortLabel
    }

    var qualitySymbolName: String {
        FfiQualityOption.visualSpec(forQualityId: resolvedQualityId, isLocal: isLocal).symbol
    }

    var qualityTintColor: Color {
        FfiQualityOption.visualSpec(forQualityId: resolvedQualityId, isLocal: isLocal).tint
    }
}

extension FfiFallbackPolicy: CaseIterable, Identifiable {
    public static var allCases: [FfiFallbackPolicy] { [.sameSourceQualityFirst, .losslessOverOriginal] }
    public var id: String {
        switch self {
        case .sameSourceQualityFirst: return "sameSourceQualityFirst"
        case .losslessOverOriginal: return "losslessOverOriginal"
        }
    }

    var displayName: String {
        switch self {
        case .sameSourceQualityFirst: return "同源音质优先（原源逐级降级后再跨源）"
        case .losslessOverOriginal: return "无损优先于原源（缺无损先跨源匹配）"
        }
    }
}

extension FfiSearchType: CaseIterable, Identifiable {
    public static var allCases: [FfiSearchType] { [.music, .artist, .album, .sheet] }
    public var id: String { rawKey }

    var rawKey: String {
        switch self {
        case .music: return "music"
        case .artist: return "artist"
        case .album: return "album"
        case .sheet: return "sheet"
        }
    }

    var displayName: String {
        switch self {
        case .music: return "单曲"
        case .artist: return "歌手"
        case .album: return "专辑"
        case .sheet: return "歌单"
        }
    }
}

extension FfiDownloadState {
    var displayName: String {
        switch self {
        case .pending: return "等待中"
        case .downloading: return "下载中"
        case .paused: return "已暂停"
        case .completed: return "已完成"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        }
    }

    var badgeColor: Color {
        switch self {
        case .pending: return .secondary
        case .downloading: return WhaleTheme.accentColor
        case .paused: return .orange
        case .completed: return .green
        case .failed: return .red
        case .cancelled: return .gray
        }
    }
}

extension FfiTrack: Identifiable {
    public var id: String { uid }
}

extension FfiPlaylist: Identifiable {}
extension FfiDownloadTask: Identifiable {}
extension FfiPluginMeta: Identifiable {}
extension FfiLocalTrack: Identifiable {}
extension FfiRecommendTag: Identifiable {}

extension FfiMusicSheet: Identifiable {
    public var id: String { "\(pluginId)::\(rawId)" }
}

extension FfiTopListItem: Identifiable {
    public var id: String { "\(pluginId)::\(rawId)" }
}

extension FfiTopListGroup: Identifiable {
    public var id: String { title }
}

extension FfiArtistItem: Identifiable {
    public var id: String { "\(pluginId)::\(rawId)" }
}

extension FfiAlbumItem: Identifiable {
    public var id: String { "\(pluginId)::\(rawId)" }
}

extension FfiTrackSourceOption: Identifiable {
    public var id: String { pluginId }
}

extension FfiPluginLogEntry: Identifiable {
    public var id: String { "\(timestampMs)-\(pluginId)-\(level)-\(message.hashValue)" }
}

extension FfiLocalTrack {
    /// Adapts a scanned local file into a playable `FfiTrack` so it participates uniformly
    /// in the playback queue, favorites, playlists, and Now Playing UI.
    func asFfiTrack() -> FfiTrack {
        FfiTrack(
            uid: "local::\(id)",
            pluginId: "local",
            rawId: filePath,
            title: title,
            artist: artist,
            album: album,
            durationSec: durationSec,
            artworkUrl: nil,
            extraJson: "{\"localPath\":\(jsonEscaped(filePath))}"
        )
    }
}

private func jsonEscaped(_ string: String) -> String {
    guard let data = try? JSONEncoder().encode(string),
          let encoded = String(data: data, encoding: .utf8) else {
        return "\"\""
    }
    return encoded
}
