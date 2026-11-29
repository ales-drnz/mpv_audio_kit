/*
 * Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
 */
package com.alesdrnz.mpv_audio_kit.media_session

import android.media.AudioManager
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/**
 * A playback push that Dart sent before it took the pause of a focus loss
 * still says playing. Taken for a play, it asked for the focus again and
 * took it back from the call or the app that had just taken it (the Wear
 * OS emulator, Devices 46250735553: the kit requested the focus 13 ms
 * after its LOSS_TRANSIENT, and the call got a LOSS). Within
 * [InterruptionLogic.STALE_PUSH_MS] of the pause, a playing push is stale.
 */
class AudioFocusStalePushTest {

    @Test
    fun `a stale playing push after a transient loss asks for no focus`() {
        val r = FocusRig()
        r.push(playing = true)
        r.focus(AudioManager.AUDIOFOCUS_LOSS_TRANSIENT)
        assertEquals(listOf<String?>("pause"), r.takeEmitted())
        r.clock += 15
        r.push(playing = true)
        assertEquals(1, r.port.requests, "the call keeps the focus")
        r.push(playing = false)
        assertTrue(r.c.resumeArmed)
        r.focus(AudioManager.AUDIOFOCUS_GAIN)
        assertEquals(listOf<String?>("play"), r.takeEmitted())
    }

    @Test
    fun `a stale playing push after a permanent loss asks for no focus`() {
        val r = FocusRig()
        r.push(playing = true)
        r.focus(AudioManager.AUDIOFOCUS_LOSS)
        r.clock += 15
        r.push(playing = true)
        assertEquals(1, r.port.requests, "the other app keeps the focus")
    }

    @Test
    fun `a play once Dart took the pause asks again`() {
        val r = FocusRig()
        r.push(playing = true)
        r.focus(AudioManager.AUDIOFOCUS_LOSS)
        r.push(playing = false)
        r.push(playing = true)
        assertEquals(2, r.port.requests, "the user played again")
    }

    @Test
    fun `a playing push long after the pause is a play`() {
        val r = FocusRig()
        r.push(playing = true)
        r.focus(AudioManager.AUDIOFOCUS_LOSS)
        r.clock += InterruptionLogic.STALE_PUSH_MS + 1
        r.push(playing = true)
        assertEquals(2, r.port.requests, "the pause never came: the play wins")
    }
}
