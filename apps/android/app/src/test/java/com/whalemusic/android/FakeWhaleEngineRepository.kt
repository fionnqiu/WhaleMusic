package com.whalemusic.android

import com.whalemusic.android.core.WhaleEngineRepository
import com.whalemusic.android.playback.PlaybackBridge
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import uniffi.whale_ffi_uniffi.FfiAlbumItem
import uniffi.whale_ffi_uniffi.FfiAppSettings
import uniffi.whale_ffi_uniffi.FfiArtistItem
import uniffi.whale_ffi_uniffi.FfiAudioQuality
import uniffi.whale_ffi_uniffi.FfiBackupSummary
import uniffi.whale_ffi_uniffi.FfiDownloadState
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
import uniffi.whale_ffi_uniffi.FfiTrack
import uniffi.whale_ffi_uniffi.FfiUserVariableSpec
import uniffi.whale_ffi_uniffi.FfiWhaleEvent
import uniffi.whale_ffi_uniffi.FfiWhaleException

class FakePlaybackBridge : PlaybackBridge {
    private val _isPlaying = MutableStateFlow(false)
    override val isPlaying: StateFlow<Boolean> = _isPlaying.asStateFlow()

    private val _positionMs = MutableStateFlow(0L)
    override val positionMs: StateFlow<Long> = _positionMs.asStateFlow()

    private val _durationMs = MutableStateFlow(180_000L)
    override val durationMs: StateFlow<Long> = _durationMs.asStateFlow()

    private val _playbackEndedEvent = MutableStateFlow(0L)
    override val playbackEndedEvent: StateFlow<Long> = _playbackEndedEvent.asStateFlow()

    private val _playerError = MutableStateFlow<String?>(null)
    override val playerError: StateFlow<String?> = _playerError.asStateFlow()

    val playedSources = mutableListOf<Pair<FfiTrack, FfiPlayableSource>>()

    override fun playSource(track: FfiTrack, source: FfiPlayableSource) {
        playedSources.add(track to source)
        _isPlaying.value = true
        _positionMs.value = 0L
    }

    override fun togglePlayPause() {
        _isPlaying.value = !_isPlaying.value
    }

    override fun seekTo(positionMs: Long) {
        _positionMs.value = positionMs
    }

    override fun pause() {
        _isPlaying.value = false
    }

    override fun stop() {
        _isPlaying.value = false
        _positionMs.value = 0L
    }

    fun simulatePlaybackEnded() {
        _playbackEndedEvent.value += 1L
    }
}

class FakeWhaleEngineRepository : WhaleEngineRepository {
    private val _events = MutableSharedFlow<FfiWhaleEvent>(extraBufferCapacity = 32)
    override val events: SharedFlow<FfiWhaleEvent> = _events.asSharedFlow()

    private val _engineReady = MutableStateFlow(true)
    override val engineReady: StateFlow<Boolean> = _engineReady.asStateFlow()

    private val _initError = MutableStateFlow<String?>(null)
    override val initError: StateFlow<String?> = _initError.asStateFlow()

    val plugins = mutableListOf<FfiPluginMeta>()
    val subscriptions = mutableListOf<FfiSubscription>()
    val favorites = mutableListOf<FfiTrack>()
    val playlists = mutableListOf<FfiPlaylist>()
    val playlistTracks = mutableMapOf<String, MutableList<FfiTrack>>()
    val playHistory = mutableListOf<FfiTrack>()
    val downloads = mutableListOf<FfiDownloadTask>()
    val logs = mutableListOf<FfiPluginLogEntry>()

    var storedSettings = FfiAppSettings(
        preferredQuality = FfiAudioQuality.HIGH,
        downloadQuality = FfiAudioQuality.HIGH,
        fallbackPolicy = FfiFallbackPolicy.SAME_SOURCE_QUALITY_FIRST,
        preferLocalPlayback = true,
        maxConcurrentDownloads = 3u,
        downloadDir = "/sdcard/Music/Whale",
        filenameTemplate = "{artist} - {title}.{ext}",
        writeSiblingLrc = true,
        streamCacheMaxBytes = 1024uL * 1024uL * 1024uL
    )

    var nextResolveSource: (FfiTrack, FfiAudioQuality) -> FfiPlayableSource = { track, quality ->
        FfiPlayableSource(
            uri = "https://cdn.example.com/${track.rawId}.mp3",
            isLocal = false,
            headers = mapOf("Referer" to "https://example.com"),
            quality = quality,
            mimeHint = "audio/mpeg",
            resolvedPluginId = track.pluginId,
            fallbackUsed = false,
            expiresAtMs = null
        )
    }

    var nextLyrics: (FfiTrack) -> FfiLyricData = {
        FfiLyricData(
            rawLrc = "[00:01.00]Line one\n[00:05.00]Line two",
            translationLrc = null,
            lines = listOf(
                FfiLyricLine(1000uL, "Line one", "第一行"),
                FfiLyricLine(5000uL, "Line two", "第二行"),
                FfiLyricLine(12000uL, "Line three", "第三行")
            )
        )
    }

