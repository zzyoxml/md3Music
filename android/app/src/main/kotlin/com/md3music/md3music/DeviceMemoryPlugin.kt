package com.md3music.md3music

import android.app.ActivityManager
import android.content.Context
import android.os.Build
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 读取设备物理内存信息，供 Dart 判定低内存设备（RAM < 2GB 档位）。
 *
 * 口径见 lib/core/services/device_memory_info.dart：Android 的 totalMem 为内核 MemTotal，
 * 已扣内核/硬件保留，2GB 机型通常上报 1.7~1.8 GiB，1.5GB 及以下机型上报 <= ~1.4 GiB。
 */
class DeviceMemoryPlugin(private val context: Context) {
    companion object {
        private const val CHANNEL = "com.md3music.md3music/device_memory"
    }

    fun register(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "getMemoryInfo") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val info = runCatching {
                    val am = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                    val mi = ActivityManager.MemoryInfo()
                    am.getMemoryInfo(mi)
                    mapOf(
                        "totalMemBytes" to mi.totalMem,
                        "isLowRamDevice" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.KITKAT && am.isLowRamDevice),
                        "memoryClass" to am.memoryClass,
                    )
                }.getOrNull()
                if (info != null) {
                    result.success(info)
                } else {
                    result.error("UNAVAILABLE", "ActivityManager 不可用", null)
                }
            }
    }
}
