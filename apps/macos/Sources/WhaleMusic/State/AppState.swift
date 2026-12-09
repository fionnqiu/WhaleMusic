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
/// `AudioPlayerController`, macOS lyrics overlays, and all 6 navigation domains.
@MainActor
@Observable
final class AppState {
    // MARK: - Core Engine & Controllers
    let engine: FfiWhaleEngine
    let audioPlayer: AudioPlayerController
    let menuBarLyrics = MenuBarLyricsController()
    let desktopLyrics = DesktopLyricsPanelController()
    private var eventBridge: EngineEventBridge?

    // MARK: - Navigation & Global UI
    var selectedDestination: SidebarDestination = .discover
    var selectedSettingsTab: SettingsTab = .plugins
    var isGlobalSearchActive = false
    var showDownloadsPopover = false
    var searchFieldFocusTrigger = UUID()
    var showNowPlaying = false
    var showQueueDrawer = false
    var showManualSwitchSheet = false
    var errorBanner: String?
    var toastMessage: String?

    // MARK: - Playback & Lyrics State
    var queue: [FfiTrack] = []
    var currentIndex: Int?
    var currentSource: FfiPlayableSource?
    // Dynamic fine-grained qualities declared by enabled sources for the current track's platform.
    var availableQualities: [FfiQualityOption] = []
    private var availableQualitiesTask: Task<Void, Never>?
    var isPlaying = false
    var isLoadingTrack = false
    var currentTimeSec: Double = 0
    var durationSec: Double = 0
    var loopMode: LoopMode = .sequential
    var playbackError: String?

    var lyrics: FfiLyricData?
    var showTranslation = true
    var activeLyricIndex: Int?

    // MARK: - Playback Source Mode (Auto vs Manual)
    var isAutoSourceSwitch = true
    var manualSourcePlatformId: String?
    var originalTrackBeforeManualSwitch: FfiTrack?
    var matchedTrackSources: [FfiTrackSourceOption] = []
    var alternativeTracks: [FfiTrack] = []
    var isSearchingAlternatives = false

    // MARK: - Discover State
    var selectedDiscoverPluginId: String?
    var topListGroups: [FfiTopListGroup] = []
    var selectedTopListTitle: String?
    var selectedTopListTracks: [FfiTrack] = []
    var recommendTags: [FfiRecommendTag] = []
    var selectedTagId: String?
    var recommendSheets: [FfiMusicSheet] = []
    var openedSheetDetail: FfiMusicSheet?
    var isLoadingDiscover = false

    // MARK: - Cross-Source Home Feed
    var homeFeedTracks: [FfiTrack] = []
    var homeFeedSheets: [FfiMusicSheet] = []
    var isLoadingHomeFeed = false
    var homeFeedError: String?

    // MARK: - Search State
    var searchQuery = ""
    var searchType: FfiSearchType = .music
    var searchSortSource: String? = nil
    var searchTracks: [FfiTrack] = []
    var searchArtists: [FfiArtistItem] = []
    var searchAlbums: [FfiAlbumItem] = []
    var searchSheets: [FfiMusicSheet] = []
    var isSearching = false
    /// Last page loaded for the merged (deduplicated) result set.
    var searchPage = 1
    /// True while at least one source still has further pages.
    var searchCanLoadMore = false
    /// Human-readable merge summary, e.g. "已搜索 12 个音源 · 去重后 38 条".
    var searchSummary = ""

    var enabledBuiltinPlatforms: [FfiPluginMeta] {
        enabledPlugins.filter { $0.sourceKind == "builtin_platform" }
    }

    // MARK: - Library State
    var favorites: [FfiTrack] = []
    var favoriteIds: Set<String> = []
    var playlists: [FfiPlaylist] = []
    var selectedPlaylist: FfiPlaylist?
    var selectedPlaylistTracks: [FfiTrack] = []
    var localTracks: [FfiLocalTrack] = []
    var playHistory: [FfiTrack] = []
    var scanProgressText: String?
    var isScanningLocal = false

    // MARK: - Downloads State
    var downloads: [FfiDownloadTask] = []
    var downloadSpeeds: [String: UInt64] = [:]

    // MARK: - Plugins & Console State
    var plugins: [FfiPluginMeta] = []
    var pluginLogs: [FfiPluginLogEntry] = []
    var debugResult: FfiPluginDebugResult?
    var isDebuggingPlugin = false

