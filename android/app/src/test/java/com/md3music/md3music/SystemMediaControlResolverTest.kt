package com.md3music.md3music

import com.md3music.md3music.SystemMediaControlResolver.LaunchTarget
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * 播控面板 ROM 适配的纯决策测试。
 *
 * 只验证 `resolveLaunchCandidates` 的分支与回退顺序（不碰 Intent / PackageManager）；
 * 真机能否拉起仍以实机走查为准。
 */
class SystemMediaControlResolverTest {

    private fun resolve(
        manufacturer: String = "Google",
        sdkInt: Int = 34,
        miPlayAvailable: Boolean = false,
        samsungAvailable: Boolean = false,
        systemDialogAvailable: Boolean = false,
        settingsPanelAvailable: Boolean = false,
    ): List<LaunchTarget> = SystemMediaControlResolver.resolveLaunchCandidates(
        manufacturer = manufacturer,
        sdkInt = sdkInt,
        miPlayAvailable = miPlayAvailable,
        samsungAvailable = samsungAvailable,
        systemDialogAvailable = systemDialogAvailable,
        settingsPanelAvailable = settingsPanelAvailable,
    )

    @Test
    fun `API 34 非厂商机走系统输出切换器`() {
        assertEquals(listOf(LaunchTarget.OUTPUT_SWITCHER_API_34), resolve())
    }

    @Test
    fun `小米有妙播时优先妙播并在其后保留标准通路回退`() {
        assertEquals(
            listOf(LaunchTarget.MI_PLAY, LaunchTarget.OUTPUT_SWITCHER_API_34),
            resolve(manufacturer = "Xiaomi", miPlayAvailable = true),
        )
    }

    @Test
    fun `小米妙播不可用时直接落标准通路`() {
        assertEquals(
            listOf(LaunchTarget.OUTPUT_SWITCHER_API_34),
            resolve(manufacturer = "Xiaomi", miPlayAvailable = false),
        )
    }

    @Test
    fun `妙播入口只对小米厂商生效`() {
        // 其它厂商即便探测结果为 true 也不应误入小米分支
        assertEquals(
            listOf(LaunchTarget.OUTPUT_SWITCHER_API_34),
            resolve(manufacturer = "Google", miPlayAvailable = true),
        )
    }

    @Test
    fun `小米 Android 12 13 优先妙播且回退 SystemUI 弹窗`() {
        assertEquals(
            listOf(LaunchTarget.MI_PLAY, LaunchTarget.SYSTEM_UI_DIALOG),
            resolve(
                manufacturer = "xiaomi",
                sdkInt = 33,
                miPlayAvailable = true,
                systemDialogAvailable = true,
            ),
        )
    }

    @Test
    fun `三星可用时优先 MediaActivity 并可回退标准通路`() {
        assertEquals(
            listOf(LaunchTarget.SAMSUNG_MEDIA, LaunchTarget.OUTPUT_SWITCHER_API_34),
            resolve(manufacturer = "samsung", samsungAvailable = true),
        )
    }

    @Test
    fun `三星组件缺失时回退标准通路`() {
        assertEquals(
            listOf(LaunchTarget.OUTPUT_SWITCHER_API_34),
            resolve(manufacturer = "Samsung", samsungAvailable = false),
        )
    }

    @Test
    fun `三星入口只对三星厂商生效`() {
        assertEquals(
            listOf(LaunchTarget.OUTPUT_SWITCHER_API_34),
            resolve(manufacturer = "Xiaomi", samsungAvailable = true),
        )
    }

    @Test
    fun `API 31 到 33 按 SystemUI 弹窗可用性决定`() {
        assertEquals(
            listOf(LaunchTarget.SYSTEM_UI_DIALOG),
            resolve(sdkInt = 31, systemDialogAvailable = true),
        )
        // 弹窗不可用时不会落到设置面板，直接无候选（Dart 侧隐藏入口）
        assertEquals(
            emptyList<LaunchTarget>(),
            resolve(
                sdkInt = 33,
                systemDialogAvailable = false,
                settingsPanelAvailable = true,
            ),
        )
    }

    @Test
    fun `API 30 及以下按设置面板可用性决定`() {
        assertEquals(
            listOf(LaunchTarget.SETTINGS_MEDIA_OUTPUT),
            resolve(sdkInt = 30, settingsPanelAvailable = true),
        )
        assertEquals(
            listOf(LaunchTarget.SETTINGS_MEDIA_OUTPUT),
            resolve(sdkInt = 29, settingsPanelAvailable = true),
        )
        assertEquals(
            emptyList<LaunchTarget>(),
            resolve(
                sdkInt = 30,
                systemDialogAvailable = true,
                settingsPanelAvailable = false,
            ),
        )
    }

    @Test
    fun `API 34 不因旧档位可解析而混入旧入口`() {
        assertEquals(
            listOf(LaunchTarget.OUTPUT_SWITCHER_API_34),
            resolve(
                sdkInt = 34,
                systemDialogAvailable = true,
                settingsPanelAvailable = true,
            ),
        )
    }
}
