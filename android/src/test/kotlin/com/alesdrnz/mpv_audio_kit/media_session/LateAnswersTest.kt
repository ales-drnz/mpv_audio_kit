/*
 * Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
 */
package com.alesdrnz.mpv_audio_kit.media_session

import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.text.TextUtils
import androidx.media3.common.MediaItem
import androidx.media3.session.LibraryResult
import androidx.media3.session.MediaSession
import com.alesdrnz.mpv_audio_kit.MpvMediaLibrary
import com.alesdrnz.mpv_audio_kit.MpvMediaLibrary.Children
import com.alesdrnz.mpv_audio_kit.MpvMediaLibrary.Play
import com.google.common.collect.ImmutableList
import com.google.common.util.concurrent.ListenableFuture
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNotEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.mockito.ArgumentMatchers.any
import org.mockito.MockedConstruction
import org.mockito.MockedStatic
import org.mockito.Mockito

/** What a source answers once the app has removed it or put another in its
 *  place, and what is kept of its rows. */
class LateAnswersTest {

    private val statics = mutableListOf<MockedStatic<*>>()
    private val built = mutableListOf<MockedConstruction<*>>()
    private lateinit var library: MediaLibraryBridge

    /** A source that answers when the test says so. */
    private class Slow : MpvMediaLibrary.Source {
        lateinit var list: (Children) -> Unit
        lateinit var start: (Play) -> Unit
        override fun children(parentId: String, limit: Int, answer: (Children) -> Unit) {
            list = answer
        }
        override fun play(request: MpvMediaLibrary.Request, answer: (Play) -> Unit) {
            start = answer
        }
    }

    private val row = Children.Items(listOf(MpvMediaLibrary.Item("1", "A song", playable = true)))

    @BeforeEach
    fun fakeAndroid() {
        val main = Mockito.mock(Looper::class.java)
        statics += Mockito.mockStatic(Looper::class.java).also {
            it.`when`<Looper> { Looper.getMainLooper() }.thenReturn(main)
            it.`when`<Looper> { Looper.myLooper() }.thenReturn(main)
        }
        statics += Mockito.mockStatic(SystemClock::class.java)
        statics += Mockito.mockStatic(TextUtils::class.java).also {
            it.`when`<Boolean> { TextUtils.isEmpty(any()) }
                .thenAnswer { call -> call.getArgument<CharSequence?>(0).isNullOrEmpty() }
        }
        built += Mockito.mockConstruction(Handler::class.java)
        built += Mockito.mockConstruction(Bundle::class.java)
        library = MediaLibraryBridge()
    }

    @AfterEach
    fun realAndroid() {
        built.forEach { it.close() }
        statics.forEach { it.close() }
    }

    private fun ask(): ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> {
        val car = Mockito.mock(MediaSession.ControllerInfo::class.java)
        return library.children(car, "albums", 0, Int.MAX_VALUE)
    }

    private fun item() = library.item("1").get()

    /** The title a row of the lists gives to its id, when it is chosen. */
    private fun title() =
        library.known(MediaItem.Builder().setMediaId("1").build()).mediaMetadata.title

    @Test
    fun `a list that comes after its source went is not shown`() {
        val gone = Slow()
        library.source = gone
        val asked = ask()
        library.source = null
        gone.list(row)
        assertNull(asked.get().value)
        assertNull(item().value)
        assertNull(title())
    }

    @Test
    fun `a list that comes after another source took over is not shown`() {
        val gone = Slow()
        library.source = gone
        val asked = ask()
        library.source = Slow()
        gone.list(row)
        assertNull(asked.get().value)
        assertNull(item().value)
    }

    @Test
    fun `a list asked before the source went is not shown once it is back`() {
        val back = Slow()
        library.source = back
        val asked = ask()
        library.source = null
        library.source = back
        back.list(row)
        assertNull(asked.get().value)
        assertNull(item().value)
    }

    @Test
    fun `an error that comes after its source went is not shown`() {
        val gone = Slow()
        library.source = gone
        ask()
        val said = mutableListOf<Play>()
        library.play(MediaLibraryBridge.RESUME) { said += it }
        library.source = null
        gone.list(Children.Failed("No list"))
        assertNull(library.error)
        gone.start(Play.Failed("No song"))
        assertNull(library.error)
        // The start still ends, without the words.
        assertEquals(listOf<Play>(Play.Failed(null)), said)
    }

    @Test
    fun `the same source set again keeps the rows a car shows`() {
        val same = Slow()
        library.source = same
        val asked = ask()
        same.list(row)
        library.source = same
        assertEquals(1, asked.get().value?.size)
        assertEquals("A song", title())
        assertEquals(LibraryResult.RESULT_SUCCESS, item().resultCode)
    }

    @Test
    fun `nothing stays of a source that went`() {
        val gone = Slow()
        library.source = gone
        ask()
        gone.list(row)
        library.source = null
        assertNull(title())
        assertNotEquals(LibraryResult.RESULT_SUCCESS, item().resultCode)
    }
}