    // MARK: - Settings, LAN Sync & Backup
    var settings: FfiAppSettings
    var streamCacheBytes: UInt64 = 0
    var lanHostInfo: FfiLanSyncHostInfo?
    var lanSyncResult: FfiLanSyncResult?
    var lanSyncStatus: String?
    var isSyncingLan = false
    var backupStatus: String?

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

    var lxSources: [FfiPluginMeta] {
        plugins.filter { $0.sourceKind != "builtin_platform" }
    }

    var isCurrentTrackFavorite: Bool {
        guard let uid = currentTrack?.uid else { return false }
        return favoriteIds.contains(uid)
    }

    var activeDownloadCount: Int {
        downloads.filter { $0.state == .downloading || $0.state == .pending }.count
    }

    var completedDownloadCount: Int {
        downloads.filter { $0.state == .completed }.count
    }

    func activateGlobalSearch() {
        isGlobalSearchActive = true
        searchFieldFocusTrigger = UUID()
    }

    func dismissGlobalSearch() {
        isGlobalSearchActive = false
    }

    func openSettings(tab: SettingsTab = .plugins) {
        dismissGlobalSearch()
        selectedSettingsTab = tab
        selectedDestination = .settings
    }

    // MARK: - Initialization
    init(dataDir: URL? = nil, enableSystemOverlays: Bool = true) {
        let resolvedDir = dataDir ?? AppState.defaultDataDirectory()
        try? FileManager.default.createDirectory(at: resolvedDir, withIntermediateDirectories: true)

        do {
            self.engine = try FfiWhaleEngine(dataDir: resolvedDir.path)
        } catch {
            // Fall back to a temporary directory if Application Support is unwritable so UI still boots.
            let fallbackDir = FileManager.default.temporaryDirectory.appendingPathComponent("WhaleMusicFallback", isDirectory: true)
            try? FileManager.default.createDirectory(at: fallbackDir, withIntermediateDirectories: true)
            self.engine = try! FfiWhaleEngine(dataDir: fallbackDir.path)
        }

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
            streamCacheMaxBytes: 1_073_741_824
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

        self.audioPlayer = AudioPlayerController()
        self.audioPlayer.appState = self

        let bridge = EngineEventBridge(appState: self)
        self.eventBridge = bridge
        self.engine.setEventListener(listener: bridge)

        if enableSystemOverlays {
            BookmarkManager.shared.restoreBookmarks()
            menuBarLyrics.attach(to: self)
            desktopLyrics.attach(to: self)
        }

        refreshAllLocalData()
    }

    static func defaultDataDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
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

    // MARK: - Engine Events
    func handleEngineEvent(_ event: FfiWhaleEvent) {
        switch event {
        case .downloadProgress(let taskId, let receivedBytes, let totalBytes, let speedBps):
            downloadSpeeds[taskId] = speedBps
            if let idx = downloads.firstIndex(where: { $0.id == taskId }) {
                downloads[idx].receivedBytes = receivedBytes
                if let totalBytes {
                    downloads[idx].totalBytes = totalBytes
                }
                downloads[idx].state = .downloading
            } else {
                refreshDownloads()
            }
        case .downloadStateChanged(let taskId, let state, let localPath, let error):
            if state != .downloading {
                downloadSpeeds[taskId] = 0
            }
            if let idx = downloads.firstIndex(where: { $0.id == taskId }) {
                downloads[idx].state = state
                downloads[idx].finalPath = localPath
                downloads[idx].errorMsg = error
            }
            refreshDownloads()
        case .localScanProgress(let scanned, let indexed, let finished):
            isScanningLocal = !finished
            scanProgressText = finished
                ? "扫描完成：共扫描 \(scanned) 个文件，新增/更新 \(indexed) 首"
                : "正在扫描：已检查 \(scanned) 个文件，索引 \(indexed) 首…"
            if finished {
                refreshLocalTracks()
            }
        case .pluginLog(let pluginId, let level, let message, let timestampMs):
            let entry = FfiPluginLogEntry(
                pluginId: pluginId,
                level: level,
                message: message,
                timestampMs: timestampMs
            )
            pluginLogs.insert(entry, at: 0)
            if pluginLogs.count > 500 {
                pluginLogs.removeLast(pluginLogs.count - 500)
            }
        }
    }