    var searchHandler: (String, String, UInt, FfiSearchType) -> FfiSearchResult =
        { pluginId, query, _, _ ->
            FfiSearchResult(
                isEnd = true,
                tracks = listOf(
                    FfiTrack(
                        uid = "$pluginId:$query:1",
                        pluginId = pluginId,
                        rawId = "raw-$query",
                        title = "$query Song",
                        artist = "Test Artist",
                        album = "Test Album",
                        durationSec = 200.0,
                        artworkUrl = null,
                        extraJson = "{}"
                    )
                ),
                artists = emptyList<FfiArtistItem>(),
                albums = emptyList<FfiAlbumItem>(),
                sheets = emptyList<FfiMusicSheet>()
            )
        }

    override fun ensureInitialized(): Boolean = true
    override fun ping(): String = "pong"
    override fun version(): String = "0.1.0-test"

    override fun listPlugins(): List<FfiPluginMeta> = plugins.toList()

    override suspend fun installPluginFromUrl(url: String): FfiPluginMeta {
        val meta = FfiPluginMeta(
            id = "plugin_${plugins.size + 1}",
            name = "URL Plugin",
            version = "1.0.0",
            author = "Tester",
            srcUrl = url,
            enabled = true,
            supportedSearchTypes = listOf("music"),
            capabilities = listOf("search", "getMediaSource"),
            userVariables = listOf(FfiUserVariableSpec("token", "API Token", "Optional", true)),
            userVarsValues = emptyMap(),
            updatedAt = 1L
        )
        plugins.add(meta)
        return meta
    }

    override suspend fun installPluginFromCode(code: String, srcUrl: String?): FfiPluginMeta {
        val meta = FfiPluginMeta(
            id = "plugin_${plugins.size + 1}",
            name = "Code Plugin",
            version = "1.0.0",
            author = null,
            srcUrl = srcUrl,
            enabled = true,
            supportedSearchTypes = listOf("music"),
            capabilities = listOf("search"),
            userVariables = emptyList(),
            userVarsValues = emptyMap(),
            updatedAt = 1L
        )
        plugins.add(meta)
        return meta
    }

    override fun removePlugin(pluginId: String) {
        plugins.removeAll { it.id == pluginId }
    }

    override fun setPluginEnabled(pluginId: String, enabled: Boolean) {
        val idx = plugins.indexOfFirst { it.id == pluginId }
        if (idx >= 0) {
            plugins[idx] = plugins[idx].copy(enabled = enabled)
        }
    }

    override fun setPluginUserVars(pluginId: String, vars: Map<String, String>) {
        val idx = plugins.indexOfFirst { it.id == pluginId }
        if (idx >= 0) {
            plugins[idx] = plugins[idx].copy(userVarsValues = vars)
        }
    }

    override fun listSubscriptions(): List<FfiSubscription> = subscriptions.toList()

    override fun addSubscription(name: String, url: String): FfiSubscription {
        val sub = FfiSubscription("sub_${subscriptions.size + 1}", name, url, null, 1L)
        subscriptions.add(sub)
        return sub
    }

    override fun removeSubscription(subscriptionId: String) {
        subscriptions.removeAll { it.id == subscriptionId }
    }

    override suspend fun syncSubscriptions(): List<FfiPluginMeta> = plugins.toList()

    override suspend fun debugPlugin(
        pluginId: String,
        method: String,
        argsJson: String
    ): FfiPluginDebugResult {
        val entry = FfiPluginLogEntry(pluginId, "INFO", "debug $method $argsJson", 100L)
        logs.add(entry)
        return FfiPluginDebugResult(true, 12uL, "{\"ok\":true}", null, listOf(entry))
    }

    override fun listLogs(pluginId: String?, limit: UInt): List<FfiPluginLogEntry> {
        return logs.filter { pluginId == null || it.pluginId == pluginId }.take(limit.toInt())
    }

    override suspend fun search(
        pluginId: String,
        query: String,
        page: UInt,
        searchType: FfiSearchType
    ): FfiSearchResult = searchHandler(pluginId, query, page, searchType)

    override suspend fun getTopLists(pluginId: String): List<FfiTopListGroup> = emptyList()
    override suspend fun getTopListDetail(pluginId: String, extraJson: String, page: UInt): List<FfiTrack> =
        emptyList()

    override suspend fun getRecommendSheetTags(pluginId: String): List<FfiRecommendTag> = emptyList()
    override suspend fun getRecommendSheets(
        pluginId: String,
        tagId: String?,
        page: UInt
    ): List<FfiMusicSheet> = emptyList()

    override suspend fun getMusicSheetInfo(
        pluginId: String,
        extraJson: String,
        page: UInt
    ): FfiMusicSheet = FfiMusicSheet(pluginId, "sheet", "Sheet", null, null, null, null, emptyList(), "{}")

