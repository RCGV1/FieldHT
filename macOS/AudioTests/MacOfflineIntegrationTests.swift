#if DEBUG
import Foundation
import XCTest
import FieldHTProtocol
import FieldHTMacCore
@testable import FieldHTMac

@MainActor
final class MacOfflineIntegrationTests: XCTestCase {
    func testNoiseReductionVisibilityAndSettingsPreservationAcrossReconnect() async throws {
        let peer = MacOfflineRadio()
        peer.setStoredNoiseReduction(true)
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        defer { session.disconnect() }
        try await connect(session)
        XCTAssertFalse(session.showsNoiseReduction)
        XCTAssertEqual(session.settings?.noiseSuppressionEnabled, true)

        await session.updateSettings {
            $0.micGain = 4
            $0.noiseSuppressionEnabled = false
        }
        XCTAssertEqual(session.settings?.micGain, 4)
        XCTAssertEqual(session.settings?.noiseSuppressionEnabled, true)

        session.disconnect()
        XCTAssertFalse(session.showsNoiseReduction)
        peer.supportsNoiseReduction = true
        try await connect(session)
        XCTAssertTrue(session.showsNoiseReduction)
        XCTAssertEqual(session.settings?.noiseSuppressionEnabled, true)
        await session.updateSettings { $0.noiseSuppressionEnabled = false }
        XCTAssertEqual(session.settings?.noiseSuppressionEnabled, false)
    }

    func testV147DisplayChoicesWriteAndReadBackWithoutChangingKISSFlags() async throws {
        let session = MacRadioSession(link: MacOfflineRadio(), offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }

        await session.updateSettings {
            $0.kissEnabled = true
            $0.kissUploadTxMessage = true
        }
        let never = try XCTUnwrap(RadioPresentation.screenTimeoutOptions.first { $0.label == "Never" })
        let halfHourWest = try XCTUnwrap(RadioPresentation.timeZoneOptions.first { $0.label == "UTC−0:30" })
        await session.updateSettings { $0.screenTimeout = never.value }
        await session.updateSettings { $0.timeOffset = halfHourWest.value }

        XCTAssertEqual(session.settings?.screenTimeout, 31)
        XCTAssertEqual(session.settings?.timeOffset, 23)
        XCTAssertEqual(session.settings?.kissEnabled, true)
        XCTAssertEqual(session.settings?.kissUploadTxMessage, true)
    }

    func testV147PowerAndAudioChoicesRoundTripIndependently() async throws {
        let session = MacRadioSession(link: MacOfflineRadio(), offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }

        let twoHours = try XCTUnwrap(RadioPresentation.autoPowerOffOptions.first { $0.label == "2 hours" })
        let speakerOff = try XCTUnwrap(RadioPresentation.radioSpeakerChoices(current: 0).first { $0.label == "Off" })
        let bluetoothGain = try XCTUnwrap(RadioPresentation.micGainOptions.first { $0.label == "+6 dB" })
        await session.updateSettings {
            $0.micGain = 3
            $0.disableBluetoothMic = true
        }
        await session.updateSettings { $0.autoPowerOff = twoHours.value }
        await session.updateSettings { $0.localSpeaker = speakerOff.value }
        await session.updateSettings { $0.btMicGain = bluetoothGain.value }

        XCTAssertEqual(session.settings?.autoPowerOff, 4)
        XCTAssertEqual(session.settings?.localSpeaker, 2)
        XCTAssertEqual(session.settings?.micGain, 3)
        XCTAssertEqual(session.settings?.btMicGain, 5)
        XCTAssertEqual(session.settings?.disableBluetoothMic, true)
    }

    func testStartupTextPastedLineEndingsPreserveSpacingAndBlankLines() async throws {
        let session = MacRadioSession(link: MacOfflineRadio(), offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }
        let original = try await session.readStartupText()
        let pasted = "  AB  \r\n\r\nCD\rEF\n GH \n"
        let saved = try await session.saveStartupText(pasted, replacing: original)
        let reloaded = try await session.readStartupText()
        XCTAssertEqual(reloaded, saved)
        XCTAssertEqual(Array(saved.text.utf8), Array("  AB  \n\nCD\nEF\n GH \n".utf8))
        XCTAssertEqual(saved.color, original.color)
    }

