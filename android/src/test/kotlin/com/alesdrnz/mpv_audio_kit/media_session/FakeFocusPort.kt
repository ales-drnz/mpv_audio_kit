/*
 * Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
 */
package com.alesdrnz.mpv_audio_kit.media_session

import android.media.AudioManager

/** The AudioManager of the focus tests: it grants what [grant] says, and
 *  counts the requests and the abandons. */
internal class FakeFocusPort : FocusPort {
    var grant = AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    var requests = 0
    var abandons = 0
    var noisy = false
    var externalOutput = true

    override fun requestFocus(): Int {
        requests++
        return grant
    }

    override fun abandonFocus() {
        abandons++
    }

    override fun listenNoisy(on: Boolean) {
        noisy = on
    }

    override fun hasExternalOutput() = externalOutput
}

/** A controller on [port], whose commands land in [emitted], with the
 *  clock at [clock] and the session's settings as the lambdas read them. */
internal class FocusRig(
    var policy: String = "pauseAndResume",
    var mix: Boolean = false,
) {
    val port = FakeFocusPort()
    val emitted = mutableListOf<String?>()
    var clock = 10_000L
    val c = AudioFocusController(
        port = port,
        policy = { policy },
        emit = { emitted.add(it["type"] as String?) },
        mixWithOthers = { mix },
        nowMs = { clock },
    )

    /** Dart's push for the play intent [playing], with the count [pauses]. */
    fun push(playing: Boolean, pauses: Long = 0) = c.onPlayback(playing, pauses)

    fun focus(change: Int) = c.onFocusChange(change)

    fun takeEmitted(): List<String?> = emitted.toList().also { emitted.clear() }
}
