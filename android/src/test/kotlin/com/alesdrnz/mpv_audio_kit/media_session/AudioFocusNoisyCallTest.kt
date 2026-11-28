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
 * A call on a Bluetooth headset (issue #32). The stack can take the
 * headset off media as the call comes in: Android sends the becoming noisy
 * broadcast first, the player pauses, and the transient loss of the call
 * then finds a paused player. It resumes all the same once the call ends,
 * but only with an external output connected again.
 */
class AudioFocusNoisyCallTest {

    private val loss = AudioManager.AUDIOFOCUS_LOSS_TRANSIENT
    private val gain = AudioManager.AUDIOFOCUS_GAIN

    /** Playing, the noisy pause and Dart's paused push, then the call
     *  [afterMs] later. */
    private fun noisyThenCall(r: FocusRig, afterMs: Long = 300) {
        r.push(playing = true)
        r.c.onBecomingNoisy()
        r.push(playing = false)
        r.clock += afterMs
        r.focus(loss)
    }

    @Test
    fun `the end of a call that came right after the noisy pause resumes`() {
        val r = FocusRig()
        noisyThenCall(r)
        assertTrue(r.c.resumeArmed)
        r.takeEmitted()
        r.focus(gain)
        assertEquals(listOf<String?>("play"), r.takeEmitted())
    }

    @Test
    fun `without an external output at the end of the call it stays paused`() {
        val r = FocusRig()
        noisyThenCall(r)
        r.takeEmitted()
        r.port.externalOutput = false
        r.focus(gain)
        assertEquals(emptyList<String?>(), r.takeEmitted(), "no music from the phone's speaker")
        assertFalse(r.c.resumeArmed)
    }

    @Test
    fun `a call long after the unplug does not resume`() {
        val r = FocusRig()
        noisyThenCall(r, afterMs = InterruptionLogic.NOISY_CALL_WINDOW_MS + 1)
        assertFalse(r.c.resumeArmed)
        r.takeEmitted()
        r.focus(gain)
        assertEquals(emptyList<String?>(), r.takeEmitted())
    }

    @Test
    fun `an unplug while paused arms nothing`() {
        val r = FocusRig()
        r.push(playing = true)
        r.push(playing = false)
        r.c.onBecomingNoisy()
        r.focus(loss)
        assertFalse(r.c.resumeArmed)
    }

    @Test
    fun `a pause from a controller during the call disarms it`() {
        val r = FocusRig()
        noisyThenCall(r)
        r.c.disarm()
        r.takeEmitted()
        r.focus(gain)
        assertEquals(emptyList<String?>(), r.takeEmitted())
    }

    @Test
    fun `a pause of the app during the call disarms it`() {
        val r = FocusRig()
        noisyThenCall(r)
        r.push(playing = false, pauses = 1)
        r.takeEmitted()
        r.focus(gain)
        assertEquals(emptyList<String?>(), r.takeEmitted())
    }

    @Test
    fun `a play between the unplug and the call is a new start`() {
        val r = FocusRig()
        r.push(playing = true)
        r.c.onBecomingNoisy()
        r.push(playing = false)
        // The user plays on the speaker, and pauses again.
        r.push(playing = true)
        r.push(playing = false, pauses = 1)
        r.focus(loss)
        assertFalse(r.c.resumeArmed, "the call found a player the user paused")
    }

    @Test
    fun `pauseOnly pauses for the call and never resumes`() {
        val r = FocusRig(policy = "pauseOnly")
        noisyThenCall(r)
        assertFalse(r.c.resumeArmed)
    }

    @Test
    fun `an unplug during the call keeps its resume, bound to an external output`() {
        val r = FocusRig()
        r.push(playing = true)
        r.focus(loss)
        // The broadcast lands before Dart's paused push takes the receiver off.
        r.c.onBecomingNoisy()
        r.push(playing = false)
        assertTrue(r.c.resumeArmed)
        r.takeEmitted()
        r.port.externalOutput = false
        r.focus(gain)
        assertEquals(emptyList<String?>(), r.takeEmitted())
    }

    @Test
    fun `a call with no unplug resumes whatever the output`() {
        val r = FocusRig()
        r.port.externalOutput = false
        r.push(playing = true)
        r.focus(loss)
        r.push(playing = false)
        r.takeEmitted()
        r.focus(gain)
        assertEquals(listOf<String?>("play"), r.takeEmitted(), "the speaker played before the call")
    }
}
