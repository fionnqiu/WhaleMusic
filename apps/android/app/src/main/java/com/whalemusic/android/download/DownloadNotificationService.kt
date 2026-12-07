package com.whalemusic.android.download

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import com.whalemusic.android.WhaleApplication
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import uniffi.whale_ffi_uniffi.FfiDownloadState
import uniffi.whale_ffi_uniffi.FfiWhaleEvent

/**
 * Foreground service observing Rust core download events (`DownloadProgress` and
 * `DownloadStateChanged`) and displaying real-time transfer progress in the system
 * notification shade.
 */
class DownloadNotificationService : Service() {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var observerJob: Job? = null
    private val activeDownloads = LinkedHashMap<String, ActiveDownloadInfo>()

    data class ActiveDownloadInfo(
        val taskId: String,
        val receivedBytes: Long,
        val totalBytes: Long?,
        val speedBps: Long
    )

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel(this)
        val initialNotification = buildSummaryNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                initialNotification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            )
        } else {
            startForeground(NOTIFICATION_ID, initialNotification)
        }
        observeRepositoryEvents()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun observeRepositoryEvents() {
        val repo = (application as? WhaleApplication)?.repository ?: return
        observerJob?.cancel()
        observerJob = scope.launch {
            repo.events.collect { event ->
                when (event) {
                    is FfiWhaleEvent.DownloadProgress -> {
                        activeDownloads[event.taskId] = ActiveDownloadInfo(
                            taskId = event.taskId,
                            receivedBytes = event.receivedBytes.toLong(),
                            totalBytes = event.totalBytes?.toLong(),
                            speedBps = event.speedBps.toLong()
                        )
                        updateNotification()
                    }

                    is FfiWhaleEvent.DownloadStateChanged -> {
                        when (event.state) {
                            FfiDownloadState.COMPLETED,
                            FfiDownloadState.FAILED,
                            FfiDownloadState.CANCELLED,
                            FfiDownloadState.PAUSED -> {
                                activeDownloads.remove(event.taskId)
                                if (activeDownloads.isEmpty()) {
                                    stopForeground(STOP_FOREGROUND_REMOVE)
                                    stopSelf()
                                } else {
                                    updateNotification()
                                }
                            }

                            FfiDownloadState.DOWNLOADING,
                            FfiDownloadState.PENDING -> updateNotification()
                        }
                    }

                    else -> Unit
                }
            }
        }
    }

    private fun updateNotification() {
        val manager = getSystemService(NotificationManager::class.java) ?: return
        manager.notify(NOTIFICATION_ID, buildSummaryNotification())
    }

    private fun buildSummaryNotification(): Notification {
        val count = activeDownloads.size
        val first = activeDownloads.values.firstOrNull()
        val totalSpeed = activeDownloads.values.sumOf { it.speedBps }

        val contentText = if (count == 0) {
            "Preparing downloads…"
        } else {
            val speedText = formatSpeed(totalSpeed)
            "$count active · $speedText"
        }

        val (max, progress, indeterminate) = if (first?.totalBytes != null && first.totalBytes > 0L) {
            val pct = ((first.receivedBytes * 100L) / first.totalBytes).toInt().coerceIn(0, 100)
            Triple(100, pct, false)
        } else {
            Triple(0, 0, true)
        }

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("WhaleMusic Downloads")
            .setContentText(contentText)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setProgress(max, progress, indeterminate)
            .build()
    }

    private fun formatSpeed(bytesPerSec: Long): String {
        return when {
            bytesPerSec >= 1024L * 1024L -> String.format("%.1f MB/s", bytesPerSec / (1024.0 * 1024.0))
            bytesPerSec >= 1024L -> String.format("%d KB/s", bytesPerSec / 1024L)
            else -> "$bytesPerSec B/s"
        }
    }

    override fun onDestroy() {
        observerJob?.cancel()
        scope.cancel()
        super.onDestroy()
    }

    companion object {
        const val CHANNEL_ID = "whale_downloads"
        const val NOTIFICATION_ID = 2048

        fun createNotificationChannel(context: Context) {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Downloads",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Background audio download progress"
            }
            manager.createNotificationChannel(channel)
        }

        fun start(context: Context) {
            createNotificationChannel(context)
            val intent = Intent(context, DownloadNotificationService::class.java)
            context.startForegroundService(intent)
        }
    }
}
