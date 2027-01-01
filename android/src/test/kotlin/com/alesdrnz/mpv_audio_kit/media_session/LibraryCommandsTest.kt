/*
 * Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
 */
package com.alesdrnz.mpv_audio_kit.media_session

import android.util.SparseBooleanArray
import androidx.media3.common.Player
import androidx.media3.session.SessionCommand
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.mockito.MockedConstruction

/** Who may read the lists of the app and choose from them, with the lists
 *  there and without: a client keeps its connection as they come and go. */
class LibraryCommandsTest {

    private lateinit var arrays: MockedConstruction<SparseBooleanArray>

    @BeforeEach
    fun fakeSparseArrays() {
        arrays = standInSparseArrays()
    }

    @AfterEach
    fun realSparseArrays() = arrays.close()

    /** Whether the client reads the lists, and whether it chooses. */
    private fun may(trusted: Boolean, lists: Boolean): Pair<Boolean, Boolean> {
        val (session, player) = MediaLibraryBridge.commandsOf(trusted, lists)
        return session.contains(SessionCommand.COMMAND_CODE_LIBRARY_GET_CHILDREN) to
            player.contains(Player.COMMAND_SET_MEDIA_ITEM)
    }

    @Test
    fun `a stranger never reads or chooses`() {
        assertEquals(false to false, may(trusted = false, lists = true))
        assertEquals(false to false, may(trusted = false, lists = false))
    }

    @Test
    fun `who is trusted reads the lists while there are any`() {
        assertEquals(true to true, may(trusted = true, lists = true))
        // The player itself takes no item without a library.
        assertEquals(false to true, may(trusted = true, lists = false))
    }

    @Test
    fun `everyone keeps the other buttons`() {
        for (trusted in listOf(true, false)) {
            val (_, player) = MediaLibraryBridge.commandsOf(trusted, lists = true)
            assertEquals(true, player.contains(Player.COMMAND_PLAY_PAUSE))
            assertEquals(true, player.contains(Player.COMMAND_SEEK_TO_NEXT))
        }
    }

    @Test
    fun `there is no search to ask for`() {
        val (session, _) = MediaLibraryBridge.commandsOf(trusted = true, lists = true)
        assertEquals(false, session.contains(SessionCommand.COMMAND_CODE_LIBRARY_SEARCH))
    }
}
