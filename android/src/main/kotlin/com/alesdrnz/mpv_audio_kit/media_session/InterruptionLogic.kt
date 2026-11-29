/*
 * Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
 */
package com.alesdrnz.mpv_audio_kit.media_session

import android.media.AudioDeviceInfo
import android.media.AudioManager

/**
 * Pure decision logic for OS audio interruptions, mapping an Android audio
 * focus change (or a "becoming noisy" route change) + the consumer's
 * [interruptionPolicy] into a transport reaction. Kept free of any Android
 * instance APIs (it reads only compile-time `AUDIOFOCUS_*` int constants)
 * so it is unit-testable on the plain JVM — see `InterruptionLogicTest`.
 *
 * Mirrors the Apple `AVAudioSession` behaviour in `MediaSessionPlugin.swift`:
 * - `pauseAndResume`: pause on loss; resume only after a *transient* loss
 *   that interrupted playback.
 * - `pauseOnly`: pause on loss; never auto-resume.
 * - `keepPlaying`: never auto-pause on focus loss (the system still auto-ducks).
 * - `mixWithOthers` (a flag of the session, not a policy): no focus at all,
 *   so no focus change reaches the player (see [AudioFocusController]).
 * A headphone unplug ("becoming noisy") always pauses, even under
 * `keepPlaying` (Apple HIG: don't blast the speaker), and never arms
 * auto-resume — re-plugging must not restart.
 */
internal object InterruptionLogic {

    const val PLAY = "play"
    const val PAUSE = "pause"
    const val STOP = "stop"

    private const val KEEP_PLAYING = "keepPlaying"
    private const val PAUSE_AND_RESUME = "pauseAndResume"

    /**
     * @param command the transport command to forward to Dart, or `null` for none.
     * @param resumeOnFocusGain the new "re-arm auto-resume" latch value.
     * @param abandonFocus whether to drop the OS focus request (permanent loss).
     */
    data class Reaction(
        val command: String?,
        val resumeOnFocusGain: Boolean,
        val abandonFocus: Boolean,
    )

    /** Reaction to an `OnAudioFocusChangeListener` callback. [resumeArmed]
     *  is the current latch (set when we auto-paused for a transient loss).
     *  [wasPlaying] is the play intent when the focus changed: a paused
     *  player keeps its focus, and the end of a call must not start what
     *  the user had paused (Apple checks `wasPlayingBeforeInterruption`). */
    fun onFocusChange(
        focusChange: Int,
        policy: String,
        resumeArmed: Boolean,
        wasPlaying: Boolean,
    ): Reaction =
        when (focusChange) {
            AudioManager.AUDIOFOCUS_LOSS ->
                if (policy == KEEP_PLAYING) {
                    // Keep playing, but the system has already taken the
                    // request off its focus stack: forget it, so the next
                    // play asks again. A play on a request the player
                    // believes it still holds never reaches the system, and
                    // Android 12.0 keeps a faded player muted until the app
                    // asks for the focus again.
                    Reaction(command = null, resumeOnFocusGain = false, abandonFocus = true)
                } else {
                    // Permanent: another media app took over. Pause, drop focus,
                    // do not auto-resume.
                    Reaction(command = PAUSE, resumeOnFocusGain = false, abandonFocus = true)
                }

            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT ->
                if (policy == KEEP_PLAYING) {
                    Reaction(command = null, resumeOnFocusGain = false, abandonFocus = false)
                } else {
                    // Transient (call, alarm). Pause (harmless when already
                    // paused); arm auto-resume only for pauseAndResume and only
                    // if something was playing. A latch already armed stays:
                    // the pause we caused makes the player inactive before a
                    // second transient loss arrives.
                    Reaction(
                        command = PAUSE,
                        resumeOnFocusGain =
                            policy == PAUSE_AND_RESUME && (wasPlaying || resumeArmed),
                        abandonFocus = false,
                    )
                }

            AudioManager.AUDIOFOCUS_GAIN ->
                if (resumeArmed) {
                    Reaction(command = PLAY, resumeOnFocusGain = false, abandonFocus = false)
                } else {
                    Reaction(command = null, resumeOnFocusGain = false, abandonFocus = false)
                }

            // AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK and any unknown code: keep
            // playing (the system auto-ducks when willPauseWhenDucked=false),
            // preserve the existing latch.
            else -> Reaction(command = null, resumeOnFocusGain = resumeArmed, abandonFocus = false)
        }

    /**
     * Reaction to the result of an audio-focus *request* made when playback
     * starts. Without this the engine barges over a non-duckable holder (active call / assistant).
     *
     * - GRANTED: proceed (already playing).
     * - FAILED: pause — another app holds focus we can't duck under.
     * - DELAYED (only when `setAcceptsDelayedFocusGain(true)`): pause now and
     *   arm auto-resume so the eventual `AUDIOFOCUS_GAIN` resumes, for
     *   pauseAndResume only (parity with transient-loss handling).
     *
     * `keepPlaying` never pauses — the policy opts out of focus gating.
     *
     * [duringTransientLoss]: the request was made during a call (see
     * [transientLossAfter]). Anything short of a grant then waits for the
     * gain that ends the call, as a deferred grant does; before API 26 the
     * request fails instead of being deferred.
     */
    fun onFocusRequestResult(
        result: Int,
        policy: String,
        duringTransientLoss: Boolean = false,
    ): Reaction {
        if (policy == KEEP_PLAYING) {
            return Reaction(command = null, resumeOnFocusGain = false, abandonFocus = false)
        }
        val waits = duringTransientLoss && result != AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        return when (if (waits) AudioManager.AUDIOFOCUS_REQUEST_DELAYED else result) {
            AudioManager.AUDIOFOCUS_REQUEST_GRANTED ->
                Reaction(command = null, resumeOnFocusGain = false, abandonFocus = false)

            AudioManager.AUDIOFOCUS_REQUEST_DELAYED ->
                Reaction(
                    command = PAUSE,
                    resumeOnFocusGain = policy == PAUSE_AND_RESUME,
                    abandonFocus = false,
                )

            else ->  // AUDIOFOCUS_REQUEST_FAILED
                Reaction(command = PAUSE, resumeOnFocusGain = false, abandonFocus = false)
        }
    }

