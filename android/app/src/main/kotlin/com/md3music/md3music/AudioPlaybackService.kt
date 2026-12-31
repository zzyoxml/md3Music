package com.md3music.md3music

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.ComponentCallbacks2
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.ServiceConnection
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.os.Handler
import android.os.Looper
import android.graphics.Typeface
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import android.support.v4.media.session.PlaybackStateCompat
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.media3.session.legacy.MediaBrowserCompat
import androidx.media3.session.legacy.MediaDescriptionCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import com.ryanheise.just_audio.AudioPlayer
import io.flutter.plugins.GeneratedPluginRegistrant
import io.github.proify.lyricon.provider.ConnectionListener
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Semaphore
import java.util.concurrent.ThreadFactory
import java.util.concurrent.TimeUnit
import io.github.proify.lyricon.provider.LyriconFactory
import io.github.proify.lyricon.provider.LyriconProvider
import io.github.proify.lyricon.lyric.model.LyricWord
import io.github.proify.lyricon.lyric.model.RichLyricLine
import io.github.proify.lyricon.lyric.model.Song

class AudioPlaybackService : Service() {
    companion object {
        // 保活通知专用频道：以最低重要度静默显示，用户可长按进入系统通知设置关闭。
        // 通知对象常驻支撑 startForeground，避免服务被系统降级（DETACH 方案已废弃）。
        private const val LEGACY_KEEPALIVE_CHANNEL_ID = "md3music_keepalive"
        const val KEEPALIVE_CHANNEL_ID = "md3music_keepalive_v2"
        const val KEEPALIVE_NOTIFICATION_TEXT = "前台保活增强歌曲留存，长按至系统通知设置关闭"
        const val NOTIFICATION_ID = 1002
        // 桌面歌词关闭后通知播放服务立即确认前台保活状态
        const val ACTION_REFRESH_FOREGROUND = "com.md3music.md3music.REFRESH_FOREGROUND"
        const val ACTION_PREV = "com.md3music.md3music.ACTION_PREV"
        const val ACTION_PLAY_PAUSE = "com.md3music.md3music.ACTION_PLAY_PAUSE"
        const val ACTION_PAUSE = "com.md3music.md3music.ACTION_PAUSE"
        const val ACTION_NEXT = "com.md3music.md3music.ACTION_NEXT"
        const val ACTION_STOP = "com.md3music.md3music.ACTION_STOP"
        const val ACTION_TOGGLE_DESKTOP_LYRIC = "com.md3music.md3music.ACTION_TOGGLE_DESKTOP_LYRIC"
        const val ACTION_TOGGLE_FAVORITE = "com.md3music.md3music.ACTION_TOGGLE_FAVORITE"
        // 蓝牙歌词兼容通道；不得再改写 SystemUI 共用 MediaSession 的 TITLE/ARTIST。
        const val ACTION_UPDATE_BT_LYRIC = "com.md3music.md3music.ACTION_UPDATE_BT_LYRIC"
        const val ACTION_SET_BT_LYRIC_ENABLED = "com.md3music.md3music.ACTION_SET_BT_LYRIC_ENABLED"
        const val EXTRA_TITLE = "title"
        const val EXTRA_MEDIA_ID = "mediaId"
        const val EXTRA_ARTIST = "artist"
        const val EXTRA_ART_URL = "artUrl"
        const val EXTRA_FALLBACK_FILE_PATH = "fallbackFilePath"
        const val EXTRA_IS_PLAYING = "isPlaying"
        const val EXTRA_POSITION = "position"
        const val EXTRA_DURATION = "duration"
        const val EXTRA_DESKTOP_LYRIC_ENABLED = "desktopLyricEnabled"
        const val EXTRA_IS_FAVORITED = "isFavorited"
        const val EXTRA_BT_LYRIC_TEXT = "btLyricText"
        const val EXTRA_BT_LYRIC_ENABLED = "btLyricEnabled"
        // 适配 CarWith：车机投屏逐句歌词通道（小米 CarWith / Jovi InCar）。
        // 名字逐字锁定：成品验收按字符串常量在 classes.dex 里回读这些串。
        const val ACTION_UPDATE_CAR_LYRIC = "com.md3music.md3music.ACTION_UPDATE_CAR_LYRIC"
        const val EXTRA_CAR_LYRIC_TEXT = "carLyricText"
        const val EXTRA_CAR_LYRIC_ENABLED = "carLyricEnabled"
        // LyricInfo 歌词转发：通过 MediaSession 元数据 extras.lyricInfo 发布整首歌词
        const val ACTION_UPDATE_LYRIC_INFO = "com.md3music.md3music.ACTION_UPDATE_LYRIC_INFO"
        const val EXTRA_LYRIC_INFO = "lyricInfo"
        const val EXTRA_HAS_LYRIC_TRANSLATION = "hasLyricTranslation"
        const val EXTRA_LYRIC_SESSION_GENERATION = "lyricSessionGeneration"
        // 桌面小组件按钮动作（由 MusicWidgetProvider 转发）
        const val ACTION_WIDGET_PLAY_PAUSE = "com.md3music.md3music.ACTION_WIDGET_PLAY_PAUSE"
        const val ACTION_WIDGET_NEXT = "com.md3music.md3music.ACTION_WIDGET_NEXT"
        // 概念版 4×1 小组件的播放模式键（由 ConceptWidgetProvider 转发）
        const val ACTION_WIDGET_CYCLE_PLAY_MODE = "com.md3music.md3music.ACTION_WIDGET_CYCLE_PLAY_MODE"
        // 私人FM桌面小组件按钮动作（由 PersonalFmWidgetProvider 转发）
        const val ACTION_WIDGET_FM_PLAY_PAUSE = "com.md3music.md3music.ACTION_FM_WIDGET_PLAY_PAUSE"
        const val ACTION_WIDGET_FM_TOGGLE_FAVORITE = "com.md3music.md3music.ACTION_FM_WIDGET_TOGGLE_FAVORITE"
        const val ACTION_WIDGET_FM_SELECT_STATION = "com.md3music.md3music.ACTION_FM_WIDGET_SELECT_STATION"
        const val ACTION_WIDGET_FM_OPEN_TRACK = "com.md3music.md3music.ACTION_FM_WIDGET_OPEN_TRACK"
        // 小部件封面点击：拉起 app 并打开播放器页
        const val ACTION_WIDGET_FM_OPEN_PLAYER = "com.md3music.md3music.ACTION_FM_WIDGET_OPEN_PLAYER"
        // FM 小部件动作参数（档位下标 / 歌曲 hash）
        const val EXTRA_FM_ACTION_STATION_INDEX = "action_station_index"
        const val EXTRA_FM_ACTION_TRACK_HASH = "action_track_hash"
        // 线控耳机媒体键（由 MediaButtonReceiver 转发，唤醒播放）
        const val ACTION_MEDIA_BUTTON = "com.md3music.md3music.ACTION_MEDIA_BUTTON"
        const val EXTRA_MEDIA_COMMAND = "mediaCommand"
        /** MD3Music fork v21：唤醒来源标记——"car"=车机绑定触发（放开媒体会话创建） */
        const val EXTRA_WAKE_ORIGIN = "wakeOrigin"
        // MD3Music fork v40：原子随身听列表项点播（MSS 的 playFromMediaId 钩子转发进来）
        const val ACTION_VIVO_MIX_PLAY = "com.md3music.md3music.ACTION_VIVO_MIX_PLAY"
        const val EXTRA_VIVO_MIX_MEDIA_ID = "vivoMixMediaId"
        // MD3Music fork v45：原子随身听循环模式切换（MSS PLAY_MODE intent 转发进来）
        const val ACTION_VIVO_MIX_PLAY_MODE = "com.md3music.md3music.ACTION_VIVO_MIX_PLAY_MODE"
        const val EXTRA_VIVO_MIX_PLAY_MODE = "vivoMixPlayMode"
        // MD3Music fork v66：车机语音点歌（MSS 的 playFromSearch 钩子转发进来）
        const val ACTION_PLAY_FROM_SEARCH = "com.md3music.md3music.ACTION_PLAY_FROM_SEARCH"
        const val EXTRA_SEARCH_QUERY = "searchQuery"
        // MD3Music fork v67：legacy browse 搜索（候选列表）与候选项回播
        const val ACTION_BROWSE_SEARCH = "com.md3music.md3music.ACTION_BROWSE_SEARCH"
        const val EXTRA_SEARCH_REQUEST_ID = "searchRequestId"
        const val ACTION_SEARCH_ITEM_PLAY = "com.md3music.md3music.ACTION_SEARCH_ITEM_PLAY"
        const val EXTRA_SEARCH_ITEM_PAYLOAD = "searchItemPayload"
        const val EXTRA_SEARCH_ITEM_EXPIRED = "searchItemExpired"
        // 2026-12-21（方案 B）：调用方用 startForegroundService() 拉起本服务时写入。
        // 带此标记的 onStartCommand 必须履行一次 startForeground()（见
        // satisfyForegroundStartContract），否则系统按 ForegroundServiceDidNotStartInTime
        // 拆服务并在主线程抛 RemoteServiceException（2026-12-21 当天 4 次闪退的根因）。
        const val EXTRA_FOREGROUND_START_REQUEST = "md3ExtraForegroundStartRequest"

        /**
         * 车机下电暂停开关的 SharedPreferences key。
         * Dart 侧对应 SettingsRepository._keyCarModePowerOffPause
         * （settings_car_mode_power_off_pause），Flutter 插件写入时自动加 `flutter.` 前缀。
         */
        private const val PREF_CAR_POWER_OFF_PAUSE =
            "flutter.settings_car_mode_power_off_pause"

        private const val TAG = "AudioPlaybackService"

        // P0-5: WakeLock/WifiLock 兜底超时 10 分钟；持有满 5 分钟即滚动续期一次，
        // 长播放期间锁不会因兜底超时到期而释放。
        private const val WAKE_LOCK_TIMEOUT_MS = 10 * 60 * 1000L
        private const val WAKE_LOCK_RENEW_INTERVAL_MS = 5 * 60 * 1000L

        // 静态变量用于跨组件传递 FlutterEngine
        private var staticFlutterEngine: FlutterEngine? = null
        private var wakeLock: PowerManager.WakeLock? = null
        private var wifiLock: WifiManager.WifiLock? = null

        /// 上一次获得 WakeLock 的单调时间（elapsedRealtime），供滚动续期判定。
        private var wakeLockHeldAtMs = 0L

        // 方案A：在线封面本地缓存（根治切歌空档）。内存缓存 key=artUrl，磁盘缓存按 URL hash 命名。
        // 命中内存/磁盘 → 免网络下载，切歌秒显；未命中才下载并写缓存。
        // 缓存容量按 Bitmap 实际字节计；淘汰时只移除缓存引用，不 recycle，
        // 因为通知/MediaSession 可能仍在使用同一张共享 Bitmap。
        private const val COVER_MEMORY_CACHE_MAX_BYTES = 16 * 1024 * 1024
        private const val COVER_MAX_DOWNLOAD_BYTES = 16 * 1024 * 1024
        private const val COVER_DECODE_MAX_SIZE = 512
        private val coverDecodeSlots = Semaphore(2)
        private val coverDownloadLocks = Array(32) { Any() }
        private val coverArtworkExecutor = BoundedArtworkExecutor(
            workerCount = 2,
            queueCapacity = 16,
            threadFactory = ThreadFactory { runnable ->
                Thread(runnable, "md3-cover-prefetch").apply { isDaemon = true }
            }
        )
        // v69：兜底封面注入（injectCover）的在途去重，key=mediaId。
        // 一次切歌会触发多次 _updateNotification（next 两处 + playing/duration 监听），
        // 原先每次各排一个任务，2 线程 FIFO 队列里滞留大批旧歌任务，拖长「切歌后旧任务
        // 才跑完、把旧歌元数据回写到新歌 item」的窗口。同歌只留一个在途任务。
        private val pendingInjectMediaIds: MutableSet<String> =
            java.util.concurrent.ConcurrentHashMap.newKeySet()
        private val coverMemoryCache = ByteSizeLruCache<String, Bitmap>(
            COVER_MEMORY_CACHE_MAX_BYTES,
        ) { bitmap -> bitmap.allocationByteCount.coerceAtLeast(1) }
        private const val COVER_CACHE_DIR = "cover_cache"
        // 磁盘缓存上限（张）：超限清空最旧文件，避免无限增长
        private const val COVER_CACHE_MAX = 200

        /**
         * 从磁盘封面缓存读取某 URL 对应的位图（供桌面小组件在进程重启后恢复封面）。
         *
         * 小组件缓存是进程内存变量，进程被回收后归零，桌面重新拉取 RemoteViews 时
         * 就只剩占位底（用户看到「封面经常丢失」）。这里复用通知链已落盘的
         * `cover_cache/`，只做纯解码、不联网。
         *
         * 与 [getCachedCover] 的区别：那个是实例方法且会写内存缓存；本方法给
         * 小组件进程级调用，命中即返回并回填内存缓存。
         */
        fun readCachedCoverFromDisk(context: Context, artUrl: String): Bitmap? {
            if (artUrl.isEmpty()) return null
            return try {
                coverMemoryCache.get(artUrl)?.let {
                    if (!it.isRecycled) return it
                    coverMemoryCache.remove(artUrl)
                }
                val dir = File(context.cacheDir, COVER_CACHE_DIR)
                val cacheFile = File(dir, artworkCacheFileName(artUrl))
                if (!cacheFile.exists()) return null
                val bmp = decodeSampledCoverFile(cacheFile) ?: return null
                coverMemoryCache.put(artUrl, bmp)
                ArtworkDiskCache.touch(cacheFile)
                Log.d(TAG, "小组件封面磁盘恢复命中 url=$artUrl")
                bmp
            } catch (e: Exception) {
                Log.w(TAG, "小组件封面磁盘恢复失败 url=$artUrl", e)
                null
            }
        }

        // P0-3：运行中的服务实例（同进程直调用；onCreate 置位、onDestroy 清空）。
        // MainActivity 的 floating_lyric 通道据此直调蓝牙歌词 / 车机歌词 / LyricInfo，
        // 省掉 startService(Intent) 的 AMS IPC；实例为空时调用方保留 Intent 兜底。
        @Volatile
        private var activeInstance: AudioPlaybackService? = null

        /// 进程内是否已有存活的 AudioPlaybackService 实例（onCreate 置位、onDestroy 清空）。
        /// MainActivity 据此决定通知更新走 startService（不制造新的 startForegroundService
        /// 义务）还是 startForegroundService（需要真正拉起服务）。
        @JvmStatic
        fun hasActiveInstance(): Boolean = activeInstance != null

        /// Dart 已完成恢复的引擎身份；旧引擎迟到的 ready 不得放行新引擎命令。
        @Volatile
        private var playerReadyEngine: FlutterEngine? = null

        /** 记录已完成玩家恢复的引擎（headless 与复用缓存引擎后的前台通道共用）。 */
        @JvmStatic
        fun markPlayerReady(engine: FlutterEngine) {
            playerReadyEngine = engine
        }

        /**
         * P0-3：蓝牙歌词 / 车机逐句 / LyricInfo 的同进程直达入口。
         * 返回 true 表示活跃服务实例已处理；false 表示服务尚未创建，调用方走既有
         * Intent 路径兜底（引擎进程还在但服务可能尚未 onCreate，不能直接丢弃）。
         */
        @JvmStatic
        fun dispatchBluetoothLyric(text: String): Boolean {
            val svc = activeInstance ?: return false
            svc.applyBluetoothLyric(text)
            return true
        }

        @JvmStatic
        fun dispatchBluetoothLyricEnabled(enabled: Boolean): Boolean {
            val svc = activeInstance ?: return false
            svc.applyBluetoothLyricEnabled(enabled)
            return true
        }

        @JvmStatic
        fun dispatchCarWithLyricLine(text: String, enabled: Boolean): Boolean {
            val svc = activeInstance ?: return false
            svc.applyCarWithLyricLine(text, enabled)
            return true
        }

        @JvmStatic
        fun dispatchLyricInfoUpdate(
            lyricInfo: String,
            mediaId: String,
            generation: Int,
            hasTranslation: Boolean?,
        ): Boolean {
            val svc = activeInstance ?: return false
            svc.applyLyricInfoUpdate(lyricInfo, mediaId, generation, hasTranslation)
            return true
        }

        /** 返回 true 表示已直接处理 hideNotification；false 表示无活跃实例（前台通道安全丢弃）。 */
        @JvmStatic
        fun dispatchHideNotification(): Boolean {
            val svc = activeInstance ?: return false
            svc.performHideNotification()
            return true
        }

        /// v69：`startForegroundService(intent)` 被系统拒绝（后台 FGS 限制）时，由 MainActivity
        /// 在调 [injectCover] **之前**同步调用：showNotification 根本不会执行，但会话身份账本
        /// （originalMediaId/originalTitle/originalArtist/metadataGeneration）与媒体3 先行帧
        /// 必须照样推进到新歌 ——
        /// 1) 否则账本停在上一首，之后任何 refreshMetadata → performMetadataRefresh 都会把
        ///    旧歌标题（originalTitle）写回当前 item（「短暂回显上一首歌名」的另一入口）；
        /// 2) 先行帧写下后 fork 代次随之 +1，上一首遗留的兜底封面任务在代次守卫即被拒。
        /// 无活跃服务实例时直接返回（下一次 showNotification 会从空账本重新推进）。
        @JvmStatic
        fun onNotificationStartRejected(
            mediaId: String,
            title: String,
            artist: String,
            artUrl: String?,
            fallbackFilePath: String?
        ) {
            val svc = activeInstance ?: return
            svc.advanceSessionIdentityForRejectedStart(mediaId, title, artist, artUrl, fallbackFilePath)
        }

        /// 当前是否正在播放（供 LockScreenLyricReceiver 判断锁屏时是否拉起歌词界面）。
        ///
        /// 只在 `updateNotification()` 里赋值，是通知更新的**副产物**，不是真实播放态的
        /// 权威来源：后台/通知链停摆时会冻结成过期值。因此它不得再用于"要不要派发下电
        /// 暂停"这类决策（2026-11-19 诊断包实证 15/15 次被它判死），只作日志字段；
        /// [isNowPlayingUpdatedAt] 让日志能自证这个值有多旧。
        @Volatile
        var isNowPlaying = false

        /// [isNowPlaying] 最近一次被通知链写入的墙钟时间（ms）。
        /// 0 表示本次进程内从未更新过（诊断包据此判断"状态压根没同步过"）。
        @Volatile
        var isNowPlayingUpdatedAt = 0L

        /// MD3Music fork v40：解析 Dart 推来的原子随身听三棵列表快照——静态实现，
        /// 前台主引擎通道（MainActivity）与 headless 引擎通道（本服务）共用一处。
        /// 列表项 media id 口径 `<来源>:<songId>`（songId 为 Dart 侧 Song.id 稳定键；
        /// 下标进 id 会随队列插删整体漂移，v39 口径已废弃）。
        @JvmStatic
        fun updateVivoMixLists(args: Any?) {
            val map = args as? Map<*, *> ?: return
            fun parse(key: String, source: String): List<VivoMixLibrary.Item> {
                val raw = map[key] as? List<*> ?: return emptyList()
                val out = ArrayList<VivoMixLibrary.Item>(raw.size)
                raw.forEachIndexed { index, element ->
                    val m = element as? Map<*, *> ?: return@forEachIndexed
                    val title = m["title"]?.toString().orEmpty()
                    val artist = m["artist"]?.toString().orEmpty()
                    val album = m["album"]?.toString()
                    val artwork = m["artworkUri"]?.toString()
                    val duration = (m["durationMs"] as? Number)?.toLong() ?: 0L
                    val songId = m["id"]?.toString().orEmpty().ifEmpty { "$title|$artist" }
                    out.add(
                        VivoMixLibrary.Item(
                            source = source,
                            songId = songId,
                            title = title,
                            artist = artist,
                            album = album,
                            artworkUri = artwork,
                            durationMs = duration,
                        )
                    )
                }
                return out
            }
            val current = parse("current", VivoMixLibrary.SOURCE_CURRENT)
            val favorites = parse("favorites", VivoMixLibrary.SOURCE_FAVORITE)
            val local = parse("local", VivoMixLibrary.SOURCE_LOCAL)
            VivoMixLibrary.replace(current, favorites, local)
        }

        /// MD3Music fork v50：解析 Dart 推来的岛状态回显（循环模式 1/2/3 + 当前曲
        /// 红心），转交 AudioPlayer 写入会话 metadata 并重发。isFav 缺省 = 未知
        /// （尚无当前曲），原生侧跳过 RATING 不覆盖。
        @JvmStatic
        fun updateVivoMixState(args: Any?) {
            val map = args as? Map<*, *> ?: return
            val loopMode = (map["loopMode"] as? Number)?.toInt() ?: 0
            val isFav = map["isFav"] as? Boolean
            com.ryanheise.just_audio.AudioPlayer.updateVivoIslandState(loopMode, isFav)
        }

        /// MD3Music fork v63：点歌后强制岛列表重拉一次（高亮立即跟随）。不推数据，
        /// 只复用 childrenChangedNotifier 的三棵树通知；notifier 内部投主线程。
        @JvmStatic
        fun refreshVivoMixChildren() {
            val notify = VivoMixLibrary.childrenChangedNotifier ?: return
            for (parent in listOf(
                VivoMixLibrary.PARENT_CURRENT,
                VivoMixLibrary.PARENT_FAVORITE,
                VivoMixLibrary.PARENT_LOCAL
            )) {
                try {
                    notify(parent)
                } catch (_: Exception) {
                }
            }
        }
        /// MD3Music fork（方案A·封面兜底）：前台服务启动被拒（mAllowStartForeground=false，
        /// 如后台切歌/跨fade 收敛瞬间）时由 MainActivity 直接调用注入封面，
        /// 不依赖 AudioPlaybackService 启动。处理 http(s) 在线封面，命中内存缓存免下载。
        @JvmStatic
        fun injectCover(
            context: Context,
            mediaId: String,
            title: String,
            artist: String,
            artUrl: String?,
            fallbackFilePath: String?
        ) {
            val effective = artUrl ?: fallbackFilePath ?: return
            val appContext = context.applicationContext
            // v69：在**提交任务时**（主线程）锁死本次任务所属歌的代次。旧写法在任务
            // 完成时读 AudioPlayer.currentMetadataGeneration()（那时已是最新代次），
            // 旧歌任务永远盖着新代次章通过代次守卫 —— 正是「通知切歌后旧歌名回闪」的入口。
            val requestGeneration = AudioPlayer.currentMetadataGeneration()
            if (mediaId.isNotEmpty() && !pendingInjectMediaIds.add(mediaId)) return
            val accepted = coverArtworkExecutor.executePriority {
                try {
                    val bmp = synchronized(coverDownloadLock(effective)) {
                        // 先剔除已回收项；同URL加载串行化，避免通知/预取重复下载和解码。
                        val cached = if (effective.startsWith("http://") || effective.startsWith("https://")) {
                            coverMemoryCache.get(effective)
                        } else null
                        if (cached != null && cached.isRecycled) coverMemoryCache.remove(effective)
                        cached?.takeUnless { it.isRecycled }
                            ?: loadCoverBitmapForInject(
                                effective,
                                fallbackFilePath,
                                File(appContext.cacheDir, COVER_CACHE_DIR)
                            )
                    }
                    if (bmp != null && !bmp.isRecycled) {
                        // 降采样到 512px 后再注入，避免大图常驻内存
                        val display = resizeCoverBitmap(bmp, 512)
                        // v69：代次用提交时捕获的 requestGeneration；跨歌身份由 fork 的
                        // songKey 比对（setUrl mediaTag 的 songKey）兜底。两者都通过、真的
                        // 落笔后才回调 —— 被 Discard stale 的旧歌任务不得再写小组件封面
                        // （同根因的另一出口：小组件闪回旧歌封面）。
                        AudioPlayer.updateActiveSessionMetadata(
                            mediaId,
                            requestGeneration,
                            title, artist, display, effective
                        ) {
                            // 回调在 player 线程（主线程）：小组件写盘/刷新挪到工作线程。
                            try {
                                Thread {
                                    widgetCoverWriter(appContext, display, effective)
                                    Log.i(TAG, "injectCover: 封面注入成功 title=" + title)
                                }.start()
                            } catch (e: Exception) {
                                Log.w(TAG, "injectCover 回调异常 " + e.message)
                            }
                        }
                    } else {
                        Log.w(TAG, "injectCover: 封面加载失败 url=" + effective)
                    }
                } catch (e: Exception) {
                    Log.e(TAG, "injectCover 异常 " + e.message)
                } finally {
                    if (mediaId.isNotEmpty()) pendingInjectMediaIds.remove(mediaId)
                }
            }
            if (!accepted) {
                if (mediaId.isNotEmpty()) pendingInjectMediaIds.remove(mediaId)
                Log.w(TAG, "封面注入队列已满，未能提交关键封面任务")
            }
        }

        /// 清空三个桌面小组件的封面（当前歌曲没有可用封面时调用）。
        ///
        /// 与 [widgetCoverWriter] 相对：那个写封面，这个把封面状态置空并刷新，
        /// 让小组件回落到占位底。**切歌到无封面歌曲时必须调用** —— 否则小组件会
        /// 继续显示上一首的封面，用户看到「歌名变了、封面还是上一首」的错配
        /// （真机实测：切到内嵌封面与 MediaStore 缩略图都取不到的本地 mp3 时触发）。
        private fun clearWidgetArtwork(context: Context) {
            try {
                WidgetArtworkState.setArtwork(context, null, null)
                MusicWidgetProvider.notifyArtworkChanged(context)
                CoverPlayerWidgetProvider.notifyArtworkChanged(context)
                ConceptWidgetProvider.notifyArtworkChanged(context)
            } catch (e: Exception) {
                Log.w(TAG, "clearWidgetArtwork 失败: ${e.message}", e)
            }
        }

        /// 把封面同步给三个桌面小组件：落盘 + 写入小组件状态 + 触发刷新。
        ///
        /// 抽成函数是因为有两条封面产出的链路都要调它：
        /// 1. `updateNotification` 的后台封面加载（主链路）；
        /// 2. [injectCover]（服务启动被系统拒绝时的兜底链路）。
        /// 早先只有主链路会写小组件状态，走兜底链路时小组件就只剩文字、封面空白。
        private fun widgetCoverWriter(context: Context, display: Bitmap?, artUrl: String?) {
            if (display == null || display.isRecycled) return
            try {
                artUrl?.let { putCoverCacheForWidget(context, it, display) }
                // companion 内可用的是 resizeCoverBitmap（实例侧的 resizeBitmap 同逻辑）
                WidgetArtworkState.setArtwork(
                    context, resizeCoverBitmap(display, 400), artUrl)
                MusicWidgetProvider.notifyArtworkChanged(context)
                CoverPlayerWidgetProvider.notifyArtworkChanged(context)
                ConceptWidgetProvider.notifyArtworkChanged(context)
            } catch (e: Exception) {
                Log.w(TAG, "widgetCoverWriter 失败: ${e.message}", e)
            }
        }

        /// 静态版封面落盘（供 [widgetCoverWriter] 在无 service 实例时调用）。
        private fun putCoverCacheForWidget(context: Context, artUrl: String, bmp: Bitmap) {
            try {
                val dir = File(context.cacheDir, COVER_CACHE_DIR)
                if (!dir.exists()) dir.mkdirs()
                val cacheFile = File(dir, artworkCacheFileName(artUrl))
                if (!cacheFile.exists()) {
                    FileOutputStream(cacheFile).use { out ->
                        bmp.compress(Bitmap.CompressFormat.JPEG, 88, out)
                        out.flush()
                    }
                }
                coverMemoryCache.put(artUrl, bmp)
            } catch (e: Exception) {
                Log.w(TAG, "小组件封面落盘失败 url=$artUrl", e)
            }
        }

        /// 兜底封面加载：http(s) 在线下载（成功写入内存缓存）；非 http 或下载失败时
        /// 依次尝试 [source]（file:///local:///纯路径）与 [fallback] 的内嵌封面。
        private fun loadCoverBitmapForInject(
            source: String,
            fallback: String?,
            cacheDirectory: File
        ): Bitmap? {
            var bmp: Bitmap? = null
            if (source.startsWith("http://") || source.startsWith("https://")) {
                try {
                    bmp = downloadSampledCover(
                        source,
                        cacheDirectory,
                        connectTimeoutMs = 5000,
                        readTimeoutMs = 10000
                    )
                    if (bmp != null && !bmp.isRecycled) coverMemoryCache.put(source, bmp)
                } catch (e: Exception) {
                    Log.w(TAG, "injectCover http 下载异常 ${e.message} url=$source")
                }
            }
            if (bmp == null || bmp.isRecycled) {
                bmp = decodeEmbeddedCoverCompat(source, fallback)
            }
            return if (bmp != null && !bmp.isRecycled) bmp else null
        }

        /// 从 file:///local:///纯路径依次取内嵌封面；优先 [source]，失败再试 [fallback]。
        private fun decodeEmbeddedCoverCompat(source: String, fallback: String?): Bitmap? {
            for (c in listOf(source, fallback).filterNotNull()) {
                val path = when {
                    c.startsWith("file://") -> Uri.parse(c).path ?: c.substring("file://".length)
                    c.startsWith("local://") -> c.substring("local://".length)
                    else -> c
                }
                val bmp = try {
                    val mmr = MediaMetadataRetriever()
                    mmr.setDataSource(path)
                    val art = mmr.embeddedPicture
                    mmr.release()
                    if (art != null) decodeSampledCoverBytes(art) else null
                } catch (e: Exception) {
                    null
                }
                if (bmp != null && !bmp.isRecycled) return bmp
            }
            return null
        }

        /// 兜底封面降采样：与实例方法 resizeBitmap 语义一致（超限才缩放）。
        private fun resizeCoverBitmap(source: Bitmap, maxSize: Int): Bitmap {
            val w = source.width
            val h = source.height
            if (w <= maxSize && h <= maxSize) return source
            val ratio = maxSize.toDouble() / maxOf(w, h)
            return Bitmap.createScaledBitmap(
                source,
                (w * ratio).toInt(),
                (h * ratio).toInt(),
                true
            )
        }

        fun setFlutterEngine(engine: FlutterEngine) {
            staticFlutterEngine = engine
        }
        /// MD3Music fork（方案1·修复预取通道）：MainActivity 正常运行（前台/后台）时
        /// floating_lyric 通道没有注册 prefetchCover 处理（只在 headless 引擎注册），
        /// 导致 Dart 端 _prefetchUpcomingCovers 的封面预取全部静默失败 → 切歌时封面
        /// 未缓存、只能现场联网下载（慢网/CDN 抖动时明显延迟）。
        /// 此静态入口供 MainActivity 直接调用，写入与实例路径共用的 coverMemoryCache
        /// 与磁盘缓存（cacheDir/cover_cache），切歌时 injectCover/showNotification 命中秒显。
        @JvmStatic
        fun prefetchCovers(context: Context, urls: List<String>) {
            for (url in urls) {
                if (url.isEmpty() || (!url.startsWith("http://") && !url.startsWith("https://"))) continue
                enqueueCoverPrefetch(context.applicationContext, url)
            }
        }

        private fun enqueueCoverPrefetch(context: Context, url: String) {
            val accepted = coverArtworkExecutor.executePrefetch(url) {
                try {
                    synchronized(coverDownloadLock(url)) {
                        val memory = coverMemoryCache.get(url)
                        if (memory != null && !memory.isRecycled) return@executePrefetch
                        if (memory != null) coverMemoryCache.remove(url)

                        val directory = File(context.cacheDir, COVER_CACHE_DIR)
                        if (!directory.exists()) directory.mkdirs()
                        val cacheFile = File(directory, artworkCacheFileName(url))
                        val fromDisk = if (cacheFile.exists()) decodeSampledCoverFile(cacheFile) else null
                        if (cacheFile.exists() && fromDisk == null) cacheFile.delete()
                        if (fromDisk != null) ArtworkDiskCache.touch(cacheFile)
                        val bitmap = fromDisk ?: downloadSampledCover(
                            url,
                            directory,
                            connectTimeoutMs = 3000,
                            readTimeoutMs = 5000
                        ) ?: return@executePrefetch
                        coverMemoryCache.put(url, bitmap)
                        if (!cacheFile.exists()) {
                            FileOutputStream(cacheFile).use { out ->
                                bitmap.compress(Bitmap.CompressFormat.JPEG, 88, out)
                            }
                        }
                        ArtworkDiskCache.trim(directory, COVER_CACHE_MAX)
                        Log.i(TAG, "封面预取完成 url=$url")
                    }
                } catch (e: Exception) {
                    Log.w(TAG, "封面预取失败 ${e.message}")
                }
            }
            if (!accepted) {
                Log.d(TAG, "封面预取队列已满，跳过低优先级预取")
            }
        }

        private fun coverDownloadLock(url: String): Any =
            coverDownloadLocks[(url.hashCode() and Int.MAX_VALUE) % coverDownloadLocks.size]

        private fun decodeSampledCoverFile(file: File): Bitmap? {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.absolutePath, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
            val sampleSize = coverBitmapSampleSize(
                bounds.outWidth,
                bounds.outHeight,
                COVER_DECODE_MAX_SIZE
            )
            coverDecodeSlots.acquire()
            return try {
                val decoded = BitmapFactory.decodeFile(
                    file.absolutePath,
                    BitmapFactory.Options().apply { inSampleSize = sampleSize }
                ) ?: return null
                val resized = resizeCoverBitmap(decoded)
                if (resized !== decoded) decoded.recycle()
                resized
            } finally {
                coverDecodeSlots.release()
            }
        }

        private fun downloadSampledCover(
            url: String,
            cacheDirectory: File,
            connectTimeoutMs: Int,
            readTimeoutMs: Int
        ): Bitmap? {
            if (!cacheDirectory.exists() && !cacheDirectory.mkdirs()) return null
            val connection = java.net.URL(url).openConnection() as java.net.HttpURLConnection
            connection.connectTimeout = connectTimeoutMs
            connection.readTimeout = readTimeoutMs
            connection.instanceFollowRedirects = true
            var tempFile: File? = null
            try {
                val temp = File.createTempFile("cover-", ".download", cacheDirectory)
                tempFile = temp
                connection.inputStream.use { input ->
                    FileOutputStream(temp).use { output ->
                        copyCoverInputBounded(input, output)
                    }
                }
                return decodeSampledCoverFile(temp)
            } finally {
                connection.disconnect()
                tempFile?.delete()
            }
        }

        private fun decodeSampledCoverStream(input: InputStream, cacheDirectory: File): Bitmap? {
            if (!cacheDirectory.exists() && !cacheDirectory.mkdirs()) return null
            val tempFile = File.createTempFile("cover-", ".stream", cacheDirectory)
            return try {
                FileOutputStream(tempFile).use { output -> copyCoverInputBounded(input, output) }
                decodeSampledCoverFile(tempFile)
            } finally {
                tempFile.delete()
            }
        }

        private fun decodeSampledCoverBytes(bytes: ByteArray): Bitmap? {
            if (bytes.isEmpty() || bytes.size > COVER_MAX_DOWNLOAD_BYTES) return null
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
            val sampleSize = coverBitmapSampleSize(
                bounds.outWidth,
                bounds.outHeight,
                COVER_DECODE_MAX_SIZE
            )
            coverDecodeSlots.acquire()
            return try {
                val decoded = BitmapFactory.decodeByteArray(
                    bytes,
                    0,
                    bytes.size,
                    BitmapFactory.Options().apply { inSampleSize = sampleSize }
                ) ?: return null
                val resized = resizeCoverBitmap(decoded)
                if (resized !== decoded) decoded.recycle()
                resized
            } finally {
                coverDecodeSlots.release()
            }
        }

        private fun copyCoverInputBounded(input: InputStream, output: FileOutputStream) {
            val buffer = ByteArray(32 * 1024)
            var totalBytes = 0
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                totalBytes += count
                require(totalBytes <= COVER_MAX_DOWNLOAD_BYTES) { "封面图片超过下载上限" }
                output.write(buffer, 0, count)
            }
        }

