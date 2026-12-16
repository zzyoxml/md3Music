package com.md3music.md3music

/** 桌面歌词悬浮窗在 `Gravity.CENTER_HORIZONTAL` 下的位置计算。 */
object FloatingLyricPosition {
    /** 关闭横向移动后，无论之前拖到哪里都回到屏幕水平中心。 */
    fun restoredCenterX(allowHorizontalMove: Boolean, savedX: Int): Int =
        if (allowHorizontalMove) savedX else 0

    /**
     * WindowManager 的 x 是相对屏幕水平中心的偏移。限制完整窗口留在屏幕内；
     * 窗口比屏幕宽时可移动范围为 0，调用方应先用屏宽上限约束窗口宽度。
     */
    fun clampCenterX(x: Int, screenWidthPx: Int, windowWidthPx: Int): Int {
        val range = ((screenWidthPx - windowWidthPx).coerceAtLeast(0)) / 2
        return x.coerceIn(-range, range)
    }
}
