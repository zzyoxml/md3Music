package com.kupod.musicdisk

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.media.MediaRouter2
import android.os.Build
import android.util.Log
import androidx.annotation.RequiresApi

/**
 * 系统播控面板（输出切换器）的 ROM 自适应唤起。
 *
 * 适配口径移植自 FlamingoSank 的 `SystemMediaControlResolver`，并补上社区 fork
 * （BoomingMusic / ArchiveTune / media-kit）修过的几处短板：
 * - 小米、三星的厂商入口不可解析或启动失败时**继续回退**到标准通路，而不是直接回 false；
 * - 标准通路的 `startActivity` 也包 try/catch，避免 ROM 拒绝时把异常抛回 Dart；
 * - Android 11+ 包可见性靠 `AndroidManifest.xml` 的 `<queries>` 声明保证
 *   （`queryIntentActivities` 能看见 systemui / settings / 两个厂商插件包）。
 *
 * 分支（与 FlamingoSank 一致）：
 * 1. 小米（`MANUFACTURER` 含 xiaomi，非国际版）：显式组件
 *    `miui.systemui.plugin/miui.systemui.miplay.MiPlayDetailActivity`（「妙播」详情页）；
 * 2. 三星（`MANUFACTURER` 含 samsung）：显式组件
 *    `com.samsung.android.mdx.quickboard/com.samsung.android.mdx.quickboard.view.MediaActivity`；
 * 3. 其余 ROM 按 SDK 分档：
 *    - API ≥ 34：`MediaRouter2.showSystemOutputSwitcher()`（系统输出切换器）；
 *    - API 31–33：`com.android.systemui.action.LAUNCH_MEDIA_OUTPUT_DIALOG`；
 *    - API ≤ 30：`com.android.settings.panel.action.MEDIA_OUTPUT`（设置面板）。
 *    后两档都先确认 `queryIntentActivities` 命中系统应用（`FLAG_SYSTEM`）再启动，
 *    避免被第三方 Activity 冒领。
 *
 * 刻意不做蓝牙设置跳转兜底：设置页管的是配对，回答不了「现在从哪放」。
 */
internal object SystemMediaControlResolver {

    private const val TAG = "MediaOutput"

    private const val MI_PLAY_PACKAGE = "miui.systemui.plugin"
    private const val MI_PLAY_ACTIVITY = "miui.systemui.miplay.MiPlayDetailActivity"

    private const val SAMSUNG_PACKAGE = "com.samsung.android.mdx.quickboard"
    private const val SAMSUNG_ACTIVITY =
        "com.samsung.android.mdx.quickboard.view.MediaActivity"

    private const val SYSTEM_UI_PACKAGE = "com.android.systemui"
    private const val ACTION_SYSTEM_UI_OUTPUT_DIALOG =
        "com.android.systemui.action.LAUNCH_MEDIA_OUTPUT_DIALOG"
    private const val EXTRA_SYSTEM_UI_PACKAGE_NAME = "package_name"

    private const val ACTION_SETTINGS_MEDIA_OUTPUT =
        "com.android.settings.panel.action.MEDIA_OUTPUT"
    private const val EXTRA_SETTINGS_PACKAGE_NAME =
        "com.android.settings.panel.extra.PACKAGE_NAME"

    /** 最终落地的唤起方式（纯决策结果，便于 JVM 单测逐分支覆盖）。 */
    enum class LaunchTarget {
        MI_PLAY,
        SAMSUNG_MEDIA,
        OUTPUT_SWITCHER_API_34,
        SYSTEM_UI_DIALOG,
        SETTINGS_MEDIA_OUTPUT,
    }

    /**
     * 当前 ROM / 系统版本下是否有可用的系统播控入口。
     *
     * false 时 Dart 侧直接隐藏「更多设备」整行 —— 宁可少一个入口，也不留点了没反应的假按钮。
     */
    fun isSupported(context: Context): Boolean = launchCandidatesFor(context).isNotEmpty()

    /**
     * 依次尝试所有候选入口，首个成功即返回 true。
     *
     * 返回 false 的常见原因：系统版本过低没有对应面板、App 不在前台
     * （`showSystemOutputSwitcher` 会被系统忽略）、ROM 拒绝了 Intent。
     */
    fun open(context: Context): Boolean {
        for (target in launchCandidatesFor(context)) {
            if (launch(context, target)) return true
        }
        return false
    }

    /**
     * 纯决策：按厂商、SDK 与各入口可解析性给出**有序**候选列表。
     *
     * 厂商入口排在前面（小米 -> 三星 -> 标准通路），厂商入口启动失败时调用方会顺延尝试；
     * 标准通路只在当前 SDK 档位对应的那一种——API 31–33 只认 SystemUI 弹窗，
     * API ≤ 30 只认设置面板，不在档位外的 action 上浪费尝试。
     */
    internal fun resolveLaunchCandidates(
        manufacturer: String,
        sdkInt: Int,
        miPlayAvailable: Boolean,
        samsungAvailable: Boolean,
        systemDialogAvailable: Boolean,
        settingsPanelAvailable: Boolean,
    ): List<LaunchTarget> {
        val targets = ArrayList<LaunchTarget>(3)
        if (miPlayAvailable && isXiaomiManufacturer(manufacturer)) {
            targets.add(LaunchTarget.MI_PLAY)
        }
        if (samsungAvailable && isSamsungManufacturer(manufacturer)) {
            targets.add(LaunchTarget.SAMSUNG_MEDIA)
        }
        when {
            sdkInt >= 34 -> targets.add(LaunchTarget.OUTPUT_SWITCHER_API_34)
            sdkInt >= 31 -> if (systemDialogAvailable) targets.add(LaunchTarget.SYSTEM_UI_DIALOG)
            else -> if (settingsPanelAvailable) {
                targets.add(LaunchTarget.SETTINGS_MEDIA_OUTPUT)
            }
        }
        return targets
    }

