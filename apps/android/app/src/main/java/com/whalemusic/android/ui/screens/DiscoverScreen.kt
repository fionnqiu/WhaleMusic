package com.whalemusic.android.ui.screens

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.whalemusic.android.ui.WhaleUiState
import com.whalemusic.android.ui.components.ArtworkCover
import com.whalemusic.android.ui.components.TrackRow
import uniffi.whale_ffi_uniffi.FfiMusicSheet
import uniffi.whale_ffi_uniffi.FfiTopListItem
import uniffi.whale_ffi_uniffi.FfiTrack

/**
 * Discover screen displaying plugin-provided Top Lists and Recommended Music Sheets,
 * plus drill-down track detail view with batch play and batch download actions.
 */
@Composable
fun DiscoverScreen(
    state: WhaleUiState,
    onSelectPlugin: (String) -> Unit,
    onRefresh: (String) -> Unit,
    onSelectRecommendTag: (String?) -> Unit,
    onOpenTopList: (FfiTopListItem) -> Unit,
    onOpenMusicSheet: (FfiMusicSheet) -> Unit,
    onCloseCollection: () -> Unit,
    onPlayTrack: (FfiTrack, List<FfiTrack>) -> Unit,
    onToggleFavorite: (FfiTrack) -> Unit,
    onDownloadTracks: (List<FfiTrack>) -> Unit,
    onAddTrackToPlaylist: (FfiTrack) -> Unit,
    onGoToPlugins: () -> Unit
) {
    val activeTitle = state.activeCollectionTitle
    if (activeTitle != null) {
        CollectionTracksDetail(
            title = activeTitle,
            tracks = state.activeCollectionTracks,
            state = state,
            onBack = onCloseCollection,
            onPlayTrack = onPlayTrack,
            onToggleFavorite = onToggleFavorite,
            onDownloadTracks = onDownloadTracks,
            onAddTrackToPlaylist = onAddTrackToPlaylist
        )
        return
    }

    val enabledPlugins = state.plugins.filter { it.enabled }

    Column(modifier = Modifier.fillMaxSize()) {
        if (state.isLoadingDiscover) {
            LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
        }

        if (enabledPlugins.isEmpty()) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(24.dp),
                contentAlignment = Alignment.Center
            ) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Text(
                        text = "No music sources installed yet",
                        style = MaterialTheme.typography.titleMedium
                    )
                    Text(
                        text = "Import a MusicFree JS plugin or subscription in Plugins to browse charts and recommendations.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Button(onClick = onGoToPlugins) {
                        Text("Open Plugin Hub")
                    }
                }
            }
            return
        }

        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(bottom = 24.dp)
        ) {
            item {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Text(
                        text = "Discover",
                        style = MaterialTheme.typography.headlineSmall
                    )
                    state.selectedDiscoverPluginId?.let { id ->
                        IconButton(onClick = { onRefresh(id) }) {
                            Icon(Icons.Default.Refresh, contentDescription = "Refresh")
                        }
                    }
                }
            }

            item {
                LazyRow(
                    contentPadding = PaddingValues(horizontal = 16.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    items(enabledPlugins, key = { it.id }) { plugin ->
                        FilterChip(
                            selected = plugin.id == state.selectedDiscoverPluginId,
                            onClick = { onSelectPlugin(plugin.id) },
                            label = { Text(plugin.name) }
                        )
                    }
                }
            }

            if (state.topListGroups.isNotEmpty()) {
                item {
                    Text(
                        text = "Top Lists",
                        style = MaterialTheme.typography.titleMedium,
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp)
                    )
                }
                items(state.topListGroups) { group ->
                    Column(modifier = Modifier.padding(bottom = 12.dp)) {
                        if (group.title.isNotBlank()) {
                            Text(
                                text = group.title,
                                style = MaterialTheme.typography.labelLarge,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp)
                            )
                        }
                        LazyRow(
                            contentPadding = PaddingValues(horizontal = 16.dp),
                            horizontalArrangement = Arrangement.spacedBy(12.dp)
                        ) {
                            items(group.items) { item ->
                                Card(
                                    modifier = Modifier
                                        .width(136.dp)
                                        .clickable { onOpenTopList(item) },
                                    shape = RoundedCornerShape(14.dp),
                                    colors = CardDefaults.cardColors(
                                        containerColor = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f)
                                    )
                                ) {
                                    Column(modifier = Modifier.padding(10.dp)) {
                                        ArtworkCover(
                                            url = item.coverUrl,
                                            contentDescription = item.title,
                                            size = 116.dp,
                                            cornerRadius = 10.dp
                                        )
                                        Spacer(modifier = Modifier.height(8.dp))
                                        Text(
                                            text = item.title,
                                            style = MaterialTheme.typography.bodyMedium,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis
                                        )
                                        item.description?.takeIf { it.isNotBlank() }?.let { desc ->
                                            Text(
                                                text = desc,
                                                style = MaterialTheme.typography.labelSmall,
                                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if (state.recommendTags.isNotEmpty() || state.recommendSheets.isNotEmpty()) {
                item {
                    Text(
                        text = "Recommended Sheets",
                        style = MaterialTheme.typography.titleMedium,
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp)
                    )
                }
            }

            if (state.recommendTags.isNotEmpty()) {
                item {
                    LazyRow(
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 4.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        item {
                            FilterChip(
                                selected = state.selectedRecommendTagId == null,
                                onClick = { onSelectRecommendTag(null) },
                                label = { Text("All") }
                            )
                        }
                        items(state.recommendTags, key = { it.id }) { tag ->
                            FilterChip(
                                selected = state.selectedRecommendTagId == tag.id,
                                onClick = { onSelectRecommendTag(tag.id) },
                                label = { Text(tag.title) }
                            )
                        }
                    }
                }
            }

            items(state.recommendSheets) { sheet ->
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { onOpenMusicSheet(sheet) }
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    ArtworkCover(
                        url = sheet.coverUrl,
                        contentDescription = sheet.title,
                        size = 56.dp,
                        cornerRadius = 12.dp
                    )
                    Spacer(modifier = Modifier.width(12.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = sheet.title,
                            style = MaterialTheme.typography.bodyLarge,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        val meta = listOfNotNull(
                            sheet.artist?.takeIf { it.isNotBlank() },
                            sheet.playCount?.let { "$it plays" }
                        ).joinToString(" · ")
                        if (meta.isNotBlank()) {
                            Text(
                                text = meta,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun CollectionTracksDetail(
    title: String,
    tracks: List<FfiTrack>,
    state: WhaleUiState,
    onBack: () -> Unit,
    onPlayTrack: (FfiTrack, List<FfiTrack>) -> Unit,
    onToggleFavorite: (FfiTrack) -> Unit,
    onDownloadTracks: (List<FfiTrack>) -> Unit,
    onAddTrackToPlaylist: (FfiTrack) -> Unit
) {
    Column(modifier = Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 8.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onBack) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
            }
            Text(
                text = title,
                style = MaterialTheme.typography.titleLarge,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
        }

        if (tracks.isNotEmpty()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Button(onClick = { onPlayTrack(tracks.first(), tracks) }) {
                    Icon(Icons.Default.PlayArrow, contentDescription = null)
                    Spacer(modifier = Modifier.width(6.dp))
                    Text("Play All (${tracks.size})")
                }
                OutlinedButton(onClick = { onDownloadTracks(tracks) }) {
                    Icon(Icons.Default.Download, contentDescription = null)
                    Spacer(modifier = Modifier.width(6.dp))
                    Text("Download All")
                }
            }
        }

        LazyColumn(modifier = Modifier.fillMaxSize()) {
            items(tracks, key = { it.uid }) { track ->
                TrackRow(
                    track = track,
                    isPlayingTrack = state.currentTrack?.uid == track.uid,
                    isFavorite = track.uid in state.favoriteUids,
                    onClick = { onPlayTrack(track, tracks) },
                    onToggleFavorite = { onToggleFavorite(track) },
                    onDownload = { onDownloadTracks(listOf(track)) },
                    onAddToPlaylist = { onAddTrackToPlaylist(track) }
                )
            }
        }
    }
}
