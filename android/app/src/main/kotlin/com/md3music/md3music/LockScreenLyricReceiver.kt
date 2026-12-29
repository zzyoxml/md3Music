package com.md3music.md3music

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/// 锁屏歌词启动广播：屏幕熄灭（锁屏）时，若「锁屏歌词」开关开启且
/// 正在播放，则拉起 LockScreenLyricActivity 覆盖在锁屏上方。
///
/// 注意：本 App 已申请 SYSTEM_ALERT_WINDOW 权限（悬浮窗），
/// 在 Android 10+ 后台启动 Activity 限制下仍可正常拉起。
class LockScreenLyricReceiver(
    /// 屏幕亮灭转发回调（P0-1 全局屏态）：无论锁屏歌词开关 / 播放态如何都先通知 Dart。
    private val onScreenState: ((Boolean) -> Unit)? = null,
) : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        try {
            handle(context, intent)
        } catch (t: Throwable) {
            // 系统受保护广播的分发入口：任何未捕获异常都会直接打死整个进程，
            // 这里统一兜底并留全量状态，便于任何 ROM 差异取证。
            android.util.Log.e(
                "LockScreenLyric",
                "onReceive crashed action=${intent?.action} " +
                    "isNowPlaying=${AudioPlaybackService.isNowPlaying} " +
                    "keyguardLocked=${LockScreenLyricActivity.isKeyguardLockedPublic(context)}",
                t,
            )
        }
    }

    private fun handle(context: Context, intent: Intent?) {
        val action = intent?.action
        // 熄屏（准备锁屏）或亮屏（在锁屏上显示）都触发，双保险
        if (action != Intent.ACTION_SCREEN_OFF && action != Intent.ACTION_SCREEN_ON) return
        onScreenState?.invoke(action == Intent.ACTION_SCREEN_ON)
        android.util.Log.i("LockScreenLyric",
            "$action received, isNowPlaying=${AudioPlaybackService.isNowPlaying}")
        if (!AudioPlaybackService.isNowPlaying) return

        // 读 FlutterSharedPreferences 中的 flutter.settings_lock_screen_lyric_enabled
        //（SharedPreferences 写入在 Flutter 端，key 带 flutter. 前缀）
        val enabled = try {
            context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                .getBoolean("flutter.settings_lock_screen_lyric_enabled", false)
        } catch (_: Exception) {
            false
        }
        android.util.Log.i("LockScreenLyric", "$action: lockScreenLyricEnabled=$enabled")
        if (enabled) {
            // 亮屏路径要求「确实在锁屏」才拉起：否则点亮屏幕（App 在前台播放）时
            // 这层可触控全屏窗口会盖住 App。熄屏路径不校验（见 start 的注释）。
            LockScreenLyricActivity.start(
                context,
                requireLocked = action == Intent.ACTION_SCREEN_ON,
            )
        }
    }
}
