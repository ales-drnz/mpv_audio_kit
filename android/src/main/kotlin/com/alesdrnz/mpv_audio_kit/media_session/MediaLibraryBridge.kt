/*
 * Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
 */
package com.alesdrnz.mpv_audio_kit.media_session

import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.LibraryResult
import androidx.media3.session.MediaConstants
import androidx.media3.session.MediaLibraryService.LibraryParams
import androidx.media3.session.MediaSession
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionCommands
import androidx.media3.session.SessionError
import com.alesdrnz.mpv_audio_kit.MpvMediaLibrary
import com.google.common.collect.ImmutableList
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.SettableFuture

/**
 * The app's [MpvMediaLibrary.Source] as Media3 asks for it. Without a source
 * nothing can be browsed and the session is the one of an app that has none.
 */
@UnstableApi
internal class MediaLibraryBridge {

    /** What the one before said and showed goes with it, and what it still
     *  answers is not for the next one. The same one again changes nothing. */
    var source: MpvMediaLibrary.Source? = null
        set(value) {
            if (value === field) return
            field = value
            sources++
            error = null
            items.clear()
        }

    /** The sources there were: an answer counts while its own is there. */
    private var sources = 0

    /** Why the last list or choice failed, for the user. The session shows
     *  it while it has nothing else to show. */
    var error: String? = null
        private set

    /** [error] is another. */
    var onError: () -> Unit = {}

