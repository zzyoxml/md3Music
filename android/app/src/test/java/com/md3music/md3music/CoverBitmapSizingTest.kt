package com.md3music.md3music

import org.junit.Assert.assertEquals
import org.junit.Test

class CoverBitmapSizingTest {
    @Test
    fun oversizedCoverUsesPowerOfTwoSamplingToStayWithinTarget() {
        assertEquals(8, coverBitmapSampleSize(4000, 3000, 512))
        assertEquals(2, coverBitmapSampleSize(1024, 1024, 512))
        assertEquals(1, coverBitmapSampleSize(512, 400, 512))
    }

    @Test
    fun invalidDimensionsFallBackToNoSampling() {
        assertEquals(1, coverBitmapSampleSize(0, 500, 512))
        assertEquals(1, coverBitmapSampleSize(500, 500, 0))
    }

    @Test
    fun coverWidgetBoxUsesSameAxisMeanInsteadOfMixingOrientations() {
        // 竖屏 minW=132, maxW=160（minW 不该与竖屏 maxH=200 跨轴拼比）
        assertEquals(146f to 175f, coverWidgetBoxDp(132, 160, 150, 200))
        // 单边 0（部分桌面未上报该方向）时取同轴有效值，不回落到另一轴
        assertEquals(132f to 132f, coverWidgetBoxDp(132, 0, 132, 0))
        assertEquals(160f to 150f, coverWidgetBoxDp(0, 160, 150, 0))
    }

    @Test
    fun coverWidgetBoxFallsBackToMetadataSizeWhenAllZero() {
        assertEquals(147f to 132f, coverWidgetBoxDp(0, 0, 0, 0))
    }
}
