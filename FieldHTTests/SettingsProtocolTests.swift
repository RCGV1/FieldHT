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

    func testPTTReleaseTransitionsKeepNeighborBitsAndDoNotRestoreStaleModes() throws {
        let modes: [(PTTReleaseMode, UInt8, UInt8)] = [
            (.none, 0, 0), (.idAndGPS, 0xE0, 0), (.id, 0x60, 0),
            (.gps, 0x80, 0), (.aprs, 0xE0, 2), (.rogerBeep, 1, 0)
        ]
        var body = ProtocolEncoder.encodeBeaconSettings(.empty())
        body[2] = 0xD5
        for (original, first, second) in modes {
            body[1] = 0x1E | first
            body[2] = (body[2] & 0xFD) | second
            let decoded = try ProtocolDecoder.decodeBeaconSettings(body)
            XCTAssertEqual(decoded.pttReleaseMode, original)
            for (mode, newFirst, newSecond) in modes {
                var draft = decoded
                draft.setPTTReleaseMode(mode)
                let data = ProtocolEncoder.encodeBeaconSettings(draft.preservingWireFormat(of: decoded))
                var expected = body
                expected[1] = 0x1E | newFirst
                expected[2] = 0xD5 | newSecond
                XCTAssertEqual(data, expected)
                XCTAssertEqual(try ProtocolDecoder.decodeBeaconSettings(data).pttReleaseMode, mode)
            }
        }
        let latest = try ProtocolDecoder.decodeBeaconSettings(body)
        body[1] = 0x81
        var custom = try ProtocolDecoder.decodeBeaconSettings(body)
        XCTAssertNil(custom.pttReleaseMode)
        custom.beaconMessage = "Unrelated"
        XCTAssertEqual(ProtocolEncoder.encodeBeaconSettings(custom)[1], 0x81)
        let merged = custom.preservingWireFormat(of: latest)
        XCTAssertEqual(merged.pttReleaseMode, .rogerBeep)
        XCTAssertEqual(merged.beaconMessage, "Unrelated")
    }

    func testChannelPowerAndMixedTonesSurviveRenameAndPowerChanges() throws {
        var channel = Channel.empty(channelID: 1)
        channel.rxSubAudio = .dcs(DCS(n: 23))
        channel.txSubAudio = .frequency(88.5)

        for (high, medium) in [(false, false), (false, true), (true, false), (true, true)] {
            channel.txAtMaxPower = high
            channel.txAtMedPower = medium
            let original = try ProtocolDecoder.decodeChannel(ProtocolEncoder.encodeChannel(channel))
            var renamed = original
            renamed.name = "Renamed"
            renamed.transmitPower = original.transmitPower
            let confirmed = try ProtocolDecoder.decodeChannel(ProtocolEncoder.encodeChannel(renamed))
            XCTAssertEqual(confirmed.name, "Renamed")
            XCTAssertEqual(confirmed.txAtMaxPower, high)
            XCTAssertEqual(confirmed.txAtMedPower, medium)
            XCTAssertEqual(confirmed.rxSubAudio, .dcs(DCS(n: 23)))
            XCTAssertEqual(confirmed.txSubAudio, .frequency(88.5))

            for power in ChannelTransmitPower.allCases {
                renamed.transmitPower = power
                let programmed = try ProtocolDecoder.decodeChannel(ProtocolEncoder.encodeChannel(renamed))
                XCTAssertEqual(programmed.txAtMaxPower, power == .high)
                XCTAssertEqual(programmed.txAtMedPower, power == .medium)
            }
        }
    }
}
