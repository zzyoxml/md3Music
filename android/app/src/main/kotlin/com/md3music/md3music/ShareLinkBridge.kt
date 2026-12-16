package com.md3music.md3music

import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 歌曲分享链接桥接：`md3music://song/<hash>?…` 深链 → 拉起应用消费分享的歌曲。
 *
 * 与 [ExternalMediaBridge] 同一套已验证模式：
 * 1. MainActivity 的 onCreate/onNewIntent 把 intent 交给 [onIntent]；
 * 2. 命中的 URI 原样存 pending 并立即尝试推送给 Dart（onShareLink）；
 *    引擎未就绪（冷启动早期）则推送静默失败，由 Dart 通过
 *    takePendingShareLink 拉取——推送不清 pending，拉取才清，Dart 侧另有
 *    5 秒去重窗口兜底 push/pull 双端送达。
 *
 * URI 的解析与校验在 Dart 侧（lib/core/services/song_share_link.dart）做，
 * 原生层只按 scheme/host 过滤，避免两处规则漂移。
 */
object ShareLinkBridge {
    private const val TAG = "ShareLinkBridge"
    const val CHANNEL_NAME = "com.md3music.md3music/share_link"
    private const val SHARE_SCHEME = "md3music"
    private const val SHARE_HOST_SONG = "song"

    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var pendingUri: String? = null

    private var channel: MethodChannel? = null

    /** MainActivity.configureFlutterEngine 调用：注册通道，若已有 pending 补推一次。 */
    fun registerChannel(flutterEngine: FlutterEngine) {
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "takePendingShareLink" -> {
                    val uri = pendingUri
                    if (uri != null) {
                        pendingUri = null
                        result.success(uri)
                    } else {
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }
        channel = ch
        pushPending()
    }

    /** MainActivity.onCreate/onNewIntent 调用；只处理 VIEW + md3music://song/… */
    fun onIntent(intent: Intent?) {
        if (intent == null || intent.action != Intent.ACTION_VIEW) return
        val uri = intent.data ?: return
        if (!SHARE_SCHEME.equals(uri.scheme, ignoreCase = true)) return
        if (!SHARE_HOST_SONG.equals(uri.host, ignoreCase = true)) return
        Log.i(TAG, "收到歌曲分享链接: $uri")
        pendingUri = uri.toString()
        pushPending()
    }

    /** 主线程推送；通道未就绪时静默放弃（保留 pending，等 Dart takePendingShareLink 拉取）。 */
    private fun pushPending() {
        mainHandler.post {
            val uri = pendingUri ?: return@post
            val ch = channel ?: return@post
            try {
                ch.invokeMethod("onShareLink", uri)
                Log.i(TAG, "已推送歌曲分享链接给 Dart: $uri")
            } catch (t: Throwable) {
                Log.w(TAG, "推送失败，等待 Dart takePendingShareLink: ${t.message}")
            }
        }
    }
}
