package com.kupod.musicdisk

import org.junit.Assert.assertEquals
import org.junit.Test

class UsbUacIndexTest {
    @Test
    fun lowByteIsAudioControlInterface() {
        // iBasso DC03 Pro：interface 0 是 HID，AudioControl 在 1。
        assertEquals(0x0101, uacEntityWIndex(0x01, 1))
        assertEquals(0x0100, uacEntityWIndex(0x01, 0))
        assertEquals(0x0301, uacEntityWIndex(0x103, 0x201))
    }
}