    /** The items read last, by id: a browser asks for one alone, and the
     *  session shows the one that starts. */
    private val items = object : LinkedHashMap<String, MediaItem>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: Map.Entry<String, MediaItem>) = size > MOST_ITEMS
    }

    private val mainHandler = Handler(Looper.getMainLooper())

    fun root(params: LibraryParams?): ListenableFuture<LibraryResult<MediaItem>> {
        // The resumption of the system after a restart: the app would have
        // to start to answer, and nobody asked for it.
        if (source == null || params?.isRecent == true) return refused()
        val root = MediaItem.Builder()
            .setMediaId(MpvMediaLibrary.ROOT)
            .setMediaMetadata(
                MediaMetadata.Builder().setIsBrowsable(true).setIsPlayable(false).build(),
            )
            .build()
        return Futures.immediateFuture(LibraryResult.ofItem(root, null))
    }

    fun children(
        controller: MediaSession.ControllerInfo,
        parentId: String,
        page: Int,
        pageSize: Int,
    ): ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> {
        val source = source ?: return refused()
        val result = SettableFuture.create<LibraryResult<ImmutableList<MediaItem>>>()
        val limit = if (parentId == MpvMediaLibrary.ROOT) {
            controller.connectionHints
                .getInt(MediaConstants.EXTRAS_KEY_ROOT_CHILDREN_LIMIT, ROOT_MOST)
                .coerceIn(1, ROOT_MOST)
        } else {
            LIST_MOST
        }
        // The engine of the app can go while it is asked.
        val late = Runnable { result.set(LibraryResult.ofError(SessionError.ERROR_IO)) }
        mainHandler.postDelayed(late, ANSWER_MS)
        val asked = sources
        source.children(parentId, limit) { answer ->
            onMain {
                mainHandler.removeCallbacks(late)
                if (asked != sources) {
                    result.set(LibraryResult.ofError(SessionError.ERROR_NOT_SUPPORTED))
                } else if (!result.isDone) {
                    result.set(read(answer, limit, page, pageSize))
                }
            }
        }
        return result
    }

    private fun read(
        answer: MpvMediaLibrary.Children,
        limit: Int,
        page: Int,
        pageSize: Int,
    ): LibraryResult<ImmutableList<MediaItem>> = when (answer) {
        is MpvMediaLibrary.Children.Failed -> {
            tell(answer.message)
            LibraryResult.ofError(
                SessionError(SessionError.ERROR_IO, answer.message ?: "The list cannot be read."),
            )
        }
        is MpvMediaLibrary.Children.Items -> {
            tell(null)
            val read = answer.items.take(limit).map(::toMediaItem)
            read.forEach { items[it.mediaId] = it }
            LibraryResult.ofItemList(pageOf(read, page, pageSize), null)
        }
    }

    private fun tell(message: String?) {
        if (message == error) return
        error = message
        onError()
    }

    fun item(id: String): ListenableFuture<LibraryResult<MediaItem>> {
        val item = items[id] ?: return Futures.immediateFuture(
            LibraryResult.ofError(SessionError.ERROR_BAD_VALUE),
        )
        return Futures.immediateFuture(LibraryResult.ofItem(item, null))
    }

    /** [item] as a browser chose it, with the words and the cover its row
     *  had: only its id comes back. */
    fun known(item: MediaItem): MediaItem = items[item.mediaId] ?: item

    /** Plays [item]. [answer] comes on the main thread. */
    fun play(item: MediaItem, answer: (MpvMediaLibrary.Play) -> Unit) {
        val source = source ?: return answer(MpvMediaLibrary.Play.Failed(null))
        val asked = sources
        source.play(requestOf(item)) { play ->
            onMain {
                val failed = play as? MpvMediaLibrary.Play.Failed
                if (asked == sources) tell(failed?.message)
                // The start ends, without the words of a source that went.
                answer(if (asked == sources || failed == null) play else failed.copy(message = null))
            }
        }
    }

    private fun <T : Any> refused(): ListenableFuture<LibraryResult<T>> =
        Futures.immediateFuture(LibraryResult.ofError(SessionError.ERROR_NOT_SUPPORTED))

    private fun onMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) block() else mainHandler.post(block)
    }

    companion object {
        /** The tabs a car shows. */
        const val ROOT_MOST = 4

        /** The rows of a list. A car shows fewer while it moves, and a
         *  message between processes has a size it cannot pass. */
        const val LIST_MOST = 200

        private const val MOST_ITEMS = 1000
        private const val ANSWER_MS = 30_000L

        /** What a client may ask of the session. Only a [trusted] one may
         *  read the lists, while there are any, and choose. Another may not
         *  choose even before there are: they can come while it is connected. */
        fun commandsOf(trusted: Boolean, lists: Boolean): Pair<SessionCommands, Player.Commands> {
            val session = if (trusted && lists) {
                // Voice comes as a play. There is no list of results.
                MediaSession.ConnectionResult.DEFAULT_SESSION_AND_LIBRARY_COMMANDS.buildUpon()
                    .remove(SessionCommand.COMMAND_CODE_LIBRARY_SEARCH)
                    .remove(SessionCommand.COMMAND_CODE_LIBRARY_GET_SEARCH_RESULT)
                    .build()
            } else {
                MediaSession.ConnectionResult.DEFAULT_SESSION_COMMANDS
            }
            val player = if (trusted) {
                MediaSession.ConnectionResult.DEFAULT_PLAYER_COMMANDS
            } else {
                MediaSession.ConnectionResult.DEFAULT_PLAYER_COMMANDS.buildUpon()
                    .remove(Player.COMMAND_SET_MEDIA_ITEM)
                    .build()
            }
            return session to player
        }

        /** Play with nothing loaded. */
        val RESUME: MediaItem = MediaItem.Builder().setMediaId("mpv-resume").build()

        /** A car asks for everything at once, a Media3 browser by pages. */
        fun <T : Any> pageOf(all: List<T>, page: Int, pageSize: Int): List<T> {
            val from = page.toLong() * pageSize
            if (from >= all.size) return emptyList()
            return all.drop(from.toInt()).take(pageSize)
        }

        private fun requestOf(item: MediaItem): MpvMediaLibrary.Request {
            val asked = item.requestMetadata
            val query = asked.searchQuery
            return when {
                item.mediaId == RESUME.mediaId -> MpvMediaLibrary.Request.Resume
                query != null -> searchOf(query) { asked.extras?.getString(it) }
                item.mediaId.isEmpty() -> MpvMediaLibrary.Request.Resume
                else -> MpvMediaLibrary.Request.ById(item.mediaId)
            }
        }

        /** What was said, with the words the system understood ([extra]). */
        fun searchOf(query: String, extra: (String) -> String?): MpvMediaLibrary.Request {
            fun word(key: String) = extra(key)?.trim()?.takeIf { it.isNotEmpty() }
            val said = MpvMediaLibrary.Request.Search(
                query = query.trim(),
                title = word(MediaStore.EXTRA_MEDIA_TITLE),
                artist = word(MediaStore.EXTRA_MEDIA_ARTIST),
                album = word(MediaStore.EXTRA_MEDIA_ALBUM),
                playlist = word(EXTRA_MEDIA_PLAYLIST),
                genre = word(EXTRA_MEDIA_GENRE),
            )
            val nothing = MpvMediaLibrary.Request.Search(query = "")
            return if (said == nothing) MpvMediaLibrary.Request.Resume else said
        }

        // MediaStore's own are deprecated, and what the Assistant sends.
        private const val EXTRA_MEDIA_PLAYLIST = "android.intent.extra.playlist"
        private const val EXTRA_MEDIA_GENRE = "android.intent.extra.genre"

        private fun toMediaItem(item: MpvMediaLibrary.Item): MediaItem {
            val extras = Bundle().apply {
                putInt(
                    MediaConstants.EXTRAS_KEY_CONTENT_STYLE_SINGLE_ITEM,
                    if (item.grid) {
                        MediaConstants.EXTRAS_VALUE_CONTENT_STYLE_GRID_ITEM
                    } else {
                        MediaConstants.EXTRAS_VALUE_CONTENT_STYLE_LIST_ITEM
                    },
                )
                item.group?.let {
                    putString(MediaConstants.EXTRAS_KEY_CONTENT_STYLE_GROUP_TITLE, it)
                }
            }
            val artwork: Uri? = item.artwork
            return MediaItem.Builder()
                .setMediaId(item.id)
                .setMediaMetadata(
                    MediaMetadata.Builder()
                        .setTitle(item.title)
                        .setSubtitle(item.subtitle)
                        .setArtworkUri(artwork)
                        .setIsBrowsable(item.browsable)
                        .setIsPlayable(item.playable)
                        .setExtras(extras)
                        .build(),
                )
                .build()
        }
    }
}
