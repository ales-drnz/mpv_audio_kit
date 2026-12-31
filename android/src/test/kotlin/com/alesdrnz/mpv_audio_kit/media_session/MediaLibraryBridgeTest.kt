/*
 * Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
 */
package com.alesdrnz.mpv_audio_kit.media_session

import com.alesdrnz.mpv_audio_kit.MpvMediaLibrary.Request
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Test

/** Unit tests for what the library reads of a browser's requests. */
class MediaLibraryBridgeTest {

    private val songs = List(10) { "song $it" }

    @Test
    fun `a car asks for the whole list at once`() {
        assertEquals(songs, MediaLibraryBridge.pageOf(songs, 0, Int.MAX_VALUE))
    }

    @Test
    fun `a browser reads by pages`() {
        assertEquals(songs.subList(4, 8), MediaLibraryBridge.pageOf(songs, 1, 4))
        assertEquals(songs.subList(8, 10), MediaLibraryBridge.pageOf(songs, 2, 4))
        assertEquals(emptyList<String>(), MediaLibraryBridge.pageOf(songs, 3, 4))
    }

    @Test
    fun `a page past any number is empty`() {
        assertEquals(
            emptyList<String>(),
            MediaLibraryBridge.pageOf(songs, Int.MAX_VALUE, Int.MAX_VALUE),
        )
    }

    @Test
    fun `what was said keeps the words the system understood`() {
        val extras = mapOf(
            "android.intent.extra.artist" to "Artist",
            "android.intent.extra.album" to " ",
            "android.intent.extra.playlist" to "Mornings",
        )
        assertEquals(
            Request.Search("play artist", artist = "Artist", playlist = "Mornings"),
            MediaLibraryBridge.searchOf(" play artist ", extras::get),
        )
    }

    @Test
    fun `play some music is any music`() {
        assertEquals(Request.Resume, MediaLibraryBridge.searchOf("") { null })
    }
}
