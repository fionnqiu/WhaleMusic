import Foundation
import SwiftUI
import WhaleCoreBindings

// MARK: - Sidebar & Settings Navigation

/// macOS sidebar destinations: 3 top-level domains (`发现`, `我的曲库` with collapsible
/// level-2 items, `设置`). Search lives in the window toolbar; downloads is a popover entry.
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
///
/// Each case is one coherent topic — appearance and about are separate destinations so a section
/// never has to answer two unrelated questions at once. `rawValue` is the user-facing title and
/// doubles as the stable identity, so `openSettings(tab:)` call sites keep working.
enum SettingsTab: String, CaseIterable, Identifiable {
    case plugins = "音源中心"
    case accounts = "平台账号"
    case playback = "播放与音质"
    case storageLyrics = "下载与缓存"
    case syncBackup = "同步与备份"
    case appearance = "外观"
    case about = "关于"

    var id: String { rawValue }

    /// SF Symbol shown beside the title in the settings navigation bar. The symbol makes the
    /// seven destinations scannable without reading every label.
    var symbolName: String {
        switch self {
        case .plugins: return "puzzlepiece.extension"
        case .accounts: return "person.crop.circle"
        case .playback: return "waveform"
        case .storageLyrics: return "arrow.down.circle"
        case .syncBackup: return "arrow.triangle.2.circlepath"
        case .appearance: return "paintbrush"
        case .about: return "info.circle"
        }
    }

    /// One-line statement of what the section governs, shown under the navigation bar so the
    /// user always knows which topic they are editing (wayfinding).
    var summary: String {
        switch self {
        case .plugins:
            return "管理内置平台、落雪自定义音源与动态评分"
        case .accounts:
            return "登录音乐平台账号，同步云端歌单与会员权益"
        case .playback:
            return "播放音质与跨平台智能换源策略"
        case .storageLyrics:
            return "下载、播放缓存与 macOS 菜单栏及桌面歌词"
        case .syncBackup:
            return "局域网直连同步与离线加密备份"
        case .appearance:
            return "浅色与深色模式"
        case .about:
            return "版本信息与应用简介"
        }
    }

    /// Segment descriptor for `WhaleSegmentedControl`. Identity is the enum case name rather
    /// than `rawValue`: `rawValue` is the user-facing title, so keying on it would silently
    /// drop the selection back to `.plugins` whenever a label is reworded.
    var segment: WhaleSegment {
        WhaleSegment(id: String(describing: self), title: rawValue, symbolName: symbolName)
    }
}

// MARK: - Formatting Helpers

/// Formatting and display helpers for FFI models.
enum WhaleFormat {
    static func duration(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds.rounded(.down))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    static func duration(ms: Double) -> String {
        duration(ms / 1000.0)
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

    /// Cache cap label in the same `256 MB / 1 GB` style the HarmonyOS cache menu uses.
    static func cacheCapLabel(bytes: UInt64) -> String {
        let mb = Double(bytes) / (1024.0 * 1024.0)
        if mb >= 1024 {
            let gb = mb / 1024.0
            return gb == gb.rounded() ? "\(Int(gb)) GB" : String(format: "%.1f GB", gb)
        }
        return "\(Int(mb)) MB"
    }

    /// `mm:ss` countdown for the sleep timer.
    static func remainClock(_ totalSec: Int) -> String {
        let clamped = max(0, totalSec)
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }
}

// MARK: - FFI Enum Ergonomics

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

    /// Unified 4-tier wording shared with HarmonyOS: 标准 / 高品质 / 极高 / 无损.
    var displayName: String {
        switch self {
        case .low: return "标准"
        case .standard: return "高品质"
        case .high: return "极高"
        case .super: return "无损"
        }
    }

    var shortLabel: String { displayName }
}

