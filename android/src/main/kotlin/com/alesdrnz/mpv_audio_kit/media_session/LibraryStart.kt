/*
 * Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
 */
package com.alesdrnz.mpv_audio_kit.media_session

/**
 * What a media browser chose, from the choice until Dart plays it, kept free
 * of Android types so it runs on the plain JVM (see `LibraryStartTest`).
 *
 * Media3 sets the item on the player and then calls play. That play must
 * start the choice and not reach Dart, which would play the old queue. Until
 * the choice plays the session shows it as loading ([shown]): with the app
 * just started that also keeps the service in the foreground, which Android
 * allows only in the moments after the press.
 */
internal class LibraryStart<T : Any> {

    private var chosen: T? = null
    private var starting: T? = null
    private var answered = false
    private var givenUp = false
    private var generation = 0

    /** What the session shows as loading, or `null`. */
    val shown: T? get() = starting

    /** [item] was set on the player. Nothing plays before [onPlay]. */
    fun choose(item: T) {
        chosen = item
    }

    /** Play: what to start and the number to answer with, or `null` when
     *  nothing was chosen. */
    fun onPlay(): Pair<T, Int>? {
        val item = chosen ?: return null
        chosen = null
        starting = item
        answered = false
        givenUp = false
        return item to ++generation
    }

    /** Whether a choice starts: the play and the seek to the beginning that
     *  Media3 sends with it are not for the track Dart has. */
    val swallows: Boolean get() = starting != null

    /** Pause or stop: the choice is given up. */
    fun onPause() {
        val unanswered = starting != null && !answered
        clear()
        givenUp = unanswered
    }

    /** The app answered the start [of]. Whether it plays although it was
     *  given up, so that it must be paused. */
    fun onAnswer(of: Int, did: Boolean, playing: Boolean): Boolean {
        // Another choice took its place, and answers for itself.
        if (of != generation) return false
        if (givenUp) {
            givenUp = false
            return did
        }
        if (starting == null) return false
        if (!did || playing) clear() else answered = true
        return false
    }

    /** Dart published its state. */
    fun onPlayback(playing: Boolean) {
        if (answered && playing) clear()
    }

    /** Dart published another track: what was chosen and never played is old. */
    fun onTrack() {
        chosen = null
    }

    /** The start [of] took too long. Whether it was still shown. */
    fun expire(of: Int): Boolean {
        if (of != generation || starting == null) return false
        clear()
        return true
    }

    fun clear() {
        chosen = null
        starting = null
        answered = false
        givenUp = false
    }
}
