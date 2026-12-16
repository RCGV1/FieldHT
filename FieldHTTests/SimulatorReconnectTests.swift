#if DEBUG && targetEnvironment(simulator)
import Combine
import CoreBluetooth
import Foundation
import XCTest
@testable import FieldHT

@MainActor
private final class RadioLinkFixture: BLEConnection {
    override var isConnected: Bool { ready }
    private var ready = false
    private(set) var attempts: [ContinuousClock.Instant] = []
    var nextError: BLEError?
    private(set) var regionWrites: [UInt8] = []
    var mismatchedChannelID: Int?
    var channelRecords = [Int: Channel]()
    var otherBankChannelRecords: [Int: [Int: Channel]] = [:]
    var ignoreNextRegionChannelWrite = false
    private(set) var regionChannelWrites: [Data] = []
    var failedChannelSlots: Set<Int> = []
    var memorySlotCount: UInt8 = 2
    var supportsNoiseReduction = false
    func selectMemorySlot(_ slot: UInt8) {
        status[1] = (status[1] & 0x0f) | ((slot & 0x0f) << 4)
        status[3] = (status[3] & 0xc3) | ((slot >> 4) << 2)
    }
    var holdFirstChannelReply = false
    var holdFirstGroupNameReply = false
    private(set) var heldChannelReply: Data?
    private(set) var heldGroupNameReply: Data?
    private(set) var channelReads: [Int] = []
    var nextFrequencyModeRejection: ReplyStatus?
    var dropNextFrequencyModeAcknowledgment = false
    var recordedFrequencyModeReplies: [Data] = []
    private(set) var frequencyModeBodies: [Data] = []
    private(set) var satelliteInfoBodies: [Data] = []
    private(set) var transmittingStatusReads = 0
    private var frequencyMode: FrequencyMode = .off
    private var previousFrequencyMode: FrequencyMode?
    private var frequencyModeBody: Data?
    private(set) var frequencyModeWrites: [FrequencyMode] = []

    private(set) var regionNames = ["Group One", "Group Two"]
    private var startup = Data()
    private(set) var startupWriteCount = 0
    private var settingsBody = ProtocolEncoder.encodeSettings(.empty())
    private var beaconBody = ProtocolEncoder.encodeBeaconSettings(.empty())
    var ignoreNextBeaconWrite = false
    private var status = Data([0x81, 0, 0x60, 0])

    override func connect() async throws {
        attempts.append(.now)
        try Task.checkCancellation()
        if let nextError { throw nextError }
        ready = true
    }

    override func disconnect() async {
        ready = false
    }

    func interrupt(error: Error = BLEError.notConnected) {
        ready = false
        delegate?.connectionDidDisconnect(self, error: error)
        radioManager?.handleTransportDidDisconnect(error: error)
    }

    func publishHeadsetAudio(_ connected: Bool) {
        status[1] = connected ? 0x04 : 0
        guard ready else { return }
        let event = ProtocolEncoder.encodeMessage(
            commandGroup: .basic, command: BasicCommand.eventNotification.rawValue,
            body: Data([EventType.htStatusChanged.rawValue]) + status
        )
        delegate?.connection(self, didReceiveData: event)
    }

    func setRadioTransmitting(_ enabled: Bool) {
        if enabled { status[0] |= 0x40 } else { status[0] &= ~0x40 }
    }

    func setStoredNoiseReduction(_ value: Bool) throws {
        var settings = try ProtocolDecoder.decodeSettings(settingsBody)
        settings.noiseSuppressionEnabled = value
        settingsBody = ProtocolEncoder.encodeSettings(settings)
    }

