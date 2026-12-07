package com.whalemusic.android.core

import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import uniffi.whale_ffi_uniffi.FfiAppSettings
import uniffi.whale_ffi_uniffi.FfiAudioQuality
import uniffi.whale_ffi_uniffi.FfiBackupSummary
import uniffi.whale_ffi_uniffi.FfiDownloadTask
import uniffi.whale_ffi_uniffi.FfiLanSyncHostInfo
import uniffi.whale_ffi_uniffi.FfiLanSyncResult
import uniffi.whale_ffi_uniffi.FfiLocalTrack
import uniffi.whale_ffi_uniffi.FfiLyricData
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
import uniffi.whale_ffi_uniffi.FfiWhaleEngine
import uniffi.whale_ffi_uniffi.FfiWhaleEvent
import uniffi.whale_ffi_uniffi.FfiWhaleEventListener
import java.io.Closeable

/**
 * Thrown when the Rust native library (`libwhale_ffi_uniffi.so`) cannot be loaded or initialized.
 * Wrapping this explicitly lets the UI stay responsive and run JVM unit tests without NDK `.so`.
 */
class WhaleEngineUnavailableException(
    message: String,
    cause: Throwable? = null
) : IllegalStateException(message, cause)

/**
 * Repository boundary abstracting `FfiWhaleEngine` and `FfiWhaleEventListener`.
 * Keeping all Rust core calls behind this interface decouples UI/ViewModel logic from JNA
 * and enables deterministic JVM unit tests with fakes.
 */
interface WhaleEngineRepository : Closeable {
    val events: SharedFlow<FfiWhaleEvent>
    val engineReady: StateFlow<Boolean>
    val initError: StateFlow<String?>

    fun ensureInitialized(): Boolean
    fun ping(): String
    fun version(): String

    // Plugins & subscriptions
    fun listPlugins(): List<FfiPluginMeta>
    suspend fun installPluginFromUrl(url: String): FfiPluginMeta
    suspend fun installPluginFromCode(code: String, srcUrl: String? = null): FfiPluginMeta
    fun removePlugin(pluginId: String)
    fun setPluginEnabled(pluginId: String, enabled: Boolean)
    fun setPluginUserVars(pluginId: String, vars: Map<String, String>)
    fun listSubscriptions(): List<FfiSubscription>
    fun addSubscription(name: String, url: String): FfiSubscription
    fun removeSubscription(subscriptionId: String)
    suspend fun syncSubscriptions(): List<FfiPluginMeta>
    suspend fun debugPlugin(pluginId: String, method: String, argsJson: String): FfiPluginDebugResult
    fun listLogs(pluginId: String?, limit: UInt): List<FfiPluginLogEntry>

    // Discover & search
    suspend fun search(
        pluginId: String,
        query: String,
        page: UInt,
        searchType: FfiSearchType
    ): FfiSearchResult

    suspend fun getTopLists(pluginId: String): List<FfiTopListGroup>
    suspend fun getTopListDetail(pluginId: String, extraJson: String, page: UInt): List<FfiTrack>
    suspend fun getRecommendSheetTags(pluginId: String): List<FfiRecommendTag>
    suspend fun getRecommendSheets(
        pluginId: String,
        tagId: String?,
        page: UInt
    ): List<FfiMusicSheet>

    suspend fun getMusicSheetInfo(
        pluginId: String,
        extraJson: String,
        page: UInt
    ): FfiMusicSheet

    suspend fun importMusicSheet(pluginId: String, urlLike: String): FfiPlaylist

    // Playback & lyrics
    suspend fun resolvePlayable(track: FfiTrack, qualityPref: FfiAudioQuality): FfiPlayableSource
    suspend fun getLyric(track: FfiTrack): FfiLyricData

    // Library, playlists, history & local scan
    fun toggleFavorite(track: FfiTrack): Boolean
    fun listFavorites(): List<FfiTrack>
    fun listPlaylists(): List<FfiPlaylist>
    fun createPlaylist(name: String): FfiPlaylist
    fun deletePlaylist(playlistId: String)
    fun addTracksToPlaylist(playlistId: String, tracks: List<FfiTrack>)
    fun getPlaylistTracks(playlistId: String): List<FfiTrack>
    fun recordPlayHistory(track: FfiTrack)
    fun listPlayHistory(limit: UInt): List<FfiTrack>
    fun scanLocalDirectory(dirPath: String): List<FfiLocalTrack>
    fun listLocalTracks(): List<FfiLocalTrack>

    // Downloads
    suspend fun enqueueDownload(
        tracks: List<FfiTrack>,
        quality: FfiAudioQuality,
        targetDir: String?
    ): List<FfiDownloadTask>

    suspend fun pauseDownload(taskId: String)
    suspend fun resumeDownload(taskId: String)
    suspend fun cancelDownload(taskId: String)
    fun listDownloads(): List<FfiDownloadTask>

