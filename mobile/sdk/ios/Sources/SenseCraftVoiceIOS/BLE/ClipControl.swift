import Foundation

/// One encrypted AT command per ATT write, including on a 1.0 peripheral.
enum ClipControl {
    private static let removed: Set<String> = [
        "DOWNLOAD", "LIST", "MARKS", "RTC", "VIS", "STREAM", "AUDIOVIS",
        "UDP", "WSTA", "WIFICFG"
    ]

    static func payload(_ command: String, limit: Int) throws -> Data {
        let bytes = Data(command.utf8)
        guard bytes.count <= min(limit, 255), !bytes.contains(0),
              !bytes.contains(10), !bytes.contains(13),
              command.range(of: #"^[Aa][Tt]\+[A-Za-z0-9_]+([=?].*)?$"#,
                            options: .regularExpression) != nil else {
            throw SenseCraftVoiceError.invalidResponse("Invalid or oversized BLE command")
        }
        let body = command.dropFirst(3)
        let name = body.prefix { $0 != "=" && $0 != "?" }
        let verb = name.uppercased()
        if removed.contains(verb) ||
            (verb == "START" && body.uppercased().contains("RTC")) ||
            (verb == "WIFI" && body.uppercased() != "WIFI=OFF") ||
            (verb == "PAIR" && body.uppercased() != "PAIR?") {
            throw SenseCraftVoiceError.unsupported("Use direct Wi-Fi DTLS upload")
        }
        return bytes
    }
}