    private fun launchCandidatesFor(context: Context): List<LaunchTarget> {
        val manufacturer = Build.MANUFACTURER.orEmpty()
        val sdkInt = Build.VERSION.SDK_INT
        val miPlayAvailable = isXiaomiManufacturer(manufacturer) &&
            !isMiuiInternationalBuild() &&
            isComponentResolvable(context, miPlayIntent())
        val samsungAvailable = isSamsungManufacturer(manufacturer) &&
            isComponentResolvable(context, samsungMediaIntent())
        val systemDialogAvailable =
            sdkInt in 31..33 && hasSystemActivity(context, systemUiDialogIntent(context))
        val settingsPanelAvailable =
            sdkInt < 31 && hasSystemActivity(context, settingsPanelIntent(context))
        return resolveLaunchCandidates(
            manufacturer = manufacturer,
            sdkInt = sdkInt,
            miPlayAvailable = miPlayAvailable,
            samsungAvailable = samsungAvailable,
            systemDialogAvailable = systemDialogAvailable,
            settingsPanelAvailable = settingsPanelAvailable,
        )
    }

    private fun launch(context: Context, target: LaunchTarget): Boolean = when (target) {
        LaunchTarget.MI_PLAY -> startExplicit(context, miPlayIntent())
        LaunchTarget.SAMSUNG_MEDIA -> startExplicit(context, samsungMediaIntent())
        // 候选列表已按 sdkInt 分档；此处再显式判断，让 lint(NewApi) 能识别版本保护。
        LaunchTarget.OUTPUT_SWITCHER_API_34 ->
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
                showOutputSwitcherApi34(context)
        LaunchTarget.SYSTEM_UI_DIALOG ->
            startSystemDialog(context, systemUiDialogIntent(context))
        LaunchTarget.SETTINGS_MEDIA_OUTPUT ->
            startSystemDialog(context, settingsPanelIntent(context))
    }

    private fun isXiaomiManufacturer(manufacturer: String): Boolean =
        manufacturer.contains("xiaomi", ignoreCase = true)

    private fun isSamsungManufacturer(manufacturer: String): Boolean =
        manufacturer.contains("samsung", ignoreCase = true)

    private fun miPlayIntent(): Intent = Intent().apply {
        flags = Intent.FLAG_ACTIVITY_NEW_TASK
        setClassName(MI_PLAY_PACKAGE, MI_PLAY_ACTIVITY)
    }

    private fun samsungMediaIntent(): Intent = Intent().apply {
        flags = Intent.FLAG_ACTIVITY_NEW_TASK
        setClassName(SAMSUNG_PACKAGE, SAMSUNG_ACTIVITY)
    }

    private fun systemUiDialogIntent(context: Context): Intent = Intent().apply {
        action = ACTION_SYSTEM_UI_OUTPUT_DIALOG
        setPackage(SYSTEM_UI_PACKAGE)
        putExtra(EXTRA_SYSTEM_UI_PACKAGE_NAME, context.packageName)
    }

    private fun settingsPanelIntent(context: Context): Intent = Intent().apply {
        flags = Intent.FLAG_ACTIVITY_NEW_TASK
        action = ACTION_SETTINGS_MEDIA_OUTPUT
        putExtra(EXTRA_SETTINGS_PACKAGE_NAME, context.packageName)
    }

    /** 厂商显式组件是否存在且可被外部拉起（未导出/未安装都会落到 empty）。 */
    private fun isComponentResolvable(context: Context, intent: Intent): Boolean = try {
        context.packageManager.queryIntentActivities(intent, 0).isNotEmpty()
    } catch (e: Exception) {
        Log.w(TAG, "厂商播控组件探测失败：$e")
        false
    }

    /** 隐式 Intent 是否解析到系统应用（`FLAG_SYSTEM`），防止第三方 Activity 冒领。 */
    private fun hasSystemActivity(context: Context, intent: Intent): Boolean = try {
        context.packageManager.queryIntentActivities(intent, 0).any { resolveInfo ->
            val appInfo = resolveInfo.activityInfo?.applicationInfo
            appInfo != null && (appInfo.flags and ApplicationInfo.FLAG_SYSTEM) != 0
        }
    } catch (e: Exception) {
        Log.w(TAG, "系统播控 Intent 探测失败：$e")
        false
    }

    /** 小米国际版没有国内版妙播体系，跳过厂商入口直接走标准通路。 */
    @SuppressLint("PrivateApi")
    private fun isMiuiInternationalBuild(): Boolean = try {
        val clazz = Class.forName("miui.os.Build")
        val field = clazz.getField("IS_INTERNATIONAL_BUILD")
        field.getBoolean(null)
    } catch (_: Throwable) {
        false
    }

    private fun startExplicit(context: Context, intent: Intent): Boolean = try {
        context.startActivity(intent)
        true
    } catch (e: Exception) {
        Log.w(TAG, "厂商播控入口启动失败，回退标准通路：$e")
        false
    }

    private fun startSystemDialog(context: Context, intent: Intent): Boolean {
        if (!hasSystemActivity(context, intent)) return false
        return try {
            context.startActivity(intent)
            true
        } catch (e: Exception) {
            Log.w(TAG, "系统播控面板启动失败：$e")
            false
        }
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun showOutputSwitcherApi34(context: Context): Boolean = try {
        MediaRouter2.getInstance(context).showSystemOutputSwitcher()
    } catch (e: Exception) {
        Log.w(TAG, "showSystemOutputSwitcher 失败：$e")
        false
    }
}
