package com.whalemusic.android.ui.screens

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.AudioFile
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.FolderOpen
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.QueueMusic
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExposedDropdownMenuBox
import androidx.compose.material3.ExposedDropdownMenuDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.MenuAnchorType
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Tab
import androidx.compose.material3.TabRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.whalemusic.android.local.MediaStoreAudioEntry
import com.whalemusic.android.ui.WhaleUiState
import com.whalemusic.android.ui.components.TrackRow
import com.whalemusic.android.ui.components.formatDurationMs
import uniffi.whale_ffi_uniffi.FfiLocalTrack
import uniffi.whale_ffi_uniffi.FfiPlaylist
import uniffi.whale_ffi_uniffi.FfiTrack

/**
 * Library screen unifying Favorites, Custom & Imported Playlists, Local Audio (MediaStore + SAF),
 * and Play History.
 */
@Composable
fun LibraryScreen(
    state: WhaleUiState,
    onPlayTrack: (FfiTrack, List<FfiTrack>) -> Unit,
    onToggleFavorite: (FfiTrack) -> Unit,
    onCreatePlaylist: (String) -> Unit,
    onDeletePlaylist: (String) -> Unit,
    onSelectPlaylist: (FfiPlaylist?) -> Unit,
    onImportMusicSheet: (String, String) -> Unit,
    onDownloadTracks: (List<FfiTrack>) -> Unit,
    onAddTrackToPlaylist: (FfiTrack) -> Unit,
    onPickSafLocalFolder: () -> Unit,
    onScanMediaStore: () -> Unit,
    onPlayLocalTrack: (FfiLocalTrack) -> Unit,
    onPlayMediaStoreEntry: (MediaStoreAudioEntry) -> Unit
) {
    var selectedSubTab by remember { mutableIntStateOf(0) }
    val subTabs = listOf("Favorites", "Playlists", "Local", "History")

    var showCreatePlaylistDialog by remember { mutableStateOf(false) }
    var showImportSheetDialog by remember { mutableStateOf(false) }

    Column(modifier = Modifier.fillMaxSize()) {
        TabRow(selectedTabIndex = selectedSubTab) {
            subTabs.forEachIndexed { idx, label ->
                Tab(
                    selected = selectedSubTab == idx,
                    onClick = { selectedSubTab = idx },
                    text = { Text(label) }
                )
            }
        }

        when (selectedSubTab) {
            0 -> {
                if (state.favorites.isEmpty()) {
                    EmptyLibraryHint("No favorite tracks yet")
                } else {
                    LazyColumn(modifier = Modifier.fillMaxSize()) {
                        items(state.favorites, key = { it.uid }) { track ->
                            TrackRow(
                                track = track,
                                isPlayingTrack = state.currentTrack?.uid == track.uid,
                                isFavorite = true,
                                onClick = { onPlayTrack(track, state.favorites) },
                                onToggleFavorite = { onToggleFavorite(track) },
                                onDownload = { onDownloadTracks(listOf(track)) },
                                onAddToPlaylist = { onAddTrackToPlaylist(track) }
                            )
                        }
                    }
                }
            }

            1 -> {
                val activePlaylist = state.selectedPlaylist
                if (activePlaylist != null) {
                    Column(modifier = Modifier.fillMaxSize()) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 8.dp, vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            IconButton(onClick = { onSelectPlaylist(null) }) {
                                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                            }
                            Text(
                                text = activePlaylist.name,
                                style = MaterialTheme.typography.titleLarge,
                                modifier = Modifier.weight(1f),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                            if (state.selectedPlaylistTracks.isNotEmpty()) {
                                IconButton(onClick = {
                                    onPlayTrack(state.selectedPlaylistTracks.first(), state.selectedPlaylistTracks)
                                }) {
                                    Icon(Icons.Default.PlayArrow, contentDescription = "Play All")
                                }
                                IconButton(onClick = { onDownloadTracks(state.selectedPlaylistTracks) }) {
                                    Icon(Icons.Default.Download, contentDescription = "Download All")
                                }
                            }
                        }
                        if (state.selectedPlaylistTracks.isEmpty()) {
                            EmptyLibraryHint("This playlist has no tracks yet")
                        } else {
                            LazyColumn(modifier = Modifier.fillMaxSize()) {
                                items(state.selectedPlaylistTracks, key = { it.uid }) { track ->
                                    TrackRow(
                                        track = track,
                                        isPlayingTrack = state.currentTrack?.uid == track.uid,
                                        isFavorite = track.uid in state.favoriteUids,
                                        onClick = { onPlayTrack(track, state.selectedPlaylistTracks) },
                                        onToggleFavorite = { onToggleFavorite(track) },
                                        onDownload = { onDownloadTracks(listOf(track)) }
                                    )
                                }
                            }
                        }
                    }
                } else {
                    Column(modifier = Modifier.fillMaxSize()) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 16.dp, vertical = 10.dp),
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Button(onClick = { showCreatePlaylistDialog = true }) {
                                Icon(Icons.Default.Add, contentDescription = null)
                                Spacer(modifier = Modifier.width(6.dp))
                                Text("New Playlist")
                            }
                            OutlinedButton(onClick = { showImportSheetDialog = true }) {
                                Icon(Icons.Default.Link, contentDescription = null)
                                Spacer(modifier = Modifier.width(6.dp))
                                Text("Import Sheet")
                            }
                        }
                        if (state.playlists.isEmpty()) {
                            EmptyLibraryHint("Create a playlist or import a music sheet URL")
                        } else {
                            LazyColumn(modifier = Modifier.fillMaxSize()) {
                                items(state.playlists, key = { it.id }) { playlist ->
                                    Row(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .clickable { onSelectPlaylist(playlist) }
                                            .padding(horizontal = 16.dp, vertical = 12.dp),
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        Icon(
                                            imageVector = Icons.Default.QueueMusic,
                                            contentDescription = null,
                                            tint = MaterialTheme.colorScheme.primary
                                        )
                                        Spacer(modifier = Modifier.width(12.dp))
                                        Column(modifier = Modifier.weight(1f)) {
                                            Text(playlist.name, style = MaterialTheme.typography.bodyLarge)
                                            Text(
                                                text = "${playlist.trackCount} tracks",
                                                style = MaterialTheme.typography.bodySmall,
                                                color = MaterialTheme.colorScheme.onSurfaceVariant
                                            )
                                        }
                                        IconButton(onClick = { onDeletePlaylist(playlist.id) }) {
                                            Icon(Icons.Default.DeleteOutline, contentDescription = "Delete")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            2 -> {
                Column(modifier = Modifier.fillMaxSize()) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 16.dp, vertical = 10.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Button(onClick = onScanMediaStore) {
                            Icon(Icons.Default.AudioFile, contentDescription = null)
                            Spacer(modifier = Modifier.width(6.dp))
                            Text("MediaStore")
                        }
                        OutlinedButton(onClick = onPickSafLocalFolder) {
                            Icon(Icons.Default.FolderOpen, contentDescription = null)
                            Spacer(modifier = Modifier.width(6.dp))
                            Text("SAF Folder")
                        }
                    }
                    state.localScanProgress?.let { prog ->
                        Text(
                            text = "Scanned ${prog.scanned} · Indexed ${prog.indexed}" +
                                if (prog.finished) " (Done)" else "…",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp)
                        )
                    }
                    if (state.localTracks.isEmpty() && state.mediaStoreEntries.isEmpty()) {
                        EmptyLibraryHint("Tap MediaStore or pick a SAF folder to index local audio")
                    } else {
                        LazyColumn(modifier = Modifier.fillMaxSize()) {
                            items(state.localTracks, key = { it.id }) { local ->
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clickable { onPlayLocalTrack(local) }
                                        .padding(horizontal = 16.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Icon(Icons.Default.AudioFile, contentDescription = null)
                                    Spacer(modifier = Modifier.width(12.dp))
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(local.title, style = MaterialTheme.typography.bodyLarge, maxLines = 1)
                                        Text(
                                            text = "${local.artist} · ${local.format.uppercase()}",
                                            style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }
                                }
                            }
                            items(state.mediaStoreEntries, key = { "ms:${it.id}" }) { entry ->
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clickable { onPlayMediaStoreEntry(entry) }
                                        .padding(horizontal = 16.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Icon(Icons.Default.AudioFile, contentDescription = null)
                                    Spacer(modifier = Modifier.width(12.dp))
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(entry.title, style = MaterialTheme.typography.bodyLarge, maxLines = 1)
                                        Text(
                                            text = "${entry.artist} · ${formatDurationMs(entry.durationMs)}",
                                            style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }

            3 -> {
                if (state.playHistory.isEmpty()) {
                    EmptyLibraryHint("Play history will appear here")
                } else {
                    LazyColumn(modifier = Modifier.fillMaxSize()) {
                        items(state.playHistory, key = { "${it.uid}_${it.rawId}" }) { track ->
                            TrackRow(
                                track = track,
                                isPlayingTrack = state.currentTrack?.uid == track.uid,
                                isFavorite = track.uid in state.favoriteUids,
                                onClick = { onPlayTrack(track, state.playHistory) },
                                onToggleFavorite = { onToggleFavorite(track) },
                                onDownload = { onDownloadTracks(listOf(track)) },
                                onAddToPlaylist = { onAddTrackToPlaylist(track) }
                            )
                        }
                    }
                }
            }
        }
    }

    if (showCreatePlaylistDialog) {
        var name by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { showCreatePlaylistDialog = false },
            title = { Text("Create Playlist") },
            text = {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    label = { Text("Playlist name") },
                    singleLine = true
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        onCreatePlaylist(name)
                        showCreatePlaylistDialog = false
                    }
                ) { Text("Create") }
            },
            dismissButton = {
                TextButton(onClick = { showCreatePlaylistDialog = false }) { Text("Cancel") }
            }
        )
    }

    if (showImportSheetDialog) {
        ImportSheetDialog(
            plugins = state.plugins.filter { it.enabled },
            onDismiss = { showImportSheetDialog = false },
            onImport = { pluginId, urlLike ->
                onImportMusicSheet(pluginId, urlLike)
                showImportSheetDialog = false
            }
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ImportSheetDialog(
    plugins: List<uniffi.whale_ffi_uniffi.FfiPluginMeta>,
    onDismiss: () -> Unit,
    onImport: (String, String) -> Unit
) {
    var selectedPluginId by remember { mutableStateOf(plugins.firstOrNull()?.id.orEmpty()) }
    var urlLike by remember { mutableStateOf("") }
    var expanded by remember { mutableStateOf(false) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Import External Music Sheet") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                ExposedDropdownMenuBox(
                    expanded = expanded,
                    onExpandedChange = { expanded = !expanded }
                ) {
                    val currentName = plugins.firstOrNull { it.id == selectedPluginId }?.name
                        ?: "Select plugin"
                    OutlinedTextField(
                        value = currentName,
                        onValueChange = {},
                        readOnly = true,
                        label = { Text("Plugin source") },
                        trailingIcon = { ExposedDropdownMenuDefaults.TrailingIcon(expanded = expanded) },
                        modifier = Modifier
                            .menuAnchor(MenuAnchorType.PrimaryNotEditable)
                            .fillMaxWidth()
                    )
                    ExposedDropdownMenu(
                        expanded = expanded,
                        onDismissRequest = { expanded = false }
                    ) {
                        plugins.forEach { plugin ->
                            DropdownMenuItem(
                                text = { Text(plugin.name) },
                                onClick = {
                                    selectedPluginId = plugin.id
                                    expanded = false
                                }
                            )
                        }
                    }
                }
                OutlinedTextField(
                    value = urlLike,
                    onValueChange = { urlLike = it },
                    label = { Text("Playlist URL or ID") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )
            }
        },
        confirmButton = {
            TextButton(
                enabled = selectedPluginId.isNotBlank() && urlLike.isNotBlank(),
                onClick = { onImport(selectedPluginId, urlLike) }
            ) { Text("Import") }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Cancel") }
        }
    )
}

@Composable
private fun EmptyLibraryHint(text: String) {
    Box(
        modifier = Modifier
            .fillMaxSize()
            .padding(24.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = text,
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
    }
}
