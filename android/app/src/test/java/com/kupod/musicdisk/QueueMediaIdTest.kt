package com.kupod.musicdisk

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class QueueMediaIdTest {

    private fun id(source: String, vivo: Boolean, songId: String = "abc") =
        VivoMixLibrary.mediaIdOf(source, songId, "Title", "Artist", vivo)

    @After
    fun tearDown() = VivoMixLibrary.replace(emptyList(), emptyList(), emptyList())

    @Test
    fun queueItemUsesSongIdExceptOnVivo() {
        assertEquals("abc", id(VivoMixLibrary.SOURCE_CURRENT, vivo = false))
        assertEquals("Title|Artist", id(VivoMixLibrary.SOURCE_CURRENT, vivo = true))
        assertEquals("Title|Artist", id(VivoMixLibrary.SOURCE_CURRENT, vivo = false, songId = ""))
    }

    @Test
    fun otherTreesKeepSourcePrefix() {
        assertEquals("fav:abc", id(VivoMixLibrary.SOURCE_FAVORITE, vivo = false))
        assertEquals("local:abc", id(VivoMixLibrary.SOURCE_LOCAL, vivo = true))
    }

    @Test
    fun standardIdIsForwardedAsQueueRequest() {
        val item = VivoMixLibrary.Item(
            VivoMixLibrary.SOURCE_CURRENT, "abc", "Title", "Artist", null, null, 0L,
        )
        VivoMixLibrary.replace(listOf(item), emptyList(), emptyList())
        assertEquals("queue:abc", VivoMixLibrary.queueRequestFor("abc"))
        assertNull(VivoMixLibrary.queueRequestFor("other"))
        assertNull(VivoMixLibrary.queueRequestFor(""))
    }
}
