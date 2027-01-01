package com.alesdrnz.mpv_audio_kit_test_car

import android.app.Activity
import android.app.Instrumentation
import android.content.ComponentName
import android.graphics.BitmapFactory
import android.media.AudioManager
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.service.notification.NotificationListenerService
import android.support.v4.media.MediaBrowserCompat
import android.support.v4.media.MediaMetadataCompat
import android.support.v4.media.session.MediaControllerCompat
import android.support.v4.media.session.PlaybackStateCompat
import android.util.Log
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

private const val APP = "com.alesdrnz.mpv_audio_kit_test_app"
private const val REFUSED = "Not in your country"

/** Who may read the notifications may browse, as a car may: the script
 *  allows this one between the first case and the others. */
class Listener : NotificationListenerService()

/** An app of its own that browses the test app as a car does, with the
 *  compat classes: before Android 9 Media3 gives the system's own browser no
 *  list. `am instrument` runs one case and waits for it, and the script kills
 *  the test app before each (run_car of scripts/ci/android_emulator.sh). */
class Car : Instrumentation() {
    private lateinit var case: String
    private val audio by lazy { context.getSystemService(AudioManager::class.java) }

    override fun onCreate(arguments: Bundle) {
        super.onCreate(arguments)
        case = arguments.getString("case")!!
        start()
    }

    override fun onStart() {
        val wrong = runCatching {
            // The music of the case before, whose app was killed a moment ago.
            until("silence") { !audio.isMusicActive }
            when (case) {
                "stranger" -> stranger()
                "choose" -> choose()
                "resume" -> resume()
                else -> error("no case $case")
            }
        }.exceptionOrNull()
        val said = Bundle()
        said.putString(REPORT_KEY_STREAMRESULT, "$case: ${wrong?.let(Log::getStackTraceString) ?: "ok"}\n")
        finish(if (wrong == null) Activity.RESULT_OK else Activity.RESULT_CANCELED, said)
    }

    private fun stranger() {
        check(connect() == null) { "an app nobody trusts reads the lists" }
        val cover = Uri.parse("content://$APP.files/data/user/0/$APP/cache/cover.png")
        check(runCatching { open(cover) }.exceptionOrNull() is SecurityException) { "it reads a cover" }
    }

    private fun choose() {
        val browser = connect()!!
        val albums = children(browser, browser.root).single()
        check(albums.isBrowsable && !albums.isPlayable) { "$albums" }
        val songs = children(browser, albums.mediaId!!)
        check(songs.map { it.mediaId } == listOf("tone", "gone") && songs.all { it.isPlayable }) { "$songs" }
        open(songs[0].description.iconUri!!)

        val controller = MediaControllerCompat(context, browser.sessionToken)
        val play = controller.transportControls
        play.playFromMediaId("gone", null)
        until("the error") {
            controller.playbackState?.run { state == PlaybackStateCompat.STATE_ERROR && errorMessage == REFUSED }
        }
        play.playFromMediaId("tone", null)
        plays(controller, "tone")
        // The cover of what plays, at an address of the kit.
        until("the cover") { controller.metadata?.getString(MediaMetadataCompat.METADATA_KEY_ALBUM_ART_URI) }
            .let { open(Uri.parse(it)) }

        // While it plays the message passes, and the music goes on.
        val heard = CountDownLatch(1)
        controller.registerCallback(object : MediaControllerCompat.Callback() {
            override fun onPlaybackStateChanged(state: PlaybackStateCompat?) {
                if (state?.errorMessage == REFUSED) heard.countDown()
            }
        }, Handler(Looper.getMainLooper()))
        play.playFromMediaId("gone", null)
        check(heard.await(20, TimeUnit.SECONDS)) { "no message while it plays" }
        plays(controller, "tone")

        play.playFromSearch("blue", Bundle().apply { putString(MediaStore.EXTRA_MEDIA_ARTIST, "Miles") })
        plays(controller, "blue, Miles")
    }

    private fun resume() {
        val controller = MediaControllerCompat(context, connect()!!.sessionToken)
        controller.transportControls.play()
        plays(controller, "anything")
    }

    /** The session says it plays what was asked, and the system hears it. */
    private fun plays(controller: MediaControllerCompat, asked: String) {
        until("$asked plays") {
            controller.metadata?.getString(MediaMetadataCompat.METADATA_KEY_TITLE) == asked &&
                controller.playbackState?.state == PlaybackStateCompat.STATE_PLAYING && audio.isMusicActive
        }
    }

    /** The browser, or `null` when the service refused it. */
    private fun connect(): MediaBrowserCompat? {
        val answered = CountDownLatch(1)
        lateinit var browser: MediaBrowserCompat
        runOnMainSync {
            browser = MediaBrowserCompat(
                context,
                ComponentName(APP, "com.alesdrnz.mpv_audio_kit.media_session.MpvMediaSessionService"),
                object : MediaBrowserCompat.ConnectionCallback() {
                    override fun onConnected() = answered.countDown()
                    override fun onConnectionFailed() = answered.countDown()
                },
                null,
            )
            browser.connect()
        }
        check(answered.await(30, TimeUnit.SECONDS)) { "the service does not answer" }
        return browser.takeIf { it.isConnected }
    }

    private fun children(browser: MediaBrowserCompat, id: String): List<MediaBrowserCompat.MediaItem> {
        val answered = CountDownLatch(1)
        var items: List<MediaBrowserCompat.MediaItem>? = null
        browser.subscribe(id, object : MediaBrowserCompat.SubscriptionCallback() {
            override fun onChildrenLoaded(parentId: String, children: MutableList<MediaBrowserCompat.MediaItem>) {
                items = children
                answered.countDown()
            }

            override fun onError(parentId: String) = answered.countDown()
        })
        answered.await(40, TimeUnit.SECONDS)
        return checkNotNull(items) { "no list of $id" }
    }

    /** Reads a cover to its picture. */
    private fun open(cover: Uri) {
        checkNotNull(context.contentResolver.openInputStream(cover).use(BitmapFactory::decodeStream)) { "$cover" }
    }

    private fun <T : Any> until(what: String, get: () -> T?): T {
        repeat(300) {
            get()?.takeIf { it != false }?.let { return it }
            Thread.sleep(100)
        }
        error("$what: not in 30 s")
    }
}
