/*
 * Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
 */
package com.alesdrnz.mpv_audio_kit.media_session

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Handler

/**
 * Owns Android audio-focus and the "becoming noisy" route change for the
 * media session, translating both into transport commands forwarded to
 * Dart (which drives libmpv). This is the Android counterpart to the iOS
 * `AVAudioSession` interruption handling — libmpv's `audiotrack` output
 * does NOT request focus itself, so the plugin is the sole focus owner.
 *
 * The pure policy mapping lives in [InterruptionLogic], and the Android
 * calls in [FocusPort] ([AndroidFocusPort] in the app): this class keeps
 * the state between them and applies the reactions, so a JVM test drives
 * it with a fake port. Focus callbacks are delivered on the main looper
 * and the receiver's `onReceive` runs on the main thread, so [emit]
 * (which itself hops to the platform thread) is always called on main.
 */
internal class AudioFocusController(
    private val port: FocusPort,
    private val policy: () -> String,
    private val emit: (Map<String, Any?>) -> Unit,
    private val onResumeArmedChanged: () -> Unit = {},
    // `MediaSession.mixWithOthers`: no focus at all, so other apps keep
    // playing and no focus change reaches the player.
    private val mixWithOthers: () -> Boolean = { false },
    private val nowMs: () -> Long = { System.nanoTime() / 1_000_000 },
) {
    private var hasFocus = false
    // The session publishes this latch (see [PublishedIntent]), so a change
    // calls [onResumeArmedChanged].
    private var resumeOnFocusGain = false
        set(value) {
            if (field == value) return
            field = value
            onResumeArmedChanged()
        }
    // The play intent, as the last onPlaybackActive or onPlaybackInactive
    // set it: a focus loss arms the resume only when it was true.
    private var playbackActive = false
    // A transient loss (a call) that paused the player, until the gain or
    // a permanent loss. The focus request stays in place through it, so
    // [hasFocus] is still true, but a play then asks for the focus again.
    private var transientLoss = false
    // The count of pauses and stops the app made, as the last playback
    // push gave it, or `null` before the first one (see [onPlayback]).
    private var appPauses: Long? = null
    // When a headphone unplug paused a playing player, until the next
    // focus change: a call right after it resumes as if it had paused the
    // player itself (see [InterruptionLogic.isCallAfterNoisyPause]).
    private var noisyPauseAtMs: Long? = null
    // The armed resume follows a headphone unplug: at the gain it plays
    // only with an external output back (see [FocusPort.hasExternalOutput]).
    private var resumeNeedsExternalOutput = false
    // Between [suspend] and [attach] or [release]: the session is off,
    // the focus is kept for the next player of the app, and no command
    // goes out, since no player would take it.
    private var suspended = false
    // The call ended while [suspended]: the next player resumes at [attach].
    private var resumeAtAttach = false
    // When this controller last sent a pause to a playing player, until
    // Dart's push of the paused player: a push still playing before it is
    // stale (see [onPlayback]). A pause to a paused player gets no push.
    private var pauseSentAtMs: Long? = null
    // keepPlaying went on playing through a permanent loss: the focus is
    // the other app's until the player pauses, and a push while it still
    // plays (a seek, a track) must not take it back.
    private var lostWhilePlaying = false

    /** A transient loss paused the player, and the next gain resumes it. */
    val resumeArmed: Boolean get() = resumeOnFocusGain

    /** A playback push from Dart: [playing] is the play intent, and
     *  [appPauses] counts the pauses and stops the app made, not those of
     *  the session. A new count disarms the resume: during a call Dart is
     *  already paused, so a pause of the app changes nothing else, and a
     *  stop only reads as an inactive player. The pause this controller
     *  emits for a focus loss leaves the count as it is. */
    fun onPlayback(playing: Boolean, appPauses: Long) {
        val seen = this.appPauses
        this.appPauses = appPauses
        if (seen != null && seen != appPauses) disarm()
        if (!playing) {
            pauseSentAtMs = null
            onPlaybackInactive()
            return
        }
        // A push Dart sent before it took the pause of a focus loss: taken
        // for a play, it would ask for the focus again and take it back
        // from the call or the app that has it.
        val sent = pauseSentAtMs
        if (sent != null && nowMs() - sent <= InterruptionLogic.STALE_PUSH_MS) return
        pauseSentAtMs = null
        onPlaybackActive()
    }

    /** Playback became active: take focus and listen for headphone unplug.
     *  Gate on the request result — a FAILED/DELAYED grant pauses instead of
     *  barging over a non-duckable holder (active call / assistant). Under
     *  [mixWithOthers] the player holds no focus: it gives back any it has
     *  and only listens for the unplug, as Media3 does with
     *  `handleAudioFocus` off. */
    private fun onPlaybackActive() {
        playbackActive = true
        noisyPauseAtMs = null
        port.listenNoisy(true)
        if (mixWithOthers()) {
            dropFocus()
            return
        }
        if (lostWhilePlaying) return
        val duringLoss = transientLoss
        val result = requestFocus()
        if (result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED) transientLoss = false
        val r = InterruptionLogic.onFocusRequestResult(result, policy(), duringLoss)
        resumeOnFocusGain = r.resumeOnFocusGain
        resumeNeedsExternalOutput = false
        r.command?.let(::send)
    }

    /** Playback paused (intent off): drop the headphone-unplug receiver — a
     *  paused stream can't be "becoming noisy" — but keep audio focus held so
     *  a quick resume doesn't re-duck other apps. */
    private fun onPlaybackInactive() {
        playbackActive = false
        lostWhilePlaying = false
        port.listenNoisy(false)
    }

    /** A pause from a controller: the end of a call must not restart it
     *  (see [InterruptionLogic.onExternalPause]). */
    fun disarm() {
        resumeOnFocusGain = InterruptionLogic.onExternalPause().resumeOnFocusGain
        resumeNeedsExternalOutput = false
        noisyPauseAtMs = null
        resumeAtAttach = false
    }

    /** The interruption policy or [mixWithOthers] changed while the session
     *  runs: apply it now, not at the next play or pause. A resume armed
     *  under pauseAndResume goes with any other policy, as on the web, and
     *  under [mixWithOthers] the focus goes too. A player that plays takes
     *  the focus once [mixWithOthers] is off again. */
    fun onConfigChanged() {
        if (policy() != PAUSE_AND_RESUME) disarm()
        // Only keepPlaying plays on without the focus.
        if (policy() != KEEP_PLAYING) lostWhilePlaying = false
        if (mixWithOthers()) {
            dropFocus()
        } else if (playbackActive && !hasFocus) {
            onPlaybackActive()
        }
    }

    /** Session disabled / engine detached: drop focus and the receiver. */
    fun release() {
        abandonFocus()
        port.listenNoisy(false)
        resumeOnFocusGain = false
        playbackActive = false
        transientLoss = false
        noisyPauseAtMs = null
        resumeNeedsExternalOutput = false
        suspended = false
        resumeAtAttach = false
        pauseSentAtMs = null
        lostWhilePlaying = false
    }

    /** The session went off, and the app may enable it again on another
     *  player in a moment (a crossfade hands it from one to the next):
     *  keep the focus, the call in progress and its resume, so other apps
     *  do not take the audio in between and the end of the call still
     *  resumes. The session [release]s this controller if no [attach]
     *  comes. */
    fun suspend() {
        port.listenNoisy(false)
        playbackActive = false
        noisyPauseAtMs = null
        suspended = true
    }

    /** The session is on again, on a new player whose first playback push
     *  is [playing] and [appPauses]. Its count of the app's pauses starts
     *  here. A call that ended while [suspended] resumes it now, as the
     *  gain would have. */
    fun attach(playing: Boolean, appPauses: Long) {
        suspended = false
        this.appPauses = null
        onPlayback(playing, appPauses)
        if (resumeAtAttach) {
            resumeAtAttach = false
            if (resumeOnFocusGain) onFocusChange(AudioManager.AUDIOFOCUS_GAIN)
        }
    }

    /** An `OnAudioFocusChangeListener` callback, from [port]. */
    fun onFocusChange(focusChange: Int) {
        if (mixWithOthers()) return
        // A headphone unplug just paused the player for this call: the
        // call interrupted a playing player all the same.
        val afterNoisy =
            InterruptionLogic.isCallAfterNoisyPause(focusChange, noisyPauseAtMs, nowMs())
        if (focusChange != AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK) noisyPauseAtMs = null
        val r = InterruptionLogic.onFocusChange(
            focusChange, policy(), resumeOnFocusGain,
            wasPlaying = playbackActive || afterNoisy,
        )
        transientLoss = InterruptionLogic.transientLossAfter(focusChange, policy(), transientLoss)
        if (afterNoisy && r.resumeOnFocusGain) resumeNeedsExternalOutput = true
        if (focusChange == AudioManager.AUDIOFOCUS_GAIN && suspended && resumeOnFocusGain) {
            // No player takes the play now: the next one does, at attach.
            resumeAtAttach = true
            return
        }
        var command = r.command
        if (command == InterruptionLogic.PLAY && resumeNeedsExternalOutput &&
            !port.hasExternalOutput()
        ) {
            // The headset did not come back: the phone's own speaker must
            // not start playing (the reason a noisy pause never resumes).
            command = null
        }
        resumeOnFocusGain = r.resumeOnFocusGain
        if (!r.resumeOnFocusGain) resumeNeedsExternalOutput = false
        if (r.abandonFocus) {
            abandonFocus()
            // keepPlaying plays on without the focus (InterruptionLogic).
            if (r.command == null && playbackActive) lostWhilePlaying = true
        }
        command?.let(::send)
    }

    /** `ACTION_AUDIO_BECOMING_NOISY`, from [port]. During a call whose
     *  resume is armed the unplug keeps it, bound to an external output
     *  at the gain; otherwise it disarms, and a call right after it may
     *  arm it again (see [onFocusChange]). */
    fun onBecomingNoisy() {
        val r = InterruptionLogic.onBecomingNoisy()
        if (transientLoss && resumeOnFocusGain) {
            resumeNeedsExternalOutput = true
        } else {
            resumeOnFocusGain = r.resumeOnFocusGain
            resumeNeedsExternalOutput = false
            noisyPauseAtMs = if (playbackActive) nowMs() else null
        }
        r.command?.let(::send)
    }

    private fun send(command: String) {
        if (suspended) return
        when (command) {
            InterruptionLogic.PAUSE -> if (playbackActive) pauseSentAtMs = nowMs()
            InterruptionLogic.PLAY -> pauseSentAtMs = null
        }
        emit(mapOf("type" to command))
    }

    /** Requests focus and returns the raw `AUDIOFOCUS_REQUEST_*` result so the
     *  caller can gate playback (GRANTED / FAILED / DELAYED). */
    private fun requestFocus(): Int {
        if (!InterruptionLogic.needsFocusRequest(hasFocus, transientLoss)) {
            return AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        }
        val result = port.requestFocus()
        hasFocus = result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        return result
    }

    /** [mixWithOthers]: give back the focus and forget the call and its
     *  resume, which only a focus holder hears the end of. */
    private fun dropFocus() {
        if (hasFocus) abandonFocus()
        transientLoss = false
        resumeOnFocusGain = false
        resumeNeedsExternalOutput = false
    }

    private fun abandonFocus() {
        port.abandonFocus()
        hasFocus = false
    }

    private companion object {
        const val PAUSE_AND_RESUME = "pauseAndResume"
        const val KEEP_PLAYING = "keepPlaying"
    }
}

