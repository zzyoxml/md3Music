package com.md3music.md3music

import android.util.Log
import com.hchen.superlyricapi.SuperLyric
import com.hchen.superlyricapi.model.Line
import com.hchen.superlyricapi.model.Lyric
import com.hchen.superlyricapi.model.Word
import java.util.concurrent.Executors

/**
 * SuperLyricApi 4.0 发布适配层。
 *
 * 4.0 起接口由「按行推送」改为「发布整首文档」：宿主只交一次全量歌词，
 * 当前行、播放进度与暂停/停止都由 system_server 侧的 PlaybackClock 依 MediaSession
 * 推算，因此这里没有逐行通道，也没有进度通道。
 *
 * 三条来自 SuperLyricApi 的硬约束决定了本类的形状：
 * - [Lyric]/[Line]/[Word] 的构造器会校验行序、时间非负、end 不早于 start 与逐字升序，
 *   违规直接抛 IllegalArgumentException。脏数据必须先在 [buildLyric] 收敛，否则整份
 *   文档发不出去。
 * - title 空白会被服务端按 REJECTED_MALFORMED 拒收，故 [buildLyric] 返回 null 让上层
 *   改走清空。
 * - publish/clear/status 走 Binder 且标了 @WorkerThread，统一在本类内部的后台单线程
 *   串行执行，既不占 MethodChannel 的主线程，也保证帧顺序与调用顺序一致。
 *
 * 3.x 旧版 SuperLyric 无需另写一套：4.0 客户端探测到旧服务端会自动降级到 legacy
 * 通道，并把整首文档投影成 SuperLyricData。
 */
object SuperLyricPublisher {
    private const val TAG = "SuperLyricDebug"

    /** 单线程：切歌时「清空」与「发布新文档」必须按调用顺序抵达服务端。 */
    private val executor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "super-lyric-publish").apply { isDaemon = true }
    }

    /**
     * 发布整首歌词文档。
     *
     * @param payload Dart 侧组装的文档，结构见 DesktopLyricService._publishSuperLyricDocument
     * @param onResult 结果名（PublishResult 枚举名，或 SKIPPED/ERROR），在后台线程回调
     */
    fun publish(payload: Map<*, *>?, onResult: (String) -> Unit) {
        val doc = buildLyric(payload)
        if (doc == null) {
            onResult("SKIPPED")
            return
        }
        executor.execute {
            val outcome = try {
                SuperLyric.publisher().publish(doc)
            } catch (t: Throwable) {
                Log.w(TAG, "publish failed: ${t.javaClass.simpleName}: ${t.message}")
                onResult("ERROR")
                return@execute
            }
            Log.d(TAG, "publish id=${doc.id} lines=${doc.lineCount} -> $outcome")
            onResult(outcome.name)
        }
    }

    /** 清空已发布的歌词（关闭开关、无词、切歌到空档时使用）。 */
    fun clear(onResult: (String) -> Unit) {
        executor.execute {
            val outcome = try {
                SuperLyric.publisher().clear()
                "OK"
            } catch (t: Throwable) {
                Log.w(TAG, "clear failed: ${t.javaClass.simpleName}: ${t.message}")
                "ERROR"
            }
            onResult(outcome)
        }
    }

    /** 服务端探测：available 只表示本机注册了歌词服务，不代表已授权。 */
    fun status(onResult: (Map<String, Any?>) -> Unit) {
        executor.execute {
            val available = try {
                SuperLyric.isAvailable()
            } catch (t: Throwable) {
                Log.w(TAG, "isAvailable failed: ${t.javaClass.simpleName}: ${t.message}")
                false
            }
            val apiVersion = try {
                SuperLyric.serverApiVersion()
            } catch (_: Throwable) {
                0
            }
            onResult(mapOf("available" to available, "serverApiVersion" to apiVersion))
        }
    }

    /**
     * Dart 载荷 → SuperLyricApi 4.0 的 [Lyric]。
     *
     * 纯函数、不碰 Binder，供 JVM 单测直接覆盖脏数据收敛规则（行序、负时间、
     * end 倒挂、逐字乱序都被修正而不是抛异常）。
     *
     * @return 可发布的文档；载荷缺 id/title、无有效行或构造仍不合法时为 null
     */
    fun buildLyric(payload: Map<*, *>?): Lyric? {
        if (payload == null) return null
        val id = (payload["id"] as? String)?.trim().orEmpty()
        val title = (payload["title"] as? String)?.trim().orEmpty()
        if (id.isEmpty() || title.isEmpty()) return null
        val artist = (payload["artist"] as? String).orEmpty()
        val album = (payload["album"] as? String).orEmpty()
        val durationMs = (payload["durationMs"] as? Number)?.toLong()?.coerceAtLeast(0L) ?: 0L

        val rawLines = payload["lines"] as? List<*> ?: return null
        val lines = ArrayList<Line>(rawLines.size)
        for (item in rawLines) {
            val entry = item as? Map<*, *> ?: continue
            val text = entry["text"] as? String ?: continue
            val start = (entry["start"] as? Number)?.toLong()?.coerceAtLeast(0L) ?: continue
            val end = ((entry["end"] as? Number)?.toLong() ?: start).coerceAtLeast(start)
            lines.add(
                Line(
                    text,
                    start,
                    end,
                    buildWords(entry["words"]),
                    (entry["translation"] as? String)?.takeIf { it.isNotBlank() },
                    (entry["phonetic"] as? String)?.takeIf { it.isNotBlank() },
                )
            )
        }
        if (lines.isEmpty()) return null
        // 行序契约：不是按 start 升序就无法构造。sortBy 稳定，同起始时间保持原顺序。
        lines.sortBy { it.start }

        return try {
            Lyric(id, title, artist, album, durationMs, lines)
        } catch (t: IllegalArgumentException) {
            Log.w(TAG, "buildLyric rejected: ${t.message}")
            null
        }
    }

    /**
     * 逐字载荷 → [Word] 列表。
     *
     * 任何一项非法就整行丢弃逐字数据（返回 null），不做部分保留：残缺的逐字文本与
     * 行文本对不上，服务端清洗层也会整行丢掉，保留反而制造无谓的脏帧。
     */
    private fun buildWords(raw: Any?): List<Word>? {
        val list = raw as? List<*> ?: return null
        if (list.isEmpty()) return null
        val words = ArrayList<Word>(list.size)
        for (item in list) {
            val entry = item as? Map<*, *> ?: return null
            val text = entry["text"] as? String ?: return null
            val start = (entry["start"] as? Number)?.toLong()?.coerceAtLeast(0L) ?: return null
            val end = ((entry["end"] as? Number)?.toLong() ?: start).coerceAtLeast(start)
            words.add(Word(text, start, end))
        }
        // 逐字契约：按 start 升序。
        words.sortBy { it.start }
        return words
    }
}
