package com.md3music.md3music

import com.hchen.superlyricapi.model.Lyric
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * SuperLyric 4.0 载荷组装单测。
 *
 * 原生侧构造函数（Lyric/Line/Word）对行序、时间符号、end 与 start 的顺序、逐字顺序
 * 都是硬校验：任一违规整份文档直接抛异常、整首歌发不出去。因此把脏数据收敛规则钉在
 * [SuperLyricPublisher.buildLyric] 上，用 JVM 单测覆盖，而不是靠真机复现。
 */
class SuperLyricPublisherTest {

    private fun payload(
        id: String = "song_1",
        title: String = "标题",
        lines: List<Map<String, Any?>> = listOf(line(0, "第一句")),
        durationMs: Long = 200_000L,
    ): Map<String, Any?> = mapOf(
        "id" to id,
        "title" to title,
        "artist" to "歌手",
        "album" to "专辑",
        "durationMs" to durationMs,
        "lines" to lines,
    )

    private fun line(
        start: Long,
        text: String,
        end: Long = start + 1_000L,
        words: List<Map<String, Any?>> = emptyList(),
        translation: String? = null,
        phonetic: String? = null,
    ): Map<String, Any?> = mapOf(
        "text" to text,
        "start" to start,
        "end" to end,
        "words" to words,
        "translation" to translation,
        "phonetic" to phonetic,
    )

    private fun word(text: String, start: Long, end: Long): Map<String, Any?> =
        mapOf("text" to text, "start" to start, "end" to end)

    private fun build(payload: Map<String, Any?>): Lyric =
        requireNotNull(SuperLyricPublisher.buildLyric(payload)) { "文档本应可构造" }

    @Test
    fun buildsDocumentWithMetadata() {
        val doc = build(payload())

        assertEquals("song_1", doc.id)
        assertEquals("标题", doc.title)
        assertEquals("歌手", doc.artist)
        assertEquals("专辑", doc.album)
        assertEquals(200_000L, doc.duration)
        assertEquals(1, doc.lineCount)
    }

    @Test
    fun sortsLinesByStart() {
        val doc = build(
            payload(
                lines = listOf(
                    line(3_000, "第三句"),
                    line(1_000, "第一句"),
                    line(2_000, "第二句"),
                )
            )
        )

        assertEquals(
            listOf("第一句", "第二句", "第三句"),
            doc.lines.map { it.text },
        )
    }

    @Test
    fun blankSidecarsBecomeNull() {
        val doc = build(payload(lines = listOf(line(0, "一句", translation = "   ", phonetic = ""))))

        // 空白副歌词等于没有副歌词：留着空串会让接收端以为有副行
        assertNull(doc.lines[0].translation)
        assertNull(doc.lines[0].phonetic)
    }

    @Test
    fun keepsTranslationAndPhoneticSeparate() {
        val doc = build(
            payload(
                lines = listOf(
                    line(0, "君の名は", translation = "你的名字", phonetic = "kimi no na wa")
                )
            )
        )

        assertEquals("你的名字", doc.lines[0].translation)
        assertEquals("kimi no na wa", doc.lines[0].phonetic)
    }

    @Test
    fun repairsNegativeStartAndInvertedEnd() {
        val doc = build(
            payload(
                lines = listOf(
                    line(-500, "负起始", end = -100),
                    line(2_000, "倒挂", end = 1_000),
                )
            )
        )

        val first = doc.lines[0]
        assertEquals(0L, first.start)
        assertTrue("end 必须不早于 start", first.end >= first.start)
        val second = doc.lines[1]
        assertEquals(2_000L, second.start)
        assertTrue("end 必须不早于 start", second.end >= second.start)
    }

    @Test
    fun sortsWordsByStartAndRepairsTiming() {
        val doc = build(
            payload(
                lines = listOf(
                    line(
                        1_000,
                        "你好世界",
                        end = 2_000,
                        words = listOf(
                            word("世界", 1_600, 1_400),
                            word("你好", -100, 500),
                        ),
                    )
                )
            )
        )

        val words = requireNotNull(doc.lines[0].words) { "逐字本应保留" }
        assertEquals(listOf("你好", "世界"), words.map { it.text })
        assertEquals(0L, words[0].start)
        assertTrue("逐字 end 必须不早于 start", words.all { it.end >= it.start })
    }

    @Test
    fun dropsWordsEntirelyWhenAnEntryIsMalformed() {
        val doc = build(
            payload(
                lines = listOf(
                    line(
                        0,
                        "你好",
                        words = listOf(
                            word("你", 0, 100),
                            mapOf("text" to "好", "start" to "not-a-number"),
                        ),
                    )
                )
            )
        )

        // 残缺逐字与行文本对不上，服务端清洗层也会整行丢掉；这里直接不给逐字
        assertNull(doc.lines[0].words)
        assertEquals("你好", doc.lines[0].text)
    }

    @Test
    fun requiresIdAndTitle() {
        assertNull(SuperLyricPublisher.buildLyric(payload(id = "   ")))
        assertNull(SuperLyricPublisher.buildLyric(payload(title = "  ")))
        assertNull(SuperLyricPublisher.buildLyric(null))
    }

    @Test
    fun rejectsEmptyLineList() {
        assertNull(SuperLyricPublisher.buildLyric(payload(lines = emptyList())))
    }

    @Test
    fun toleratesMissingDurationAsUnknown() {
        val doc = build(payload(durationMs = -1L))

        // 0 表示时长未知，服务端可自行补齐；负时长非法，必须被收敛
        assertEquals(0L, doc.duration)
    }

    @Test
    fun handlesFullLengthLyricWithWordTimings() {
        val lines = (0 until 400).map { index ->
            val start = index * 5_000L
            line(
                start,
                "第${index}句",
                end = start + 4_000L,
                words = (0 until 20).map { w ->
                    word("字$w", start + w * 200L, start + w * 200L + 180L)
                },
                translation = "line $index",
            )
        }

        val doc = build(payload(lines = lines))

        assertEquals(400, doc.lineCount)
        assertEquals(0L, doc.lines.first().start)
        assertEquals(399 * 5_000L, doc.lines.last().start)
        assertTrue(doc.lines.zipWithNext().all { (a, b) -> a.start <= b.start })
    }
}
