package com.alesdrnz.mpv_audio_kit_test_app

import android.content.ComponentName
import android.content.Context
import android.support.v4.media.MediaBrowserCompat
import android.support.v4.media.session.MediaControllerCompat
import com.alesdrnz.mpv_audio_kit.MpvMediaLibrary
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** A library of one item and the browser that reads it, as a car does, for
 *  android_system_test. Dart plays what the browser chose. The compat one:
 *  before Android 9 the service cannot tell who the system's own browser is
 *  when it asks for a list, and Media3 gives it none. */
class TestLibrary(private val context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, MpvMediaLibrary.Source {

    private val channel = MethodChannel(messenger, "mpv_audio_kit_test_app/library")
    private var browser: MediaBrowserCompat? = null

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
                MediaControllerCompat(context, browser!!.sessionToken)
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
        browser = MediaBrowserCompat(
            context,
            service,
            object : MediaBrowserCompat.ConnectionCallback() {
                override fun onConnected() {
                    val own = browser!!
                    own.subscribe(
                        own.root,
                        object : MediaBrowserCompat.SubscriptionCallback() {
                            override fun onChildrenLoaded(
                                parentId: String,
                                children: MutableList<MediaBrowserCompat.MediaItem>,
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
