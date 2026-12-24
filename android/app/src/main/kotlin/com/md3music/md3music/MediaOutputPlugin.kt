package com.md3music.md3music

import android.content.Context
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 系统播控面板（输出切换器）通道。
 *
 * 真正的 ROM 适配与唤起逻辑在 [SystemMediaControlResolver]：
 * 小米走妙播详情页、三星走 MediaActivity，其余 ROM 按 SDK 分档走 AOSP
 * 输出切换器 / SystemUI 弹窗 / 设置面板，厂商入口失败时自动回退。
 * 这里只做 MethodChannel 转发与异常兜底。
 *
 * **不提供"当前输出设备名"**：`AudioManager.getDevices` 只给可用列表（不说明
 * 选中哪个、顺序也不保证），`MediaRouter2` 的系统路由在部分 ROM 上又滞后，
 * 两版试下来都会出现"连着蓝牙却显示本机"。面板因此只展示确定能操作的东西
 * （音量 + 系统面板入口），真实输出由系统面板如实呈现。
 *
 * 方法都只读且幂等：重复注册同一引擎只是替换 handler，Activity 重建无需显式 cleanup。
 */
class MediaOutputPlugin(private val context: Context) {

    private var channel: MethodChannel? = null

    fun register(engine: FlutterEngine) {
        channel = MethodChannel(
            engine.dartExecutor.binaryMessenger,
            CHANNEL,
        ).also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    // 当前 ROM / 系统版本下是否存在可用的系统播控入口（false 时 Dart 隐藏入口）。
                    "isSwitcherSupported" -> result.success(
                        runCatching { SystemMediaControlResolver.isSupported(context) }
                            .getOrElse {
                                Log.w(TAG, "isSupported 失败：$it")
                                false
                            }
                    )
                    // 唤起系统播控面板；false = 不可用 / 系统拒绝 / 不在前台，Dart 侧给用户提示。
                    "showSystemOutputSwitcher" -> result.success(
                        runCatching { SystemMediaControlResolver.open(context) }
                            .getOrElse {
                                Log.w(TAG, "open 失败：$it")
                                false
                            }
                    )
                    else -> result.notImplemented()
                }
            }
        }
    }

    private companion object {
        const val CHANNEL = "com.md3music.md3music/media_output"
        const val TAG = "MediaOutput"
    }
}
