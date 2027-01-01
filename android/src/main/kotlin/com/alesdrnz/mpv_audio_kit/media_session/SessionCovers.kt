/*
 * Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
 */
package com.alesdrnz.mpv_audio_kit.media_session

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import java.io.FileNotFoundException
import java.io.IOException
import java.util.UUID

/**
 * The covers of the session, by address. Android Auto and the cars with
 * Android inside draw the playing item's cover only from one, never from the
 * bytes in the metadata. Exported, since every controller of the session may
 * read it: an address cannot be guessed, and only the session tells it.
 */
internal class SessionCovers : ContentProvider() {
    override fun onCreate() = true

    override fun getType(uri: Uri): String = "image/*"

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val cover = uri.lastPathSegment?.let(held::get)
        if (mode != "r" || cover == null) throw FileNotFoundException()
        return openPipeHelper(uri, "image/*", null, cover) { out, _, _, _, bytes ->
            try {
                ParcelFileDescriptor.AutoCloseOutputStream(out).use { it.write(bytes) }
            } catch (_: IOException) {
                // The reader closed it before the end.
            }
        }
    }

    override fun query(
        uri: Uri, projection: Array<out String>?, selection: String?,
        selectionArgs: Array<out String>?, sortOrder: String?,
    ): Cursor? = null

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?) = 0

    override fun update(
        uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?,
    ) = 0

    companion object {
        private val held = HeldCovers()

        /** Where a controller reads [cover]. */
        fun uri(context: Context, cover: ByteArray): Uri = Uri.Builder()
            .scheme("content")
            .authority("${context.packageName}.mpv_audio_kit.covers")
            .appendPath(held.add(cover))
            .build()
    }
}

/** The last covers by a key each. More than one: a car may still be reading
 *  the cover of the song before. */
internal class HeldCovers(private val most: Int = 3) {
    private val covers = ArrayDeque<Pair<String, ByteArray>>()

    /** The key of [cover], the one it had if it is held already. */
    @Synchronized
    fun add(cover: ByteArray): String {
        covers.find { it.second.contentEquals(cover) }?.let {
            covers.remove(it)
            covers.addLast(it)
            return it.first
        }
        val key = UUID.randomUUID().toString()
        covers.addLast(key to cover)
        if (covers.size > most) covers.removeFirst()
        return key
    }

    @Synchronized
    fun get(key: String): ByteArray? = covers.find { it.first == key }?.second
}
