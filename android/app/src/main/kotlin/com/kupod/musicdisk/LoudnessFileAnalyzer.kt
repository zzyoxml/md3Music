package com.kupod.musicdisk

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import java.nio.ByteOrder

/** 解碼整個本機音檔並算出精準響度；邊解碼邊計算，不保留 PCM。 */
object LoudnessFileAnalyzer {
    private const val TIMEOUT_US = 15_000L
    private const val STALL_TIMEOUT_MS = 10_000L

    /** 排程條件不再成立時設為 true，立刻放棄正在解碼的歌。 */
    @Volatile
    var cancelled = false

    /**
     * 三種來源要用不同方式開啟：`file://` 的中文與空格經過編碼，`content://` 需透過
     * ContentResolver；兩者若直接當成路徑字串傳入都會打不開。
     */
    fun openSource(context: Context, extractor: MediaExtractor, source: String) {
        if (source.startsWith("file://") || source.startsWith("content://")) {
            extractor.setDataSource(context, Uri.parse(source), null)
        } else {
            extractor.setDataSource(source, HashMap<String, String>())
        }
    }

    /** 必須完整解到檔尾才算數，中途失敗一律回傳 null，不拿半首歌的結果充數。 */
    fun measure(context: Context, path: String): LoudnessMeter.Result? {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            openSource(context, extractor, path)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)
                    ?.startsWith("audio/") == true
            } ?: return null
            val format = extractor.getTrackFormat(track)
            extractor.selectTrack(track)
            codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
            codec.configure(format, null, null, 0)
            codec.start()
            return decode(extractor, codec)
        } catch (t: Throwable) {
            return null
        } finally {
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            runCatching { extractor.release() }
        }
    }

    private fun decode(extractor: MediaExtractor, codec: MediaCodec): LoudnessMeter.Result? {
        val info = MediaCodec.BufferInfo()
        var meter: LoudnessMeter? = null
        var isFloat = false
        var inputEos = false
        var lastProgress = System.currentTimeMillis()
        while (System.currentTimeMillis() - lastProgress < STALL_TIMEOUT_MS) {
            if (cancelled) return null
            if (!inputEos) {
                val index = codec.dequeueInputBuffer(TIMEOUT_US)
                if (index >= 0) {
                    val size = extractor.readSampleData(codec.getInputBuffer(index)!!, 0)
                    if (size < 0) {
                        codec.queueInputBuffer(
                            index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        inputEos = true
                    } else {
                        codec.queueInputBuffer(index, 0, size, extractor.sampleTime, 0)
                        extractor.advance()
                    }
                }
            }
            val index = codec.dequeueOutputBuffer(info, TIMEOUT_US)
            if (index < 0) continue
            lastProgress = System.currentTimeMillis()
            if (info.size > 0) {
                // 以解碼輸出為準：HE-AAC 等格式的實際取樣率與容器標示不同。
                val current = meter ?: run {
                    val output = codec.outputFormat
                    val encoding = if (output.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                        output.getInteger(MediaFormat.KEY_PCM_ENCODING)
                    } else {
                        AudioFormat.ENCODING_PCM_16BIT
                    }
                    isFloat = when (encoding) {
                        AudioFormat.ENCODING_PCM_16BIT -> false
                        AudioFormat.ENCODING_PCM_FLOAT -> true
                        else -> return null
                    }
                    LoudnessMeter(
                        output.getInteger(MediaFormat.KEY_SAMPLE_RATE),
                        output.getInteger(MediaFormat.KEY_CHANNEL_COUNT),
                    ).also { meter = it }
                }
                val buffer = codec.getOutputBuffer(index)!!
                buffer.position(info.offset)
                buffer.limit(info.offset + info.size)
                buffer.order(ByteOrder.LITTLE_ENDIAN)
                if (isFloat) {
                    val samples = buffer.asFloatBuffer()
                    while (samples.hasRemaining()) current.add(samples.get().toDouble())
                } else {
                    val samples = buffer.asShortBuffer()
                    while (samples.hasRemaining()) current.add(samples.get() / 32768.0)
                }
            }
            codec.releaseOutputBuffer(index, false)
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return meter?.result()
        }
        return null
    }
}
