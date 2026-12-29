package com.md3music.md3music

import android.content.Context
import io.flutter.plugin.common.MethodCall

/**
 * P0-3：`floating_lyric` 通道中与 [FloatingLyricService] 交互的前台 / 无头共用逻辑。
 *
 * MainActivity 与 AudioPlaybackService 各自在不同 FlutterEngine 上注册同名通道，
 * 这里统一收敛成同一套同进程直调：
 * - 服务实例存活时直接调 [FloatingLyricService.instance] 的 handle* 入口，省掉
 *   startService(Intent) 的 AMS IPC、Parcel 编解码与 onStartCommand 调度；
 * - 实例为 null（桌面歌词窗口未开启 / 权限被撤销）时，高频推词、进度、播放态
 *   安全丢弃，绝不拉起空服务；
 * - 逐字 words 直接从 Dart 传来的 List<Map> 转 [WordTiming]，省掉 JSON 编解码。
 */
internal object FloatingLyricChannel {
    fun applyUpdateLyric(call: MethodCall) {
        val svc = FloatingLyricService.instance ?: return
        svc.handleUpdateLyric(
            lyric = call.argument<String>("lyric") ?: "",
            nextLyric = call.argument<String>("nextLyric") ?: "",
            placeholder = call.argument<String>("placeholder") ?: "",
            words = parseChannelWords(call.argument<Any?>("words")),
            basePosMs = (call.argument<Any?>("positionMs") as? Number)?.toLong() ?: 0L,
        )
    }

    fun applyUpdateProgress(call: MethodCall) {
        val svc = FloatingLyricService.instance ?: return
        svc.handleUpdateProgress(
            pos = (call.argument<Any?>("position") as? Number)?.toLong() ?: 0L,
            dur = (call.argument<Any?>("duration") as? Number)?.toLong() ?: 0L,
        )
    }

    fun applySetPlaying(call: MethodCall) {
        FloatingLyricService.instance?.handleSetPlaying(
            call.argument<Boolean>("isPlaying") ?: false
        )
    }

    fun applyDesktopConfig(call: MethodCall) {
        val svc = FloatingLyricService.instance ?: return
        svc.handleSetConfig(
            call.argument<Double>(FloatingLyricService.EXTRA_FONT_SIZE)?.toFloat(),
            call.argument<Double>(FloatingLyricService.EXTRA_DISPLAY_SCALE)?.toFloat(),
            call.argument<Boolean>(FloatingLyricService.EXTRA_DOUBLE_LINE),
            (call.argument<Any?>(FloatingLyricService.EXTRA_OPACITY) as? Number)?.toInt(),
            call.argument<Boolean>(FloatingLyricService.EXTRA_LOCKED),
            call.argument<Boolean>(FloatingLyricService.EXTRA_ALLOW_HORIZONTAL_MOVE),
            (call.argument<Any?>(FloatingLyricService.EXTRA_GRADIENT_START) as? Number)?.toInt(),
            (call.argument<Any?>(FloatingLyricService.EXTRA_GRADIENT_END) as? Number)?.toInt(),
            (call.argument<Any?>(FloatingLyricService.EXTRA_UNPLAYED_COLOR) as? Number)?.toInt(),
            (call.argument<Any?>(FloatingLyricService.EXTRA_COLOR_MODE) as? Number)?.toInt(),
            (call.argument<Any?>(FloatingLyricService.EXTRA_PRESET_INDEX) as? Number)?.toInt(),
            (call.argument<Any?>(FloatingLyricService.EXTRA_CUSTOM_GRAD_START) as? Number)?.toInt(),
            (call.argument<Any?>(FloatingLyricService.EXTRA_CUSTOM_GRAD_END) as? Number)?.toInt(),
            (call.argument<Any?>(FloatingLyricService.EXTRA_CUSTOM_UNPLAYED) as? Number)?.toInt(),
            call.argument<Double>(FloatingLyricService.EXTRA_STATUS_FONT_DP)?.toFloat(),
            (call.argument<Any?>(FloatingLyricService.EXTRA_STATUS_PORTRAIT_WIDTH_PERCENT) as? Number)?.toInt(),
            (call.argument<Any?>(FloatingLyricService.EXTRA_STATUS_LANDSCAPE_WIDTH_PERCENT) as? Number)?.toInt(),
        )
    }

    /** 返回是否切换成功；实例不在时沿用既有「视为成功并落偏好」口径。 */
    fun applyStatusBarMode(context: Context, enabled: Boolean): Boolean {
        val ok = FloatingLyricService.instance?.handleSetStatusBarMode(enabled) ?: true
        if (ok) {
            context.getSharedPreferences(FloatingLyricService.PREFS_STATUS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putBoolean(FloatingLyricService.KEY_STATUS_MODE, enabled)
                .apply()
        }
        return ok
    }

    /**
     * 直接停掉同进程运行中的服务。
     * 返回 false 表示实例不在：调用方保留 Intent 兜底（可能仍有排队中的启动 Intent
     * 需要 ACTION_STOP 抵消，不能直接丢弃）。
     */
    fun stopRunningService(): Boolean {
        val svc = FloatingLyricService.instance ?: return false
        svc.stopSelf()
        return true
    }
}

/**
 * 把 MethodChannel 解码出的 `List<Map>`（`[{"t":文本,"s":起始ms,"d":时长ms}]`）
 * 直接转换为原生逐字时间轴，避免 MainActivity 先 JSONArray.toString() 再由
 * FloatingLyricService 解析回来的二次编解码。非法项跳过（对齐 parseWords 失败回退空）。
 */
internal fun parseChannelWords(raw: Any?): List<WordTiming> {
    val list = raw as? List<*> ?: return emptyList()
    val out = ArrayList<WordTiming>(list.size)
    for (item in list) {
        val map = item as? Map<*, *> ?: continue
        val text = map["t"] as? String ?: continue
        val start = (map["s"] as? Number)?.toLong() ?: 0L
        val dur = (map["d"] as? Number)?.toLong() ?: 0L
        out.add(WordTiming(text, start, dur))
    }
    return out
}