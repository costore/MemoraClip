package io.sensecraft.voice.android

/** Prevent legacy file/stream requests even when the device still has the 1.0 service. */
internal object ClipControl {
    private val syntax = Regex("""[Aa][Tt]\+([A-Za-z0-9_]+)([=?][^\r\n\x00]*)?""")
    private val removed = setOf(
        "DOWNLOAD", "LIST", "MARKS", "RTC", "VIS", "STREAM", "AUDIOVIS",
        "UDP", "WSTA", "WIFICFG",
    )

    fun payload(command: String, limit: Int): ByteArray {
        val encoded = command.toByteArray(Charsets.UTF_8)
        val match = syntax.matchEntire(command)
        if (match == null || encoded.size > minOf(limit, 255)) {
            throw SenseCraftVoiceError.InvalidResponse("Invalid or oversized BLE command")
        }
        val name = match.groupValues[1].uppercase()
        val argument = match.groupValues[2]
        if (name in removed ||
            name == "START" && argument.contains("rtc", ignoreCase = true) ||
            name == "WIFI" && !argument.equals("=OFF", ignoreCase = true) ||
            name == "PAIR" && argument != "?"
        ) {
            throw SenseCraftVoiceError.Unsupported("Use direct Wi-Fi DTLS upload")
        }
        return encoded
    }
}
