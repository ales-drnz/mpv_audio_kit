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
 * The session handed from one player to the next (issue #32): a crossfade
 * turns it off on player A and on for player B a moment later. The
 * session suspends the focus controller at the disable and attaches it at
 * the enable, so the focus stays, and so do a call and its resume.
 * `MediaSessionManager` itself, which calls them, needs a Looper.
 */
class AudioFocusHandoverTest {

    private val loss = AudioManager.AUDIOFOCUS_LOSS_TRANSIENT
    private val gain = AudioManager.AUDIOFOCUS_GAIN

    @Test
    fun `the focus stays through the handover`() {
        val r = FocusRig()
        r.push(playing = true, pauses = 4)
        r.c.suspend()
        assertFalse(r.port.noisy, "no player: no receiver")
        r.c.attach(playing = true, appPauses = 0)
        assertEquals(1, r.port.requests, "B plays on the focus A had")
        assertEquals(0, r.port.abandons)
        assertTrue(r.port.noisy)
    }

    @Test
    fun `B's own count of pauses starts at the attach`() {
        val r = FocusRig()
        r.push(playing = true, pauses = 7)
        r.focus(loss)
        r.push(playing = false, pauses = 7)
        r.c.suspend()
        // B paused, its count at zero: not a pause of the app.
        r.c.attach(playing = false, appPauses = 0)
        assertTrue(r.c.resumeArmed)
        r.takeEmitted()
        r.focus(gain)
        assertEquals(listOf<String?>("play"), r.takeEmitted(), "the call A had resumes B")
    }

    @Test
    fun `a call that ends during the handover resumes B at the attach`() {
        val r = FocusRig()
        r.push(playing = true)
        r.focus(loss)
        r.push(playing = false)
        r.c.suspend()
        r.takeEmitted()
        r.focus(gain)
        assertEquals(emptyList<String?>(), r.takeEmitted(), "no player to take it yet")
        r.c.attach(playing = false, appPauses = 0)
        assertEquals(listOf<String?>("play"), r.takeEmitted())
    }

    @Test
    fun `a call during the handover reaches nobody, and B waits for its end`() {
        val r = FocusRig()
        r.push(playing = true)
        r.c.suspend()
        r.focus(loss)
        assertEquals(emptyList<String?>(), r.takeEmitted())
        // B plays during the call: the request is refused, B waits.
        r.port.grant = AudioManager.AUDIOFOCUS_REQUEST_FAILED
        r.c.attach(playing = true, appPauses = 0)
        assertEquals(listOf<String?>("pause"), r.takeEmitted())
        assertTrue(r.c.resumeArmed)
        r.port.grant = AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        r.push(playing = false)
        r.focus(gain)
        assertEquals(listOf<String?>("play"), r.takeEmitted())
    }

    @Test
    fun `a release instead of an attach gives the focus back`() {
        val r = FocusRig()
        r.push(playing = true)
        r.focus(loss)
        r.push(playing = false)
        r.c.suspend()
        r.c.release()
        assertEquals(1, r.port.abandons)
        assertFalse(r.c.resumeArmed)
        r.focus(gain)
        assertEquals(listOf<String?>("pause"), r.takeEmitted(), "only the pause of the call")
    }

    @Test
    fun `a next player with pauseOnly gets no resume of the call`() {
        val r = FocusRig()
        r.push(playing = true)
        r.focus(loss)
        r.push(playing = false)
        r.c.suspend()
        // The session of B, as enable applies it before the attach.
        r.policy = "pauseOnly"
        r.c.onConfigChanged()
        r.c.attach(playing = false, appPauses = 0)
        r.takeEmitted()
        r.focus(gain)
        assertEquals(emptyList<String?>(), r.takeEmitted())
    }
}