    override suspend fun importMusicSheet(pluginId: String, urlLike: String): FfiPlaylist =
        createPlaylist("Imported Sheet")

    override suspend fun resolvePlayable(
        track: FfiTrack,
        qualityPref: FfiAudioQuality
    ): FfiPlayableSource = nextResolveSource(track, qualityPref)

    override suspend fun getLyric(track: FfiTrack): FfiLyricData = nextLyrics(track)

    override fun toggleFavorite(track: FfiTrack): Boolean {
        val existing = favorites.indexOfFirst { it.uid == track.uid }
        return if (existing >= 0) {
            favorites.removeAt(existing)
            false
        } else {
            favorites.add(track)
            true
        }
    }

    override fun listFavorites(): List<FfiTrack> = favorites.toList()
    override fun listPlaylists(): List<FfiPlaylist> = playlists.toList()

    override fun createPlaylist(name: String): FfiPlaylist {
        val pl = FfiPlaylist("pl_${playlists.size + 1}", name, null, null, 0L, 0uL, 1L)
        playlists.add(pl)
        playlistTracks[pl.id] = mutableListOf()
        return pl
    }

    override fun deletePlaylist(playlistId: String) {
        playlists.removeAll { it.id == playlistId }
        playlistTracks.remove(playlistId)
    }

    override fun addTracksToPlaylist(playlistId: String, tracks: List<FfiTrack>) {
        val list = playlistTracks.getOrPut(playlistId) { mutableListOf() }
        list.addAll(tracks)
        val idx = playlists.indexOfFirst { it.id == playlistId }
        if (idx >= 0) {
            playlists[idx] = playlists[idx].copy(trackCount = list.size.toULong())
        }
    }

    override fun getPlaylistTracks(playlistId: String): List<FfiTrack> =
        playlistTracks[playlistId].orEmpty().toList()

    override fun recordPlayHistory(track: FfiTrack) {
        playHistory.add(0, track)
    }

    override fun listPlayHistory(limit: UInt): List<FfiTrack> = playHistory.take(limit.toInt())
    override fun scanLocalDirectory(dirPath: String): List<FfiLocalTrack> = emptyList()
    override fun listLocalTracks(): List<FfiLocalTrack> = emptyList()

    override suspend fun enqueueDownload(
        tracks: List<FfiTrack>,
        quality: FfiAudioQuality,
        targetDir: String?
    ): List<FfiDownloadTask> {
        val created = tracks.mapIndexed { idx, t ->
            FfiDownloadTask(
                id = "dl_${downloads.size + idx + 1}",
                trackUid = t.uid,
                title = t.title,
                artist = t.artist,
                quality = quality,
                state = FfiDownloadState.DOWNLOADING,
                receivedBytes = 0uL,
                totalBytes = 1000uL,
                tempPath = "/tmp/${t.rawId}.part",
                finalPath = null,
                errorMsg = null,
                createdAt = 1L,
                updatedAt = 1L
            )
        }
        downloads.addAll(created)
        return created
    }

    override suspend fun pauseDownload(taskId: String) {
        updateDownloadState(taskId, FfiDownloadState.PAUSED)
    }

    override suspend fun resumeDownload(taskId: String) {
        updateDownloadState(taskId, FfiDownloadState.DOWNLOADING)
    }

    override suspend fun cancelDownload(taskId: String) {
        updateDownloadState(taskId, FfiDownloadState.CANCELLED)
    }

    private fun updateDownloadState(taskId: String, state: FfiDownloadState) {
        val idx = downloads.indexOfFirst { it.id == taskId }
        if (idx >= 0) {
            downloads[idx] = downloads[idx].copy(state = state)
        }
    }

    override fun listDownloads(): List<FfiDownloadTask> = downloads.toList()
    override fun getSettings(): FfiAppSettings = storedSettings
    override fun saveSettings(settings: FfiAppSettings) {
        this.storedSettings = settings
    }

    override fun streamCacheSizeBytes(): ULong = 2048uL
    override fun clearStreamCache() {}
    override suspend fun startLanSyncHost(): FfiLanSyncHostInfo =
        FfiLanSyncHostInfo("192.168.1.10", 9000u, "tok", "123456", "{\"pin\":\"123456\"}", 999999L)

    override suspend fun stopLanSyncHost() {}
    override suspend fun syncWithLanPeer(pairingPayload: String): FfiLanSyncResult =
        FfiLanSyncResult(1uL, 0uL, 2uL, 3uL, 1uL)

    override fun exportBackup(path: String, passphrase: String?): FfiBackupSummary =
        FfiBackupSummary(path, passphrase != null, plugins.size.toULong(), subscriptions.size.toULong(), playlists.size.toULong(), favorites.size.toULong())

    override fun importBackup(path: String, passphrase: String?): FfiBackupSummary =
        FfiBackupSummary(path, passphrase != null, 1uL, 0uL, 1uL, 1uL)

    override fun close() {}
}
