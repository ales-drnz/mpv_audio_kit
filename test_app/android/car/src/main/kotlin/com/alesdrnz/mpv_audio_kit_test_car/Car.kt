package com.alesdrnz.mpv_audio_kit_test_car

import android.app.Activity
import android.app.Instrumentation
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSessionManager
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
import androidx.media3.common.Player
import androidx.media3.session.LibraryResult
import androidx.media3.session.MediaBrowser
import androidx.media3.session.SessionToken
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

private const val APP = "com.alesdrnz.mpv_audio_kit_test_app"
private const val SERVICE = "com.alesdrnz.mpv_audio_kit.media_session.MpvMediaSessionService"
private const val COVER = "content://$APP.files/data/user/0/$APP/cache/cover.png"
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
                "early-stranger" -> early(trusted = false)
                "choose" -> choose()
                "resume" -> resume()
                "early" -> early(trusted = true)
                "follow" -> follow()
                else -> error("no case $case")
            }
        }.exceptionOrNull()
        val said = Bundle()
        said.putString(REPORT_KEY_STREAMRESULT, "$case: ${wrong?.let(Log::getStackTraceString) ?: "ok"}\n")
        finish(if (wrong == null) Activity.RESULT_OK else Activity.RESULT_CANCELED, said)
    }

    private fun stranger() {
        check(connect() == null) { "an app nobody trusts reads the lists" }
        check(!coverOpens()) { "it reads a cover" }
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

    /** Connected while the app plays and has no lists, which then come and
     *  go. Media3's own browser connects then, and says what it may do. */
    private fun early(trusted: Boolean) {
        switch("session")
        val browser = onMain {
            MediaBrowser.Builder(context, SessionToken(context, ComponentName(APP, SERVICE))).buildAsync()
        }.get(30, TimeUnit.SECONDS)
        // Whether it chooses, and whether it reads.
        fun may() = onMain { browser.isCommandAvailable(Player.COMMAND_SET_MEDIA_ITEM) } to
            (onMain { browser.getLibraryRoot(null) }.get(30, TimeUnit.SECONDS).resultCode ==
                LibraryResult.RESULT_SUCCESS)
        check(may() == (false to false)) { "before the lists: ${may()}" }
        if (!trusted) {
            switch("on")
            Thread.sleep(1000)
            check(may() == (false to false) && !coverOpens()) { "a stranger, with the lists: ${may()}" }
            return
        }
        // A controller of the system beside it, which a car has.
        val controller = context.getSystemService(MediaSessionManager::class.java)
            .getActiveSessions(ComponentName(context, Listener::class.java))
            .first { it.packageName == APP }
        fun title() = controller.metadata?.getString(MediaMetadata.METADATA_KEY_TITLE)
        fun chooses(id: String): Boolean {
            controller.transportControls.playFromMediaId(id, null)
            return runCatching { until(id, 2) { title() == id } }.isSuccess
        }
        check(!chooses("tone")) { "it chooses before the lists" }
        switch("on")
        until("the lists", 5) { may() == (true to true) }
        check(coverOpens()) { "no grant for the cover" }
        check(chooses("tone")) { "it does not choose, with the lists" }
        switch("off")
        until("no lists", 5) { may() == (false to false) }
        check(!chooses("late")) { "it chooses after the lists" }
    }

    /** A car that stays connected, with two lists open, as they go and come
     *  back: it asks for nothing on its own. */
    private fun follow() {
        val browser = connect()!!
        val shown = ConcurrentHashMap<String, List<String?>>()
        val lists = mapOf(browser.root to listOf("albums/"), "albums/" to listOf("tone", "gone"))
        onMain {
            for (id in lists.keys) {
                browser.subscribe(id, object : MediaBrowserCompat.SubscriptionCallback() {
                    override fun onChildrenLoaded(
                        parentId: String,
                        children: MutableList<MediaBrowserCompat.MediaItem>,
                    ) { shown[parentId] = children.map { it.mediaId } }

                    override fun onError(parentId: String) { shown[parentId] = emptyList() }
                })
            }
        }
        until("the lists") { shown == lists }
        switch("off")
        until("no lists on the screen", 5) { shown.size == 2 && shown.values.all { it.isEmpty() } }
        switch("on")
        until("the lists again", 5) { shown == lists }
    }

    /** See CarSwitch of the test app. */
    private fun switch(to: String) {
        val done = CountDownLatch(1)
        context.sendOrderedBroadcast(
            Intent(to).setClassName(APP, "$APP.CarSwitch")
                .addFlags(Intent.FLAG_INCLUDE_STOPPED_PACKAGES),
            null,
            object : BroadcastReceiver() {
                override fun onReceive(context: Context, intent: Intent) = done.countDown()
            },
            Handler(Looper.getMainLooper()), 0, null, null,
        )
        check(done.await(40, TimeUnit.SECONDS)) { "$to: no answer" }
    }

    private fun coverOpens() = try {
        open(Uri.parse(COVER))
        true
    } catch (_: SecurityException) {
        false
    }

    private fun <T : Any> onMain(get: () -> T): T {
        lateinit var got: T
        runOnMainSync { got = get() }
        return got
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
                ComponentName(APP, SERVICE),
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

    private fun <T : Any> until(what: String, seconds: Int = 30, get: () -> T?): T {
        repeat(seconds * 10) {
            get()?.takeIf { it != false }?.let { return it }
            Thread.sleep(100)
        }
        error("$what: not in $seconds s")
    }
}
