package com.alesdrnz.mpv_audio_kit_test_app

import android.content.ComponentName
import android.content.Context
import android.media.browse.MediaBrowser
import android.media.session.MediaController
import com.alesdrnz.mpv_audio_kit.MpvMediaLibrary
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** A library of one item and the browser of the system that reads it, as a
 *  car does, for android_system_test. Dart plays what the browser chose. */
class TestLibrary(private val context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, MpvMediaLibrary.Source {

    private val channel = MethodChannel(messenger, "mpv_audio_kit_test_app/library")
    private var browser: MediaBrowser? = null

    init {
        channel.setMethodCallHandler(this)
    }

    override fun children(parentId: String, limit: Int, answer: (MpvMediaLibrary.Children) -> Unit) =
        answer(
            MpvMediaLibrary.Children.Items(
                listOf(MpvMediaLibrary.Item(id = "tone", title = "Tone", playable = true)),
            ),
        )

    override fun play(request: MpvMediaLibrary.Request, answer: (MpvMediaLibrary.Play) -> Unit) {
        channel.invokeMethod("play", (request as? MpvMediaLibrary.Request.ById)?.id)
        answer(MpvMediaLibrary.Play.Started)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "browse" -> {
                MpvMediaLibrary.setSource(this)
                browse(result)
            }
            "choose" -> {
                MediaController(context, browser!!.sessionToken)
                    .transportControls.playFromMediaId(call.arguments as String, null)
                result.success(null)
            }
            "close" -> {
                browser?.disconnect()
                browser = null
                MpvMediaLibrary.setSource(null)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** Answers the ids of the first list, once. */
    private fun browse(result: MethodChannel.Result) {
        var answered = false
        fun answer(send: MethodChannel.Result.() -> Unit) {
            if (!answered) result.send()
            answered = true
        }
        val service = ComponentName(
            context,
            "com.alesdrnz.mpv_audio_kit.media_session.MpvMediaSessionService",
        )
        browser = MediaBrowser(
            context,
            service,
            object : MediaBrowser.ConnectionCallback() {
                override fun onConnected() {
                    val own = browser!!
                    own.subscribe(
                        own.root,
                        object : MediaBrowser.SubscriptionCallback() {
                            override fun onChildrenLoaded(
                                parentId: String,
                                children: MutableList<MediaBrowser.MediaItem>,
                            ) = answer { success(children.map { it.mediaId }) }

                            override fun onError(parentId: String) =
                                answer { error("list", "no list of $parentId", null) }
                        },
                    )
                }

                override fun onConnectionFailed() =
                    answer { error("connect", "the service refused the browser", null) }
            },
            null,
        ).also { it.connect() }
    }
}