/** The Android calls of [AudioFocusController]. */
internal interface FocusPort {
    /** Requests the focus, and returns the `AUDIOFOCUS_REQUEST_*` result. */
    fun requestFocus(): Int

    fun abandonFocus()

    /** Registers the becoming noisy receiver, or unregisters it. */
    fun listenNoisy(on: Boolean)

    /** Whether an external output is connected now (see
     *  [InterruptionLogic.isExternalOutput]). */
    fun hasExternalOutput(): Boolean
}

/** [FocusPort] on the [AudioManager] of [context]. Its callbacks go to
 *  [target], set once the controller exists, on [mainHandler]'s looper. */
internal class AndroidFocusPort(
    private val context: Context,
    private val mainHandler: Handler,
) : FocusPort {
    lateinit var target: AudioFocusController

    private val audioManager =
        context.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    private var focusRequest: AudioFocusRequest? = null
    private var noisyRegistered = false

    private val focusListener =
        AudioManager.OnAudioFocusChangeListener { change -> target.onFocusChange(change) }

    private val noisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != AudioManager.ACTION_AUDIO_BECOMING_NOISY) return
            target.onBecomingNoisy()
        }
    }

    override fun requestFocus(): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                .build()
            val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(attrs)
                .setOnAudioFocusChangeListener(focusListener, mainHandler)
                // Let the system auto-duck for transient duck requests (nav
                // prompts) instead of pausing — matches iOS, which doesn't
                // pause for duck-type events. No CAN_DUCK callback arrives.
                .setWillPauseWhenDucked(false)
                // Accept a deferred grant: if focus is busy now (a call), the
                // system grants it later via AUDIOFOCUS_GAIN → resume then.
                .setAcceptsDelayedFocusGain(true)
                .build()
            focusRequest = req
            audioManager.requestAudioFocus(req)
        } else {
            @Suppress("DEPRECATION")
            audioManager.requestAudioFocus(
                focusListener,
                AudioManager.STREAM_MUSIC,
                AudioManager.AUDIOFOCUS_GAIN,
            )
        }

    override fun abandonFocus() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            focusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
            focusRequest = null
        } else {
            @Suppress("DEPRECATION")
            audioManager.abandonAudioFocus(focusListener)
        }
    }

    // The connected outputs, not the route of media: the route reads SCO
    // or the speaker for a moment as a call ends, while a paired headset
    // stays connected through the call (AudioDeviceBroker only suspends
    // A2DP for SCO).
    override fun hasExternalOutput(): Boolean =
        audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            .any { InterruptionLogic.isExternalOutput(it.type) }

    override fun listenNoisy(on: Boolean) {
        if (on == noisyRegistered) return
        if (on) {
            val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
            // ACTION_AUDIO_BECOMING_NOISY is a protected system broadcast →
            // RECEIVER_NOT_EXPORTED on API 33+ (required there; harmless intent).
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.registerReceiver(noisyReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                context.registerReceiver(noisyReceiver, filter)
            }
        } else {
            try {
                context.unregisterReceiver(noisyReceiver)
            } catch (_: IllegalArgumentException) {
                // Not registered (defensive) — ignore.
            }
        }
        noisyRegistered = on
    }
}
