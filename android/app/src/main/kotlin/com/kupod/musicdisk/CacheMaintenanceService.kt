package com.kupod.musicdisk

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.media.AudioManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.github.dart_lang.jni.JniPlugin
import com.github.dart_lang.jni_flutter.JniFlutterPlugin
import com.tekartik.sqflite.SqflitePlugin
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.sharedpreferences.SharedPreferencesPlugin
import java.util.concurrent.Executors

/**
 * 快取維護排程：清過期的非固化歌曲，並計算固化歌曲與本地歌曲的響度。
 *
 * 兩個工作共用同一套 Dart 邏輯：充電且閒置時處理全部；只在充電時僅處理逾期項目，
 * 逾期與否由 Dart 端判斷。
 */
class CacheMaintenanceService : JobService() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private var params: JobParameters? = null
    private var channel: MethodChannel? = null
    private var ownEngine: FlutterEngine? = null

    override fun onStartJob(job: JobParameters): Boolean {
        // 兩個工作可能同時符合條件，做一次就夠。
        if (params != null) return false
        val idle = job.jobId == JOB_IDLE
        params = job
        active = this
        if (idle && (getSystemService(AUDIO_SERVICE) as AudioManager).isMusicActive) {
            // 熄屏聽歌也算使用中，等下一次閒置。必須先返回 true 才能回報重排。
            mainHandler.post { finish(reschedule = true) }
            return true
        }
        LoudnessFileAnalyzer.cancelled = false
        try {
            val appEngine = FlutterEngineCache.getInstance().get(APP_ENGINE)
                ?.takeIf { it.dartExecutor.isExecutingDart }
            if (appEngine != null) {
                run(MethodChannel(appEngine.dartExecutor.binaryMessenger, CHANNEL), idle)
            } else {
                startOwnEngine(idle)
            }
        } catch (t: Throwable) {
            Log.w(TAG, "maintenance start failed", t)
            mainHandler.post { finish(reschedule = true) }
        }
        return true
    }

    override fun onStopJob(job: JobParameters): Boolean {
        if (job.jobId != params?.jobId) return false
        stopWork()
        params = null
        return true
    }

    override fun onDestroy() {
        stopWork()
        params = null
        if (active === this) active = null
        super.onDestroy()
    }

    /** 只註冊讀寫資料庫需要的外掛，避免另起一套播放器與媒體會話。 */
    private fun startOwnEngine(idle: Boolean) {
        val engine = FlutterEngine(applicationContext, null, false)
        ownEngine = engine
        engine.plugins.add(JniPlugin())
        engine.plugins.add(JniFlutterPlugin())
        engine.plugins.add(SharedPreferencesPlugin())
        engine.plugins.add(SqflitePlugin())
        AutomixAnalysisPlugin(applicationContext).register(engine)
        registerChannel(applicationContext, engine) { ready ->
            if (ownEngine === engine) run(ready, idle)
        }
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(
                FlutterInjector.instance().flutterLoader().findAppBundlePath(),
                DART_LIBRARY,
                DART_FUNCTION,
            )
        )
    }

    private fun run(target: MethodChannel, idle: Boolean) {
        channel = target
        val job = params
        target.invokeMethod("run", idle, object : MethodChannel.Result {
            override fun success(result: Any?) = done(job, reschedule = false)

            override fun error(code: String, message: String?, details: Any?) {
                Log.w(TAG, "maintenance failed: $code $message")
                done(job, reschedule = true)
            }

            // 主引擎還在啟動、尚未掛上處理器。
            override fun notImplemented() = done(job, reschedule = true)
        })
    }

    private fun done(job: JobParameters?, reschedule: Boolean) {
        if (job != null && params === job) finish(reschedule)
    }

    private fun finish(reschedule: Boolean) {
        val job = params ?: return
        params = null
        stopWork()
        jobFinished(job, reschedule)
    }

    private fun stopWork() {
        // 順序不可對調：Dart 要先知道是叫停，才不會把中斷的歌記成無法解碼。
        channel?.invokeMethod("stop", null)
        channel = null
        LoudnessFileAnalyzer.cancelled = true
        val engine = ownEngine ?: return
        ownEngine = null
        // 留時間讓進行中的資料庫寫入完成。
        mainHandler.postDelayed({ engine.destroy() }, ENGINE_CLOSE_DELAY_MS)
    }

    companion object {
        private const val TAG = "CacheMaintenance"
        private const val CHANNEL = "com.kupod.musicdisk/cache_maintenance"
        private const val APP_ENGINE = "kupod_musicdisk_engine"
        private const val DART_LIBRARY =
            "package:kupod_musicdisk/core/services/cache/cache_maintenance.dart"
        private const val DART_FUNCTION = "cacheMaintenanceMain"
        private const val JOB_IDLE = 7301
        private const val JOB_OVERDUE = 7302
        private const val PERIOD_MS = 6 * 60 * 60 * 1000L
        private const val ENGINE_CLOSE_DELAY_MS = 1500L

        private val queryExecutor = Executors.newSingleThreadExecutor()
        private var active: CacheMaintenanceService? = null

        /** App 引擎建立時呼叫：接管背景引擎的工作，並確保排程存在。 */
        fun attach(context: Context, engine: FlutterEngine) {
            active?.takeIf { it.ownEngine != null }?.finish(reschedule = true)
            registerChannel(context, engine, null)
            runCatching { schedule(context) }
                .onFailure { Log.w(TAG, "schedule failed", it) }
        }

        private fun schedule(context: Context) {
            val scheduler = context.getSystemService(JobScheduler::class.java)
            for (id in intArrayOf(JOB_IDLE, JOB_OVERDUE)) {
                // 重複排程會讓週期從頭計算，已存在就不動。
                if (scheduler.getPendingJob(id) != null) continue
                scheduler.schedule(
                    JobInfo.Builder(
                        id, ComponentName(context, CacheMaintenanceService::class.java))
                        .setRequiresCharging(true)
                        .setRequiresDeviceIdle(id == JOB_IDLE)
                        .setPeriodic(PERIOD_MS)
                        .setPersisted(true)
                        .build()
                )
            }
        }

        private fun registerChannel(
            context: Context,
            engine: FlutterEngine,
            onReady: ((MethodChannel) -> Unit)?,
        ) {
            val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
            val handler = Handler(Looper.getMainLooper())
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "ready" -> {
                        result.success(null)
                        onReady?.invoke(channel)
                    }
                    "contentSignature" -> {
                        val uri = call.argument<String>("uri")
                        queryExecutor.execute {
                            val value = uri?.let { contentSignature(context, it) }
                            handler.post { result.success(value) }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }

        /** 大小與修改時間；MediaStore 與檔案選擇器的欄位名稱不同，有哪個用哪個。 */
        private fun contentSignature(context: Context, uri: String): String? = runCatching {
            context.contentResolver.query(Uri.parse(uri), null, null, null, null)?.use { c ->
                if (!c.moveToFirst()) return@use null
                fun read(name: String): String? =
                    c.getColumnIndex(name).takeIf { it >= 0 }?.let { c.getString(it) }
                "${read("_size")}:${read("date_modified") ?: read("last_modified")}"
            }
        }.getOrNull()
    }
}
