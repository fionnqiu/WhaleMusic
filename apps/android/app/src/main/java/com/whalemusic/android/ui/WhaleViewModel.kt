package com.whalemusic.android.ui

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.whalemusic.android.core.WhaleEngineRepository
import com.whalemusic.android.core.WhaleEngineUnavailableException
import com.whalemusic.android.local.MediaStoreAudioEntry
import com.whalemusic.android.overlay.FloatingLyricsState
import com.whalemusic.android.playback.PlaybackBridge
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.whale_ffi_uniffi.FfiAlbumItem
import uniffi.whale_ffi_uniffi.FfiAppSettings
import uniffi.whale_ffi_uniffi.FfiArtistItem
import uniffi.whale_ffi_uniffi.FfiAudioQuality
import uniffi.whale_ffi_uniffi.FfiBackupSummary
import uniffi.whale_ffi_uniffi.FfiDownloadTask
import uniffi.whale_ffi_uniffi.FfiFallbackPolicy
import uniffi.whale_ffi_uniffi.FfiLanSyncHostInfo
import uniffi.whale_ffi_uniffi.FfiLanSyncResult
import uniffi.whale_ffi_uniffi.FfiLocalTrack
import uniffi.whale_ffi_uniffi.FfiLyricData
import uniffi.whale_ffi_uniffi.FfiLyricLine
import uniffi.whale_ffi_uniffi.FfiMusicSheet
import uniffi.whale_ffi_uniffi.FfiPlayableSource
import uniffi.whale_ffi_uniffi.FfiPlaylist
import uniffi.whale_ffi_uniffi.FfiPluginDebugResult
import uniffi.whale_ffi_uniffi.FfiPluginLogEntry
import uniffi.whale_ffi_uniffi.FfiPluginMeta
import uniffi.whale_ffi_uniffi.FfiRecommendTag
import uniffi.whale_ffi_uniffi.FfiSearchResult
import uniffi.whale_ffi_uniffi.FfiSearchType
import uniffi.whale_ffi_uniffi.FfiSubscription
import uniffi.whale_ffi_uniffi.FfiTopListGroup
import uniffi.whale_ffi_uniffi.FfiTopListItem
import uniffi.whale_ffi_uniffi.FfiTrack
import uniffi.whale_ffi_uniffi.FfiWhaleEvent
import uniffi.whale_ffi_uniffi.FfiWhaleException
import kotlin.random.Random

/**
 * Top-level navigation tabs matching the WhaleMusic 3-platform IA.
 */
enum class WhaleTab(val label: String) {
    DISCOVER("Discover"),
    SEARCH("Search"),
    LIBRARY("Library"),
    DOWNLOADS("Downloads"),
    PLUGINS("Plugins"),
    SETTINGS("Settings")
}

/**
 * Playback queue loop mode.
 */
enum class LoopMode(val label: String) {
    LIST_LOOP("List Loop"),
    SINGLE_LOOP("Single Loop"),
    SHUFFLE("Shuffle")
}

/**
 * Consolidated immutable UI state for the entire Android client.
 */
data class WhaleUiState(
    val selectedTab: WhaleTab = WhaleTab.DISCOVER,
    val engineReady: Boolean = false,
    val engineVersion: String = "0.1.0",
    val engineInitError: String? = null,
    val statusMessage: String? = null,

    // Playback & lyrics
    val queue: List<FfiTrack> = emptyList(),
    val currentIndex: Int = -1,
    val loopMode: LoopMode = LoopMode.LIST_LOOP,
    val preferredQuality: FfiAudioQuality = FfiAudioQuality.HIGH,
    val currentSource: FfiPlayableSource? = null,
    val isResolvingPlayable: Boolean = false,
    val isPlaying: Boolean = false,
    val positionMs: Long = 0L,
    val durationMs: Long = 0L,
    val playbackError: String? = null,
    val fallbackNotice: String? = null,
    val fallbackExhaustedTrack: FfiTrack? = null,
    val lyricData: FfiLyricData? = null,
    val showTranslation: Boolean = true,
    val activeLyricIndex: Int = -1,
    val isNowPlayingExpanded: Boolean = false,

    // Discover
    val selectedDiscoverPluginId: String? = null,
    val topListGroups: List<FfiTopListGroup> = emptyList(),
    val recommendTags: List<FfiRecommendTag> = emptyList(),
    val selectedRecommendTagId: String? = null,
    val recommendSheets: List<FfiMusicSheet> = emptyList(),
    val activeCollectionTitle: String? = null,
    val activeCollectionTracks: List<FfiTrack> = emptyList(),
    val isLoadingDiscover: Boolean = false,

    // Search
    val searchQuery: String = "",
    val searchType: FfiSearchType = FfiSearchType.MUSIC,
    val selectedSearchPluginId: String? = null, // null = aggregate across enabled plugins
    val searchResult: FfiSearchResult? = null,
    val isSearching: Boolean = false,

    // Library
    val favorites: List<FfiTrack> = emptyList(),
    val playlists: List<FfiPlaylist> = emptyList(),
    val selectedPlaylist: FfiPlaylist? = null,
    val selectedPlaylistTracks: List<FfiTrack> = emptyList(),
    val localTracks: List<FfiLocalTrack> = emptyList(),
    val mediaStoreEntries: List<MediaStoreAudioEntry> = emptyList(),
    val playHistory: List<FfiTrack> = emptyList(),
    val localScanProgress: FfiWhaleEvent.LocalScanProgress? = null,

    // Downloads
    val downloads: List<FfiDownloadTask> = emptyList(),
    val downloadProgressMap: Map<String, FfiWhaleEvent.DownloadProgress> = emptyMap(),

    // Plugins & debug console
    val plugins: List<FfiPluginMeta> = emptyList(),
    val subscriptions: List<FfiSubscription> = emptyList(),
    val debugResult: FfiPluginDebugResult? = null,
    val isDebuggingPlugin: Boolean = false,
    val logs: List<FfiPluginLogEntry> = emptyList(),

    // Settings, LAN sync & backup
    val appSettings: FfiAppSettings = defaultSettings(),
    val streamCacheBytes: ULong = 0uL,
    val lanSyncHostInfo: FfiLanSyncHostInfo? = null,
    val lanSyncResult: FfiLanSyncResult? = null,
    val backupSummary: FfiBackupSummary? = null,
    val floatingLyricsEnabled: Boolean = false
) {
    val currentTrack: FfiTrack?
        get() = queue.getOrNull(currentIndex)

    val favoriteUids: Set<String>
        get() = favorites.mapTo(HashSet()) { it.uid }
}

