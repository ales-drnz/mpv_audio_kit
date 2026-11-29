/*
 * Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
 */
package com.alesdrnz.mpv_audio_kit.media_session

import android.media.AudioManager
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/**
 * keepPlaying after a permanent loss, mixWithOthers, and a change of
 * either while the session runs (issue #32).
 */
class AudioFocusPolicyTest {

    @Test
    fun `keepPlaying asks for the focus again after a permanent loss`() {
        val r = FocusRig(policy = "keepPlaying")
        r.push(playing = true)
        r.focus(AudioManager.AUDIOFOCUS_LOSS)
        assertEquals(emptyList<String?>(), r.takeEmitted(), "keepPlaying never pauses")
        assertEquals(1, r.port.abandons, "the stale request goes")
        r.push(playing = false)
        r.push(playing = true)
        assertEquals(2, r.port.requests, "the next play asks the system again")
    }

    @Test
    fun `mixWithOthers takes no focus and still pauses on an unplug`() {
        val r = FocusRig(mix = true)
        r.push(playing = true)
        assertEquals(0, r.port.requests)
        assertTrue(r.port.noisy)
        r.c.onBecomingNoisy()
        assertEquals(listOf<String?>("pause"), r.takeEmitted())
    }

    @Test
    fun `mixWithOthers turned on mid song gives the focus back at once`() {
        val r = FocusRig()
        r.push(playing = true)
        r.mix = true
        r.c.onConfigChanged()
        assertEquals(1, r.port.abandons)
        assertTrue(r.port.noisy, "the unplug still pauses")
        // A stale callback of the old request changes nothing.
        r.focus(AudioManager.AUDIOFOCUS_LOSS)
        assertEquals(emptyList<String?>(), r.takeEmitted())
    }

    @Test
    fun `mixWithOthers turned off mid song takes the focus at once`() {
        val r = FocusRig(mix = true)
        r.push(playing = true)
        r.mix = false
        r.c.onConfigChanged()
        assertEquals(1, r.port.requests)
    }

    @Test
    fun `mixWithOthers turned off while paused waits for the next play`() {
        val r = FocusRig(mix = true)
        r.push(playing = false)
        r.mix = false
        r.c.onConfigChanged()
        assertEquals(0, r.port.requests)
    }

    @Test
    fun `pauseOnly set during a call drops the armed resume`() {
        val r = FocusRig()
        r.push(playing = true)
        r.focus(AudioManager.AUDIOFOCUS_LOSS_TRANSIENT)
        r.push(playing = false)
        assertTrue(r.c.resumeArmed)
        r.policy = "pauseOnly"
        r.c.onConfigChanged()
        assertFalse(r.c.resumeArmed)
        r.takeEmitted()
        r.focus(AudioManager.AUDIOFOCUS_GAIN)
        assertEquals(emptyList<String?>(), r.takeEmitted())
    }

    @Test
    fun `keepPlaying set during a call drops the armed resume too`() {
        val r = FocusRig()
        r.push(playing = true)
        r.focus(AudioManager.AUDIOFOCUS_LOSS_TRANSIENT)
        r.push(playing = false)
        r.policy = "keepPlaying"
        r.c.onConfigChanged()
        assertFalse(r.c.resumeArmed)
    }

    @Test
    fun `a change to pauseAndResume leaves the focus as it is`() {
        val r = FocusRig(policy = "pauseOnly")
        r.push(playing = true)
        r.policy = "pauseAndResume"
        r.c.onConfigChanged()
        assertEquals(1, r.port.requests)
        assertEquals(0, r.port.abandons)
    }
}
