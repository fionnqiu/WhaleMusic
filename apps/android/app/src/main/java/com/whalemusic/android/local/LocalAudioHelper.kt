package com.whalemusic.android.local

import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import java.io.File

/**
 * Lightweight descriptor returned by Android MediaStore audio scans.
 */
data class MediaStoreAudioEntry(
    val id: Long,
    val contentUri: Uri,
    val title: String,
    val artist: String,
    val album: String?,
    val durationMs: Long,
    val filePath: String?
)

/**
 * Helper encapsulating Android MediaStore audio queries and Storage Access Framework (SAF)
 * `OpenDocumentTree` directory permission persistence and path resolution.
 */
object LocalAudioHelper {

    /**
     * Queries Android [MediaStore.Audio.Media.EXTERNAL_CONTENT_URI] for local music tracks.
     * Callers must hold `READ_MEDIA_AUDIO` (API 33+) or `READ_EXTERNAL_STORAGE` (API <= 32).
     */
    fun queryMediaStoreAudio(context: Context): List<MediaStoreAudioEntry> {
        val entries = mutableListOf<MediaStoreAudioEntry>()
        val collection = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI

        @Suppress("DEPRECATION")
        val projection = arrayOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.TITLE,
            MediaStore.Audio.Media.ARTIST,
            MediaStore.Audio.Media.ALBUM,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.DATA
        )
        val selection = "${MediaStore.Audio.Media.IS_MUSIC} != 0"
        val sortOrder = "${MediaStore.Audio.Media.TITLE} ASC"

        context.contentResolver.query(collection, projection, selection, null, sortOrder)?.use { cursor ->
            val idCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
            val titleCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.TITLE)
            val artistCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ARTIST)
            val albumCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM)
            val durationCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
            @Suppress("DEPRECATION")
            val dataCol = cursor.getColumnIndex(MediaStore.Audio.Media.DATA)

            while (cursor.moveToNext()) {
                val id = cursor.getLong(idCol)
                val contentUri = ContentUris.withAppendedId(collection, id)
                val title = cursor.getString(titleCol).orEmpty().ifBlank { "Unknown Track" }
                val artist = cursor.getString(artistCol).orEmpty().ifBlank { "Unknown Artist" }
                val album = cursor.getString(albumCol)
                val duration = cursor.getLong(durationCol)
                val path = if (dataCol >= 0) cursor.getString(dataCol) else null
                entries.add(
                    MediaStoreAudioEntry(
                        id = id,
                        contentUri = contentUri,
                        title = title,
                        artist = artist,
                        album = album,
                        durationMs = duration,
                        filePath = path
                    )
                )
            }
        }
        return entries
    }

    /**
     * Persists read/write SAF permissions on a user-selected `OpenDocumentTree` URI
     * and resolves a best-effort filesystem directory path for Rust `whale-core` scanners
     * and download writers when the tree resides on primary shared storage.
     */
    fun persistTreePermissionAndResolvePath(context: Context, treeUri: Uri): String? {
        val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        try {
            context.contentResolver.takePersistableUriPermission(treeUri, flags)
        } catch (_: SecurityException) {
            try {
                context.contentResolver.takePersistableUriPermission(
                    treeUri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION
                )
            } catch (_: SecurityException) {
                // Non-persistable URI provider; continue best-effort resolution
            }
        }
        return resolveTreeUriToFilesystemPath(treeUri)
    }

    /**
     * Converts standard ExternalStorageProvider SAF tree URIs (e.g. `primary:Music/Whale`)
     * into real filesystem paths so `whale-core` can read/write audio tags via `lofty`.
     */
    fun resolveTreeUriToFilesystemPath(treeUri: Uri): String? {
        if (!DocumentsContract.isTreeUri(treeUri)) return null
        val docId = DocumentsContract.getTreeDocumentId(treeUri) ?: return null
        val parts = docId.split(":", limit = 2)
        val volume = parts.getOrNull(0) ?: return null
        val relativePath = parts.getOrNull(1).orEmpty()

        return if (volume.equals("primary", ignoreCase = true)) {
            val base = Environment.getExternalStorageDirectory().absolutePath
            if (relativePath.isBlank()) base else File(base, relativePath).absolutePath
        } else {
            val candidate = File("/storage/$volume", relativePath)
            if (candidate.exists()) candidate.absolutePath else null
        }
    }
}
