/*
 * Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
 */
package com.alesdrnz.mpv_audio_kit

import android.net.Uri
import android.os.Looper
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import com.alesdrnz.mpv_audio_kit.media_session.MediaSessionManager

/**
 * What Android Auto and the other media browsers of the system can choose
 * from. The app has the lists, in a [Source]: the package shows them through
 * the media session it already runs, and asks the app to play.
 *
 * Set the source in `Application.onCreate`: a car starts the process with no
 * activity and no Flutter engine, and asks at once. Starting the engine is
 * the source's own work. Everything here is called on the main thread.
 *
 * The app also declares, on the package's service, that it can be browsed:
 * see the guide of Android Auto and CarPlay.
 */
object MpvMediaLibrary {

    /** The id of the list that holds the first ones, the tabs of a car. */
    const val ROOT = "root"

    /** The lists of the app. The answers can come from any thread, once. */
    interface Source {
        /** A client the system trusts, or a car, is about to read the lists:
         *  the moment to let [packageName] open the covers. */
        fun onClient(packageName: String) {}

        /** The items of [parentId], [limit] of them at most. */
        fun children(parentId: String, limit: Int, answer: (Children) -> Unit)

        /** Plays [request]. */
        fun play(request: Request, answer: (Play) -> Unit)
    }

    /** A row of a list. It can be opened ([browsable]), played ([playable])
     *  or both. [artwork] is a `content://` or `android.resource://` address,
     *  the only ones a car reads. */
    data class Item(
        val id: String,
        val title: String,
        val subtitle: String? = null,
        val artwork: Uri? = null,
        val browsable: Boolean = false,
        val playable: Boolean = false,
        /** Shown as a cover in a grid, not as a row. */
        val grid: Boolean = false,
        /** The heading it stands under, with the items beside it that have
         *  the same one. */
        val group: String? = null,
    )

    /** What [Source.children] answers. */
    sealed interface Children {
        data class Items(val items: List<Item>) : Children

        /** They cannot be read. [message] is for the user, in their language:
         *  it shows while nothing plays. */
        data class Failed(val message: String?) : Children
    }

    /** What [Source.play] is asked for. */
    sealed interface Request {
        /** The [Item] with this id. */
        data class ById(val id: String) : Request

        /** What the user said. The words the system understood are in the
         *  fields after [query], where it did. */
        data class Search(
            val query: String,
            val title: String? = null,
            val artist: String? = null,
            val album: String? = null,
            val playlist: String? = null,
            val genre: String? = null,
        ) : Request

        /** Anything: Play with nothing loaded, or "play some music". */
        data object Resume : Request
    }

    /** What [Source.play] answers. */
    sealed interface Play {
        /** It plays, or will as soon as it has loaded. */
        data object Started : Play

        /** It cannot. [message] is for the user, in their language. */
        data class Failed(val message: String?) : Play
    }

    /** The lists of the app, or `null` for none, as at the start. Who shows
     *  the lists of the one before reads them again from [source], by the same
     *  ids. The source that is there already changes nothing: for other items
     *  call [notifyChildrenChanged]. */
    @OptIn(UnstableApi::class)
    fun setSource(source: Source?) {
        checkMain()
        MediaSessionManager.setSource(source)
    }

    /** The items of [parentId] are others: who shows them reads them again. */
    @OptIn(UnstableApi::class)
    fun notifyChildrenChanged(parentId: String) {
        checkMain()
        MediaSessionManager.notifyChildrenChanged(parentId)
    }

    private fun checkMain() =
        check(Looper.myLooper() == Looper.getMainLooper()) { "Call it on the main thread." }
}
