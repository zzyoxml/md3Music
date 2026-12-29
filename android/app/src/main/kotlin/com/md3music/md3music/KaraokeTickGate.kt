package com.md3music.md3music

/**
 * 逐字歌词 32ms 重绘调度的纯判定。
 *
 * 仅在「逐字行激活 + 未暂停 + 亮屏」时排下一拍；熄屏后不再自续 postDelayed，
 * 亮屏时由 GradientTextView.resumeKaraokeTick() 直接恢复调度（不改基准位置）。
 */
object KaraokeTickGate {
    fun shouldSchedule(
        karaokeActive: Boolean,
        karaokePaused: Boolean,
        screenOn: Boolean,
    ): Boolean = karaokeActive && !karaokePaused && screenOn
}