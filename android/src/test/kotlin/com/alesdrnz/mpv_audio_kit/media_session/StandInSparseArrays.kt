/*
 * Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
 */
package com.alesdrnz.mpv_audio_kit.media_session

import android.util.SparseBooleanArray
import java.util.TreeMap
import org.mockito.MockedConstruction
import org.mockito.Mockito
import org.mockito.stubbing.Answer

/**
 * `Player.Commands` keeps its flags in an `android.util.SparseBooleanArray`,
 * which a JVM test has only as a stub that throws. One stands in for it
 * here, over a sorted map, with the calls `FlagSet` makes (media3-common
 * 1.11.1); any other call fails the test, so a Media3 that reads its flags
 * another way is noticed.
 */
internal fun standInSparseArrays(): MockedConstruction<SparseBooleanArray> =
    Mockito.mockConstruction(
        SparseBooleanArray::class.java,
        { _ ->
            val flags = TreeMap<Int, Boolean>()
            Mockito.withSettings().defaultAnswer(
                Answer<Any?> { call ->
                    val a = call.arguments
                    when (call.method.name) {
                        "append", "put" -> flags.put(a[0] as Int, a[1] as Boolean).let { null }
                        "delete" -> flags.remove(a[0] as Int).let { null }
                        "get" -> flags[a[0] as Int] ?: false
                        "size" -> flags.size
                        "keyAt" -> flags.keys.elementAt(a[0] as Int)
                        "valueAt" -> flags.values.elementAt(a[0] as Int)
                        else -> throw UnsupportedOperationException(
                            "SparseBooleanArray.${call.method.name} has no stand-in in this test",
                        )
                    }
                },
            )
        },
        { _, _ -> },
    )