    /** Reaction to `ACTION_AUDIO_BECOMING_NOISY` (headphones unplugged / BT
     *  disconnect). Always pauses, even under keepPlaying (Apple HIG: don't
     *  blast the speaker); never arms auto-resume — re-plugging must not restart. */
    fun onBecomingNoisy(): Reaction =
        Reaction(command = PAUSE, resumeOnFocusGain = false, abandonFocus = false)

    /** Reaction to a pause from a controller (the car, a headset, a Media3
     *  controller), which the session forwards to Dart. During a call the
     *  player is already paused, so the latch is the only place the user's
     *  choice can go: the end of the call must not restart it. ExoPlayer
     *  does the same by clearing `playWhenReady`. */
    fun onExternalPause(): Reaction =
        Reaction(command = null, resumeOnFocusGain = false, abandonFocus = false)

    /** Whether a command from a controller is the user's own end of
     *  playback, which disarms the resume of a call (see
     *  [onExternalPause]): a pause or a stop. */
    fun disarmsResume(command: String): Boolean = command == PAUSE || command == STOP

    /** Whether a call (a transient loss that paused the player) is in
     *  progress after [focusChange], from the [current] state. A transient
     *  loss keeps the focus request, so the player still holds the focus
     *  then, but a play must ask again instead of trusting it. */
    fun transientLossAfter(focusChange: Int, policy: String, current: Boolean): Boolean =
        when (focusChange) {
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> policy != KEEP_PLAYING
            AudioManager.AUDIOFOCUS_GAIN, AudioManager.AUDIOFOCUS_LOSS -> false
            else -> current
        }

    /** Whether a play must request the focus: always without it, and
     *  during a call even with it (see [transientLossAfter]). */
    fun needsFocusRequest(hasFocus: Boolean, transientLoss: Boolean): Boolean =
        !hasFocus || transientLoss

    /** How long after a pause this controller sent a playing push of Dart
     *  is one Dart sent before it took that pause. Dart answers in a few
     *  milliseconds; a push still playing well past this is a play. */
    const val STALE_PUSH_MS = 1_000L

    /** How long after a pause for a headphone unplug a transient loss still
     *  counts as the call that caused it. A Bluetooth stack can take the
     *  headset off media when a call comes in: Android then sends
     *  `ACTION_AUDIO_BECOMING_NOISY`, and during a call it does so even
     *  when the headset was not playing music (`AudioDeviceInventory`).
     *  The noisy pause lands before the loss of the call, which then sees
     *  a paused player. */
    const val NOISY_CALL_WINDOW_MS = 2_000L

    /** Whether a transient loss at [nowMs] follows the noisy pause of a
     *  playing player at [noisyPauseAtMs] closely enough to be the call
     *  behind it (see [NOISY_CALL_WINDOW_MS]). */
    fun isCallAfterNoisyPause(focusChange: Int, noisyPauseAtMs: Long?, nowMs: Long): Boolean =
        focusChange == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT &&
            noisyPauseAtMs != null &&
            nowMs - noisyPauseAtMs in 0..NOISY_CALL_WINDOW_MS

    /** The outputs whose removal makes Android send
     *  `ACTION_AUDIO_BECOMING_NOISY` (`AudioDeviceInventory`): a headset,
     *  a speaker or a line the user plugged in or paired. A resume after a
     *  noisy pause needs one of them back, or the music would come out of
     *  the phone. The constants are compile time ints, so a type newer
     *  than the device only never matches. */
    private val EXTERNAL_OUTPUTS = setOf(
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
        AudioDeviceInfo.TYPE_WIRED_HEADSET,
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
        AudioDeviceInfo.TYPE_USB_DEVICE,
        AudioDeviceInfo.TYPE_USB_ACCESSORY,
        AudioDeviceInfo.TYPE_USB_HEADSET,
        AudioDeviceInfo.TYPE_LINE_ANALOG,
        AudioDeviceInfo.TYPE_LINE_DIGITAL,
        AudioDeviceInfo.TYPE_AUX_LINE,
        AudioDeviceInfo.TYPE_HDMI,
        AudioDeviceInfo.TYPE_HEARING_AID,
        AudioDeviceInfo.TYPE_BLE_HEADSET,
        AudioDeviceInfo.TYPE_BLE_SPEAKER,
        AudioDeviceInfo.TYPE_BLE_BROADCAST,
    )

    /** Whether an output of `AudioDeviceInfo` type [type] is external (see
     *  [EXTERNAL_OUTPUTS]). The built-in speaker, the earpiece and the
     *  call only Bluetooth SCO are not. */
    fun isExternalOutput(type: Int): Boolean = type in EXTERNAL_OUTPUTS
}
