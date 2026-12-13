import AppKit
import Foundation
import Observation
import SwiftUI
import WhaleCoreBindings

/// Event listener adapter bridging background Rust FFI callbacks to `@MainActor` `AppState`.
private final class EngineEventBridge: FfiWhaleEventListener {
    weak var appState: AppState?

    init(appState: AppState) {
        self.appState = appState
    }

    func onEvent(event: FfiWhaleEvent) {
        Task { @MainActor [weak appState] in
            appState?.handleEngineEvent(event)
        }
    }
}

/// Central `@MainActor @Observable` application store coordinating `FfiWhaleEngine`,
/// `AudioPlayerController`, macOS lyrics overlays, and every navigation domain.
@MainActor
@Observable
final class AppState {
    // MARK: - Core Engine & Controllers
    let engine: FfiWhaleEngine
    let audioPlayer: AudioPlayerController
    let menuBarLyrics = MenuBarLyricsController()
    let desktopLyrics = DesktopLyricsPanelController()
    private var eventBridge: EngineEventBridge?

    /// Data directory used for engine storage plus every JSON payload this store persists.
    private let dataDirectory: URL
    private let fileStore = JSONFileStore()

    // MARK: - Navigation & Global UI
    var selectedDestination: SidebarDestination = .discover
    var selectedSettingsTab: SettingsTab = .plugins
    var isGlobalSearchActive = false
    var showDownloadsPopover = false
    var searchFieldFocusTrigger = UUID()
    var showNowPlaying = false
    var showQueueDrawer = false
    /// Unified detail container route; `nil` closes the detail page.
    var collectionRoute: CollectionDetailRoute?
    // 详情页可能由搜索或全屏播放页打开，返回时恢复被覆盖的上下文。
    private struct DetailOrigin {
        let collection: CollectionDetailRoute?
        let search: Bool
        let player: Bool
    }
    private var detailOrigins: [DetailOrigin] = []
    var hasSearchBehindDetail: Bool { detailOrigins.contains { $0.search } }
    var errorBanner: String?
    var toastMessage: String?

    // MARK: - Playback & Lyrics State
    var queue: [FfiTrack] = []
    var currentIndex: Int?
    var currentSource: FfiPlayableSource?
    /// Fine-grained qualities declared by enabled sources for the current track's platform.
    var availableQualities: [FfiQualityOption] = []
    private var availableQualitiesTask: Task<Void, Never>?
    var isPlaying = false
    var isLoadingTrack = false
    var isBuffering = false
    var currentTimeSec: Double = 0
    var durationSec: Double = 0
    var loopMode: LoopMode = .list
    var playbackError: String?

    var lyrics: FfiLyricData?
    var showTranslation = true
    var lyricSizeLevel: LyricSizeLevel = .medium
    /// Per-track lyric sync offset in milliseconds (positive = lyrics earlier).
    var lyricOffsetMs: Int = 0
    var activeLyricIndex: Int?

    // MARK: - Playback Source Mode
    private var isNavigatingDetail = false

    // MARK: - Sleep Timer
    var sleepTimerMode: SleepTimerMode = .off
    var sleepTimerSelectedMin: Int = 0
    var sleepTimerRemainSec: Int = 0
    var sleepTimerFinishTrack = false
    private var sleepTimerTask: Task<Void, Never>?
    private var sleepTimerDeadline: Date?
    private var sleepTimerTrackUID: String?

    // MARK: - Playback Request Bookkeeping
    // 每次解析（包括同曲重试）独占一个编号，切歌和暂停在当前事件内撤销旧请求。
    private var playRequestId = 0
    private var resolveTask: Task<Void, Never>?
    private var lyricTask: Task<Void, Never>?
    private var cacheRefreshTask: Task<Void, Never>?
    private(set) var wantsPlayback = false
    private var shouldRecordStart = true
    private var attemptStarted = false
    private var wakeTrackUID: String?
    private var bufferingWatchdog: Task<Void, Never>?
    private var bufferingStarted: ContinuousClock.Instant?
    private var bufferingDeadline: ContinuousClock.Instant?
    private var lastBufferedEnd: Double = 0
    private var activeAttemptCount: Int = 0
    private var activeQualityOverride: String?
    private var activeAutoAdvance: Bool = false
    private var consecutiveAutoSkipCount: Int = 0
    private var lastPlaybackSaveMs: Double = 0

    // MARK: - Discover State
    var selectedDiscoverPluginId: String?
    var topListGroups: [FfiTopListGroup] = []
    var selectedTopListTitle: String?
    var selectedTopListTracks: [FfiTrack] = []
    var recommendTags: [FfiRecommendTag] = []
    var selectedTagId: String?
    var recommendSheets: [FfiMusicSheet] = []
    var isLoadingDiscover = false

    // MARK: - Cross-Source Home Feed
    var homeFeedTracks: [FfiTrack] = []
    var homeFeedSheets: [FfiMusicSheet] = []
    var isLoadingHomeFeed = false
    var isLoadingMoreHomeTracks = false
    var homeFeedCanLoadMore = true
    var homeFeedError: String?
    /// Candidate pool fetched once so "load more" can append instantly without another network call.
    private var pendingHomeTrackPool: [FfiTrack] = []
    private var seenHomeTrackUids: Set<String> = []
    private var seenHomeTrackKeys: Set<String> = []
    private var homeGeneration = UUID()
    var homeMoreFailed = false

    /// Home feed paging constants shared with the HarmonyOS shell.
    private let hotTrackPageSize = 30
    private let hotTrackFetchBatch = 120
    private let homeSheetLimit: UInt32 = 30

    // MARK: - Search State
    // 任一查询条件变化立即废弃旧页，包括 A → B → A 尚未再次提交的窗口。
    var searchQuery = "" {
        didSet { if oldValue != searchQuery { clearSearchResults() } }
    }
    var searchType: FfiSearchType = .music {
        didSet { if oldValue != searchType { clearSearchResults() } }
    }
    var searchSortSource: String? {
        didSet { if oldValue != searchSortSource { clearSearchResults() } }
    }
    private var searchGeneration = UUID()
    var searchRetryPage: Int?
    var searchTracks: [FfiTrack] = []
    var searchArtists: [FfiArtistItem] = []
    var searchAlbums: [FfiAlbumItem] = []
    var searchSheets: [FfiMusicSheet] = []
    var isSearching = false
    /// Last page loaded for the merged (deduplicated) result set.
    var searchPage = 1
    /// True while at least one source still has further pages.
    var searchCanLoadMore = false
    var searchHasSearched = false
    /// Human-readable merge summary, e.g. "已搜索 12 个音源 · 去重后 38 条".
    var searchSummary = ""
    var searchHistory: [String] = []

    // MARK: - Library State
    var favorites: [FfiTrack] = []
    var favoriteIds: Set<String> = []
    var playlists: [FfiPlaylist] = []
    var localTracks: [FfiLocalTrack] = []
    var playHistory: [FfiTrack] = []
    var scanProgressText: String?
    var isScanningLocal = false

    // MARK: - Platform Accounts & Cloud Playlists
    var platformAccounts: [FfiPlatformAccountInfo] = []
    var mineActivePlatformId: String = ""
    var isRefreshingAccounts = false
    var cloudSheets: [FfiMusicSheet] = []
    var isLoadingCloudSheets = false
    private var accountGeneration = UUID()
    private var cloudRequest = UUID()
    private var cloudSession = UUID()
    private var cloudLoadedOwner: CloudOwner?
    private(set) var cloudDetailOwner: CloudOwner?
    private var publicSheetCache: [String: FfiMusicSheet] = [:]
    private var savingAccounts = Set<String>()
    var isSyncingCloudCopies = false
    var syncedCloudPlaylists: [FfiPlaylist] {
        playlists.filter { $0.sourceUrl?.hasPrefix("cloud:") == true }
    }

    // 会话标识用于阻止切走再切回同一账号时旧详情回写。
    struct CloudOwner: Equatable {
        let platformId: String
        let userId: String
        let session: UUID
    }

    var cloudOwner: CloudOwner? {
        guard let account = currentAccount, account.loggedIn,
              let uid = account.userId, !uid.isEmpty,
              loginSupportedPlatforms.contains(where: { $0.id == account.platformId }) else { return nil }
        return CloudOwner(platformId: account.platformId, userId: uid, session: cloudSession)
    }
    private var cloudCache: CloudPlaylistCachePayload?
    private var cloudCacheLoaded = false

    // MARK: - Downloads State
    var downloads: [FfiDownloadTask] = []
    var downloadSpeeds: [String: UInt64] = [:]
    private var enqueueTail: Task<Void, Never>?

    // MARK: - Plugins & Console State
    var plugins: [FfiPluginMeta] = []
    var platformSourceScores: [FfiPlatformSourceScores] = []
    var isLoadingSourceScores = false
    var pluginLogs: [FfiPluginLogEntry] = []
    var debugResult: FfiPluginDebugResult?
    var isDebuggingPlugin = false
    var isUpdatingLxSources = false

    // MARK: - Settings, LAN Sync & Backup
    var settings: FfiAppSettings
    var streamCacheBytes: UInt64 = 0
    var streamCacheTrackCount: UInt64 = 0
    var lanHostInfo: FfiLanSyncHostInfo?
    @ObservationIgnored private var lanHostMonitor: Task<Void, Never>?
    var lanSyncResult: FfiLanSyncResult?
    var lanSyncStatus: String?
    var isSyncingLan = false
    var backupStatus: String?
    var engineVersion = ""

    // MARK: - Appearance
    var themeMode: ThemeMode = .system {
        didSet {
            guard themeMode != oldValue else { return }
            UserDefaults.standard.set(themeMode.rawValue, forKey: "whale.themeMode")
            applyThemeMode()
        }
    }