    /// Resets per-track manual source lock whenever switching to another track.
    private func resetSourceModeForNewTrack() {
        isAutoSourceSwitch = true
        manualSourcePlatformId = nil
        originalTrackBeforeManualSwitch = nil
        matchedTrackSources = []
        alternativeTracks = []
    }

    // MARK: - Playback & Queue
    func playTrack(_ track: FfiTrack, inList list: [FfiTrack]? = nil) {
        resetSourceModeForNewTrack()
        if let list, !list.isEmpty {
            queue = list
            currentIndex = list.firstIndex(where: { $0.uid == track.uid }) ?? 0
        } else if let existingIndex = queue.firstIndex(where: { $0.uid == track.uid }) {
            currentIndex = existingIndex
        } else {
            queue.insert(track, at: min(queue.count, (currentIndex ?? -1) + 1))
            currentIndex = queue.firstIndex(where: { $0.uid == track.uid }) ?? 0
        }

        Task {
            await loadAndPlayCurrentTrack()
        }
    }

    func playAtQueueIndex(_ index: Int) {
        guard queue.indices.contains(index) else { return }
        resetSourceModeForNewTrack()
        currentIndex = index
        Task {
            await loadAndPlayCurrentTrack()
        }
    }

    func enqueueNext(_ track: FfiTrack) {
        if queue.isEmpty {
            playTrack(track)
            return
        }
        let insertAt = min(queue.count, (currentIndex ?? 0) + 1)
        queue.removeAll { $0.uid == track.uid }
        queue.insert(track, at: min(insertAt, queue.count))
        showToast("已添加到下一首播放：\(track.title)")
    }

    func removeFromQueue(at index: Int) {
        guard queue.indices.contains(index) else { return }
        let wasCurrent = index == currentIndex
        queue.remove(at: index)
        if queue.isEmpty {
            currentIndex = nil
            currentSource = nil
            isPlaying = false
            lyrics = nil
            activeLyricIndex = nil
            audioPlayer.stop()
            refreshLyricsOverlays()
            return
        }
        if wasCurrent {
            currentIndex = min(index, queue.count - 1)
            Task { await loadAndPlayCurrentTrack() }
        } else if let currentIndex, index < currentIndex {
            self.currentIndex = currentIndex - 1
        }
    }

    func clearQueue() {
        queue.removeAll()
        currentIndex = nil
        currentSource = nil
        isPlaying = false
        lyrics = nil
        activeLyricIndex = nil
        audioPlayer.stop()
        refreshLyricsOverlays()
    }

    func togglePlayPause() {
        if isPlaying {
            pausePlayback()
        } else {
            resumePlayback()
        }
    }

    func pausePlayback() {
        audioPlayer.pause()
        isPlaying = false
        menuBarLyrics.updateDisplay()
    }

    func resumePlayback() {
        if currentSource == nil, currentTrack != nil {
            Task { await loadAndPlayCurrentTrack() }
            return
        }
        audioPlayer.resume()
        isPlaying = currentSource != nil
        menuBarLyrics.updateDisplay()
    }

    func playNext(fromEnd: Bool = false) {
        guard !queue.isEmpty else { return }
        if fromEnd && loopMode == .repeatOne {
            seek(to: 0)
            audioPlayer.resume()
            isPlaying = true
            return
        }
        switch loopMode {
        case .sequential, .repeatOne:
            let nextIdx = ((currentIndex ?? -1) + 1) % queue.count
            currentIndex = nextIdx
        case .shuffle:
            if queue.count == 1 {
                currentIndex = 0
            } else {
                var candidate = Int.random(in: 0..<queue.count)
                if candidate == currentIndex {
                    candidate = (candidate + 1) % queue.count
                }
                currentIndex = candidate
            }
        }
        resetSourceModeForNewTrack()
        Task {
            await loadAndPlayCurrentTrack()
        }
    }

    func playPrevious() {
        guard !queue.isEmpty else { return }
        if currentTimeSec > 4 {
            seek(to: 0)
            return
        }
        let count = queue.count
        let prevIdx = ((currentIndex ?? 0) - 1 + count) % count
        currentIndex = prevIdx
        resetSourceModeForNewTrack()
        Task {
            await loadAndPlayCurrentTrack()
        }
    }

