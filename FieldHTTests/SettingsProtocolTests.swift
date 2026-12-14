import XCTest
@testable import FieldHT

final class SettingsProtocolTests: XCTestCase {
    func testScreenTimeoutEncodingClampsToFiveBitProtocolRange() throws {
        var settings = Settings.empty()
        settings.screenTimeout = 300

        let encoded = ProtocolEncoder.encodeSettings(settings)
        let decoded = try ProtocolDecoder.decodeSettings(encoded)

        XCTAssertEqual(decoded.screenTimeout, Settings.maxScreenTimeout)
    }

    func testScreenTimeoutUpdateValuesStayWithinVerifiedRange() {
        XCTAssertEqual(Settings.selectableScreenTimeouts.max(), Settings.maxScreenTimeout)
        XCTAssertFalse(Settings.selectableScreenTimeouts.contains { $0 > Settings.maxScreenTimeout })
    }

    func testV147DisplayChoicesUseFirmwareValuesAndPreserveAdjacentBits() throws {
        var settings = Settings.empty()
        settings.kissEnabled = true
        settings.kissUploadTxMessage = true
        let never = try XCTUnwrap(RadioPresentation.screenTimeoutOptions.first { $0.label == "Never" })
        settings.screenTimeout = never.value
        let zones = RadioPresentation.timeZoneOptions
        XCTAssertEqual(zones.map(\.value), Array(0...52))
        XCTAssertEqual(zones[23].label, "UTC−0:30")
        XCTAssertEqual(zones[24].label, "UTC")
        XCTAssertEqual(zones[35].label, "UTC+5:30")
        for zone in zones {
            settings.timeOffset = zone.value
            let data = ProtocolEncoder.encodeSettings(settings)
            XCTAssertEqual(data[8] & 0xFE, 0xFE)
            XCTAssertEqual(([UInt8](data)[6...7].reduce(0) { ($0 << 8) | Int($1) } & 0x03F0) >> 4, zone.value)
            XCTAssertEqual(try ProtocolDecoder.decodeSettings(data).timeOffset, zone.value)
        }
        XCTAssertEqual(RadioPresentation.timeZoneChoices(current: 63).last?.value, 63)
        XCTAssertEqual(RadioPresentation.screenTimeoutChoices(current: 0).last?.value, 0)
    }
}
