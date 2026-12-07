package com.whalemusic.android.ui.screens

import android.graphics.Bitmap
import android.graphics.Color
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CleaningServices
import androidx.compose.material.icons.filled.FolderOpen
import androidx.compose.material.icons.filled.QrCode2
import androidx.compose.material.icons.filled.Save
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material.icons.filled.UploadFile
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import com.whalemusic.android.ui.WhaleUiState
import uniffi.whale_ffi_uniffi.FfiAppSettings
import uniffi.whale_ffi_uniffi.FfiAudioQuality
import uniffi.whale_ffi_uniffi.FfiFallbackPolicy

/**
 * Settings screen managing playback quality & fallback policies, download templates/SAF dir,
 * streaming cache, floating desktop lyrics, LAN P2P Sync (QR + 6-digit PIN), and `.whalebkp` backup.
 */
@Composable
fun SettingsScreen(
    state: WhaleUiState,
    onSaveSettings: (FfiAppSettings) -> Unit,
    onPickDownloadDir: () -> Unit,
    onClearStreamCache: () -> Unit,
    onToggleFloatingLyrics: (Boolean) -> Unit,
    onStartLanSyncHost: () -> Unit,
    onStopLanSyncHost: () -> Unit,
    onSyncWithLanPeer: (String) -> Unit,
    onExportBackup: (String?) -> Unit,
    onImportBackup: (String?) -> Unit
) {
    var settingsDraft by remember(state.appSettings) { mutableStateOf(state.appSettings) }
    var peerPayload by remember { mutableStateOf("") }
    var showBackupPassphraseDialog by remember { mutableStateOf<Boolean?>(null) } // true=export, false=import

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        item {
            Text("Settings", style = MaterialTheme.typography.headlineSmall)
            Text(
                text = "Core v${state.engineVersion} · " +
                    if (state.engineReady) "Engine Ready" else (state.engineInitError ?: "Offline Shell"),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }

        // Playback & Fallback
        item {
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text("Playback & Smart Fallback", style = MaterialTheme.typography.titleMedium)

                    Text("Preferred Streaming Quality", style = MaterialTheme.typography.labelMedium)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        FfiAudioQuality.entries.forEach { q ->
                            FilterChip(
                                selected = settingsDraft.preferredQuality == q,
                                onClick = {
                                    settingsDraft = settingsDraft.copy(preferredQuality = q)
                                    onSaveSettings(settingsDraft)
                                },
                                label = { Text(q.name) }
                            )
                        }
                    }

                    Text("Fallback Policy", style = MaterialTheme.typography.labelMedium)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        FfiFallbackPolicy.entries.forEach { policy ->
                            FilterChip(
                                selected = settingsDraft.fallbackPolicy == policy,
                                onClick = {
                                    settingsDraft = settingsDraft.copy(fallbackPolicy = policy)
                                    onSaveSettings(settingsDraft)
                                },
                                label = {
                                    Text(
                                        if (policy == FfiFallbackPolicy.SAME_SOURCE_QUALITY_FIRST) {
                                            "Same Source First"
                                        } else {
                                            "Lossless Over Original"
                                        }
                                    )
                                }
                            )
                        }
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text("Prefer Local Playback", style = MaterialTheme.typography.bodyMedium)
                        Switch(
                            checked = settingsDraft.preferLocalPlayback,
                            onCheckedChange = {
                                settingsDraft = settingsDraft.copy(preferLocalPlayback = it)
                                onSaveSettings(settingsDraft)
                            }
                        )
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text("Floating Desktop Lyrics", style = MaterialTheme.typography.bodyMedium)
                        Switch(
                            checked = state.floatingLyricsEnabled,
                            onCheckedChange = onToggleFloatingLyrics
                        )
                    }
                }
            }
        }

        // Downloads & Cache
        item {
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text("Downloads & Cache", style = MaterialTheme.typography.titleMedium)

                    Text("Download Quality", style = MaterialTheme.typography.labelMedium)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        FfiAudioQuality.entries.forEach { q ->
                            FilterChip(
                                selected = settingsDraft.downloadQuality == q,
                                onClick = {
                                    settingsDraft = settingsDraft.copy(downloadQuality = q)
                                    onSaveSettings(settingsDraft)
                                },
                                label = { Text(q.name) }
                            )
                        }
                    }

                    OutlinedTextField(
                        value = settingsDraft.filenameTemplate,
                        onValueChange = { settingsDraft = settingsDraft.copy(filenameTemplate = it) },
                        label = { Text("Filename Template") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text("Download Directory", style = MaterialTheme.typography.labelMedium)
                            Text(
                                text = settingsDraft.downloadDir.ifBlank { "App default downloads folder" },
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                        OutlinedButton(onClick = onPickDownloadDir) {
                            Icon(Icons.Default.FolderOpen, contentDescription = null)
                            Spacer(modifier = Modifier.width(6.dp))
                            Text("Choose")
                        }
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text("Write sibling .lrc file", style = MaterialTheme.typography.bodyMedium)
                        Switch(
                            checked = settingsDraft.writeSiblingLrc,
                            onCheckedChange = {
                                settingsDraft = settingsDraft.copy(writeSiblingLrc = it)
                                onSaveSettings(settingsDraft)
                            }
                        )
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = "Stream Cache: ${formatBytes(state.streamCacheBytes)}",
                            style = MaterialTheme.typography.bodyMedium
                        )
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            OutlinedButton(onClick = onClearStreamCache) {
                                Icon(Icons.Default.CleaningServices, contentDescription = null)
                                Spacer(modifier = Modifier.width(4.dp))
                                Text("Clear")
                            }
                            Button(onClick = { onSaveSettings(settingsDraft) }) {
                                Text("Save")
                            }
                        }
                    }
                }
            }
        }

        // LAN P2P Sync
        item {
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Default.QrCode2, contentDescription = null)
                        Spacer(modifier = Modifier.width(6.dp))
                        Text("LAN P2P Sync (Encrypted)", style = MaterialTheme.typography.titleMedium)
                    }

                    val hostInfo = state.lanSyncHostInfo
                    if (hostInfo == null) {
                        Button(onClick = onStartLanSyncHost) {
                            Icon(Icons.Default.Sync, contentDescription = null)
                            Spacer(modifier = Modifier.width(6.dp))
                            Text("Start LAN Sync Host")
                        }
                    } else {
                        val qrBitmap = remember(hostInfo.qrPayload) {
                            generateQrBitmap(hostInfo.qrPayload, 440)
                        }
                        qrBitmap?.let { bmp ->
                            Image(
                                bitmap = bmp.asImageBitmap(),
                                contentDescription = "LAN Sync QR Code",
                                modifier = Modifier
                                    .size(180.dp)
                                    .align(Alignment.CenterHorizontally)
                            )
                        }
                        Text(
                            text = "PIN: ${hostInfo.pairingPin}  ·  ${hostInfo.hostIp}:${hostInfo.port}",
                            style = MaterialTheme.typography.titleMedium,
                            fontFamily = FontFamily.Monospace,
                            modifier = Modifier.align(Alignment.CenterHorizontally)
                        )
                        OutlinedButton(onClick = onStopLanSyncHost) {
                            Text("Stop LAN Sync Host")
                        }
                    }

                    OutlinedTextField(
                        value = peerPayload,
                        onValueChange = { peerPayload = it },
                        label = { Text("Paste Peer Pairing Payload / QR JSON") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                    Button(
                        enabled = peerPayload.isNotBlank(),
                        onClick = { onSyncWithLanPeer(peerPayload) }
                    ) {
                        Text("Sync With Peer")
                    }
                }
            }
        }

        // .whalebkp Backup
        item {
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Text("Offline Backup (.whalebkp)", style = MaterialTheme.typography.titleMedium)
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Button(onClick = { showBackupPassphraseDialog = true }) {
                            Icon(Icons.Default.Save, contentDescription = null)
                            Spacer(modifier = Modifier.width(6.dp))
                            Text("Export")
                        }
                        OutlinedButton(onClick = { showBackupPassphraseDialog = false }) {
                            Icon(Icons.Default.UploadFile, contentDescription = null)
                            Spacer(modifier = Modifier.width(6.dp))
                            Text("Import")
                        }
                    }
                    state.backupSummary?.let { summary ->
                        Text(
                            text = "Last backup: ${summary.pluginsCount} plugins, ${summary.playlistsCount} playlists, ${summary.favoritesCount} favorites" +
                                if (summary.encrypted) " (Encrypted)" else "",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
            }
        }
    }

    showBackupPassphraseDialog?.let { isExport ->
        var passphrase by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { showBackupPassphraseDialog = null },
            title = { Text(if (isExport) "Export .whalebkp Backup" else "Import .whalebkp Backup") },
            text = {
                OutlinedTextField(
                    value = passphrase,
                    onValueChange = { passphrase = it },
                    label = { Text("Passphrase (optional)") },
                    visualTransformation = PasswordVisualTransformation(),
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        val pass = passphrase.takeIf { it.isNotBlank() }
                        showBackupPassphraseDialog = null
                        if (isExport) onExportBackup(pass) else onImportBackup(pass)
                    }
                ) {
                    Text(if (isExport) "Choose Save Location" else "Choose Backup File")
                }
            },
            dismissButton = {
                TextButton(onClick = { showBackupPassphraseDialog = null }) {
                    Text("Cancel")
                }
            }
        )
    }
}

/**
 * Generates an Android [Bitmap] QR code from [payload] using ZXing core.
 */
fun generateQrBitmap(payload: String, sizePx: Int = 400): Bitmap? {
    return try {
        val bitMatrix = QRCodeWriter().encode(payload, BarcodeFormat.QR_CODE, sizePx, sizePx)
        val bitmap = Bitmap.createBitmap(sizePx, sizePx, Bitmap.Config.ARGB_8888)
        for (x in 0 until sizePx) {
            for (y in 0 until sizePx) {
                bitmap.setPixel(x, y, if (bitMatrix[x, y]) Color.BLACK else Color.WHITE)
            }
        }
        bitmap
    } catch (_: Throwable) {
        null
    }
}