private fun defaultSettings(): FfiAppSettings = FfiAppSettings(
    preferredQuality = FfiAudioQuality.HIGH,
    downloadQuality = FfiAudioQuality.HIGH,
    fallbackPolicy = FfiFallbackPolicy.SAME_SOURCE_QUALITY_FIRST,
    preferLocalPlayback = true,
    maxConcurrentDownloads = 3u,
    downloadDir = "",
    filenameTemplate = "{artist} - {title}.{ext}",
    writeSiblingLrc = true,
    streamCacheMaxBytes = 1024uL * 1024uL * 1024uL
)

/**
 * Primary state holder driving all 6 WhaleMusic screens, playback queue, lyrics sync,
 * downloads, plugins, LAN P2P sync, and `.whalebkp` backup flows.
 */
class WhaleViewModel(
    private val repository: WhaleEngineRepository,
    private val playbackBridge: PlaybackBridge? = null,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val random: Random = Random.Default
) : ViewModel() {

    private val _uiState = MutableStateFlow(WhaleUiState())
    val uiState: StateFlow<WhaleUiState> = _uiState.asStateFlow()

    private var lastEndedToken: Long = 0L

    init {
        observeRepositoryEvents()
        observePlaybackBridge()
        initializeAndRefresh()
    }

    fun selectTab(tab: WhaleTab) {
        _uiState.update { it.copy(selectedTab = tab) }
    }

    fun setNowPlayingExpanded(expanded: Boolean) {
        _uiState.update { it.copy(isNowPlayingExpanded = expanded) }
    }

    fun clearStatusMessage() {
        _uiState.update { it.copy(statusMessage = null) }
    }

    fun initializeAndRefresh() {
        viewModelScope.launch {
            val ready = withContext(ioDispatcher) { repository.ensureInitialized() }
            if (!ready) {
                _uiState.update {
                    it.copy(
                        engineReady = false,
                        engineInitError = repository.initError.value
                    )
                }
                return@launch
            }
            val versionStr = safeIo { repository.version() } ?: "0.1.0"
            _uiState.update {
                it.copy(
                    engineReady = true,
                    engineVersion = versionStr,
                    engineInitError = null
                )
            }
            refreshAllData()
        }
    }

    fun refreshAllData() {
        viewModelScope.launch {
            val plugins = safeIo { repository.listPlugins() }.orEmpty()
            val subs = safeIo { repository.listSubscriptions() }.orEmpty()
            val favs = safeIo { repository.listFavorites() }.orEmpty()
            val playlists = safeIo { repository.listPlaylists() }.orEmpty()
            val localTracks = safeIo { repository.listLocalTracks() }.orEmpty()
            val history = safeIo { repository.listPlayHistory(50u) }.orEmpty()
            val downloads = safeIo { repository.listDownloads() }.orEmpty()
            val logs = safeIo { repository.listLogs(null, 200u) }.orEmpty()
            val settings = safeIo { repository.getSettings() } ?: defaultSettings()
            val cacheSize = safeIo { repository.streamCacheSizeBytes() } ?: 0uL

            _uiState.update { current ->
                val discoverPlugin = current.selectedDiscoverPluginId
                    ?.takeIf { id -> plugins.any { it.id == id && it.enabled } }
                    ?: plugins.firstOrNull { it.enabled }?.id
                current.copy(
                    plugins = plugins,
                    subscriptions = subs,
                    favorites = favs,
                    playlists = playlists,
                    localTracks = localTracks,
                    playHistory = history,
                    downloads = downloads,
                    logs = logs,
                    appSettings = settings,
                    preferredQuality = settings.preferredQuality,
                    streamCacheBytes = cacheSize,
                    selectedDiscoverPluginId = discoverPlugin
                )
            }

            _uiState.value.selectedDiscoverPluginId?.let { pluginId ->
                if (_uiState.value.topListGroups.isEmpty() && _uiState.value.recommendSheets.isEmpty()) {
                    loadDiscoverForPlugin(pluginId)
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // Playback, Queue, Loop Modes & Lyrics
    // -------------------------------------------------------------------------

    fun playTrack(track: FfiTrack, newQueue: List<FfiTrack>? = null) {
        val targetQueue = newQueue ?: _uiState.value.queue.ifEmpty { listOf(track) }
        val idx = targetQueue.indexOfFirst { it.uid == track.uid }.let { if (it >= 0) it else 0 }
        val finalQueue = if (targetQueue.any { it.uid == track.uid }) targetQueue else listOf(track) + targetQueue

        _uiState.update {
            it.copy(
                queue = finalQueue,
                currentIndex = idx,
                playbackError = null,
                fallbackNotice = null,
                fallbackExhaustedTrack = null,
                lyricData = null,
                activeLyricIndex = -1,
                positionMs = 0L,
                durationMs = ((track.durationSec ?: 0.0) * 1000.0).toLong()
            )
        }
        resolveAndPlayCurrentTrack()
    }

    fun playAtIndex(index: Int) {
        val queue = _uiState.value.queue
        if (index !in queue.indices) return
        _uiState.update {
            it.copy(
                currentIndex = index,
                playbackError = null,
                fallbackNotice = null,
                fallbackExhaustedTrack = null,
                lyricData = null,
                activeLyricIndex = -1,
                positionMs = 0L
            )
        }
        resolveAndPlayCurrentTrack()
    }

    fun playNext(userInitiated: Boolean = true) {
        val state = _uiState.value
        val queue = state.queue
        if (queue.isEmpty()) return

        if (!userInitiated && state.loopMode == LoopMode.SINGLE_LOOP && state.currentIndex in queue.indices) {
            resolveAndPlayCurrentTrack()
            return
        }

        val nextIdx = when (state.loopMode) {
            LoopMode.SHUFFLE -> {
                if (queue.size == 1) 0
                else {
                    var candidate = random.nextInt(queue.size)
                    if (candidate == state.currentIndex) {
                        candidate = (state.currentIndex + 1) % queue.size
                    }
                    candidate
                }
            }
            LoopMode.LIST_LOOP, LoopMode.SINGLE_LOOP -> {
                if (state.currentIndex < 0) 0 else (state.currentIndex + 1) % queue.size
            }
        }
        playAtIndex(nextIdx)
    }

    fun playPrevious() {
        val state = _uiState.value
        val queue = state.queue
        if (queue.isEmpty()) return

        val prevIdx = when (state.loopMode) {
            LoopMode.SHUFFLE -> random.nextInt(queue.size)
            LoopMode.LIST_LOOP, LoopMode.SINGLE_LOOP -> {
                if (state.currentIndex <= 0) queue.lastIndex else state.currentIndex - 1
            }
        }
        playAtIndex(prevIdx)
    }

    fun cycleLoopMode() {
        _uiState.update { state ->
            val next = when (state.loopMode) {
                LoopMode.LIST_LOOP -> LoopMode.SINGLE_LOOP
                LoopMode.SINGLE_LOOP -> LoopMode.SHUFFLE
                LoopMode.SHUFFLE -> LoopMode.LIST_LOOP
            }
            state.copy(loopMode = next)
        }
    }

    fun setPreferredQuality(quality: FfiAudioQuality) {
        _uiState.update { it.copy(preferredQuality = quality) }
        if (_uiState.value.currentTrack != null) {
            resolveAndPlayCurrentTrack()
        }
    }

    fun togglePlayPause() {
        val bridge = playbackBridge
        if (bridge != null) {
            bridge.togglePlayPause()
        } else {
            _uiState.update { it.copy(isPlaying = !it.isPlaying) }
        }
    }

    fun seekTo(positionMs: Long) {
        val clamped = positionMs.coerceAtLeast(0L)
        playbackBridge?.seekTo(clamped)
        updatePositionAndActiveLyric(clamped)
    }

    fun toggleTranslation() {
        _uiState.update { state ->
            val nextShow = !state.showTranslation
            val activeLine = state.lyricData?.lines?.getOrNull(state.activeLyricIndex)
            FloatingLyricsState.updateLine(
                trackTitle = state.currentTrack?.title.orEmpty(),
                primaryText = activeLine?.text ?: state.currentTrack?.title ?: "WhaleMusic",
                translationText = if (nextShow) activeLine?.translation else null
            )
            state.copy(showTranslation = nextShow)
        }
    }

    fun removeFromQueue(index: Int) {
        _uiState.update { state ->
            if (index !in state.queue.indices) return@update state
            val updated = state.queue.toMutableList().apply { removeAt(index) }
            val nextIndex = when {
                updated.isEmpty() -> -1
                index < state.currentIndex -> state.currentIndex - 1
                index == state.currentIndex -> state.currentIndex.coerceAtMost(updated.lastIndex)
                else -> state.currentIndex
            }
            state.copy(queue = updated, currentIndex = nextIndex)
        }
    }

    fun clearQueue() {
        playbackBridge?.stop()
        _uiState.update {
            it.copy(
                queue = emptyList(),
                currentIndex = -1,
                currentSource = null,
                isPlaying = false,
                positionMs = 0L,
                durationMs = 0L,
                lyricData = null,
                activeLyricIndex = -1
            )
        }
    }

    fun triggerManualFallbackSearch(track: FfiTrack) {
        _uiState.update {
            it.copy(
                selectedTab = WhaleTab.SEARCH,
                isNowPlayingExpanded = false,
                searchQuery = "${track.title} ${track.artist}".trim(),
                searchType = FfiSearchType.MUSIC,
                selectedSearchPluginId = null
            )
        }
        performSearch()
    }

    private fun resolveAndPlayCurrentTrack() {
        val track = _uiState.value.currentTrack ?: return
        val quality = _uiState.value.preferredQuality

        viewModelScope.launch {
            _uiState.update {
                it.copy(
                    isResolvingPlayable = true,
                    playbackError = null,
                    fallbackNotice = null,
                    fallbackExhaustedTrack = null
                )
            }

            try {
                val source = withContext(ioDispatcher) {
                    repository.resolvePlayable(track, quality)
                }
                val notice = when {
                    source.isLocal -> "Playing local file"
                    source.fallbackUsed -> {
                        val srcName = source.resolvedPluginId ?: "alternate source"
                        "Switched via $srcName (${source.quality.name.lowercase()})"
                    }
                    source.quality != quality ->
                        "Quality adjusted to ${source.quality.name.lowercase()}"
                    else -> null
                }

                _uiState.update {
                    it.copy(
                        currentSource = source,
                        isResolvingPlayable = false,
                        fallbackNotice = notice,
                        isPlaying = true
                    )
                }
                playbackBridge?.playSource(track, source)
                FloatingLyricsState.updateLine(
                    trackTitle = track.title,
                    primaryText = "${track.title} - ${track.artist}",
                    translationText = null
                )

                // Record play history & load lyrics concurrently
                launch {
                    safeIo { repository.recordPlayHistory(track) }
                    val updatedHistory = safeIo { repository.listPlayHistory(50u) }
                    if (updatedHistory != null) {
                        _uiState.update { it.copy(playHistory = updatedHistory) }
                    }
                }
                launch {
                    val lyrics = safeIo { repository.getLyric(track) }
                    _uiState.update { state ->
                        val activeIdx = findActiveLyricLineIndex(
                            lyrics?.lines.orEmpty(),
                            state.positionMs
                        )
                        state.copy(lyricData = lyrics, activeLyricIndex = activeIdx)
                    }
                }
            } catch (err: FfiWhaleException.FallbackExhausted) {
                _uiState.update {
                    it.copy(
                        isResolvingPlayable = false,
                        isPlaying = false,
                        playbackError = (err as Throwable).message,
                        fallbackExhaustedTrack = track
                    )
                }
            } catch (err: Throwable) {
                _uiState.update {
                    it.copy(
                        isResolvingPlayable = false,
                        isPlaying = false,
                        playbackError = formatError(err)
                    )
                }
            }
        }
    }

    fun updatePositionAndActiveLyric(positionMs: Long) {
        _uiState.update { state ->
            val lines = state.lyricData?.lines.orEmpty()
            val nextIdx = findActiveLyricLineIndex(lines, positionMs)
            if (nextIdx != state.activeLyricIndex && nextIdx in lines.indices) {
                val line = lines[nextIdx]
                FloatingLyricsState.updateLine(
                    trackTitle = state.currentTrack?.title.orEmpty(),
                    primaryText = line.text,
                    translationText = if (state.showTranslation) line.translation else null
                )
            }
            state.copy(positionMs = positionMs, activeLyricIndex = nextIdx)
        }
    }

    // -------------------------------------------------------------------------
    // Discover
    // -------------------------------------------------------------------------

    fun selectDiscoverPlugin(pluginId: String) {
        _uiState.update {
            it.copy(
                selectedDiscoverPluginId = pluginId,
                selectedRecommendTagId = null,
                activeCollectionTitle = null,
                activeCollectionTracks = emptyList()
            )
        }
        loadDiscoverForPlugin(pluginId)
    }

    fun loadDiscoverForPlugin(pluginId: String) {
        viewModelScope.launch {
            _uiState.update { it.copy(isLoadingDiscover = true) }
            val topLists = safeIo { repository.getTopLists(pluginId) }.orEmpty()
            val tags = safeIo { repository.getRecommendSheetTags(pluginId) }.orEmpty()
            val sheets = safeIo {
                repository.getRecommendSheets(pluginId, _uiState.value.selectedRecommendTagId, 1u)
            }.orEmpty()
            _uiState.update {
                it.copy(
                    topListGroups = topLists,
                    recommendTags = tags,
                    recommendSheets = sheets,
                    isLoadingDiscover = false
                )
            }
        }
    }

    fun selectRecommendTag(tagId: String?) {
        val pluginId = _uiState.value.selectedDiscoverPluginId ?: return
        _uiState.update { it.copy(selectedRecommendTagId = tagId, isLoadingDiscover = true) }
        viewModelScope.launch {
            val sheets = safeIo { repository.getRecommendSheets(pluginId, tagId, 1u) }.orEmpty()
            _uiState.update { it.copy(recommendSheets = sheets, isLoadingDiscover = false) }
        }
    }

    fun openTopList(item: FfiTopListItem) {
        viewModelScope.launch {
            _uiState.update { it.copy(isLoadingDiscover = true) }
            try {
                val tracks = withContext(ioDispatcher) {
                    repository.getTopListDetail(item.pluginId, item.extraJson, 1u)
                }
                _uiState.update {
                    it.copy(
                        activeCollectionTitle = item.title,
                        activeCollectionTracks = tracks,
                        isLoadingDiscover = false
                    )
                }
            } catch (err: Throwable) {
                _uiState.update {
                    it.copy(isLoadingDiscover = false, statusMessage = formatError(err))
                }
            }
        }
    }

    fun openMusicSheet(sheet: FfiMusicSheet) {
        viewModelScope.launch {
            if (sheet.tracks.isNotEmpty()) {
                _uiState.update {
                    it.copy(
                        activeCollectionTitle = sheet.title,
                        activeCollectionTracks = sheet.tracks
                    )
                }
                return@launch
            }
            _uiState.update { it.copy(isLoadingDiscover = true) }
            try {
                val full = withContext(ioDispatcher) {
                    repository.getMusicSheetInfo(sheet.pluginId, sheet.extraJson, 1u)
                }
                _uiState.update {
                    it.copy(
                        activeCollectionTitle = full.title,
                        activeCollectionTracks = full.tracks,
                        isLoadingDiscover = false
                    )
                }
            } catch (err: Throwable) {
                _uiState.update {
                    it.copy(isLoadingDiscover = false, statusMessage = formatError(err))
                }
            }
        }
    }

    fun closeCollectionDetail() {
        _uiState.update { it.copy(activeCollectionTitle = null, activeCollectionTracks = emptyList()) }
    }

    // -------------------------------------------------------------------------
    // Search
    // -------------------------------------------------------------------------

    fun setSearchQuery(query: String) {
        _uiState.update { it.copy(searchQuery = query) }
    }

    fun setSearchType(type: FfiSearchType) {
        _uiState.update { it.copy(searchType = type) }
        if (_uiState.value.searchQuery.isNotBlank()) {
            performSearch()
        }
    }

    fun setSelectedSearchPlugin(pluginId: String?) {
        _uiState.update { it.copy(selectedSearchPluginId = pluginId) }
        if (_uiState.value.searchQuery.isNotBlank()) {
            performSearch()
        }
    }

    fun performSearch(page: UInt = 1u) {
        val state = _uiState.value
        val query = state.searchQuery.trim()
        if (query.isBlank()) return

        val targetPlugins = state.selectedSearchPluginId?.let { listOf(it) }
            ?: state.plugins.filter { it.enabled }.map { it.id }

        if (targetPlugins.isEmpty()) {
            _uiState.update { it.copy(statusMessage = "Enable at least one plugin source to search") }
            return
        }

        viewModelScope.launch {
            _uiState.update { it.copy(isSearching = true) }
            try {
                val tracks = mutableListOf<FfiTrack>()
                val artists = mutableListOf<FfiArtistItem>()
                val albums = mutableListOf<FfiAlbumItem>()
                val sheets = mutableListOf<FfiMusicSheet>()
                var allEnded = true

                for (pluginId in targetPlugins) {
                    val res = safeIo {
                        repository.search(pluginId, query, page, state.searchType)
                    } ?: continue
                    if (!res.isEnd) allEnded = false
                    tracks.addAll(res.tracks)
                    artists.addAll(res.artists)
                    albums.addAll(res.albums)
                    sheets.addAll(res.sheets)
                }

                _uiState.update {
                    it.copy(
                        isSearching = false,
                        searchResult = FfiSearchResult(
                            isEnd = allEnded,
                            tracks = tracks,
                            artists = artists,
                            albums = albums,
                            sheets = sheets
                        )
                    )
                }
            } catch (err: Throwable) {
                _uiState.update {
                    it.copy(isSearching = false, statusMessage = formatError(err))
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // Library, Playlists, Favorites & Local Scan
    // -------------------------------------------------------------------------

    fun toggleFavorite(track: FfiTrack) {
        viewModelScope.launch {
            try {
                val favorited = withContext(ioDispatcher) { repository.toggleFavorite(track) }
                val updated = withContext(ioDispatcher) { repository.listFavorites() }
                _uiState.update {
                    it.copy(
                        favorites = updated,
                        statusMessage = if (favorited) "Added to Favorites" else "Removed from Favorites"
                    )
                }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun createPlaylist(name: String) {
        val trimmed = name.trim()
        if (trimmed.isBlank()) return
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) { repository.createPlaylist(trimmed) }
                val updated = withContext(ioDispatcher) { repository.listPlaylists() }
                _uiState.update {
                    it.copy(playlists = updated, statusMessage = "Created playlist \"$trimmed\"")
                }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun deletePlaylist(playlistId: String) {
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) { repository.deletePlaylist(playlistId) }
                val updated = withContext(ioDispatcher) { repository.listPlaylists() }
                _uiState.update { state ->
                    val clearedSelected = if (state.selectedPlaylist?.id == playlistId) null else state.selectedPlaylist
                    state.copy(
                        playlists = updated,
                        selectedPlaylist = clearedSelected,
                        selectedPlaylistTracks = if (clearedSelected == null) emptyList() else state.selectedPlaylistTracks
                    )
                }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun selectPlaylist(playlist: FfiPlaylist?) {
        if (playlist == null) {
            _uiState.update { it.copy(selectedPlaylist = null, selectedPlaylistTracks = emptyList()) }
            return
        }
        viewModelScope.launch {
            val tracks = safeIo { repository.getPlaylistTracks(playlist.id) }.orEmpty()
            _uiState.update { it.copy(selectedPlaylist = playlist, selectedPlaylistTracks = tracks) }
        }
    }

    fun addTrackToPlaylist(playlistId: String, track: FfiTrack) {
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) { repository.addTracksToPlaylist(playlistId, listOf(track)) }
                val updatedPlaylists = withContext(ioDispatcher) { repository.listPlaylists() }
                val updatedTracks = if (_uiState.value.selectedPlaylist?.id == playlistId) {
                    withContext(ioDispatcher) { repository.getPlaylistTracks(playlistId) }
                } else {
                    _uiState.value.selectedPlaylistTracks
                }
                _uiState.update {
                    it.copy(
                        playlists = updatedPlaylists,
                        selectedPlaylistTracks = updatedTracks,
                        statusMessage = "Added to playlist"
                    )
                }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun importMusicSheet(pluginId: String, urlLike: String) {
        if (urlLike.isBlank()) return
        viewModelScope.launch {
            try {
                val imported = withContext(ioDispatcher) {
                    repository.importMusicSheet(pluginId, urlLike.trim())
                }
                val updatedPlaylists = withContext(ioDispatcher) { repository.listPlaylists() }
                _uiState.update {
                    it.copy(
                        playlists = updatedPlaylists,
                        statusMessage = "Imported sheet \"${imported.name}\""
                    )
                }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun scanLocalDirectory(dirPath: String) {
        if (dirPath.isBlank()) return
        viewModelScope.launch {
            try {
                val tracks = withContext(ioDispatcher) { repository.scanLocalDirectory(dirPath) }
                _uiState.update {
                    it.copy(
                        localTracks = tracks,
                        statusMessage = "Indexed ${tracks.size} local tracks"
                    )
                }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun setMediaStoreEntries(entries: List<MediaStoreAudioEntry>) {
        _uiState.update {
            it.copy(
                mediaStoreEntries = entries,
                statusMessage = "Found ${entries.size} MediaStore audio files"
            )
        }
    }

    fun playLocalTrack(local: FfiLocalTrack) {
        val track = local.toFfiTrack()
        playTrack(track, _uiState.value.localTracks.map { it.toFfiTrack() })
    }

    fun playMediaStoreEntry(entry: MediaStoreAudioEntry) {
        val track = FfiTrack(
            uid = "mediastore:${entry.id}",
            pluginId = "local",
            rawId = entry.contentUri.toString(),
            title = entry.title,
            artist = entry.artist,
            album = entry.album,
            durationSec = entry.durationMs / 1000.0,
            artworkUrl = null,
            extraJson = "{}"
        )
        val source = FfiPlayableSource(
            uri = entry.filePath ?: entry.contentUri.toString(),
            isLocal = true,
            headers = emptyMap(),
            quality = FfiAudioQuality.SUPER,
            mimeHint = null,
            resolvedPluginId = "local",
            fallbackUsed = false,
            expiresAtMs = null
        )
        _uiState.update {
            it.copy(
                queue = listOf(track),
                currentIndex = 0,
                currentSource = source,
                isPlaying = true,
                playbackError = null,
                fallbackNotice = "Playing local MediaStore audio"
            )
        }
        playbackBridge?.playSource(track, source)
    }

    // -------------------------------------------------------------------------
    // Downloads
    // -------------------------------------------------------------------------

    fun enqueueDownload(
        tracks: List<FfiTrack>,
        quality: FfiAudioQuality = _uiState.value.appSettings.downloadQuality,
        onStarted: (() -> Unit)? = null
    ) {
        if (tracks.isEmpty()) return
        viewModelScope.launch {
            try {
                val targetDir = _uiState.value.appSettings.downloadDir.takeIf { it.isNotBlank() }
                withContext(ioDispatcher) { repository.enqueueDownload(tracks, quality, targetDir) }
                val updated = withContext(ioDispatcher) { repository.listDownloads() }
                _uiState.update {
                    it.copy(
                        downloads = updated,
                        statusMessage = "Queued ${tracks.size} download(s)"
                    )
                }
                onStarted?.invoke()
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun pauseDownload(taskId: String) {
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) { repository.pauseDownload(taskId) }
                refreshDownloads()
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun resumeDownload(taskId: String) {
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) { repository.resumeDownload(taskId) }
                refreshDownloads()
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun cancelDownload(taskId: String) {
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) { repository.cancelDownload(taskId) }
                refreshDownloads()
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun refreshDownloads() {
        viewModelScope.launch {
            val updated = safeIo { repository.listDownloads() } ?: return@launch
            _uiState.update { it.copy(downloads = updated) }
        }
    }

    // -------------------------------------------------------------------------
    // Plugins, Subscriptions & Debug Console
    // -------------------------------------------------------------------------

    fun installPluginFromUrl(url: String) {
        if (url.isBlank()) return
        viewModelScope.launch {
            try {
                val meta = withContext(ioDispatcher) { repository.installPluginFromUrl(url.trim()) }
                val plugins = withContext(ioDispatcher) { repository.listPlugins() }
                _uiState.update {
                    it.copy(
                        plugins = plugins,
                        selectedDiscoverPluginId = it.selectedDiscoverPluginId ?: meta.id,
                        statusMessage = "Installed plugin ${meta.name}"
                    )
                }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun installPluginFromCode(code: String, srcUrl: String? = null) {
        if (code.isBlank()) return
        viewModelScope.launch {
            try {
                val meta = withContext(ioDispatcher) { repository.installPluginFromCode(code, srcUrl) }
                val plugins = withContext(ioDispatcher) { repository.listPlugins() }
                _uiState.update {
                    it.copy(
                        plugins = plugins,
                        selectedDiscoverPluginId = it.selectedDiscoverPluginId ?: meta.id,
                        statusMessage = "Installed plugin ${meta.name}"
                    )
                }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun setPluginEnabled(pluginId: String, enabled: Boolean) {
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) { repository.setPluginEnabled(pluginId, enabled) }
                val plugins = withContext(ioDispatcher) { repository.listPlugins() }
                _uiState.update { it.copy(plugins = plugins) }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun setPluginUserVars(pluginId: String, vars: Map<String, String>) {
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) { repository.setPluginUserVars(pluginId, vars) }
                val plugins = withContext(ioDispatcher) { repository.listPlugins() }
                _uiState.update {
                    it.copy(plugins = plugins, statusMessage = "Saved plugin variables")
                }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun removePlugin(pluginId: String) {
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) { repository.removePlugin(pluginId) }
                val plugins = withContext(ioDispatcher) { repository.listPlugins() }
                _uiState.update { it.copy(plugins = plugins, statusMessage = "Removed plugin") }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun addSubscription(name: String, url: String) {
        if (url.isBlank()) return
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) {
                    repository.addSubscription(name.ifBlank { "Subscription" }, url.trim())
                }
                val subs = withContext(ioDispatcher) { repository.listSubscriptions() }
                _uiState.update { it.copy(subscriptions = subs, statusMessage = "Added subscription") }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun removeSubscription(subscriptionId: String) {
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) { repository.removeSubscription(subscriptionId) }
                val subs = withContext(ioDispatcher) { repository.listSubscriptions() }
                _uiState.update { it.copy(subscriptions = subs) }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun syncSubscriptions() {
        viewModelScope.launch {
            try {
                val synced = withContext(ioDispatcher) { repository.syncSubscriptions() }
                val plugins = withContext(ioDispatcher) { repository.listPlugins() }
                val subs = withContext(ioDispatcher) { repository.listSubscriptions() }
                _uiState.update {
                    it.copy(
                        plugins = plugins,
                        subscriptions = subs,
                        statusMessage = "Synced ${synced.size} plugin(s)"
                    )
                }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun runDebugPlugin(pluginId: String, method: String, argsJson: String) {
        viewModelScope.launch {
            _uiState.update { it.copy(isDebuggingPlugin = true) }
            try {
                val result = withContext(ioDispatcher) {
                    repository.debugPlugin(pluginId, method, argsJson)
                }
                val logs = withContext(ioDispatcher) { repository.listLogs(pluginId, 200u) }
                _uiState.update {
                    it.copy(
                        isDebuggingPlugin = false,
                        debugResult = result,
                        logs = logs
                    )
                }
            } catch (err: Throwable) {
                _uiState.update {
                    it.copy(isDebuggingPlugin = false, statusMessage = formatError(err))
                }
            }
        }
    }

    fun refreshLogs(pluginId: String? = null) {
        viewModelScope.launch {
            val logs = safeIo { repository.listLogs(pluginId, 200u) }.orEmpty()
            _uiState.update { it.copy(logs = logs) }
        }
    }

    // -------------------------------------------------------------------------
    // Settings, Cache, LAN Sync & Backup
    // -------------------------------------------------------------------------

    fun saveAppSettings(settings: FfiAppSettings) {
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) { repository.saveSettings(settings) }
                _uiState.update {
                    it.copy(
                        appSettings = settings,
                        preferredQuality = settings.preferredQuality,
                        statusMessage = "Settings saved"
                    )
                }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun clearStreamCache() {
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) { repository.clearStreamCache() }
                val bytes = withContext(ioDispatcher) { repository.streamCacheSizeBytes() }
                _uiState.update {
                    it.copy(streamCacheBytes = bytes, statusMessage = "Stream cache cleared")
                }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun startLanSyncHost() {
        viewModelScope.launch {
            try {
                val info = withContext(ioDispatcher) { repository.startLanSyncHost() }
                _uiState.update { it.copy(lanSyncHostInfo = info) }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun stopLanSyncHost() {
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) { repository.stopLanSyncHost() }
                _uiState.update { it.copy(lanSyncHostInfo = null) }
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun syncWithLanPeer(pairingPayload: String) {
        if (pairingPayload.isBlank()) return
        viewModelScope.launch {
            try {
                val result = withContext(ioDispatcher) {
                    repository.syncWithLanPeer(pairingPayload.trim())
                }
                _uiState.update {
                    it.copy(
                        lanSyncResult = result,
                        statusMessage = "LAN Sync complete (${result.mergedPlugins} plugins, ${result.mergedPlaylists} playlists)"
                    )
                }
                refreshAllData()
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
            }
        }
    }

    fun exportBackup(path: String, passphrase: String?, onExported: ((Boolean) -> Unit)? = null) {
        viewModelScope.launch {
            try {
                val summary = withContext(ioDispatcher) {
                    repository.exportBackup(path, passphrase?.takeIf { it.isNotBlank() })
                }
                _uiState.update {
                    it.copy(
                        backupSummary = summary,
                        statusMessage = "Exported backup (${summary.playlistsCount} playlists)"
                    )
                }
                onExported?.invoke(true)
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
                onExported?.invoke(false)
            }
        }
    }

    fun importBackup(path: String, passphrase: String?, onImported: ((Boolean) -> Unit)? = null) {
        viewModelScope.launch {
            try {
                val summary = withContext(ioDispatcher) {
                    repository.importBackup(path, passphrase?.takeIf { it.isNotBlank() })
                }
                _uiState.update {
                    it.copy(
                        backupSummary = summary,
                        statusMessage = "Imported backup (${summary.pluginsCount} plugins)"
                    )
                }
                refreshAllData()
                onImported?.invoke(true)
            } catch (err: Throwable) {
                _uiState.update { it.copy(statusMessage = formatError(err)) }
                onImported?.invoke(false)
            }
        }
    }

    fun setFloatingLyricsEnabled(enabled: Boolean) {
        _uiState.update { it.copy(floatingLyricsEnabled = enabled) }
    }

    // -------------------------------------------------------------------------
    // Internal Event & Bridge Collectors
    // -------------------------------------------------------------------------

    private fun observeRepositoryEvents() {
        viewModelScope.launch {
            repository.events.collect { event ->
                when (event) {
                    is FfiWhaleEvent.DownloadProgress -> {
                        _uiState.update { state ->
                            state.copy(
                                downloadProgressMap = state.downloadProgressMap + (event.taskId to event)
                            )
                        }
                    }

                    is FfiWhaleEvent.DownloadStateChanged -> {
                        refreshDownloads()
                    }

                    is FfiWhaleEvent.LocalScanProgress -> {
                        _uiState.update { it.copy(localScanProgress = event) }
                        if (event.finished) {
                            val locals = safeIo { repository.listLocalTracks() }.orEmpty()
                            _uiState.update { it.copy(localTracks = locals) }
                        }
                    }

                    is FfiWhaleEvent.PluginLog -> {
                        val entry = FfiPluginLogEntry(
                            pluginId = event.pluginId,
                            level = event.level,
                            message = event.message,
                            timestampMs = event.timestampMs
                        )
                        _uiState.update { state ->
                            state.copy(logs = (listOf(entry) + state.logs).take(500))
                        }
                    }
                }
            }
        }
    }

    private fun observePlaybackBridge() {
        val bridge = playbackBridge ?: return
        viewModelScope.launch {
            bridge.isPlaying.collect { playing ->
                _uiState.update { it.copy(isPlaying = playing) }
            }
        }
        viewModelScope.launch {
            bridge.positionMs.collect { pos ->
                updatePositionAndActiveLyric(pos)
            }
        }
        viewModelScope.launch {
            bridge.durationMs.collect { dur ->
                if (dur > 0L) {
                    _uiState.update { it.copy(durationMs = dur) }
                }
            }
        }
        viewModelScope.launch {
            bridge.playerError.collect { err ->
                if (!err.isNullOrBlank()) {
                    _uiState.update { it.copy(playbackError = err) }
                }
            }
        }
        viewModelScope.launch {
            bridge.playbackEndedEvent.collect { token ->
                if (token > lastEndedToken) {
                    lastEndedToken = token
                    playNext(userInitiated = false)
                }
            }
        }
    }

    private suspend fun <T> safeIo(block: suspend () -> T): T? {
        return try {
            withContext(ioDispatcher) { block() }
        } catch (_: WhaleEngineUnavailableException) {
            null
        } catch (_: Throwable) {
            null
        }
    }

    private fun formatError(err: Throwable): String {
        return when (err) {
            is FfiWhaleException -> err.message ?: err.javaClass.simpleName
            is WhaleEngineUnavailableException -> err.message ?: "WhaleEngine unavailable"
            else -> err.message ?: err.javaClass.simpleName
        }
    }

    companion object {
        /**
         * Binary-search style lookup returning the index of the latest lyric line
         * whose `timeMs <= positionMs`, or `-1` before the first line.
         */
        fun findActiveLyricLineIndex(lines: List<FfiLyricLine>, positionMs: Long): Int {
            if (lines.isEmpty() || positionMs < 0L) return -1
            val target = positionMs.toULong()
            var low = 0
            var high = lines.lastIndex
            var result = -1
            while (low <= high) {
                val mid = (low + high) ushr 1
                if (lines[mid].timeMs <= target) {
                    result = mid
                    low = mid + 1
                } else {
                    high = mid - 1
                }
            }
            return result
        }

        fun factory(
            repository: WhaleEngineRepository,
            playbackBridge: PlaybackBridge?
        ): ViewModelProvider.Factory = object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST")
            override fun <T : ViewModel> create(modelClass: Class<T>): T {
                return WhaleViewModel(repository, playbackBridge) as T
            }
        }
    }
}

private fun FfiLocalTrack.toFfiTrack(): FfiTrack = FfiTrack(
    uid = "local:$id",
    pluginId = "local",
    rawId = filePath,
    title = title,
    artist = artist,
    album = album,
    durationSec = durationSec,
    artworkUrl = null,
    extraJson = "{}"
)
