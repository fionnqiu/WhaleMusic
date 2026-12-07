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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Tab
import androidx.compose.material3.TabRow
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.whalemusic.android.ui.WhaleUiState
import com.whalemusic.android.ui.components.ArtworkCover
import com.whalemusic.android.ui.components.TrackRow
import uniffi.whale_ffi_uniffi.FfiMusicSheet
import uniffi.whale_ffi_uniffi.FfiSearchType
import uniffi.whale_ffi_uniffi.FfiTrack

/**
 * Multi-source Search screen supporting Music, Artist, Album, and Sheet queries,
 * either aggregated across all enabled plugins or scoped to a single plugin.
 */
@Composable
fun SearchScreen(
    state: WhaleUiState,
    onQueryChange: (String) -> Unit,
    onSearch: () -> Unit,
    onSelectSearchType: (FfiSearchType) -> Unit,
    onSelectPlugin: (String?) -> Unit,
    onPlayTrack: (FfiTrack, List<FfiTrack>) -> Unit,
    onToggleFavorite: (FfiTrack) -> Unit,
    onDownloadTrack: (FfiTrack) -> Unit,
    onAddTrackToPlaylist: (FfiTrack) -> Unit,
    onOpenSheetInDiscover: (FfiMusicSheet) -> Unit
) {
    val enabledPlugins = state.plugins.filter { it.enabled }

    Column(modifier = Modifier.fillMaxSize()) {
        OutlinedTextField(
            value = state.searchQuery,
            onValueChange = onQueryChange,
            placeholder = { Text("Search tracks, artists, albums, sheets") },
            leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
            trailingIcon = {
                if (state.searchQuery.isNotEmpty()) {
                    IconButton(onClick = { onQueryChange("") }) {
                        Icon(Icons.Default.Close, contentDescription = "Clear")
                    }
                }
            },
            singleLine = true,
            shape = RoundedCornerShape(16.dp),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { onSearch() }),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 10.dp)
        )

        if (enabledPlugins.isNotEmpty()) {
            LazyRow(
                contentPadding = PaddingValues(horizontal = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                item {
                    FilterChip(
                        selected = state.selectedSearchPluginId == null,
                        onClick = { onSelectPlugin(null) },
                        label = { Text("All Sources") }
                    )
                }
                items(enabledPlugins, key = { it.id }) { plugin ->
                    FilterChip(
                        selected = state.selectedSearchPluginId == plugin.id,
                        onClick = { onSelectPlugin(plugin.id) },
                        label = { Text(plugin.name) }
                    )
                }
            }
        }

        val searchTypes = FfiSearchType.entries
        TabRow(selectedTabIndex = searchTypes.indexOf(state.searchType)) {
            searchTypes.forEach { type ->
                Tab(
                    selected = state.searchType == type,
                    onClick = { onSelectSearchType(type) },
                    text = { Text(type.name.lowercase().replaceFirstChar { it.uppercase() }) }
                )
            }
        }

        if (state.isSearching) {
            LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
        }

        val result = state.searchResult
        if (result == null) {
            Box(
                modifier = Modifier.fillMaxSize(),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    text = "Enter keywords and press Search",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            return
        }

        LazyColumn(modifier = Modifier.fillMaxSize()) {
            when (state.searchType) {
                FfiSearchType.MUSIC -> {
                    if (result.tracks.isEmpty()) {
                        item { EmptySearchMessage() }
                    } else {
                        items(result.tracks, key = { it.uid }) { track ->
                            TrackRow(
                                track = track,
                                isPlayingTrack = state.currentTrack?.uid == track.uid,
                                isFavorite = track.uid in state.favoriteUids,
                                onClick = { onPlayTrack(track, result.tracks) },
                                onToggleFavorite = { onToggleFavorite(track) },
                                onDownload = { onDownloadTrack(track) },
                                onAddToPlaylist = { onAddTrackToPlaylist(track) }
                            )
                        }
                    }
                }

                FfiSearchType.ARTIST -> {
                    if (result.artists.isEmpty()) {
                        item { EmptySearchMessage() }
                    } else {
                        items(result.artists) { artist ->
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 16.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                ArtworkCover(
                                    url = artist.avatarUrl,
                                    contentDescription = artist.name,
                                    size = 48.dp,
                                    cornerRadius = 24.dp
                                )
                                Spacer(modifier = Modifier.width(12.dp))
                                Column {
                                    Text(artist.name, style = MaterialTheme.typography.bodyLarge)
                                    Text(
                                        text = "${artist.pluginId}${artist.worksNum?.let { " · $it works" }.orEmpty()}",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                            }
                        }
                    }
                }

                FfiSearchType.ALBUM -> {
                    if (result.albums.isEmpty()) {
                        item { EmptySearchMessage() }
                    } else {
                        items(result.albums) { album ->
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 16.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                ArtworkCover(
                                    url = album.artworkUrl,
                                    contentDescription = album.title,
                                    size = 48.dp
                                )
                                Spacer(modifier = Modifier.width(12.dp))
                                Column {
                                    Text(
                                        album.title,
                                        style = MaterialTheme.typography.bodyLarge,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                    Text(
                                        text = listOfNotNull(album.artist, album.date, album.pluginId)
                                            .joinToString(" · "),
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                            }
                        }
                    }
                }

                FfiSearchType.SHEET -> {
                    if (result.sheets.isEmpty()) {
                        item { EmptySearchMessage() }
                    } else {
                        items(result.sheets) { sheet ->
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clickable { onOpenSheetInDiscover(sheet) }
                                    .padding(horizontal = 16.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                ArtworkCover(
                                    url = sheet.coverUrl,
                                    contentDescription = sheet.title,
                                    size = 48.dp
                                )
                                Spacer(modifier = Modifier.width(12.dp))
                                Column {
                                    Text(
                                        sheet.title,
                                        style = MaterialTheme.typography.bodyLarge,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                    Text(
                                        text = listOfNotNull(sheet.artist, sheet.pluginId)
                                            .joinToString(" · "),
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
    }
}

@Composable
private fun EmptySearchMessage() {
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .padding(32.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = "No results found",
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
    }
}