    func seek(to seconds: Double) {
        currentTimeSec = max(0, seconds)
        audioPlayer.seek(toSeconds: currentTimeSec)
        updateActiveLyricLine(forSeconds: currentTimeSec)
    }

    func cycleLoopMode() {
        loopMode = loopMode.next()
        showToast("循环模式：\(loopMode.title)")
    }

    /// 查询当前歌曲所属平台在已启用音源下支持的细粒度音质列表，用于动态渲染播控音质菜单。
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

    /// 临时切换当前正在播放歌曲的音质档位（不写入全局默认设置），并保持原播放进度续播。
    func switchPlaybackQuality(_ option: FfiQualityOption) {
        guard currentTrack != nil else { return }
        let resumeSec = currentTimeSec
        Task {
            await loadAndPlayCurrentTrack(
                qualityIdOverride: option.id,
                requestedQualityLabel: option.label,
                resumeAtSeconds: resumeSec
            )
        }
    }

    func loadAndPlayCurrentTrack(
        qualityIdOverride: String? = nil,
        requestedQualityLabel: String? = nil,
        resumeAtSeconds: Double = 0
    ) async {
        guard let track = currentTrack else { return }
        let isQualitySwitch = qualityIdOverride != nil
        isLoadingTrack = true
        playbackError = nil
        if resumeAtSeconds <= 1.0 {
            currentTimeSec = 0
        }
        durationSec = track.durationSec ?? 0
        if !isQualitySwitch {
            lyrics = nil
            activeLyricIndex = nil
            refreshAvailableQualities(for: track)
        }

        do {
            let source: FfiPlayableSource
            if track.pluginId == "local", let localPath = extractLocalPath(from: track) {
                source = FfiPlayableSource(
                    uri: localPath,
                    isLocal: true,
                    headers: [:],
                    quality: .super,
                    qualityId: "flac",
                    qualityLabel: "本地文件",
                    mimeHint: nil,
                    resolvedPluginId: "local",
                    fallbackUsed: false,
                    expiresAtMs: nil
                )
            } else {
                // 常规播流按设置的 4 档「播放音质」解析并在缺失时自动降档；
                // 单曲手动切换音质时传具体细粒度 qualityIdOverride（可高于全局默认），自动匹配对应音源。
                let targetQualityId = qualityIdOverride ?? settings.preferredQuality.rawKey
                source = try await engine.resolvePlayableAuto(
                    track: track,
                    qualityId: targetQualityId,
                    allowCrossSource: isAutoSourceSwitch
                )
            }

            // Guard against rapid track switching while the previous async resolve was in flight.
            guard currentTrack?.uid == track.uid else { return }

            currentSource = source
            isPlaying = true
            audioPlayer.play(source: source, track: track, startAtSeconds: resumeAtSeconds)
            try? engine.recordPlayHistory(track: track)
            refreshPlayHistory()
            refreshLyricsOverlays()

            if let requestedId = qualityIdOverride {
                if source.resolvedQualityId != requestedId {
                    showToast("当前音源暂不支持「\(requestedQualityLabel ?? requestedId)」，已自动降级为「\(source.resolvedQualityLabel)」")
                } else {
                    showToast("已切换至「\(source.resolvedQualityLabel)」")
                }
            }

            if !isQualitySwitch || lyrics == nil {
                await fetchLyrics(for: track)
            }
        } catch {
            if currentTrack?.uid == track.uid {
                isPlaying = false
                currentSource = nil
                playbackError = describeError(error)
                errorBanner = playbackError
            }
        }
        isLoadingTrack = false
    }

    private func fetchLyrics(for track: FfiTrack) async {
        do {
            let fetched = try await engine.getLyric(track: track)
            guard currentTrack?.uid == track.uid else { return }
            lyrics = fetched
            updateActiveLyricLine(forSeconds: currentTimeSec)
        } catch {
            // Missing lyrics should not interrupt playback.
            lyrics = nil
        }
    }

    func updateDurationFromPlayer(_ duration: Double) {
        durationSec = duration
    }

