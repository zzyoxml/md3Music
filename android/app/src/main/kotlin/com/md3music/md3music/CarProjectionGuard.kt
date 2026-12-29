package com.md3music.md3music

import android.content.Context
import android.hardware.display.DisplayManager
import android.os.Handler
import android.os.Looper
import android.view.Display
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel

/**
 * 车机投屏连接态原生监听（设置 → 车机模式 → 「投屏断连自动暂停」）。
 *
 * <p>连接判据与 [MD3MusicMediaSessionService] 连车唤醒、卡片深链同源：存在任一非默认屏
 * （`displayId != DEFAULT_DISPLAY` 的投屏虚拟屏，覆盖 CarWith / Jovi InCar / 车机互联投屏）。
 * 用 `DisplayManager.DisplayListener` 事件驱动而非轮询：断连/重连即时回调，平时零耗电。
 *
 * <p>原生只负责「推连接变化 + 回应当前状态查询」，不在原生直接 pause 播放器——暂停/续播
 * 统一由 Dart 调 PlayerProvider 完成，保证媒体会话、通知与进度状态不撕裂（与
 * handleCarPowerSignal 注释同一教训）。Listener 按 applicationContext 进程级注册一次，
 * 前台服务因暂停超时被拆后不随服务销毁，下车一段时间再重连车机仍能收到恢复事件。
 */
object CarProjectionGuard {

    const val CHANNEL = "com.md3music.md3music/car_projection_guard"
    private const val METHOD_GET_STATE = "getProjectionConnected"
    private const val METHOD_ON_CHANGED = "onProjectionChanged"

    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var started = false
    private var displayManager: DisplayManager? = null
    private var lastProjected: Boolean? = null

    fun isProjected(context: Context): Boolean = try {
        isProjectedFrom(context.getSystemService(DisplayManager::class.java))
    } catch (_: Throwable) {
        false
    }

    private fun isProjectedFrom(dm: DisplayManager?): Boolean = try {
        dm?.displays?.any { it.displayId != Display.DEFAULT_DISPLAY } == true
    } catch (_: Throwable) {
        false
    }

    @Synchronized
    fun start(context: Context) {
        if (started) return
        val dm = context.applicationContext?.getSystemService(DisplayManager::class.java)
            ?: context.getSystemService(DisplayManager::class.java) ?: return
        lastProjected = isProjectedFrom(dm)
        val cb = object : DisplayManager.DisplayListener {
            override fun onDisplayAdded(displayId: Int) = publishIfChanged()
            override fun onDisplayRemoved(displayId: Int) = publishIfChanged()
            override fun onDisplayChanged(displayId: Int) = publishIfChanged()
        }
        try {
            dm.registerDisplayListener(cb, mainHandler)
            displayManager = dm
            started = true
            RingLog.i("CarProjection", "display listener registered, projected=$lastProjected")
        } catch (t: Throwable) {
            RingLog.w("CarProjection", "registerDisplayListener failed: ${t.message}")
        }
    }

    /** 给指定引擎注册通道并确保监听已启动（前台/headless 引擎各注册各的 handler）。 */
    fun register(engine: FlutterEngine, context: Context) {
        val appContext = context.applicationContext ?: context
        start(appContext)
        try {
            MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
                .setMethodCallHandler { call, result ->
                    if (call.method == METHOD_GET_STATE) {
                        val now = isProjected(appContext)
                        lastProjected = now
                        result.success(now)
                    } else {
                        result.notImplemented()
                    }
                }
        } catch (t: Throwable) {
            RingLog.w("CarProjection", "channel register failed: ${t.message}")
        }
    }

    private fun publishIfChanged() {
        val now = isProjectedFrom(displayManager)
        if (lastProjected == now) return
        lastProjected = now
        RingLog.i("CarProjection", "projected display changed → connected=$now")
        mainHandler.post {
            val engine = FlutterEngineCache.getInstance().get("md3music_engine") ?: return@post
            if (!engine.dartExecutor.isExecutingDart()) return@post
            try {
                MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
                    .invokeMethod(METHOD_ON_CHANGED, now)
            } catch (t: Throwable) {
                RingLog.w("CarProjection", "push onProjectionChanged failed: ${t.message}")
            }
        }
    }
}
