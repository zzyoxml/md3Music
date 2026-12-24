package com.md3music.md3music

import android.content.Context
import android.os.PowerManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 全局屏幕亮灭 / 悬浮窗运行状态 → Dart 通道桥（P0-1）。
 *
 * 屏幕状态不再依赖 FloatingLyricService 的私有广播（未开悬浮窗时收不到）；
 * AudioPlaybackService 的锁屏广播接收器也会转发一次，Dart 侧按幂等处理。
 * 通道名与 Dart `MediaNotificationService._channel` 一致。
 */
internal object ScreenStateBridge {
    const val CHANNEL = "com.md3music.md3music/floating_lyric"

    fun dispatchScreenState(engine: FlutterEngine?, screenOn: Boolean) {
        dispatch(engine, "screenStateChanged", mapOf("on" to screenOn))
    }

    fun dispatchFloatingRunningChanged(engine: FlutterEngine?, running: Boolean) {
        dispatch(engine, "floatingRunningChanged", mapOf("running" to running))
    }

    fun isScreenOn(context: Context): Boolean {
        return try {
            val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
            pm?.isInteractive ?: true
        } catch (_: Throwable) {
            true
        }
    }

    private fun dispatch(engine: FlutterEngine?, method: String, args: Any?) {
        if (engine == null) return
        try {
            MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
                .invokeMethod(method, args)
        } catch (_: Throwable) {}
    }
}