    func updatePlaybackProgress(currentTimeSec: Double, durationSec: Double?) {
        self.currentTimeSec = currentTimeSec
        if let durationSec, durationSec > 0 {
            self.durationSec = durationSec
        }
        updateActiveLyricLine(forSeconds: currentTimeSec)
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
        let newIndex = LyricTimeIndex.activeLineIndex(in: lines, atTimeMs: timeMs)
        if newIndex != activeLyricIndex {
            activeLyricIndex = newIndex
            menuBarLyrics.updateDisplay()
        }
    }

    func handleTrackEnded() {
        playNext(fromEnd: true)
    }

    func handleAudioPlaybackFailure(_ message: String) {
        isPlaying = false
        playbackError = message
        errorBanner = "播放错误：\(message)"
        menuBarLyrics.updateDisplay()
    }

    /// Probes every enabled built-in platform and keeps only platforms that
    /// carry a matching copy of `track` (score >= 65) for manual source switching.
    func searchAlternativeSources(for track: FfiTrack) async {
        isSearchingAlternatives = true
        matchedTrackSources = []
        alternativeTracks = []
        let probeTrack = originalTrackBeforeManualSwitch ?? track
        do {
            let options = try await engine.findTrackSources(track: probeTrack)
            matchedTrackSources = options
            alternativeTracks = options.map(\.track)
        } catch {
            errorBanner = "探测可用音源失败：\(describeError(error))"
        }
        isSearchingAlternatives = false
    }

    func selectAutoSourceSwitch() {
        showManualSwitchSheet = false
        isAutoSourceSwitch = true
        manualSourcePlatformId = nil
        if let original = originalTrackBeforeManualSwitch,
           let idx = currentIndex,
           queue.indices.contains(idx) {
            queue[idx] = original
        }
        originalTrackBeforeManualSwitch = nil
        showToast("已开启自动换源")
        Task { await loadAndPlayCurrentTrack() }
    }

    func selectManualSource(_ option: FfiTrackSourceOption) {
        showManualSwitchSheet = false
        if originalTrackBeforeManualSwitch == nil, let cur = currentTrack {
            originalTrackBeforeManualSwitch = cur
        }
        isAutoSourceSwitch = false
        manualSourcePlatformId = option.pluginId
        if let idx = currentIndex, queue.indices.contains(idx) {
            queue[idx] = option.track
            showToast("已手动切换至：\(option.pluginName)")
            Task { await loadAndPlayCurrentTrack() }
        } else {
            Task { await loadAndPlayCurrentTrack() }
        }
    }

    func switchToAlternativeTrack(_ alternative: FfiTrack) {
        if let matched = matchedTrackSources.first(where: { $0.track.uid == alternative.uid }) {
            selectManualSource(matched)
            return
        }
        showManualSwitchSheet = false
        if originalTrackBeforeManualSwitch == nil, let cur = currentTrack {
            originalTrackBeforeManualSwitch = cur
        }
        isAutoSourceSwitch = false
        manualSourcePlatformId = alternative.pluginId
        if let idx = currentIndex, queue.indices.contains(idx) {
            queue[idx] = alternative
            Task { await loadAndPlayCurrentTrack() }
        } else {
            playTrack(alternative)
        }
    }

    // MARK: - Discover
    /// Human-readable source name for badges; falls back to the plugin id.
    func pluginName(for id: String) -> String {
        enabledPlugins.first(where: { $0.id == id })?.name ?? id
    }

