package com.alesdrnz.mpv_audio_kit_test_app

import android.app.Application
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import com.alesdrnz.mpv_audio_kit.MpvMediaLibrary
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** The app as a client can find it before its lists: playing without them
 *  ("session"), then with them ("on") and without again ("off"). */
class CarSwitch : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext as CarApp
        MpvMediaLibrary.setSource(app.takeIf { intent.action == "on" })
        if (intent.action != "session") return
        val later = goAsync()
        app.ask("play", "before") { later.finish() }
    }
}

/** The test app with lists for a car, as doc/car.md says: the source starts
 *  the engine when there is none, and asks Dart (lib/car_entry.dart). */
class CarApp : Application(), MpvMediaLibrary.Source {
    private var ready = false
    private val waiting = mutableListOf<() -> Unit>()
    private val cover by lazy {
        val file = File(cacheDir, "cover.png")
        resources.openRawResource(R.mipmap.ic_launcher).use { file.writeBytes(it.readBytes()) }
        Uri.parse("content://com.alesdrnz.mpv_audio_kit_test_app.files$file")
    }
    private val dart by lazy {
        val engine = FlutterEngine(this)
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "mpv_audio_kit_test_app/car")
        // Dart listens: what was asked while it started goes now.
        channel.setMethodCallHandler { _, result ->
            ready = true
            waiting.forEach { it() }
            waiting.clear()
            result.success(null)
        }
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        channel
    }

    override fun onCreate() {
        super.onCreate()
        MpvMediaLibrary.setSource(this)
    }

    override fun onClient(packageName: String) =
        grantUriPermission(packageName, cover, Intent.FLAG_GRANT_READ_URI_PERMISSION)

    override fun children(parentId: String, limit: Int, answer: (MpvMediaLibrary.Children) -> Unit) =
        ask("children", parentId) { rows ->
            answer(
                MpvMediaLibrary.Children.Items(
                    (rows as List<*>).map { row ->
                        val id = row as String
                        val opens = id.endsWith("/")
                        MpvMediaLibrary.Item(
                            id = id,
                            title = id,
                            artwork = cover,
                            browsable = opens,
                            playable = !opens,
                        )
                    },
                ),
            )
        }

    override fun play(request: MpvMediaLibrary.Request, answer: (MpvMediaLibrary.Play) -> Unit) {
        val asked = when (request) {
            is MpvMediaLibrary.Request.ById -> request.id
            is MpvMediaLibrary.Request.Search -> "${request.query}, ${request.artist}"
            MpvMediaLibrary.Request.Resume -> "anything"
        }
        ask("play", asked) { why ->
            answer(
                if (why == null) MpvMediaLibrary.Play.Started
                else MpvMediaLibrary.Play.Failed(why as String),
            )
        }
    }

    fun ask(method: String, argument: String, answer: (Any?) -> Unit) {
        val channel = dart
        val send = {
            channel.invokeMethod(method, argument, object : MethodChannel.Result {
                override fun success(result: Any?) = answer(result)
                override fun error(code: String, message: String?, details: Any?) =
                    throw IllegalStateException("$method $argument: $message")
                override fun notImplemented() = error("none", "not implemented", null)
            })
        }
        if (ready) send() else waiting += send
    }
}
