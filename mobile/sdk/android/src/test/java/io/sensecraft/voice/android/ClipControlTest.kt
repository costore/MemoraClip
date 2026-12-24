package io.sensecraft.voice.android

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Test

class ClipControlTest {
    @Test
    fun singleControlWrite() {
        for (command in listOf("AT+VERSION", "AT+GSTAT", "AT+UP?", "AT+WSCAN", "AT+PAIR?", "AT+WIFI=off")) {
            assertArrayEquals(command.toByteArray(), ClipControl.payload(command, 20))
        }
        assertThrows(SenseCraftVoiceError.InvalidResponse::class.java) {
            ClipControl.payload("AT+NAME=一二三四五", 20)
        }
        assertThrows(SenseCraftVoiceError.InvalidResponse::class.java) {
            ClipControl.payload("AT+CFG=" + "a".repeat(249), 512)
        }
    }

    @Test
    fun noLegacyTrafficOrSecretEcho() {
        for (command in listOf(
            "AT+WSTA=demo,secret", "AT+UDP?", "at+List?1", "AT+WIFI=on", "AT+DOWNLOAD=x",
            "AT+MARKS", "AT+VIS", "AT+START=rtc", "AT+START=RTC", "AT+PAIR=reset",
            "AT+UP?\rAT+LIST", "AT+UP?\u0000",
        )) {
            val error = assertThrows(SenseCraftVoiceError::class.java) {
                ClipControl.payload(command, 512)
            }
            assertFalse(error.toString().contains("secret"))
        }
    }
}
