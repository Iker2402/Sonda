package com.iker.sonda

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import java.io.File
import java.io.FileNotFoundException

/**
 * Lets Android Auto (another app) show the covers of Sonda's menus:
 * content://com.iker.sonda.portadas/<cover file>. Only the cover pictures,
 * read-only; nothing else of the app can be reached through it.
 */
class SondaArtProvider : ContentProvider() {
    override fun onCreate(): Boolean = true

    private fun coverFile(uri: Uri): File {
        val name = uri.lastPathSegment ?: throw FileNotFoundException()
        if (name.contains('/') || name.contains("..") || name.startsWith(".")) {
            throw FileNotFoundException()
        }
        val dir = File(context!!.filesDir, "Biblioteca/portadas")
        val file = File(dir, name)
        if (file.parentFile?.canonicalPath != dir.canonicalPath || !file.isFile) {
            throw FileNotFoundException()
        }
        return file
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw SecurityException("solo lectura")
        return ParcelFileDescriptor.open(coverFile(uri), ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun getType(uri: Uri): String = "image/jpeg"

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? = null

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = 0
}
