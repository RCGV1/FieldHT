import XCTest
@testable import FieldHT

final class SettingsProtocolTests: XCTestCase {
    func testStockMicETypeLabelsDistinguishEmergencyAndReserved() {
        let names = (0...15).map { BeaconSettings.micETypeLabel($0, firmwareVersion: 147) }
        XCTAssertEqual(Set(names).count, 16)
        XCTAssertEqual(names[7], "Emergency")
        XCTAssertEqual(names[8], "C0 · Custom-0")
        XCTAssertEqual(names[14], "C6 · Custom-6")
        XCTAssertEqual(names[15], "Current setting (15)")
        XCTAssertEqual(BeaconSettings.micETypeLabel(7, firmwareVersion: 146), "Type 7")
    }

    func testMessageOnlyEditNeverRestoresHandsetLocationSharing() throws {
        for length in [46, 50, 52] {
            var bytes = Data(repeating: 0, count: length)
            bytes[1] = 0x10
            bytes[3] = 30
            let baseline = try ProtocolDecoder.decodeBeaconSettings(bytes)
            XCTAssertTrue(baseline.shouldShareLocation)
            var draft = baseline
            draft.beaconMessage = "TEST"
            bytes[1] = 0
            bytes[3] = 0
            let latest = try ProtocolDecoder.decodeBeaconSettings(bytes)
            let merged = try draft.mergingChanges(from: baseline, into: latest)
            let encoded = ProtocolEncoder.encodeBeaconSettings(merged)
            XCTAssertEqual(encoded.count, length)
            let actual = try ProtocolDecoder.decodeBeaconSettings(encoded)
            XCTAssertEqual(actual.beaconMessage, "TEST")
            XCTAssertFalse(actual.shouldShareLocation)
            XCTAssertEqual(actual.locationShareInterval, 0)
            try merged.confirmReadback(actual)
            draft.locationShareInterval = 60
            XCTAssertThrowsError(try draft.mergingChanges(from: baseline, into: latest))
            var changed = baseline
            changed.locationShareInterval = 90
            let off = try latest.mergingChanges(from: baseline, into: changed)
            XCTAssertFalse(off.shouldShareLocation)
            XCTAssertEqual(off.locationShareInterval, 0)
        }
    }

    func testV147GPSAndWeatherPreserveRawValuesAndOnlyEditVerifiedBits() throws {
        XCTAssertEqual(Settings.weatherFrequenciesKHz, [162550, 162400, 162475, 162425, 162450, 162500, 162525])
        let location = try XCTUnwrap(RadioCustomLocation(latitude: -37.5, longitude: -122.5))
        for value in UInt8(0)...15 {
            for custom in [false, true] {
                var raw = Data(repeating: 0, count: 22)
                raw[6] = 0xC3 | (value << 2)
                raw[10] = 0xC3 | (value << 2)
                raw[15] = custom ? 0xFF : 0xFB
                let settings = try ProtocolDecoder.decodeSettings(raw)
                XCTAssertEqual(settings.gpsMode, custom ? .custom : (value == 0 ? .off : .on))
                XCTAssertEqual(settings.noaaCh, Int(value))
                XCTAssertEqual(settings.wxMode, 3)
                let other = try ProtocolEncoder.patchSettingsPayload(raw) { $0.disTone.toggle() }
                for index in [6, 10, 15] { XCTAssertEqual(other[index], raw[index]) }
                for enabled in [true, false] {
                    var expected = raw
                    expected[6] = enabled ? 0xDF : 0xC3
                    expected[15] &= 0xFB
                    let actual = try ProtocolEncoder.patchSettingsPayload(raw) { $0.setGPSOn(enabled) }
                    XCTAssertEqual(actual, expected)
                }
                let patched = try ProtocolEncoder.patchSettingsPayload(raw) { RadioCustomLocation.apply(location, to: &$0) }
                XCTAssertEqual(patched[6], raw[6])
                XCTAssertEqual(patched[15], 0xFF)
                XCTAssertEqual(try ProtocolDecoder.decodeSettings(patched).gpsMode, .custom)
                for channel in Settings.weatherFrequenciesKHz.indices {
                    for mode in 0...2 {
                        var expected = raw
                        expected[10] = UInt8((mode << 6) | (channel << 2) | 3)
                        let actual = try ProtocolEncoder.patchSettingsPayload(raw) {
                            $0.wxMode = mode
                            $0.noaaCh = channel
                        }
                        XCTAssertEqual(actual, expected)
                    }
                }
            }
        }
    }

    func testAPRSReleaseModeRequiresFirmware138UnlessAlreadyStored() {
        XCTAssertFalse(PTTReleaseMode.choices(firmwareVersion: 137, current: .id).contains(.aprs))
        XCTAssertFalse(PTTReleaseMode.choices(firmwareVersion: 137, current: nil).contains(.aprs))
        XCTAssertTrue(PTTReleaseMode.choices(firmwareVersion: 137, current: .aprs).contains(.aprs))
        XCTAssertEqual(PTTReleaseMode.choices(firmwareVersion: 138, current: nil), PTTReleaseMode.allCases)
    }

