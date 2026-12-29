package com.md3music.md3music

import android.content.Context
import android.media.Image
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors

/**
 * 实况照片（Motion Photo 1.0）视频/音频编码插件：MethodChannel
 * `com.md3music.md3music/live_photo`。
 *
 * Dart 侧把歌词卡片逐帧渲染成 RGBA 推过来（[pushFrame]），这里用 MediaCodec
 * 编 H.264；若 [begin] 带了音频源（本地音频文件路径 + 起止毫秒），用
 * MediaExtractor + MediaCodec 解出 PCM、裁到 `[audioStartMs, audioEndMs]`、
 * 首尾淡入淡出，再编 AAC，与视频一起写进 MediaMuxer 产出的 mp4。
 *
 * Motion Photo 的 JPEG + XMP + 追加 mp4 由 Dart 侧组装（见
 * `lib/modules/player/lyrics_share/lyrics_share_live_export.dart`）。
 *
 * 线程模型：所有编码调用都在单线程 worker 上串行执行；Dart 侧 await 每一次
 * pushFrame，天然形成帧序与背压；MethodChannel 回调统一回主线程。
 * RGBA→YUV420 与 Image plane 写入口径参考 flutter_quick_video_encoder（Unlicense）。
 */
class LivePhotoPlugin(private val context: Context) {

    companion object {
        private const val CHANNEL = "com.md3music.md3music/live_photo"
        private const val TAG = "LivePhotoPlugin"
        private const val VIDEO_MIME = MediaFormat.MIMETYPE_VIDEO_AVC
        private const val AUDIO_MIME = MediaFormat.MIMETYPE_AUDIO_AAC
        private const val DEQUEUE_TIMEOUT_US = 10_000L
        private const val AUDIO_FADE_MS = 120
    }

    private class PendingSample(
        val video: Boolean,
        val data: ByteArray,
        val presentationTimeUs: Long,
        val flags: Int,
    )

    private inner class Session {
        lateinit var outputFile: File
        var width = 0
        var height = 0
        var fps = 30
        var frameIndex = 0

        var muxer: MediaMuxer? = null
        var videoEncoder: MediaCodec? = null

        var videoTrack = -1
        var audioTrack = -1
        var hasAudio = false
        var muxerStarted = false
        val pendingSamples = mutableListOf<PendingSample>()

        /** 复用的 YUV420 帧缓冲（每帧 1.4MB，避免 300 帧 × 分配带来的 GC 压力）。 */
        var yuvBuffer: ByteArray? = null
    }

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()

    @Volatile
    private var current: Session? = null