    /// Aggregates every enabled source into one deduplicated home feed.
    /// Merging/deduplication lives in `whale-core` so both shells share it.
    func loadHomeFeed() async {
        guard !enabledPlugins.isEmpty else {
            homeFeedTracks = []
            homeFeedSheets = []
            homeFeedError = nil
            return
        }
        isLoadingHomeFeed = true
        homeFeedError = nil
        do {
            let feed = try await engine.aggregateHomeFeed(trackLimit: 40, sheetLimit: 30)
            homeFeedTracks = feed.tracks
            homeFeedSheets = feed.sheets
        } catch {
            homeFeedError = describeError(error)
        }
        isLoadingHomeFeed = false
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

    func openMusicSheet(_ sheet: FfiMusicSheet) async {
        isLoadingDiscover = true
        defer { isLoadingDiscover = false }
        do {
            openedSheetDetail = try await engine.getMusicSheetInfo(
                pluginId: sheet.pluginId,
                extraJson: sheet.extraJson,
                page: 1
            )
        } catch {
            errorBanner = "加载歌单详情失败：\(describeError(error))"
        }
    }

    func openAlbum(_ album: FfiAlbumItem) async {
        isLoadingDiscover = true
        defer { isLoadingDiscover = false }
        do {
            openedSheetDetail = try await engine.getAlbumInfo(
                pluginId: album.pluginId,
                extraJson: album.extraJson,
                page: 1
            )
        } catch {
            errorBanner = "加载专辑详情失败：\(describeError(error))"
        }
    }

    func openArtist(_ artist: FfiArtistItem) async {
        isLoadingDiscover = true
        defer { isLoadingDiscover = false }
        do {
            openedSheetDetail = try await engine.getArtistWorks(
                pluginId: artist.pluginId,
                extraJson: artist.extraJson,
                page: 1
            )
        } catch {
            errorBanner = "加载歌手详情失败：\(describeError(error))"
        }
    }

    // MARK: - Search
    /// Unified search across every enabled source. Merging and deduplication
    /// happen in `whale-core` (`search_all_with_sort`), using the same rules as
    /// the home feed, so both shells show identical results.
    func performSearch(loadMore: Bool = false) async {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !enabledPlugins.isEmpty else {
            errorBanner = "没有已启用的音源插件，请先在「设置 › 音源中心」导入并启用插件。"
            return
        }
        guard !(isSearching && loadMore) else { return }

        // Snapshot the query/type/sort so a slower response cannot overwrite the
        // results of a newer search when the user edits the query or sort mid-flight.
        let queryType = searchType
        let sortPref = searchSortSource
        let targetPage = loadMore ? searchPage + 1 : 1

        isSearching = true
        if !loadMore {
            searchTracks = []
            searchArtists = []
            searchAlbums = []
            searchSheets = []
            searchSummary = ""
        }
        defer { isSearching = false }

        do {
            let result = try await engine.searchAllSorted(
                query: trimmed,
                page: UInt32(targetPage),
                searchType: queryType,
                preferredSource: sortPref
            )
            guard queryType == searchType,
                  sortPref == searchSortSource,
                  trimmed == searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) else {
                // The user moved on; drop this stale response.
                return
            }
            if loadMore {
                // Dedup by uid before appending in case sources overlap pages.
                let known = Set(searchTracks.map(\.uid))
                searchTracks += result.tracks.filter { !known.contains($0.uid) }
                searchArtists += result.artists
                searchAlbums += result.albums
                searchSheets += result.sheets
            } else {
                searchTracks = result.tracks
                searchArtists = result.artists
                searchAlbums = result.albums
                searchSheets = result.sheets
            }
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
            errorBanner = "搜索失败：\(describeError(error))"
        }
    }

    // MARK: - Library (Favorites, Playlists, Local, History)
    func refreshLibraryData() {
        favorites = (try? engine.listFavorites()) ?? []
        favoriteIds = Set(favorites.map(\.uid))
        playlists = (try? engine.listPlaylists()) ?? []
        if let selected = selectedPlaylist {
            if let updated = playlists.first(where: { $0.id == selected.id }) {
                selectedPlaylist = updated
                selectedPlaylistTracks = (try? engine.getPlaylistTracks(playlistId: updated.id)) ?? []
            } else {
                selectedPlaylist = nil
                selectedPlaylistTracks = []
            }
        }
        refreshLocalTracks()
        refreshPlayHistory()
    }

    func refreshLocalTracks() {
        localTracks = (try? engine.listLocalTracks()) ?? []
    }

    func refreshPlayHistory() {
        playHistory = (try? engine.listPlayHistory(limit: 500)) ?? []
    }

    func toggleFavorite(_ track: FfiTrack) {
        do {
            let nowFavorite = try engine.toggleFavorite(track: track)
            if nowFavorite {
                favoriteIds.insert(track.uid)
                showToast("已添加到我喜欢")
            } else {
                favoriteIds.remove(track.uid)
                showToast("已取消喜欢")
            }
            favorites = (try? engine.listFavorites()) ?? []
        } catch {
            errorBanner = "收藏操作失败：\(describeError(error))"
        }
    }