        private fun resizeCoverBitmap(source: Bitmap): Bitmap {
            val width = source.width
            val height = source.height
            if (width <= COVER_DECODE_MAX_SIZE && height <= COVER_DECODE_MAX_SIZE) return source
            val ratio = COVER_DECODE_MAX_SIZE.toDouble() / maxOf(width, height)
            return Bitmap.createScaledBitmap(
                source,
                (width * ratio).toInt().coerceAtLeast(1),
                (height * ratio).toInt().coerceAtLeast(1),
                true
            )
        }

        /** 检查是否有可用的 FlutterEngine（供 MusicWidgetProvider 判断是否需要拉起 app） */
        fun hasFlutterEngine(): Boolean {
            return staticFlutterEngine != null
        }

        /// 把 UI 侧（锁屏歌词卡片等）的播放控制转发给服务自身。
        ///
        /// 复用 onStartCommand 的既有白名单分支与 action→Flutter 映射，
        /// 不新增 ACTION 常量、不改服务状态机；startService 被系统限制时静默降级
        /// （此时 UI 已不可见，无需额外兜底）。
        @JvmStatic
        fun dispatchUiAction(context: Context, action: String) {
            try {
                context.startService(
                    Intent(context, AudioPlaybackService::class.java).apply { this.action = action }
                )
            } catch (_: Exception) {}
        }

        /// 是否开启「熄火 / 关机时自动暂停」。默认 **false**（读不到、类型不符、
        /// 取 SP 异常一律按关闭处理）——保证与历史版本行为完全一致。
        ///
        /// 每次信号到达时现读，所以设置页改开关**不需要**任何 MethodChannel 通知原生，
        /// 也不需要重启进程（见 CarPowerSignal 的开关门）。
        @JvmStatic
        fun isCarPowerOffPauseEnabled(context: Context): Boolean = try {
            context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                .getBoolean(PREF_CAR_POWER_OFF_PAUSE, false)
        } catch (_: Exception) {
            false
        }

