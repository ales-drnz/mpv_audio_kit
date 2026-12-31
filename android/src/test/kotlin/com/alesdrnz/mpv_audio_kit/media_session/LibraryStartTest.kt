/*
 * Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
 */
package com.alesdrnz.mpv_audio_kit.media_session

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/**
 * Unit tests for a choice in the library, from the car's press until Dart
 * plays it.
 */
class LibraryStartTest {

    private val start = LibraryStart<String>()

    private fun begin(item: String): Int {
        start.choose(item)
        val (began, number) = start.onPlay()!!
        assertEquals(item, began)
        return number
    }

    @Test
    fun `an item set without a play starts nothing`() {
        start.choose("album")
        assertNull(start.shown)
        assertFalse(start.swallows)
    }

    @Test
    fun `a play with nothing chosen is the player's`() {
        assertNull(start.onPlay())
    }

    @Test
    fun `the track of Dart replaces what was only set`() {
        start.choose("album")
        start.onTrack()
        assertNull(start.onPlay())
    }

    @Test
    fun `a choice is shown until Dart plays it`() {
        val number = begin("album")
        assertEquals("album", start.shown)
        // Dart publishes its old queue, paused, while the album loads.
        start.onPlayback(playing = false)
        assertFalse(start.onAnswer(number, did = true, playing = false))
        assertEquals("album", start.shown)
        start.onPlayback(playing = true)
        assertNull(start.shown)
    }

    @Test
    fun `the play of the old track does not end the start`() {
        val number = begin("album")
        start.onPlayback(playing = true)
        assertTrue(start.swallows)
        start.onAnswer(number, did = true, playing = true)
        assertFalse(start.swallows)
    }

    @Test
    fun `a choice that cannot play is no longer shown`() {
        val number = begin("album")
        assertFalse(start.onAnswer(number, did = false, playing = false))
        assertNull(start.shown)
    }

    @Test
    fun `a pause meanwhile pauses it once it plays`() {
        val number = begin("album")
        start.onPause()
        assertNull(start.shown)
        assertTrue(start.onAnswer(number, did = true, playing = false))
    }

    @Test
    fun `a pause after the answer is the player's own`() {
        val number = begin("album")
        start.onAnswer(number, did = true, playing = false)
        start.onPause()
        assertNull(start.shown)
        assertFalse(start.onAnswer(number, did = true, playing = false))
    }

    @Test
    fun `a second choice does not hear the answer of the first`() {
        val first = begin("album")
        val second = begin("mix")
        start.onAnswer(first, did = false, playing = false)
        assertEquals("mix", start.shown)
        start.onAnswer(second, did = false, playing = false)
        assertNull(start.shown)
    }

    @Test
    fun `a start that takes too long is given up, and its music is not paused`() {
        val number = begin("album")
        assertTrue(start.expire(number))
        assertNull(start.shown)
        assertFalse(start.onAnswer(number, did = true, playing = false))
        assertFalse(start.expire(number))
    }
}
