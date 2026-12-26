package com.md3music.md3music

import org.junit.Assert.assertEquals
import org.junit.Test

class FloatingLyricPositionTest {
    @Test
    fun shortWindowMovesWithinScreenFromCenterOrigin() {
        // 1080 屏、300 宽窗口：中心原点的 x 范围为 [-390, 390]。
        assertEquals(-390, FloatingLyricPosition.clampCenterX(-999, 1080, 300))
        assertEquals(390, FloatingLyricPosition.clampCenterX(999, 1080, 300))
        assertEquals(120, FloatingLyricPosition.clampCenterX(120, 1080, 300))
    }

    @Test
    fun disabledHorizontalMovementAlwaysRestoresCenter() {
        assertEquals(0, FloatingLyricPosition.restoredCenterX(false, 320))
        assertEquals(-80, FloatingLyricPosition.restoredCenterX(true, -80))
    }

    @Test
    fun fullWidthOrWiderWindowCannotMoveHorizontally() {
        assertEquals(0, FloatingLyricPosition.clampCenterX(100, 1080, 1080))
        assertEquals(0, FloatingLyricPosition.clampCenterX(-100, 1080, 1200))
    }
}