    // MARK: - macOS Desktop / Menu Bar Lyrics Preferences
    var menuBarLyricsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(menuBarLyricsEnabled, forKey: "whale.menuBarLyricsEnabled")
            refreshLyricsOverlays()
        }
    }
    var desktopLyricsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(desktopLyricsEnabled, forKey: "whale.desktopLyricsEnabled")
            refreshLyricsOverlays()
        }
    }
    var desktopLyricsLocked: Bool {
        didSet {
            UserDefaults.standard.set(desktopLyricsLocked, forKey: "whale.desktopLyricsLocked")
            refreshLyricsOverlays()
        }
    }
    var desktopLyricsFontSize: Double {
        didSet {
            UserDefaults.standard.set(desktopLyricsFontSize, forKey: "whale.desktopLyricsFontSize")
        }
    }
    var desktopLyricsOpacity: Double {
        didSet {
            UserDefaults.standard.set(desktopLyricsOpacity, forKey: "whale.desktopLyricsOpacity")
        }
    }
    var desktopLyricsColorHex: String {
        didSet {
            UserDefaults.standard.set(desktopLyricsColorHex, forKey: "whale.desktopLyricsColorHex")
        }
    }

    // MARK: - Per-Collection Sort Preferences
    private var playlistSortPrefs: [String: PlaylistSortMode] = [:]
    private var lyricOffsets: [String: Int] = [:]

    // MARK: - Computed Properties
    var currentTrack: FfiTrack? {
        guard let idx = currentIndex, queue.indices.contains(idx) else { return nil }
        return queue[idx]
    }

    var activeLyricText: String {
        guard let lines = lyrics?.lines, let idx = activeLyricIndex, lines.indices.contains(idx) else {
            return ""
        }
        return lines[idx].text
    }

    var activeLyricTranslation: String? {
        guard let lines = lyrics?.lines, let idx = activeLyricIndex, lines.indices.contains(idx) else {
            return nil
        }
        return lines[idx].translation
    }

    var enabledPlugins: [FfiPluginMeta] {
        plugins.filter(\.enabled)
    }

    var builtinPlatforms: [FfiPluginMeta] {
        plugins.filter { $0.sourceKind == "builtin_platform" }
    }

    var enabledBuiltinPlatforms: [FfiPluginMeta] {
        builtinPlatforms.filter(\.enabled)
    }

    /// Platforms that support account login (core has no login support for `kg`).
    var loginSupportedPlatforms: [FfiPluginMeta] {
        enabledBuiltinPlatforms.filter { !PlatformIdentity.loginUnsupportedIds.contains($0.id) }
    }

    var lxSources: [FfiPluginMeta] {
        plugins.filter { $0.sourceKind != "builtin_platform" }
    }

    /// Self-created / imported playlists, excluding cloud mirrors created by `syncCloudPlaylist`.
    var customPlaylists: [FfiPlaylist] {
        playlists.filter { !($0.sourceUrl ?? "").hasPrefix("cloud:") }
    }

    var isCurrentTrackFavorite: Bool {
        guard let uid = currentTrack?.uid else { return false }
        return favoriteIds.contains(uid)
    }

    var activeDownloadCount: Int {
        downloads.filter { $0.state.isActive }.count
    }

    var completedDownloadCount: Int {
        downloads.filter(\.isPlayable).count
    }

    var currentAccount: FfiPlatformAccountInfo? {
        guard !mineActivePlatformId.isEmpty else { return nil }
        return platformAccounts.first { $0.platformId == mineActivePlatformId }
    }

    var isActivePlatformLoggedIn: Bool {
        currentAccount?.loggedIn ?? false
    }

    func account(for platformId: String) -> FfiPlatformAccountInfo? {
        platformAccounts.first { $0.platformId == platformId }
    }

    func isPlatformLoggedIn(_ platformId: String) -> Bool {
        account(for: platformId)?.loggedIn ?? false
    }

    // MARK: - Navigation Shortcuts
    func activateGlobalSearch() {
        isGlobalSearchActive = true
        searchFieldFocusTrigger = UUID()
    }

    func dismissGlobalSearch() {
        isGlobalSearchActive = false
    }

    func openSettings(tab: SettingsTab = .plugins) {
        closeCollection(restoringOrigin: false)
        dismissGlobalSearch()
        selectedSettingsTab = tab
        selectedDestination = .settings
    }

    // MARK: - Initialization
    // 保留测试的同步入口，每个临时目录独立持久化密钥，测试失败时直接报告夹具异常。
    convenience init(dataDir: URL, enableSystemOverlays: Bool = true) {
        do {
            let engine = try CredentialKeyStore.openEngine(in: dataDir, keychain: .isolated)
            self.init(engine: engine, dataDir: dataDir, enableSystemOverlays: enableSystemOverlays)
        } catch {
            preconditionFailure("无法打开独立测试目录：\(error)")
        }
    }

    // 正式入口在后台打开原库，主线程仅接管已初始化的引擎及其对应目录。
    init(engine: FfiWhaleEngine, dataDir resolvedDir: URL, enableSystemOverlays: Bool = true) {
        self.dataDirectory = resolvedDir
        self.engine = engine

        // Fallback used only until the engine reports stored settings. The cache mode/cap are
        // required by the UniFFI record; mirror core's defaults so an unsaved state never flips
        // the user's mode.
        self.settings = (try? engine.getSettings()) ?? FfiAppSettings(
            preferredQuality: .low,
            downloadQuality: .low,
            fallbackPolicy: .sameSourceQualityFirst,
            preferLocalPlayback: true,
            maxConcurrentDownloads: 3,
            downloadDir: FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first?
                .appendingPathComponent("WhaleMusic", isDirectory: true).path ?? resolvedDir.path,
            filenameTemplate: "{artist} - {title}.{ext}",
            writeSiblingLrc: true,
            streamCacheMaxBytes: 1_073_741_824,
            streamCacheLimitMode: .bytes,
            streamCacheMaxTracks: 100
        )

        let defaults = UserDefaults.standard
        self.menuBarLyricsEnabled = defaults.object(forKey: "whale.menuBarLyricsEnabled") as? Bool ?? true
        self.desktopLyricsEnabled = defaults.object(forKey: "whale.desktopLyricsEnabled") as? Bool ?? false
        self.desktopLyricsLocked = defaults.object(forKey: "whale.desktopLyricsLocked") as? Bool ?? false
        let storedFont = defaults.double(forKey: "whale.desktopLyricsFontSize")
        self.desktopLyricsFontSize = storedFont > 0 ? storedFont : 26
        let storedOpacity = defaults.double(forKey: "whale.desktopLyricsOpacity")
        self.desktopLyricsOpacity = storedOpacity > 0 ? storedOpacity : 0.94
        self.desktopLyricsColorHex = defaults.string(forKey: "whale.desktopLyricsColorHex") ?? "#FFFFFF"
        self.themeMode = ThemeMode(rawValue: defaults.string(forKey: "whale.themeMode") ?? "system") ?? .system

        self.audioPlayer = AudioPlayerController(publishSystemInfo: enableSystemOverlays)
        self.audioPlayer.appState = self

        let bridge = EngineEventBridge(appState: self)
        self.eventBridge = bridge
        self.engine.setEventListener(listener: bridge)

        self.engineVersion = engine.version()
        loadLyricPrefs()
        loadLyricOffsets()
        loadPlaylistSortPrefs()
        loadSearchHistory()

        if enableSystemOverlays {
            BookmarkManager.shared.restoreBookmarks()
            menuBarLyrics.attach(to: self)
            desktopLyrics.attach(to: self)
        }
        applyThemeMode()

        refreshAllLocalData()
        restoreLastPlaybackState()
        // Account state needs network round-trips, so it refreshes in the background after first paint.
        Task { await refreshPlatformAccounts() }
    }

    static func defaultDataDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("WhaleMusic", isDirectory: true)
    }

    func refreshAllLocalData() {
        refreshPlugins()
        refreshLibraryData()
        refreshDownloads()
        refreshSettingsAndCache()
        refreshLogs()
    }

    func refreshLyricsOverlays() {
        menuBarLyrics.syncVisibility()
        menuBarLyrics.updateDisplay()
        desktopLyrics.syncState()
    }

    // MARK: - Appearance
    func applyThemeMode() {
        // `NSApp` is nil in a bare XCTest process, so the appearance is only applied when a
        // real application instance exists.
        guard let app = NSApp else { return }
        switch themeMode {
        case .system:
            app.appearance = nil
        case .light:
            app.appearance = NSAppearance(named: .aqua)
        case .dark:
            app.appearance = NSAppearance(named: .darkAqua)
        }
    }

    // MARK: - Engine Events
    func handleEngineEvent(_ event: FfiWhaleEvent) {
        switch event {
        case .downloadProgress(let taskId, let receivedBytes, let totalBytes, let speedBps):
            if let idx = downloads.firstIndex(where: { $0.id == taskId }) {
                // 暂停、取消或完成前排队的进度回调不能重新激活任务。
                guard downloads[idx].state.isActive else { return }
                downloadSpeeds[taskId] = speedBps
                // Mutate in place so the row keeps its identity and only its progress updates.
                downloads[idx].receivedBytes = receivedBytes
                if let totalBytes {
                    downloads[idx].totalBytes = totalBytes
                }
                downloads[idx].state = .downloading
            } else {
                refreshDownloads()
            }
        case .downloadStateChanged(_, let state, _, _):
            // 事件可能晚于重试或删除，统一以持久化状态和实际下载档位为准。
            refreshDownloads()
            if state == .completed {
                // A finished download becomes a playable local file, so the local index may change.
                refreshLocalTracks()
            }
        case .localScanProgress(let scanned, let indexed, let finished):
            // 扫描调用返回后统一刷新全库，迟到的进度不能覆盖导入统计。
            guard isScanningLocal, !finished else { return }
            scanProgressText = "正在扫描 \(scanned) 个文件（已入库 \(indexed) 首）…"
        case .pluginLog(let pluginId, let level, let message, let timestampMs):
            let entry = FfiPluginLogEntry(
                pluginId: pluginId,
                level: level,
                message: message,
                timestampMs: timestampMs
            )
            pluginLogs.insert(entry, at: 0)
            if pluginLogs.count > 150 {
                pluginLogs.removeLast(pluginLogs.count - 150)
            }
        }
    }

    // MARK: - Playback & Queue
    func retryCurrentTrack() {
        guard currentTrack != nil else { return }
        activeAttemptCount = 0
        activeAutoAdvance = false
        wantsPlayback = true
        resolveCurrentTrack()
    }

    func playTrack(_ track: FfiTrack, inList list: [FfiTrack]? = nil) {
        guard !finishSleepTimerBeforeLeaving(for: track.uid) else { return }
        if let list, let index = list.firstIndex(where: { $0.uid == track.uid }) {
            queue = list
            currentIndex = index
        } else if let index = queue.firstIndex(where: { $0.uid == track.uid }) {
            currentIndex = index
        } else {
            let index = min(queue.count, (currentIndex ?? -1) + 1)
            queue.insert(track, at: index)
            currentIndex = index
        }
        startSelectedTrack(autoAdvance: false)
    }

    func playAtQueueIndex(_ index: Int) {
        guard queue.indices.contains(index), !finishSleepTimerBeforeLeaving(for: queue[index].uid) else { return }
        currentIndex = index
        startSelectedTrack(autoAdvance: false)
    }

    func enqueueNext(_ track: FfiTrack) {
        guard let playing = currentTrack else {
            playTrack(track)
            return
        }
        guard playing.uid != track.uid else {
            showToast("当前正在播放这首歌")
            return
        }
        // 先移走目标曲目再重新定位正在播放的条目，避免前方元素移除后索引漂移。
        queue.removeAll { $0.uid == track.uid }
        guard let index = queue.firstIndex(where: { $0.uid == playing.uid }) else { return }
        currentIndex = index
        queue.insert(track, at: index + 1)
        showToast("已添加到下一首播放：\(track.title)")
        saveLastPlaybackState(force: true)
    }

    /// Appends tracks to the end of the queue, skipping ones already queued.
    /// Returns how many were actually added so the toast can be accurate.
    @discardableResult
    func addTracksToQueue(_ tracks: [FfiTrack]) -> Int {
        guard !tracks.isEmpty else { return 0 }
        // Nothing is playing yet: start the selection as a fresh queue instead of silently queuing it.
        if currentTrack == nil {
            var unique: [FfiTrack] = []
            var seen = Set<String>()
            for track in tracks where !seen.contains(track.uid) {
                seen.insert(track.uid)
                unique.append(track)
            }
            guard let first = unique.first else { return 0 }
            playTrack(first, inList: unique)
            return unique.count
        }

        var seen = Set(queue.map(\.uid))
        var appended = 0
        for track in tracks where !seen.contains(track.uid) {
            seen.insert(track.uid)
            queue.append(track)
            appended += 1
        }
        if appended > 0 {
            saveLastPlaybackState(force: true)
        }
        return appended
    }

    func removeFromQueue(at index: Int) {
        guard queue.indices.contains(index) else { return }
        if queue.count == 1 {
            clearQueue()
            return
        }
        let wasCurrent = index == currentIndex
        if wasCurrent, finishSleepTimerBeforeLeaving(for: nil) { return }
        queue.remove(at: index)
        if wasCurrent {
            currentIndex = min(index, queue.count - 1)
            startSelectedTrack(autoAdvance: false)
        } else if let currentIndex, index < currentIndex {
            self.currentIndex = currentIndex - 1
        }
        saveLastPlaybackState(force: true)
    }

    func clearQueue() {
        // 主动清空需要落盘空快照，使下次启动不会从历史补回已经移除的曲目。
        queue.removeAll()
        currentIndex = nil
        lyricTask?.cancel()
        refreshAvailableQualities(for: nil)
        lyrics = nil
        activeLyricIndex = nil
        durationSec = 0
        playbackError = nil
        stopPlayback()
        _ = finishSleepTimerBeforeLeaving(for: nil)
    }

    func togglePlayPause() {
        if wantsPlayback || isPlaying {
            pausePlayback()
        } else {
            resumePlayback()
        }
    }

    func pausePlayback() {
        wakeTrackUID = nil
        wantsPlayback = false
        invalidateAttempt()
        audioPlayer.pause()
        isPlaying = false
        isBuffering = false
        refreshLyricsOverlays()
        audioPlayer.syncNowPlayingState()
        saveLastPlaybackState(force: true)
    }

    /// 设备切走或用户主动暂停后一律取消唤醒续播，防止耳机断开后从扬声器外放。
    func pauseForOutputChange() {
        wakeTrackUID = nil
        if wantsPlayback || isPlaying { pausePlayback() }
    }

    func handleSystemSleep() {
        let playingUID = wantsPlayback ? currentTrack?.uid : nil
        pausePlayback()
        wakeTrackUID = playingUID
        saveLastPlaybackState(force: true, synchronous: true)
    }

    func handleSystemWake() {
        defer { wakeTrackUID = nil }
        guard let wakeTrackUID, currentTrack?.uid == wakeTrackUID,
              sleepTimerDeadline.map({ $0 > Date() }) ?? true else { return }
        resumePlayback()
    }

    func handlePlayerPaused() {
        // 曲终事件和暂停观察的先后顺序不固定，曲尾交给结束通知处理。
        if durationSec > 0, currentTimeSec >= durationSec - 0.5 {
            isPlaying = false
            menuBarLyrics.updateDisplay()
        } else {
            pausePlayback()
        }
    }

    func resumePlayback() {
        guard currentTrack != nil, !wantsPlayback else { return }
        wantsPlayback = true
        if currentSource != nil, audioPlayer.resume() {
            // 播放指令受理后，等待底层确认实际出声。缓冲阶段仍能再次暂停。
            handleBufferingStateChanged(stalled: !audioPlayer.isActivelyPlaying, cachedDurationSec: nil)
        } else {
            activeAttemptCount = 0
            resolveCurrentTrack()
        }
    }

    func stopPlayback() {
        wakeTrackUID = nil
        wantsPlayback = false
        invalidateAttempt()
        currentSource = nil
        audioPlayer.stop()
        isPlaying = false
        isBuffering = false
        currentTimeSec = 0
        activeLyricIndex = nil
        refreshLyricsOverlays()
        audioPlayer.syncNowPlayingState()
        saveLastPlaybackState(force: true)
    }

    func playNext(fromEnd: Bool = false) {
        guard !queue.isEmpty, !finishSleepTimerBeforeLeaving(for: nil) else { return }
        let next = (currentIndex ?? -1) + 1
        if fromEnd && loopMode == .sequence && next == queue.count {
            stopPlayback()
            return
        }
        if loopMode == .shuffle {
            currentIndex = randomQueueIndex(avoiding: currentIndex)
        } else if !fromEnd || loopMode != .single {
            currentIndex = next % queue.count
        }
        startSelectedTrack(autoAdvance: fromEnd)
    }

    private func randomQueueIndex(avoiding current: Int?) -> Int {
        guard queue.count > 1 else { return 0 }
        var candidate = Int.random(in: 0..<queue.count)
        if candidate == current {
            candidate = (candidate + 1) % queue.count
        }
        return candidate
    }

    func playPrevious() {
        guard !queue.isEmpty else { return }
        if currentTimeSec > 4 {
            seek(to: 0)
            return
        }
        let count = queue.count
        let prevIdx = ((currentIndex ?? 0) - 1 + count) % count
        playAtQueueIndex(prevIdx)
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite, currentTrack != nil else { return }
        currentTimeSec = max(0, durationSec > 0 ? min(seconds, durationSec) : seconds)
        audioPlayer.seek(toSeconds: currentTimeSec)
        updateActiveLyricLine(forSeconds: currentTimeSec)
        audioPlayer.syncNowPlayingState()
        saveLastPlaybackState(force: true)
    }

    func setLoopMode(_ mode: LoopMode) {
        loopMode = mode
        audioPlayer.syncLoopMode(mode)
        saveLastPlaybackState(force: true)
    }

    func cycleLoopMode() {
        let next = loopMode.next()
        setLoopMode(next)
        showToast("循环模式：\(next.title)")
    }

    /// Queries the fine-grained quality tiers the current track's platform can serve.
    func refreshAvailableQualities(for track: FfiTrack?) {
        availableQualitiesTask?.cancel()
        guard let track, track.pluginId != "local" else {
            availableQualities = []
            return
        }
        availableQualitiesTask = Task {
            let fetched = (try? await engine.getAvailableQualities(track: track)) ?? []
            guard !Task.isCancelled, currentTrack?.uid == track.uid else { return }
            availableQualities = fetched
        }
    }

    /// Switches the current track's quality tier without writing the global default,
    /// resuming at the same playback position.
    func switchPlaybackQuality(_ option: FfiQualityOption) {
        guard currentTrack != nil else { return }
        activeAttemptCount = 0
        activeQualityOverride = option.id
        resolveCurrentTrack(requestedQualityLabel: option.label)
    }

    private func cancelBufferingWatchdog() {
        bufferingWatchdog?.cancel()
        bufferingWatchdog = nil
        bufferingStarted = nil
        bufferingDeadline = nil
        lastBufferedEnd = 0
    }

    private func invalidateAttempt() {
        playRequestId += 1
        resolveTask?.cancel()
        resolveTask = nil
        isLoadingTrack = false
        cancelBufferingWatchdog()
    }

    /// 根据当前失败的音质档位推算下一级更稳妥的降级目标（母带/Hi-Res -> flac -> 320k -> 128k），保障歌曲能正常出声。
    private func nextDowngradeQualityId(currentQualityId: String?, resolvedQuality: FfiAudioQuality) -> String? {
        let norm = (currentQualityId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["master", "atmos_plus", "atmos", "hires", "flac24bit"].contains(norm) {
            return "flac"
        }
        if norm == "flac" || norm == "super" || resolvedQuality == .super {
            return "320k"
        }
        if norm == "320k" || norm == "high" || norm == "192k" || norm == "standard"
            || resolvedQuality == .high || resolvedQuality == .standard {
            return "128k"
        }
        return nil
    }

    /// 自动连播遇单曲彻底失败时判断是否可跳播下一首（最多连续跳过 3 首防止死循环）。
    private func canAutoSkipNext() -> Bool {
        if queue.count <= 1 || loopMode == .single || consecutiveAutoSkipCount >= 3 {
            return false
        }
        if loopMode == .sequence {
            return (currentIndex ?? 0) + 1 < queue.count
        }
        return true
    }

    /// 在选中曲目变化的同一次主线程事件里切断旧音频，歌词与解析分别加载。
    private func startSelectedTrack(autoAdvance: Bool) {
        guard let track = currentTrack else { return }
        wakeTrackUID = nil
        wantsPlayback = true
        activeAttemptCount = 0
        activeAutoAdvance = autoAdvance
        if !autoAdvance { consecutiveAutoSkipCount = 0 }
        activeQualityOverride = nil
        shouldRecordStart = true
        lyrics = nil
        activeLyricIndex = nil
        lyricOffsetMs = lyricOffsets[track.uid] ?? 0
        currentTimeSec = 0
        durationSec = track.durationSec ?? 0
        availableQualities = []
        resolveCurrentTrack()
        refreshAvailableQualities(for: track)
        requestLyrics(for: track)
    }

    /// 重试沿用当前进度与用户的暂停意图，每次实际请求都有自己的失效边界。
    private func resolveCurrentTrack(requestedQualityLabel: String? = nil) {
        guard let track = currentTrack else { return }
        invalidateAttempt()
        audioPlayer.prepareReset()
        currentSource = nil
        attemptStarted = false
        isPlaying = false
        isBuffering = wantsPlayback
        isLoadingTrack = true
        if errorBanner == playbackError { errorBanner = nil }
        playbackError = nil
        refreshLyricsOverlays()
        audioPlayer.syncNowPlayingState()

        let request = playRequestId
        let quality = activeQualityOverride ?? settings.preferredQuality.rawKey
        let localSource = directFileSource(for: track)
        resolveTask = Task { [weak self, engine] in
            guard !Task.isCancelled else { return }
            do {
                let source: FfiPlayableSource
                if let localSource {
                    source = localSource
                } else {
                    source = try await engine.resolvePlayableAuto(track: track, qualityId: quality, allowCrossSource: true)
                }
                guard let self, request == self.playRequestId, self.currentTrack?.uid == track.uid else { return }
                self.resolveTask = nil
                self.isLoadingTrack = false
                self.currentSource = source
                if let label = requestedQualityLabel {
                    self.showToast(source.resolvedQualityId == quality
                        ? "已切换音质：\(source.resolvedQualityLabel)"
                        : "暂不支持\(label)，已切换为\(source.resolvedQualityLabel)")
                }
                self.handleBufferingStateChanged(stalled: self.wantsPlayback, cachedDurationSec: nil)
                self.audioPlayer.play(source: source, track: track, startAtSeconds: self.currentTimeSec)
            } catch {
                guard let self, request == self.playRequestId, self.currentTrack?.uid == track.uid else { return }
                self.resolveTask = nil
                self.isLoadingTrack = false
                self.handlePlaybackFailure(self.describeError(error), allowTailCompletion: false)
            }
        }
    }

    /// 用户直接打开的文件以原样播放。下载条目保留实际档位，普通本地文件不推断码率。
    private func directFileSource(for track: FfiTrack) -> FfiPlayableSource? {
        guard track.pluginId == "local", let path = extractLocalPath(from: track) else { return nil }
        let extra = Self.jsonObject(track.extraJson)
        let tier = FfiAudioQuality.allCases.first { $0.rawKey == extra["downloadQuality"] as? String }
        let qualityIds: [FfiAudioQuality: String] = [.low: "128k", .standard: "192k", .high: "320k", .super: "flac"]
        return FfiPlayableSource(
            uri: path, isLocal: true, headers: [:], quality: tier ?? .low,
            qualityId: tier.flatMap { qualityIds[$0] } ?? "local",
            qualityLabel: tier?.displayName ?? "本地音频", mimeHint: nil,
            resolvedPluginId: track.uid.hasPrefix("download:") ? "local_download" : "local",
            fallbackUsed: false, expiresAtMs: nil
        )
    }

    func handleAudioPlaybackFailure(_ message: String) {
        handlePlaybackFailure(message, allowTailCompletion: true)
    }

    /// 先摘掉旧条目再解析，避免报错、停滞和超时为同一条目重复上报或跳曲。
    private func handlePlaybackFailure(_ message: String, allowTailCompletion: Bool, durationRejected: Bool = false) {
        guard let track = currentTrack else { return }
        let source = currentSource
        if allowTailCompletion, attemptStarted, wantsPlayback, source?.isLocal == false,
           durationSec > 15, currentTimeSec >= durationSec - 3 {
            handleTrackEnded()
            return
        }
        invalidateAttempt()
        audioPlayer.prepareReset()
        isPlaying = false
        currentSource = nil
        // 时长核验失败时内核已移除候选及错误副本，不能重复上报同一次失败。
        if let source, track.pluginId != "local", !durationRejected {
            engine.reportPlaybackFailure(trackUid: track.uid, pluginId: source.resolvedPluginId ?? track.pluginId)
        }
        // 无来源的解析错误由内核先行穷举，仅允许再试一次，不能把失败归给前一首。
        let retryLimit = source == nil ? 1 : 4
        if wantsPlayback, track.pluginId != "local", activeAttemptCount < retryLimit {
            if activeAttemptCount > 0, let source,
               let lower = nextDowngradeQualityId(currentQualityId: source.qualityId, resolvedQuality: source.quality) {
                activeQualityOverride = lower
            }
            activeAttemptCount += 1
            resolveCurrentTrack()
            return
        }
        let allowSkip = wantsPlayback && activeAutoAdvance && canAutoSkipNext()
        wantsPlayback = false
        isBuffering = false
        refreshLyricsOverlays()
        audioPlayer.syncNowPlayingState()
        if finishSleepTimerBeforeLeaving(for: nil) { return }
        if allowSkip {
            consecutiveAutoSkipCount += 1
            showToast("「\(track.title)」暂不可播，已自动切换下一首")
            playNext(fromEnd: true)
        } else {
            playbackError = message
            errorBanner = message
        }
    }

    /// 同一条目的首次就绪、延后取得的有效时长和播放期间的时长变化均经过此处。
    @discardableResult
    func updateDurationFromPlayer(_ duration: Double, verifySource: Bool = false) -> Bool {
        guard duration.isFinite, duration > 0 else { return true }
        if verifySource, let track = currentTrack, track.pluginId != "local", let source = currentSource,
           let expected = track.durationSec, expected > 15,
           !engine.reportSourceDurationCheck(trackUid: track.uid, platformId: track.pluginId,
                pluginId: source.resolvedPluginId ?? track.pluginId,
                expectedDurationSec: expected, actualDurationSec: duration) {
            durationSec = expected
            handlePlaybackFailure("音频时长与原曲不符", allowTailCompletion: false, durationRejected: true)
            return false
        }
        durationSec = duration
        return true
    }

    private func requestLyrics(for track: FfiTrack) {
        lyricTask?.cancel()
        guard track.pluginId != "local" else { return }
        lyricTask = Task { [weak self, engine] in
            guard !Task.isCancelled else { return }
            let fetched = try? await engine.getLyric(track: track)
            guard let self, !Task.isCancelled, self.currentTrack?.uid == track.uid else { return }
            self.lyrics = fetched
            self.updateActiveLyricLine(forSeconds: self.currentTimeSec)
            self.refreshLyricsOverlays()
            self.audioPlayer.syncNowPlayingState()
        }
    }

    func updatePlaybackProgress(currentTimeSec: Double, durationSec: Double?) {
        guard currentTrack != nil, currentTimeSec.isFinite else { return }
        self.currentTimeSec = max(0, currentTimeSec)
        if let durationSec, durationSec.isFinite, durationSec > 0 { self.durationSec = durationSec }
        updateActiveLyricLine(forSeconds: self.currentTimeSec)
        // 节流时间戳只在实际提交快照时更新。
        saveLastPlaybackState(force: false)
    }

    func handlePlaybackStarted() {
        guard wantsPlayback, let track = currentTrack, currentSource != nil else { return }
        isPlaying = true
        isBuffering = false
        attemptStarted = true
        consecutiveAutoSkipCount = 0
        cancelBufferingWatchdog()
        if shouldRecordStart {
            shouldRecordStart = false
            try? engine.recordPlayHistory(track: track)
            refreshPlayHistory()
            saveLastPlaybackState(force: true)
        }
        refreshLyricsOverlays()
        audioPlayer.syncNowPlayingState()
        if currentSource?.isLocal == false { scheduleCacheRefresh() }
    }

    // 缓冲恢复和快速切歌只需一次后台统计，避免频繁在主线程遍历缓存目录。
    private func scheduleCacheRefresh() {
        cacheRefreshTask?.cancel()
        cacheRefreshTask = Task { [weak self, engine] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            let usage = await Task.detached(priority: .utility) {
                (engine.streamCacheSizeBytes(), engine.streamCacheTrackCount())
            }.value
            guard let self, !Task.isCancelled else { return }
            self.streamCacheBytes = usage.0
            self.streamCacheTrackCount = usage.1
        }
    }

    /// 每次停滞独立计时。仅在有效缓冲区向前增长时延展，绝不提前原超时点。
    func handleBufferingStateChanged(stalled: Bool, cachedDurationSec: Double?) {
        guard wantsPlayback, let source = currentSource else { return }
        if !stalled {
            if audioPlayer.isActivelyPlaying && !isPlaying { handlePlaybackStarted() }
            return
        }
        isPlaying = false
        isBuffering = true
        menuBarLyrics.updateDisplay()
        audioPlayer.syncNowPlayingState()
        let now = ContinuousClock.now
        let start = bufferingStarted ?? now
        bufferingStarted = start
        let initial = source.quality == .super ? 12 : 7
        var deadline = bufferingDeadline ?? start.advanced(by: .seconds(initial))
        if let end = cachedDurationSec, end > max(lastBufferedEnd, currentTimeSec) {
            lastBufferedEnd = end
            let cap = start.advanced(by: .seconds(initial * 2))
            deadline = max(deadline, min(cap, now.advanced(by: .seconds(6))))
        }
        guard deadline != bufferingDeadline else { return }
        bufferingDeadline = deadline
        bufferingWatchdog?.cancel()
        let request = playRequestId
        bufferingWatchdog = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, request == self.playRequestId, self.wantsPlayback,
                  self.isBuffering, self.bufferingDeadline == deadline else { return }
            self.handlePlaybackFailure("当前音源缓冲超时", allowTailCompletion: true)
        }
    }

    func updateActiveLyricLine(forSeconds seconds: Double) {
        guard let lines = lyrics?.lines, !lines.isEmpty else {
            if activeLyricIndex != nil {
                activeLyricIndex = nil
                menuBarLyrics.updateDisplay()
            }
            return
        }
        let timeMs = UInt64(max(0, seconds * 1000.0))
        let newIndex = LyricTimeIndex.activeLineIndex(
            in: lines,
            atTimeMs: timeMs,
            leadMs: Int64(lyricOffsetMs) + 120
        )
        if newIndex != activeLyricIndex {
            activeLyricIndex = newIndex
            menuBarLyrics.updateDisplay()
        }
    }

    func handleTrackEnded() {
        guard wantsPlayback else { return }
        playNext(fromEnd: true)
    }

    // MARK: - Lyric Preferences & Offsets
    func setLyricSizeLevel(_ level: LyricSizeLevel) {
        lyricSizeLevel = level
        saveLyricPrefs()
    }

    func setShowTranslation(_ enabled: Bool) {
        showTranslation = enabled
        saveLyricPrefs()
    }

    /// Shifts the current track's lyric sync (positive = lyrics earlier), clamped to ±15 s.
    func adjustLyricOffset(deltaMs: Int) {
        let next = max(-15_000, min(15_000, lyricOffsetMs + deltaMs))
        lyricOffsetMs = next
        if let uid = currentTrack?.uid {
            if next == 0 {
                lyricOffsets.removeValue(forKey: uid)
            } else {
                lyricOffsets[uid] = next
            }
            saveLyricOffsets()
        }
        updateActiveLyricLine(forSeconds: currentTimeSec)
    }

    func resetLyricOffset() {
        lyricOffsetMs = 0
        if let uid = currentTrack?.uid {
            lyricOffsets.removeValue(forKey: uid)
            saveLyricOffsets()
        }
        updateActiveLyricLine(forSeconds: currentTimeSec)
    }

    /// Saved sync offset for a specific track, used when restoring playback for that track.
    func lyricOffset(forTrackUid uid: String) -> Int {
        lyricOffsets[uid] ?? 0
    }

    var lyricOffsetLabel: String {
        if lyricOffsetMs == 0 { return "无偏移" }
        let seconds = Double(lyricOffsetMs) / 1000.0
        return lyricOffsetMs > 0
            ? String(format: "快 %.1f 秒", seconds)
            : String(format: "慢 %.1f 秒", abs(seconds))
    }

    // MARK: - Sleep Timer
    private func clearSleepTimerTask() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerDeadline = nil
        sleepTimerTrackUID = nil
    }

    /// Starts a countdown; on expiry either quits immediately or waits for the current track to end.
    func setSleepTimerMinutes(_ minutes: Int) {
        clearSleepTimerTask()
        let clamped = max(1, min(1440, minutes))
        let totalSec = clamped * 60
        sleepTimerDeadline = Date().addingTimeInterval(TimeInterval(totalSec))
        sleepTimerMode = .countdown
        sleepTimerSelectedMin = clamped
        sleepTimerRemainSec = totalSec

        sleepTimerTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                guard let deadline = self.sleepTimerDeadline else { return }
                let remain = Int(deadline.timeIntervalSinceNow.rounded(.up))
                if remain <= 0 {
                    self.handleSleepTimerExpired()
                    return
                }
                self.sleepTimerRemainSec = remain
            }
        }

        showToast(
            sleepTimerFinishTrack
                ? "已开启定时关闭：\(clamped) 分钟后（播完当前歌曲后关闭）"
                : "已开启定时关闭：\(clamped) 分钟后关闭应用"
        )
    }

    func setSleepTimerFinishTrack(_ enabled: Bool) {
        sleepTimerFinishTrack = enabled
        if !enabled, sleepTimerMode == .waitingTrackEnd {
            executeSleepTimerShutdown()
        }
    }

    func cancelSleepTimer(silent: Bool = false) {
        clearSleepTimerTask()
        sleepTimerMode = .off
        sleepTimerRemainSec = 0
        sleepTimerSelectedMin = 0
        if !silent {
            showToast("已关闭定时关闭")
        }
    }

    private func handleSleepTimerExpired() {
        clearSleepTimerTask()
        sleepTimerRemainSec = 0
        if sleepTimerFinishTrack, wantsPlayback, let track = currentTrack {
            sleepTimerTrackUID = track.uid
            sleepTimerMode = .waitingTrackEnd
            showToast("定时已到，将在当前歌曲播完后关闭应用")
            return
        }
        executeSleepTimerShutdown()
    }

    /// 到点后只等当时的歌曲，手动离开、清空或彻底失败也结束等待。
    private func finishSleepTimerBeforeLeaving(for nextUID: String?) -> Bool {
        guard sleepTimerMode == .waitingTrackEnd, nextUID != sleepTimerTrackUID else { return false }
        executeSleepTimerShutdown()
        return true
    }

    private func executeSleepTimerShutdown() {
        clearSleepTimerTask()
        sleepTimerMode = .off
        sleepTimerRemainSec = 0
        sleepTimerSelectedMin = 0
        showToast("定时关闭已触发，正在关闭应用")
        pausePlayback()
        saveLastPlaybackState(force: true, synchronous: true)
        NSApp?.terminate(nil)
    }

    var sleepTimerSummary: String {
        switch sleepTimerMode {
        case .waitingTrackEnd: return "播完当前歌曲后关闭"
        case .countdown: return "剩余 \(WhaleFormat.remainClock(sleepTimerRemainSec))"
        case .off: return "未开启"
        }
    }

    // MARK: - Discover
    /// Human-readable source name for badges; falls back to the plugin id.
    func pluginName(for id: String) -> String {
        if id == "local" { return "本地音频" }
        if PlatformIdentity.isBuiltin(id) {
            return plugins.first(where: { $0.id == id })?.name ?? PlatformIdentity.displayName(id)
        }
        return plugins.first(where: { $0.id == id })?.name ?? id
    }

    /// Aggregates every enabled source into one deduplicated home feed.
    ///
    /// A large candidate batch is fetched once and the first page shown immediately; the remainder
    /// is kept in a pool so "load more" appends instantly. Pool exhaustion triggers another batch
    /// from core, and cross-batch dedup keeps the list free of repeats.
    func loadHomeFeed(fromRefresh: Bool = false) async {
        guard !enabledBuiltinPlatforms.isEmpty else { return }
        let generation = UUID()
        homeGeneration = generation
        isLoadingMoreHomeTracks = false
        isLoadingHomeFeed = true
        homeMoreFailed = false
        homeFeedError = nil
        defer { if generation == homeGeneration { isLoadingHomeFeed = false } }
        do {
            let feed = try await engine.aggregateHomeFeed(
                trackLimit: UInt32(hotTrackFetchBatch),
                sheetLimit: homeSheetLimit
            )
            guard generation == homeGeneration else { return }
            var deduped: [FfiTrack] = []
            var uids = Set<String>()
            var keys = Set<String>()
            TrackListLogic.appendUnique(
                feed.tracks,
                to: &deduped,
                seenUids: &uids,
                seenKeys: &keys
            )

            let initial = Array(deduped.prefix(hotTrackPageSize))
            pendingHomeTrackPool = Array(deduped.dropFirst(initial.count))
            // Only the tracks actually shown count as "seen"; pool tracks register when displayed.
            seenHomeTrackUids = Set(initial.map(\.uid))
            seenHomeTrackKeys = Set(initial.map(TrackListLogic.dedupKey))

            homeFeedTracks = initial
            homeFeedSheets = feed.sheets
            homeFeedCanLoadMore = !initial.isEmpty
        } catch {
            guard generation == homeGeneration else { return }
            homeFeedError = describeError(error)
        }
    }

    /// Appends the next page of hot tracks, refilling the pool from core when it runs dry.
    func loadMoreHomeTracks() async {
        guard homeFeedCanLoadMore,
              !isLoadingHomeFeed,
              !isLoadingMoreHomeTracks,
              !enabledBuiltinPlatforms.isEmpty else { return }

        let generation = homeGeneration
        homeMoreFailed = false
        isLoadingMoreHomeTracks = true
        defer { if generation == homeGeneration { isLoadingMoreHomeTracks = false } }

        // 等补充请求成功再消费池，刷新抢占或失败均不会丢掉不足一页的候选。
        if pendingHomeTrackPool.count < hotTrackPageSize {
            do {
                // Request another rotation of charts; only tracks are needed, so sheetLimit is 1.
                let extra = try await engine.aggregateHomeFeed(
                    trackLimit: UInt32(hotTrackFetchBatch),
                    sheetLimit: 1
                )
                guard generation == homeGeneration else { return }
                var uids = seenHomeTrackUids.union(pendingHomeTrackPool.map(\.uid))
                var keys = seenHomeTrackKeys.union(pendingHomeTrackPool.map(TrackListLogic.dedupKey))
                TrackListLogic.appendUnique(extra.tracks, to: &pendingHomeTrackPool,
                                            seenUids: &uids, seenKeys: &keys)
            } catch {
                guard generation == homeGeneration else { return }
                homeMoreFailed = true
                errorBanner = "加载更多热门歌曲失败：\(describeError(error))"
                return
            }
        }

        let nextBatch = Array(pendingHomeTrackPool.prefix(hotTrackPageSize))
        pendingHomeTrackPool.removeFirst(nextBatch.count)
        seenHomeTrackUids.formUnion(nextBatch.map(\.uid))
        seenHomeTrackKeys.formUnion(nextBatch.map(TrackListLogic.dedupKey))
        if nextBatch.isEmpty {
            homeFeedCanLoadMore = false
        } else {
            homeFeedTracks.append(contentsOf: nextBatch)
        }
    }

    func loadDiscoverForPlugin(_ pluginId: String? = nil) async {
        let targetId = pluginId ?? selectedDiscoverPluginId ?? enabledPlugins.first?.id
        guard let targetId else {
            topListGroups = []
            recommendTags = []
            recommendSheets = []
            return
        }
        selectedDiscoverPluginId = targetId
        isLoadingDiscover = true
        defer { isLoadingDiscover = false }

        async let topListsTask = try? engine.getTopLists(pluginId: targetId)
        async let tagsTask = try? engine.getRecommendSheetTags(pluginId: targetId)
        async let sheetsTask = try? engine.getRecommendSheets(pluginId: targetId, tagId: selectedTagId, page: 1)

        topListGroups = await topListsTask ?? []
        recommendTags = await tagsTask ?? []
        recommendSheets = await sheetsTask ?? []
    }

    func loadTopListDetail(item: FfiTopListItem) async {
        isLoadingDiscover = true
        defer { isLoadingDiscover = false }
        do {
            selectedTopListTitle = item.title
            selectedTopListTracks = try await engine.getTopListDetail(
                pluginId: item.pluginId,
                extraJson: item.extraJson,
                page: 1
            )
        } catch {
            errorBanner = "加载榜单失败：\(describeError(error))"
        }
    }

    func loadRecommendSheets(tagId: String?) async {
        guard let pluginId = selectedDiscoverPluginId else { return }
        selectedTagId = tagId
        isLoadingDiscover = true
        defer { isLoadingDiscover = false }
        do {
            recommendSheets = try await engine.getRecommendSheets(pluginId: pluginId, tagId: tagId, page: 1)
        } catch {
            errorBanner = "加载推荐歌单失败：\(describeError(error))"
        }
    }

    // MARK: - Unified Detail Container
    func openCollection(_ route: CollectionDetailRoute) {
        // 成功取得路由后再收起浮层，查询失败时仍停留在原来的歌曲或搜索结果上。
        if showNowPlaying || isGlobalSearchActive {
            detailOrigins.append(DetailOrigin(collection: collectionRoute, search: isGlobalSearchActive, player: showNowPlaying))
            showNowPlaying = false
            isGlobalSearchActive = false
        }
        collectionRoute = route
    }

    func closeCollection(restoringOrigin: Bool = true) {
        if restoringOrigin, let origin = detailOrigins.popLast() {
            collectionRoute = origin.collection
            isGlobalSearchActive = origin.search
            showNowPlaying = origin.player
        } else {
            detailOrigins.removeAll()
            collectionRoute = nil
            showNowPlaying = false
        }
    }

    func openMusicSheet(_ sheet: FfiMusicSheet) {
        // 搜索和发现只打开公共歌单，个人歌单由 openCloudSheet 绑定账号。
        openCollection(CollectionDetailRoute(
            kind: .sheet,
            pluginId: sheet.pluginId,
            rawId: sheet.rawId,
            title: sheet.title,
            coverUrl: sheet.coverUrl,
            extraJson: sheet.extraJson,
            playlistId: nil,
            preloaded: sheet.tracks.isEmpty ? nil : sheet
        ))
    }

    func openAlbum(_ album: FfiAlbumItem) {
        openCollection(CollectionDetailRoute(
            kind: .album,
            pluginId: album.pluginId,
            rawId: album.rawId,
            title: album.title,
            coverUrl: album.artworkUrl,
            extraJson: album.extraJson,
            playlistId: nil,
            preloaded: nil
        ))
    }

    func openArtist(_ artist: FfiArtistItem) {
        openCollection(CollectionDetailRoute(
            kind: .artist,
            pluginId: artist.pluginId,
            rawId: artist.rawId,
            title: artist.name,
            coverUrl: artist.avatarUrl,
            extraJson: artist.extraJson,
            playlistId: nil,
            preloaded: nil
        ))
    }

    func openTopList(_ item: FfiTopListItem) {
        openCollection(CollectionDetailRoute(
            kind: .topList,
            pluginId: item.pluginId,
            rawId: item.rawId,
            title: item.title,
            coverUrl: item.coverUrl,
            extraJson: item.extraJson,
            playlistId: nil,
            preloaded: nil
        ))
    }

    func openLocalPlaylist(_ playlist: FfiPlaylist) {
        let tracks = (try? engine.getPlaylistTracks(playlistId: playlist.id)) ?? []
        // Detail header prefers the first valid track artwork, matching the HarmonyOS cover rule.
        let topCover = tracks.first(where: { !($0.artworkUrl ?? "").trimmingCharacters(in: .whitespaces).isEmpty })?
            .artworkUrl ?? playlist.coverUrl
        let preloaded = FfiMusicSheet(
            pluginId: "library",
            rawId: playlist.id,
            title: playlist.name,
            artist: nil,
            coverUrl: topCover,
            description: nil,
            playCount: nil,
            tracks: tracks,
            extraJson: "{}"
        )
        openCollection(CollectionDetailRoute(
            kind: .library,
            pluginId: "library",
            rawId: playlist.id,
            title: playlist.name,
            coverUrl: topCover,
            extraJson: "{}",
            playlistId: playlist.id,
            preloaded: preloaded
        ))
    }

    /// Resolves a track's primary artist to a detail page, searching when the track lacks an id.
    func openArtistForCurrentTrack(explicitName: String? = nil) async {
        guard let track = currentTrack, !isNavigatingDetail else { return }
        let parsed = Self.parsedArtists(of: track)
        let targetName = (explicitName ?? parsed.first?.name ?? track.artist)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetName.isEmpty, targetName != "未知歌手" else { return }
        let targetId = parsed.first { $0.name.caseInsensitiveCompare(targetName) == .orderedSame }?.id ?? ""

        if PlatformIdentity.isBuiltin(track.pluginId), !targetId.isEmpty, targetId != "0" {
            // Build an artist-specific payload; never forward the track's own `extra_json`
            // because its `id` is the song id, not the artist id.
            let payload: [String: Any] = [
                "id": targetId,
                "artistId": targetId,
                "singerId": targetId,
                "singerid": targetId,
                "singerMid": targetId,
                "singerMID": targetId,
                "name": targetName,
                "singerName": targetName
            ]
            openCollection(CollectionDetailRoute(
                kind: .artist,
                pluginId: track.pluginId,
                rawId: targetId,
                title: targetName,
                coverUrl: nil,
                extraJson: Self.jsonString(payload),
                playlistId: nil,
                preloaded: nil
            ))
            return
        }

        isNavigatingDetail = true
        defer { isNavigatingDetail = false }
        var found: [FfiArtistItem] = []
        if PlatformIdentity.isBuiltin(track.pluginId) {
            found = (try? await engine.search(
                pluginId: track.pluginId,
                query: targetName,
                page: 1,
                searchType: .artist
            ))?.artists ?? []
        }
        if found.isEmpty {
            found = (try? await engine.searchAll(
                query: targetName,
                page: 1,
                searchType: .artist
            ))?.artists ?? []
        }
        guard currentTrack?.uid == track.uid, showNowPlaying else { return }
        guard let matched = found.first(where: {
            $0.name.trimmingCharacters(in: .whitespaces).lowercased() == targetName.lowercased()
        }) else {
            showToast("未找到歌手「\(targetName)」")
            return
        }
        openArtist(matched)
    }

    /// Resolves the current track's album to a detail page, searching when the track lacks an id.
    func openAlbumForCurrentTrack() async {
        guard let track = currentTrack, !isNavigatingDetail else { return }
        let albumTitle = (track.album ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !albumTitle.isEmpty else { return }

        let extra = Self.jsonObject(track.extraJson)
        let albumId = Self.firstNonEmpty(
            extra["albumMid"], extra["albumMID"], extra["albumId"], extra["albumid"], extra["albumID"]
        )
        if PlatformIdentity.isBuiltin(track.pluginId), !albumId.isEmpty {
            // Album-specific payload; forwarding the song's `extra_json` would request the song id.
            let payload: [String: Any] = [
                "id": albumId,
                "albumId": albumId,
                "albumid": albumId,
                "albumID": albumId,
                "albumMid": albumId,
                "albumMID": albumId,
                "albumName": albumTitle,
                "title": albumTitle,
                "singerName": track.artist,
                "artist": track.artist,
                "albumPic": track.artworkUrl ?? ""
            ]
            openCollection(CollectionDetailRoute(
                kind: .album,
                pluginId: track.pluginId,
                rawId: albumId,
                title: albumTitle,
                coverUrl: track.artworkUrl,
                extraJson: Self.jsonString(payload),
                playlistId: nil,
                preloaded: nil
            ))
            return
        }

        isNavigatingDetail = true
        defer { isNavigatingDetail = false }
        let artists = Self.parsedArtists(of: track)
        let keyword = artists.first.map { "\(albumTitle) \($0.name)" } ?? albumTitle
        var found: [FfiAlbumItem] = []
        if PlatformIdentity.isBuiltin(track.pluginId) {
            found = (try? await engine.search(
                pluginId: track.pluginId,
                query: keyword,
                page: 1,
                searchType: .album
            ))?.albums ?? []
        }
        if found.isEmpty {
            found = (try? await engine.searchAll(
                query: keyword,
                page: 1,
                searchType: .album
            ))?.albums ?? []
        }
        guard currentTrack?.uid == track.uid, showNowPlaying else { return }
        guard let matched = found.first(where: {
            $0.title.trimmingCharacters(in: .whitespaces).lowercased() == albumTitle.lowercased()
        }) else {
            showToast("未找到专辑「\(albumTitle)」")
            return
        }
        openAlbum(matched)
    }

    struct ParsedArtist: Identifiable, Hashable {
        let name: String
        let id: String
    }

    /// Splits a track's artist string into individual artists, attaching the platform artist id
    /// to the first entry when the track payload carries one.
    nonisolated static func parsedArtists(of track: FfiTrack) -> [ParsedArtist] {
        let extra = jsonObject(track.extraJson)
        let fallbackId = firstNonEmpty(
            extra["artistMid"], extra["artistMID"], extra["singerMid"], extra["singerMID"],
            extra["artistId"], extra["singerId"], extra["singerid"]
        )
        // 合唱曲优先用每位歌手自己的平台标识，缺少元数据的老记录才拆分显示名。
        if let artists = extra["artists"] as? [[String: Any]] {
            let parsed = artists.compactMap { artist -> ParsedArtist? in
                let name = firstNonEmpty(artist["name"])
                guard !name.isEmpty else { return nil }
                return ParsedArtist(name: name, id: firstNonEmpty(artist["mid"], artist["id"]))
            }
            if !parsed.isEmpty { return parsed }
        }
        let parts = track.artist
            .split(whereSeparator: { $0 == "/" || $0 == "," || $0 == "、" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "未知歌手" }
        return parts.enumerated().map { index, name in
            ParsedArtist(name: name, id: index == 0 ? fallbackId : "")
        }
    }

    // MARK: - Search
    /// Unified search across every enabled source. Merging and deduplication happen in
    /// `whale-core` (`search_all_with_sort`), so both shells show identical results.
    func performSearch(loadMore: Bool = false, retry: Bool = false) async {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !enabledBuiltinPlatforms.isEmpty else {
            errorBanner = "请先在设置中启用音乐平台。"
            return
        }
        if retry {
            guard !isSearching, searchRetryPage != nil else { return }
        } else if loadMore {
            guard !isSearching, searchCanLoadMore else { return }
        }

        // Snapshot query/type/sort so a slower response cannot overwrite a newer search.
        let queryType = searchType
        let sortPref = searchSortSource
        let targetPage = retry ? (searchRetryPage ?? 1) : (loadMore ? searchPage + 1 : 1)
        let generation = UUID()
        searchGeneration = generation

        isSearching = true
        searchHasSearched = true
        if !loadMore && !retry {
            searchPage = 0
            searchCanLoadMore = false
            searchRetryPage = nil
            searchTracks = []
            searchArtists = []
            searchAlbums = []
            searchSheets = []
            searchSummary = ""
            recordSearchHistory(trimmed)
        }
        defer { if generation == searchGeneration { isSearching = false } }

        do {
            let result = try await engine.searchAllSorted(
                query: trimmed,
                page: UInt32(targetPage),
                searchType: queryType,
                preferredSource: sortPref
            )
            guard generation == searchGeneration else { return }
            searchTracks = Self.mergeSearch(searchTracks, result.tracks, id: \.uid) {
                let key = Self.searchMusicKey($0.title, $0.artist)
                return key == "|" ? $0.uid : key
            }
            searchArtists = Self.mergeSearch(searchArtists, result.artists, id: \.id) {
                Self.searchTextKey($0.name)
            }
            searchAlbums = Self.mergeSearch(searchAlbums, result.albums, id: \.id) {
                Self.searchMusicKey($0.title, $0.artist ?? "")
            }
            searchSheets = Self.mergeSearch(searchSheets, result.sheets, id: { "\($0.pluginId)::\($0.rawId)" }) {
                Self.searchTextKey($0.title)
            }
            searchRetryPage = result.sourcesFailed > 0 ? targetPage : nil
            searchPage = targetPage
            searchCanLoadMore = !result.isEnd
            let total = searchTracks.count + searchArtists.count + searchAlbums.count + searchSheets.count
            if result.sourcesSearched > 0 {
                var summary = "已搜索 \(result.sourcesSearched) 个音源 · 去重后 \(total) 条"
                if result.sourcesFailed > 0 {
                    summary += " · \(result.sourcesFailed) 个音源超时或失败"
                }
                searchSummary = summary
            } else {
                searchSummary = "去重后 \(total) 条"
            }
        } catch {
            guard generation == searchGeneration else { return }
            searchRetryPage = targetPage
            searchCanLoadMore = false
            errorBanner = "搜索失败：\(describeError(error))"
        }
    }

    // 对齐内核 normalize_dedup_text：忽略嵌套版本说明、标点和大小写。
    nonisolated static func searchTextKey(_ text: String) -> String {
        var depth = 0
        var key = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "(", "（", "[", "【", "{": depth += 1
            case ")", "）", "]", "】", "}": depth = max(0, depth - 1)
            default:
                if depth == 0 && (scalar.properties.isAlphabetic || scalar.properties.numericType != nil) {
                    key += String(scalar).lowercased()
                }
            }
        }
        return key
    }

    nonisolated static func searchMusicKey(_ title: String, _ artist: String) -> String {
        let primary = String(artist.prefix { !"/&,，、;；+".contains($0) })
        let end = primary.range(of: "feat.", options: .caseInsensitive)?.lowerBound ?? primary.endIndex
        return searchTextKey(title) + "|" + searchTextKey(String(primary[..<end]))
    }

    // 同一页重试只补缺失项，保留首个命中平台和现有顺序。
    nonisolated static func mergeSearch<Item>(_ previous: [Item], _ page: [Item],
                                              id: (Item) -> String, key: (Item) -> String) -> [Item] {
        var ids = Set(previous.map(id))
        var keys = Set(previous.map(key))
        return previous + page.filter { item in
            let value = key(item)
            guard !ids.contains(id(item)), value.isEmpty || !keys.contains(value) else { return false }
            ids.insert(id(item))
            keys.insert(value)
            return true
        }
    }

    func clearSearchResults() {
        searchGeneration = UUID()
        isSearching = false
        searchRetryPage = nil
        searchTracks = []
        searchArtists = []
        searchAlbums = []
        searchSheets = []
        searchSummary = ""
        searchHasSearched = false
        searchCanLoadMore = false
        searchPage = 1
    }

    /// Keeps the newest 12 keywords, newest first, mirroring the HarmonyOS history list.
    func recordSearchHistory(_ keyword: String) {
        let clean = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        searchHistory = [clean] + searchHistory.filter { $0 != clean }
        if searchHistory.count > 12 {
            searchHistory = Array(searchHistory.prefix(12))
        }
        saveSearchHistory()
    }

    func clearSearchHistory() {
        searchHistory = []
        saveSearchHistory()
    }

    // MARK: - Library (Favorites, Playlists, Local, History)
    func refreshLibraryData() {
        favorites = (try? engine.listFavorites()) ?? []
        favoriteIds = Set(favorites.map(\.uid))
        playlists = (try? engine.listPlaylists()) ?? []
        refreshLocalTracks()
        refreshPlayHistory()
    }

    func refreshLocalTracks() {
        do {
            localTracks = try engine.listLocalTracks()
        } catch {
            errorBanner = "读取本地曲库失败：\(describeError(error))"
        }
    }

    func refreshPlayHistory() {
        // Deduplicate keeping the newest occurrence; core returns newest-first.
        let raw = (try? engine.listPlayHistory(limit: 500)) ?? []
        var seen = Set<String>()
        var unique: [FfiTrack] = []
        for track in raw where !seen.contains(track.uid) {
            seen.insert(track.uid)
            unique.append(track)
        }
        playHistory = unique
    }

    func toggleFavorite(_ track: FfiTrack) {
        do {
            let nowFavorite = try engine.toggleFavorite(track: track)
            if nowFavorite {
                favoriteIds.insert(track.uid)
                showToast("已添加到「收藏」")
            } else {
                favoriteIds.remove(track.uid)
                showToast("已从「收藏」移除")
            }
            favorites = (try? engine.listFavorites()) ?? []
            audioPlayer.syncNowPlayingState()
        } catch {
            errorBanner = "收藏操作失败：\(describeError(error))"
        }
    }

    private var savingFavorites = false

    /// 持久化与列表回读均在后台完成。失败返回 nil，调用方据此保留选中项。
    func persistFavoritesBatch(tracks: [FfiTrack], adding: Bool) async -> Int? {
        guard !savingFavorites else { return nil }
        savingFavorites = true
        defer { savingFavorites = false }
        let initialIDs = favoriteIds
        do {
            let (changed, updated) = try await Task.detached(priority: .userInitiated) { [engine] in
                let count = adding ? try engine.addFavoritesBatch(tracks: tracks)
                                   : try engine.removeFavoritesBatch(trackUids: tracks.map(\.uid))
                return (Int(count), try engine.listFavorites())
            }.value
            // 批量提交期间若单曲收藏或同步已变动，再取当前快照以免覆盖较新的操作。
            favorites = initialIDs == favoriteIds ? updated : try engine.listFavorites()
            favoriteIds = Set(favorites.map(\.uid))
            audioPlayer.syncNowPlayingState()
            return changed
        } catch {
            errorBanner = "批量收藏操作失败：\(describeError(error))"
            return nil
        }
    }

    /// 同步入口也只返回数据库实际提交数，兼容现有调用方。
    @discardableResult
    func addFavoritesBatch(_ tracks: [FfiTrack]) -> Int {
        updateFavorites { try engine.addFavoritesBatch(tracks: tracks) }
    }

    @discardableResult
    func removeFavoritesBatch(_ trackUids: [String]) -> Int {
        updateFavorites { try engine.removeFavoritesBatch(trackUids: trackUids) }
    }

    private func updateFavorites(_ commit: () throws -> UInt32) -> Int {
        do {
            let count = try commit()
            favorites = try engine.listFavorites()
            favoriteIds = Set(favorites.map(\.uid))
            audioPlayer.syncNowPlayingState()
            return Int(count)
        } catch {
            errorBanner = "批量收藏操作失败：\(describeError(error))"
            return 0
        }
    }

    func createPlaylist(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let created = try engine.createPlaylist(name: trimmed)
            playlists = (try? engine.listPlaylists()) ?? []
            showToast("已创建歌单「\(created.name)」")
        } catch {
            errorBanner = "创建歌单失败：\(describeError(error))"
        }
    }

    func deletePlaylist(_ playlist: FfiPlaylist) {
        do {
            try engine.deletePlaylist(playlistId: playlist.id)
            playlists = (try? engine.listPlaylists()) ?? []
            if collectionRoute?.playlistId == playlist.id {
                collectionRoute = nil
            }
        } catch {
            errorBanner = "删除歌单失败：\(describeError(error))"
        }
    }

    func addTracks(_ tracks: [FfiTrack], toPlaylist playlist: FfiPlaylist) {
        guard !tracks.isEmpty else { return }
        do {
            try engine.addTracksToPlaylist(playlistId: playlist.id, tracks: tracks)
            playlists = (try? engine.listPlaylists()) ?? []
            showToast("已将 \(tracks.count) 首歌曲添加到「\(playlist.name)」")
        } catch {
            errorBanner = "添加歌曲失败：\(describeError(error))"
        }
    }

    @discardableResult
    func removeTracksFromPlaylist(playlistId: String, trackUids: [String]) -> Bool {
        guard !trackUids.isEmpty else { return false }
        do {
            _ = try engine.removeTracksFromPlaylist(playlistId: playlistId, trackUids: trackUids)
            playlists = (try? engine.listPlaylists()) ?? []
            return true
        } catch {
            errorBanner = "从歌单移除失败：\(describeError(error))"
            return false
        }
    }

    func importExternalSheet(pluginId: String, urlLike: String) async {
        do {
            let playlist = try await engine.importMusicSheet(pluginId: pluginId, urlLike: urlLike)
            playlists = (try? engine.listPlaylists()) ?? []
            openLocalPlaylist(playlist)
            showToast("成功导入歌单「\(playlist.name)」")
        } catch {
            errorBanner = "导入外部歌单失败：\(describeError(error))"
        }
    }

    func scanLocalDirectory(_ dirPath: String) {
        guard !isScanningLocal else { return }
        isScanningLocal = true
        scanProgressText = "正在扫描 \(dirPath)…"
        // The scan is blocking, so it runs detached; the outer task stays on the main actor
        // and applies the result, which keeps every mutation isolated and avoids capturing `self`
        // inside a nested concurrently-executing closure.
        let engine = self.engine
        Task { [weak self] in
            let outcome = await Task.detached { () -> Result<[FfiLocalTrack], Error> in
                do {
                    return .success(try engine.scanLocalDirectory(dirPath: dirPath))
                } catch {
                    return .failure(error)
                }
            }.value
            guard let state = self else { return }
            state.isScanningLocal = false
            switch outcome {
            case .success:
                state.refreshLocalTracks()
                state.scanProgressText = "扫描完成，曲库共 \(state.localTracks.count) 首本地音频"
            case .failure(let error):
                state.scanProgressText = nil
                state.refreshLocalTracks()
                state.errorBanner = "本地扫描失败：\(state.describeError(error))"
            }
        }
    }

    /// 先写入扫描器忽略的临时文件，再无覆盖地移动。保留同名异内容的旧副本。
    nonisolated static func stageAudioFile(_ source: URL, in directory: URL) throws -> URL {
        let manager = FileManager.default
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let temporary = directory.appendingPathComponent(UUID().uuidString + ".part")
        defer { try? manager.removeItem(at: temporary) }
        try manager.copyItem(at: source.resolvingSymlinksInPath(), to: temporary)
        var destination = directory.appendingPathComponent(source.lastPathComponent)
        var suffix = 2
        while manager.fileExists(atPath: destination.path) {
            if manager.contentsEqual(atPath: temporary.path, andPath: destination.path) {
                return destination
            }
            let stem = source.deletingPathExtension().lastPathComponent
            destination = directory.appendingPathComponent("\(stem) (\(suffix)).\(source.pathExtension)")
            suffix += 1
        }
        try manager.moveItem(at: temporary, to: destination)
        return destination
    }

    func importAudioFiles(_ urls: [URL]) {
        guard !urls.isEmpty, !isScanningLocal else { return }
        isScanningLocal = true
        scanProgressText = "正在导入 \(urls.count) 个音频文件…"
        let stagingDir = dataDirectory.appendingPathComponent("ImportedAudio", isDirectory: true)
        let engine = self.engine
        // Copying files and scanning are both blocking, so they run detached; the outer task
        // stays on the main actor to apply the outcome.
        Task { [weak self] in
            let outcome = await Task.detached { () -> Result<(Int, Int, String?), Error> in
                do {
                    try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                    var paths = Set<String>()
                    var firstError: String?
                    var failures = 0
                    for url in urls {
                        do {
                            paths.insert(try AppState.stageAudioFile(url, in: stagingDir).path)
                        } catch {
                            failures += 1
                            firstError = firstError ?? "\(url.lastPathComponent)：\(error.localizedDescription)"
                        }
                    }
                    // 单项失败仍扫描成功的副本，仅统计本批次命中的路径。
                    if !paths.isEmpty {
                        let scanned = try engine.scanLocalDirectory(dirPath: stagingDir.path)
                        let indexed = paths.intersection(scanned.map(\.filePath)).count
                        return .success((indexed, failures + paths.count - indexed, firstError))
                    }
                    return .success((0, failures, firstError))
                } catch {
                    return .failure(error)
                }
            }.value
            guard let state = self else { return }
            state.isScanningLocal = false
            switch outcome {
            case .success(let (indexed, failures, reason)):
                state.refreshLocalTracks()
                let message = "本次入库 \(indexed) 首，失败 \(failures) 个"
                state.scanProgressText = message
                state.showToast(message)
                if let reason { state.errorBanner = "导入音频失败：\(reason)" }
            case .failure(let error):
                state.scanProgressText = nil
                state.refreshLocalTracks()
                state.errorBanner = "导入音频失败：\(state.describeError(error))"
            }
        }
    }

    /// 返回失败项供多选重试，整批只重读一次曲库。
    @discardableResult
    func removeLocalTracks(_ items: [FfiLocalTrack], deleteFile: Bool) -> Set<String> {
        var failed = Set<String>()
        for item in items {
            do {
                try engine.removeLocalTrack(filePath: item.filePath, deleteFile: deleteFile)
            } catch {
                if failed.isEmpty { errorBanner = "\(item.title) 移除失败：\(describeError(error))" }
                failed.insert(item.asFfiTrack().uid)
            }
        }
        refreshLocalTracks()
        if deleteFile { refreshDownloads() }
        let action = deleteFile ? "删除文件" : "移除记录"
        showToast("\(action)成功 \(items.count - failed.count) 首，失败 \(failed.count) 首")
        return failed
    }

    func playLocalTrack(_ local: FfiLocalTrack, all: [FfiLocalTrack]? = nil) {
        let track = local.asFfiTrack()
        let list = all?.map { $0.asFfiTrack() } ?? [track]
        playTrack(track, inList: list)
    }

    // MARK: - Per-Collection Sort Preferences
    func playlistSortMode(for key: String) -> PlaylistSortMode {
        guard !key.isEmpty else { return .default }
        return playlistSortPrefs[key] ?? .default
    }

    func setPlaylistSortMode(_ mode: PlaylistSortMode, for key: String) {
        guard !key.isEmpty else { return }
        if mode == .default {
            playlistSortPrefs.removeValue(forKey: key)
        } else {
            playlistSortPrefs[key] = mode
        }
        savePlaylistSortPrefs()
    }

    // MARK: - Downloads
    func refreshDownloads() {
        do {
            downloads = try engine.listDownloads()
            let running = Set(downloads.filter { $0.state == .downloading }.map(\.id))
            downloadSpeeds = downloadSpeeds.filter { running.contains($0.key) }
        } catch {
            errorBanner = "读取下载队列失败：\(describeError(error))"
        }
    }

    /// 同一批内第二次返回同一个任务也属于复用；没有有效结果的请求计为失败。
    struct DownloadEnqueueSummary {
        private var known: Set<String>
        private(set) var added = 0
        private(set) var reused = 0
        private(set) var failed = 0

        init(existing: [FfiDownloadTask]) {
            known = Set(existing.map(\.id))
        }

        mutating func record(_ task: FfiDownloadTask?) {
            guard let task, task.state.isActive || task.state == .paused || task.isPlayable else {
                failed += 1
                return
            }
            if known.insert(task.id).inserted {
                added += 1
            } else {
                reused += 1
            }
        }
    }

    func enqueueDownload(tracks: [FfiTrack], quality: FfiAudioQuality? = nil) {
        guard !tracks.isEmpty else { return }
        let targetQuality = quality ?? settings.downloadQuality
        let targetDir = settings.downloadDir
        // 串行提交各批次，避免快速重复点击时把同一任务重复计为新增。
        let previous = enqueueTail
        enqueueTail = Task {
            await previous?.value
            var summary: DownloadEnqueueSummary
            do {
                summary = DownloadEnqueueSummary(existing: try engine.listDownloads())
            } catch {
                errorBanner = "读取下载队列失败：\(describeError(error))"
                return
            }
            // 批量接口中途抛错时没有部分结果，逐首提交以便继续后续歌曲。
            for track in tracks {
                do {
                    let result = try await engine.enqueueDownload(
                        tracks: [track], quality: targetQuality, targetDir: targetDir
                    )
                    summary.record(result.first)
                } catch {
                    if summary.failed == 0 { errorBanner = "\(track.title) 入队失败：\(describeError(error))" }
                    summary.record(nil)
                }
            }
            refreshDownloads()
            showToast("\(targetQuality.displayName) · 新增 \(summary.added) 首，复用 \(summary.reused) 首，失败 \(summary.failed) 首")
        }
    }

    /// Per-tier download state for the current track, used to label the download menu.
    func downloadState(for trackUid: String, tier: FfiAudioQuality) -> DownloadTierState {
        var hasActive = false
        for task in downloads where task.trackUid == trackUid && task.quality == tier {
            if task.isPlayable { return .completed }
            if task.state == .pending || task.state == .downloading || task.state == .paused {
                hasActive = true
            }
        }
        return hasActive ? .active : .none
    }

    enum DownloadTierState {
        case completed
        case active
        case none
    }

    /// Highest tier already downloaded for a track, so a higher tier can be labelled as an upgrade.
    func highestDownloadedTier(for trackUid: String) -> FfiAudioQuality? {
        var best: FfiAudioQuality?
        var bestRank = -1
        for task in downloads where task.trackUid == trackUid && task.isPlayable {
            let rank = TrackListLogic.qualityRank(task.quality)
            if rank > bestRank {
                bestRank = rank
                best = task.quality
            }
        }
        return best
    }

    enum DownloadAction: String {
        case pause = "暂停"
        case resume = "继续或重试"
        case cancel = "取消下载"
        case remove = "仅移除记录"
        case delete = "删除记录与文件"

        func accepts(_ task: FfiDownloadTask) -> Bool {
            switch self {
            case .pause: return task.state.isActive
            case .cancel: return task.state.isActive || task.state == .paused
            case .resume: return !task.state.isActive && !task.isPlayable
            case .remove, .delete: return true
            }
        }
    }

    /// 单条和多选走同一个入口，删除时始终按确认时的任务标识操作。
    func applyDownloadAction(_ action: DownloadAction, to tasks: [FfiDownloadTask]) async -> Set<String> {
        var failed = Set<String>()
        for task in tasks {
            do {
                switch action {
                case .pause:
                    try await engine.pauseDownload(taskId: task.id)
                case .resume:
                    // 内核会在读取时把缺失成品映射为失败态，沿用原任务重试。
                    try await engine.resumeDownload(taskId: task.id)
                case .cancel:
                    try await engine.cancelDownload(taskId: task.id)
                case .remove, .delete:
                    try await engine.deleteDownloadTask(taskId: task.id, deleteFile: action == .delete)
                }
            } catch {
                if failed.isEmpty { errorBanner = "\(task.title) 操作失败：\(describeError(error))" }
                failed.insert(task.id)
            }
        }
        refreshDownloads()
        if action == .delete { refreshLocalTracks() }
        // 任务可能已在操作期间完成，或因同档任务存在被内核跳过。
        let current = Dictionary(uniqueKeysWithValues: downloads.map { ($0.id, $0) })
        for task in tasks {
            let updated = current[task.id]
            let succeeded: Bool
            switch action {
            case .pause: succeeded = updated?.state == .paused
            case .resume: succeeded = updated?.state.isActive == true || updated?.isPlayable == true
            case .cancel: succeeded = updated?.state == .cancelled
            case .remove, .delete: succeeded = updated == nil
            }
            if !succeeded { failed.insert(task.id) }
        }
        showToast("\(action.rawValue)成功 \(tasks.count - failed.count) 项，失败 \(failed.count) 项")
        return failed
    }

    /// Resolves a download task back to its original online track so favorites stay in sync.
    func resolveDownloadActionTrack(_ task: FfiDownloadTask) -> FfiTrack {
        if !task.trackUid.trimmingCharacters(in: .whitespaces).isEmpty,
           let stored = try? engine.getTrack(trackUid: task.trackUid) {
            return stored
        }
        return task.asPlayableTrack()
    }

    func playDownloadedTask(_ task: FfiDownloadTask) {
        guard task.isPlayable else {
            if task.state == .completed {
                refreshDownloads()
                showToast("下载文件不可用，请重新授权目录或重新下载")
            } else if task.state == .failed, let msg = task.errorMsg, !msg.isEmpty {
                errorBanner = msg
            } else {
                showToast("该歌曲尚未下载完成")
            }
            return
        }
        let playable = downloads.filter(\.isPlayable).map { $0.asPlayableTrack() }
        let track = task.asPlayableTrack()
        playTrack(track, inList: playable.isEmpty ? [track] : playable)
    }

    // MARK: - Platforms & LX Custom Sources
    func refreshPlugins() {
        let previous = builtinPlatforms
        let activeIds = enabledBuiltinPlatforms.map(\.id)
        guard let updated = try? engine.listPlugins() else { return }
        plugins = updated
        if activeIds != enabledBuiltinPlatforms.map(\.id) {
            // 设置页修改平台时发现页可能已经卸载，必须在这里丢弃旧候选。
            homeGeneration = UUID()
            isLoadingHomeFeed = false
            isLoadingMoreHomeTracks = false
            homeFeedCanLoadMore = false
            homeMoreFailed = false
            homeFeedError = nil
            homeFeedTracks = []
            homeFeedSheets = []
            pendingHomeTrackPool = []
            seenHomeTrackUids = []
            seenHomeTrackKeys = []
            clearSearchResults()
            if !enabledBuiltinPlatforms.contains(where: { $0.id == searchSortSource }) {
                searchSortSource = nil
            }
        }
        let changed = previous.filter { old in
            guard let new = updated.first(where: { $0.id == old.id }) else { return true }
            return old.enabled != new.enabled || old.userVarsValues["cookie"] != new.userVarsValues["cookie"]
        }.map(\.id)
        if !changed.isEmpty {
            accountGeneration = UUID()
            isRefreshingAccounts = false
            platformAccounts.removeAll { changed.contains($0.platformId) }
            publicSheetCache.removeAll()
            if changed.contains(mineActivePlatformId) { resetCloudSession() }
        }
        if selectedDiscoverPluginId == nil || !enabledPlugins.contains(where: { $0.id == selectedDiscoverPluginId }) {
            selectedDiscoverPluginId = enabledPlugins.first?.id
        }
        ensureActivePlatformSupported()
        refreshAvailableQualities(for: currentTrack)
        refreshSourceScores()
    }

    /// 刷新 3 个内置平台（网易云、QQ、酷狗）各自对应的 LX 音源动态评分排行（按总分降序）。
    func refreshSourceScores() {
        isLoadingSourceScores = true
        defer { isLoadingSourceScores = false }
        platformSourceScores = (try? engine.listPlatformSourceScores()) ?? []
    }

    /// 重置全部或指定平台的动态音源评分并刷新视图。
    func resetSourceScores(platformId: String? = nil) {
        do {
            try engine.resetSourceScores(platformId: platformId)
            refreshSourceScores()
            showToast(platformId == nil ? "已重置全部平台音源评分" : "已重置该平台音源评分")
        } catch {
            errorBanner = "重置音源评分失败：\(describeError(error))"
        }
    }

    func refreshLogs(pluginId: String? = nil) {
        pluginLogs = engine.listLogs(pluginId: pluginId, limit: 200)
    }

    func installPlugin(fromUrl url: String) async {
        do {
            let meta = try await engine.installPluginFromUrl(url: url)
            refreshPlugins()
            showToast("已安装落雪音源「\(meta.name)」v\(meta.version)")
        } catch {
            errorBanner = "安装落雪音源失败：\(describeError(error))"
        }
    }

    func installPlugin(fromCode code: String, srcUrl: String? = nil) async {
        do {
            let meta = try await engine.installPluginFromCode(code: code, srcUrl: srcUrl)
            refreshPlugins()
            showToast("已导入落雪音源「\(meta.name)」v\(meta.version)")
        } catch {
            errorBanner = "导入落雪音源代码失败：\(describeError(error))"
        }
    }

    func importPlugins(fromUrl url: String) async {
        do {
            let metas = try await engine.importPluginsFromUrl(url: url)
            refreshPlugins()
            showToast(metas.isEmpty ? "链接中未解析到可用音源" : "已导入 \(metas.count) 个落雪音源")
        } catch {
            errorBanner = "批量导入落雪音源失败：\(describeError(error))"
        }
    }

    func setPluginEnabled(pluginId: String, enabled: Bool) {
        do {
            try engine.setPluginEnabled(pluginId: pluginId, enabled: enabled)
            refreshPlugins()
            if PlatformIdentity.isBuiltin(pluginId) {
                Task { await refreshPlatformAccounts() }
            }
        } catch {
            errorBanner = "切换音源状态失败：\(describeError(error))"
        }
    }

    func reorderLxSources(orderedIds: [String]) {
        do {
            try engine.reorderLxSources(orderedIds: orderedIds)
            refreshPlugins()
        } catch {
            errorBanner = "调整音源优先级失败：\(describeError(error))"
        }
    }

    func removePlugin(pluginId: String) {
        do {
            try engine.removePlugin(pluginId: pluginId)
            refreshPlugins()
            Task { await refreshPlatformAccounts() }
        } catch {
            errorBanner = "删除音源失败：\(describeError(error))"
        }
    }

    /// Restores built-in platforms the user deleted. Disabled ones stay disabled.
    func restoreBuiltinPlugins() {
        do {
            let restored = try engine.restoreBuiltinPlugins()
            refreshPlugins()
            showToast(restored.isEmpty ? "没有被删除的内置平台" : "已恢复 \(restored.count) 个内置平台")
        } catch {
            errorBanner = "恢复内置平台失败：\(describeError(error))"
        }
    }

    /// Re-downloads the bundled LX source scripts.
    func updateBuiltinLxSources() async {
        isUpdatingLxSources = true
        defer { isUpdatingLxSources = false }
        do {
            let updated = try await engine.updateBuiltinLxSources()
            refreshPlugins()
            showToast(updated > 0 ? "已更新 \(updated) 个内置落雪音源" : "当前音源已是最新版本")
        } catch {
            errorBanner = "更新内置落雪音源失败：\(describeError(error))"
        }
    }

    func restoreBuiltinLxSources() {
        do {
            let restored = try engine.restoreBuiltinLxSources()
            refreshPlugins()
            showToast(restored.isEmpty ? "全部内置落雪音源均已就位" : "已恢复 \(restored.count) 个内置落雪音源")
        } catch {
            errorBanner = "恢复内置落雪音源失败：\(describeError(error))"
        }
    }

    func savePluginUserVars(pluginId: String, vars: [String: String]) {
        do {
            try engine.setPluginUserVars(pluginId: pluginId, vars: vars)
            refreshPlugins()
            showToast("已保存平台 Cookie 配置")
            Task { await refreshPlatformAccounts() }
        } catch {
            errorBanner = "保存配置失败：\(describeError(error))"
        }
    }

    func runPluginDebug(pluginId: String, method: String, argsJson: String) async {
        isDebuggingPlugin = true
        defer { isDebuggingPlugin = false }
        do {
            let result = try await engine.debugPlugin(pluginId: pluginId, method: method, argsJson: argsJson)
            debugResult = result
            refreshLogs(pluginId: nil)
        } catch {
            errorBanner = "调试执行异常：\(describeError(error))"
        }
    }

    // MARK: - Platform Accounts
    /// Refreshes login state and strictly validated VIP status for every built-in platform.
    /// VIP-ness always comes from core's `is_vip`; the shell never infers it from cookies.
    func refreshPlatformAccounts() async {
        let generation = UUID()
        accountGeneration = generation
        isRefreshingAccounts = true
        defer { if generation == accountGeneration { isRefreshingAccounts = false } }
        let platforms = builtinPlatforms
        guard !platforms.isEmpty else {
            platformAccounts = []
            mineActivePlatformId = ""
            resetCloudSession()
            return
        }

        var results: [FfiPlatformAccountInfo] = []
        for plugin in platforms {
            guard generation == accountGeneration else { return }
            let hasCookie = !(plugin.userVarsValues["cookie"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard plugin.enabled, hasCookie, !PlatformIdentity.loginUnsupportedIds.contains(plugin.id) else {
                results.append(FfiPlatformAccountInfo(
                    platformId: plugin.id,
                    loggedIn: false,
                    userId: nil,
                    nickname: nil,
                    avatarUrl: nil,
                    isVip: false,
                    vipLabel: nil
                ))
                continue
            }
            if let info = try? await engine.getPlatformAccountInfo(pluginId: plugin.id) {
                results.append(info)
            } else {
                results.append(FfiPlatformAccountInfo(
                    platformId: plugin.id,
                    loggedIn: false,
                    userId: nil,
                    nickname: nil,
                    avatarUrl: nil,
                    isVip: false,
                    vipLabel: nil
                ))
            }
        }
        guard generation == accountGeneration else { return }
        let previousOwner = cloudOwner
        platformAccounts = results

        let supported = loginSupportedPlatforms.map(\.id)
        if !supported.contains(mineActivePlatformId) {
            mineActivePlatformId = results.first(where: { $0.loggedIn && supported.contains($0.platformId) })?
                .platformId ?? ""
        }
        if previousOwner != nil && previousOwner != cloudOwner { resetCloudSession() }
        await syncCloudForCurrentSelection(forceReload: false)
    }

    private func ensureActivePlatformSupported() {
        let supported = loginSupportedPlatforms.map(\.id)
        guard !mineActivePlatformId.isEmpty, !supported.contains(mineActivePlatformId) else { return }
        let fallback = platformAccounts.first { $0.loggedIn && supported.contains($0.platformId) }?.platformId ?? ""
        mineActivePlatformId = fallback
        resetCloudSession()
    }

    private func resetCloudSession() {
        cloudSession = UUID()
        cloudRequest = UUID()
        isLoadingCloudSheets = false
        isSyncingCloudCopies = false
        cloudSheets = []
        cloudLoadedOwner = nil
        cloudDetailOwner = nil
        releaseCloudPlaylistCache()
        if collectionRoute?.kind == .cloudSheet { closeCollection(restoringOrigin: false) }
    }

    func selectMinePlatform(_ platformId: String) {
        guard mineActivePlatformId != platformId else { return }
        mineActivePlatformId = platformId
        resetCloudSession()
        Task { await syncCloudForCurrentSelection(forceReload: false) }
    }

    /// 网页提取和粘贴共用一次内核提交，强制保存只由显式按钮触发。
    func verifyPastedCookie(plugin: FfiPluginMeta, cookie: String, force: Bool = false) async -> VerifyCookieOutcome {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        guard savingAccounts.insert(plugin.id).inserted else { return .failed("该账号正在保存") }
        defer { savingAccounts.remove(plugin.id) }
        let session = cloudSession

        do {
            let result = try await engine.verifyAndSavePlatformCookie(
                pluginId: plugin.id,
                cookie: trimmed,
                force: force
            )
            if result.verified {
                let shouldSelect = cloudSession == session
                // 相同凭据重新验证也应使之前的资料请求失效。
                accountGeneration = UUID()
                isRefreshingAccounts = false
                refreshPlugins()
                if shouldSelect, mineActivePlatformId != plugin.id,
                   loginSupportedPlatforms.contains(where: { $0.id == plugin.id }) {
                    mineActivePlatformId = plugin.id
                    resetCloudSession()
                }
                if !force && enabledBuiltinPlatforms.contains(where: { $0.id == plugin.id }) {
                    platformAccounts.removeAll { $0.platformId == plugin.id }
                    platformAccounts.append(result.account)
                    if let owner = cloudOwner, owner.platformId == plugin.id {
                        Task {
                            guard cloudOwner == owner else { return }
                            await syncCloudForCurrentSelection(forceReload: true)
                        }
                    }
                } else {
                    Task { await refreshPlatformAccounts() }
                }
                showToast(result.message)
                return .verified
            }
            return .notLoggedIn(result.message)
        } catch {
            return .failed(describeError(error))
        }
    }

    enum VerifyCookieOutcome {
        case verified
        case notLoggedIn(String)
        case empty
        case failed(String)
    }

    func logoutPlatform(_ platformId: String) async {
        guard let plugin = plugins.first(where: { $0.id == platformId }) else { return }
        var next = plugin.userVarsValues
        next["cookie"] = ""
        do {
            try engine.setPluginUserVars(pluginId: platformId, vars: next)
            refreshPlugins()
            await refreshPlatformAccounts()
            showToast("已退出当前平台登录")
        } catch {
            errorBanner = "退出登录失败：\(describeError(error))"
        }
    }

    // MARK: - Cloud Playlists
    /// Cloud playlists are cached per platform+account so re-entering the library is instant;
    /// switching platform or logging out releases the cache so no stale account data survives.
    func syncCloudForCurrentSelection(forceReload: Bool) async {
        guard let owner = cloudOwner else {
            if cloudLoadedOwner != nil || isLoadingCloudSheets { resetCloudSession() }
            return
        }
        if !forceReload, isLoadingCloudSheets || (cloudLoadedOwner == owner && !cloudSheets.isEmpty) {
            return
        }
        if !forceReload, let cached = cachedCloudPlaylists(platformId: owner.platformId, userId: owner.userId) {
            let sorted = Self.sortLikedCloudFirst(cached)
            cloudSheets = sorted
            cloudLoadedOwner = owner
            isLoadingCloudSheets = false
            return
        }

        // 同一账号刷新期间保留现有列表，只有最新请求可以提交结果或结束加载。
        let request = UUID()
        cloudRequest = request
        isLoadingCloudSheets = true
        defer { if request == cloudRequest && owner == cloudOwner { isLoadingCloudSheets = false } }
        do {
            let sheets = try await engine.listPlatformAccountPlaylists(pluginId: owner.platformId)
            guard request == cloudRequest, owner == cloudOwner else { return }
            let sorted = Self.sortLikedCloudFirst(sheets)
            cloudSheets = sorted
            cloudLoadedOwner = owner
            saveCachedCloudPlaylists(platformId: owner.platformId, userId: owner.userId, sheets: sorted)
        } catch {
            guard request == cloudRequest, owner == cloudOwner else { return }
            errorBanner = "读取云端歌单失败：\(describeError(error))"
        }
    }

    /// Surfaces "我喜欢" style playlists first, matching the HarmonyOS ordering.
    nonisolated static func sortLikedCloudFirst(_ sheets: [FfiMusicSheet]) -> [FfiMusicSheet] {
        var liked: [FfiMusicSheet] = []
        var rest: [FfiMusicSheet] = []
        for sheet in sheets {
            if sheet.title.contains("我喜欢") || sheet.title.contains("喜欢的音乐") {
                liked.append(sheet)
            } else {
                rest.append(sheet)
            }
        }
        return liked + rest
    }

    func openCloudSheet(_ sheet: FfiMusicSheet) {
        guard let owner = cloudOwner, owner == cloudLoadedOwner, sheet.pluginId == owner.platformId,
              cloudSheets.contains(where: { $0.id == sheet.id }) else { return }
        // 详情可能在其它页面返回时重建，归属以打开瞬间为准。
        cloudDetailOwner = owner
        openCollection(CollectionDetailRoute(
            kind: .cloudSheet,
            pluginId: sheet.pluginId,
            rawId: sheet.rawId,
            title: sheet.title,
            coverUrl: sheet.coverUrl,
            extraJson: sheet.extraJson,
            playlistId: nil,
            preloaded: sheet.tracks.isEmpty ? nil : sheet
        ))
    }

    /// Mirrors one cloud playlist into local storage so it can be edited offline.
    func syncCloudPlaylistToLocal(_ sheet: FfiMusicSheet) async {
        guard let owner = cloudOwner, owner == cloudLoadedOwner, owner.platformId == sheet.pluginId,
              !isSyncingCloudCopies, cloudSheets.contains(where: { $0.id == sheet.id }) else { return }
        isSyncingCloudCopies = true
        defer { if owner == cloudOwner { isSyncingCloudCopies = false } }
        do {
            let playlist = try await engine.syncCloudPlaylist(
                pluginId: sheet.pluginId,
                extraJson: sheet.extraJson,
                fallbackTitle: sheet.title,
                fallbackCover: sheet.coverUrl
            )
            playlists = try engine.listPlaylists()
            guard owner == cloudOwner else { return }
            showToast("已存入本地歌单「\(playlist.name)」")
        } catch {
            guard owner == cloudOwner else { return }
            errorBanner = "同步云端歌单失败：\(describeError(error))"
        }
    }

    /// Mirrors every cloud playlist of the active platform into local storage.
    func syncAllCloudPlaylistsToLocal() async {
        guard let owner = cloudOwner, !isSyncingCloudCopies else { return }
        isSyncingCloudCopies = true
        defer { if owner == cloudOwner { isSyncingCloudCopies = false } }
        do {
            // 逐单提交才能列出失败项，并在用户切换账号后停止后续同步。
            let sheets = try await engine.listPlatformAccountPlaylists(pluginId: owner.platformId)
            guard owner == cloudOwner else { return }
            var failed: [String] = []
            var totalTracks: UInt64 = 0
            for sheet in sheets {
                do {
                    let playlist = try await engine.syncCloudPlaylist(
                        pluginId: owner.platformId, extraJson: sheet.extraJson,
                        fallbackTitle: sheet.title, fallbackCover: sheet.coverUrl
                    )
                    totalTracks += playlist.trackCount
                } catch {
                    failed.append(sheet.title)
                }
                guard owner == cloudOwner else {
                    playlists = try engine.listPlaylists()
                    return
                }
            }
            playlists = try engine.listPlaylists()
            let summary = "已同步 \(sheets.count - failed.count) 个云端歌单（共 \(totalTracks) 首）"
            if failed.isEmpty {
                showToast(summary)
            } else {
                errorBanner = "\(summary)，\(failed.count) 个失败，可重试：\(failed.prefix(3).joined(separator: "、"))"
            }
        } catch {
            guard owner == cloudOwner else { return }
            errorBanner = "批量同步云端歌单失败：\(describeError(error))"
        }
    }

    private func cloudCacheURL() -> URL {
        dataDirectory.appendingPathComponent("cloud_playlist_cache.json")
    }

    private func loadCloudCacheFromDisk() {
        guard !cloudCacheLoaded else { return }
        cloudCacheLoaded = true
        // 旧版可能混存不同账号的列表和详情，升级后首次从平台重建。
        guard let payload = fileStore.read(CloudPlaylistCachePayload.self, from: cloudCacheURL()),
              payload.accountScoped == true else {
            cloudCache = nil
            return
        }
        cloudCache = payload
    }

    private func writeCloudCacheToDisk() {
        guard let cloudCache else {
            fileStore.remove(cloudCacheURL())
            return
        }
        fileStore.write(cloudCache, to: cloudCacheURL())
    }

    func cachedCloudPlaylists(platformId: String, userId: String) -> [FfiMusicSheet]? {
        loadCloudCacheFromDisk()
        guard let cloudCache,
              cloudCache.platformId == platformId,
              cloudCache.userId == userId else { return nil }
        return cloudCache.sheets.map { $0.toFfi() }
    }

    func saveCachedCloudPlaylists(platformId: String, userId: String, sheets: [FfiMusicSheet]) {
        guard !userId.isEmpty, sheets.allSatisfy({ $0.pluginId == platformId }) else { return }
        loadCloudCacheFromDisk()
        let keepDetails: [String: MusicSheetDTO]
        if let cloudCache, cloudCache.platformId == platformId, cloudCache.userId == userId {
            let currentKeys = Set(sheets.map(\.extraJson))
            keepDetails = cloudCache.details.filter { currentKeys.contains($0.key) }
        } else {
            keepDetails = [:]
        }
        cloudCache = CloudPlaylistCachePayload(
            platformId: platformId,
            userId: userId,
            sheets: sheets.map(MusicSheetDTO.init),
            details: keepDetails
        )
        writeCloudCacheToDisk()
    }

    func cachedCloudSheetDetail(platformId: String, userId: String, detailKey: String) -> FfiMusicSheet? {
        loadCloudCacheFromDisk()
        guard !userId.isEmpty, let cloudCache,
              cloudCache.platformId == platformId, cloudCache.userId == userId else { return nil }
        return cloudCache.details[detailKey]?.toFfi()
    }

    func saveCachedCloudSheetDetail(platformId: String, userId: String, detailKey: String, sheet: FfiMusicSheet) {
        loadCloudCacheFromDisk()
        guard !userId.isEmpty, sheet.pluginId == platformId,
              cloudCache?.platformId == platformId, cloudCache?.userId == userId else { return }
        cloudCache?.details[detailKey] = MusicSheetDTO(sheet)
        writeCloudCacheToDisk()
    }

    // 公共歌单只在内存中短期复用，不占用个人歌单的磁盘缓存。
    func cachedPublicSheet(_ route: CollectionDetailRoute) -> FfiMusicSheet? {
        publicSheetCache[route.id]
    }

    func savePublicSheet(_ sheet: FfiMusicSheet, for route: CollectionDetailRoute) {
        if publicSheetCache.count >= 12 { publicSheetCache.removeAll() }
        publicSheetCache[route.id] = sheet
    }

    /// Releases the cloud playlist cache from memory and disk.
    func releaseCloudPlaylistCache() {
        cloudCacheLoaded = true
        cloudCache = nil
        writeCloudCacheToDisk()
    }

    // MARK: - Settings, LAN Sync & Backup
    func refreshSettingsAndCache() {
        if let loaded = try? engine.getSettings() {
            settings = loaded
        }
        streamCacheBytes = engine.streamCacheSizeBytes()
        streamCacheTrackCount = engine.streamCacheTrackCount()
    }

    func saveSettings() {
        do {
            try engine.saveSettings(settings: settings)
            refreshSettingsAndCache()
        } catch {
            errorBanner = "保存设置失败：\(describeError(error))"
        }
    }

    func clearStreamCache() {
        do {
            try engine.clearStreamCache()
            refreshSettingsAndCache()
            showToast("已清空播放缓存")
        } catch {
            errorBanner = "清理缓存失败：\(describeError(error))"
        }
    }

    /// 歌单详情缓存了打开时的曲目，合并后也要刷新当前详情的加载任务。
    private func refreshAfterMerge() {
        refreshAllLocalData()
        if let route = collectionRoute, route.kind == .library, let id = route.playlistId {
            if playlists.contains(where: { $0.id == id }) {
                // 后台同步只刷新当前路由，不能抢走搜索或全屏播放焦点。
                collectionRoute?.extraJson = "{\"syncRevision\":\"\(UUID().uuidString)\"}"
            } else {
                collectionRoute = nil
            }
        }
        Task { await refreshPlatformAccounts() }
    }

    private func mergeDescription(_ report: FfiMergeReport) -> String {
        let result = report.merged
        let counts = "歌单 \(result.mergedPlaylists)、歌单曲目 \(report.playlistTracks)、收藏 \(result.mergedFavorites)"
        return report.missingFiles == 0 ? counts : counts + "（本机缺少 \(report.missingFiles) 个音频文件）"
    }

    private func applyLanReport(_ report: FfiMergeReport) {
        lanSyncResult = report.merged
        lanSyncStatus = "本机已合并\(mergeDescription(report))、音源 \(report.merged.mergedPlugins)"
        refreshAfterMerge()
    }

    /// 独立于设置页生命周期，只有主机收到新事务时才重读曲库。
    private func monitorLanHost(_ host: FfiLanSyncHostInfo) {
        lanHostMonitor?.cancel()
        lanHostMonitor = Task { [weak self] in
            var revision: UInt64 = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.lanHostInfo?.sessionToken == host.sessionToken else { return }
                guard let progress = self.engine.lanHostProgress() else {
                    self.lanHostInfo = nil
                    self.lanSyncStatus = "同步服务已结束，可重新开启配对"
                    // 最后一次提交可能与到期发生在同一次轮询间隔内。
                    self.refreshAfterMerge()
                    return
                }
                if progress.revision != revision, let report = progress.latest {
                    revision = progress.revision
                    self.applyLanReport(report)
                }
            }
        }
    }

    func startLanSyncHost() async {
        guard !isSyncingLan, lanHostInfo == nil else { return }
        isSyncingLan = true
        defer { isSyncingLan = false }
        do {
            let host = try await engine.startLanSyncHost()
            lanHostInfo = host
            lanSyncResult = nil
            lanSyncStatus = "请用另一台设备扫码，或复制完整配对信息到对端粘贴"
            monitorLanHost(host)
        } catch {
            errorBanner = "开启局域网同步失败：\(describeError(error))"
        }
    }

    func stopLanSyncHost() async {
        guard !isSyncingLan else { return }
        isSyncingLan = true
        defer { isSyncingLan = false }
        do {
            try await engine.stopLanSyncHost()
            lanHostMonitor?.cancel()
            lanHostMonitor = nil
            lanHostInfo = nil
            lanSyncStatus = "已停止局域网同步服务"
            refreshAfterMerge()
        } catch {
            errorBanner = "停止局域网同步失败：\(describeError(error))"
        }
    }

    func syncWithLanPeer(payload: String) async {
        guard !isSyncingLan else { return }
        isSyncingLan = true
        defer { isSyncingLan = false }
        do {
            let report = try await engine.syncWithLanPeerReport(pairingPayload: payload)
            applyLanReport(report)
        } catch {
            errorBanner = "局域网同步失败：\(describeError(error))"
        }
    }

    func exportBackup(to path: String, passphrase: String?) {
        do {
            let summary = try engine.exportBackup(path: path, passphrase: passphrase?.isEmpty == true ? nil : passphrase)
            backupStatus = "已导出歌单 \(summary.playlistsCount)、收藏 \(summary.favoritesCount)"
            showToast("备份已导出至 \(URL(fileURLWithPath: path).lastPathComponent)")
        } catch {
            errorBanner = "导出备份失败：\(describeError(error))"
        }
    }

    func importBackup(from path: String, passphrase: String?) {
        do {
            let report = try engine.importBackupReport(path: path, passphrase: passphrase?.isEmpty == true ? nil : passphrase)
            let skipped = "跳过歌单 \(report.skippedPlaylists)、歌单曲目 \(report.skippedTracks)、收藏 \(report.skippedFavorites)"
            backupStatus = "已导入\(mergeDescription(report))\n\(skipped)"
            refreshAfterMerge()
            let imported = report.merged.mergedPlaylists + report.playlistTracks + report.merged.mergedFavorites
            showToast("已导入 \(imported) 项，跳过 \(report.skippedPlaylists + report.skippedTracks + report.skippedFavorites) 项")
        } catch {
            errorBanner = "导入备份失败：\(describeError(error))"
        }
    }

    // MARK: - Persistence
    private func lastPlaybackURL() -> URL {
        dataDirectory.appendingPathComponent("last_playback.json")
    }

    private func lyricOffsetsURL() -> URL {
        dataDirectory.appendingPathComponent("lyric_offsets.json")
    }

    private func lyricPrefsURL() -> URL {
        dataDirectory.appendingPathComponent("lyric_prefs.json")
    }

    private func playlistSortPrefsURL() -> URL {
        dataDirectory.appendingPathComponent("playlist_sort_prefs.json")
    }

    private func searchHistoryURL() -> URL {
        dataDirectory.appendingPathComponent("search_history.json")
    }

    /// Persists the current track, a bounded queue, and the playback position.
    /// The queue is capped at 100 around the current index so startup deserialization stays fast.
    func saveLastPlaybackState(force: Bool, synchronous: Bool = false) {
        let now = Date().timeIntervalSince1970 * 1000
        if !force, now - lastPlaybackSaveMs < 4000 {
            return
        }
        guard currentTrack != nil || force else { return }
        lastPlaybackSaveMs = now

        var savedQueue = queue
        var savedIndex = currentIndex ?? 0
        if queue.count > 100 {
            let start = max(0, min(savedIndex - 20, queue.count - 100))
            savedQueue = Array(queue[start..<(start + 100)])
            savedIndex = max(0, savedIndex - start)
        }

        let payload = LastPlaybackPayload(
            track: currentTrack.map(TrackDTO.init),
            queue: savedQueue.map(TrackDTO.init),
            queueIndex: savedIndex,
            positionMs: currentTimeSec * 1000.0,
            durationMs: durationSec * 1000.0,
            loopMode: loopMode.rawValue,
            showTranslation: showTranslation
        )
        fileStore.write(payload, to: lastPlaybackURL(), synchronous: synchronous || queue.isEmpty)
    }

    /// Restores the previous session into a paused, not-yet-resolved state.
    /// Without an archive it falls back to the most recent history entry so the bar is never empty.
    private func restoreLastPlaybackState() {
        guard currentTrack == nil else { return }

        var restoredTrack: FfiTrack?
        var restoredQueue: [FfiTrack] = []
        var restoredIndex = 0
        var restoredPosSec: Double = 0
        var restoredDurSec: Double = 0
        var restoredLoop = LoopMode.list

        if let payload = fileStore.read(LastPlaybackPayload.self, from: lastPlaybackURL()) {
            // 空存档是用户明确清空过队列。只有旧版本根本没有存档时才从历史回填。
            guard let dto = payload.track, !dto.uid.isEmpty else { return }
            let track = dto.toFfi()
            restoredTrack = track
            restoredQueue = payload.queue.isEmpty ? [track] : payload.queue.map { $0.toFfi() }
            if restoredQueue.indices.contains(payload.queueIndex), restoredQueue[payload.queueIndex].uid == track.uid {
                restoredIndex = payload.queueIndex
            } else if let index = restoredQueue.firstIndex(where: { $0.uid == track.uid }) {
                restoredIndex = index
            } else {
                restoredQueue.insert(track, at: 0)
            }
            restoredPosSec = max(0, payload.positionMs / 1000.0)
            restoredDurSec = payload.durationMs > 0
                ? payload.durationMs / 1000.0
                : (track.durationSec ?? 0)
            restoredLoop = LoopMode(rawValue: payload.loopMode) ?? .list
        }

        if restoredTrack == nil, let first = playHistory.first {
            restoredTrack = first
            restoredQueue = Array(playHistory.prefix(50))
            restoredIndex = 0
            restoredDurSec = first.durationSec ?? 0
        }

        guard let track = restoredTrack else { return }
        queue = restoredQueue
        currentIndex = restoredIndex
        currentTimeSec = restoredPosSec
        durationSec = restoredDurSec
        loopMode = restoredLoop
        isPlaying = false
        currentSource = nil
        lyricOffsetMs = lyricOffsets[track.uid] ?? 0
        refreshAvailableQualities(for: track)
        requestLyrics(for: track)
        audioPlayer.syncLoopMode(loopMode)
        updateActiveLyricLine(forSeconds: currentTimeSec)
        refreshLyricsOverlays()
    }

    private func loadLyricOffsets() {
        guard let entries = fileStore.read([LyricOffsetEntry].self, from: lyricOffsetsURL()) else { return }
        var map: [String: Int] = [:]
        for entry in entries {
            map[entry.uid] = entry.offsetMs
        }
        lyricOffsets = map
    }

    private func saveLyricOffsets() {
        let entries = lyricOffsets
            .map { LyricOffsetEntry(uid: $0.key, offsetMs: $0.value) }
            .sorted { $0.uid < $1.uid }
        // Synchronous: another store instance (a relaunched app) must never observe a stale file.
        fileStore.write(entries, to: lyricOffsetsURL(), synchronous: true)
    }

    private func loadLyricPrefs() {
        guard let payload = fileStore.read(LyricPrefsPayload.self, from: lyricPrefsURL()) else { return }
        if let level = payload.sizeLevel, let parsed = LyricSizeLevel(rawValue: level) {
            lyricSizeLevel = parsed
        }
        if let translation = payload.showTranslation {
            showTranslation = translation
        }
    }

    private func saveLyricPrefs() {
        let payload = LyricPrefsPayload(sizeLevel: lyricSizeLevel.rawValue, showTranslation: showTranslation)
        fileStore.write(payload, to: lyricPrefsURL(), synchronous: true)
    }

    private func loadPlaylistSortPrefs() {
        guard let raw = fileStore.read([String: String].self, from: playlistSortPrefsURL()) else { return }
        var map: [String: PlaylistSortMode] = [:]
        for (key, value) in raw {
            if let mode = PlaylistSortMode(rawValue: value) {
                map[key] = mode
            }
        }
        playlistSortPrefs = map
    }

    private func savePlaylistSortPrefs() {
        let raw = playlistSortPrefs.mapValues(\.rawValue)
        fileStore.write(raw, to: playlistSortPrefsURL(), synchronous: true)
    }

    private func loadSearchHistory() {
        guard let raw = fileStore.read([String].self, from: searchHistoryURL()) else { return }
        searchHistory = raw.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private func saveSearchHistory() {
        fileStore.write(searchHistory, to: searchHistoryURL(), synchronous: true)
    }

    // MARK: - Helpers
    func showToast(_ message: String) {
        toastMessage = message
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            if toastMessage == message {
                toastMessage = nil
            }
        }
    }

    func showError(_ message: String) {
        errorBanner = message
    }

    private func extractLocalPath(from track: FfiTrack) -> String? {
        if let data = track.extraJson.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let localPath = dict["localPath"] as? String {
            return localPath
        }
        return track.rawId.isEmpty ? nil : track.rawId
    }

    func describeError(_ error: Error) -> String {
        if let ffiError = error as? FfiWhaleError {
            switch ffiError {
            case .PluginError(let msg): return "插件错误：\(msg)"
            case .FallbackExhausted(let msg): return "智能换源全部失败：\(msg)"
            case .NetworkError(let msg): return "网络异常：\(msg)"
            case .CorruptMedia(let msg): return "媒体校验失败：\(msg)"
            case .StorageError(let msg): return "存储异常：\(msg)"
            case .SyncError(let msg): return "同步异常：\(msg)"
            case .InvalidArgument(let msg): return "参数错误：\(msg)"
            }
        }
        return error.localizedDescription
    }

    nonisolated static func jsonObject(_ raw: String) -> [String: Any] {
        guard let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }

    nonisolated static func jsonString(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    /// Reads a scalar id from a JSON payload, tolerating numeric and string encodings.
    nonisolated static func firstNonEmpty(_ candidates: Any?...) -> String {
        for candidate in candidates {
            if let text = candidate as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            } else if let number = candidate as? NSNumber {
                let text = number.stringValue
                if !text.isEmpty { return text }
            }
        }
        return ""
    }
}