    func testStartupTextCountsNormalizedBytesAndRejectsSeventhLineBeforeWrite() async throws {
        let session = MacRadioSession(link: MacOfflineRadio(), offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }
        let original = try await session.readStartupText()
        let prefix = String(repeating: "A", count: 244)
        let saved = try await session.saveStartupText(prefix + "\r\n1\r\n2\r\n3", replacing: original)
        XCTAssertEqual(saved.text.utf8.count, 250)
        do {
            _ = try await session.saveStartupText("a\rb\rc\rd\re\rf\rg", replacing: saved)
            XCTFail("A seventh line must not be written")
        } catch StartupText.Failure.tooManyLines {}
        let reloaded = try await session.readStartupText()
        XCTAssertEqual(reloaded, saved)
    }

    func testStartupTextColorOnlyChangesVerifyAndPreserveHeader() async throws {
        let peer = MacOfflineRadio()
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }
        let original = try await session.readStartupText()
        let cyan = StartupTextColor.encode(rgb: 0x33CCFF, preserving: original.color)
        XCTAssertEqual(cyan, 0x1233CCFF)
        XCTAssertEqual(StartupTextColor.rgb(cyan), 0x33CCFF)

        peer.ignoreNextStartupWrite = true
        let unchanged = try await session.saveStartupText(original.text, color: original.color, replacing: original)
        XCTAssertEqual(unchanged, original)
        do {
            _ = try await session.saveStartupText(original.text, color: cyan, replacing: original)
            XCTFail("A color-only save must check the returned header")
        } catch StartupText.Failure.unconfirmed {}

        let saved = try await session.saveStartupText(original.text, color: cyan, replacing: original)
        XCTAssertEqual(saved.text, original.text)
        XCTAssertEqual(saved.color, 0x1233CCFF)
        do {
            _ = try await session.saveStartupText("Stale", replacing: original)
            XCTFail("A color-only change must invalidate stale editors")
        } catch StartupText.Failure.changed {}