    func createPlaylist(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let created = try engine.createPlaylist(name: trimmed)
            playlists = (try? engine.listPlaylists()) ?? []
            selectPlaylist(created)
            showToast("已创建歌单「\(created.name)」")
        } catch {
            errorBanner = "创建歌单失败：\(describeError(error))"
        }
    }

    func deletePlaylist(_ playlist: FfiPlaylist) {
        do {
            try engine.deletePlaylist(playlistId: playlist.id)
            if selectedPlaylist?.id == playlist.id {
                selectedPlaylist = nil
                selectedPlaylistTracks = []
            }
            playlists = (try? engine.listPlaylists()) ?? []
        } catch {
            errorBanner = "删除歌单失败：\(describeError(error))"
        }
    }

    func selectPlaylist(_ playlist: FfiPlaylist) {
        selectedPlaylist = playlist
        selectedPlaylistTracks = (try? engine.getPlaylistTracks(playlistId: playlist.id)) ?? []
    }

    func addTracks(_ tracks: [FfiTrack], toPlaylist playlist: FfiPlaylist) {
        do {
            try engine.addTracksToPlaylist(playlistId: playlist.id, tracks: tracks)
            refreshLibraryData()
            showToast("已添加 \(tracks.count) 首到「\(playlist.name)」")
        } catch {
            errorBanner = "添加歌曲失败：\(describeError(error))"
        }
    }

    func importExternalSheet(pluginId: String, urlLike: String) async {
        do {
            let playlist = try await engine.importMusicSheet(pluginId: pluginId, urlLike: urlLike)
            refreshLibraryData()
            selectPlaylist(playlist)
            showToast("成功导入歌单「\(playlist.name)」")
        } catch {
            errorBanner = "导入外部歌单失败：\(describeError(error))"
        }
    }

    func scanLocalDirectory(_ dirPath: String) {
        isScanningLocal = true
        scanProgressText = "正在扫描 \(dirPath)…"
        Task.detached { [engine] in
            do {
                let scanned = try engine.scanLocalDirectory(dirPath: dirPath)
                await MainActor.run {
                    self.isScanningLocal = false
                    self.localTracks = scanned
                    self.scanProgressText = "扫描完成：共 \(scanned.count) 首本地音频"
                }
            } catch {
                await MainActor.run {
                    self.isScanningLocal = false
                    self.errorBanner = "本地扫描失败：\(self.describeError(error))"
                }
            }
        }
    }

    // MARK: - Downloads
    func refreshDownloads() {
        downloads = (try? engine.listDownloads()) ?? []
    }

    func enqueueDownload(tracks: [FfiTrack], quality: FfiAudioQuality? = nil) {
        guard !tracks.isEmpty else { return }
        let targetQuality = quality ?? settings.downloadQuality
        let targetDir = settings.downloadDir
        Task {
            do {
                _ = try await engine.enqueueDownload(tracks: tracks, quality: targetQuality, targetDir: targetDir)
                refreshDownloads()
                showToast("已加入下载队列（\(tracks.count) 首）")
            } catch {
                errorBanner = "下载入队失败：\(describeError(error))"
            }
        }
    }

    func pauseDownload(taskId: String) {
        Task {
            do {
                try await engine.pauseDownload(taskId: taskId)
                refreshDownloads()
            } catch {
                errorBanner = "暂停下载失败：\(describeError(error))"
            }
        }
    }

    func resumeDownload(taskId: String) {
        Task {
            do {
                try await engine.resumeDownload(taskId: taskId)
                refreshDownloads()
            } catch {
                errorBanner = "恢复下载失败：\(describeError(error))"
            }
        }
    }

    func cancelDownload(taskId: String) {
        Task {
            do {
                try await engine.cancelDownload(taskId: taskId)
                refreshDownloads()
            } catch {
                errorBanner = "取消下载失败：\(describeError(error))"
            }
        }
    }

    // MARK: - Platforms & LX Custom Sources
    func refreshPlugins() {
        plugins = (try? engine.listPlugins()) ?? []
        if selectedDiscoverPluginId == nil || !enabledPlugins.contains(where: { $0.id == selectedDiscoverPluginId }) {
            selectedDiscoverPluginId = enabledPlugins.first?.id
        }
        refreshAvailableQualities(for: currentTrack)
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

    func setPluginEnabled(pluginId: String, enabled: Bool) {
        do {
            try engine.setPluginEnabled(pluginId: pluginId, enabled: enabled)
            refreshPlugins()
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

    func savePluginUserVars(pluginId: String, vars: [String: String]) {
        do {
            try engine.setPluginUserVars(pluginId: pluginId, vars: vars)
            refreshPlugins()
            showToast("已保存平台 Cookie 配置")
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

    // MARK: - Settings, LAN Sync & Backup
    func refreshSettingsAndCache() {
        if let loaded = try? engine.getSettings() {
            settings = loaded
        }
        streamCacheBytes = engine.streamCacheSizeBytes()
    }

    func saveSettings() {
        do {
            try engine.saveSettings(settings: settings)
        } catch {
            errorBanner = "保存设置失败：\(describeError(error))"
        }
    }

    func clearStreamCache() {
        do {
            try engine.clearStreamCache()
            streamCacheBytes = engine.streamCacheSizeBytes()
            showToast("在线试听缓存已清空")
        } catch {
            errorBanner = "清理缓存失败：\(describeError(error))"
        }
    }

    func startLanSyncHost() async {
        isSyncingLan = true
        defer { isSyncingLan = false }
        do {
            lanHostInfo = try await engine.startLanSyncHost()
            lanSyncStatus = "局域网同步主机已开启，等待设备扫码或输入配对码…"
        } catch {
            errorBanner = "开启局域网同步失败：\(describeError(error))"
        }
    }

    func stopLanSyncHost() async {
        do {
            try await engine.stopLanSyncHost()
            lanHostInfo = nil
            lanSyncStatus = "局域网同步主机已关闭"
        } catch {
            errorBanner = "停止局域网同步失败：\(describeError(error))"
        }
    }

    func syncWithLanPeer(payload: String) async {
        isSyncingLan = true
        defer { isSyncingLan = false }
        do {
            let result = try await engine.syncWithLanPeer(pairingPayload: payload)
            lanSyncResult = result
            lanSyncStatus = "同步成功：音源 +\(result.mergedPlugins)、歌单 +\(result.mergedPlaylists)、收藏 +\(result.mergedFavorites)"
            refreshAllLocalData()
        } catch {
            errorBanner = "局域网同步失败：\(describeError(error))"
        }
    }

    func exportBackup(to path: String, passphrase: String?) {
        do {
            let summary = try engine.exportBackup(path: path, passphrase: passphrase?.isEmpty == true ? nil : passphrase)
            backupStatus = "备份导出成功（音源 \(summary.pluginsCount) / 歌单 \(summary.playlistsCount) / 收藏 \(summary.favoritesCount)）"
            showToast("备份已导出至 \(URL(fileURLWithPath: path).lastPathComponent)")
        } catch {
            errorBanner = "导出备份失败：\(describeError(error))"
        }
    }

    func importBackup(from path: String, passphrase: String?) {
        do {
            let summary = try engine.importBackup(path: path, passphrase: passphrase?.isEmpty == true ? nil : passphrase)
            backupStatus = "备份恢复完成（音源 \(summary.pluginsCount) / 歌单 \(summary.playlistsCount) / 收藏 \(summary.favoritesCount)）"
            refreshAllLocalData()
            showToast("已恢复备份数据")
        } catch {
            errorBanner = "导入备份失败：\(describeError(error))"
        }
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

    private func extractLocalPath(from track: FfiTrack) -> String? {
        if let data = track.extraJson.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let localPath = dict["localPath"] as? String {
            return localPath
        }
        return track.rawId.isEmpty ? nil : track.rawId
    }

    private func describeError(_ error: Error) -> String {
        if let ffiError = error as? FfiWhaleError {
            switch ffiError {
            case .PluginError(let msg): return "插件错误: \(msg)"
            case .FallbackExhausted(let msg): return "智能换源全部失败: \(msg)"
            case .NetworkError(let msg): return "网络异常: \(msg)"
            case .CorruptMedia(let msg): return "媒体校验失败: \(msg)"
            case .StorageError(let msg): return "存储异常: \(msg)"
            case .SyncError(let msg): return "同步异常: \(msg)"
            case .InvalidArgument(let msg): return "参数错误: \(msg)"
            }
        }
        return error.localizedDescription
    }
}