    override func send(_ data: Data) throws {
        guard ready else { throw BLEError.notConnected }
        let request = try ProtocolDecoder.decodeMessage(data)
        guard let command = BasicCommand(rawValue: request.command) else { return }
        let response: Data
        switch command {
        case .getDevInfo: response = Data([0, 1, 0, 1, 1, 0, 147, 0xc0, 0x20, memorySlotCount,
                                           supportsNoiseReduction ? 8 : 0])
        case .readSettings: response = Data([0]) + settingsBody
        case .writeSettings:
            guard request.body.count == settingsBody.count else { throw ProtocolError.invalidReply }
            settingsBody = request.body
            response = Data([0])
        case .getHTStatus:
            if status[0] & 0x40 != 0 { transmittingStatusReads += 1 }
            response = Data([0]) + status
        case .readRFCh:
            let slot = Int(request.body.first ?? 0)
            channelReads.append(slot)
            if failedChannelSlots.contains(slot) {
                response = Data([ReplyStatus.invalidParameter.rawValue])
                break
            }
            let region = Int(status[3] >> 6)
            let bank = region == 0 ? channelRecords : otherBankChannelRecords[region, default: [:]]
            let channel = mismatchedChannelID.map { Channel.empty(channelID: $0) }
                ?? bank[slot] ?? .empty(channelID: slot)
            response = Data([0]) + ProtocolEncoder.encodeChannel(channel)
        case .writeRFCh:
            let channel = try ProtocolDecoder.decodeChannel(request.body)
            channelRecords[channel.channelID] = channel
            response = Data([0, UInt8(channel.channelID)])
        case .writeRegionCh:
            guard request.body.count == 26, let region = request.body.first else {
                response = Data([ReplyStatus.invalidParameter.rawValue])
                break
            }
            regionChannelWrites.append(request.body)
            let channel = try ProtocolDecoder.decodeChannel(Data(request.body.dropFirst()))
            if ignoreNextRegionChannelWrite {
                ignoreNextRegionChannelWrite = false
            } else if region == 0 {
                channelRecords[channel.channelID] = channel
            } else {
                otherBankChannelRecords[Int(region), default: [:]][channel.channelID] = channel
            }
            response = Data([0, UInt8(channel.channelID)])
        case .setRegion:
            guard let target = request.body.first else { return }
            regionWrites.append(target)
            if target < 2 {
                status[3] = target << 6
                response = Data([0])
            } else { response = Data([5]) }
        case .readRegionName:
            guard let index = request.body.first, regionNames.indices.contains(Int(index)) else { return }
            response = Data([0, index]) + ProtocolEncoder.encodeWriteRegionNameNameOnly(regionNames[Int(index)])
        case .writeRegionName:
            let target = request.body.count == 10 ? Int(status[3] >> 6) : Int(request.body.first ?? 0)
            guard regionNames.indices.contains(target), [10, 11].contains(request.body.count) else { return }
            let nameBytes = request.body.suffix(10)
            regionNames[target] = try ProtocolDecoder.decodeRegionName(Data(nameBytes))
            response = Data([0])
        case .freqModeSetPar:
            guard let mode = try ProtocolDecoder.decodeFrequencyModeStatus(request.body).mode else { return }
            frequencyModeWrites.append(mode)
            frequencyModeBodies.append(request.body)
            if let rejection = nextFrequencyModeRejection {
                nextFrequencyModeRejection = nil
                response = Data([rejection.rawValue])
                break
            }
            previousFrequencyMode = frequencyMode
            frequencyMode = mode
            frequencyModeBody = Data(request.body.prefix(14))
            if dropNextFrequencyModeAcknowledgment {
                dropNextFrequencyModeAcknowledgment = false
                return
            }
            response = Data([0])
        case .satModeSetInfo:
            satelliteInfoBodies.append(request.body)
            response = Data([0])
        case .freqModeGetStatus:
            if !recordedFrequencyModeReplies.isEmpty {
                response = recordedFrequencyModeReplies.removeFirst()
                break
            }
            let mode = previousFrequencyMode ?? frequencyMode
            previousFrequencyMode = nil
            var body = frequencyModeBody ?? ProtocolEncoder.encodeFreqModeSetPar(
                rxFreqHzX: 146_520_000, txFreqHzX: 146_520_000, mode: mode, includeExtendedParameters: false
            )
            body[12] = (body[12] & 0xf0) | UInt8(mode.rawValue)
            response = Data([0]) + body
        case .getMSG: response = Data([0]) + startup
        case .setMSG:
            startupWriteCount += 1
            startup = request.body.count.isMultiple(of: 2) ? request.body : request.body + Data([0])
            response = Data([0])
        case .readBSSSettings: response = Data([0]) + beaconBody
        case .writeBSSSettings:
            guard request.body.count == beaconBody.count else { throw ProtocolError.invalidReply }
            if ignoreNextBeaconWrite { ignoreNextBeaconWrite = false }
            else { beaconBody = request.body }
            response = Data([0])
        case .setTime: response = Data([0])
        case .registerNotification: return
        default: response = Data([1])
        }
        let reply = ProtocolEncoder.encodeMessage(commandGroup: .basic, command: request.command,
                                                  isReply: true, body: response)
        if command == .readRFCh, holdFirstChannelReply {
            holdFirstChannelReply = false
            heldChannelReply = reply
        } else if command == .readRegionName, holdFirstGroupNameReply {
            holdFirstGroupNameReply = false
            heldGroupNameReply = reply
        } else {
            delegate?.connection(self, didReceiveData: reply)
        }
    }

    func releaseHeldChannelReply() {
        if let reply = heldChannelReply { delegate?.connection(self, didReceiveData: reply) }
        heldChannelReply = nil
    }

    func releaseHeldGroupNameReply() {
        if let reply = heldGroupNameReply { delegate?.connection(self, didReceiveData: reply) }
        heldGroupNameReply = nil
    }
}

@MainActor
final class SimulatorReconnectTests: XCTestCase {
    func testNoiseReductionVisibilityAndStoredBitFollowTheConnectedRadio() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        let settings = SettingsViewModel()
        try link.setStoredNoiseReduction(true)
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        settings.setRadioController(radio)
        try await waitUntil { settings.settings != nil }
        XCTAssertFalse(settings.showsNoiseReduction)
        XCTAssertEqual(settings.settings?.noiseSuppressionEnabled, true)
        settings.updateNoiseSuppressionEnabled(false)
        XCTAssertEqual(settings.settings?.noiseSuppressionEnabled, true)
        var draft = try XCTUnwrap(settings.settings)
        draft.micGain = 2
        try await radio.setSettings(draft)
        let firstSave = try await radio.refreshSettings()
        XCTAssertEqual(firstSave.micGain, 2)
        XCTAssertTrue(firstSave.noiseSuppressionEnabled)

        // The radio changes the stored bit after the settings screen loaded.
        try link.setStoredNoiseReduction(false)
        draft.micGain = 3
        try await radio.setSettings(draft)
        let saved = try await radio.refreshSettings()
        XCTAssertEqual(saved.micGain, 3)
        XCTAssertFalse(saved.noiseSuppressionEnabled)

