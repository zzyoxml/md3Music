package com.md3music.md3music

import android.content.Context
import android.graphics.Bitmap
import android.util.Log

/**
 * 桌面小组件的封面持久化状态。
 *
 * ## 为什么需要它
 *
 * 三个小组件（4×1 音乐、2×2 封面、概念版）的封面都靠伴生对象里的
 * `cachedArtwork` 位图传递 —— 那是**进程内存静态变量**。系统回收进程后它归零，
 * 而桌面会随时重新拉取 RemoteViews（周期刷新 `updatePeriodMillis`、开机、
 * 重启启动器、内存紧张后重建）。此时小组件只剩占位底，用户看到的就是
 * 「小组件封面经常丢失」。
 *
 * 本类把「当前封面来源 URL」持久化到 SharedPreferences，配合
 * [AudioPlaybackService.readCachedCoverFromDisk]（它读的是通知链已落盘的
 * `cache/cover_cache/`），进程重启后也能把封面重新取回来。
 *
 * ## 分工
 *
 * - 写：`AudioPlaybackService` 加载完封面后调 [setArtwork]（同时落盘封面 + 存 URL）；
 * - 读：各 Provider 的 `updateWidget` 调 [resolveArtwork]（内存 → 磁盘）。
 *
 * 三个小组件共用同一份 URL：它们展示的永远是同一首歌的封面。
 */
internal object WidgetArtworkState {

    private const val TAG = "WidgetArt"
    private const val PREFS_NAME = "cover_widget_state"
    private const val PREF_ART_URL = "art_url"

    /** 内存中的封面位图（进程内快速路径）。 */
    @Volatile
    var cachedArtwork: Bitmap? = null

    /**
     * 内存中的封面来源 URL（持久化值的内存镜像）。
     *
     * 可写：Provider 的 `cachedArtUrl = ...` 旧调用点直接赋值时走这里。
     * 只改内存、不写盘 —— 持久化统一走 [setArtwork]（它成对处理位图 + URL）。
     */
    @Volatile
    var cachedUrl: String? = null

    /** 屏蔽重复的「磁盘恢复失败」日志：每次周期刷新都会重试，刷屏无意义。 */
    @Volatile
    private var lastMissUrl: String? = null

    /** 由 AudioPlaybackService 调用：写入封面 + 来源 URL，并持久化 URL。 */
    fun setArtwork(context: Context, bmp: Bitmap?, url: String?) {
        cachedArtwork = bmp
        cachedUrl = url
        lastMissUrl = null
        try {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            if (url.isNullOrEmpty()) {
                prefs.edit().remove(PREF_ART_URL).apply()
            } else {
                prefs.edit().putString(PREF_ART_URL, url).apply()
            }
        } catch (e: Exception) {
            Log.w(TAG, "persist art url failed", e)
        }
    }

    /** 读回持久化的封面 URL（进程重启后 [resolveArtwork] 走这里）。 */
    private fun persistedArtUrl(context: Context): String? {
        cachedUrl?.let { return it }
        val stored = try {
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .getString(PREF_ART_URL, null)
        } catch (_: Exception) {
            null
        }
        if (!stored.isNullOrEmpty()) cachedUrl = stored
        return stored
    }

    /**
     * 取当前封面：内存优先；内存为空（进程刚重启）时用持久化 URL 从磁盘缓存恢复。
     *
     * 恢复成功会回填 [cachedArtwork]，同一进程内后续刷新不再重复解码。
     */
    fun resolveArtwork(context: Context): Bitmap? {
        cachedArtwork?.let { if (!it.isRecycled) return it }
        val url = persistedArtUrl(context) ?: return null
        val disk = AudioPlaybackService.readCachedCoverFromDisk(context, url)
        if (disk == null) {
            if (lastMissUrl != url) {
                lastMissUrl = url
                Log.i(TAG, "art restore miss (disk cache gone) url=$url")
            }
            return null
        }
        cachedArtwork = disk
        Log.i(TAG, "art restored from disk cache url=$url")
        return disk
    }
}