    // Settings, cache, LAN sync & backup
    fun getSettings(): FfiAppSettings
    fun saveSettings(settings: FfiAppSettings)
    fun streamCacheSizeBytes(): ULong
    fun clearStreamCache()
    suspend fun startLanSyncHost(): FfiLanSyncHostInfo
    suspend fun stopLanSyncHost()
    suspend fun syncWithLanPeer(pairingPayload: String): FfiLanSyncResult
    fun exportBackup(path: String, passphrase: String?): FfiBackupSummary
    fun importBackup(path: String, passphrase: String?): FfiBackupSummary
}

/**
 * Production implementation backed by UniFFI-generated [FfiWhaleEngine].
 * Uses lazy initialization with safe [UnsatisfiedLinkError] handling so APK startup
 * degrades gracefully if native `.so` binaries are absent.
 */
class UniFfiWhaleEngineRepository(
    private val dataDir: String
) : WhaleEngineRepository {

    private val lock = Any()
    @Volatile
    private var engine: FfiWhaleEngine? = null

    private val _events = MutableSharedFlow<FfiWhaleEvent>(extraBufferCapacity = 64)
    override val events: SharedFlow<FfiWhaleEvent> = _events.asSharedFlow()

    private val _engineReady = MutableStateFlow(false)
    override val engineReady: StateFlow<Boolean> = _engineReady.asStateFlow()

    private val _initError = MutableStateFlow<String?>(null)
    override val initError: StateFlow<String?> = _initError.asStateFlow()

    private val eventListener = object : FfiWhaleEventListener {
        override fun onEvent(event: FfiWhaleEvent) {
            _events.tryEmit(event)
        }
    }

    /**
     * Attempts lazy initialization of `FfiWhaleEngine`.
     * Catching `UnsatisfiedLinkError` / `NoClassDefFoundError` prevents hard crashes when
     * `libwhale_ffi_uniffi.so` has not yet been built with NDK.
     */
    override fun ensureInitialized(): Boolean {
        if (engine != null) return true
        synchronized(lock) {
            if (engine != null) return true
            return try {
                val created = FfiWhaleEngine(dataDir)
                created.setEventListener(eventListener)
                engine = created
                _engineReady.value = true
                _initError.value = null
                true
            } catch (err: UnsatisfiedLinkError) {
                val msg = "Native core library not found (libwhale_ffi_uniffi.so): ${err.message}"
                _engineReady.value = false
                _initError.value = msg
                false
            } catch (err: NoClassDefFoundError) {
                val msg = "Native FFI runtime unavailable: ${err.message}"
                _engineReady.value = false
                _initError.value = msg
                false
            } catch (err: ExceptionInInitializerError) {
                val msg = "Native FFI initializer failed: ${err.cause?.message ?: err.message}"
                _engineReady.value = false
                _initError.value = msg
                false
            } catch (err: Throwable) {
                val msg = "Failed to initialize WhaleEngine: ${err.message}"
                _engineReady.value = false
                _initError.value = msg
                false
            }
        }
    }

    private fun requireEngine(): FfiWhaleEngine {
        if (!ensureInitialized()) {
            throw WhaleEngineUnavailableException(
                _initError.value ?: "WhaleEngine native library unavailable"
            )
        }
        return engine ?: throw WhaleEngineUnavailableException("WhaleEngine is not initialized")
    }

    override fun ping(): String = requireEngine().ping()
    override fun version(): String = requireEngine().version()

    override fun listPlugins(): List<FfiPluginMeta> = requireEngine().listPlugins()

    override suspend fun installPluginFromUrl(url: String): FfiPluginMeta =
        requireEngine().installPluginFromUrl(url)

    override suspend fun installPluginFromCode(code: String, srcUrl: String?): FfiPluginMeta =
        requireEngine().installPluginFromCode(code, srcUrl)

    override fun removePlugin(pluginId: String) = requireEngine().removePlugin(pluginId)

    override fun setPluginEnabled(pluginId: String, enabled: Boolean) =
        requireEngine().setPluginEnabled(pluginId, enabled)

    override fun setPluginUserVars(pluginId: String, vars: Map<String, String>) =
        requireEngine().setPluginUserVars(pluginId, vars)

    override fun listSubscriptions(): List<FfiSubscription> = requireEngine().listSubscriptions()

    override fun addSubscription(name: String, url: String): FfiSubscription =
        requireEngine().addSubscription(name, url)

    override fun removeSubscription(subscriptionId: String) =
        requireEngine().removeSubscription(subscriptionId)

    override suspend fun syncSubscriptions(): List<FfiPluginMeta> =
        requireEngine().syncSubscriptions()

    override suspend fun debugPlugin(
        pluginId: String,
        method: String,
        argsJson: String
    ): FfiPluginDebugResult = requireEngine().debugPlugin(pluginId, method, argsJson)

    override fun listLogs(pluginId: String?, limit: UInt): List<FfiPluginLogEntry> =
        requireEngine().listLogs(pluginId, limit)

    override suspend fun search(
        pluginId: String,
        query: String,
        page: UInt,
        searchType: FfiSearchType
    ): FfiSearchResult = requireEngine().search(pluginId, query, page, searchType)

    override suspend fun getTopLists(pluginId: String): List<FfiTopListGroup> =
        requireEngine().getTopLists(pluginId)

    override suspend fun getTopListDetail(
        pluginId: String,
        extraJson: String,
        page: UInt
    ): List<FfiTrack> = requireEngine().getTopListDetail(pluginId, extraJson, page)

    override suspend fun getRecommendSheetTags(pluginId: String): List<FfiRecommendTag> =
        requireEngine().getRecommendSheetTags(pluginId)

    override suspend fun getRecommendSheets(
        pluginId: String,
        tagId: String?,
        page: UInt
    ): List<FfiMusicSheet> = requireEngine().getRecommendSheets(pluginId, tagId, page)

    override suspend fun getMusicSheetInfo(
        pluginId: String,
        extraJson: String,
        page: UInt
    ): FfiMusicSheet = requireEngine().getMusicSheetInfo(pluginId, extraJson, page)

    override suspend fun importMusicSheet(pluginId: String, urlLike: String): FfiPlaylist =
        requireEngine().importMusicSheet(pluginId, urlLike)

    override suspend fun resolvePlayable(
        track: FfiTrack,
        qualityPref: FfiAudioQuality
    ): FfiPlayableSource = requireEngine().resolvePlayable(track, qualityPref)

    override suspend fun getLyric(track: FfiTrack): FfiLyricData =
        requireEngine().getLyric(track)

    override fun toggleFavorite(track: FfiTrack): Boolean =
        requireEngine().toggleFavorite(track)

    override fun listFavorites(): List<FfiTrack> = requireEngine().listFavorites()

    override fun listPlaylists(): List<FfiPlaylist> = requireEngine().listPlaylists()

    override fun createPlaylist(name: String): FfiPlaylist = requireEngine().createPlaylist(name)

    override fun deletePlaylist(playlistId: String) = requireEngine().deletePlaylist(playlistId)

    override fun addTracksToPlaylist(playlistId: String, tracks: List<FfiTrack>) =
        requireEngine().addTracksToPlaylist(playlistId, tracks)

    override fun getPlaylistTracks(playlistId: String): List<FfiTrack> =
        requireEngine().getPlaylistTracks(playlistId)

    override fun recordPlayHistory(track: FfiTrack) = requireEngine().recordPlayHistory(track)

    override fun listPlayHistory(limit: UInt): List<FfiTrack> =
        requireEngine().listPlayHistory(limit)

    override fun scanLocalDirectory(dirPath: String): List<FfiLocalTrack> =
        requireEngine().scanLocalDirectory(dirPath)

    override fun listLocalTracks(): List<FfiLocalTrack> = requireEngine().listLocalTracks()

    override suspend fun enqueueDownload(
        tracks: List<FfiTrack>,
        quality: FfiAudioQuality,
        targetDir: String?
    ): List<FfiDownloadTask> = requireEngine().enqueueDownload(tracks, quality, targetDir)

    override suspend fun pauseDownload(taskId: String) = requireEngine().pauseDownload(taskId)

    override suspend fun resumeDownload(taskId: String) = requireEngine().resumeDownload(taskId)

    override suspend fun cancelDownload(taskId: String) = requireEngine().cancelDownload(taskId)

    override fun listDownloads(): List<FfiDownloadTask> = requireEngine().listDownloads()

    override fun getSettings(): FfiAppSettings = requireEngine().getSettings()

    override fun saveSettings(settings: FfiAppSettings) = requireEngine().saveSettings(settings)

    override fun streamCacheSizeBytes(): ULong = requireEngine().streamCacheSizeBytes()

    override fun clearStreamCache() = requireEngine().clearStreamCache()

    override suspend fun startLanSyncHost(): FfiLanSyncHostInfo =
        requireEngine().startLanSyncHost()

    override suspend fun stopLanSyncHost() = requireEngine().stopLanSyncHost()

    override suspend fun syncWithLanPeer(pairingPayload: String): FfiLanSyncResult =
        requireEngine().syncWithLanPeer(pairingPayload)

    override fun exportBackup(path: String, passphrase: String?): FfiBackupSummary =
        requireEngine().exportBackup(path, passphrase)

    override fun importBackup(path: String, passphrase: String?): FfiBackupSummary =
        requireEngine().importBackup(path, passphrase)

    override fun close() {
        synchronized(lock) {
            try {
                engine?.setEventListener(null)
                engine?.close()
            } catch (_: Throwable) {
                // Ignore cleanup exceptions when native lib was never loaded
            } finally {
                engine = null
                _engineReady.value = false
            }
        }
    }
}
