package com.whalemusic.android.playback

import android.content.Intent
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.ResolvingDataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import java.io.File
import java.util.concurrent.ConcurrentHashMap

/**
 * Thread-safe registry mapping resolved stream URIs to their plugin-provided HTTP headers
 * (e.g. `Referer`, `User-Agent`, `Cookie`) so `ExoPlayer` requests include them per track.
 */
object PlaybackHeaderRegistry {
    private val headersByUri = ConcurrentHashMap<String, Map<String, String>>()

    fun register(uri: String, headers: Map<String, String>) {
        if (headers.isEmpty()) {
            headersByUri.remove(uri)
        } else {
            headersByUri[uri] = headers.toMap()
        }
    }

    fun getHeaders(uri: String): Map<String, String> = headersByUri[uri].orEmpty()

    fun clear() {
        headersByUri.clear()
    }
}

/**
 * Foreground Media3 [MediaSessionService] hosting [ExoPlayer] and the system [MediaSession].
 * Integrates lock-screen controls, audio focus, becoming-noisy (headphone unplug) auto-pause,
 * per-track HTTP header forwarding, and an isolated streaming cache (`cacheDir/stream_cache`).
 */
@OptIn(UnstableApi::class)
class WhalePlaybackService : MediaSessionService() {

    private var player: ExoPlayer? = null
    private var mediaSession: MediaSession? = null
    private var streamCache: SimpleCache? = null

    override fun onCreate() {
        super.onCreate()

        // Keep online stream cache strictly inside `cacheDir/stream_cache` so it stays
        // isolated from formal user downloads stored in external/SAF directories.
        val cacheDir = File(applicationContext.cacheDir, "stream_cache").apply { mkdirs() }
        val evictor = LeastRecentlyUsedCacheEvictor(1024L * 1024L * 1024L) // 1 GiB default cap
        val dbProvider = StandaloneDatabaseProvider(applicationContext)
        val cache = SimpleCache(cacheDir, evictor, dbProvider)
        streamCache = cache

        val httpFactory = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(15_000)
            .setReadTimeoutMs(15_000)

        // Wrap HTTP upstream with ResolvingDataSource so each MediaItem receives its own headers
        val headerAwareHttpFactory = ResolvingDataSource.Factory(httpFactory) { dataSpec ->
            val extraHeaders = PlaybackHeaderRegistry.getHeaders(dataSpec.uri.toString())
            if (extraHeaders.isEmpty()) {
                dataSpec
            } else {
                dataSpec.withAdditionalHeaders(extraHeaders)
            }
        }

        val cacheUpstreamFactory: DataSource.Factory = CacheDataSource.Factory()
            .setCache(cache)
            .setUpstreamDataSourceFactory(headerAwareHttpFactory)
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)

        // DefaultDataSource supports local file:// and content:// URIs natively while
        // delegating http/https URIs to the header-aware cached factory.
        val compositeDataSourceFactory = DefaultDataSource.Factory(
            applicationContext,
            cacheUpstreamFactory
        )

        val audioAttributes = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
            .build()

        val exoPlayer = ExoPlayer.Builder(applicationContext)
            .setMediaSourceFactory(DefaultMediaSourceFactory(compositeDataSourceFactory))
            .setAudioAttributes(audioAttributes, /* handleAudioFocus = */ true)
            .setHandleAudioBecomingNoisy(true)
            .build()

        player = exoPlayer
        mediaSession = MediaSession.Builder(this, exoPlayer).build()
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? {
        return mediaSession
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        val currentPlayer = mediaSession?.player
        if (currentPlayer == null || !currentPlayer.playWhenReady ||
            currentPlayer.mediaItemCount == 0 || currentPlayer.playbackState == Player.STATE_ENDED
        ) {
            stopSelf()
        }
    }

    override fun onDestroy() {
        mediaSession?.run {
            player.release()
            release()
        }
        mediaSession = null
        player = null
        try {
            streamCache?.release()
        } catch (_: Throwable) {
            // Ignore cache release failures during teardown
        }
        streamCache = null
        super.onDestroy()
    }
}
