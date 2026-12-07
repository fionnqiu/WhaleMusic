package com.whalemusic.android.ui

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.Explore
import androidx.compose.material.icons.filled.Extension
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.QueueMusic
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.whalemusic.android.download.DownloadNotificationService
import com.whalemusic.android.local.LocalAudioHelper
import com.whalemusic.android.overlay.FloatingLyricsService
import com.whalemusic.android.ui.components.MiniPlayerBar
import com.whalemusic.android.ui.components.NowPlayingSheet
import com.whalemusic.android.ui.components.QueueModalSheet
import com.whalemusic.android.ui.screens.DiscoverScreen
import com.whalemusic.android.ui.screens.DownloadsScreen
import com.whalemusic.android.ui.screens.LibraryScreen
import com.whalemusic.android.ui.screens.PluginsScreen
import com.whalemusic.android.ui.screens.SearchScreen
import com.whalemusic.android.ui.screens.SettingsScreen
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.whale_ffi_uniffi.FfiTrack
import java.io.File

/**
 * Root Jetpack Compose application shell hosting the 6-tab Material 3 NavigationBar,
 * docked MiniPlayerBar, expandable NowPlayingSheet, and Android SAF/permission launchers.
 */
@Composable
fun WhaleApp(viewModel: WhaleViewModel) {
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val snackbarHostState = remember { SnackbarHostState() }

    var showQueueSheet by remember { mutableStateOf(false) }
    var trackPendingPlaylistAdd by remember { mutableStateOf<FfiTrack?>(null) }
    var pendingBackupPassphrase by remember { mutableStateOf<String?>(null) }
    var pendingSafAction by remember { mutableStateOf<SafFolderAction?>(null) }

    LaunchedEffect(state.statusMessage) {
        val msg = state.statusMessage ?: return@LaunchedEffect
        snackbarHostState.showSnackbar(msg)
        viewModel.clearStatusMessage()
    }

    // SAF Directory picker for local scan or download directory
    val safTreeLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocumentTree()
    ) { treeUri ->
        val action = pendingSafAction
        pendingSafAction = null
        if (treeUri != null && action != null) {
            val resolvedPath = LocalAudioHelper.persistTreePermissionAndResolvePath(context, treeUri)
            if (resolvedPath != null) {
                when (action) {
                    SafFolderAction.LOCAL_SCAN -> viewModel.scanLocalDirectory(resolvedPath)
                    SafFolderAction.DOWNLOAD_DIR -> {
                        val updated = state.appSettings.copy(downloadDir = resolvedPath)
                        viewModel.saveAppSettings(updated)
                    }
                }
            } else {
                scope.launch {
                    snackbarHostState.showSnackbar("Selected folder could not be mapped to a local path")
                }
            }
        }
    }

    // Local .js plugin file picker
    val pluginJsPicker = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri != null) {
            scope.launch {
                val code = withContext(Dispatchers.IO) {
                    context.contentResolver.openInputStream(uri)?.bufferedReader()?.use { it.readText() }
                }
                if (!code.isNullOrBlank()) {
                    viewModel.installPluginFromCode(code, null)
                }
            }
        }
    }

    // Backup export (.whalebkp) via SAF CreateDocument
    val exportBackupLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.CreateDocument("application/octet-stream")
    ) { uri ->
        val pass = pendingBackupPassphrase
        pendingBackupPassphrase = null
        if (uri != null) {
            val tempFile = File(context.cacheDir, "export_tmp.whalebkp")
            viewModel.exportBackup(tempFile.absolutePath, pass) { ok ->
                scope.launch {
                    try {
                        if (ok && tempFile.exists()) {
                            withContext(Dispatchers.IO) {
                                context.contentResolver.openOutputStream(uri)?.use { out ->
                                    tempFile.inputStream().use { input -> input.copyTo(out) }
                                }
                            }
                        }
                    } finally {
                        tempFile.delete()
                    }
                }
            }
        }
    }

    // Backup import (.whalebkp) via SAF OpenDocument
    val importBackupLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument()
    ) { uri ->
        val pass = pendingBackupPassphrase
        pendingBackupPassphrase = null
        if (uri != null) {
            scope.launch {
                val tempFile = File(context.cacheDir, "import_tmp.whalebkp")
                val copied = withContext(Dispatchers.IO) {
                    context.contentResolver.openInputStream(uri)?.use { input ->
                        tempFile.outputStream().use { out -> input.copyTo(out) }
                        true
                    } ?: false
                }
                if (copied) {
                    viewModel.importBackup(tempFile.absolutePath, pass) {
                        tempFile.delete()
                    }
                } else {
                    tempFile.delete()
                }
            }
        }
    }

    // Audio read permission launcher for MediaStore scan
    val audioPermission = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        Manifest.permission.READ_MEDIA_AUDIO
    } else {
        Manifest.permission.READ_EXTERNAL_STORAGE
    }
    val audioPermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            scope.launch {
                val entries = withContext(Dispatchers.IO) { LocalAudioHelper.queryMediaStoreAudio(context) }
                viewModel.setMediaStoreEntries(entries)
            }
        } else {
            scope.launch {
                snackbarHostState.showSnackbar("Audio permission is required to scan MediaStore")
            }
        }
    }

    val notificationPermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission()
    ) { _ ->
        DownloadNotificationService.start(context)
    }

    val overlaySettingsLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.StartActivityForResult()
    ) {
        if (Settings.canDrawOverlays(context)) {
            val started = FloatingLyricsService.start(context)
            viewModel.setFloatingLyricsEnabled(started)
        }
    }

    val triggerDownloadWithNotification: (List<FfiTrack>) -> Unit = { tracks ->
        viewModel.enqueueDownload(tracks) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED
            ) {
                notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
            } else {
                DownloadNotificationService.start(context)
            }
        }
    }

    Scaffold(
        snackbarHost = { SnackbarHost(hostState = snackbarHostState) },
        bottomBar = {
            Column {
                state.currentTrack?.let { current ->
                    MiniPlayerBar(
                        track = current,
                        isPlaying = state.isPlaying,
                        isResolving = state.isResolvingPlayable,
                        positionMs = state.positionMs,
                        durationMs = state.durationMs,
                        fallbackNotice = state.fallbackNotice,
                        onExpand = { viewModel.setNowPlayingExpanded(true) },
                        onTogglePlayPause = viewModel::togglePlayPause,
                        onNext = { viewModel.playNext(userInitiated = true) },
                        onOpenQueue = { showQueueSheet = true }
                    )
                }
                NavigationBar {
                    WhaleTab.entries.forEach { tab ->
                        val icon = when (tab) {
                            WhaleTab.DISCOVER -> Icons.Default.Explore
                            WhaleTab.SEARCH -> Icons.Default.Search
                            WhaleTab.LIBRARY -> Icons.Default.LibraryMusic
                            WhaleTab.DOWNLOADS -> Icons.Default.Download
                            WhaleTab.PLUGINS -> Icons.Default.Extension
                            WhaleTab.SETTINGS -> Icons.Default.Settings
                        }
                        NavigationBarItem(
                            selected = state.selectedTab == tab,
                            onClick = { viewModel.selectTab(tab) },
                            icon = { Icon(icon, contentDescription = tab.label) },
                            label = {
                                Text(
                                    text = tab.label,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                        )
                    }
                }
            }
        }
    ) { innerPadding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
        ) {
            when (state.selectedTab) {
                WhaleTab.DISCOVER -> DiscoverScreen(
                    state = state,
                    onSelectPlugin = viewModel::selectDiscoverPlugin,
                    onRefresh = viewModel::loadDiscoverForPlugin,
                    onSelectRecommendTag = viewModel::selectRecommendTag,
                    onOpenTopList = viewModel::openTopList,
                    onOpenMusicSheet = viewModel::openMusicSheet,
                    onCloseCollection = viewModel::closeCollectionDetail,
                    onPlayTrack = viewModel::playTrack,
                    onToggleFavorite = viewModel::toggleFavorite,
                    onDownloadTracks = triggerDownloadWithNotification,
                    onAddTrackToPlaylist = { trackPendingPlaylistAdd = it },
                    onGoToPlugins = { viewModel.selectTab(WhaleTab.PLUGINS) }
                )

                WhaleTab.SEARCH -> SearchScreen(
                    state = state,
                    onQueryChange = viewModel::setSearchQuery,
                    onSearch = { viewModel.performSearch() },
                    onSelectSearchType = viewModel::setSearchType,
                    onSelectPlugin = viewModel::setSelectedSearchPlugin,
                    onPlayTrack = viewModel::playTrack,
                    onToggleFavorite = viewModel::toggleFavorite,
                    onDownloadTrack = { triggerDownloadWithNotification(listOf(it)) },
                    onAddTrackToPlaylist = { trackPendingPlaylistAdd = it },
                    onOpenSheetInDiscover = { sheet ->
                        viewModel.selectTab(WhaleTab.DISCOVER)
                        viewModel.openMusicSheet(sheet)
                    }
                )

                WhaleTab.LIBRARY -> LibraryScreen(
                    state = state,
                    onPlayTrack = viewModel::playTrack,
                    onToggleFavorite = viewModel::toggleFavorite,
                    onCreatePlaylist = viewModel::createPlaylist,
                    onDeletePlaylist = viewModel::deletePlaylist,
                    onSelectPlaylist = viewModel::selectPlaylist,
                    onImportMusicSheet = viewModel::importMusicSheet,
                    onDownloadTracks = triggerDownloadWithNotification,
                    onAddTrackToPlaylist = { trackPendingPlaylistAdd = it },
                    onPickSafLocalFolder = {
                        pendingSafAction = SafFolderAction.LOCAL_SCAN
                        safTreeLauncher.launch(null)
                    },
                    onScanMediaStore = {
                        if (ContextCompat.checkSelfPermission(context, audioPermission) ==
                            PackageManager.PERMISSION_GRANTED
                        ) {
                            scope.launch {
                                val entries = withContext(Dispatchers.IO) {
                                    LocalAudioHelper.queryMediaStoreAudio(context)
                                }
                                viewModel.setMediaStoreEntries(entries)
                            }
                        } else {
                            audioPermissionLauncher.launch(audioPermission)
                        }
                    },
                    onPlayLocalTrack = viewModel::playLocalTrack,
                    onPlayMediaStoreEntry = viewModel::playMediaStoreEntry
                )

                WhaleTab.DOWNLOADS -> DownloadsScreen(
                    state = state,
                    onRefresh = viewModel::refreshDownloads,
                    onPause = viewModel::pauseDownload,
                    onResume = viewModel::resumeDownload,
                    onCancel = viewModel::cancelDownload
                )

                WhaleTab.PLUGINS -> PluginsScreen(
                    state = state,
                    onInstallFromUrl = viewModel::installPluginFromUrl,
                    onInstallFromCode = { code -> viewModel.installPluginFromCode(code) },
                    onPickLocalPluginFile = {
                        pluginJsPicker.launch(arrayOf("application/javascript", "text/javascript", "*/*"))
                    },
                    onSetPluginEnabled = viewModel::setPluginEnabled,
                    onSetPluginUserVars = viewModel::setPluginUserVars,
                    onRemovePlugin = viewModel::removePlugin,
                    onAddSubscription = viewModel::addSubscription,
                    onRemoveSubscription = viewModel::removeSubscription,
                    onSyncSubscriptions = viewModel::syncSubscriptions,
                    onRunDebug = viewModel::runDebugPlugin,
                    onRefreshLogs = { viewModel.refreshLogs() }
                )

                WhaleTab.SETTINGS -> SettingsScreen(
                    state = state,
                    onSaveSettings = viewModel::saveAppSettings,
                    onPickDownloadDir = {
                        pendingSafAction = SafFolderAction.DOWNLOAD_DIR
                        safTreeLauncher.launch(null)
                    },
                    onClearStreamCache = viewModel::clearStreamCache,
                    onToggleFloatingLyrics = { enable ->
                        if (enable) {
                            if (Settings.canDrawOverlays(context)) {
                                FloatingLyricsService.start(context)
                                viewModel.setFloatingLyricsEnabled(true)
                            } else {
                                val intent = Intent(
                                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                    Uri.parse("package:${context.packageName}")
                                )
                                overlaySettingsLauncher.launch(intent)
                            }
                        } else {
                            FloatingLyricsService.stop(context)
                            viewModel.setFloatingLyricsEnabled(false)
                        }
                    },
                    onStartLanSyncHost = viewModel::startLanSyncHost,
                    onStopLanSyncHost = viewModel::stopLanSyncHost,
                    onSyncWithLanPeer = viewModel::syncWithLanPeer,
                    onExportBackup = { passphrase ->
                        pendingBackupPassphrase = passphrase
                        exportBackupLauncher.launch("whalemusic_backup.whalebkp")
                    },
                    onImportBackup = { passphrase ->
                        pendingBackupPassphrase = passphrase
                        importBackupLauncher.launch(arrayOf("*/*"))
                    }
                )
            }
        }
    }

    if (state.isNowPlayingExpanded && state.currentTrack != null) {
        NowPlayingSheet(
            state = state,
            onDismiss = { viewModel.setNowPlayingExpanded(false) },
            onTogglePlayPause = viewModel::togglePlayPause,
            onPrevious = viewModel::playPrevious,
            onNext = { viewModel.playNext(userInitiated = true) },
            onSeekTo = viewModel::seekTo,
            onCycleLoopMode = viewModel::cycleLoopMode,
            onSelectQuality = viewModel::setPreferredQuality,
            onToggleTranslation = viewModel::toggleTranslation,
            onToggleFavorite = viewModel::toggleFavorite,
            onDownloadTrack = { triggerDownloadWithNotification(listOf(it)) },
            onManualFallbackSearch = viewModel::triggerManualFallbackSearch,
            onPlayQueueIndex = viewModel::playAtIndex,
            onRemoveQueueIndex = viewModel::removeFromQueue,
            onClearQueue = viewModel::clearQueue
        )
    }

    if (showQueueSheet) {
        QueueModalSheet(
            queue = state.queue,
            currentIndex = state.currentIndex,
            onDismiss = { showQueueSheet = false },
            onPlayIndex = { idx ->
                viewModel.playAtIndex(idx)
                showQueueSheet = false
            },
            onRemoveIndex = viewModel::removeFromQueue,
            onClearQueue = {
                viewModel.clearQueue()
                showQueueSheet = false
            }
        )
    }

    trackPendingPlaylistAdd?.let { track ->
        AlertDialog(
            onDismissRequest = { trackPendingPlaylistAdd = null },
            title = { Text("Add to Playlist") },
            text = {
                if (state.playlists.isEmpty()) {
                    Text("No playlists created yet. Create one in Library first.")
                } else {
                    Column {
                        state.playlists.forEach { playlist ->
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clickable {
                                        viewModel.addTrackToPlaylist(playlist.id, track)
                                        trackPendingPlaylistAdd = null
                                    }
                                    .padding(vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Icon(Icons.Default.QueueMusic, contentDescription = null)
                                Spacer(modifier = Modifier.width(10.dp))
                                Text(playlist.name, style = MaterialTheme.typography.bodyLarge)
                            }
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { trackPendingPlaylistAdd = null }) {
                    Text("Close")
                }
            }
        )
    }
}

private enum class SafFolderAction {
    LOCAL_SCAN,
    DOWNLOAD_DIR
}
