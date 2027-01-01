package com.alesdrnz.mpv_audio_kit_test_app

import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity

/** Shows the second engine of MainActivity, which outlives it: the system
 *  can make this activity again while the Dart of the engine goes on. */
class SecondActivity : FlutterActivity() {
    override fun getCachedEngineId() = ENGINE

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        current = this
    }

    override fun onPostResume() {
        super.onPostResume()
        onShown?.invoke()
        onShown = null
    }

    override fun onDestroy() {
        super.onDestroy()
        if (!isFinishing) return
        onGone?.invoke()
        onGone = null
    }

    companion object {
        const val ENGINE = "second"

        var current: SecondActivity? = null

        /** Told once, when an activity of this class is on the screen. */
        var onShown: (() -> Unit)? = null

        /** Told once, when the last one is destroyed, not made again. */
        var onGone: (() -> Unit)? = null
    }
}