    fun register(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "begin" -> handleBegin(call, result)
                    "pushFrame" -> handlePushFrame(call, result)
                    "finish" -> handleFinish(result)
                    "cancel" -> handleCancel(result)
                    else -> result.notImplemented()
                }
            }
    }

    // ---------------------------------------------------------------- handlers

    private fun handleBegin(call: MethodCall, result: MethodChannel.Result) {
        val width = call.argument<Int>("width") ?: 0
        val height = call.argument<Int>("height") ?: 0
        val fps = call.argument<Int>("fps") ?: 30
        val durationMs = call.argument<Int>("durationMs") ?: 0
        val bitrate = call.argument<Int>("bitrate") ?: 0
        val audioPath = call.argument<String>("audioPath")
        val audioStartMs = call.argument<Int>("audioStartMs") ?: 0
        val audioEndMs = call.argument<Int>("audioEndMs") ?: 0
        val fileName = call.argument<String>("fileName") ?: "live_photo"

        worker.execute {
            try {
                releaseSession(current)
                current = null
                val session = beginSession(
                    width = width,
                    height = height,
                    fps = fps,
                    durationMs = durationMs,
                    bitrate = bitrate,
                    audioPath = audioPath,
                    audioStartMs = audioStartMs,
                    audioEndMs = audioEndMs,
                    fileName = fileName,
                )
                current = session
                main.post {
                    result.success(
                        mapOf(
                            "path" to session.outputFile.absolutePath,
                            "audioIncluded" to session.hasAudio,
                        ),
                    )
                }
            } catch (e: Throwable) {
                Log.e(TAG, "begin failed", e)
                main.post {
                    result.error("BEGIN_FAILED", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    private fun handlePushFrame(call: MethodCall, result: MethodChannel.Result) {
        val rgba = call.argument<ByteArray>("rgba")
        if (rgba == null) {
            result.error("INVALID_ARGUMENT", "rgba is required", null)
            return
        }
        worker.execute {
            try {
                val session = current ?: throw IllegalStateException("会话尚未开始")
                encodeVideoFrame(session, rgba)
                main.post { result.success(null) }
            } catch (e: Throwable) {
                Log.e(TAG, "pushFrame failed", e)
                main.post {
                    result.error("PUSH_FRAME_FAILED", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    private fun handleFinish(result: MethodChannel.Result) {
        worker.execute {
            try {
                val session = current ?: throw IllegalStateException("会话尚未开始")
                finishVideo(session)
                val muxer = session.muxer
                if (muxer != null) {
                    runCatching { muxer.stop() }
                    runCatching { muxer.release() }
                    session.muxer = null
                }
                current = null
                main.post {
                    result.success(
                        mapOf(
                            "path" to session.outputFile.absolutePath,
                            "audioIncluded" to session.hasAudio,
                            "width" to session.width,
                            "height" to session.height,
                            "frameCount" to session.frameIndex,
                        ),
                    )
                }
            } catch (e: Throwable) {
                Log.e(TAG, "finish failed", e)
                releaseSession(current)
                current = null
                main.post {
                    result.error("FINISH_FAILED", e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }

    private fun handleCancel(result: MethodChannel.Result) {
        worker.execute {
            releaseSession(current)
            current = null
            main.post { result.success(null) }
        }
    }

    // ---------------------------------------------------------------- session

    private fun beginSession(
        width: Int,
        height: Int,
        fps: Int,
        durationMs: Int,
        bitrate: Int,
        audioPath: String?,
        audioStartMs: Int,
        audioEndMs: Int,
        fileName: String,
    ): Session {
        require(width > 0 && height > 0 && width % 2 == 0 && height % 2 == 0) {
            "视频尺寸必须是正偶数: ${width}x$height"
        }
        require(fps > 0) { "fps 必须大于 0" }
        require(durationMs > 0) { "durationMs 必须大于 0" }

        val dir = File(context.cacheDir, "live_photo")
        if (!dir.isDirectory && !dir.mkdirs()) {
            throw IllegalStateException("无法创建临时目录: ${dir.absolutePath}")
        }
        val session = Session()
        session.width = width
        session.height = height
        session.fps = fps
        session.outputFile = File(dir, "$fileName-${System.currentTimeMillis()}.mp4")
        try {
            session.muxer = MediaMuxer(
                session.outputFile.absolutePath,
                MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4,
            )
            session.videoEncoder = createVideoEncoder(width, height, fps, bitrate)
            session.yuvBuffer = ByteArray(width * height * 3 / 2)

            if (!audioPath.isNullOrEmpty() && audioEndMs > audioStartMs) {
                try {
                    encodeAudioClip(session, audioPath, audioStartMs, audioEndMs)
                } catch (e: Throwable) {
                    // 音频准备失败不拖垮整段：回滚音频轨残留，按无声实况继续。
                    Log.w(TAG, "音频编码失败，改为无声实况", e)
                    session.hasAudio = false
                    session.audioTrack = -1
                    session.pendingSamples.removeAll { !it.video }
                }
            }
            return session
        } catch (e: Throwable) {
            releaseSession(session)
            throw e
        }
    }

    private fun createVideoEncoder(
        width: Int,
        height: Int,
        fps: Int,
        bitrate: Int,
    ): MediaCodec {
        val flexible = MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible
        if (!isColorFormatSupported(VIDEO_MIME, flexible)) {
            throw IllegalStateException("设备 H.264 编码器不支持 COLOR_FormatYUV420Flexible")
        }
        val format = MediaFormat.createVideoFormat(VIDEO_MIME, width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, flexible)
            setInteger(
                MediaFormat.KEY_BIT_RATE,
                if (bitrate > 0) bitrate else defaultBitrate(width, height, fps),
            )
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        val encoder = MediaCodec.createEncoderByType(VIDEO_MIME)
        encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        encoder.start()
        return encoder
    }

    private fun defaultBitrate(width: Int, height: Int, fps: Int): Int {
        // 720x1280@30 ≈ 1.97Mbps；夹在 1.2–6 Mbps 之间。
        return (width.toLong() * height * fps / 14L).toInt().coerceIn(1_200_000, 6_000_000)
    }

    private fun encodeVideoFrame(session: Session, rgba: ByteArray) {
        val expected = session.width * session.height * 4
        require(rgba.size == expected) { "帧字节数不匹配: ${rgba.size} != $expected" }
        val encoder = session.videoEncoder ?: throw IllegalStateException("视频编码器已结束")
        val yuv = session.yuvBuffer
            ?: ByteArray(session.width * session.height * 3 / 2).also {
                session.yuvBuffer = it
            }
        rgbaToYuv420Planar(rgba, session.width, session.height, yuv)

        var inIdx = -1
        var attempts = 0
        while (inIdx < 0 && attempts < 400) {
            inIdx = encoder.dequeueInputBuffer(DEQUEUE_TIMEOUT_US)
            attempts++
        }
        if (inIdx < 0) throw IllegalStateException("视频编码器没有可用输入缓冲")
        val image = encoder.getInputImage(inIdx)
            ?: throw IllegalStateException("视频编码器输入 Image 不可用")
        fillImage(image, yuv, session.width, session.height)
        val size = encoder.getInputBuffer(inIdx)?.capacity()
            ?: (session.width * session.height * 3 / 2)
        val ptsUs = session.frameIndex.toLong() * 1_000_000L / session.fps
        encoder.queueInputBuffer(inIdx, 0, size, ptsUs, 0)
        session.frameIndex++
        drainVideo(session, 0)
    }

    private fun finishVideo(session: Session) {
        val encoder = session.videoEncoder ?: return
        var eosQueued = false
        var tries = 0
        while (!eosQueued && tries < 100) {
            val inIdx = encoder.dequeueInputBuffer(DEQUEUE_TIMEOUT_US)
            tries++
            if (inIdx >= 0) {
                val ptsUs = session.frameIndex.toLong() * 1_000_000L / session.fps
                encoder.queueInputBuffer(
                    inIdx,
                    0,
                    0,
                    ptsUs,
                    MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                )
                eosQueued = true
            }
        }
        if (!eosQueued) throw IllegalStateException("视频编码器无法排队 EOS")
        var drained = 0
        while (!drainVideo(session, DEQUEUE_TIMEOUT_US)) {
            drained++
            if (drained > 500) throw IllegalStateException("等待视频编码器 EOS 超时")
        }
        runCatching { encoder.stop() }
        runCatching { encoder.release() }
        session.videoEncoder = null
    }

    /** 把编码器输出排空到 muxer；返回是否已见到 EOS。 */
    private fun drainVideo(session: Session, timeoutUs: Long): Boolean {
        val encoder = session.videoEncoder ?: return true
        val info = MediaCodec.BufferInfo()
        while (true) {
            val outIdx = encoder.dequeueOutputBuffer(info, timeoutUs)
            when {
                outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> return false
                outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    session.videoTrack = session.muxer!!.addTrack(encoder.outputFormat)
                    maybeStartMuxer(session)
                }
                outIdx == MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED -> { /* 已废弃，忽略 */ }
                outIdx >= 0 -> {
                    if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
                        info.size = 0
                    }
                    if (info.size > 0) {
                        val outBuf = encoder.getOutputBuffer(outIdx)!!
                        val data = ByteArray(info.size)
                        outBuf.position(info.offset)
                        outBuf.get(data, 0, info.size)
                        enqueueSample(
                            session = session,
                            video = true,
                            data = data,
                            presentationTimeUs = info.presentationTimeUs,
                            flags = info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME,
                        )
                    }
                    encoder.releaseOutputBuffer(outIdx, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return true
                }
                else -> return false
            }
        }
    }

    // ---------------------------------------------------------------- audio

    private fun encodeAudioClip(
        session: Session,
        path: String,
        startMs: Int,
        endMs: Int,
    ) {
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        var encoder: MediaCodec? = null
        try {
            extractor.setDataSource(path)
            var trackIndex = -1
            var inputFormat: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(i)
                val mime = format.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    trackIndex = i
                    inputFormat = format
                    break
                }
            }
            if (trackIndex < 0) throw IllegalStateException("音频文件没有音轨")
            val sourceFormat = inputFormat ?: throw IllegalStateException("音频文件没有音轨")
            extractor.selectTrack(trackIndex)

            val sourceMime = sourceFormat.getString(MediaFormat.KEY_MIME)!!
            val sampleRate = sourceFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            val channels = sourceFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceIn(1, 2)
            val clipMs = (endMs - startMs).coerceAtLeast(1)
            val targetSamples = (clipMs.toLong() * sampleRate / 1000L).toInt().coerceAtLeast(1)

            // 1) 按解码帧 PTS 精确裁出 [startMs, endMs) 的 PCM（16bit，按声道交织）。
            val pcm = ShortArray(targetSamples * channels)
            var filledSamples = 0
            val dec = MediaCodec.createDecoderByType(sourceMime)
            decoder = dec
            dec.configure(sourceFormat, null, null, 0)
            dec.start()
            extractor.seekTo(startMs * 1000L, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)

            val startUs = startMs * 1000L
            val endUs = endMs * 1000L
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            var guard = 0
            while (!outputDone && filledSamples < targetSamples && guard < 5000) {
                guard++
                if (!inputDone) {
                    val inIdx = dec.dequeueInputBuffer(DEQUEUE_TIMEOUT_US)
                    if (inIdx >= 0) {
                        val inBuf = dec.getInputBuffer(inIdx)!!
                        inBuf.clear()
                        val size = extractor.readSampleData(inBuf, 0)
                        if (size < 0) {
                            dec.queueInputBuffer(
                                inIdx,
                                0,
                                0,
                                0,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                            )
                            inputDone = true
                        } else {
                            val pts = extractor.sampleTime
                            dec.queueInputBuffer(inIdx, 0, size, pts, 0)
                            extractor.advance()
                        }
                    }
                }
                val outIdx = dec.dequeueOutputBuffer(info, DEQUEUE_TIMEOUT_US)
                when {
                    outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> continue
                    outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> continue
                    outIdx == MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED -> continue
                    outIdx >= 0 -> {
                        if (info.size > 0) {
                            val outBuf = dec.getOutputBuffer(outIdx)
                            if (outBuf != null) {
                                outBuf.position(info.offset)
                                outBuf.limit(info.offset + info.size)
                                val shortCount = info.size / 2
                                val shorts = ShortArray(shortCount)
                                outBuf.asShortBuffer().get(shorts)
                                val frames = shortCount / channels
                                val bufferStartUs = info.presentationTimeUs
                                val bufferEndUs =
                                    bufferStartUs + frames * 1_000_000L / sampleRate
                                if (frames > 0 && bufferEndUs > startUs && bufferStartUs < endUs) {
                                    var from = 0
                                    if (bufferStartUs < startUs) {
                                        from = ((startUs - bufferStartUs) * sampleRate /
                                            1_000_000L).toInt()
                                    }
                                    var to = frames
                                    if (bufferEndUs > endUs) {
                                        to = ((endUs - bufferStartUs) * sampleRate /
                                            1_000_000L).toInt()
                                    }
                                    from = from.coerceIn(0, frames)
                                    to = to.coerceIn(from, frames)
                                    val take = minOf(to - from, targetSamples - filledSamples)
                                    if (take > 0) {
                                        System.arraycopy(
                                            shorts,
                                            from * channels,
                                            pcm,
                                            filledSamples * channels,
                                            take * channels,
                                        )
                                        filledSamples += take
                                    }
                                }
                            }
                        }
                        dec.releaseOutputBuffer(outIdx, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                            outputDone = true
                        }
                    }
                }
            }
            runCatching { dec.stop() }
            runCatching { dec.release() }
            decoder = null
            runCatching { extractor.release() }

            // 2) 首尾 120ms 线性淡入淡出（截点不在静音处，防爆音）。
            val fadeSamples = minOf(sampleRate * AUDIO_FADE_MS / 1000, targetSamples / 2)
            for (i in 0 until fadeSamples) {
                val gain = i.toFloat() / fadeSamples
                val head = i * channels
                val tail = (targetSamples - 1 - i) * channels
                for (c in 0 until channels) {
                    pcm[head + c] = (pcm[head + c] * gain).toInt().toShort()
                    pcm[tail + c] = (pcm[tail + c] * gain).toInt().toShort()
                }
            }

            val pcmBuffer = ByteBuffer.allocate(pcm.size * 2).order(ByteOrder.LITTLE_ENDIAN)
            pcmBuffer.asShortBuffer().put(pcm)
            val audioBytes = pcmBuffer.array()
            val bytesPerFrame = 2 * channels

            // 3) 编码 AAC（先攒在内存，全部成功后再挂到 muxer，失败不污染会话）。
            val encoderFormat = MediaFormat.createAudioFormat(AUDIO_MIME, sampleRate, channels).apply {
                setInteger(MediaFormat.KEY_BIT_RATE, 128_000)
                setInteger(
                    MediaFormat.KEY_AAC_PROFILE,
                    MediaCodecInfo.CodecProfileLevel.AACObjectLC,
                )
            }
            val enc = MediaCodec.createEncoderByType(AUDIO_MIME)
            encoder = enc
            enc.configure(encoderFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            enc.start()

            val encoded = mutableListOf<PendingSample>()
            val outInfo = MediaCodec.BufferInfo()
            var offset = 0
            var inputEosQueued = false
            var outputEos = false
            var audioFormat: MediaFormat? = null
            var guard2 = 0
            while (!outputEos && guard2 < 5000) {
                guard2++
                if (!inputEosQueued) {
                    val inIdx = enc.dequeueInputBuffer(DEQUEUE_TIMEOUT_US)
                    if (inIdx >= 0) {
                        val inBuf = enc.getInputBuffer(inIdx)!!
                        inBuf.clear()
                        val remainingBytes = audioBytes.size - offset
                        val ptsUs = offset.toLong() * 1_000_000L / (sampleRate * bytesPerFrame)
                        if (remainingBytes <= 0) {
                            enc.queueInputBuffer(
                                inIdx,
                                0,
                                0,
                                ptsUs,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                            )
                            inputEosQueued = true
                        } else {
                            val toWrite = minOf(inBuf.remaining(), remainingBytes)
                            inBuf.put(audioBytes, offset, toWrite)
                            enc.queueInputBuffer(inIdx, 0, toWrite, ptsUs, 0)
                            offset += toWrite
                        }
                    }
                }
                val outIdx = enc.dequeueOutputBuffer(outInfo, DEQUEUE_TIMEOUT_US)
                when {
                    outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> continue
                    outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        audioFormat = enc.outputFormat
                    }
                    outIdx == MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED -> continue
                    outIdx >= 0 -> {
                        if (outInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
                            outInfo.size = 0
                        }
                        if (outInfo.size > 0) {
                            val outBuf = enc.getOutputBuffer(outIdx)!!
                            val data = ByteArray(outInfo.size)
                            outBuf.position(outInfo.offset)
                            outBuf.get(data, 0, outInfo.size)
                            encoded.add(
                                PendingSample(
                                    video = false,
                                    data = data,
                                    presentationTimeUs = outInfo.presentationTimeUs,
                                    flags = 0,
                                ),
                            )
                        }
                        enc.releaseOutputBuffer(outIdx, false)
                        if (outInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                            outputEos = true
                        }
                    }
                }
            }
            val format = audioFormat ?: throw IllegalStateException("AAC 编码器没有输出格式")
            session.audioTrack = session.muxer!!.addTrack(format)
            session.hasAudio = true
            session.pendingSamples.addAll(encoded)
        } finally {
            runCatching { decoder?.stop() }
            runCatching { decoder?.release() }
            runCatching { encoder?.stop() }
            runCatching { encoder?.release() }
            runCatching { extractor.release() }
        }
    }

    // ---------------------------------------------------------------- muxer

    private fun maybeStartMuxer(session: Session) {
        if (session.muxerStarted) return
        if (session.videoTrack < 0) return
        if (session.hasAudio && session.audioTrack < 0) return
        val muxer = session.muxer ?: return
        muxer.start()
        session.muxerStarted = true
        val pending = session.pendingSamples.sortedBy { it.presentationTimeUs }
        session.pendingSamples.clear()
        for (sample in pending) {
            writeSample(session, sample.video, sample.data, sample.presentationTimeUs, sample.flags)
        }
    }

    private fun enqueueSample(
        session: Session,
        video: Boolean,
        data: ByteArray,
        presentationTimeUs: Long,
        flags: Int,
    ) {
        if (!session.muxerStarted) {
            session.pendingSamples.add(
                PendingSample(video, data, presentationTimeUs, flags),
            )
            return
        }
        writeSample(session, video, data, presentationTimeUs, flags)
    }

    private fun writeSample(
        session: Session,
        video: Boolean,
        data: ByteArray,
        presentationTimeUs: Long,
        flags: Int,
    ) {
        val track = if (video) session.videoTrack else session.audioTrack
        val muxer = session.muxer ?: return
        if (track < 0) return
        val buffer = ByteBuffer.wrap(data)
        val info = MediaCodec.BufferInfo().apply {
            set(0, data.size, presentationTimeUs, flags)
        }
        muxer.writeSampleData(track, buffer, info)
    }

    // ---------------------------------------------------------------- cleanup

    private fun releaseSession(session: Session?) {
        if (session == null) return
        runCatching { session.videoEncoder?.stop() }
        runCatching { session.videoEncoder?.release() }
        session.videoEncoder = null
        runCatching { if (session.muxerStarted) session.muxer?.stop() }
        runCatching { session.muxer?.release() }
        session.muxer = null
        runCatching { session.outputFile.delete() }
    }

    // ---------------------------------------------------------------- color

    private fun isColorFormatSupported(mime: String, desired: Int): Boolean {
        val list = MediaCodecList(MediaCodecList.ALL_CODECS)
        for (info in list.codecInfos) {
            if (!info.isEncoder) continue
            if (info.supportedTypes.none { it.equals(mime, ignoreCase = true) }) continue
            val caps = runCatching { info.getCapabilitiesForType(mime) }.getOrNull() ?: continue
            if (caps.colorFormats.contains(desired)) return true
        }
        return false
    }

    /**
     * RGBA8888 → YUV420 planar（BT.601 limited range），写入 [out]（长度 width*height*3/2，
     * 由会话复用）。口径同 flutter_quick_video_encoder；U/V 只在偶数像素采样（与参考
     * 实现逐字节一致，省掉 3/4 像素的色度运算），并去掉了值域内恒成立的 clamp。
     */
    private fun rgbaToYuv420Planar(
        rgba: ByteArray,
        width: Int,
        height: Int,
        out: ByteArray,
    ) {
        val frameSize = width * height
        var yIndex = 0
        for (j in 0 until height) {
            val rowBase = j * width * 4
            for (i in 0 until width) {
                val p = rowBase + i * 4
                val r = rgba[p].toInt() and 0xFF
                val g = rgba[p + 1].toInt() and 0xFF
                val b = rgba[p + 2].toInt() and 0xFF
                out[yIndex++] = (((66 * r + 129 * g + 25 * b + 128) shr 8) + 16).toByte()
            }
        }
        var uIndex = frameSize
        var vIndex = frameSize + frameSize / 4
        for (j in 0 until height step 2) {
            val rowBase = j * width * 4
            var i = 0
            while (i < width) {
                val p = rowBase + i * 4
                val r = rgba[p].toInt() and 0xFF
                val g = rgba[p + 1].toInt() and 0xFF
                val b = rgba[p + 2].toInt() and 0xFF
                out[uIndex++] =
                    (((-38 * r - 74 * g + 112 * b + 128) shr 8) + 128).toByte()
                out[vIndex++] =
                    (((112 * r - 94 * g - 18 * b + 128) shr 8) + 128).toByte()
                i += 2
            }
        }
    }

    private fun fillImage(image: Image, yuv420: ByteArray, width: Int, height: Int) {
        val planes = image.planes

        val yPlane = planes[0]
        val yBuffer = yPlane.buffer
        val yRowStride = yPlane.rowStride
        val yPixelStride = yPlane.pixelStride
        if (yPixelStride == 1) {
            // 常见布局：逐行整块 put（比逐像素 put(index, byte) 快一个量级）。
            var yOffset = 0
            for (row in 0 until height) {
                yBuffer.position(row * yRowStride)
                yBuffer.put(yuv420, yOffset, width)
                yOffset += width
            }
        } else {
            var yOffset = 0
            for (row in 0 until height) {
                val yPos = row * yRowStride
                for (col in 0 until width) {
                    yBuffer.put(yPos + col * yPixelStride, yuv420[yOffset++])
                }
            }
        }

        val uHeight = height / 2
        val uWidth = width / 2
        val uBase = width * height
        val uPlane = planes[1]
        val uBuffer = uPlane.buffer
        val uRowStride = uPlane.rowStride
        val uPixelStride = uPlane.pixelStride
        if (uPixelStride == 1) {
            var uOffset = uBase
            for (row in 0 until uHeight) {
                uBuffer.position(row * uRowStride)
                uBuffer.put(yuv420, uOffset, uWidth)
                uOffset += uWidth
            }
        } else {
            var uOffset = uBase
            for (row in 0 until uHeight) {
                val uPos = row * uRowStride
                for (col in 0 until uWidth) {
                    uBuffer.put(uPos + col * uPixelStride, yuv420[uOffset++])
                }
            }
        }

        val vPlane = planes[2]
        val vBuffer = vPlane.buffer
        val vRowStride = vPlane.rowStride
        val vPixelStride = vPlane.pixelStride
        val vBase = uBase + uWidth * uHeight
        if (vPixelStride == 1) {
            var vOffset = vBase
            for (row in 0 until uHeight) {
                vBuffer.position(row * vRowStride)
                vBuffer.put(yuv420, vOffset, uWidth)
                vOffset += uWidth
            }
        } else {
            var vOffset = vBase
            for (row in 0 until uHeight) {
                val vPos = row * vRowStride
                for (col in 0 until uWidth) {
                    vBuffer.put(vPos + col * vPixelStride, yuv420[vOffset++])
                }
            }
        }
    }
}