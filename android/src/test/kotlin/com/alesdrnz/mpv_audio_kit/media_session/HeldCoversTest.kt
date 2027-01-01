/*
 * Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
 */
package com.alesdrnz.mpv_audio_kit.media_session

import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import org.junit.jupiter.api.Test

class HeldCoversTest {
    private val covers = HeldCovers(most = 2)
    private fun cover(n: Int) = byteArrayOf(n.toByte(), 1, 2)

    @Test
    fun `a cover is found by its key`() {
        assertContentEquals(cover(1), covers.get(covers.add(cover(1))))
        assertNull(covers.get("another"))
    }

    @Test
    fun `the same cover keeps its key, so a car does not read it again`() {
        val key = covers.add(cover(1))
        assertEquals(key, covers.add(cover(1)))
        assertNotEquals(key, covers.add(cover(2)))
    }

    @Test
    fun `only the last ones are held`() {
        val first = covers.add(cover(1))
        val second = covers.add(cover(2))
        covers.add(cover(1))
        covers.add(cover(3))
        assertContentEquals(cover(1), covers.get(first))
        assertNull(covers.get(second))
    }
}
