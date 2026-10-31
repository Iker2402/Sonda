package com.iker.sonda

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import java.io.File
import java.io.FileOutputStream

/// Finds audio and video files in the public Downloads folder through
/// MediaStore (works on Android 10+ without broad storage access) and copies
/// one of them into the app's own folder so it can be imported.
object DownloadsScanner {
    private val audioExt = setOf("mp3", "m4a", "aac", "flac", "wav", "ogg", "opus", "wma", "alac")
    private val videoExt = setOf("mp4", "m4v", "mov", "mkv", "webm")

    data class Entry(val uri: String, val name: String, val size: Long, val addedAt: Long)

    fun scan(context: Context): List<Map<String, Any>> {
        val out = ArrayList<Map<String, Any>>()
        val resolver = context.contentResolver
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            // Downloads collection: everything the user downloaded, any type.
            query(resolver, MediaStore.Downloads.EXTERNAL_CONTENT_URI, null, out)
        } else {
            val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            val files = dir.listFiles() ?: return out
            for (f in files) {
                if (!f.isFile) continue
                val ext = f.extension.lowercase()
                if (ext !in audioExt && ext !in videoExt) continue
                out.add(mapOf(
                    "uri" to Uri.fromFile(f).toString(),
                    "name" to f.name,
                    "size" to f.length(),
                    "addedAt" to f.lastModified(),
                ))
            }
        }
        return out
    }

    private fun query(resolver: ContentResolver, collection: Uri, selection: String?, out: ArrayList<Map<String, Any>>) {
        val projection = arrayOf(
            MediaStore.MediaColumns._ID,
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.SIZE,
            MediaStore.MediaColumns.DATE_ADDED,
            MediaStore.MediaColumns.MIME_TYPE,
        )
        resolver.query(collection, projection, selection, null, "${MediaStore.MediaColumns.DATE_ADDED} DESC")?.use { c ->
            val idCol = c.getColumnIndexOrThrow(MediaStore.MediaColumns._ID)
            val nameCol = c.getColumnIndexOrThrow(MediaStore.MediaColumns.DISPLAY_NAME)
            val sizeCol = c.getColumnIndexOrThrow(MediaStore.MediaColumns.SIZE)
            val dateCol = c.getColumnIndexOrThrow(MediaStore.MediaColumns.DATE_ADDED)
            val mimeCol = c.getColumnIndexOrThrow(MediaStore.MediaColumns.MIME_TYPE)
            while (c.moveToNext()) {
                val name = c.getString(nameCol) ?: continue
                val ext = name.substringAfterLast('.', "").lowercase()
                val mime = c.getString(mimeCol) ?: ""
                val isMedia = ext in audioExt || ext in videoExt ||
                    mime.startsWith("audio/") || mime.startsWith("video/")
                if (!isMedia) continue
                val uri = Uri.withAppendedPath(collection, c.getLong(idCol).toString())
                out.add(mapOf(
                    "uri" to uri.toString(),
                    "name" to name,
                    "size" to c.getLong(sizeCol),
                    "addedAt" to c.getLong(dateCol) * 1000L,
                ))
            }
        }
    }

    /// Copies the content behind [uri] to [destPath]. Returns bytes written.
    fun copy(context: Context, uri: String, destPath: String): Long {
        val dest = File(destPath)
        dest.parentFile?.mkdirs()
        context.contentResolver.openInputStream(Uri.parse(uri)).use { input ->
            requireNotNull(input) { "No se pudo abrir el archivo" }
            FileOutputStream(dest).use { output -> return input.copyTo(output) }
        }
    }
}
