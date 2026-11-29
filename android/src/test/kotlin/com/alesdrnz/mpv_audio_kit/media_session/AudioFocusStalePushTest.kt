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

    @Test
    fun `a pause to a paused player leaves the play of the resume alone`() {
        // A call, then the headset drops during it: the pause goes to a
        // paused player, and Dart pushes nothing for it.
        val r = FocusRig()
        r.push(playing = true)
        r.focus(AudioManager.AUDIOFOCUS_LOSS_TRANSIENT)
        r.push(playing = false)
        r.c.onBecomingNoisy()
        r.clock += 10
        r.focus(AudioManager.AUDIOFOCUS_GAIN)
        assertEquals(listOf<String?>("pause", "pause", "play"), r.takeEmitted())
        r.clock += 10
        r.push(playing = true)
        assertTrue(r.port.noisy, "the resumed player listens for the next unplug")
    }

    @Test
    fun `keepPlaying through a permanent loss takes no focus on a push while it plays`() {
        val r = FocusRig(policy = "keepPlaying")
        r.push(playing = true)
        r.focus(AudioManager.AUDIOFOCUS_LOSS)
        r.clock += InterruptionLogic.STALE_PUSH_MS + 1
        r.push(playing = true) // a seek or a track change
        assertEquals(1, r.port.requests, "the other app keeps the focus")
        r.push(playing = false)
        r.push(playing = true)
        assertEquals(2, r.port.requests, "the play after a pause asks again")
    }
}