        fun acquireWakeLock(context: Context) {
            if (wakeLock == null || !wakeLock!!.isHeld) {
                val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
                wakeLock = pm.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "md3music::audio_playback"
                )
                // P0-5: 带 10 分钟兜底超时；正常播放由 renewWakeLocksIfNeeded 滚动
                // 续期，异常退出（漏释放）时系统也会在超时后回收，避免 CPU 无法休眠。
                wakeLock?.acquire(WAKE_LOCK_TIMEOUT_MS)
                wakeLockHeldAtMs = SystemClock.elapsedRealtime()
            }
            // 息屏后台网络挂起保护：播放期间同时持有 WifiLock，
            // 避免系统/ROM 在屏幕关闭后把 Wi-Fi 数据通路降级或挂起，
            // 导致切歌时新连接（URL/歌词/封面）全部失败（现象：像断网但没断网）。
            // 与 WakeLock 同生命周期：暂停/停止时由 releaseWakeLock 释放。
            if (wifiLock == null || !wifiLock!!.isHeld) {
                try {
                    val wm = context.getApplicationContext()
                        .getSystemService(Context.WIFI_SERVICE) as WifiManager
                    wifiLock = wm.createWifiLock(
                        WifiManager.WIFI_MODE_FULL_HIGH_PERF,
                        "md3music::audio_playback"
                    )
                    // WifiLock 系统 API 只提供无参 acquire()（无超时重载），
                    // 兜底超时由 WakeLock 承担；WifiLock 随其同生命周期由 releaseWakeLock 释放。
                    wifiLock?.acquire()
                } catch (_: Exception) {}
            }
        }

        /// P0-5: 滚动续期——锁已持有且距上次获得 ≥ 5 分钟：先释放再重新 acquire，
        /// 重置兜底超时与计时。未持有（暂停/停止态）不主动获取；异常静默跳过。
        fun renewWakeLocksIfNeeded() {
            val wake = wakeLock
            if (wake == null || !wake.isHeld) return
            val now = SystemClock.elapsedRealtime()
            if (wakeLockHeldAtMs != 0L &&
                now - wakeLockHeldAtMs < WAKE_LOCK_RENEW_INTERVAL_MS
            ) return
            try {
                wake.release()
            } catch (_: Throwable) {}
            try {
                wake.acquire(WAKE_LOCK_TIMEOUT_MS)
            } catch (_: Throwable) {}
            wifiLock?.let { wifi ->
                if (wifi.isHeld) {
                    try { wifi.release() } catch (_: Throwable) {}
                    // WifiLock 无超时重载，裸 acquire；兜底超时由 WakeLock 承担。
                    try { wifi.acquire() } catch (_: Throwable) {}
                }
            }
            wakeLockHeldAtMs = now
        }

        fun releaseWakeLock() {
            wakeLock?.let {
                if (it.isHeld) it.release()
            }
            wakeLock = null
            wifiLock?.let {
                if (it.isHeld) it.release()
            }
            wifiLock = null
            wakeLockHeldAtMs = 0L
        }

        // Lyricon Provider 单例引用（companion 持有，方便 MainActivity channel 直接访问）
        @Volatile
        private var lyriconProvider: LyriconProvider? = null
        private var lyriconChannel: MethodChannel? = null

        // —— 词幕（Lyricon）连接重试控制 ——
        // 启动/连接过程中可能因中心服务尚未就绪等原因失败，按预设次数重试；
        // 全部失败后向 Dart 发 connect_failed 事件，由 UI 弹窗提示用户。
        private const val LYRICON_MAX_RETRIES = 3
        private const val LYRICON_RETRY_DELAY_MS = 2000L
        // P0: setMetadata 合并节流窗口：歌词行高频变化时 300ms 内只执行一次刷新
        private const val METADATA_REFRESH_DELAY_MS = 300L
        private val lyriconRetryHandler = Handler(Looper.getMainLooper())
        // 用户意图上是否启用词幕（非 SDK 的 ConnectionStatus），决定失败后是否重试
        @Volatile
        private var lyriconEnabled = false
        // 已重试次数 / 是否已有一次重试排期（避免并发事件重复 register）
        @Volatile
        private var lyriconRetryCount = 0
        @Volatile
        private var lyriconRetryScheduled = false

        // 缓存最近一次 isPlaying，供 setPosition 组装 Auto PlaybackState
        @Volatile
        private var lyriconIsPlaying = false

        // ===== 词幕推送可靠性（修复「首次播放推不出歌词」）=====
        // 是否已与词幕中心服务建立连接（onConnected/onReconnected 置位，断开/超时清位）。
        // 未连接时 player.setSong 送不到中心服务，必须缓存待补推。
        @Volatile
        private var lyriconConnected = false

        // 「当前曲」参数（不管有没有送达都留一份）。起播时用它重新发布一次，
        // 相当于模块式词幕插件「随时可被拉取的当前状态」。
        @Volatile
        private var lyriconCurrentSong: Map<String, Any?>? = null

        @Volatile
        private var lyriconCurrentStartPositionMs = 0L

        // 「本次没送达」的歌曲参数，等连接就绪后补推。
        @Volatile
        private var lyriconPendingSong: Map<String, Any?>? = null

        @Volatile
        private var lyriconPendingStartPositionMs = 0L

        // 上一刻是否在播放，用于识别「起播边沿」
        @Volatile
        private var lyriconPlaybackStarted = false

        // 重发时用的一次性 id 序号，用于绕开词幕桥接的「按歌曲 id 去重」
        @Volatile
        private var lyriconVariantSeq = 0

        // 重发守卫：同一首歌在该窗口内只重发一次。
        // 起播瞬间有多个入口会触发重发（播放状态边沿 + Dart 的命令），窗口取值
        // 覆盖 Dart 侧「未送达 → 1.2s × 3 次」的重试跨度，避免反复重发。
        private const val LYRICON_REPUBLISH_GUARD_MS = 4000L

        @Volatile
        private var lyriconLastRepublishId: String? = null

        @Volatile
        private var lyriconLastRepublishAtMs = 0L

        /** 生成一次性 id 后缀（进程内递增，保证不重复）。 */
        private fun nextLyriconVariantSuffix(): String {
            lyriconVariantSeq = (lyriconVariantSeq + 1) % 1000000
            return "#rp$lyriconVariantSeq"
        }

        /** 把耗时/SDK 调用切到主线程执行（ConnectionListener 回调可能来自后台线程）。 */
        private fun runLyriconOnMain(block: () -> Unit) {
            if (Looper.myLooper() == Looper.getMainLooper()) {
                block()
            } else {
                lyriconRetryHandler.post(block)
            }
        }

        fun setLyriconChannel(channel: MethodChannel?) {
            lyriconChannel = channel
        }

        /** 同步记录用户意图的启用状态（setEnabled / 启动恢复时调用）。 */
        fun setLyriconEnabledState(enabled: Boolean) {
            lyriconEnabled = enabled
            if (!enabled) {
                // 用户主动禁用：取消排期中的重试并清零计数
                lyriconRetryCount = 0
                lyriconRetryScheduled = false
                lyriconRetryHandler.removeCallbacksAndMessages(null)
            }
        }

        /**
         * 连接失败（timeout/disconnected）后的重试调度。
         * 仅在用户仍启用词幕时有效；重试次数耗尽后向 Dart 发送 connect_failed。
         * 每次重试间隔 [LYRICON_RETRY_DELAY_MS]，避免对中心服务发起风暴式重连。
         */
        private fun retryLyriconConnect(reason: String) {
            if (!lyriconEnabled) return
            if (lyriconRetryScheduled) return
            val provider = getLyriconProvider() ?: return
            if (lyriconRetryCount >= LYRICON_MAX_RETRIES) {
                lyriconRetryCount = 0
                lyriconRetryScheduled = false
                android.util.Log.w("LyriconDebug",
                    "lyricon connect failed after $LYRICON_MAX_RETRIES retries ($reason)")
                invokeLyriconChannelOnMain("onConnectionStateChanged", "connect_failed")
                return
            }
            lyriconRetryCount++
            lyriconRetryScheduled = true
            val attempt = lyriconRetryCount
            android.util.Log.d("LyriconDebug",
                "lyricon retry $attempt/$LYRICON_MAX_RETRIES (reason=$reason)")
            lyriconRetryHandler.postDelayed({
                lyriconRetryScheduled = false
                if (!lyriconEnabled) return@postDelayed
                val p = getLyriconProvider() ?: return@postDelayed
                try {
                    p.register()
                } catch (_: Exception) {
                    // register 抛异常也视为一次失败，继续下一轮重试
                    retryLyriconConnect("register exception")
                }
            }, LYRICON_RETRY_DELAY_MS)
        }

        /** 连接成功（connected/reconnected）或重新启用时重置重试状态。 */
        private fun resetLyriconRetryState() {
            lyriconRetryCount = 0
            lyriconRetryScheduled = false
            lyriconRetryHandler.removeCallbacksAndMessages(null)
        }

        /** 在主线程安全调用 lyriconChannel.invokeMethod，避免 SDK 回调在后台线程触发崩溃 */
        private fun invokeLyriconChannelOnMain(method: String, argument: Any?) {
            val channel = lyriconChannel ?: return
            val handler = Handler(Looper.getMainLooper())
            if (Looper.myLooper() == Looper.getMainLooper()) {
                channel.invokeMethod(method, argument)
            } else {
                handler.post { channel.invokeMethod(method, argument) }
            }
        }

        fun getLyriconProvider(): LyriconProvider? = lyriconProvider

        /** 由 MainActivity 的 lyricon channel handler 调用，把 Dart 端 Map 转成 SDK 的 Song */
        fun buildLyriconSong(arg: Map<String, Any?>, idSuffix: String? = null): Song {
            @Suppress("UNCHECKED_CAST")
            val lyricsRaw = arg["lyrics"] as? List<Map<String, Any?>> ?: emptyList()
            val lyrics = lyricsRaw.map { line ->
                @Suppress("UNCHECKED_CAST")
                val wordsRaw = line["words"] as? List<Map<String, Any?>> ?: emptyList()
                RichLyricLine(
                    begin = (line["begin"] as? Number)?.toLong() ?: 0L,
                    end = (line["end"] as? Number)?.toLong() ?: 0L,
                    text = line["text"] as? String ?: "",
                    translation = line["translation"] as? String,
                    roma = line["roma"] as? String,
                    words = wordsRaw.map { w ->
                        LyricWord(
                            text = w["text"] as? String ?: "",
                            begin = (w["begin"] as? Number)?.toLong() ?: 0L,
                            end = (w["end"] as? Number)?.toLong() ?: 0L
                        )
                    }
                )
            }
            val song = Song(
                // idSuffix 非空时给 id 加一次性后缀：词幕桥接按歌曲 id 去重，
                // 换 id 能让「同一首歌的重发」被当成新曲接收，因此不必先 setSong(null)
                // 清空状态栏（清空会让状态栏短暂回到默认内容，表现为闪烁）。
                id = (arg["id"] as? String ?: "") + (idSuffix ?: ""),
                name = arg["name"] as? String ?: "",
                artist = arg["artist"] as? String ?: "",
                duration = (arg["duration"] as? Number)?.toLong() ?: 0L,
                lyrics = lyrics
            )
            // 调试日志：让用户用 adb logcat -s LyriconDebug 验证实际数据
            // 关注点：lyrics.size 是否为 0；首行 begin/end 是否合法（begin < end）
            val first = lyrics.firstOrNull()
            val withTranslation = lyrics.count { !it.translation.isNullOrEmpty() }
            val withRoma = lyrics.count { !it.roma.isNullOrEmpty() }
            android.util.Log.d("LyriconDebug",
                "buildLyriconSong: name='${song.name}', artist='${song.artist}', " +
                "duration=${song.duration}, lyrics.size=${lyrics.size}, " +
                "withTranslation=$withTranslation, withRoma=$withRoma, " +
                "first=${first?.let { "begin=${it.begin}, end=${it.end}, text='${it.text}', translation='${it.translation}', roma='${it.roma}', words=${it.words?.size ?: 0}" }}"
            )
            return song
        }

        /**
         * 组装带时间戳的 framework PlaybackState，走 SDK 的 Auto 同步路径。
         * PlaybackState.Builder 会自动把构造时刻的 SystemClock.elapsedRealtime() 记为
         * lastPositionUpdateTime，SDK 的 Auto 模式据此按时间差插值推进播放时间轴，
         * 从而在两次更新之间平滑走时（消除 200ms 播步）。
         */
        fun buildLyriconPlaybackState(
            positionMs: Long,
            isPlaying: Boolean,
        ): android.media.session.PlaybackState {
            return android.media.session.PlaybackState.Builder()
                .setState(
                    if (isPlaying) PlaybackStateCompat.STATE_PLAYING else PlaybackStateCompat.STATE_PAUSED,
                    positionMs,
                    if (isPlaying) 1f else 0f,
                )
                .build()
        }

        /**
         * 起播边沿：把「当前曲」重新发布给词幕。
         *
         * 为什么需要：冷启动会恢复上次的播放队列，App 随即把「当前曲」推给词幕，
         * 但那一刻歌曲还是暂停态、词幕侧也未必有播放会话 —— 这次 setSong 会被
         * 词幕桥接忽略（真机实测：SDK 返回 true，桥接侧一条日志都没有）；而用户
         * 随后点播的往往正是这首歌本身，Dart 侧按元数据签名去重不会再推 → 状态栏
         * 始终没有歌词，只有切到下一首才恢复。
         *
         * 为什么换 id：桥接对「同一首歌（同 id）」是去重的，直接重发同 id 仍会被
         * 静默丢弃。给重发的 Song 换一个一次性 id（`#rp<n>`）即可让桥接把它当作
         * 新曲接收 —— 相比「先 setSong(null) 清空再设」，状态栏全程不动，不会闪。
         */
        private fun republishLyriconCurrentSong() {
            val payload = lyriconCurrentSong ?: return
            if (!lyriconConnected) return
            val provider = getLyriconProvider() ?: return
            val songId = payload["id"] as? String
            if (songId != null) {
                val now = android.os.SystemClock.elapsedRealtime()
                if (songId == lyriconLastRepublishId &&
                    now - lyriconLastRepublishAtMs < LYRICON_REPUBLISH_GUARD_MS
                ) {
                    return
                }
                lyriconLastRepublishId = songId
                lyriconLastRepublishAtMs = now
            }
            try {
                provider.player.setSong(buildLyriconSong(payload, nextLyriconVariantSuffix()))
                provider.player.setPlaybackState(
                    buildLyriconPlaybackState(lyriconCurrentStartPositionMs, true)
                )
                android.util.Log.d("LyriconDebug", "republished lyricon song on playback start")
            } catch (e: Exception) {
                android.util.Log.w("LyriconDebug", "republish lyricon song failed: ${e.message}")
            }
        }

        /** 连接就绪后，把此前没送出去的歌曲补推一次（幂等）。 */
        private fun flushPendingLyriconSong() {
            val payload = lyriconPendingSong ?: return
            if (!lyriconConnected) return
            val provider = getLyriconProvider() ?: return
            val startPos = lyriconPendingStartPositionMs
            // 先清缓存再推送：即使推送抛异常也不会反复重放
            lyriconPendingSong = null
            try {
                provider.player.setSong(buildLyriconSong(payload))
                provider.player.setPlaybackState(
                    buildLyriconPlaybackState(startPos, lyriconIsPlaying)
                )
                android.util.Log.d("LyriconDebug", "pending lyricon song flushed after connect")
            } catch (e: Exception) {
                android.util.Log.w("LyriconDebug", "pending lyricon song flush failed: ${e.message}")
            }
        }

        /**
         * 注册 Lyricon Provider MethodChannel（Dart ↔ 原生双向）。
         * 由 MainActivity（正常启动）与 setupHeadlessChannels（进程被杀唤醒）
         * 共用，避免 headless 场景下 Dart 的 setSong/setEnabled 等调用因缺少
         * 原生 handler 而静默失败，也保证原生 onConnectionStateChanged 事件
         * 能送达 Dart（这是 Lyricon 自动恢复的前提）。
         */
        fun registerLyriconChannel(engine: FlutterEngine) {
            val channel = MethodChannel(
                engine.dartExecutor.binaryMessenger,
                "com.md3music.md3music/lyricon"
            )
            setLyriconChannel(channel)
            channel.setMethodCallHandler { call, result ->
                val provider = getLyriconProvider()
                when (call.method) {
                    "setEnabled" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        setLyriconEnabledState(enabled)
                        try {
                            if (enabled) {
                                // 重新启用：清零重试计数，重新走连接流程
                                resetLyriconRetryState()
                                provider?.register()
                            } else {
                                // 禁用：连接状态与缓存一并作废，避免下次启用时沿用旧歌
                                lyriconConnected = false
                                lyriconCurrentSong = null
                                lyriconPendingSong = null
                                lyriconPlaybackStarted = false
                                provider?.unregister()
                            }
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "setSong" -> {
                        val arg = call.argument<Map<String, Any?>>("song")
                        if (arg == null) {
                            // 显式清空：连缓存一起丢弃，避免后续连接补推已失效的歌
                            lyriconCurrentSong = null
                            lyriconPendingSong = null
                            try {
                                // SDK 的 setSong 不接受 null，传一个空 Song 表示清空
                                provider?.player?.setSong(Song())
                                result.success(true)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        } else {
                            val startPos = (arg["startPositionMs"] as? Number)
                                ?.toLong() ?: 0L
                            // 「上一首」的 id 必须在覆盖缓存之前取，否则下面判断
                            // 「是否同一首歌重复推送」会读到刚写进去的本首 id，条件恒为真。
                            val previousId = lyriconCurrentSong?.get("id") as? String
                            // 无论是否送达都留一份「当前曲」，起播边沿用它重新发布
                            lyriconCurrentSong = arg
                            lyriconCurrentStartPositionMs = startPos
                            if (provider == null) {
                                // provider 尚未创建（冷启动首次播放的竞态窗口）。
                                // 原实现在这里只是 `provider?.player?.setSong(...)` 静默 no-op，
                                // 却照样回 success(true)：Dart 便以为已推成功而不再重推，
                                // 首曲就这样丢掉了。这里缓存参数、如实回 false，等连接后补推。
                                lyriconPendingSong = arg
                                lyriconPendingStartPositionMs = startPos
                                android.util.Log.w("LyriconDebug",
                                    "setSong deferred: lyricon provider not ready")
                                result.success(false)
                            } else {
                                try {
                                    val incomingId = arg["id"] as? String
                                    // 同一首歌重复推送（起播补推/重试/元数据回写）时，桥接
                                    // 会按 id 去重丢弃；换一次性 id 绕过它（不清空 → 不闪）。
                                    val repeated = incomingId != null && incomingId == previousId
                                    val song = buildLyriconSong(
                                        arg,
                                        if (repeated) nextLyriconVariantSuffix() else null
                                    )
                                    // SDK 返回「是否真的发给了词幕」：连接尚未就绪时它只把
                                    // 歌曲塞进内部缓存并静默返回 false，词幕侧什么都收不到。
                                    // 如实回传，Dart 才能把这记成未确认。
                                    val delivered = provider.player.setSong(song)
                                    // 切歌后立即喂一个 Auto PlaybackState 基点（新歌 position 0 + 当前播放态）。
                                    // 若只 setSong 不推 PlaybackState，中心服务无法确定播放进度与状态，
                                    // 歌词会不渲染、回退显示"作者-歌名"。
                                    provider.player.setPlaybackState(
                                        buildLyriconPlaybackState(startPos, lyriconIsPlaying)
                                    )
                                    if (delivered) {
                                        lyriconPendingSong = null
                                    } else {
                                        lyriconPendingSong = arg
                                        lyriconPendingStartPositionMs = startPos
                                    }
                                    result.success(delivered)
                                } catch (e: Exception) {
                                    result.error("BUILD_SONG_FAILED", e.message, null)
                                }
                            }
                        }
                    }
                    "sendText" -> {
                        val text = call.argument<String>("text")
                        try {
                            provider?.player?.sendText(text)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "setPosition" -> {
                        val pos = call.argument<Number>("positionMs")?.toLong() ?: 0L
                        try {
                            // 不再调 setPosition（会切成 Manually 同步），
                            // 改喂带时间戳的 Auto PlaybackState，SDK 在两次更新间插值平滑
                            provider?.player?.setPlaybackState(
                                buildLyriconPlaybackState(pos, lyriconIsPlaying)
                            )
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "setPlaybackState" -> {
                        val state = call.argument<Number>("state")?.toInt()
                            ?: PlaybackStateCompat.STATE_NONE
                        val pos = call.argument<Number>("position")?.toLong() ?: 0L
                        // SDK 的 setPlaybackState 接受 Boolean，从 PlaybackStateCompat 状态码推导 isPlaying
                        val isPlaying = state == PlaybackStateCompat.STATE_PLAYING
                        lyriconIsPlaying = isPlaying
                        try {
                            // 统一走 Auto PlaybackState，附带 position+speed 时间戳
                            provider?.player?.setPlaybackState(
                                buildLyriconPlaybackState(pos, isPlaying)
                            )
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "seekTo" -> {
                        val pos = call.argument<Number>("positionMs")?.toLong() ?: 0L
                        try {
                            // 统一走 Auto PlaybackState：seek 仅需把新位置作为基点喂给 SDK，
                            // 若用 player.seekTo 会切回 Manually，下一次 syncs 会 seekTo(旧 lastPosition=0) 闪回开头
                            provider?.player?.setPlaybackState(
                                buildLyriconPlaybackState(pos, lyriconIsPlaying)
                            )
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "setDisplayTranslation" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        try {
                            provider?.player?.setDisplayTranslation(enabled)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "setDisplayRoma" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        try {
                            // SDK 0.1.70+ 已原生支持 setDisplayRoma，直接调用
                            provider?.player?.setDisplayRoma(enabled)
                            result.success(true)
                        } catch (_: Exception) {
                            // 兜底：反射调用兼容旧版 SDK
                            try {
                                val method = provider?.player?.javaClass
                                    ?.getMethod("setDisplayRoma", Boolean::class.java)
                                method?.invoke(provider?.player, enabled)
                                result.success(true)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }

        /**
         * 注册 SuperLyric MethodChannel（Dart → 原生单向）。
         * 由 MainActivity（正常启动）与 setupHeadlessChannels（进程被杀唤醒）共用。
         * 4.0 契约下只有整首文档与清空两类调用：Dart 端在歌词就绪 / 切歌 / 推送偏好
         * 变化 / 元数据回写时调用 publishLyric，关闭协议或无歌词时调用 clearLyric。
         * 当前行与播放进度由 SuperLyric 依 App 的 MediaSession 自行推算，此通道不再
         * 有逐行推送，也不发播放状态。
         */
        fun registerSuperLyricChannel(engine: FlutterEngine) {
            val channel = MethodChannel(
                engine.dartExecutor.binaryMessenger,
                "com.md3music.md3music/super_lyric"
            )
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "publishLyric" -> SuperLyricPublisher.publish(
                        call.arguments as? Map<*, *>
                    ) { outcome -> result.success(outcome) }
                    "clearLyric" -> SuperLyricPublisher.clear { outcome ->
                        result.success(outcome)
                    }
                    "status" -> SuperLyricPublisher.status { info -> result.success(info) }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private var notificationManager: NotificationManager? = null
    private var receiver: BroadcastReceiver? = null
    private var lockScreenReceiver: BroadcastReceiver? = null
    private var flutterEngine: FlutterEngine? = null
    // Lyricon Provider 是否已 register（restoreLyriconStateIfNeeded 可能被调用多次，需幂等）
    private var lyriconRegistered = false

    // 蓝牙歌词兼容状态。保留通道与设置，但共享 MediaSession 始终使用真实歌曲身份。
    private var bluetoothLyricEnabled = false

    /** MD3Music fork v21：本次派发是否来自车机绑定唤醒（唤醒时放开媒体会话创建） */
    private var wakeFromCarBind = false
    private var currentBtLyricText = ""
    @Volatile
    private var originalMediaId = ""
    private var originalTitle = ""
    private var originalArtist = ""
    @Volatile
    private var metadataGeneration = 0L
    // LyricInfo 歌词转发：缓存整首歌词 JSON（空 = 不发布），
    // 写入 MediaSession 元数据 extras.lyricInfo 供第三方系统读取
    @Volatile
    private var currentLyricInfo = ""
    @Volatile
    private var currentLyricInfoMediaId = ""
    @Volatile
    private var currentLyricSessionGeneration = 0
    // 当前 lyricInfo 是否含可用翻译（colorOs 模式 JSON 有非空 translationLyric）。
    // 决定是否发布 ColorOS 翻译切换按钮（Bridge 在 OPlus 锁屏接管显示）。
    @Volatile
    private var hasLyricTranslation = false
    // 上次已写入元数据的 lyricInfo，用于 refreshMetadata 判断是否需强制刷新
    private var lastShownLyricInfo = ""
    // 封面缓存：后台封面线程写入，主线程 refreshMetadata（蓝牙歌词）读取，
    // 必须 @Volatile 保证跨线程可见性
    @Volatile
    private var lastArtBitmap: Bitmap? = null
    private var lastArtUrl: String? = null
    // 缓存最近一次通知构建所需的播放状态，供 refreshMetadata 复用
    private var lastIsPlaying = false
    private var lastDesktopLyricEnabled = false
    private var lastIsFavorited = false
    private var lastDuration = 0L
    // 是否已调用过 startForeground（启动前台服务后必须尽快调用，Android 12+ 超时崩溃）
    private var foregroundStarted = false
    // 媒体键命令合并：唤醒期间连续按键只保留最新命令、只启动一个派发会话，
    // 避免双击（play→next）并发创建多个后台 FlutterEngine
    private val mediaCommandQueue = LatestMediaCommandQueue()

    // 方案B阶段1：绑定媒体3会话承载服务，使其 onCreate 注册为 fork 的 host（渲染 now playing 通知）
    private var media3ServiceBound = false
    private val media3ServiceConnection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {}
        override fun onServiceDisconnected(name: ComponentName?) {}
    }

    // P0: 蓝牙歌词刷新状态：最近一次显示的文本（避免无效刷新）
    private var lastShownBtLyricTitle: String? = null
    private var lastShownBtLyricArtist: String? = null

    // P0: setMetadata 节流合并：歌词行高频变化时在 [METADATA_REFRESH_DELAY_MS]
    // 窗口内合并为一次刷新，避免无节流 setMetadata 驱动 SystemUI 媒体卡片
    // 高频刷新（魅族等 ROM 下拉状态栏实测卡顿）
    private val metadataRefreshHandler = Handler(Looper.getMainLooper())
    private var pendingMetadataRefresh = false
    // P0: 256px 降采样封面缓存：蓝牙歌词刷新走小图，Binder 负载 ~2MB → ~256KB；
    // 由 showNotification 后台封面线程生成（与 lastArtBitmap 同源）
    @Volatile
    private var lastArtThumb: Bitmap? = null

    // P0: 缓存通知 PendingIntent（showNotification / refreshMetadata 共用），
    // 避免蓝牙歌词高频刷新时每次重建 5+ 个 PendingIntent 对象
    private var cachedLaunchPendingIntent: PendingIntent? = null
    private val cachedServicePendingIntents = arrayOfNulls<PendingIntent>(6)

    private fun launchPendingIntent(): PendingIntent {
        cachedLaunchPendingIntent?.let { return it }
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        return PendingIntent.getActivity(
            this, 0, launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        ).also { cachedLaunchPendingIntent = it }
    }

    private fun servicePendingIntent(requestCode: Int, action: String): PendingIntent {
        cachedServicePendingIntents[requestCode]?.let { return it }
        return PendingIntent.getService(
            this, requestCode,
            Intent(this, AudioPlaybackService::class.java).apply { this.action = action },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        ).also { cachedServicePendingIntents[requestCode] = it }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    /** 「划掉后台自动退出」：支持该回调的 ROM 立即销毁，其余由任务移除监听服务兜底。 */
    override fun onTaskRemoved(rootIntent: Intent?) {
        if (SwipeExitPolicy.shouldSwipeExit(applicationContext)) {
            RingLog.i("SwipeExit", "AudioPlaybackService.onTaskRemoved entered")
            SwipeExitPolicy.executeExit(applicationContext)
            return
        }
        super.onTaskRemoved(rootIntent)
    }

    override fun onCreate() {
        super.onCreate()
        activeInstance = this
        // 「划掉后台自动退出」：独立 stopWithTask 服务监听系统任务移除。
        SwipeExitPolicy.startTaskRemovalService(applicationContext)
        createNotificationChannel()
        notificationManager = getSystemService(NotificationManager::class.java)
        registerReceiver()
        // 车机下电暂停：无条件注册，开关在信号到达时判（保证开关即时生效）
        registerCarPowerReceiver()
        // 锁屏歌词：动态注册 SCREEN_OFF/SCREEN_ON 广播（前台服务存活期间注册，
        // 比 manifest 静态广播在 MIUI 等 ROM 上更可靠）
        try {
            lockScreenReceiver = LockScreenLyricReceiver { screenOn ->
                dispatchScreenStateToDart(screenOn)
            }
            val filter = IntentFilter().apply {
                addAction(Intent.ACTION_SCREEN_OFF)
                addAction(Intent.ACTION_SCREEN_ON)
            }
            registerReceiver(lockScreenReceiver, filter)
            android.util.Log.i("LockScreenLyric", "AudioPlaybackService.onCreate: lock screen receiver registered")
        } catch (e: Exception) {
            android.util.Log.e("LockScreenLyric", "register lock screen receiver failed: $e")
        }
        // P0: 不再在 onCreate 无条件持有 WakeLock（此时未必在播放）。
        // 仅当 onStartCommand 收到 isPlaying=true 时才持有，暂停时释放。

        // 初始化 Lyricon Provider（用 try-catch 包裹，防止 SDK 在低版本 Android 抛异常）
        lyriconProvider = try {
            LyriconFactory.createProvider(this).apply {
                autoSync = true
                try {
                    // SDK 的 ConnectionListener 是 interface，必须用 object 表达式实现
                    service.addConnectionListener(object : ConnectionListener {
                        override fun onConnected(provider: LyriconProvider) {
                            resetLyriconRetryState()
                            lyriconConnected = true
                            invokeLyriconChannelOnMain("onConnectionStateChanged", "connected")
                            // 连接就绪：补推此前没送出去的歌曲（冷启动首次播放的竞态窗口）
                            runLyriconOnMain { flushPendingLyriconSong() }
                        }
                        override fun onReconnected(provider: LyriconProvider) {
                            resetLyriconRetryState()
                            lyriconConnected = true
                            invokeLyriconChannelOnMain("onConnectionStateChanged", "reconnected")
                            runLyriconOnMain { flushPendingLyriconSong() }
                        }
                        override fun onDisconnected(provider: LyriconProvider) {
                            // 用户主动禁用（unregister）也会触发本回调，此时 lyriconEnabled 为 false，
                            // retryLyriconConnect 内部会直接返回；仅对「仍启用但断联」的场景重试。
                            lyriconConnected = false
                            invokeLyriconChannelOnMain("onConnectionStateChanged", "disconnected")
                            retryLyriconConnect("disconnected")
                        }
                        override fun onConnectTimeout(provider: LyriconProvider) {
                            lyriconConnected = false
                            invokeLyriconChannelOnMain("onConnectionStateChanged", "timeout")
                            retryLyriconConnect("timeout")
                        }
                    })
                } catch (_: Exception) {}
            }
        } catch (_: Exception) {
            null
        }

        // 自动恢复用户上次保存的 Lyricon 启用状态：
        // 冷启动后用户没播放前 provider 不存在，setEnabled 静默失败；
        // 这里在 Service onCreate（首次 startForegroundService 即首次播放时）
        // 创建 provider 后立即读 SharedPreferences 恢复 enabled，并通知 Dart
        // 端通过 auto_restored 事件触发重推当前歌曲。
        restoreLyriconStateIfNeeded()
        // SuperLyric 4.0 无显式注册步骤：AAR 清单里的 superlyricapi_version_code 决定
        // 准入等级，首次 publish 即由客户端自动完成登记（3.x 的 registerPublisher 已移除）。
        // 播放/暂停由 SuperLyric 依 App 的 MediaSession 自行监听，这里不做任何登记。
        // 恢复蓝牙歌词开关：避免冷启动后开关丢失（Flutter 端也会再推一次，幂等）
        restoreBluetoothLyricState()
        // 方案B阶段1：绑定媒体3会话承载服务（实例化 host，供 fork 会话渲染 now playing 通知）。
        // v32/v33：绑定走专用内部 action（onBind 首分支代为解析标准 media3
        // SERVICE_INTERFACE，binder 等价；不进连车唤醒判定）。
        try {
            val m3Intent = Intent(this, MD3MusicMediaSessionService::class.java)
                .setAction(MD3MusicMediaSessionService.ACTION_INTERNAL_MEDIA_HOST_BIND)
            bindService(m3Intent, media3ServiceConnection, Context.BIND_AUTO_CREATE)
            media3ServiceBound = true
        } catch (_: Exception) {}
        // 方案B阶段4：注册媒体3自定义命令监听。媒体3通知栏按钮（桌面歌词/收藏）
        // 触发后路由到与既有 ACTION 相同的 Flutter 通道处理逻辑。
        // 阶段6：原生上一首/下一首命令拦截后也走这里，转发 App 自有切歌逻辑。
        try {
            AudioPlayer.setCustomActionListener(object : AudioPlayer.CustomActionListener {
                override fun onToggleDesktopLyric() { handleAction(ACTION_TOGGLE_DESKTOP_LYRIC) }
                override fun onToggleFavorite() {
                    handleAction(ACTION_TOGGLE_FAVORITE)
                }
                // MD3Music fork v64：原子随身听 ❤️ 收藏（岛经 setRating 发 HeartRating，
                // 带的是"目标态"而不是 toggle 意图）。不走通知栏 toggleFavorite 那条链
                // —— 它依赖 navigator 上下文，后台引擎（App 未起界面）下取不到就静默
                // 失败，表现为岛上点红心毫无反应。
                override fun onSetFavorite(favorite: Boolean) {
                    dispatchVivoMixRating(favorite)
                }
                // MD3Music fork v45：原子随身听循环模式切换（岛 PLAY_MODE 命令）。
                override fun onPlayMode(mode: Int) {
                    dispatchVivoMixPlayMode(mode)
                }
                override fun onPrevious() { handleMediaButtonCommand("previous") }
                override fun onNext() { handleMediaButtonCommand("next") }
                // MediaNotificationService 的切歌命令需要带 commandId 确认；复用媒体键队列
                // 派发，避免直接 invokeMethod 时因缺少 commandId 被 Dart 端拒绝。
                override fun onPause() {
                    Log.i(TAG, "Media3 user pause intent forwarded to Flutter")
                    handleAction(ACTION_PAUSE)
                }
                // Issue #190：Dart 暂停会作废播放请求；Media3 恢复播放必须让 Dart
                // 重新走 resume()。复用媒体键队列，保留 commandId、重试与 headless 唤醒。
                override fun onPlay() {
                    Log.i(TAG, "Media3 user play intent forwarded to Flutter")
                    handleMediaButtonCommand("play")
                }
            })
        } catch (_: Throwable) {}
    }

    /// 从 SharedPreferences 恢复蓝牙歌词开关状态。
    /// Flutter 端 key 为 settings_bluetooth_lyric_enabled，原生端读取需加 flutter. 前缀。
    private fun restoreBluetoothLyricState() {
        try {
            val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            bluetoothLyricEnabled = prefs.getBoolean("flutter.settings_bluetooth_lyric_enabled", false)
        } catch (_: Exception) {}
    }

    /// 从 SharedPreferences 读取 flutter. 前缀的开关状态并恢复。
    /// Flutter SharedPreferences 在 Android 端存储于 FlutterSharedPreferences.xml，
    /// key 带 `flutter.` 前缀。
    private fun restoreLyriconStateIfNeeded() {
        val provider = lyriconProvider ?: run {
            android.util.Log.w("LyriconDebug", "restoreLyriconStateIfNeeded: provider is null")
            return
        }
        try {
            val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val enabled = prefs.getBoolean("flutter.lyricon_enabled", false)
            val displayTranslation = prefs.getBoolean("flutter.lyricon_display_translation", true)
            val displayRoma = prefs.getBoolean("flutter.lyricon_display_roma", false)
            // 记录用户意图：headless 唤醒 / 连接失败重试都依赖该标志判断是否继续重试
            setLyriconEnabledState(enabled)
            android.util.Log.d("LyriconDebug",
                "restoreLyriconStateIfNeeded: enabled=$enabled, displayTranslation=$displayTranslation, " +
                "displayRoma=$displayRoma, channelSet=${lyriconChannel != null}")
            if (enabled) {
                // 幂等：headless 唤醒时会再次调用本方法（首次在 onCreate，channel 尚为 null），
                // 只在首次真正 register，避免对 SDK 重复注册。
                if (!lyriconRegistered) {
                    provider.register()
                    lyriconRegistered = true
                    android.util.Log.d("LyriconDebug", "restoreLyriconStateIfNeeded: provider.register() done")
                }
                // 通知 Dart 端：Provider 已自动恢复 enabled 状态
                // 让 Dart 端同步 _state 并重推当前歌曲
                invokeLyriconChannelOnMain("onConnectionStateChanged", "auto_restored")
            }
            // 同步恢复 displayTranslation / displayRoma 偏好
            try { provider.player.setDisplayTranslation(displayTranslation) } catch (e: Exception) {
                android.util.Log.w("LyriconDebug", "setDisplayTranslation failed: ${e.message}")
            }
            try { provider.player.setDisplayRoma(displayRoma) } catch (e: Exception) {
                android.util.Log.w("LyriconDebug", "setDisplayRoma failed: ${e.message}")
            }
        } catch (e: Exception) {
            android.util.Log.e("LyriconDebug", "restoreLyriconStateIfNeeded failed", e)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // 2026-12-21（方案 B）：带标记的 startForegroundService 请求必须先履约
        // startForeground()（无论后面走哪个 action 分支）。
        if (intent?.getBooleanExtra(EXTRA_FOREGROUND_START_REQUEST, false) == true) {
            satisfyForegroundStartContract()
        }
        when (intent?.action) {
            ACTION_STOP -> {
                stopForeground(STOP_FOREGROUND_REMOVE)
                // MD3Music fork v34：前台登记已撤销，必须复位标志——同实例后续
                // 的 fg start（线控唤醒链）依赖 ensureForeground 重新登记，
                // flag 残留 true 会把 v32 的 5s 死线防护短路失效（服务被
                // stopForeground 后不再 startForeground，5 秒内必崩）。
                foregroundStarted = false
                releaseWakeLock()
                isNowPlaying = false
                isNowPlayingUpdatedAt = SystemClock.elapsedRealtime()
                // 停止播放/退出 App 后锁屏歌词不应残留
                LockScreenLyricActivity.dismiss()
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_PREV, ACTION_PLAY_PAUSE, ACTION_PAUSE, ACTION_NEXT,
            ACTION_TOGGLE_DESKTOP_LYRIC, ACTION_TOGGLE_FAVORITE,
            ACTION_WIDGET_PLAY_PAUSE, ACTION_WIDGET_NEXT,
            ACTION_WIDGET_CYCLE_PLAY_MODE,
            ACTION_WIDGET_FM_PLAY_PAUSE, ACTION_WIDGET_FM_TOGGLE_FAVORITE,
            ACTION_WIDGET_FM_SELECT_STATION, ACTION_WIDGET_FM_OPEN_TRACK,
            ACTION_WIDGET_FM_OPEN_PLAYER -> {
                handleAction(intent)
                return START_NOT_STICKY
            }
            // MD3Music fork v40：原子随身听列表项点播——MSS 的 playFromMediaId 钩子
            // 转发进来，从引擎通道送 'vivoMixPlay' 给 Dart（岛点歌 = 改选曲目，不是
            // 线控重放，不能走 ACTION_MEDIA_BUTTON 链）。
            ACTION_VIVO_MIX_PLAY -> {
                dispatchVivoMixPlay(intent?.getStringExtra(EXTRA_VIVO_MIX_MEDIA_ID))
                return START_NOT_STICKY
            }
            // MD3Music fork v45：原子随身听循环模式切换（MSS PLAY_MODE intent 转发）。
            ACTION_VIVO_MIX_PLAY_MODE -> {
                dispatchVivoMixPlayMode(
                    intent?.getIntExtra(EXTRA_VIVO_MIX_PLAY_MODE, 1) ?: 1)
                return START_NOT_STICKY
            }
            // MD3Music fork v66：车机语音点歌——转 Dart 按关键词搜索并起播。
            ACTION_PLAY_FROM_SEARCH -> {
                dispatchPlayFromSearch(intent?.getStringExtra(EXTRA_SEARCH_QUERY))
                return START_NOT_STICKY
            }
            // MD3Music fork v67：legacy browse 搜索——Dart 回包后由本服务结算 legacy Result。
            ACTION_BROWSE_SEARCH -> {
                dispatchBrowseSearch(
                    intent?.getStringExtra(EXTRA_SEARCH_QUERY),
                    intent?.getStringExtra(EXTRA_SEARCH_REQUEST_ID),
                )
                return START_NOT_STICKY
            }
            // MD3Music fork v67：桥接端点回候选条目（mediaId = md3srch:<n>）。
            ACTION_SEARCH_ITEM_PLAY -> {
                if (intent?.getBooleanExtra(EXTRA_SEARCH_ITEM_EXPIRED, false) == true) {
                    dispatchSearchItemExpired()
                } else {
                    dispatchSearchItemPlay(
                        intent?.getBundleExtra(EXTRA_SEARCH_ITEM_PAYLOAD),
                    )
                }
                return START_NOT_STICKY
            }
            ACTION_MEDIA_BUTTON -> {
                // 线控耳机唤醒播放：先保证前台服务状态（startForegroundService 必须尽快
                // 调用 startForeground，否则 Android 12+ 会抛 ForegroundServiceDidNotStartInTimeException）。
                // P0-3：ensureForeground 内部已按「有无活跃媒体通知」收口——已有 1001
                // 承载前台时不再发 1002，媒体键由 Media3 会话/服务链处理。
                ensureForeground()
                val command = intent?.getStringExtra(EXTRA_MEDIA_COMMAND) ?: "play"
                // MD3Music fork v21：记录唤醒来源——"car"=车机绑定触发，headless 引擎
                // 里要放开媒体会话创建（否则恢复了播放车机卡片也是空的）。
                wakeFromCarBind = intent?.getStringExtra(EXTRA_WAKE_ORIGIN) == "car"
                handleMediaButtonCommand(command)
                return START_NOT_STICKY
            }
            ACTION_UPDATE_BT_LYRIC -> {
                applyBluetoothLyric(intent?.getStringExtra(EXTRA_BT_LYRIC_TEXT) ?: "")
                return START_NOT_STICKY
            }
            ACTION_SET_BT_LYRIC_ENABLED -> {
                applyBluetoothLyricEnabled(intent?.getBooleanExtra(EXTRA_BT_LYRIC_ENABLED, false) ?: false)
                return START_NOT_STICKY
            }
            // 适配 CarWith：车机投屏逐句歌词（前台 MainActivity / headless 通道都汇到这里）。
            ACTION_UPDATE_CAR_LYRIC -> {
                applyCarWithLyricLine(
                    intent?.getStringExtra(EXTRA_CAR_LYRIC_TEXT) ?: "",
                    intent?.getBooleanExtra(EXTRA_CAR_LYRIC_ENABLED, false) ?: false,
                )
                return START_NOT_STICKY
            }
            ACTION_UPDATE_LYRIC_INFO -> {
                applyLyricInfoUpdate(
                    intent?.getStringExtra(EXTRA_LYRIC_INFO) ?: "",
                    intent?.getStringExtra(EXTRA_MEDIA_ID) ?: "",
                    intent?.getIntExtra(EXTRA_LYRIC_SESSION_GENERATION, 0) ?: 0,
                    if (intent?.hasExtra(EXTRA_HAS_LYRIC_TRANSLATION) == true)
                        intent.getBooleanExtra(EXTRA_HAS_LYRIC_TRANSLATION, false)
                    else null
                )
                return START_NOT_STICKY
            }
            ACTION_REFRESH_FOREGROUND -> {
                // 阶段8：桌面歌词关闭（让位结束），立即恢复保活前台
                refreshKeepaliveForeground()
                return START_NOT_STICKY
            }
        }

        // P0-4: sticky 重启拿不到 intent，无法恢复播放；非播放态下不再拉起空服务，
        // 避免留下空标题保活通知与无人管理的 FGS。播放连续性靠 FGS，不靠 sticky。
        if (intent == null && !lastIsPlaying) {
            stopSelf()
            return START_NOT_STICKY
        }

        val mediaId = intent?.getStringExtra(EXTRA_MEDIA_ID) ?: ""
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: ""
        val artist = intent?.getStringExtra(EXTRA_ARTIST) ?: ""
        val artUrl = intent?.getStringExtra(EXTRA_ART_URL)
        val fallbackFilePath = intent?.getStringExtra(EXTRA_FALLBACK_FILE_PATH)
        val isPlaying = intent?.getBooleanExtra(EXTRA_IS_PLAYING, false) ?: false
        val position = intent?.getLongExtra(EXTRA_POSITION, 0L) ?: 0L
        val duration = intent?.getLongExtra(EXTRA_DURATION, 0L) ?: 0L
        val desktopLyricEnabled =
            intent?.getBooleanExtra(EXTRA_DESKTOP_LYRIC_ENABLED, false) ?: false
        val isFavorited =
            intent?.getBooleanExtra(EXTRA_IS_FAVORITED, false) ?: false

        // WakeLock 在 showNotification 之前处理：
        // showNotification 内含封面线程/startForeground/MediaSession 更新，
        // 若其抛异常会跳过 releaseWakeLock，导致暂停后 CPU 无法休眠（功耗降不下来）。
        // 提前处理保证 isPlaying=false 时 WakeLock 一定被释放。
        if (isPlaying) {
            acquireWakeLock(this)
        } else {
            // P0: 暂停时立即释放 WakeLock，避免 CPU 无法休眠造成耗电
            releaseWakeLock()
        }

        // MD3Music fork v32：default 分支也履行 5s 死线——电量/权限驱动的
        // startForegroundService 拉起后若 startForeground 被拒，ensureForeground
        // 的 catch 会自停（规避 RemoteServiceException）；服务已在前台时它短路。
        ensureForeground()

        showNotification(
            mediaId,
            title,
            artist,
            artUrl,
            fallbackFilePath,
            isPlaying,
            position,
            duration,
            desktopLyricEnabled,
            isFavorited
        )

        return START_NOT_STICKY
    }

    /// P0-3：onStartCommand（Intent 兜底路径）与 headless / 前台通道直调共用。
    private fun applyBluetoothLyric(text: String) {
        currentBtLyricText = text
        refreshMetadata()
    }

    private fun applyBluetoothLyricEnabled(enabled: Boolean) {
        bluetoothLyricEnabled = enabled
        refreshMetadata()
    }

    /// P0-3：hideNotification 的共用实现（headless 通道 / 前台复用缓存引擎通道）。
    private fun performHideNotification() {
        stopForeground(STOP_FOREGROUND_REMOVE)
        // MD3Music fork v34：同 ACTION_STOP，前台登记撤销后复位标志。
        foregroundStarted = false
        releaseWakeLock()
        isNowPlaying = false
        isNowPlayingUpdatedAt = SystemClock.elapsedRealtime()
        LockScreenLyricActivity.dismiss()
        stopSelf()
    }

    private fun applyLyricInfoUpdate(
        incomingLyricInfo: String,
        incomingMediaId: String,
        incomingGeneration: Int,
        explicitHasTranslation: Boolean?
    ) {
        if (incomingGeneration > 0 &&
            currentLyricSessionGeneration > 0 &&
            incomingGeneration < currentLyricSessionGeneration) {
            Log.w(
                TAG,
                "Ignored stale lyricInfo generation=$incomingGeneration " +
                    "current=$currentLyricSessionGeneration"
            )
            return
        }
        currentLyricInfo = incomingLyricInfo
        currentLyricInfoMediaId = incomingMediaId
        currentLyricSessionGeneration = incomingGeneration
        hasLyricTranslation = explicitHasTranslation ?: try {
            if (incomingLyricInfo.isEmpty()) false
            else org.json.JSONObject(incomingLyricInfo).let {
                it.optString("translationLyric").isNotEmpty() ||
                    it.optString("translation") == "lrc"
            }
        } catch (_: Exception) {
            false
        }
        Log.i(
            TAG,
            "LyricInfo updated hasTranslation=$hasLyricTranslation " +
                "payloadChars=${currentLyricInfo.length} " +
                "mediaIdMatched=${incomingMediaId.isEmpty() || incomingMediaId == originalMediaId} " +
                "generation=$incomingGeneration"
        )
        refreshMetadata()
        // MD3Music fork（实锤修复）：startVivoAtomicTimer 此前无任何调用点——25s
        // lrc_change 重发兜底从未生效（死代码）。原子随身听在首次发送之后才连上时
        // 拿不到歌词，且熄屏/暂停（30s 心跳停跑）期间完全没有重发。歌词就绪时启动
        // 定时器（每首歌随 lyricInfo 推送重置；无歌词时 pushVivoAtomicExtras 安全跳过）。
        if (lastIsPlaying && currentLyricInfo.isNotEmpty()) startVivoAtomicTimer()
    }

    /** MediaSession / 广播接收器的既有入口：只有 action、无参数。 */
    private fun handleAction(action: String) {
        handleAction(Intent().apply { this.action = action })
    }

    private fun handleAction(intent: Intent?) {
        val action = intent?.action ?: return
        val engine = flutterEngine ?: staticFlutterEngine
        if (engine != null) {
            val method = when (action) {
                ACTION_PREV -> "previous"
                ACTION_PAUSE -> "pause"
                ACTION_PLAY_PAUSE, ACTION_WIDGET_PLAY_PAUSE -> "togglePlayPause"
                ACTION_NEXT, ACTION_WIDGET_NEXT -> "next"
                ACTION_TOGGLE_DESKTOP_LYRIC -> "toggleDesktopLyric"
                ACTION_TOGGLE_FAVORITE -> "toggleFavorite"
                ACTION_WIDGET_CYCLE_PLAY_MODE -> "cyclePlayMode"
                // 私人FM小部件动作（PersonalFmWidgetProvider 转发）
                ACTION_WIDGET_FM_PLAY_PAUSE -> "widgetFmPlayPause"
                ACTION_WIDGET_FM_TOGGLE_FAVORITE -> "widgetFmToggleFavorite"
                ACTION_WIDGET_FM_SELECT_STATION -> "widgetFmSelectStation"
                ACTION_WIDGET_FM_OPEN_TRACK -> "widgetFmOpenTrack"
                ACTION_WIDGET_FM_OPEN_PLAYER -> "widgetFmOpenPlayer"
                else -> return
            }
            // FM 动作携带参数：档位下标（Int）/ 歌曲 hash（String），其余为 null
            val args: Any? = when (action) {
                ACTION_WIDGET_FM_SELECT_STATION ->
                    intent.getIntExtra(EXTRA_FM_ACTION_STATION_INDEX, 0)
                ACTION_WIDGET_FM_OPEN_TRACK ->
                    intent.getStringExtra(EXTRA_FM_ACTION_TRACK_HASH)
                else -> null
            }
            MethodChannel(engine.dartExecutor.binaryMessenger, "com.md3music.md3music/floating_lyric")
                .invokeMethod(method, args)
        }
    }

    /// MD3Music fork v40：原子随身听列表项点播——把岛点的 media id 送回 Dart，
    /// 由 Dart 按 `<来源>:<songId>` 从对应列表里找 Song 再播（稳定寻址，不受
    /// 队列位移影响）。action 与 playFromMediaId 钩子的链路见
    /// MD3MusicMediaSessionService 的注释。
    private fun dispatchVivoMixPlay(mediaId: String?) {
        if (mediaId.isNullOrEmpty()) return
        val engine = flutterEngine ?: staticFlutterEngine
        if (engine == null) {
            return
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "com.md3music.md3music/floating_lyric")
            .invokeMethod("vivoMixPlay", mapOf("mediaId" to mediaId))
    }

    /// MD3Music fork v45：原子随身听循环模式切换——转发 Dart
    /// （mode 1=列表 / 2=单曲 / 3=随机；Dart 侧 setLoopMode/setShuffle）。
    private fun dispatchVivoMixPlayMode(mode: Int) {
        val engine = flutterEngine ?: staticFlutterEngine
        if (engine == null) {
            return
        }
        runOnMainThread {
            MethodChannel(
                engine.dartExecutor.binaryMessenger,
                "com.md3music.md3music/floating_lyric",
            ).invokeMethod("vivoMixPlayMode", mapOf("mode" to mode))
        }
    }

    // MD3Music fork v64：岛 ❤️ 收藏目标态 → 转发 Dart（Dart 按目标态收藏/取消）。
    // 与 dispatchVivoMixPlayMode 同链路：MethodChannel 打到 Flutter 引擎。
    private fun dispatchVivoMixRating(favorite: Boolean) {
        val engine = flutterEngine ?: staticFlutterEngine
        if (engine == null) {
            return
        }
        runOnMainThread {
            MethodChannel(
                engine.dartExecutor.binaryMessenger,
                "com.md3music.md3music/floating_lyric",
            ).invokeMethod("vivoMixRating", mapOf("favorite" to favorite))
        }
    }

    /// MD3Music fork v66：车机语音点歌——把关键词转给 Dart（搜索 + 打分择优 + 整批入队）。
    /// 与 vivo 点播同口径：引擎不可用直接丢弃（会话由该引擎创建，引擎在则会话在）。
    /// `playFromSearch` 没有标准失败回调，成败反馈只能靠 Dart 侧 toast。
    private fun dispatchPlayFromSearch(query: String?) {
        if (query.isNullOrBlank()) return
        val engine = flutterEngine ?: staticFlutterEngine
        if (engine == null) {
            Log.w(TAG, "playFromSearch dropped: no engine, q=$query")
            return
        }
        runOnMainThread {
            MethodChannel(engine.dartExecutor.binaryMessenger, "com.md3music.md3music/floating_lyric")
                .invokeMethod("playFromSearch", mapOf("query" to query))
        }
    }

    /// MD3Music fork v67：legacy browse 搜索——Dart 返回候选列表后转成 legacy
    /// MediaItem 并结算 Result。空结果必须回 emptyList()：回 null 会被框架转成
    /// RESULT_ERROR，桥接端会当成"搜索未实现"而关闭入口。
    private fun dispatchBrowseSearch(query: String?, requestId: String?) {
        if (requestId.isNullOrEmpty()) return
        if (query.isNullOrBlank()) {
            BrowseSearchRegistry.settleEmpty(requestId)
            return
        }
        val engine = flutterEngine ?: staticFlutterEngine
        if (engine == null) {
            Log.w(TAG, "browseSearch dropped: no engine, q=$query")
            BrowseSearchRegistry.settleEmpty(requestId)
            return
        }
        runOnMainThread {
            try {
                MethodChannel(
                    engine.dartExecutor.binaryMessenger,
                    "com.md3music.md3music/floating_lyric",
                ).invokeMethod(
                    "browseSearch",
                    mapOf("query" to query, "requestId" to requestId),
                    object : MethodChannel.Result {
                        override fun success(result: Any?) {
                            BrowseSearchRegistry.settle(requestId, buildSearchItems(result))
                        }

                        override fun error(
                            errorCode: String,
                            errorMessage: String?,
                            errorDetails: Any?,
                        ) {
                            Log.w(TAG, "browseSearch error: $errorCode $errorMessage")
                            BrowseSearchRegistry.settleEmpty(requestId)
                        }

                        override fun notImplemented() {
                            Log.w(TAG, "browseSearch notImplemented")
                            BrowseSearchRegistry.settleEmpty(requestId)
                        }
                    },
                )
            } catch (t: Throwable) {
                Log.w(TAG, "browseSearch invoke failed", t)
                BrowseSearchRegistry.settleEmpty(requestId)
            }
        }
    }

    /// 把 Dart 回传的 `List<Map>` 转成 legacy 候选条目。
    /// mediaId 用不透明序号 `md3srch:<n>`，完整 payload 存进 BrowseSearchRegistry，
    /// 供后续 playFromMediaId 回播时精确还原（hash/albumId/albumAudioId 缺一不可）。
    private fun buildSearchItems(raw: Any?): List<MediaBrowserCompat.MediaItem> {
        val list = raw as? List<*> ?: return emptyList()
        val items = ArrayList<MediaBrowserCompat.MediaItem>(list.size)
        for (entry in list) {
            val map = entry as? Map<*, *> ?: continue
            val hash = map["id"] as? String
            if (hash.isNullOrEmpty()) continue
            val payload = hashMapOf<String, Any?>(
                "id" to hash,
                "title" to map["title"],
                "artist" to map["artist"],
                "album" to map["album"],
                "albumId" to map["albumId"],
                "albumAudioId" to map["albumAudioId"],
                "artworkUri" to map["artworkUri"],
                "durationMs" to map["durationMs"],
            )
            val mediaId = BrowseSearchRegistry.putPayload(payload)
            val builder = MediaDescriptionCompat.Builder().setMediaId(mediaId)
            (map["title"] as? String)?.let { builder.setTitle(it) }
            (map["artist"] as? String)?.let { builder.setSubtitle(it) }
            (map["artworkUri"] as? String)?.let { builder.setIconUri(Uri.parse(it)) }
            val extras = Bundle()
            (map["durationMs"] as? Number)?.let { extras.putLong("duration_ms", it.toLong()) }
            builder.setExtras(extras)
            items.add(
                MediaBrowserCompat.MediaItem(
                    builder.build(),
                    MediaBrowserCompat.MediaItem.FLAG_PLAYABLE,
                )
            )
        }
        return items
    }

    /// MD3Music fork v67：桥接端点回候选条目——payload 原样回传 Dart 起播。
    private fun dispatchSearchItemPlay(payload: Bundle?) {
        val engine = flutterEngine ?: staticFlutterEngine
        if (engine == null || payload == null) {
            dispatchSearchItemExpired()
            return
        }
        val args = HashMap<String, Any?>()
        for (key in payload.keySet()) {
            when (val value = payload.get(key)) {
                is String -> args[key] = value
                is Int -> args[key] = value
                is Long -> args[key] = value
                is Double -> args[key] = value
                is Boolean -> args[key] = value
                else -> Unit
            }
        }
        runOnMainThread {
            MethodChannel(engine.dartExecutor.binaryMessenger, "com.md3music.md3music/floating_lyric")
                .invokeMethod("searchResultPlay", args)
        }
    }

    /// MD3Music fork v67：候选条目已失效（进程重启 / TTL 过期 / 无引擎）——提示重搜。
    private fun dispatchSearchItemExpired() {
        val engine = flutterEngine ?: staticFlutterEngine ?: return
        runOnMainThread {
            MethodChannel(engine.dartExecutor.binaryMessenger, "com.md3music.md3music/floating_lyric")
                .invokeMethod("searchItemExpired", null)
        }
    }

    /// 解决方案B阶段5：前台服务保活通知。
    /// 展示层已由媒体3 now-playing 通知（MD3MusicMediaSessionService）承载，本服务仍需保持前台
    /// （后台 Flutter 引擎/WakeLock 保活）。
    ///
    /// 阶段7（关键修复）：不再使用 Android 14+ 的 STOP_FOREGROUND_DETACH。
    /// 实测（2026-08-30）DETACH 移除通知后，系统/部分 ROM 会把服务从 FGS 降级为普通 SVC
    /// （日志：Service.startForeground() not allowed due to mAllowStartForeground false；
    /// uidState: SVC；code:DENIED），此时进程变为后台状态 → 后台网络被系统/ROM 限制 →
    /// 挂后台切歌时 URL/歌词/封面等新连接全部失败（现象：像断网但没断网）。
    /// 改为常驻 startForeground：保活通知走 IMPORTANCE_MIN 静默渠道，
    /// 通知对象持续存在，服务保持 FGS，进程不降级，后台网络不受限。
    private fun startForegroundDetached(builder: NotificationCompat.Builder) {
        // 不再给桌面歌词或 Media3 服务让位。播放服务自身保持 FGS，避免其他前台
        // 服务状态切换期间出现保活空档，导致后台网络、切歌和歌曲留存被系统限制。
        try {
            startForeground(NOTIFICATION_ID, builder.build())
            foregroundStarted = true
            Log.d(TAG, "startForegroundDetached: foreground kept (no detach)")
        } catch (e: Throwable) {
            // 阶段6修复：导航等 App 夺走音频焦点后本 App 转后台，此时通知更新触发
            // 的服务启动可能被系统拒绝（ForegroundServiceStartNotAllowedException，
            // mAllowStartForeground=false）。必须吞掉并自停，防止：
            // 1) 本次 startForeground 抛异常直接闪退；
            // 2) startForegroundService 已拉起服务但未成功 startForeground 时，
            //    5 秒后触发 RemoteServiceException("did not call startForeground") 二次崩溃。
            // 播放本身由媒体3会话承载（MD3MusicMediaSessionService），本服务自停不影响播放。
            Log.w(TAG, "startForegroundDetached rejected: ${e.javaClass.simpleName}: ${e.message}")
            // MD3Music fork（方案B·封面修复）：仅当服务尚未成功进入前台时才自停
            // （防 startForegroundService 已拉起但未 startForeground 的 5 秒崩溃）。
            // 若服务已在运行（foregroundStarted=true，本次只是通知更新被拒），保留服务，
            // 否则 onDestroy 会 recycle lastArtBitmap，导致后台封面线程注入时
            // bitmap 已被回收（Can't compress a recycled bitmap），封面缺失。
            if (!foregroundStarted) {
                try { stopSelf() } catch (_: Throwable) {}
            }
        }
    }

    /// 保活通知 Builder（渠道 KEEPALIVE_CHANNEL_ID，通知 id 固定 [NOTIFICATION_ID]）。
    /// 渠道必须与 showNotification/refreshKeepaliveForeground 一致：旧的 md3music_audio_playback
    /// 渠道曾发「准备播放」占位，随后保活通知换渠道发布，两个渠道的通知被
    /// SystemUI 当成两条并存 —— 播放后「准备播放」仍滞留通知栏（issue #245）。
    private fun buildKeepaliveNotification(): NotificationCompat.Builder =
        NotificationCompat.Builder(this, KEEPALIVE_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_monochrome)
            .setContentTitle("")
            .setContentText(KEEPALIVE_NOTIFICATION_TEXT)
            .setContentIntent(launchPendingIntent())
            .setOngoing(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setSilent(true)

    /// 前台服务占位通知：唤醒场景下服务可能刚被 startForegroundService 拉起，
    /// 需要尽快进入前台。媒体3会话通知接管内容渲染（MD3MusicMediaSessionService
    /// 的 provider 链），本占位只负责在 5s 死线内完成 startForeground 登记并
    /// 在被系统拒绝时自停（startForegroundDetached 的 catch 崩溃防护依赖
    /// foregroundStarted 只在成功后置位）。
    private fun ensureForeground() {
        if (foregroundStarted) return
        // P0-3: 已有活跃 Media3 会话通知（1001）承载前台时，1002 保活通知冗余，
        // 不再 startForeground 发布；仅无媒体会话（桌面歌词常驻等）才走占位前台。
        if (AudioPlayer.hasActiveMediaNotification()) return
        try {
            startForegroundDetached(buildKeepaliveNotification())
        } catch (_: Exception) {}
    }

    /// 2026-12-21（方案 B · 后台 startForegroundService 死线）：调用方用
    /// startForegroundService() 拉起本服务时（Intent 带 [EXTRA_FOREGROUND_START_REQUEST]），
    /// 本次 onStartCommand 必须留下一次 startForeground() 调用，否则系统按
    /// ForegroundServiceDidNotStartInTime 拆服务，并在主线程抛 RemoteServiceException
    /// 直接闪退（Android 17 / HyperOS 实测后台请求约 0.5 秒就结算）。
    ///
    /// - 已在保活前台（foregroundStarted）→ 同 id 重复 startForeground 幂等履约；
    /// - 无 Media3 媒体通知 → 走 ensureForeground 正式登记 1002 保活前台；
    /// - 已有 Media3 通知（1001）承载前台（P0-3 不并发布 1002）→ 先 startForeground
    ///   履约，随即 stopForeground 摘除，不常驻、不与 1001 并存。
    private fun satisfyForegroundStartContract() {
        if (foregroundStarted) {
            try {
                startForeground(NOTIFICATION_ID, buildKeepaliveNotification().build())
            } catch (_: Throwable) {}
            return
        }
        if (!AudioPlayer.hasActiveMediaNotification()) {
            ensureForeground()
            return
        }
        try {
            startForeground(NOTIFICATION_ID, buildKeepaliveNotification().build())
            stopForeground(STOP_FOREGROUND_REMOVE)
            foregroundStarted = false
            Log.d(TAG, "foreground start contract satisfied transiently (media notification active)")
        } catch (e: Throwable) {
            Log.w(TAG, "satisfyForegroundStartContract rejected: ${e.javaClass.simpleName}: ${e.message}")
            // 未能进入前台（系统拒绝等）→ 自停，撤掉未履约的 fgRequired，避免死线二次崩溃。
            if (!foregroundStarted) {
                try { stopSelf() } catch (_: Throwable) {}
            }
        }
    }

    /// 桌面歌词关闭后立即确认播放服务仍处于保活前台。
    /// 复用 KEEPALIVE_CHANNEL_ID 通知，不等下一次 30s 周期通知更新。
    private fun refreshKeepaliveForeground() {
        // 仅在播放中恢复保活前台。暂停/已停止不恢复：暂停期间无切歌需求，
        // 且本次 startService 若新建了服务实例（服务已被 stopSelf）应立即自停，
        // 避免「停止播放后关桌面歌词」残留一个常驻前台服务。
        if (!lastIsPlaying) {
            try { stopSelf() } catch (_: Throwable) {}
            return
        }
        // P0-3: 已有活跃媒体通知承载前台时不重建 1002；摘掉本服务旧的保活登记，
        // 避免与 1001 并存。服务保留（仍承担歌词/车机回调转发），不 stopSelf。
        if (AudioPlayer.hasActiveMediaNotification()) {
            try {
                stopForeground(STOP_FOREGROUND_REMOVE)
                foregroundStarted = false
            } catch (_: Throwable) {}
            return
        }
        try {
            val pendingIntent = launchPendingIntent()
            val builder = NotificationCompat.Builder(this, KEEPALIVE_CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_launcher_monochrome)
                .setContentTitle("")
                .setContentText(KEEPALIVE_NOTIFICATION_TEXT)
                .setContentIntent(pendingIntent)
                .setOngoing(true)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setPriority(NotificationCompat.PRIORITY_MIN)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .setSilent(true)
            startForegroundDetached(builder)
        } catch (_: Throwable) {}
    }

    /// 线控耳机媒体键 → 派发命令到 Dart 端。
    /// - 进程存活：复用现有 FlutterEngine（含 MainActivity 缓存的引擎）
    /// - 进程被杀：创建后台 FlutterEngine 启动 App，恢复上次播放状态后执行命令
    ///
    /// 唤醒期间可能连续收到多个按键，这里只保留最新待执行命令，并为重试保留稳定 ID。
    private fun handleMediaButtonCommand(command: String) {
        val method = when (command) {
            "play" -> "play"
            "pause", "stop" -> "pause"
            "next" -> "next"
            "previous" -> "previous"
            "seekForward" -> "seekForward"
            "seekBack" -> "seekBack"
            else -> "play"
        }
        if (mediaCommandQueue.offer(method)) launchMediaCommandDispatcher()
    }

    private fun launchMediaCommandDispatcher() {
        Thread {
            try {
                val engine = obtainFlutterEngine()
                if (engine != null) {
                    // MD3Music fork v28d：复用路径补会话口径——headless 时代若曾按
                    // 「非车唤醒」把会话创建禁掉，之后车机 bind 复用旧引擎派发 play
                    // 会因会话未启用而拿不到卡片；只在车机唤醒来源放开（只升不降，
                    // 非 car 派发保持既有口径不动）。
                    if (wakeFromCarBind) {
                        try {
                            com.ryanheise.just_audio.AudioPlayer.setMediaSessionEnabled(true)
                        } catch (_: Throwable) {}
                    }
                    dispatchToDartWithRetry(engine)
                } else {
                    createHeadlessEngineAndDispatch()
                }
            } catch (e: Exception) {
                Log.w(TAG, "media command dispatch failed: $e")
                // 此前只进 logcat，环形与落盘双盲（2026-11-05 报告问题 #3）：
                // 信号到了但派发炸掉时，诊断包同样无从判断，这里补齐。
                // 罕见事件（派发重试全失败才走到），不违反 RingLog 低频约束。
                RingLog.e("MediaCmd", "media command dispatch failed", e)
                CarPowerLogFile.write(
                    this@AudioPlaybackService,
                    "dispatch failed (cmd queue): ${e.message}"
                )
                mediaCommandQueue.discardPending()
            } finally {
                if (mediaCommandQueue.finishDispatch()) launchMediaCommandDispatcher()
            }
        }.start()
    }

    private fun takeMediaCommand(): LatestMediaCommandQueue.Command? = mediaCommandQueue.take()

    /// 找到可用的 FlutterEngine：实例字段 → 静态引用 → FlutterEngineCache。
    /// 已销毁的引擎（isExecutingDart() == false）会被跳过，避免对死引擎派发命令。
    private fun obtainFlutterEngine(): FlutterEngine? {
        val candidates = listOfNotNull(
            flutterEngine,
            staticFlutterEngine,
            FlutterEngineCache.getInstance().get("md3music_engine"),
        )
        for (engine in candidates) {
            if (engine.dartExecutor.isExecutingDart()) {
                if (engine !== staticFlutterEngine) staticFlutterEngine = engine
                if (engine !== flutterEngine) flutterEngine = engine
                return engine
            }
        }
        return null
    }

    /// 进程存活场景：Dart 端可能仍在初始化（PlayerProvider 恢复状态中）。
    /// 仅当派发失败（channel 尚未注册）时重试；成功后即停止，避免对已开始播放的
    /// 歌曲重复调用 resume 造成音量波动。每次重试都取「最新」命令，唤醒期间的
    /// 双击（play→next）能正确合并为 next。
    ///
    /// 同步执行（调用方已在后台线程），复用相同命令 ID 做有界重试。
    private fun dispatchToDartWithRetry(engine: FlutterEngine) {
        while (true) {
            val command = takeMediaCommand() ?: return
            var delivered = false
            for (attempt in 0 until 3) {
                if (dispatchOnce(engine, command)) {
                    delivered = true
                    break
                }
                mediaCommandQueue.requeueIfEmpty(command)
                if (!mediaCommandQueue.hasPending()) break
                val pending = takeMediaCommand() ?: break
                if (pending.id != command.id) {
                    mediaCommandQueue.requeueIfEmpty(pending)
                    break
                }
                if (attempt < 2) Thread.sleep(500)
            }
            if (!delivered) {
                mediaCommandQueue.dropIfPending(command.id)
                Log.e(TAG, "media command ${command.method} exhausted retries")
                // 罕见事件（重试全失败），走 RingLog 合规；落盘供断电后取证。
                RingLog.e("MediaCmd", "media command ${command.method} exhausted retries")
                CarPowerLogFile.write(
                    this@AudioPlaybackService,
                    "dispatch exhausted retries: ${command.method}"
                )
            }
        }
    }

    /// 进程被杀场景：创建后台 FlutterEngine 运行完整 App（main() → runApp →
    /// PlayerProvider 自动恢复上次播放状态），等待 Dart 端上报 playerReady 后
    /// 派发命令完成「唤醒播放」。引擎放入 FlutterEngineCache，用户随后打开 App
    /// 时由 MainActivity 复用（provideFlutterEngine），避免双引擎冲突。
    ///
    /// 线程注意：FlutterEngine 必须在主线程创建并执行入口（引擎的平台线程即创建
    /// 线程，后台线程创建会导致后续 MainActivity 复用/UI 附着失败）。
    /// 本方法在调用方（handleMediaButtonCommand 的后台线程）内同步执行；
    /// 外层通过队列原子收尾，确保执行期间新到的命令会启动下一轮派发。
    private fun createHeadlessEngineAndDispatch() {
        // MD3Music fork（方向1）：headless 引擎帧的播放器不创建媒体3会话，
        // 使系统仅暴露前台 UI 播放器的会话，杜绝「媒体卡片暂停 vs app 内播放」不同步。
        // MD3Music fork v21（连车拉起）：车机绑定唤醒的派发例外——演示恢复态没有
        // 会话车机卡片就是空的，此时放开会话创建（引擎复用机制保证无双引擎冲突）。
        try { AudioPlayer.setMediaSessionEnabled(wakeFromCarBind) } catch (_: Throwable) {}
        val engineLatch = CountDownLatch(1)
        val creationRequest = CancellableMainThreadTask()
        val createdEngine = arrayOfNulls<FlutterEngine>(1)
        val mainHandler = Handler(Looper.getMainLooper())
        val createEngineTask = Runnable {
            try {
                creationRequest.run {
                    val existing = obtainFlutterEngine()
                    if (existing != null) {
                        createdEngine[0] = existing
                        if (!creationRequest.commit()) createdEngine[0] = null
                        return@run
                    }

                    val engine = FlutterEngine(applicationContext, null, false)
                    createdEngine[0] = engine
                    if (creationRequest.isCancelled) {
                        MainActivity.unregisterPlaybackPlugins(engine)
                        engine.destroy()
                        createdEngine[0] = null
                        return@run
                    }
                    // 此构造显式关闭自动注册，因此在这里统一注册一次插件。
                    GeneratedPluginRegistrant.registerWith(engine)
                    if (creationRequest.isCancelled) {
                        MainActivity.unregisterPlaybackPlugins(engine)
                        engine.destroy()
                        createdEngine[0] = null
                        return@run
                    }
                    setupHeadlessChannels(engine)
                    if (creationRequest.isCancelled) {
                        MainActivity.unregisterPlaybackPlugins(engine)
                        engine.destroy()
                        createdEngine[0] = null
                        return@run
                    }
                    FlutterEngineCache.getInstance().put("md3music_engine", engine)
                    staticFlutterEngine = engine
                    flutterEngine = engine
                    // 资源发布与超时取消使用同一状态门：超时先赢则撤销并销毁；
                    // 提交先赢则后续派发可以复用缓存引擎，不会重复创建。
                    if (!creationRequest.commit()) {
                        FlutterEngineCache.getInstance().remove("md3music_engine")
                        staticFlutterEngine = null
                        flutterEngine = null
                        MainActivity.unregisterPlaybackPlugins(engine)
                        engine.destroy()
                        createdEngine[0] = null
                        return@run
                    }
                    engine.dartExecutor.executeDartEntrypoint(
                        DartExecutor.DartEntrypoint.createDefault()
                    )
                }
            } catch (e: Exception) {
                val engine = createdEngine[0]
                if (engine != null && !engine.dartExecutor.isExecutingDart()) {
                    if (FlutterEngineCache.getInstance().get("md3music_engine") === engine) {
                        FlutterEngineCache.getInstance().remove("md3music_engine")
                    }
                    if (staticFlutterEngine === engine) staticFlutterEngine = null
                    if (flutterEngine === engine) flutterEngine = null
                    MainActivity.unregisterPlaybackPlugins(engine)
                    engine.destroy()
                    createdEngine[0] = null
                }
                Log.w(TAG, "headless engine create failed: $e")
            } finally {
                engineLatch.countDown()
            }
        }
        val mainHandlerAccepted = mainHandler.post(createEngineTask)
        if (!mainHandlerAccepted) {
            Log.e(TAG, "headless engine creation could not be posted; media command dropped")
            mediaCommandQueue.discardPending()
            return
        }
        try {
            if (!engineLatch.await(5, TimeUnit.SECONDS)) {
                if (creationRequest.cancel()) {
                    mainHandler.removeCallbacks(createEngineTask)
                    Log.e(TAG, "headless engine creation timed out; media command dropped")
                    mediaCommandQueue.discardPending()
                    return
                }
                // 任务已提交或已结束；保持命令派发有界，不在超时后无限等主线程。
            }
            val engine = createdEngine[0]
            if (engine == null || !engine.dartExecutor.isExecutingDart()) {
                mediaCommandQueue.discardPending()
                return
            }
            // 等待 Dart 端 PlayerProvider 完成状态恢复（本地歌曲快，在线歌曲走 API 较慢）
            for (i in 0 until 30) {
                if (playerReadyEngine === engine) break
                Thread.sleep(1000)
            }
            if (playerReadyEngine !== engine) {
                Log.e(TAG, "playerReady timed out for current engine; media command dropped")
                mediaCommandQueue.discardPending()
                return
            }
            Log.i(
                TAG,
                "headless playerReady confirmed for engine=${System.identityHashCode(engine)}; dispatching pending media command",
            )
            // playerReady 意味着 Dart main() 已跑完 runApp，Lyricon 反向 handler
            // 必然已注册，此时补发 auto_restored 事件才可靠（setupHeadlessChannels
            // 里那次可能因 Dart 尚未注册 handler 而丢消息）。幂等：register 已由
            // onCreate 完成，这里只负责把事件送达 Dart。
            restoreLyriconStateIfNeeded()
            dispatchToDartWithRetry(engine)
        } catch (e: Exception) {
            Log.w(TAG, "headless media command dispatch failed: $e")
            mediaCommandQueue.discardPending()
        }
    }

    /// 在主线程通过 MethodChannel 派发一次命令到 Dart 端。
    /// 返回是否成功（Dart 端 handler 已注册且方法被处理）。
    /// 注意：handler 注册 ≠ PlayerProvider 就绪，play 命令的就绪时序由
    /// playerReady 信号保证（headless 场景）。
    private fun dispatchOnce(
        engine: FlutterEngine,
        command: LatestMediaCommandQueue.Command,
    ): Boolean {
        val latch = CountDownLatch(1)
        val dispatched = arrayOf(false)
        runOnMainThread {
            try {
                MethodChannel(
                    engine.dartExecutor.binaryMessenger,
                    "com.md3music.md3music/floating_lyric"
                ).invokeMethod(
                    command.method,
                    mapOf("commandId" to command.id),
                    object : MethodChannel.Result {
                        override fun success(result: Any?) {
                            dispatched[0] = result == true
                            latch.countDown()
                        }

                        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                            latch.countDown()
                        }

                        override fun notImplemented() {
                            latch.countDown()
                        }
                    },
                )
            } catch (_: Exception) {
                latch.countDown()
            }
        }
        try {
            latch.await(2, TimeUnit.SECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
        return dispatched[0]
    }

    private fun runOnMainThread(block: () -> Unit) {
        val handler = Handler(Looper.getMainLooper())
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            handler.post(block)
        }
    }

    /**
     * P0-1：把全局屏幕亮灭转发给 Dart（未开启桌面悬浮窗时同样生效）。
     * 与 FloatingLyricService 的转发重复到达时 Dart 侧按幂等处理。
     */
    private fun dispatchScreenStateToDart(screenOn: Boolean) {
        val engine = obtainFlutterEngine() ?: return
        runOnMainThread {
            ScreenStateBridge.dispatchScreenState(engine, screenOn)
        }
    }

    /// 为后台（headless）FlutterEngine 注册原生端 MethodChannel handler。
    /// MainActivity 正常启动时会注册完整 handler（含桌面歌词等）；进程被杀后由
    /// 本服务兜底注册，保证通知栏 / MediaSession 在唤醒场景下仍能正常更新。
    private fun setupHeadlessChannels(engine: FlutterEngine) {
        try {
            MethodChannel(
                engine.dartExecutor.binaryMessenger,
                "com.md3music.md3music/floating_lyric"
            ).setMethodCallHandler { call, result ->
                when (call.method) {
                    "playerReady" -> {
                        markPlayerReady(engine)
                        Log.i(
                            TAG,
                            "headless playerReady received for engine=${System.identityHashCode(engine)}",
                        )
                        result.success(null)
                    }
                    "showNotification", "updateNotification" -> {
                        showNotification(
                            mediaId = call.argument<String>("songId") ?: "",
                            title = call.argument<String>("title") ?: "",
                            artist = call.argument<String>("artist") ?: "",
                            artUrl = call.argument<String>("artUrl"),
                            fallbackFilePath = call.argument<String>("fallbackFilePath"),
                            isPlaying = call.argument<Boolean>("isPlaying") ?: false,
                            position = call.argument<Number>("position")?.toLong() ?: 0L,
                            duration = call.argument<Number>("duration")?.toLong() ?: 0L,
                            desktopLyricEnabled = call.argument<Boolean>("desktopLyricEnabled") ?: false,
                            isFavorited = call.argument<Boolean>("isFavorited") ?: false,
                        )
                        result.success(true)
                    }
                    "updateVivoMixLists" -> {
                        // MD3Music fork v39：原子随身听三棵列表树的快照（Dart 推来）。
                        updateVivoMixLists(call.arguments)
                        result.success(true)
                    }
                    "updateVivoMixState" -> {
                        // MD3Music fork v50：岛状态回显（循环模式 + 当前曲红心）→
                        // metadata 重发（岛只在 metadata 变化时读这两个值）。
                        updateVivoMixState(call.arguments)
                        result.success(true)
                    }
                    "refreshVivoMixChildren" -> {
                        // MD3Music fork v63：点歌后强制岛列表重拉（高亮立即跟随）。
                        refreshVivoMixChildren()
                        result.success(true)
                    }
                    "updateLyricInfo" -> {
                        applyLyricInfoUpdate(
                            call.argument<String>("lyricInfo") ?: "",
                            call.argument<String>("songId") ?: "",
                            call.argument<Int>("sessionGeneration") ?: 0,
                            call.argument<Boolean>("hasTranslation")
                        )
                        result.success(true)
                    }
                    "hideNotification" -> {
                        performHideNotification()
                        result.success(true)
                    }
                    "prefetchCover" -> {
                        // 方案B：Dart 切歌前预取后续歌曲封面到本地缓存，切歌时秒显。
                        val urls = call.argument<List<String>>("urls").orEmpty()
                        urls.forEach { prefetchCover(it) }
                        result.success(true)
                    }
                    "updateBluetoothLyric" -> {
                        applyBluetoothLyric(call.argument<String>("lyric") ?: "")
                        result.success(true)
                    }
                    "setBluetoothLyricEnabled" -> {
                        applyBluetoothLyricEnabled(call.argument<Boolean>("enabled") ?: false)
                        result.success(true)
                    }
                    // 适配 CarWith：车机投屏逐句歌词——headless 无 Activity，不过 Intent，
                    // 直接进程内调同一落点（与前台 MainActivity→ACTION 路径行为一致）。
                    "updateCarWithLyricLine" -> {
                        applyCarWithLyricLine(
                            call.argument<String>("lyric") ?: "",
                            call.argument<Boolean>("enabled") ?: false,
                        )
                        result.success(true)
                    }
                    // 锁屏歌词：开关 / 数据推送（正常启动走 MainActivity，headless 在此兜底）
                    "showLockScreenLyric" -> {
                        result.success(true)
                    }
                    "hideLockScreenLyric" -> {
                        LockScreenLyricActivity.dismiss()
                        result.success(true)
                    }
                    "updateLockScreenLyricData" -> {
                        LockScreenLyricActivity.applyDataCall(call)
                        result.success(true)
                    }
                    "updateLockScreenProgress" -> {
                        LockScreenLyricActivity.applyProgressCall(call)
                        result.success(true)
                    }
                    "updateLockScreenAccent" -> {
                        LockScreenLyricActivity.applyAccentCall(call)
                        result.success(true)
                    }
                    // 锁屏卡片收藏态增量同步：只翻红心，不重推歌词
                    "updateLockScreenFavorite" -> {
                        LockScreenLyricActivity.applyFavoriteCall(call)
                        result.success(true)
                    }
                    // MD3Music fork（悬浮窗桌面歌词恢复链，2026-10-16）：
                    // vivo 等机型会只杀 Dart 引擎、进程和原生悬浮窗（服务 + overlay）存活，
                    // 此后桌面歌词的推送（updateLyric/updateProgress/setPlaying/
                    // setDesktopLyricConfig）在 headless 引擎上落到 notImplemented 被静默
                    // 丢弃——表现为「黑框还在、歌词没了」。这里补齐这些方法的处理：
                    // 服务在跑时直接同进程调用（FloatingLyricService.instance 的直达入口，
                    // 与 MainActivity 的 Intent 路径行为一致，且不受后台 startService
                    // 限制）；窗口不在则安全空操作。
                    "isFloatingLyricWindowRunning" -> {
                        result.success(FloatingLyricService.isRunning && FloatingLyricService.viewAdded)
                    }
                    "isScreenOn" -> {
                        result.success(ScreenStateBridge.isScreenOn(this))
                    }
                    "hasOverlayPermission" -> {
                        result.success(
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) Settings.canDrawOverlays(this) else true
                        )
                    }
                    "setStatusBarLyricMode" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        result.success(FloatingLyricChannel.applyStatusBarMode(this, enabled))
                    }
                    "startFloatingLyric" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && !Settings.canDrawOverlays(this)) {
                            // 无头引擎没有 Activity 可跳授权页，如实报错让 Dart 端提示；
                            // 用户回到前台 App 内再开指尖正常流程。
                            result.error("PERMISSION_DENIED", "需要悬浮窗权限", null)
                        } else {
                            if (FloatingLyricService.isRunning && FloatingLyricService.viewAdded) {
                                result.success(true)
                            } else {
                                try {
                                    getSharedPreferences(FloatingLyricService.PREFS_STATUS_NAME, MODE_PRIVATE)
                                        .edit()
                                        .putBoolean(FloatingLyricService.KEY_STATUS_MODE,
                                            call.argument<Boolean>("statusBarMode") ?: false)
                                        .apply()
                                    startService(
                                        Intent(this, FloatingLyricService::class.java).apply {
                                            action = FloatingLyricService.ACTION_UPDATE_LYRIC
                                            putExtra(FloatingLyricService.EXTRA_LYRIC, call.argument<String>("lyric") ?: "")
                                            putExtra(FloatingLyricService.EXTRA_TITLE, call.argument<String>("title") ?: "")
                                        }
                                    )
                                    result.success(true)
                                } catch (e: Exception) {
                                    result.error("SERVICE_START_FAILED", e.message, null)
                                }
                            }
                        }
                    }
                    "stopFloatingLyric" -> {
                        if (FloatingLyricChannel.stopRunningService()) {
                            result.success(true)
                        } else {
                            try {
                                startService(
                                    Intent(this, FloatingLyricService::class.java).apply {
                                        action = FloatingLyricService.ACTION_STOP
                                    }
                                )
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("SERVICE_START_FAILED", e.message, null)
                            }
                        }
                    }
                    "updateLyric" -> {
                        FloatingLyricChannel.applyUpdateLyric(call)
                        result.success(true)
                    }
                    "updateTitle" -> {
                        // 窗口不再使用标题：MainActivity 与 headless 统一为空实现。
                        result.success(true)
                    }
                    "updateProgress" -> {
                        FloatingLyricChannel.applyUpdateProgress(call)
                        result.success(true)
                    }
                    "setPlaying" -> {
                        FloatingLyricChannel.applySetPlaying(call)
                        result.success(true)
                    }
                    "setDesktopLyricConfig" -> {
                        FloatingLyricChannel.applyDesktopConfig(call)
                        result.success(true)
                    }
                    "seekTo" -> {
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
            // 进程被杀唤醒场景：Lyricon channel 原生 handler 只能在这里注册
            // （无 MainActivity），注册后重新通知 Dart 端 Lyricon 已自动恢复，
            // 否则词幕不会随播放自动连接（Dart 端 _state 一直停留在 disabled）。
            registerLyriconChannel(engine)
            // SuperLyric channel 原生 handler 同样只能在 headless 场景下在此注册
            registerSuperLyricChannel(engine)
            // 适配 CarWith：headless 引擎同样要能读连接态/车机深浅色（主题跟随、
            // 歌词心跳都靠 Dart 侧这条通道取快照），与 MainActivity 用同一注册函数。
            CarWithState.register(engine, applicationContext)
            CarProjectionGuard.register(engine, applicationContext)
            // 魅族状态栏歌词：headless 引擎同样需要，否则后台切歌时收不到歌词行推送
            FlymeLyricBridge.registerChannel(engine, applicationContext)
            restoreLyriconStateIfNeeded()
            // 音量均衡通道：headless 引擎同样需要，播放/AudioService 在此 isolate 运行。
            registerVolumeNormalizationChannel(engine)
            // 后台引擎初始化期间，Dart 也会推送桌面小组件状态；与 Activity 共用同一 handler。
            HomeWidgetChannel.register(applicationContext, engine.dartExecutor.binaryMessenger)
            // Activity 与 headless 引擎共用播放插件，保证后台恢复设置通道已就绪。
            MainActivity.registerPlaybackPlugins(applicationContext, engine)
            ExternalMediaBridge.registerChannel(engine)
        } catch (_: Exception) {}
    }

    /// 注册音量均衡 MethodChannel：把当前歌曲响度归一增益（dB）广播给 AudioSink 增益装饰器。
    private fun registerVolumeNormalizationChannel(engine: FlutterEngine) {
        try {
            MethodChannel(
                engine.dartExecutor.binaryMessenger,
                "com.md3music.md3music/volume_normalization"
            ).setMethodCallHandler { call, result ->
                when (call.method) {
                    "setGainDb" -> {
                        val db = call.argument<Double>("gainDb") ?: 0.0
                        com.ryanheise.just_audio.NormalizationGainAudioSink.setGlobalGainDb(db)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        } catch (_: Exception) {}
    }

    fun setFlutterEngine(engine: FlutterEngine) {
        flutterEngine = engine
    }

    /**
     * 车机下电 / 息屏信号接收器。
     *
     * 为什么单独注册、不复用下面那个 widget 动作接收器：那个是
     * RECEIVER_NOT_EXPORTED（只认同包广播），车机系统应用发不过来；
     * 若把本组 action 塞进去，只能整组放开导出，等于让任意应用都能触发切歌。
     */
    private var carPowerReceiver: CarPowerReceiver? = null

    /**
     * 注册车机信号接收器（**无条件**注册，开关在信号到达时才判）。
     *
     * 为什么不在注册时按开关决定：那样开关变成"冷配置"，用户打开开关后必须重启进程
     * 才生效——上车一试没反应，看起来就是坏了。无条件注册的代价只是一个常驻 filter
     * （无唤醒、无 IPC），换来开关**即时生效**，值。
     */
    private fun registerCarPowerReceiver() {
        if (carPowerReceiver != null) return
        val enabled = isCarPowerOffPauseEnabled(this)
        RingLog.i(
            "CarPower",
            "receiver init: pauseEnabled=$enabled"
        )
        // 落盘留证：环形缓冲随进程死亡灭失，熄火前的注册状态必须留到下次上电
        CarPowerLogFile.write(this, "receiver init: pauseEnabled=$enabled")
        val candidate = CarPowerReceiver { action -> handleCarPowerSignal(action) }
        val filter = IntentFilter().apply {
            CarPowerSignal.ALL_ACTIONS.forEach { addAction(it) }
        }
        try {
            // 必须 EXPORTED：车机厂商广播来自别的应用（不同 uid）。
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(candidate, filter, RECEIVER_EXPORTED)
            } else {
                registerReceiver(candidate, filter)
            }
            carPowerReceiver = candidate
            RingLog.i("CarPower", "receiver registered: ${CarPowerSignal.ALL_ACTIONS}")
            CarPowerLogFile.write(this, "receiver registered: ${CarPowerSignal.ALL_ACTIONS}")
        } catch (t: Throwable) {
            RingLog.e("CarPower", "receiver register failed", t)
            CarPowerLogFile.write(this, "receiver register failed: ${t.message}")
        }
    }

    private fun unregisterCarPowerReceiver() {
        carPowerReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (_: Exception) {}
        }
        carPowerReceiver = null
    }

    /**
     * 车机信号总入口：判开关 → 写诊断日志 → 派发。
     *
     * 开关关闭时**内存/Logcat 保持静默**（RingLog 不写，保证"关闭 = 与旧版本无差别"），
     * 但落盘文件 [CarPowerLogFile] 仍记一行到达：否则下次拿诊断包无法区分
     * "开关没开所以没动作" 与 "车机压根没发广播"——这正是 2026-11-05 报告的问题 #2 盲区。
     * 频度=厂商广播到达次数（熄火一次 ≤3 行），成本可忽略。
     *
     * 开关开启时的日志走 [RingLog]（Log.i + 进程内环形缓冲双写）+ 落盘双通道：
     * 环形给"当场看"，落盘给"断电后看"。
     *
     * **不再用 [isNowPlaying] 做闸门**（2026-11-19 诊断包实证）：该值只在
     * `updateNotification()` 里赋值，是通知更新的副产物，后台/通知链停摆时会冻结成
     * 过期值。记录期内 15 次下电信号全部走 `signal ignored (not playing)`、
     * `power-down -> dispatch` 命中 0 次——功能因此从未生效。下电是"无论是否在播都该
     * 收摊"的事件，对已暂停的播放器再发一次 pause 是幂等无害的，所以这里一律派发，
     * 把 [isNowPlaying] 降级为**日志字段**（下次诊断包据此判断状态是否可信）。
     */
    private fun handleCarPowerSignal(action: String) {
        if (!isCarPowerOffPauseEnabled(this)) {
            CarPowerLogFile.write(this, "signal arrived (switch off): action=$action")
            return
        }
        // 仅观测类（SCREEN_OFF/ON）：只留时序证据，绝不动作
        if (CarPowerSignal.shouldObserve(action)) {
            RingLog.i("CarPower", "observe $action playing=$isNowPlaying")
            CarPowerLogFile.write(this, "observe $action playing=$isNowPlaying")
            return
        }
        val command = CarPowerSignal.commandFor(action, enabled = true) ?: return
        // playing/since 只是日志字段，不参与决策：`since` 为 -1 表示本次进程内通知链
        // 从未写过 isNowPlaying（该值无意义），否则是它距今多少秒——数值大即说明
        // 通知链已停摆，历史版本的 `if (!isNowPlaying) return` 正是在这种状态下丢信号。
        val since = if (isNowPlayingUpdatedAt > 0L) {
            (SystemClock.elapsedRealtime() - isNowPlayingUpdatedAt) / 1000L
        } else {
            -1L
        }
        val detail = "action=$action, playing=$isNowPlaying, since=${since}s"
        RingLog.i("CarPower", "power-down -> dispatch $command ($detail)")
        CarPowerLogFile.write(this, "power-down -> dispatch $command ($detail)")
        // 复用线控同一条 Dart 派发链：Dart 侧 pause 会同步通知、媒体会话与播放状态，
        // 直接在原生层 pause 播放器会造成「通知栏还在播 / 进度条不动」的状态撕裂。
        handleMediaButtonCommand(command)
    }

    private fun registerReceiver() {
        receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                handleAction(intent?.action ?: return)
            }
        }
        val filter = IntentFilter().apply {
            addAction(ACTION_PREV)
            addAction(ACTION_PLAY_PAUSE)
            addAction(ACTION_NEXT)
            addAction(ACTION_TOGGLE_DESKTOP_LYRIC)
            addAction(ACTION_TOGGLE_FAVORITE)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(receiver, filter, RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(receiver, filter)
        }
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(NotificationManager::class.java)

            // 彻底移除旧「音乐播放」渠道：它曾发「准备播放」占位通知，与保活通知
            // 并存导致通知栏残留（issue #245）。删除渠道会连带清除该渠道下已发布
            // 的通知，升级安装后旧残留一并消失；新占位已改用 KEEPALIVE_CHANNEL_ID。
            try {
                manager.deleteNotificationChannel("md3music_audio_playback")
            } catch (_: Exception) {}

            // 保活通知专用频道：最低重要度静默显示；用户可长按通知进入系统设置关闭。
            try {
                // 旧频道以 IMPORTANCE_NONE 创建，Android 不保证同 ID 删除重建后会采用
                // 新重要度；迁移到 v2 ID，并清理旧的隐藏频道，确保升级安装后能显示。
                manager.deleteNotificationChannel(LEGACY_KEEPALIVE_CHANNEL_ID)
                val existingKeepalive = manager.getNotificationChannel(KEEPALIVE_CHANNEL_ID)
                if (existingKeepalive != null &&
                    existingKeepalive.importance != NotificationManager.IMPORTANCE_MIN) {
                    // 渠道一旦创建 importance 不可改，必须先删后按最低重要度重建
                    manager.deleteNotificationChannel(KEEPALIVE_CHANNEL_ID)
                }
                manager.createNotificationChannel(
                    NotificationChannel(
                        KEEPALIVE_CHANNEL_ID,
                        "播放保活",
                        NotificationManager.IMPORTANCE_MIN
                    ).apply {
                        description = "前台保活增强歌曲留存，可在系统通知设置中关闭"
                        setShowBadge(false)
                        lockscreenVisibility = NotificationCompat.VISIBILITY_PRIVATE
                        setSound(null, null)
                        enableVibration(false)
                    }
                )
            } catch (_: Exception) {}
        }
    }

    private fun resizeBitmap(source: Bitmap, maxSize: Int): Bitmap {
        val w = source.width
        val h = source.height
        if (w <= maxSize && h <= maxSize) return source
        val ratio = maxSize.toDouble() / maxOf(w, h)
        return Bitmap.createScaledBitmap(
            source,
            (w * ratio).toInt(),
            (h * ratio).toInt(),
            true
        )
    }

    // ===== 方案A：在线封面本地缓存（根治切歌空档） =====

    private fun coverCacheFile(artUrl: String): File? {
        return try {
            val dir = File(cacheDir, COVER_CACHE_DIR)
            if (!dir.exists()) dir.mkdirs()
            File(dir, artworkCacheFileName(artUrl))
        } catch (_: Exception) {
            null
        }
    }

    /// 从缓存取封面：先内存后磁盘，命中即返回（同步、无需网络）。
    private fun getCachedCover(artUrl: String): Bitmap? {
        coverMemoryCache.get(artUrl)?.let {
            if (!it.isRecycled) return it
            coverMemoryCache.remove(artUrl)
        }
        val cacheFile = coverCacheFile(artUrl) ?: return null
        if (cacheFile.exists()) {
            return try {
                val bmp = decodeSampledCoverFile(cacheFile)
                if (bmp != null) {
                    coverMemoryCache.put(artUrl, bmp)
                    ArtworkDiskCache.touch(cacheFile)
                    Log.d(TAG, "封面磁盘缓存命中 url=$artUrl")
                }
                bmp
            } catch (_: Exception) {
                null
            }
        }
        return null
    }

    /// 将封面写入磁盘缓存 + 内存缓存；超过上限时清理最旧文件。
    private fun putCoverCache(artUrl: String, bmp: Bitmap) {
        try {
            coverMemoryCache.put(artUrl, bmp)
            val cacheFile = coverCacheFile(artUrl) ?: return
            if (!cacheFile.exists()) {
                FileOutputStream(cacheFile).use { out ->
                    bmp.compress(Bitmap.CompressFormat.JPEG, 88, out)
                    out.flush()
                }
            }
            // 限制磁盘缓存数量，只清理正式封面文件，不碰并发下载的临时文件。
            ArtworkDiskCache.trim(File(cacheDir, COVER_CACHE_DIR), COVER_CACHE_MAX)
        } catch (_: Exception) {}
    }

    /// 主动预取封面到缓存（方案B：进入下一首前调用，命中后切歌秒显）。
    private fun prefetchCover(artUrl: String?) {
        if (artUrl.isNullOrEmpty()) return
        if (!artUrl.startsWith("http://") && !artUrl.startsWith("https://")) return
        enqueueCoverPrefetch(applicationContext, artUrl)
    }

    /// v68：把封面源规整成媒体3 位图加载器（DefaultBitmapLoader）能解析的 URI。
    ///
    /// 为什么必须规整：`showNotification` 的封面源有三种口径（在线 http(s)、
    /// content://、以及**裸文件路径**——本地歌与在线已缓存歌都走 fallbackFilePath）。
    /// 裸路径直接 `Uri.parse()` 会得到 scheme=null 的 URI，媒体3 的位图加载器只
    /// 认 file/content/http(s)/resource，见到无 scheme 直接放弃 → 先行帧退化成
    /// 空封面。`local://` 是本 App 私有约定，也要换成 `file://`。
    /// 无封面源返回 null（调用方据此清掉继承的旧封面 uri，而不是留着上一首的）。
    private fun normalizeSessionArtUri(raw: String?): String? {
        if (raw.isNullOrEmpty()) return null
        return try {
            when {
                raw.startsWith("http://") || raw.startsWith("https://") -> raw
                raw.startsWith("content://") -> raw
                raw.startsWith("file://") -> raw
                raw.startsWith("local://") ->
                    "file://" + raw.substring("local://".length)
                else -> "file://" + raw
            }
        } catch (e: Exception) {
            Log.w(TAG, "normalizeSessionArtUri 失败 raw=$raw ${e.message}")
            null
        }
    }

    /// 根据 URI 类型加载封面 Bitmap，支持：
    /// - http(s):// → URL 下载（在线音乐）
    /// - content:// → ContentResolver 加载（MediaStore albumart）
    /// - local://<path> → 提取文件路径，用 MediaMetadataRetriever 读内嵌封面
    /// - file://<path> → 转为文件路径，用 MediaMetadataRetriever 读内嵌封面
    /// - 纯文件路径 → 直接用 MediaMetadataRetriever 读内嵌封面
    /// [fallbackFilePath] 在所有方式失败后作为最终回退
    private fun loadArtworkBitmap(artUri: String, fallbackFilePath: String?): Bitmap? {
        // 1. http(s):// 在线封面（方案A：优先本地缓存，命中免下载秒显）
        if (artUri.startsWith("http://") || artUri.startsWith("https://")) {
            synchronized(coverDownloadLock(artUri)) {
                // 缓存命中：内存或磁盘，直接返回（切歌空档的根治关键）
                getCachedCover(artUri)?.let { return it }
                return try {
                    val bmp = downloadSampledCover(
                        artUri,
                        File(cacheDir, COVER_CACHE_DIR),
                        connectTimeoutMs = 5000,
                        readTimeoutMs = 10000
                    )
                    if (bmp != null) {
                        Log.i(TAG, "封面 http 下载成功 ${bmp.width}x${bmp.height} url=$artUri")
                        // 写入本地缓存，下次切到同歌秒显
                        putCoverCache(artUri, bmp)
                    } else {
                        Log.w(TAG, "封面 http 解码失败(响应非图片/空流) url=$artUri")
                    }
                    bmp
                } catch (e: Exception) {
                    // 封面链路日志：网络波动/超时会造成这里 null→MediaSession 无 bitmap，正是偶现失效点
                    Log.w(TAG, "封面 http 下载异常 ${e.message} url=$artUri")
                    null
                }
            }
        }

        // 2. content:// MediaStore albumart
        if (artUri.startsWith("content://")) {
            try {
                val uri = Uri.parse(artUri)
                contentResolver.openInputStream(uri)?.use { input ->
                    val bmp = decodeSampledCoverStream(input, File(cacheDir, COVER_CACHE_DIR))
                    if (bmp != null) {
                        Log.i(TAG, "封面 content 加载成功 ${bmp.width}x${bmp.height} url=$artUri")
                    } else {
                        Log.w(TAG, "封面 content 解码失败 url=$artUri")
                    }
                    return bmp
                }
            } catch (e: Exception) {
                Log.w(TAG, "封面 content 加载异常 ${e.message} url=$artUri")
            }
            // content:// 加载失败，回退到 fallbackFilePath 提取内嵌封面
            if (!fallbackFilePath.isNullOrEmpty()) {
                Log.d(TAG, "封面 content 失败，回退内嵌封面 fallback=$fallbackFilePath")
                return extractEmbeddedArtwork(fallbackFilePath)
            }
            return null
        }

        // 3. local://<path> 或 file://<path>：提取文件路径
        val filePath = when {
            artUri.startsWith("local://") -> artUri.substring("local://".length)
            artUri.startsWith("file://") -> {
                val uri = Uri.parse(artUri)
                uri.path ?: artUri.substring("file://".length)
            }
            else -> artUri
        }
        // 封面兜底：如果是图片文件（jpg/png/webp），直接 decodeFile；
        // 否则当作音频文件用 MediaMetadataRetriever 读内嵌封面
        val lower = filePath.lowercase()
        if (lower.endsWith(".jpg") || lower.endsWith(".jpeg") ||
            lower.endsWith(".png") || lower.endsWith(".webp")
        ) {
            return try {
                val bmp = decodeSampledCoverFile(File(filePath))
                if (bmp != null) {
                    Log.i(TAG, "封面文件解码成功 ${bmp.width}x${bmp.height} path=$filePath")
                } else {
                    Log.w(TAG, "封面文件解码失败(空/损坏) path=$filePath")
                }
                bmp
            } catch (e: Exception) {
                Log.w(TAG, "封面文件解码异常 ${e.message} path=$filePath")
                null
            }
        }
        return extractEmbeddedArtwork(filePath)
    }

    /// 用 MediaMetadataRetriever 从音频文件中提取内嵌封面图。
    /// 支持真实文件路径、file:// URI 和 content:// URI。
    private fun extractEmbeddedArtwork(filePath: String): Bitmap? {
        val retriever = MediaMetadataRetriever()
        return try {
            if (filePath.startsWith("content://")) {
                // content:// URI 需要 Context 重载
                retriever.setDataSource(this, Uri.parse(filePath))
            } else if (filePath.startsWith("file://")) {
                // file:// URI 转为真实路径
                val path = Uri.parse(filePath).path ?: filePath.substring("file://".length)
                retriever.setDataSource(path)
            } else {
                // 纯文件路径
                retriever.setDataSource(filePath)
            }
            val art = retriever.embeddedPicture
            if (art != null) {
                val bmp = decodeSampledCoverBytes(art)
                if (bmp != null) {
                    Log.i(TAG, "内嵌封面提取成功 ${bmp.width}x${bmp.height} src=$filePath")
                } else {
                    Log.w(TAG, "内嵌封面字节解码失败 src=$filePath")
                }
                bmp
            } else {
                Log.w(TAG, "内嵌封面不存在(embeddedPicture=null) src=$filePath")
                null
            }
        } catch (e: Exception) {
            Log.w(TAG, "内嵌封面提取异常 ${e.message} src=$filePath")
            null
        } finally {
            // P0: 异常路径也必须释放 native 资源，避免 FD 泄漏
            try { retriever.release() } catch (_: Exception) {}
        }
    }

    /// v69：推进「会话身份账本」——showNotification 与 FGS 被拒兜底分支共用同一口径。
    /// 仅真换歌（mediaId 非空且变化）才推进代次并清 lyric 缓存；随后缓存稳定歌曲元数据
    /// （originalTitle/originalArtist/lastArtUrl，蓝牙歌词不能覆盖此处）。返回推进后的代次。
    /// v71：代次改为向 fork 的进程级单调分配器领取（`AudioPlayer.nextSessionMetadataGeneration`）。
    /// 硬规则：**禁止 Service 实例内自增**——AudioPlayer/latest 水位随 FlutterEngine 进程内常驻，
    /// 而本 Service 会被 idle keepalive / 前台启动被拒 / 系统回收独立销毁重建；实例内从 0 重计
    /// 会让新请求长期小于旧水位，被 fork 的 registerExternalMetadataGeneration 静默拒绝，
    /// 表现为偶发不补传 MediaSession 封面，直到服务侧计数重新追平旧水位（手动切几首）才恢复。
    private fun advanceSessionIdentity(
        mediaId: String,
        title: String,
        artist: String,
        artUrl: String?
    ): Long {
        if (mediaId.isNotEmpty() && mediaId != originalMediaId) {
            originalMediaId = mediaId
            metadataGeneration = AudioPlayer.nextSessionMetadataGeneration()
            if (currentLyricInfoMediaId.isNotEmpty() &&
                currentLyricInfoMediaId != mediaId) {
                currentLyricInfo = ""
                hasLyricTranslation = false
                lastShownLyricInfo = ""
            }
        }
        originalTitle = title
        originalArtist = artist
        lastArtUrl = artUrl
        return metadataGeneration
    }

    /// v69：FGS 被拒分支（showNotification 不会跑）下的账本推进 + 媒体3 先行帧。
    /// 与 showNotification 的 prewrite 帧完全同口径（标题/清旧封面/写新封面 uri），
    /// 但不动播放态/WakeLock/自定义按钮等其他通知链状态。
    private fun advanceSessionIdentityForRejectedStart(
        mediaId: String,
        title: String,
        artist: String,
        artUrl: String?,
        fallbackFilePath: String?
    ) {
        val gen = advanceSessionIdentity(mediaId, title, artist, artUrl)
        val requestMediaId = mediaId.ifEmpty { originalMediaId }
        val prewriteArtUri = normalizeSessionArtUri(artUrl ?: fallbackFilePath)
        Log.i(
            TAG,
            "FGS rejected → 兜底推进会话身份 mediaIdHash=${requestMediaId.hashCode()} " +
                "gen=$gen title=$title"
        )
        if (requestMediaId.isNotEmpty()) {
            AudioPlayer.prewriteActiveSessionTitleArtist(
                requestMediaId, gen, originalTitle, originalArtist, prewriteArtUri
            )
        }
    }

    private fun showNotification(
        mediaId: String,
        title: String,
        artist: String,
        artUrl: String?,
        fallbackFilePath: String?,
        isPlaying: Boolean,
        position: Long,
        duration: Long,
        desktopLyricEnabled: Boolean = false,
        isFavorited: Boolean = false
    ) {
        // 缓存稳定歌曲元数据。蓝牙歌词不能再覆盖 SystemUI 正在消费的同一 MediaSession。
        // v69：身份推进抽到 advanceSessionIdentity，与「FGS 被拒」兜底分支共用同一口径，
        // 保证 showNotification 没跑时账本也不会停在上一首。
        advanceSessionIdentity(mediaId, title, artist, artUrl)
        val requestMediaId = mediaId.ifEmpty { originalMediaId }
        val requestGeneration = metadataGeneration
        lastIsPlaying = isPlaying
        if (isPlaying && currentLyricInfo.isNotEmpty()) {
            startVivoAtomicTimer()
        } else {
            stopVivoAtomicTimer()
        }
        // 同步「正在播放」状态，供锁屏歌词广播（ACTION_SCREEN_OFF）判断。
        // 同时记下写入时刻：该值是否可信由「距今多久」决定，日志里一并输出
        // （见 handleCarPowerSignal 的 `since=Ns`）。
        isNowPlaying = isPlaying
        isNowPlayingUpdatedAt = SystemClock.elapsedRealtime()
        // P0-5: 播放中每次通知刷新滚动续期 WakeLock/WifiLock，避免长播放下
        // 10 分钟兜底超时到期后锁被释放；暂停/停止走 releaseWakeLock。
        if (isPlaying) renewWakeLocksIfNeeded()
        lastDesktopLyricEnabled = desktopLyricEnabled
        lastIsFavorited = isFavorited
        lastDuration = duration
        // startForeground 的登记在下方 startForegroundDetached 里完成（成功才置
        // foregroundStarted），被系统拒绝时 catch 的自停防护保持可达（v32）。
        // 方案B阶段4：随通知更新把桌面歌词/收藏状态推到媒体3会话（渲染成通知栏按钮）。
        pushMedia3CustomActions(
            desktopLyricEnabled,
            isFavorited,
            hasTranslationForCurrentTrack()
        )
        val displayTitle = originalTitle
        val displayArtist = originalArtist

        // 点击保活通知回到 App（懒加载一次，后续共用）
        val pendingIntent = launchPendingIntent()

        // 方案B阶段5：自定义 MediaSessionCompat 已移除，展示层由媒体3 now-playing 通知承载。
        // 本服务仍须 startForeground 保持前台（Android 8+ 硬性要求），故构建静默保活通知。
        // 使用最低重要度频道常驻（不 DETACH），并给出关闭入口提示。
        val builder = NotificationCompat.Builder(this, KEEPALIVE_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_monochrome)
            .setContentTitle("")
            .setContentText(KEEPALIVE_NOTIFICATION_TEXT)
            .setContentIntent(pendingIntent)
            .setOngoing(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setPriority(NotificationCompat.PRIORITY_MIN)  // 最小打扰，避免与媒体3通知并列醒目
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setSilent(true)

        // 封面加载：支持 http(s):// / content:// / local:// / file:// / 文件路径
        val effectiveArtUrl = artUrl ?: fallbackFilePath
        // v68：先行帧要写入 artworkUri，媒体3 的位图加载器只认可解析的 URI——
        // 裸文件路径 / local:// 一律规整成 file://，否则先行帧会带着一个加载不到
        // 的 uri，系统退化成空封面（可接受），但会把新歌封面白等一轮。
        val prewriteArtUri = normalizeSessionArtUri(effectiveArtUrl)

        // 先立即进入前台（保活通知常驻，避免 startForegroundService 的 5 秒限制；
        // 不再 DETACH，防止服务被系统降级导致后台网络受限）；
        // 元数据由媒体3会话注入（见下），无需本服务发布 MediaSession 元数据。
        // P0-3: 已有活跃媒体3会话通知（1001）承载前台时，1002 保活通知冗余，
        // 不再 startForeground 发布；元数据刷新照常走 Media3 会话。
        if (!AudioPlayer.hasActiveMediaNotification()) {
            startForegroundDetached(builder)
        }
        scheduleMetadataRefresh()

        // P0: 不再广播「无 bitmap」的首帧 metadata——SystemUI 控制中心主面板
        // MainPanelItemViewHolder 会先 setCover(null) 并在 flip 动画中吞掉后续补帧，
        // 导致封面永远停在无封面。改为封面加载成功后再一次性 setMetadata(带 bitmap)，
        // 使 SystemUI 首次拿到 metadata 即带封面；仅封面失败/无源时才发无封面兜底。
        // v62 再调整（岛高亮滞后真机实证）：上面 P0 让 title|artist 身份（岛高亮/
        // 锁屏/控制中心切歌显示）滞后到封面网络加载完成（数秒）。现在切歌时**立即
        // 先发一次 title|artist 的轻量 metadata**（不带 bitmap），封面加载完成后再
        // 二次 updateActiveSessionMetadata 补全 bitmap——两发合并，仍满足 P0 的
        // "首帧即封面"口径（第一发只到 title/artist，封面位空）。若 SystemUI 出现
        // "控制中心封面闪空后不再补全"的老病，回滚本段即可。
        // v67：改走 prewrite 变体——切歌瞬间 item 还是上一首，常规严格身份校验会
        // 把新歌标题当"不匹配数据"丢弃（车机"很久才切换、一直显示上一首"的根因），
        // prewrite 仅保留 generation 守卫。
        // v68：一并把新歌封面源下发（artUri）。v67 只写 title/artist，上一首的
        // artworkData/artworkUri/albumTitle 被原样继承 —— 系统在「取新歌播放地址」
        // 的整个窗口里显示「新歌名 + 旧封面/旧专辑」，观感就是标题先跳到下一首、
        // 随后旧信息又闪一次。传了封面源，先行帧就是整份新歌快照。
        if (!isMetadataRequestCurrent(requestMediaId, requestGeneration)) {
            // 已是旧请求：连轻量首帧都不必发。
        } else {
            AudioPlayer.prewriteActiveSessionTitleArtist(
                requestMediaId, requestGeneration, displayTitle, displayArtist,
                prewriteArtUri)
        }
        if (!effectiveArtUrl.isNullOrEmpty()) {
            Log.d(TAG, "触发后台封面加载 effectiveArtUrl=$effectiveArtUrl fallback=$fallbackFilePath")
            Thread {
                try {
                    val originalBitmap = loadArtworkBitmap(effectiveArtUrl, fallbackFilePath)
                    if (originalBitmap != null) {
                        if (!isMetadataRequestCurrent(requestMediaId, requestGeneration)) {
                            Log.i(
                                TAG,
                                "Discarded stale artwork result mediaIdHash=${requestMediaId.hashCode()}"
                            )
                            return@Thread
                        }
                        // P0: 统一降采样到 512px 后再缓存/使用，避免原始大图（2000x2000+）常驻内存
                        val displayBitmap = resizeBitmap(originalBitmap, 512)
                        // MD3Music fork：仅回收「非缓存」的原图。loadArtworkBitmap 命中内存/磁盘
                        // 缓存时返回的是 coverMemoryCache 里的共享对象，recycle 它会污染缓存，
                        // 导致后续 loadArtworkBitmap / injectCover 命中已回收位图 → 封面加载失败
                        // / resizeBitmap 抛 IllegalStateException。
                        val sharedCacheEntry = coverMemoryCache.get(effectiveArtUrl)
                        if (displayBitmap !== originalBitmap && originalBitmap !== sharedCacheEntry) {
                            originalBitmap.recycle()
                        }
                        // 切歌时不再显式 recycle 旧封面：主线程 refreshMetadata（蓝牙歌词
                        // 逐句刷新）可能正持有 lastArtBitmap 并放入 MediaSession 元数据，
                        // 后台线程显式回收存在 use-after-recycle 竞态 → 偶发闪退。
                        // 旧 bitmap 失去强引用后由 GC 回收，此处仅做引用切换。
                        lastArtBitmap = displayBitmap
                        // P0: 256px 小图缓存，供蓝牙歌词刷新路径（refreshMetadata）复用，
                        // 单次 setMetadata Binder 负载 ~2MB → ~256KB
                        lastArtThumb = resizeBitmap(displayBitmap, 256)
                        // 同步封面到桌面小组件（与通知栏/MediaSession 一致）
                        // 统一走 widgetCoverWriter：落盘 + 写小组件状态 + 刷新通知，
                        // 与 injectCover 兜底路径共用同一份实现（避免两处口径分叉）。
                        widgetCoverWriter(this@AudioPlaybackService, displayBitmap, effectiveArtUrl)

                        // 封面同步注入 just_audio 的媒体3 会话（该会话无封面，播放中会被 SystemUI
                        // 提为控制中心顶层）。用官方 replaceMediaItem 同 uri 替换当前 MediaItem，
                        // 只更新 metadata 不打断播放，保证控制中心/媒体3通知栏选中媒体3 会话时也有封面。
                        // 阶段2：改为直接强依赖调用（已通过 media3-common 建立编译类路径），
                        // 移除原反射的静默吞错（catch Throwable），使封面注入失败可被日志暴露。
                        AudioPlayer.updateActiveSessionMetadata(
                            requestMediaId,
                            requestGeneration,
                            displayTitle,
                            displayArtist,
                            displayBitmap,
                            effectiveArtUrl
                        )
                        Log.i(TAG, "封面后台加载完成，已注入媒体3会话 bitmap=${displayBitmap.width}x${displayBitmap.height}")
                    } else {
                        // 封面链路日志：所有来源均失败 → MediaSession 无 bitmap
                        Log.w(TAG, "封面后台加载失败(所有来源返回 null) effectiveArtUrl=$effectiveArtUrl " +
                                "MediaSession 将缺失 ART bitmap")
                        // 小组件也必须清空封面：否则会继续显示**上一首**的封面（张冠李戴），
                        // 比显示占位底更糟 —— 用户看到的是「歌名变了但封面还是上一首的」。
                        // 清空后小组件走占位底，与「当前歌曲确实没有封面」的事实一致。
                        clearWidgetArtwork(this@AudioPlaybackService)
                        // 封面确实失败：兜底同步标题到媒体3会话（媒体3 Metadata 由 ExoPlayer
                        // 播放内容自驱动，此处仅保证标题/艺术家正确）
                        AudioPlayer.updateActiveSessionTitleArtist(
                            requestMediaId, requestGeneration, displayTitle, displayArtist)
                    }
                } catch (e: Exception) {
                    Log.e(TAG, "封面后台线程异常 ${e.message}", e)
                    // 异常同样清空小组件封面（同上：不能留着上一首的图）
                    clearWidgetArtwork(this@AudioPlaybackService)
                    // 异常也兜底同步标题到媒体3会话
                    AudioPlayer.updateActiveSessionTitleArtist(
                        requestMediaId, requestGeneration, displayTitle, displayArtist)
                }
            }.start()
        } else {
            Log.w(TAG, "无有效封面源(artUrl、fallback 均为空)，MediaSession 无封面")
            // 无封面源：小组件同样清空（不留上一首的封面）
            clearWidgetArtwork(this@AudioPlaybackService)
            // 无封面源：同步标题到媒体3会话（保证标题/艺术家正确）
            AudioPlayer.updateActiveSessionTitleArtist(
                requestMediaId, requestGeneration, displayTitle, displayArtist)
        }

        // 同步播放状态到 Lyricon：必须走 Auto PlaybackState（带 position+speed 时间戳）。
        // 不能调 Boolean 重载 / setPosition / seekTo，否则会切回 Manually 并 seek 到
        // 旧位置（lastPosition=0），导致歌词每隔一次同步就闪回开头。
        try {
            val wasPlaying = lyriconPlaybackStarted
            lyriconPlaybackStarted = isPlaying
            lyriconProvider?.player?.setPlaybackState(
                buildLyriconPlaybackState(position, isPlaying)
            )
            // 起播边沿：把当前曲重新发布一次。
            // 此前那次推送可能因「暂停态 / 连接未就绪」被词幕忽略，而 Dart 侧按元数据
            // 签名去重不会再推 —— 这就是「首次播放没有歌词，切下一首才正常」的成因。
            // 详见 republishLyriconCurrentSong() 的注释。
            if (isPlaying && !wasPlaying) republishLyriconCurrentSong()
        } catch (_: Exception) {}
    }

    /// 方案B阶段4：把当前桌面歌词/收藏状态推给媒体3会话，渲染为通知栏自定义按钮。
    /// 图标资源在 app 模块（R.drawable），fork 仅持有 command/回调，不依赖资源。
    /// 阶段6：下一首已改回 media3 原生按钮，这里保留 收藏/桌面歌词/翻译(可选)。
    /// 翻译按钮仅在 hasLyricTranslation 时发布（ColorOS Bridge 消费）；占位图标必须是
    /// 包内有效资源（CustomAction.Builder 需要有效 iconResId，SystemUI 建立 Action 时
    /// 先解析该资源）。Bridge 识别 Action 后会换成自己的标准翻译图标。
    private fun pushMedia3CustomActions(
        desktopLyricEnabled: Boolean,
        isFavorited: Boolean,
        hasTranslation: Boolean,
    ) {
        try {
            AudioPlayer.setActiveSessionCustomActions(
                desktopLyricEnabled, isFavorited, hasTranslation,
                R.drawable.ic_translation,
                R.drawable.ic_lyric_on, R.drawable.ic_lyric_off,
                R.drawable.ic_favorite_on, R.drawable.ic_favorite_off,
            )
        } catch (e: Throwable) {
            Log.w(TAG, "pushMedia3CustomActions failed: ${e.message}", e)
        }
    }

    /// 方案B：是否允许用歌词行改写 MediaSession TITLE。
    /// 蓝牙歌词开启 + 有当前歌词行时才允许；但 LyricInfo(ColorOS) 协议激活时
    /// 保留真实曲名（ColorOS 桌面歌词走 extras.lyricInfo，不依赖 TITLE）。
    private fun btLyricRewriteActive(): Boolean {
        if (!bluetoothLyricEnabled) return false
        if (currentBtLyricText.isEmpty()) return false
        val colorOsActive = try {
            getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                .getString("flutter.lyric_push_protocol", "") == "lyric_info"
        } catch (_: Exception) {
            false
        }
        return !colorOsActive
    }

    private fun btLyricDisplayTitle(): String =
        if (btLyricRewriteActive()) currentBtLyricText else originalTitle

    private fun btLyricDisplayArtist(): String =
        if (btLyricRewriteActive())
            (if (originalArtist.isNotEmpty()) "$originalArtist - $originalTitle" else originalTitle)
        else originalArtist

    /// 适配 CarWith：车机投屏逐句歌词的原生落点（前台 Intent 与 headless 通道共用）。
    ///
    /// 三步：
    ///   1) **现读**一次连接态并刷新 vendored 门控位 AudioPlayer.sCarWithConnected——
    ///      Dart 心跳有 2 秒窗口，连/断瞬间歌词推送必须以自己的读数为准；
    ///   2) 把歌词行交给 vendored 层（ucar 三条歌词键的写入/清除都在里面）；
    ///   3) 复用既有 300ms 合并窗口排期一次元数据刷新。
    ///
    /// 关开关（enabled=false）同样走完三步、text 传空串：车机歌词要**收掉**
    /// 而不是停在最后一句；连接态已翻转时 vendored 层会按门控清掉连着时写过的键。
    /// 不判 connected 再转发：车机侧行为全部由门控位在 vendored 层把关，
    /// 这里再判一次反而会在「读数滞后翻转」时漏掉那次必须发出的清除提交。
    private fun applyCarWithLyricLine(text: String, enabled: Boolean) {
        // 1) 门控刷新（snapshot 内部全程兜底，失败即 connected=false）
        CarWithState.snapshot(applicationContext)
        // 2) 歌词行交给 vendored 层——必须在排期之前：合并窗口到期执行
        //    performMetadataRefresh 时读的就是这里刚写入的静态位。
        //    关开关时不采信 Dart 随句推来的文本，原生侧强制空串，保证车机收到的是
        //    「清除」而不是「最后一句挂成整首」。
        runCatching { AudioPlayer.updateCarLyricLine(enabled, if (enabled) text else "") }
        // 3) 复用蓝牙歌词同款合并窗口，窗口内多次推句只刷一次元数据
        scheduleMetadataRefresh()
    }

    /// 蓝牙歌词轻量刷新：歌词行变化或开关切换时，复用缓存的 bitmap 和播放状态
    /// 重建通知和 MediaSession 元数据，不重新下载封面。
    /// 仅在 showNotification 至少被调用过一次后有效（originalTitle 非空判定）。
    private fun refreshMetadata() {
        val effectiveLyricInfo = lyricInfoForCurrentTrack()
        val lyricInfoChanged = effectiveLyricInfo != lastShownLyricInfo
        if (originalTitle.isEmpty() && originalArtist.isEmpty()) {
            // 阶段6修复：标题/艺术家尚未由 showNotification 设置（如冷启动恢复播放态时
            // lyricInfo 推送先于首次通知更新到达）时，不能整体 return——否则本次 lyricInfo
            // 被丢弃。Dart 端每首歌只推一次（_lyricInfoPushed 去重），丢弃后不再重试，
            // 该曲的 lyricInfo 就永久丢失。此处仅当 lyricInfo 无变化才跳过。
            if (!lyricInfoChanged) return
            lastShownLyricInfo = effectiveLyricInfo
            scheduleMetadataRefresh()
            return
        }
        // 方案B：蓝牙歌词开启且非 ColorOS(LyricInfo) 场景时，把歌词行写入 TITLE
        // （AVRCP 设备据此显示歌词）；ColorOS 场景保留真实曲名（歌词走 extras.lyricInfo）。
        val displayTitle = btLyricDisplayTitle()
        val displayArtist = btLyricDisplayArtist()

        // P0: 文本未变化（歌词行未变 / 开关未切换）时直接跳过，避免无效刷新。
        // 但 LyricInfo 歌词转发（currentLyricInfo 变化）不依赖 title/artist 变化，
        // 即使 title/artist 未变也需要更新 MediaSession 元数据以写入 extras.lyricInfo，
        // 因此本跳过逻辑仅在 lyricInfo 不变时生效。
        if (displayTitle == lastShownBtLyricTitle && displayArtist == lastShownBtLyricArtist && !lyricInfoChanged) return
        lastShownBtLyricTitle = displayTitle
        lastShownBtLyricArtist = displayArtist
        lastShownLyricInfo = effectiveLyricInfo

        // 方案B阶段5：保活通知走 IMPORTANCE_NONE 渠道（系统不显示），
        // 不再在此显式 notify（否则第二条无封面卡片会重新出现，造成"封面消失"观感）。
        // 展示层完全交给媒体3 now-playing 通知（有封面/控制按钮）。

        // P0: setMetadata 300ms 合并节流：歌词行高频变化时合并为一次刷新，
        // 避免无节流 setMetadata 驱动 SystemUI 媒体卡片高频刷新（魅族等 ROM 卡顿）
        scheduleMetadataRefresh()
    }

    /// P0: 排期一次 MediaSession 元数据刷新（300ms 合并窗口）。
    /// 窗口内多次歌词变化只执行一次 setMetadata，使用执行时刻的最新字段值。
    private fun scheduleMetadataRefresh() {
        if (pendingMetadataRefresh) return
        pendingMetadataRefresh = true
        metadataRefreshHandler.postDelayed({
            pendingMetadataRefresh = false
            performMetadataRefresh()
        }, METADATA_REFRESH_DELAY_MS)
    }

    /// P0: 执行 MediaSession 元数据刷新（合并窗口后，取最新歌词/开关状态）。
    /// 封面压缩开关（Flutter 设置 settings_bluetooth_lyric_compress_art，默认关）：
    /// 开启用 256px 缩略图（lastArtThumb，Binder 负载 ~2MB → ~256KB），关闭用原始 512px。
    /// 每次直接读 SharedPreferences（进程内缓存，读取开销可忽略；开关切换即时生效）。
    private fun performMetadataRefresh() {
        val mediaId = originalMediaId
        if (mediaId.isEmpty()) return
        val effectiveLyricInfo = lyricInfoForCurrentTrack()
        // 方案B阶段5：自定义会话已移除，不再 setMetadata。
        // 媒体3会话的元数据（标题/艺术家/封面/LyricInfo）由下方 updateActiveSession* 同步，
        // 播放态由 ExoPlayer 自动驱动系统媒体卡片；封面压缩开关不再影响 MediaSession 下发。
        // 根因3修复：标题/艺术家 与 extras.lyricInfo 合并为一次 replaceMediaItem，
        // 消除 OPlus 防抖窗口内紧邻补丁导致的 lyricInfo 丢弃（within debounce period, ignore）。
        // 一次提交稳定 title/artist 与当前歌曲匹配的 lyricInfo。
        AudioPlayer.updateActiveSessionTitleArtistAndLyricInfo(
            mediaId,
            metadataGeneration,
            originalTitle,
            originalArtist,
            effectiveLyricInfo,
            btLyricDisplayTitle(),
            btLyricDisplayArtist()
        )
        // 方案B阶段4：按当前开关状态渲染媒体3通知栏的自定义按钮（桌面歌词/收藏）。
        pushMedia3CustomActions(
            lastDesktopLyricEnabled,
            lastIsFavorited,
            hasTranslationForCurrentTrack()
        )
        // MD3Music fork: Vivo 原子随身听（vivomusicmix）歌词推送（歌词就绪后发一次，
        // 定时器 25s 重发兜底）。
        pushVivoAtomicExtras()
    }

    // ==== MD3Music fork: Vivo 原子随身听（vivomusicmix）歌词推送 ====
    // 协议字段照抄 vivo 官方拼写错误（meida / meidia），写成正确拼写反而收不到。
    private val vivoAtomicHandler = Handler(Looper.getMainLooper())
    private var lastVivoLrcSentAt = 0L
    private var lastVivoLrcMediaId = ""

    private fun startVivoAtomicTimer() {
        vivoAtomicHandler.removeCallbacksAndMessages(null)
        vivoAtomicHandler.postDelayed(object : Runnable {
            override fun run() {
                pushVivoAtomicExtras()
                vivoAtomicHandler.postDelayed(this, 25_000L)
            }
        }, 25_000L)
    }

    private fun stopVivoAtomicTimer() {
        vivoAtomicHandler.removeCallbacksAndMessages(null)
    }

    /// 原子随身听歌词：通过 legacy MediaSessionCompat 静态通道向活跃 session 重发
    /// lrc_change extras（framework extras，25s 定时兜底：覆盖"原子在首次发送后才连上"）。
    /// meidia_id 必须与 hook 补进 metadata 的身份完全一致（title|artist），
    /// 否则原子 E0()/z1() 匹配失败 → 封面纯色、歌词不显示（实测 songId 数字 ID 不匹配）。
    /// 无整段歌词时安全跳过，不推空 Bundle。
    private fun pushVivoAtomicExtras() {
        try {
            val mediaId = if (originalMediaId.isNotEmpty()) originalMediaId
                else "$originalTitle|$originalArtist"
            // 与 hook 补的 MEDIA_ID 保持一致：统一用 title|artist 身份
            val atomicMediaId = "$originalTitle|$originalArtist"
            if (originalTitle.isEmpty()) return
            val lrc = AudioPlayer.extractCarLyricsFromLyricInfo(lyricInfoForCurrentTrack())
                ?: return
            androidx.media3.session.legacy.MediaSessionCompat
                .resendVivoLrcChange(lrc, atomicMediaId)
            lastVivoLrcSentAt = System.currentTimeMillis()
            lastVivoLrcMediaId = atomicMediaId
            lastVivoLrcSentLrc = lrc
        } catch (e: Throwable) {
            Log.w(TAG, "pushVivoAtomicExtras failed: ${e.message}", e)
        }
    }

    @Volatile
    private var lastVivoLrcSentLrc = ""

    private fun lyricInfoForCurrentTrack(): String {
        if (currentLyricInfo.isEmpty()) return ""
        return if (currentLyricInfoMediaId.isEmpty() ||
            currentLyricInfoMediaId == originalMediaId) currentLyricInfo else ""
    }

    private fun hasTranslationForCurrentTrack(): Boolean =
        lyricInfoForCurrentTrack().isNotEmpty() && hasLyricTranslation

    private fun isMetadataRequestCurrent(mediaId: String, generation: Long): Boolean =
        mediaId.isNotEmpty() &&
            mediaId == originalMediaId &&
            generation == metadataGeneration

    /**
     * 系统内存回收回调（低内存 32 位 TV 设备内存治理）：
     * 按级别收缩在线封面内存缓存（默认上限 16 MiB）。只移出缓存引用、不 recycle——
     * 通知 / MediaSession 可能仍引用同一张 Bitmap（见 coverMemoryCache 注释）；
     * 缓存 accessOrder=true，当前播放封面是最近访问项，会优先保留。
     */
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        val budgetBytes = when {
            level >= ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN -> 2L * 1024 * 1024
            level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL -> 4L * 1024 * 1024
            level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW -> 8L * 1024 * 1024
            else -> return
        }
        coverMemoryCache.trimTo(budgetBytes)
    }

    override fun onDestroy() {
        if (activeInstance === this) activeInstance = null
        unregisterCarPowerReceiver()
        receiver?.let {
            try {
                unregisterReceiver(it)
            } catch (_: Exception) {}
        }
        lockScreenReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (_: Exception) {}
        }
        lockScreenReceiver = null
        // 释放 Lyricon Provider
        try {
            lyriconProvider?.unregister()
        } catch (_: Exception) {}
        try {
            lyriconProvider?.destroy()
        } catch (_: Exception) {}
        lyriconProvider = null
        // 连接状态与缓存一并作废，避免 Service 重建后沿用旧歌
        lyriconConnected = false
        lyriconCurrentSong = null
        lyriconPendingSong = null
        lyriconPlaybackStarted = false
        // 取消排期中的词幕重连任务，防止服务销毁后回调仍触发
        setLyriconEnabledState(false)
        // P0: 取消排期中的 setMetadata 合并刷新，防止服务销毁后仍回调
        metadataRefreshHandler.removeCallbacksAndMessages(null)
        // MD3Music fork: 取消原子随身听 25s 重发定时器
        vivoAtomicHandler.removeCallbacksAndMessages(null)
        releaseWakeLock()
        // lastArtBitmap 可能仍由 MediaSession 或桌面组件引用，销毁服务时不能 recycle。
        lastArtBitmap = null
        // 缩略图同样可能已被媒体元数据借用；解除本地引用后交给 GC 回收。
        lastArtThumb = null
        // 方案B阶段1：解除媒体3会话承载服务绑定，并让 fork 注销 host
        if (media3ServiceBound) {
            try {
                unbindService(media3ServiceConnection)
            } catch (_: Exception) {}
            media3ServiceBound = false
        }
        // 方案B阶段4：注销媒体3自定义命令监听
        try {
            AudioPlayer.setCustomActionListener(null)
        } catch (_: Throwable) {}
        super.onDestroy()
    }
}
