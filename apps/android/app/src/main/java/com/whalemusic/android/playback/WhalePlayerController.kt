package com.whalemusic.android.playback

import android.content.ComponentName
import android.content.Context
import android.net.Uri
import androidx.core.content.ContextCompat
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.ListenableFuture
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import uniffi.whale_ffi_uniffi.FfiPlayableSource
import uniffi.whale_ffi_uniffi.FfiTrack
import java.io.File

/**
 * Abstraction over platform playback controls so [com.whalemusic.android.ui.WhaleViewModel]
 * can be unit-tested on the JVM without requiring Android `MediaController` or services.
 */
interface PlaybackBridge {
    val isPlaying: StateFlow<Boolean>
    val positionMs: StateFlow<Long>
    val durationMs: StateFlow<Long>
    val playbackEndedEvent: StateFlow<Long>
    val playerError: StateFlow<String?>

    fun playSource(track: FfiTrack, source: FfiPlayableSource)
    fun togglePlayPause()
    fun seekTo(positionMs: Long)
    fun pause()
    fun stop()
}

/**
 * Connects the Compose UI / ViewModel layer to [WhalePlaybackService] via Media3 [MediaController].
 * Polls playback position every 250ms while playing to keep synced lyrics and seekbar smooth.
 */
class WhalePlayerController(
    context: Context
) : PlaybackBridge {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private var controllerFuture: ListenableFuture<MediaController>? = null
    private var controller: MediaController? = null
    private var pollJob: Job? = null
    private var pendingMediaItem: MediaItem? = null

    private val _isPlaying = MutableStateFlow(false)
    override val isPlaying: StateFlow<Boolean> = _isPlaying.asStateFlow()

    private val _positionMs = MutableStateFlow(0L)
    override val positionMs: StateFlow<Long> = _positionMs.asStateFlow()

    private val _durationMs = MutableStateFlow(0L)
    override val durationMs: StateFlow<Long> = _durationMs.asStateFlow()

    private val _playbackEndedEvent = MutableStateFlow(0L)
    override val playbackEndedEvent: StateFlow<Long> = _playbackEndedEvent.asStateFlow()

    private val _playerError = MutableStateFlow<String?>(null)
    override val playerError: StateFlow<String?> = _playerError.asStateFlow()

    private val playerListener = object : Player.Listener {
        override fun onIsPlayingChanged(isPlaying: Boolean) {
            _isPlaying.value = isPlaying
            if (isPlaying) startPositionPolling() else stopPositionPolling()
        }

        override fun onPlaybackStateChanged(playbackState: Int) {
            val ctrl = controller ?: return
            if (ctrl.duration > 0L) {
                _durationMs.value = ctrl.duration
            }
            if (playbackState == Player.STATE_ENDED) {
                _playbackEndedEvent.value += 1L
            }
        }

        override fun onPlayerError(error: PlaybackException) {
            _playerError.value = error.localizedMessage ?: "Playback failed (${error.errorCodeName})"
            _isPlaying.value = false
            stopPositionPolling()
        }
    }

    fun connect() {
        if (controller != null || controllerFuture != null) return
        val sessionToken = SessionToken(
            appContext,
            ComponentName(appContext, WhalePlaybackService::class.java)
        )
        val future = MediaController.Builder(appContext, sessionToken).buildAsync()
        controllerFuture = future
        future.addListener(
            {
                try {
                    val mediaController = future.get()
                    controller = mediaController
                    mediaController.addListener(playerListener)
                    _isPlaying.value = mediaController.isPlaying
                    if (mediaController.duration > 0L) {
                        _durationMs.value = mediaController.duration
                    }
                    pendingMediaItem?.let { item ->
                        pendingMediaItem = null
                        mediaController.setMediaItem(item)
                        mediaController.prepare()
                        mediaController.play()
                    }
                    if (mediaController.isPlaying) startPositionPolling()
                } catch (err: Throwable) {
                    _playerError.value = "Failed to connect playback service: ${err.message}"
                }
            },
            ContextCompat.getMainExecutor(appContext)
        )
    }

    override fun playSource(track: FfiTrack, source: FfiPlayableSource) {
        _playerError.value = null
        val uri = normalizePlayableUri(source.uri, source.isLocal)
        if (!source.isLocal) {
            PlaybackHeaderRegistry.register(uri.toString(), source.headers)
        }

        val metadata = MediaMetadata.Builder()
            .setTitle(track.title)
            .setArtist(track.artist)
            .setAlbumTitle(track.album)
            .apply {
                track.artworkUrl?.takeIf { it.isNotBlank() }?.let { setArtworkUri(Uri.parse(it)) }
            }
            .build()

        val mediaItem = MediaItem.Builder()
            .setMediaId(track.uid)
            .setUri(uri)
            .setMediaMetadata(metadata)
            .build()

        _positionMs.value = 0L
        _durationMs.value = ((track.durationSec ?: 0.0) * 1000.0).toLong()

        val ctrl = controller
        if (ctrl == null) {
            pendingMediaItem = mediaItem
            connect()
            return
        }
        ctrl.setMediaItem(mediaItem)
        ctrl.prepare()
        ctrl.play()
    }

    override fun togglePlayPause() {
        val ctrl = controller ?: run {
            connect()
            return
        }
        if (ctrl.isPlaying) {
            ctrl.pause()
        } else {
            ctrl.play()
        }
    }

    override fun seekTo(positionMs: Long) {
        val clamped = positionMs.coerceAtLeast(0L)
        _positionMs.value = clamped
        controller?.seekTo(clamped)
    }

    override fun pause() {
        controller?.pause()
    }

    override fun stop() {
        stopPositionPolling()
        controller?.stop()
        _isPlaying.value = false
        _positionMs.value = 0L
    }

    fun release() {
        stopPositionPolling()
        controller?.removeListener(playerListener)
        controllerFuture?.let { MediaController.releaseFuture(it) }
        controllerFuture = null
        controller = null
    }

    private fun startPositionPolling() {
        if (pollJob?.isActive == true) return
        pollJob = scope.launch {
            while (isActive) {
                val ctrl = controller
                if (ctrl != null) {
                    _positionMs.value = ctrl.currentPosition.coerceAtLeast(0L)
                    if (ctrl.duration > 0L) {
                        _durationMs.value = ctrl.duration
                    }
                }
                delay(250L)
            }
        }
    }

    private fun stopPositionPolling() {
        pollJob?.cancel()
        pollJob = null
    }

    private fun normalizePlayableUri(rawUri: String, isLocal: Boolean): Uri {
        return if (isLocal && !rawUri.startsWith("file://") && !rawUri.startsWith("content://")) {
            Uri.fromFile(File(rawUri))
        } else {
            Uri.parse(rawUri)
        }
    }
}