        let reset = StartupTextColor.defaultWord(preserving: saved.color)
        XCTAssertEqual(reset, 0x12000000)
        XCTAssertNil(StartupTextColor.rgb(reset))
        let result = try await session.saveStartupText("FIELD TEST", color: reset, replacing: saved)
        XCTAssertEqual(result.text, "FIELD TEST")
        XCTAssertEqual(result.color, reset)
    }

    func testStartupTextPreservesColorAndVerifiesReadback() async throws {
        let peer = MacOfflineRadio()
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }
        let initial = try await session.readStartupText()
        XCTAssertEqual(initial.text, "K06CNT")
        XCTAssertEqual(initial.color, 0x12345678)

        peer.ignoreNextStartupWrite = true
        do {
            _ = try await session.saveStartupText("Field", replacing: initial)
            XCTFail("A write acknowledgement alone must not count as success")
        } catch StartupText.Failure.unconfirmed {}

        let verified = try await session.saveStartupText("Field", replacing: initial)
        XCTAssertEqual(verified.text, "Field")
        XCTAssertEqual(verified.color, initial.color)
        do {
            _ = try await session.saveStartupText("Old editor", replacing: initial)
            XCTFail("An outdated editor must not overwrite the current message")
        } catch StartupText.Failure.changed {}

        session.disconnect()
        try await connect(session)
        let reloaded = try await session.readStartupText()
        XCTAssertEqual(reloaded, verified)
        let cleared = try await session.saveStartupText("", replacing: reloaded)
        XCTAssertTrue(cleared.text.isEmpty)
        XCTAssertEqual(cleared.color, initial.color)
    }

    func testStartupTextCanBeSetWhenRadioHasNoRecord() async throws {
        let peer = MacOfflineRadio(startupRecord: Data())
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }

        let initial = try await session.readStartupText()
        XCTAssertTrue(initial.text.isEmpty)
        XCTAssertEqual(initial.color, 0)

        let saved = try await session.saveStartupText("Field", replacing: initial)
        XCTAssertEqual(saved.text, "Field")
        XCTAssertEqual(saved.color, 0)
    }

    func testPTTReleasePickerEditsVerifyOnReadback() async throws {
        let peer = MacOfflineRadio()
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }

        var draft = try await session.readBeaconSettings()
        draft.setPTTReleaseMode(.rogerBeep)
        let beep = try await session.saveBeaconSettings(draft)
        XCTAssertEqual(beep.pttReleaseMode, .rogerBeep)
        draft = beep
        draft.setPTTReleaseMode(.gps)
        peer.ignoreNextBeaconWrite = true
        do {
            _ = try await session.saveBeaconSettings(draft)
            XCTFail("Roger Beep must be cleared on readback")
        } catch BeaconSaveError.unconfirmed(let fields) {
            XCTAssertEqual(fields, ["PTT Release"])
        }
        let gps = try await session.saveBeaconSettings(draft)
        XCTAssertEqual(gps.pttReleaseMode, .gps)
    }

    func testBeaconSaveUsesTheConnectedRadiosPayloadLength() async throws {
        for count in [46, 50, 52] {
            let peer = MacOfflineRadio(beaconBodyLength: count)
            let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
            try await connect(session)
            defer { session.disconnect() }
            var draft = try await session.readBeaconSettings()
            draft.beaconMessage = "Revised"
            let confirmed = try await session.saveBeaconSettings(draft)
            XCTAssertEqual(ProtocolEncoder.encodeBeaconSettings(confirmed).count, count)
            XCTAssertEqual(confirmed.micEType, count == 52 ? 0 : nil)
            XCTAssertEqual(confirmed.beaconMessage, "Revised")
        }
    }

    func testAPRSIdentityRequiresActualReadbackAndSurvivesReconnect() async throws {
        let peer = MacOfflineRadio()
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        XCTAssertFalse(session.canTransmit)

        var draft = try await session.readBeaconSettings()
        draft.packetFormat = .aprs
        draft.aprsCallsign = " n0call-7 "
        draft.aprsSymbol = "/b"
        draft.locationShareInterval = 60
        draft.beaconMessage = "Café"

        peer.ignoreNextBeaconWrite = true
        do {
            _ = try await session.saveBeaconSettings(draft)
            XCTFail("An acknowledgment alone must not count as a successful save")
        } catch BeaconSaveError.unconfirmed(let fields) {
            XCTAssertTrue(fields.contains("Packet Format"))
        }

        var invalid = draft
        invalid.aprsCallsign = "TOOLONG"
        do {
            _ = try await session.saveBeaconSettings(invalid)
            XCTFail("An invalid callsign must be rejected")
        } catch BeaconSaveError.invalid {}

        let saved = try await session.saveBeaconSettings(draft)
        XCTAssertEqual(saved.aprsCallsign, "N0CALL")
        XCTAssertEqual(saved.aprsSSID, 7)
        XCTAssertEqual(saved.aprsSymbol, "/b")
        XCTAssertEqual(saved.locationShareInterval, 60)
        XCTAssertEqual(saved.beaconMessage, "Café")

        XCTAssertEqual(session.settings?.kissEnabled, false)
        await session.updateSettings { $0.kissEnabled = true }
        XCTAssertEqual(session.settings?.kissEnabled, true)

        draft.aprsSymbol = "A#"
        peer.ignoreNextBeaconWrite = true
        do {
            _ = try await session.saveBeaconSettings(draft)
            XCTFail("An unchanged icon on the radio must be reported")
        } catch BeaconSaveError.unconfirmed(let fields) {
            XCTAssertEqual(fields, ["Icon"])
        }

        session.disconnect()
        try await connect(session)
        let reopened = try await session.readBeaconSettings()
        XCTAssertEqual(reopened.aprsCallsign, "N0CALL")
        XCTAssertEqual(reopened.aprsSSID, 7)
        XCTAssertEqual(reopened.aprsSymbol, "/b")
        XCTAssertEqual(reopened.beaconMessage, "Café")
        XCTAssertEqual(session.settings?.kissEnabled, true)
        session.disconnect()
    }

    func testMalformedReceivedFragmentLeavesTheSessionUsable() async throws {
        let peer = MacOfflineRadio()
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }

        // Final fragment, with a channel identifier flag but no channel byte.
        try peer.deliverReceivedFragment(Data([0xC0]))
        XCTAssertTrue(session.packets.isEmpty)
        XCTAssertTrue(session.log.contains { $0.message.contains("Could not decode radio event") })

        let packet = try DigitalPacket.build(
            source: "N0CALL-7", destination: "APRS", path: "", information: ">Offline receive"
        )
        for fragment in TncDataFragment.fragments(for: packet, channelID: 1) {
            try peer.deliverReceivedFragment(ProtocolEncoder.encodeTncDataFragment(fragment))
        }
        XCTAssertEqual(session.packets.first?.bytes, packet)
        XCTAssertEqual(session.packets.first?.description, "N0CALL-7>APRS:>Offline receive")
    }

    func testFragmentsFromAnotherChannelOrDisconnectedLinkDoNotCreateAPacket() async throws {
        let peer = MacOfflineRadio()
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }

        let packet = try DigitalPacket.build(
            source: "N0CALL", destination: "APRS", path: "",
            information: ">" + String(repeating: "Offline ", count: 8)
        )
        let fragments = TncDataFragment.fragments(for: packet, channelID: 1)
        let first = try XCTUnwrap(fragments.first)
        let final = try XCTUnwrap(fragments.last)
        XCTAssertEqual(fragments.count, 2)
        let wrongChannel = TncDataFragment(isFinalFragment: true, fragmentID: final.fragmentID,
                                           data: final.data, channelID: 2)
        try peer.deliverReceivedFragment(ProtocolEncoder.encodeTncDataFragment(first))
        try peer.deliverReceivedFragment(ProtocolEncoder.encodeTncDataFragment(wrongChannel))
        XCTAssertTrue(session.packets.isEmpty)

        try peer.deliverReceivedFragment(ProtocolEncoder.encodeTncDataFragment(first))
        peer.disconnect()
        try peer.deliverReceivedFragment(ProtocolEncoder.encodeTncDataFragment(first))
        try await waitForReady(session)
        try peer.deliverReceivedFragment(ProtocolEncoder.encodeTncDataFragment(final))
        XCTAssertTrue(session.packets.isEmpty)

        let untagged = TncDataFragment(isFinalFragment: true, fragmentID: final.fragmentID, data: final.data)
        try peer.deliverReceivedFragment(ProtocolEncoder.encodeTncDataFragment(first))
        try peer.deliverReceivedFragment(ProtocolEncoder.encodeTncDataFragment(untagged))
        XCTAssertEqual(session.packets.map(\.bytes), [packet])
    }

    func testLinkLossBeforeBeaconReadbackDoesNotReportSuccess() async throws {
        let peer = MacOfflineRadio()
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }

        var draft = try await session.readBeaconSettings()
        draft.packetFormat = .aprs
        draft.aprsCallsign = "N0CALL-7"
        draft.aprsSymbol = "/b"
        peer.disconnectBeforeBeaconReadback = true
        do {
            _ = try await session.saveBeaconSettings(draft)
            XCTFail("The save must remain unconfirmed when its readback loses the link.")
        } catch MacRadioError.notConnected {}
        XCTAssertFalse(session.connected)
        XCTAssertFalse(session.performingCommand)

        try await waitForReady(session)
        let actual = try await session.readBeaconSettings()
        XCTAssertEqual(actual.aprsCallsign, "N0CALL")
        XCTAssertEqual(actual.aprsSSID, 7)
        XCTAssertEqual(actual.aprsSymbol, "/b")
    }

    func testAutomaticReconnectReplacesChannelsFromTheOldMemoryGroup() async throws {
        let peer = MacOfflineRadio()
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }

        let rows = try MacChannelImport.parse("40,146.55,,Old memory", slotCount: 64)
        let plan = try await session.prepareBulkChannels(rows)
        try await session.programBulkChannels(plan, startingAt: 0, shouldStop: { false }) {}
        XCTAssertTrue(session.memoryChannels.contains { $0.channelID == 39 })

        peer.disconnect()
        peer.changeRegionOnRadio(1)
        XCTAssertTrue(session.memoryChannels.isEmpty)
        try await waitForReady(session)
        XCTAssertEqual(session.activeRegion, 1)
        XCTAssertFalse(session.memoryChannels.contains { $0.channelID == 39 })
    }

    func testReconnectReopensReceiveAudioWithoutRearmingTransmission() async throws {
        let peer = MacOfflineRadio(supportsAudio: true)
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }

        await session.audio.enable()
        XCTAssertTrue(session.audio.enabled)
        XCTAssertEqual(peer.audioOpenCount, 1)
        session.transmitArmed = true
        XCTAssertFalse(session.canTransmit)

        peer.remainingRejectedDeviceInfoReads = 1
        peer.disconnect()
        XCTAssertFalse(session.audio.enabled)
        XCTAssertFalse(session.transmitArmed)
        try await waitForReady(session, includingAudio: true)
        XCTAssertEqual(peer.connectionAttempts.count, 3)
        XCTAssertEqual(peer.audioOpenCount, 2)
        XCTAssertTrue(session.audio.enabled)
        XCTAssertFalse(session.transmitArmed)
        XCTAssertFalse(session.audio.transmitting)
    }

    func testASecondDisconnectDuringAudioReopenKeepsTheLatestOutput() async throws {
        let peer = MacOfflineRadio(supportsAudio: true)
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        let routing = try XCTUnwrap(session.audio.outputRouting)
        let previousUID = routing.selectedUID
        defer {
            peer.releaseHeldAudioOpen()
            routing.select(previousUID)
            session.disconnect()
        }
        await session.audio.enable()
        XCTAssertTrue(session.audio.enabled)

        peer.holdNextAudioOpen = true
        peer.disconnect()
        let deadline = ContinuousClock.now + .seconds(4)
        while !peer.hasHeldAudioOpen, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(peer.hasHeldAudioOpen)
        let switchedUID = "fixture-reconnect-output"
        routing.select(switchedUID)
        let switchedOutput = MacAudioOutputRouting.Device(id: switchedUID, objectID: 91, name: "Fixture output")
        routing.updateDevices([switchedOutput], defaultOutputID: nil)
        peer.disconnect()
        peer.releaseHeldAudioOpen()
        try await waitForReady(session, includingAudio: true)

        XCTAssertEqual(peer.connectionAttempts.count, 3)
        XCTAssertEqual(peer.audioOpenCount, 3)
        XCTAssertEqual(routing.current, switchedOutput)
        XCTAssertFalse(session.transmitArmed)
    }

    func testDisablingAudioDuringControlRetryKeepsPlaybackOff() async throws {
        let peer = MacOfflineRadio(supportsAudio: true)
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }
        await session.audio.enable()
        XCTAssertTrue(session.audio.enabled)
        peer.disconnect()
        session.audio.disable()
        try await waitForReady(session)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(session.audio.enabled)
        XCTAssertEqual(peer.audioOpenCount, 1)
    }

    func testRadioDrivenMemoryGroupChangeReloadsIdenticalSlotsFromNewGroup() async throws {
        let peer = MacOfflineRadio()
        let highSlot = Channel(channelID: 29, txMod: .fm, txFreq: 146.550, rxMod: .fm, rxFreq: 146.550,
                               txSubAudio: nil, rxSubAudio: nil, scan: false, txAtMaxPower: false,
                               talkAround: false, bandwidth: .narrow, preDeEmphBypass: false, sign: false,
                               txAtMedPower: false, txDisable: true, fixedFreq: false, fixedBandwidth: false,
                               fixedTxPower: false, mute: false, name: "Group One")
        peer.setMemoryFixture(highSlot, region: 0)
        var nextGroupSlot = highSlot
        nextGroupSlot.channelID = 4
        nextGroupSlot.name = "Group Two"
        peer.setMemoryFixture(nextGroupSlot, region: 1)
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }
        XCTAssertTrue(session.memoryChannels.contains { $0.channelID == 29 })

        let nameDeadline = ContinuousClock.now + .seconds(1)
        while session.regionNames.last != "Fixture 2", ContinuousClock.now < nameDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let initialNameReads = peer.regionNameReads
        XCTAssertEqual(initialNameReads, 2)

        let changeStarted = ContinuousClock.now
        peer.groupChangeBeforeNextChannelReply = (region: 1, selectedSlot: 4)
        session.refreshChannels()
        try await waitForReady(session)
        XCTAssertEqual(session.activeRegion, 1)
        XCTAssertFalse(session.memoryChannels.contains { $0.channelID == 29 })
        XCTAssertFalse(session.memoryChannels.contains { $0.name == "Local Test" })
        XCTAssertEqual(session.channel(for: .a)?.name, "Group Two")
        XCTAssertEqual(session.settings?.channelA, 4)
        XCTAssertEqual(peer.regionNameReads, initialNameReads)
        print("Mac command fixture: switched and synced a 30-slot group in \(ContinuousClock.now - changeStarted), with no repeated group-name reads.")
        XCTAssertEqual(session.regionNames, ["Fixture 1", "Fixture 2"])
    }

    func testCancellingPendingReconnectKeepsTheControlLinkClosed() async throws {
        let peer = MacOfflineRadio()
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }

        peer.disconnect()
        let deadline = ContinuousClock.now + .seconds(2)
        while !session.connectionMessage.hasPrefix("Reconnecting"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(session.connectionMessage.hasPrefix("Reconnecting"))
        session.disconnect()
        peer.onDisconnect?(MacRadioError.notConnected)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(peer.connectionAttempts.count, 1)
        XCTAssertFalse(peer.isConnected)
        XCTAssertFalse(session.connected)
        XCTAssertFalse(session.connecting)
        XCTAssertEqual(session.connectionMessage, "Not connected")
    }

    func testExhaustedReconnectClosesAConnectedTransportThatFailedHydration() async throws {
        let peer = MacOfflineRadio()
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }

        peer.remainingRejectedDeviceInfoReads = 3
        peer.disconnect()
        let deadline = ContinuousClock.now + .seconds(7)
        while !session.connectionMessage.hasPrefix("Reconnect paused"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(session.connectionMessage.hasPrefix("Reconnect paused"))
        XCTAssertEqual(peer.connectionAttempts.count, 4)
        XCTAssertFalse(peer.isConnected)
        XCTAssertFalse(session.connected)
        XCTAssertFalse(session.connecting)
    }

    func testBulkProgrammingVerifiesAndResumesAfterPartialFailure() async throws {
        let peer = MacOfflineRadio()
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        let input = """
        slot,rx,tx,name
        1,,,
        2,,,
        3,146.550,,"Café, FM"
        4,146.575,,123456789é
        """
        let rows = try MacChannelImport.parse(input, slotCount: 64)
        let plan = try await session.prepareBulkChannels(rows)
        XCTAssertEqual(plan.channels.map(\.name), ["Local Test", "CH 2", "Café, FM", "123456789"])
        XCTAssertTrue(plan.channels[3].txDisable)
        peer.rejectedSlot = 2
        var verified = 0
        do {
            try await session.programBulkChannels(plan, startingAt: 0, shouldStop: { false }) { verified += 1 }
            XCTFail("A rejected slot must pause the batch")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Slot 3")) }
        XCTAssertEqual(verified, 2)

        peer.rejectedSlot = nil
        try await session.programBulkChannels(plan, startingAt: verified, shouldStop: { verified == 3 }) {
            verified += 1
        }
        XCTAssertEqual(verified, 3)
        session.disconnect()
        try await connect(session)
        try await session.programBulkChannels(plan, startingAt: verified, shouldStop: { false }) { verified += 1 }
        XCTAssertEqual(verified, 4)
        XCTAssertEqual(session.channels.first { $0.channelID == 3 }?.name, "123456789")
        session.disconnect()
    }

    func testBulkRenamePreservesBothPowerFlagsDisplayedAsHigh() async throws {
        let peer = MacOfflineRadio()
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        defer { session.disconnect() }

        var channel = try XCTUnwrap(session.channels.first { $0.channelID == 0 })
        channel.txAtMaxPower = true
        channel.txAtMedPower = true
        peer.setMemoryFixture(channel, region: 0)
        let rows = try MacChannelImport.parse("slot,rx,tx,name\n1,,,Renamed", slotCount: 64)
        let plan = try await session.prepareBulkChannels(rows)
        XCTAssertEqual(plan.channels.first?.transmitPower, .high)
        try await session.programBulkChannels(plan, startingAt: 0, shouldStop: { false }, verified: {})
        let saved = try XCTUnwrap(session.channels.first { $0.channelID == 0 })
        XCTAssertEqual(saved.name, "Renamed")
        XCTAssertEqual(saved.transmitPower, .high)
        XCTAssertTrue(saved.txAtMaxPower)
        XCTAssertTrue(saved.txAtMedPower)
    }

    func testBulkBatchTiming() async throws {
        let session = MacRadioSession(link: MacOfflineRadio(), offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        for count in [16, 64] {
            let text = (1...count).map { "\($0),146.550,,Memory \($0)" }.joined(separator: "\n")
            let rows = try MacChannelImport.parse(text, slotCount: 64)
            let prepareStart = ContinuousClock.now
            let plan = try await session.prepareBulkChannels(rows)
            let writeStart = ContinuousClock.now
            var verified = 0
            var ticks = 0
            let heartbeat = Task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
                    ticks += 1
                }
            }
            try await session.programBulkChannels(plan, startingAt: 0, shouldStop: { false }) { verified += 1 }
            heartbeat.cancel()
            XCTAssertEqual(verified, count)
            XCTAssertGreaterThan(ticks, 0)
            print("Mac fixture \(count) slots. Preview \(writeStart - prepareStart), program and readback \(ContinuousClock.now - writeStart), main actor ticks \(ticks).")
        }
        session.disconnect()
    }

    func testOutputSelectionPersistsAndFallsBackWithoutChangingSystemDefault() throws {
        let suite = "FieldHT.OutputTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let routing = MacAudioOutputRouting(defaults: defaults)
        guard let defaultOutput = routing.current, let chosen = routing.devices.first else {
            throw XCTSkip("No Core Audio playback device is available.")
        }
        routing.select(chosen.id)
        XCTAssertEqual(routing.current, chosen)
        XCTAssertEqual(MacAudioOutputRouting(defaults: defaults).current, chosen)
        routing.select("unavailable-test-output")
        XCTAssertEqual(routing.current, defaultOutput)
        XCTAssertEqual(routing.selectedUID, "unavailable-test-output")
        let restored = MacAudioOutputRouting(defaults: defaults)
        XCTAssertEqual(restored.current, defaultOutput)
        XCTAssertEqual(restored.selectedUID, "unavailable-test-output")
        routing.select(nil)
        XCTAssertEqual(routing.current, defaultOutput)
    }

    func testPreferredOutputReturnsAfterLossWithANewDeviceID() {
        let suite = "FieldHT.RouteReturnTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let routing = MacAudioOutputRouting(defaults: defaults)
        let preferred = MacAudioOutputRouting.Device(id: "fixture-headphones", objectID: 91, name: "Headphones")
        let builtIn = MacAudioOutputRouting.Device(id: "fixture-speakers", objectID: 92, name: "Speakers")
        let replacement = MacAudioOutputRouting.Device(id: preferred.id, objectID: 93, name: preferred.name)
        routing.select(preferred.id)

        var changes: [UInt32?] = []
        routing.onChange = { changes.append($0) }
        routing.updateDevices([preferred, builtIn], defaultOutputID: builtIn.objectID)
        routing.updateDevices([builtIn], defaultOutputID: builtIn.objectID)
        XCTAssertEqual(routing.current, builtIn)
        XCTAssertEqual(routing.selectedUID, preferred.id)
        routing.updateDevices([], defaultOutputID: nil)
        XCTAssertNil(routing.current)
        routing.updateDevices([builtIn], defaultOutputID: builtIn.objectID)
        routing.updateDevices([replacement, builtIn], defaultOutputID: builtIn.objectID)
        routing.updateDevices([replacement, builtIn], defaultOutputID: builtIn.objectID)
        XCTAssertEqual(routing.current, replacement)
        XCTAssertEqual(changes, [91, 92, nil, 92, 93])
    }

    private func connect(_ session: MacRadioSession) async throws {
        session.connect(to: MacOfflineRadio.peer)
        try await waitForReady(session)
    }

    private func waitForReady(_ session: MacRadioSession, includingAudio: Bool = false) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if session.connected, !session.loadingChannels, !includingAudio || session.audio.enabled { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw MacRadioError.timedOut
    }
}
#endif