extension FfiQualityOption: Identifiable {
    /// Per-tier SF Symbol + tint so the quality entry communicates the tier at a glance.
    static func visualSpec(forQualityId rawId: String, isLocal: Bool = false) -> (symbol: String, tint: Color) {
        // 缓存与下载也有真实档位，仅在无法识别档位时用本地图标兜底。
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
            if isLocal { return ("internaldrive.fill", .green) }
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
    /// Fallback mapping for sources (e.g. local files) that don't report a fine-grained quality id.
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

    /// Chinese label for the quality actually in effect, preferring the core-provided tier name.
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
        case .sameSourceQualityFirst: return "同源降低音质"
        case .losslessOverOriginal: return "同音质换源"
        }
    }

    var explanation: String {
        switch self {
        case .sameSourceQualityFirst:
            return "原平台逐级降低音质，全部缺失后再跨平台匹配"
        case .losslessOverOriginal:
            return "缺少目标音质时优先跨平台匹配同音质音源"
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

    /// SF Symbol so the search-type selector is scannable without reading each label.
    var symbolName: String {
        switch self {
        case .music: return "music.note"
        case .artist: return "person"
        case .album: return "opticaldisc"
        case .sheet: return "music.note.list"
        }
    }
}

extension FfiStreamCacheLimitMode {
    var displayName: String {
        switch self {
        case .bytes: return "按最大缓存空间"
        case .count: return "按最大缓存歌曲数"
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
        case .failed: return "下载失败"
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

    /// True while the task occupies a download slot (used by the toolbar badge and summary strip).
    var isActive: Bool {
        switch self {
        case .pending, .downloading: return true
        case .paused, .completed, .failed, .cancelled: return false
        }
    }
}

// MARK: - Identity

extension FfiTrack: Identifiable {
    public var id: String { uid }
}

extension FfiPlaylist: Identifiable {}
extension FfiDownloadTask: Identifiable {}
extension FfiPluginMeta: Identifiable {}
extension FfiLocalTrack: Identifiable {}
extension FfiRecommendTag: Identifiable {}

extension FfiMusicSheet: Identifiable {
    public var id: String { "\(pluginId)::\(rawId)::\(extraJson.hashValue)" }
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

extension FfiPlatformAccountInfo: Identifiable {
    public var id: String { platformId }
}

extension FfiLocalTrack {
    /// Adapts a scanned local file into a playable `FfiTrack` so it participates uniformly
    /// in the playback queue, favorites, playlists, and the Now Playing UI.
    /// The `local:` uid prefix must match the HarmonyOS/Android shells byte for byte:
    /// favorites and playlists are merged by uid during LAN sync and `.whalebkp` restore,
    /// so a different prefix would duplicate every local track across devices.
    func asFfiTrack() -> FfiTrack {
        FfiTrack(
            uid: "local:\(id)",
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

extension FfiDownloadTask {
    /// Maps a finished download back into a playable local track so completed tasks can be
    /// played and queued without another network round-trip.
    /// The `download:` uid prefix matches the HarmonyOS/Android shells so a favorited
    /// download stays favorited after a LAN sync or backup restore.
    func asPlayableTrack() -> FfiTrack {
        FfiTrack(
            uid: "download:\(id)",
            pluginId: "local",
            rawId: finalPath ?? "",
            title: title,
            artist: artist,
            album: album,
            durationSec: durationSec,
            artworkUrl: artworkUrl,
            // 下载来源和实际档位独立保留，播放器无需根据扩展名猜测音质。
            extraJson: finalPath.map {
                "{\"localPath\":\(jsonEscaped($0)),\"downloadQuality\":\(jsonEscaped(quality.rawKey))}"
            } ?? "{\"downloadQuality\":\(jsonEscaped(quality.rawKey))}"
        )
    }

    var isPlayable: Bool {
        // Finder 移动文件后数据库仍可能保留完成态，目录或空文件也不能播放。
        guard state == .completed, let path = finalPath, !path.isEmpty,
              let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.uint64Value > 0 else { return false }
        return FileManager.default.isReadableFile(atPath: path)
    }
}

private func jsonEscaped(_ string: String) -> String {
    guard let data = try? JSONEncoder().encode(string),
          let encoded = String(data: data, encoding: .utf8) else {
        return "\"\""
    }
    return encoded
}

// MARK: - Platform Identity

/// Platform code helpers shared by the account card, source hub, and search sort menu.
/// Names intentionally match the HarmonyOS `PlatformLogo` mapping so wording stays aligned.
enum PlatformIdentity {
    /// `kg` has no account-login support in core, so it never appears in login menus.
    static let loginUnsupportedIds: Set<String> = ["kg"]

    static func isBuiltin(_ id: String) -> Bool {
        let lower = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "tx" || lower == "wy" || lower == "kg"
            || lower == "builtin_qq" || lower == "builtin_netease"
    }

    static func displayName(_ id: String) -> String {
        switch id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "tx", "builtin_qq", "qq": return "QQ音乐"
        case "wy", "builtin_netease", "netease": return "网易云音乐"
        case "kg", "kugou": return "酷狗音乐"
        case "mg": return "咪咕音乐"
        default: return id
        }
    }

    static func shortName(_ id: String) -> String {
        switch id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "tx", "builtin_qq", "qq": return "QQ音乐"
        case "wy", "builtin_netease", "netease": return "网易云"
        case "kg", "kugou": return "酷狗"
        default: return id
        }
    }

    static func badgeCharacter(_ id: String) -> String {
        switch id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "tx", "builtin_qq", "qq": return "Q"
        case "wy", "builtin_netease", "netease": return "云"
        case "kg", "kugou": return "狗"
        default: return "乐"
        }
    }

    static func tint(_ id: String) -> Color {
        switch id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "tx", "builtin_qq", "qq": return Color(red: 0.10, green: 0.62, blue: 0.36)
        case "wy", "builtin_netease", "netease": return Color(red: 0.86, green: 0.16, blue: 0.16)
        case "kg", "kugou": return Color(red: 0.16, green: 0.48, blue: 0.96)
        default: return WhaleTheme.accentColor
        }
    }
}

extension FfiPlatformSourceScores: Identifiable {
    public var id: String { platformId }
}

extension FfiSourceScoreItem: Identifiable {
    public var id: String { "\(platformId)_\(sourceId)" }
}
