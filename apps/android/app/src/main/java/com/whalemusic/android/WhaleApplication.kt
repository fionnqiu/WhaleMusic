package com.whalemusic.android

import android.app.Application
import com.whalemusic.android.core.UniFfiWhaleEngineRepository
import com.whalemusic.android.core.WhaleEngineRepository
import com.whalemusic.android.download.DownloadNotificationService
import com.whalemusic.android.playback.WhalePlayerController
import java.io.File

/**
 * Application entry point holding app-scoped core repository and Media3 controller instances.
 */
class WhaleApplication : Application() {

    lateinit var repository: WhaleEngineRepository
        private set

    lateinit var playerController: WhalePlayerController
        private set

    override fun onCreate() {
        super.onCreate()
        val dataDir = File(filesDir, "whale_core").apply { mkdirs() }.absolutePath
        repository = UniFfiWhaleEngineRepository(dataDir)
        playerController = WhalePlayerController(this)
        DownloadNotificationService.createNotificationChannel(this)
    }

    override fun onTerminate() {
        playerController.release()
        repository.close()
        super.onTerminate()
    }
}