    func testV147DeviceInfoNoiseReductionBitIsIndependentOfSmartBeacon() throws {
        var payload = Data([0x06, 0x01, 0x04, 0x01, 0x00, 0x93, 0xd0, 0x68, 0x1e, 0x54])
        let stock = try ProtocolDecoder.decodeDeviceInfo(payload)
        XCTAssertEqual(stock.firmwareVersion, 147)
        XCTAssertEqual(stock.supportsNoiseReduction, false)
        XCTAssertTrue(stock.supportsSmartBeacon)
        payload[9] |= 0x08
        let supported = try ProtocolDecoder.decodeDeviceInfo(payload)
        XCTAssertEqual(supported.supportsNoiseReduction, true)
        XCTAssertTrue(supported.supportsSmartBeacon)
        XCTAssertEqual(supported.frequencyRangeCount, stock.frequencyRangeCount)
    }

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

    func testV147PowerAndAudioChoicesChangeOnlyTheirWireFields() throws {
        var seed = Settings.empty()
        seed.autoShareLocCh = 30
        seed.adaptiveResponse = true
        seed.disTone = true
        seed.powerSavingMode = true
        seed.btMicGain = 5
        seed.disableBluetoothMic = true
        seed.voxDelay = 7

        let before = ProtocolEncoder.encodeSettings(seed)
        for choice in RadioPresentation.autoPowerOffOptions {
            var edited = try ProtocolDecoder.decodeSettings(before)
            edited.autoPowerOff = choice.value
            var expected = before
            expected[5] = (before[5] & 0x1F) | UInt8(choice.value << 5)
            XCTAssertEqual(ProtocolEncoder.encodeSettings(edited), expected)
        }

        var edited = try ProtocolDecoder.decodeSettings(before)
        edited.localSpeaker = try XCTUnwrap(RadioPresentation.radioSpeakerChoices(current: 0).first { $0.label == "Off" }).value
        edited.disableBluetoothMic = false
        edited.btMicGain = try XCTUnwrap(RadioPresentation.micGainOptions.first { $0.label == "+3 dB" }).value
        var expected = before
        expected[4] = (before[4] & 0x07) | 0xA0
        expected[14] &= 0xF7
        let encoded = ProtocolEncoder.encodeSettings(edited)
        XCTAssertEqual(encoded, expected)
        XCTAssertEqual(try ProtocolDecoder.decodeSettings(encoded).voxDelay, 7)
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
            if high { XCTAssertEqual(original.transmitPower, .high) }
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

    func testBeaconLayoutAndLegacyMicETypeSurviveUnrelatedEdits() throws {
        var initial = BeaconSettings.empty()
        initial.micEType = 15
        initial.smartBeaconMaximumInterval = 0
        let json = try JSONEncoder().encode(initial)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        XCTAssertEqual(fields["smartBeaconMinimumInterval"] as? Int, 15)
        XCTAssertEqual(try JSONDecoder().decode(BeaconSettings.self, from: json).micEType, 15)

        var body = ProtocolEncoder.encodeBeaconSettings(initial)
        body[51] = 0x5A
        for count in [46, 50, 52] {
            let raw = Data(body.prefix(count))
            let previous = try ProtocolDecoder.decodeBeaconSettings(raw)
            var draft = previous
            draft.beaconMessage = "Edited"
            let updated = ProtocolEncoder.encodeBeaconSettings(draft.preservingWireFormat(of: previous))
            XCTAssertEqual(updated.count, count)
            XCTAssertEqual(try ProtocolDecoder.decodeBeaconSettings(updated).micEType, count == 52 ? 15 : nil)
            XCTAssertEqual(updated.suffix(max(0, count - 50)), raw.suffix(max(0, count - 50)))
        }

        let short = try ProtocolDecoder.decodeBeaconSettings(Data(body.prefix(50)))
        let long = try ProtocolDecoder.decodeBeaconSettings(body)
        var shortDraft = short
        shortDraft.beaconMessage = "Edited"
        let upgraded = ProtocolEncoder.encodeBeaconSettings(shortDraft.preservingWireFormat(of: long))
        XCTAssertEqual(upgraded.count, 52)
        XCTAssertEqual(upgraded.suffix(2), body.suffix(2))
        XCTAssertEqual(try ProtocolDecoder.decodeBeaconSettings(upgraded).beaconMessage, "Edited")

        var draft = long
        draft.beaconMessage = "Edited"
        let downgraded = draft.preservingWireFormat(of: short)
        XCTAssertNil(downgraded.micEType)
        XCTAssertNil(downgraded.smartBeaconMaximumInterval)
        XCTAssertEqual(ProtocolEncoder.encodeBeaconSettings(downgraded).count, 50)

        body[50] = 0x77
        let latest = try ProtocolDecoder.decodeBeaconSettings(body)
        let merged = draft.preservingWireFormat(of: latest)
        XCTAssertEqual(merged.micEType, 7)
        XCTAssertEqual(merged.smartBeaconMaximumInterval, 14)
        XCTAssertEqual(ProtocolEncoder.encodeBeaconSettings(merged).suffix(2), body.suffix(2))
    }
}
