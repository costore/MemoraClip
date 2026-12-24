import XCTest
@testable import SenseCraftVoiceIOS

final class ClipControlTests: XCTestCase {
    func testSingleControlWrite() throws {
        for command in ["AT+VERSION", "AT+GSTAT", "AT+UP?", "AT+WSCAN", "AT+PAIR?", "AT+WIFI=off"] {
            XCTAssertEqual(try ClipControl.payload(command, limit: 20), Data(command.utf8))
        }
        XCTAssertThrowsError(try ClipControl.payload("AT+NAME=一二三四五", limit: 20))
        XCTAssertThrowsError(try ClipControl.payload("AT+CFG=" + String(repeating: "a", count: 249), limit: 512))
    }

    func testNoLegacyTrafficOrSecretEcho() {
        for command in ["AT+WSTA=demo,secret", "AT+UDP?", "at+List?1", "AT+WIFI=on", "AT+DOWNLOAD=x",
                        "AT+MARKS", "AT+VIS", "AT+START=rtc", "AT+START=RTC", "AT+PAIR=reset",
                        "AT+UP?\rAT+LIST", "AT+UP?\u{0}"] {
            XCTAssertThrowsError(try ClipControl.payload(command, limit: 512)) { failure in
                XCTAssertFalse(String(describing: failure).contains("secret"))
            }
        }
    }
}
