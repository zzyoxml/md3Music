package com.md3music.md3music

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * P0-3：MethodChannel 直调路径的逐字时间轴转换（免去 Intent 路径的
 * JSONArray 序列化 + parseWords 二次解码）。
 */
class FloatingLyricChannelTest {
    @Test
    fun convertsChannelMapListDirectly() {
        val raw = listOf(
            mapOf("t" to "你", "s" to 100, "d" to 250),
            mapOf("t" to "好", "s" to 350L, "d" to 120L),
        )
        val words = parseChannelWords(raw)

        assertEquals(2, words.size)
        assertEquals("你", words[0].text)
        assertEquals(100L, words[0].startMs)
        assertEquals(250L, words[0].durMs)
        assertEquals("好", words[1].text)
        assertEquals(350L, words[1].startMs)
        assertEquals(120L, words[1].durMs)
    }

    @Test
    fun ignoresMalformedEntriesInsteadOfThrowing() {
        val raw = listOf(
            "not-a-map",
            mapOf("s" to 100, "d" to 200), // 缺 t
            mapOf("t" to "字", "s" to 50), // 缺 d 回退 0
            mapOf("t" to "词", "s" to 60, "d" to 70),
        )
        val words = parseChannelWords(raw)

        assertEquals(2, words.size)
        assertEquals("字", words[0].text)
        assertEquals(50L, words[0].startMs)
        assertEquals(0L, words[0].durMs)
        assertEquals("词", words[1].text)
    }

    @Test
    fun nullEmptyAndNonListReturnEmpty() {
        assertTrue(parseChannelWords(null).isEmpty())
        assertTrue(parseChannelWords(emptyList<Any>()).isEmpty())
        assertTrue(parseChannelWords("[]").isEmpty())
    }
}