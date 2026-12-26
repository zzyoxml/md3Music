package com.md3music.md3music

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * UAC 实体类控制请求 wIndex 构造回归：
 * 低字节必须是 AudioControl 接口号，不能写死 0（HID 排在 AudioControl 之前的设备，
 * 如 iBasso DC03 Pro，AC 接口号是 1）。
 */
class UsbUacIndexTest {

    @Test
    fun wIndex_usesAudioControlInterfaceNumberInLowByte() {
        // iBasso DC03 Pro：interface 0=HID、AudioControl=1、Clock Source=0x01 → wIndex=0x0101
        assertEquals(0x0101, uacEntityWIndex(0x01, 1))
        // 常规 AC=0 设备：结果与旧实现（写死 0）完全一致，不回归
        assertEquals(0x0100, uacEntityWIndex(0x01, 0))
        assertEquals(0x0502, uacEntityWIndex(0x05, 2))
    }

    @Test
    fun wIndex_masksEntityIdAndInterfaceNumberTo8Bits() {
        assertEquals(0x0301, uacEntityWIndex(0x103, 0x201))
    }
}