        link.supportsNoiseReduction = true
        link.interrupt()
        try await waitUntil { manager.isConnected && manager.radioController?.deviceInfo.supportsNoiseReduction == true }
        settings.setRadioController(manager.radioController)
        try await waitUntil { settings.settings?.noiseSuppressionEnabled == false }
        XCTAssertTrue(settings.showsNoiseReduction)
        settings.updateNoiseSuppressionEnabled(true)
        try await waitUntil { manager.radioController?.settings.noiseSuppressionEnabled == true }
        let confirmed = try await XCTUnwrap(manager.radioController).refreshSettings()
        XCTAssertTrue(confirmed.noiseSuppressionEnabled)
    }

    func testV147DisplayAndPTTReleaseRoundTripThroughTheCommandConnection() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)

        var settings = try await radio.refreshSettings()
        settings.screenTimeout = try XCTUnwrap(RadioPresentation.screenTimeoutOptions.first { $0.label == "Never" }).value
        settings.timeOffset = try XCTUnwrap(RadioPresentation.timeZoneOptions.first { $0.label == "UTC+5:30" }).value
        try await radio.setSettings(settings)
        let confirmedSettings = try await radio.refreshSettings()
        XCTAssertEqual(confirmedSettings.screenTimeout, 31)
        XCTAssertEqual(confirmedSettings.timeOffset, 35)

        var beacon = try await radio.getBeaconSettings()
        beacon.setPTTReleaseMode(.rogerBeep)
        let confirmedBeacon = try await radio.setBeaconSettings(beacon)
        XCTAssertEqual(confirmedBeacon.pttReleaseMode, .rogerBeep)
        XCTAssertEqual(ProtocolEncoder.encodeBeaconSettings(confirmedBeacon).count, 50)
        beacon = confirmedBeacon
        beacon.setPTTReleaseMode(.gps)
        link.ignoreNextBeaconWrite = true
        do {
            _ = try await radio.setBeaconSettings(beacon)
            XCTFail("An ACK alone must not confirm the new PTT Release mode")
        } catch BeaconSaveError.unconfirmed(let fields) {
            XCTAssertEqual(fields, ["PTT Release"])
        }
        let gps = try await radio.setBeaconSettings(beacon)
        XCTAssertEqual(gps.pttReleaseMode, .gps)
    }

    func testStartupTextRoundTripsFromMissingRecordThroughTheCommandConnection() async throws {
        let (manager, _, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        let initial = try await radio.readStartupText()
        XCTAssertTrue(initial.text.isEmpty)
        XCTAssertEqual(initial.color, 0)
        let saved = try await radio.saveStartupText("Field", replacing: initial)
        XCTAssertEqual(saved.text, "Field")
        XCTAssertEqual(saved.color, 0)
    }

    func testStartupColorRoundTripsWithoutRewritingUnchangedOrStaleDrafts() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)

        let empty = try await radio.readStartupText()
        let initialColor = StartupTextColor.encode(rgb: 0x33CCFF, preserving: 0x78000000)
        let named = try await radio.saveStartupText("FIELD TEST", color: initialColor, replacing: empty)
        let nextColor = StartupTextColor.encode(rgb: 0xFF8000, preserving: named.color)
        let recolored = try await radio.saveStartupText(named.text, color: nextColor, replacing: named)
        XCTAssertEqual(recolored.text, named.text)
        XCTAssertEqual(recolored.color, nextColor)
        XCTAssertEqual(link.startupWriteCount, 2)

        let unchanged = try await radio.saveStartupText(recolored.text, color: nextColor, replacing: recolored)
        XCTAssertEqual(unchanged, recolored)
        do {
            _ = try await radio.saveStartupText("Stale draft", replacing: named)
            XCTFail("A stale editor must not overwrite the refreshed color")
        } catch StartupText.Failure.changed {}
        XCTAssertEqual(link.startupWriteCount, 2)

        let renamed = try await radio.saveStartupText("Renamed", replacing: recolored)
        XCTAssertEqual(renamed.color, nextColor)
        let defaultColor = StartupTextColor.defaultWord(preserving: renamed.color)
        let reset = try await radio.saveStartupText(renamed.text, color: defaultColor, replacing: renamed)
        XCTAssertNil(StartupTextColor.rgb(reset.color))
    }

    func testSixLineStartupTextPreservesLineFeedsAndSpacesOverTheCommandConnection() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        let lines = [
            "  ##  ##  ",
            "########",
            "  ######  ",
            "    ####    ",
            "      ##      ",
            "FIELD HT",
        ]
        let message = lines.joined(separator: "\n")
        let previous = try await radio.readStartupText()
        let saved = try await radio.saveStartupText(message, color: 0x33CCFF, replacing: previous)
        let reloaded = try await radio.readStartupText()

        XCTAssertEqual(Array(saved.text.utf8), Array(message.utf8))
        XCTAssertEqual(Array(reloaded.text.utf8), Array(message.utf8))
        XCTAssertEqual(reloaded.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init), lines)
        XCTAssertEqual(StartupTextColor.rgb(reloaded.color), 0x33CCFF)
        XCTAssertEqual(link.startupWriteCount, 1)
    }

    func testRepeatedBluetoothAvailableSignalKeepsRetryBudget() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        link.nextError = .connectionFailed
        link.interrupt()
        try await waitUntil { manager.reconnectAttempt == 1 && !manager.isConnecting }

        manager.handleTransportBluetoothAvailable()
        manager.handleTransportBluetoothAvailable()
        XCTAssertEqual(manager.reconnectAttempt, 1)
        try await waitUntil { manager.isRadioReconnectPaused && !manager.isAutoReconnecting }
        let failed = Array(link.attempts.dropFirst())
        XCTAssertEqual(failed.count, 3)
        guard failed.count == 3 else { return }
        XCTAssertGreaterThanOrEqual(failed[1] - failed[0], .milliseconds(240))
        XCTAssertGreaterThanOrEqual(failed[2] - failed[1], .milliseconds(490))
        XCTAssertEqual(manager.lastPairedDeviceUUID, id)
        XCTAssertTrue(manager.autoReconnectEnabled)
    }

    func testAuthenticationFailurePausesWithoutForgettingTheRadio() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }

        link.interrupt(error: NSError(domain: CBATTErrorDomain, code: CBATTError.Code.insufficientAuthentication.rawValue))
        manager.handleTransportBluetoothAvailable()
        XCTAssertTrue(manager.isRadioReconnectPaused)
        XCTAssertFalse(manager.isAutoReconnecting)
        XCTAssertFalse(manager.isConnected)
        XCTAssertTrue(manager.autoReconnectEnabled)
        XCTAssertEqual(manager.lastPairedDeviceUUID, id)
        XCTAssertTrue(manager.connectionError?.localizedCaseInsensitiveContains("pairing") == true)

        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        XCTAssertEqual(link.attempts.count, 2)
        XCTAssertNil(manager.connectionError)
    }

    func testBluetoothOffWaitsForAvailabilityAndReusesTheController() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let original = try XCTUnwrap(manager.radioController)
        manager.handleTransportBluetoothUnavailable()
        link.nextError = .bluetoothPoweredOff
        link.interrupt()
        try await waitUntil { !manager.isAutoReconnecting && !manager.isConnecting }
        XCTAssertFalse(manager.isConnected)
        XCTAssertEqual(manager.connectionError, BLEError.bluetoothPoweredOff.localizedDescription)
        XCTAssertTrue(manager.autoReconnectEnabled)
        XCTAssertEqual(link.attempts.count, 2)

        link.nextError = nil
        manager.handleTransportBluetoothAvailable()
        manager.handleTransportBluetoothAvailable()
        try await waitUntil { manager.isConnected }
        XCTAssertEqual(link.attempts.count, 3)
        XCTAssertTrue(manager.radioController === original)
        XCTAssertNil(manager.connectionError)
    }

    func testCancellingDuringBackoffIgnoresLateDisconnectCallback() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        link.nextError = .connectionFailed
        link.interrupt()
        try await waitUntil { manager.reconnectAttempt == 1 && !manager.isConnecting }
        let attemptsBeforeCancellation = link.attempts.count

        manager.cancelRadioConnection()
        link.interrupt() // A callback already queued by the original transport.
        try await Task.sleep(for: .milliseconds(360))
        XCTAssertEqual(link.attempts.count, attemptsBeforeCancellation)
        XCTAssertFalse(link.isConnected)
        XCTAssertFalse(manager.isConnected)
        XCTAssertFalse(manager.isAutoReconnecting)
        XCTAssertFalse(manager.isConnecting)
        XCTAssertTrue(manager.isRadioReconnectPaused)
        XCTAssertNil(manager.connectionError)
    }

    func testRadioReportedHeadsetAudioChangesAndClearsOnReconnect() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        XCTAssertFalse(manager.isBluetoothAudioConnected)
        link.publishHeadsetAudio(true)
        try await waitUntil { manager.isBluetoothAudioConnected }
        link.publishHeadsetAudio(false)
        try await waitUntil { !manager.isBluetoothAudioConnected }

        link.publishHeadsetAudio(true)
        try await waitUntil { manager.isBluetoothAudioConnected }
        link.interrupt()
        XCTAssertFalse(manager.isBluetoothAudioConnected)
        link.publishHeadsetAudio(false)
        try await waitUntil { manager.isConnected }
        XCTAssertFalse(manager.isBluetoothAudioConnected)
    }

    func testSixConsecutiveLinkLossesRestoreTheLatestRadioAudioStatus() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let controller = try XCTUnwrap(manager.radioController)

        for attempt in 1...6 {
            link.interrupt()
            XCTAssertFalse(manager.isConnected)
            let reportsAudio = attempt.isMultiple(of: 2)
            link.publishHeadsetAudio(reportsAudio)
            try await waitUntil { manager.isConnected }
            XCTAssertEqual(link.attempts.count, attempt + 1)
            XCTAssertTrue(manager.radioController === controller)
            XCTAssertEqual(manager.isBluetoothAudioConnected, reportsAudio)
        }
    }

    func testRenamingAnInactiveGroupLeavesTheActiveGroupUntouched() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let controller = try XCTUnwrap(manager.radioController)
        try await controller.setRegionName(1, name: "123456789é")
        XCTAssertEqual(link.regionNames, ["Group One", "123456789"])
        XCTAssertEqual(link.regionWrites, [1, 0])
        XCTAssertEqual(manager.activeRegionIndex, 0)
        XCTAssertEqual(controller.regionNames[1], "123456789")
    }

    func testNegativeMemoryGroupNeverSendsACommand() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        do {
            try await radio.setRegion(-1)
            XCTFail("A negative region must be rejected.")
        } catch {}
        XCTAssertTrue(link.regionWrites.isEmpty)
        XCTAssertEqual(manager.activeRegionIndex, 0)
    }

    func testScanHitRefusesToOverwriteAChangedSlotInAnInactiveGroup() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        let reviewed = try await radio.memoryChannel(inRegion: 1, slot: 0)
        var changed = reviewed
        changed.name = "OTHER"
        changed.rxFreq = 144.625
        changed.txFreq = 144.625
        link.otherBankChannelRecords[1] = [0: changed]

        do {
            try await radio.saveScanHit(frequencyMHz: 146.525, rxSubAudio: nil, inRegion: 1, replacing: reviewed)
            XCTFail("A stale review must not overwrite the slot.")
        } catch ChannelPlanError.slotChanged(0) {}
        XCTAssertTrue(link.regionChannelWrites.isEmpty)
        XCTAssertEqual(link.regionWrites, [1, 0, 1, 0])
        XCTAssertEqual(radio.status.currRegion, 0)
    }

    func testScanHitRequiresReadbackAndLeavesOriginalGroupActive() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        let reviewed = try await radio.memoryChannel(inRegion: 1, slot: 0)
        link.ignoreNextRegionChannelWrite = true

        do {
            try await radio.saveScanHit(frequencyMHz: 146.525, rxSubAudio: nil, inRegion: 1, replacing: reviewed)
            XCTFail("An acknowledgment alone must not count as a save.")
        } catch RadioError.scanHitUnconfirmed {}
        XCTAssertTrue(radio.channels(forRegion: 1).isEmpty)
        XCTAssertEqual(radio.status.currRegion, 0)
        let refreshed = try await radio.memoryChannel(inRegion: 1, slot: 0)
        try await radio.saveScanHit(frequencyMHz: 146.525, rxSubAudio: nil, inRegion: 1, replacing: refreshed)

        let saved = try XCTUnwrap(radio.channels(forRegion: 1).first)
        XCTAssertEqual(saved.rxFreq, 146.525, accuracy: 0.000_001)
        XCTAssertTrue(saved.txDisable)
        XCTAssertEqual(radio.status.currRegion, 0)
        XCTAssertEqual(link.regionWrites, [1, 0, 1, 0, 1, 0, 1, 0])
        XCTAssertEqual(link.regionChannelWrites.count, 2)
    }

    func testChannelEditorSelectionPreservesBothPowerFlagsUntilPowerChanges() async throws {
        let link = RadioLinkFixture(fixtureDeviceUUID: UUID())
        let command = CommandConnection(bleConnection: link)
        try await command.connect()

        for slot in [0, 252] {
            var fixture = Channel.empty(channelID: slot)
            fixture.txAtMaxPower = true
            fixture.txAtMedPower = true
            link.channelRecords[slot] = fixture
            let original = try await command.getChannel(slot)
            XCTAssertEqual(original.transmitPower, .high)

            var edited = original
            edited.name = "Renamed"
            edited.transmitPower = original.transmitPower
            try await command.setChannel(edited)
            let renamed = try await command.getChannel(slot)
            XCTAssertEqual(renamed.name, "Renamed")
            XCTAssertTrue(renamed.txAtMaxPower)
            XCTAssertTrue(renamed.txAtMedPower)

            edited = renamed
            edited.transmitPower = .medium
            try await command.setChannel(edited)
            let medium = try await command.getChannel(slot)
            XCTAssertFalse(medium.txAtMaxPower)
            XCTAssertTrue(medium.txAtMedPower)
            edited = medium
            edited.transmitPower = .high
            try await command.setChannel(edited)
            let high = try await command.getChannel(slot)
            XCTAssertTrue(high.txAtMaxPower)
            XCTAssertFalse(high.txAtMedPower)
        }
    }

    func testChannelSyncReturnsWithGroupNamesStillPending() async throws {
        let (manager, link, id) = makeFixture()
        link.memorySlotCount = 30
        link.selectMemorySlot(29)
        link.holdFirstChannelReply = true
        link.holdFirstGroupNameReply = true
        defer {
            link.releaseHeldChannelReply()
            link.releaseHeldGroupNameReply()
            manager.disconnect()
        }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected && link.heldChannelReply != nil }
        let radio = try XCTUnwrap(manager.radioController)
        var finished = false
        let visibleSync = Task {
            _ = try await radio.hydrateChannels(refreshRegionNames: false)
            finished = true
        }
        defer { visibleSync.cancel() }
        await Task.yield()
        let startedAt = ContinuousClock.now
        link.releaseHeldChannelReply()
        try await waitUntil { finished && link.heldGroupNameReply != nil }
        print("iOS command fixture: 30 memory slots and two VFOs visible in \(ContinuousClock.now - startedAt) with group metadata still pending.")
        XCTAssertEqual(link.channelReads.first, 29)
        XCTAssertEqual(link.channelReads.count, 32)
        XCTAssertEqual(radio.channelsForCurrentRegion.filter { $0.channelID < 250 }.map(\.channelID), Array(0..<30))
        XCTAssertEqual(radio.regionNames, ["Group 1", "Group 2"])
        link.releaseHeldGroupNameReply()
        try await visibleSync.value
        try await waitUntil { radio.regionNames == ["Group One", "Group Two"] }
    }

    func testChannelSyncRetriesOnlyMissingSlotsAndStillSupportsFullRefresh() async throws {
        let (manager, link, id) = makeFixture()
        link.memorySlotCount = 30
        link.failedChannelSlots = [11]
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames == ["Group One", "Group Two"] }
        let radio = try XCTUnwrap(manager.radioController)
        XCTAssertEqual(radio.channelsForCurrentRegion.count, 31)
        XCTAssertNil(radio.channel(channelID: 11))

        link.failedChannelSlots = []
        let readsBeforeRetry = link.channelReads.count
        let startedAt = ContinuousClock.now
        _ = try await radio.hydrateChannels(refreshRegionNames: false, missingOnly: true)
        print("iOS command fixture: one missing slot recovered in \(ContinuousClock.now - startedAt).")
        XCTAssertEqual(Array(link.channelReads.dropFirst(readsBeforeRetry)), [11])
        XCTAssertEqual(radio.channelsForCurrentRegion.count, 32)

        let readsBeforeRefresh = link.channelReads.count
        _ = try await radio.hydrateChannels(refreshRegionNames: false)
        XCTAssertEqual(link.channelReads.count - readsBeforeRefresh, 32)
    }

    func testScanUpAndDownIgnoreDelayedStartStatusFromTheCommandPeer() async throws {
        let link = RadioLinkFixture(fixtureDeviceUUID: UUID())
        let radio = RadioController(connection: CommandConnection(bleConnection: link))
        try await radio.connect()
        let cases: [(FrequencyMode, FrequencyMode)] = [(.scanUp, .off), (.scanDown, .scanUp)]
        for (mode, previous) in cases {
            let sentAt = ContinuousClock.now
            var start = NativeScanStart(mode: mode, sentAt: sentAt)
            try await radio.setFrequencyScan(frequencyMHz: 146.52, mode: mode, step: .twelvePointFiveKHz, rxSubAudio: nil, txSubAudio: nil)
            let stale = try await radio.getFrequencyScanStatus()
            XCTAssertEqual(stale.mode, previous)
            XCTAssertEqual(start.observe(stale, at: sentAt + .milliseconds(100)), .awaitingConfirmation,
                           "Mode \(mode) must stay on Scanning while the peer applies the command.")
            let active = try await radio.getFrequencyScanStatus()
            XCTAssertFalse(active.isSeeking, "Stock v147 can report the active mode before the seeking bit is set.")
            XCTAssertEqual(start.observe(active, at: sentAt + .milliseconds(200)), .active)
            XCTAssertEqual(start.observe(stale, at: sentAt + .milliseconds(1000)), .ended)

            var neverStarted = NativeScanStart(mode: mode, sentAt: sentAt)
            XCTAssertEqual(neverStarted.observe(stale, at: sentAt + .seconds(1)), .unconfirmed)
        }
        XCTAssertEqual(link.frequencyModeWrites, [.scanUp, .scanDown])
        await radio.disconnect()
    }

    func testFrequencyModeWireMatchesStockV147ForBothDirectionsAndAllSteps() async throws {
        let link = RadioLinkFixture(fixtureDeviceUUID: UUID())
        let radio = RadioController(connection: CommandConnection(bleConnection: link))
        try await radio.connect()
        defer { Task { await radio.disconnect() } }

        for (mhz, hz) in [(146.52, UInt32(0x08bbb7c0)), (446.0, UInt32(0x1a956b80))] {
            let frequency = withUnsafeBytes(of: hz.bigEndian) { Array($0) }
            for mode in [FrequencyMode.scanUp, .scanDown, .exact, .off] {
                for step in FrequencyScanStep.allCases {
                    try await radio.setFrequencyScan(frequencyMHz: mhz, mode: mode, step: step,
                                                     rxSubAudio: nil, txSubAudio: nil)
                    var golden = frequency + frequency
                    golden += [0, 0, 0, 0, UInt8(step.rawValue << 4 | mode.rawValue), 0, 0, 0]
                    XCTAssertEqual(link.frequencyModeBodies.last, Data(golden))
                    _ = try await radio.getFrequencyScanStatus() // previous mode
                    let status = try await radio.getFrequencyScanStatus()
                    XCTAssertEqual(status.mode, mode)
                    XCTAssertEqual(status.step, step)
                    XCTAssertEqual(status.rxMHz, mhz)
                }
            }
        }
    }

    func testScanRejectionAndLostAcknowledgmentKeepDifferentOutcomes() async throws {
        let link = RadioLinkFixture(fixtureDeviceUUID: UUID())
        let radio = RadioController(connection: CommandConnection(bleConnection: link))
        try await radio.connect()
        defer { Task { await radio.disconnect() } }

        link.nextFrequencyModeRejection = .invalidParameter
        do {
            try await radio.setFrequencyScan(frequencyMHz: 146.52, mode: .scanUp, step: .fiveKHz,
                                             rxSubAudio: nil, txSubAudio: nil)
            XCTFail("The explicit firmware rejection must surface.")
        } catch ProtocolError.commandFailed(let status, _) {
            XCTAssertEqual(status, .invalidParameter)
        }
        let unchanged = try await radio.getFrequencyScanStatus()
        XCTAssertEqual(unchanged.mode, .off)

        link.dropNextFrequencyModeAcknowledgment = true
        try await radio.setFrequencyScan(frequencyMHz: 146.52, mode: .scanDown, step: .fiveKHz,
                                         rxSubAudio: nil, txSubAudio: nil)
        let stale = try await radio.getFrequencyScanStatus()
        XCTAssertEqual(stale.mode, .off)
        let confirmed = try await radio.getFrequencyScanStatus()
        XCTAssertEqual(confirmed.mode, .scanDown)
    }

    func testScanSurvivesLinkLossAndCanBeStoppedAfterReconnect() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        try await manager.setFrequencyScan(frequencyMHz: 146.52, mode: .scanDown, stepKHz: 12.5,
                                           rxSubAudio: nil, txSubAudio: nil)
        _ = try await manager.getFrequencyScanStatus()
        let active = try await manager.getFrequencyScanStatus()
        XCTAssertEqual(active.mode, .scanDown)

        link.interrupt()
        try await waitUntil { manager.isConnected && link.attempts.count == 2 }
        let afterReconnect = try await manager.getFrequencyScanStatus()
        XCTAssertEqual(afterReconnect.mode, .scanDown)

        try await manager.setFrequencyScan(frequencyMHz: 146.52, mode: .off, stepKHz: 12.5,
                                           rxSubAudio: nil, txSubAudio: nil)
        _ = try await manager.getFrequencyScanStatus()
        let stopped = try await manager.getFrequencyScanStatus()
        XCTAssertEqual(stopped.mode, .off)
        XCTAssertEqual(link.frequencyModeWrites, [.scanDown, .off])
    }

    func testStockV147ScanStatusReportsDirectionBeforeSeekingAndCarrierDuringSeeking() async throws {
        // Command 36 data captured from the stock VM, without its success byte.
        let cases: [([UInt8], FrequencyMode, Double, Bool, Bool)] = [
            ([0x08, 0xbb, 0xb7, 0xc0, 0x31, 0x00], .scanUp, 146.52, false, false),
            ([0x08, 0xbb, 0xe8, 0x94, 0x31, 0x40], .scanUp, 146.5325, false, true),
            ([0x08, 0xbb, 0xe8, 0x94, 0x31, 0xc0], .scanUp, 146.5325, true, true),
            ([0x08, 0xbb, 0xb7, 0xc0, 0x32, 0x00], .scanDown, 146.52, false, false),
            ([0x08, 0xbb, 0x86, 0xec, 0x32, 0x40], .scanDown, 146.5075, false, true),
            ([0x08, 0xbb, 0x86, 0xec, 0x32, 0xc0], .scanDown, 146.5075, true, true)
        ]
        let link = RadioLinkFixture(fixtureDeviceUUID: UUID())
        link.recordedFrequencyModeReplies = cases.map { bytes, _, _, _, _ in
            Data([0]) + Data(bytes.prefix(4)) + Data([0x08, 0xbb, 0xb7, 0xc0, 0, 0, 0, 0]) + Data(bytes.suffix(2))
        }
        let connection = CommandConnection(bleConnection: link)
        try await connection.connect()
        defer { Task { await connection.disconnect() } }
        for (_, mode, mhz, tuned, seeking) in cases {
            let status = try await connection.getFreqModeStatus()
            XCTAssertEqual(status.mode, mode)
            XCTAssertEqual(status.rxMHz, mhz, accuracy: 0.000_001)
            XCTAssertEqual(status.txMHz, 146.52, accuracy: 0.000_001)
            XCTAssertEqual(status.isTuned, tuned)
            XCTAssertEqual(status.isSeeking, seeking)
        }
        XCTAssertTrue(link.recordedFrequencyModeReplies.isEmpty)
    }

    func testAutoContinueWaitsForClearBeforeAcceptingANewHit() {
        for direction in [-1, 1] {
            let hit = 146.5325
            let next = hit + Double(direction) * 0.0125
            let later = next + Double(direction) * 0.0125
            var gate = ScanSignalGate()
            XCTAssertTrue(gate.accept(frequency: hit, tuned: true, direction: direction, stepKHz: 12.5))
            XCTAssertFalse(gate.accept(frequency: hit, tuned: true, direction: direction, stepKHz: 12.5))
            XCTAssertFalse(gate.accept(frequency: hit, tuned: false, direction: direction, stepKHz: 12.5))
            // The stock VM reported this at 146.545 MHz after the carrier had dropped.
            XCTAssertFalse(gate.accept(frequency: next, tuned: true, direction: direction, stepKHz: 12.5))
            XCTAssertFalse(gate.accept(frequency: next, tuned: false, direction: direction, stepKHz: 12.5))
            XCTAssertTrue(gate.accept(frequency: later, tuned: true, direction: direction, stepKHz: 12.5))
        }

        var resumed = ScanSignalGate(resumingFrom: 146.5325)
        XCTAssertFalse(resumed.accept(frequency: 146.545, tuned: true, direction: 1, stepKHz: 12.5))
    }

    func testSweepValidationRejectsGapsAndOutOfOrderLimits() {
        let bands = [
            FrequencyRange(lowerMHz: 136, upperMHz: 174, direction: .receive, modulation: .fm),
            FrequencyRange(lowerMHz: 400, upperMHz: 520, direction: .receive, modulation: .fm)
        ]
        XCTAssertTrue(AdvancedFrequencyScanStore.supportsSweep(from: 144, to: 148, in: bands))
        XCTAssertTrue(AdvancedFrequencyScanStore.supportsSweep(from: 420, to: 450, in: bands))
        XCTAssertFalse(AdvancedFrequencyScanStore.supportsSweep(from: 136, to: 520, in: bands))
        XCTAssertFalse(AdvancedFrequencyScanStore.supportsSweep(from: 148, to: 144, in: []))
        XCTAssertFalse(AdvancedFrequencyScanStore.supportsSweep(from: 144, to: 1800, in: []))
        XCTAssertFalse(AdvancedFrequencyScanStore.canContinueSweep(
            from: 146.52, lower: 146.52, upper: 146.525, direction: 1, stepKHz: 12.5
        ))
    }

    func testSimulatedSatellitePassMatchesStockV147CommandBytesAndReadback() async throws {
        let link = RadioLinkFixture(fixtureDeviceUUID: UUID())
        let radio = RadioController(connection: CommandConnection(bleConnection: link))
        try await radio.connect()
        defer { Task { await radio.disconnect() } }

        let cases: [(rxHz: Int, txHz: Int, range: Double, azimuth: Double, elevation: Double, mode: String, info: String)] = [
            (145_803_404, 145_986_591, 1600, 45, 10, "08b0c88c08b3941f000000000a0061a8", "4649454c444854205041535300000000000000003e8001c20d4c00641068"),
            (145_800_000, 145_990_000, 420, 130, 80, "08b0bb4008b3a170000000000a0061a8", "4649454c4448542050415353000000000000000010680514000003201068"),
            (145_796_596, 145_993_409, 1600, 230, 10, "08b0adf408b3aec1000000000a0061a8", "4649454c444854205041535300000000000000003e8008fcf2b400641068")
        ]
        func hex(_ data: Data?) -> String? {
            data?.map { String(format: "%02x", $0) }.joined()
        }
        for sample in cases {
            try await radio.setFreqModeParameters(rxMHz: Double(sample.rxHz) / 1_000_000,
                                                  txMHz: Double(sample.txHz) / 1_000_000)
            try await radio.setSatModeInfo(name: "FIELDHT PASS", rangeKm: sample.range,
                                           dopplerShiftHz: sample.rxHz - 145_800_000, azimuthDeg: sample.azimuth,
                                           elevationDeg: sample.elevation, altitudeKm: 420)
            XCTAssertEqual(hex(link.frequencyModeBodies.last), sample.mode)
            XCTAssertEqual(hex(link.satelliteInfoBodies.last), sample.info)
            _ = try await radio.getFrequencyScanStatus()
            let readback = try await radio.getFrequencyScanStatus()
            XCTAssertEqual(readback.mode, .satellite)
            XCTAssertEqual(readback.rxMHz * 1_000_000, Double(sample.rxHz), accuracy: 0.001)
            XCTAssertEqual(readback.txMHz * 1_000_000, Double(sample.txHz), accuracy: 0.001)
        }
    }

    func testAutoContinueAllowsTheLastInRangeStepInEitherDirection() {
        let lower = 146.5075, upper = 146.5325, center = 146.52
        for direction in [-1, 1] {
            XCTAssertTrue(AdvancedFrequencyScanStore.canContinueSweep(
                from: center, lower: lower, upper: upper, direction: direction, stepKHz: 12.5
            ))
            XCTAssertFalse(AdvancedFrequencyScanStore.canContinueSweep(
                from: direction > 0 ? upper : lower, lower: lower, upper: upper, direction: direction, stepKHz: 12.5
            ))
        }
    }

    func testScanStartAtEitherCompletedBoundaryRestartsFromOppositeEdge() {
        let lower = 144.0, upper = 148.0
        let cases: [(Double, Int, Double)] = [
            (lower, -1, upper), (upper, 1, lower),
            (lower, 1, lower), (upper, -1, upper),
            (146.52, 1, 146.52), (146.52, -1, 146.52),
            (155, 1, lower), (88, -1, upper)
        ]
        for (current, direction, expected) in cases {
            XCTAssertEqual(AdvancedFrequencyScanStore.scanOrigin(current, lower: lower, upper: upper, direction: direction), expected)
        }
    }

    func testChannelReadRejectsReplyForAnotherSlot() async throws {
        let link = RadioLinkFixture(fixtureDeviceUUID: UUID())
        let command = CommandConnection(bleConnection: link)
        try await command.connect()
        link.mismatchedChannelID = 1
        do {
            _ = try await command.getChannel(0)
            XCTFail("A reply for slot 1 must never satisfy a slot 0 request.")
        } catch ProtocolError.invalidReply {}
    }

    func testSatelliteModeExitRequiresOwnershipAndRestoresPriorFrequencies() async throws {
        let link = RadioLinkFixture(fixtureDeviceUUID: UUID())
        let radio = RadioController(connection: CommandConnection(bleConnection: link))
        try await radio.connect()
        defer { Task { await radio.disconnect() } }
        let owner = UUID()
        try await radio.setFreqModeParameters(rxMHz: 145.8, txMHz: 145.99, satelliteOwner: owner)
        _ = try await radio.getFrequencyScanStatus()
        try await radio.leaveOwnedSatelliteMode(owner: UUID())
        XCTAssertEqual(link.frequencyModeWrites, [.satellite])
        try await radio.leaveOwnedSatelliteMode(owner: owner)

        XCTAssertEqual(link.frequencyModeWrites, [.satellite, .off])
        let body = try XCTUnwrap(link.frequencyModeBodies.last)
        let exit = try ProtocolDecoder.decodeFrequencyModeStatus(body)
        XCTAssertEqual(exit.rxMHz, 146.52, accuracy: 0.000_001)
        XCTAssertEqual(exit.txMHz, 146.52, accuracy: 0.000_001)
    }

    func testOwnedSatelliteExitLeavesTransmitAndNewModesAlone() async throws {
        let link = RadioLinkFixture(fixtureDeviceUUID: UUID())
        let radio = RadioController(connection: CommandConnection(bleConnection: link))
        try await radio.connect()
        defer { Task { await radio.disconnect() } }
        let owner = UUID()

        try await radio.setFreqModeParameters(rxMHz: 145.8, txMHz: 145.99, satelliteOwner: owner)
        _ = try await radio.getFrequencyScanStatus()
        link.setRadioTransmitting(true)
        try await radio.leaveOwnedSatelliteMode(owner: owner)
        link.setRadioTransmitting(false)
        XCTAssertEqual(link.frequencyModeWrites, [.satellite])

        try await radio.setFrequencyScan(frequencyMHz: 146.52, mode: .scanUp, step: .fiveKHz,
                                         rxSubAudio: nil, txSubAudio: nil)
        try await radio.leaveOwnedSatelliteMode(owner: owner)
        XCTAssertEqual(link.frequencyModeWrites, [.satellite, .scanUp])

        try await radio.setFreqModeParameters(rxMHz: 145.8, txMHz: 145.99, satelliteOwner: owner)
        await radio.disconnect()
        try await radio.connect()
        try await radio.leaveOwnedSatelliteMode(owner: owner)
        XCTAssertEqual(link.frequencyModeWrites, [.satellite, .scanUp, .satellite])
    }

    func testSatellitePassEndsAndRestoresRadioAfterTransmission() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        let vm = SatelliteTrackingViewModel()
        // Let the simulator deliver its initial permission callback before starting the fixture session.
        let locationReady = expectation(description: "Initial location authorization callback")
        let location = vm.$locationAuthorization.dropFirst().prefix(1).sink { _ in locationReady.fulfill() }
        await fulfillment(of: [locationReady], timeout: 2)
        withExtendedLifetime(location) {}
        let satID = 25_544
        vm.selectedSatelliteId = satID
        vm.nominalRxMHz = 145.8
        vm.nominalTxMHz = 145.99
        vm.startTrackingSelected()
        vm.dopplerRxMHz = 145.801
        vm.dopplerTxMHz = 145.989
        vm.applyDopplerToRadio(.a, radioManager: manager)
        try await waitUntil { !link.frequencyModeWrites.isEmpty || vm.errorMessage != nil }
        XCTAssertNil(vm.errorMessage)
        XCTAssertEqual(link.frequencyModeWrites, [.satellite])
        _ = try await radio.getFrequencyScanStatus()
        link.setRadioTransmitting(true)
        defer { link.setRadioTransmitting(false) }
        let now = Int(Date().timeIntervalSince1970)
        let active = SatelliteTrackingViewModel.Pass(startUTC: now - 100, maxEl: 54, maxUTC: now - 30, endUTC: now + 2)
        let next = SatelliteTrackingViewModel.Pass(startUTC: now + 500, maxEl: 43, maxUTC: now + 650, endUTC: now + 800)
        vm.cachePasses([active, next], for: satID)

        try await waitUntil { vm.trackingPassEnded }
        try await waitUntil { link.transmittingStatusReads > 0 }
        XCTAssertFalse(vm.isTracking)
        XCTAssertNil(vm.dopplerRxMHz)
        XCTAssertEqual(vm.selectedPasses, [next])
        XCTAssertEqual(link.frequencyModeWrites, [.satellite])

        link.setRadioTransmitting(false)
        try await waitUntil { link.frequencyModeWrites == [.satellite, .off] }
        let restored = try ProtocolDecoder.decodeFrequencyModeStatus(XCTUnwrap(link.frequencyModeBodies.last))
        XCTAssertEqual(restored.rxMHz, 146.52, accuracy: 0.000_001)
        XCTAssertEqual(restored.txMHz, 146.52, accuracy: 0.000_001)
    }


    private func makeFixture() -> (RadioManager, RadioLinkFixture, UUID) {
        let id = UUID()
        let suite = "FieldHT.SimulatorReconnectTests.\(id)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let link = RadioLinkFixture(fixtureDeviceUUID: id)
        let manager = RadioManager(restoreSavedRadio: false, defaults: defaults) { _, manager in
            link.radioManager = manager
            return RadioController(connection: CommandConnection(bleConnection: link))
        }
        return (manager, link, id)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        guard condition() else { throw BLEError.connectionTimeout }
    }
}
#endif
