#if DEBUG && targetEnvironment(simulator)
import Combine
import CoreBluetooth
import Foundation
import XCTest
import SwiftUI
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
    var holdRegionWriteReadback = false
    var ignoreNextRegionChannelWrite = false
    private(set) var regionChannelWrites: [Data] = []
    var failedChannelSlots: Set<Int> = []
    var fmReplies: [Data] = []
    var fmWrites: [Data] = []
    var volumeReply = Data([0, 7, 15])
    var ignoreVolumeWrite = false
    private(set) var volumeWrites = [UInt8]()
    var memorySlotCount: UInt8 = 2
    var supportsNoiseReduction = false
    var powerReplies: [UInt8: Data] = [:]
    private(set) var powerRequests: [UInt8] = []
    func selectMemorySlot(_ slot: UInt8) {
        status[1] = (status[1] & 0x0f) | ((slot & 0x0f) << 4)
        status[3] = (status[3] & 0xc3) | ((slot >> 4) << 2)
    }
    var dropVFOReplies = false
    var holdNextVFO = false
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
    private(set) var settingsReads = 0
    private var settingsBody = ProtocolEncoder.encodeSettings(.empty())
    private var beaconBody = ProtocolEncoder.encodeBeaconSettings(.empty())
    var ignoreNextBeaconWrite = false
    var ignoreNextChannelWrite = false
    var interruptBeforeReply: BasicCommand?
    private(set) var generalWrites = 0
    private(set) var beaconWrites = 0
    var ignoreNextSettingsWrite = false
    var rejectScanToggle = false
    var ignoreScanToggle = false
    var rejectExtendedBeacon = false
    private(set) var scanToggleBodies: [Data] = []
    private(set) var beaconSelectors: [UInt8] = []
    private(set) var directChannelWrites: [Int] = []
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

    func publishFM(_ payload: Data) {
        let event = ProtocolEncoder.encodeMessage(
            commandGroup: .basic, command: BasicCommand.eventNotification.rawValue,
            body: Data([EventType.radioStatusChanged.rawValue]) + payload
        )
        delegate?.connection(self, didReceiveData: event)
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

    func changeSettingsOnRadio(_ change: (inout Settings) -> Void) throws {
        var settings = try ProtocolDecoder.decodeSettings(settingsBody)
        change(&settings)
        settingsBody = ProtocolEncoder.encodeSettings(settings)
    }

    func configureExtendedBeacon() {
        beaconBody = Data(repeating: 0, count: 52)
    }

    override func send(_ data: Data) throws {
        guard ready else { throw BLEError.notConnected }
        let request = try ProtocolDecoder.decodeMessage(data)
        guard let command = BasicCommand(rawValue: request.command) else { return }
        let response: Data
        switch command {
        case .getVolume: response = volumeReply
        case .setVolume:
            guard request.body.count == 1, let level = request.body.first else { throw ProtocolError.invalidReply }
            volumeWrites.append(level)
            if !ignoreVolumeWrite && volumeReply.count == 3 { volumeReply[1] = level }
            response = Data([0])
        case .getDevInfo: response = Data([0, 1, 0, 1, 1, 0, 147, 0xc0, 0x20, memorySlotCount,
                                           supportsNoiseReduction ? 8 : 0])
        case .readStatus:
            guard request.body.count == 2, request.body.first == 0, let selector = request.body.last else {
                throw ProtocolError.invalidReply
            }
            powerRequests.append(selector)
            response = powerReplies[selector] ?? Data([ReplyStatus.notSupported.rawValue])
        case .getPF: response = Data([0, 0x11, 24, 0x12, 25])
        case .getPFActions: response = Data([0, 24, 25, 27, 28, 29, 30, 31, 32])
        case .radioGetStatus:
            response = fmReplies.isEmpty ? Data([0, 0x80, 0, 0x29, 0x0E]) : fmReplies.removeFirst()
        case .radioSeekUp, .radioSeekDown, .radioSetFreq, .radioSetMode:
            fmWrites.append(Data([UInt8(request.command)]) + request.body)
            // The v147 dispatcher returns without a BASIC reply for either seek.
            if command == .radioSeekUp || command == .radioSeekDown { return }
            response = Data([0])
        case .readSettings:
            settingsReads += 1
            response = Data([0]) + settingsBody
        case .writeSettings:
            generalWrites += 1
            guard request.body.count == settingsBody.count else { throw ProtocolError.invalidReply }
            if ignoreNextSettingsWrite { ignoreNextSettingsWrite = false }
            else { settingsBody = request.body }
            response = Data([0])
        case .getHTStatus:
            if status[0] & 0x40 != 0 { transmittingStatusReads += 1 }
            response = Data([0]) + status
        case .readRFCh:
            let slot = Int(request.body.first ?? 0)
            channelReads.append(slot)
            if dropVFOReplies && [251, 252].contains(slot) { return }
            if slot == 252 && holdNextVFO {
                holdFirstChannelReply = true
                holdNextVFO = false
            }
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
            directChannelWrites.append(channel.channelID)
            if ignoreNextChannelWrite { ignoreNextChannelWrite = false }
            else { channelRecords[channel.channelID] = channel }
            response = Data([0, UInt8(channel.channelID)])
        case .writeRegionCh:
            guard request.body.count == 26, let region = request.body.first else {
                response = Data([ReplyStatus.invalidParameter.rawValue])
                break
            }
            regionChannelWrites.append(request.body)
            if holdRegionWriteReadback {
                holdFirstChannelReply = true
                holdRegionWriteReadback = false
            }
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
        case .readBSSSettings:
            let selector = request.body.first ?? 0
            beaconSelectors.append(selector)
            if selector == 3 && rejectExtendedBeacon {
                response = Data([ReplyStatus.invalidParameter.rawValue])
            } else {
                response = Data([0]) + beaconBody.prefix(selector == 3 ? 52 : 50)
            }
        case .writeBSSSettings:
            beaconWrites += 1
            guard request.body.count == beaconBody.count else { throw ProtocolError.invalidReply }
            if ignoreNextBeaconWrite { ignoreNextBeaconWrite = false }
            else { beaconBody = request.body }
            response = Data([0])
        case .setTime: response = Data([0])
        case .doProgFunc:
            scanToggleBodies.append(request.body)
            guard request.body == Data([0, 12]), !rejectScanToggle else {
                response = Data([ReplyStatus.invalidParameter.rawValue])
                break
            }
            if !ignoreScanToggle {
                try changeSettingsOnRadio {
                    $0.scan.toggle()
                    if $0.scan { $0.doubleChannel = 0 }
                    if $0.scan { status[0] |= 0x02 } else { status[0] &= ~0x02 }
                }
            }
            response = Data([0])
        case .registerNotification: return
        default: response = Data([1])
        }
        if interruptBeforeReply == command {
            interruptBeforeReply = nil
            interrupt()
            return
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
    func testFMDelayedSeekAndTuneWithoutNotifications() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames.count == 2 }
        let radio = try XCTUnwrap(manager.radioController)
        let initial = Data([0, 0xC0, 0, 0x29, 0x0E])
        let busy = Data([0, 0xD0, 0, 0x29, 0x0E])
        let final = Data([0, 0xC0, 0, 0x23, 0xBE])
        try await radio.refreshFMRadioStatus()
        link.fmReplies = [initial, busy, final, final]
        try await radio.seekFMRadio(up: true)
        XCTAssertEqual(radio.fmRadioStatus?.frequencyMHz, 91.5)
        link.fmReplies = [busy, initial, initial]
        try await radio.seekFMRadio(up: false)
        XCTAssertEqual(radio.fmRadioStatus?.isSeeking, false)
        XCTAssertEqual(radio.fmRadioStatus?.frequencyMHz, 105.1)
        link.fmReplies = [initial, final, final]
        try await radio.tuneFMRadio(91.5)
        XCTAssertEqual(radio.fmRadioStatus?.frequencyMHz, 91.5)
        XCTAssertEqual(link.fmWrites, [Data([26, 0]), Data([27, 0]), Data([28, 0x23, 0xBE])])
    }

    func testFMPanelNotificationsWhileScreenIsVisible() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames.count == 2 }
        let radio = try XCTUnwrap(manager.radioController)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        window.rootViewController = UIHostingController(rootView: NavigationStack { FMRadioView(controller: radio) })
        window.makeKeyAndVisible()
        try await waitUntil { radio.fmRadioStatus?.frequencyMHz == 105.1 }
        // Stock BASIC 24 status bodies, also carried by event 8. Exercise rapid
        // seek/stop pairs with malformed packets interleaved during rendering.
        for i in 0..<100 {
            let bytes: [UInt8] = i.isMultiple(of: 2) ? [0x23, 0xBE] : [0x28, 0xDC]
            link.publishFM(Data([0xD0, 0] + bytes))
            try await waitUntil { radio.fmRadioStatus?.isSeeking == true }
            link.publishFM(Data([0xC0, 0, 0x23]))
            link.publishFM(Data([0xC0, 0] + bytes))
            try await waitUntil { radio.fmRadioStatus?.isSeeking == false }
            XCTAssertEqual(radio.fmRadioStatus?.frequencyMHz, i.isMultiple(of: 2) ? 91.5 : 104.6)
        }
        link.publishFM(Data([0, 0, 0, 0]))
        try await waitUntil { radio.fmRadioStatus?.isOn == false }
        XCTAssertTrue(link.fmWrites.isEmpty)
    }

    func testFMRepeatedTuningAndPowerReadback() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames.count == 2 }
        let radio = try XCTUnwrap(manager.radioController)
        let off = Data([0, 0, 0, 0, 0])
        link.fmReplies = [off]
        try await radio.setFMRadioEnabled(true)
        XCTAssertEqual(radio.fmRadioStatus?.isOn, true)
        for _ in 0..<10 {
            for frequency in [87.0, 91.5, 105.1, 108.0] {
                link.fmReplies = [Data([0, 0x80, 0]) + (try RadioMaintenanceCodec.encodeFMFrequency(frequency))]
                try await radio.tuneFMRadio(frequency)
                XCTAssertEqual(radio.fmRadioStatus?.frequencyMHz, frequency)
            }
        }
        link.fmReplies = [off]
        try await radio.setFMRadioEnabled(false)
        XCTAssertEqual(radio.fmRadioStatus?.isOn, false)
        XCTAssertEqual(link.fmWrites.count, 42)
        XCTAssertEqual(link.fmWrites.first, Data([25, 2]))
        XCTAssertEqual(link.fmWrites.last, Data([25, 0]))
    }

    func testFMSeekInterruptionAndUnconfirmedTune() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames.count == 2 }
        let radio = try XCTUnwrap(manager.radioController)
        do {
            try await radio.tuneFMRadio(91.5)
            XCTFail("An ACK with unchanged readback must not report success")
        } catch RadioMaintenanceError.fmUnconfirmed {}
        let seek = Task { try await radio.seekFMRadio(up: false) }
        try await waitUntil { link.fmWrites.count == 2 }
        link.interrupt()
        do { try await seek.value; XCTFail("Interrupted seek succeeded") } catch {}
        XCTAssertEqual(link.fmWrites.count, 2)
    }

    func testFMInvalidAndMalformedReplies() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames.count == 2 }
        let radio = try XCTUnwrap(manager.radioController)
        for value in [Double.nan, .infinity, 63.99, 64, 86.99, 91.51, 91.59, 107.99, 108.01] {
            do { try await radio.tuneFMRadio(value); XCTFail("Invalid FM frequency") } catch {}
        }
        XCTAssertTrue(link.fmWrites.isEmpty)
        for reply in [Data(), Data([0]), Data([0, 0x80, 0, 0x29])] {
            link.fmReplies = [reply]
            do { try await radio.refreshFMRadioStatus(); XCTFail("Truncated FM reply") } catch {}
        }
        XCTAssertNil(radio.fmRadioStatus)
    }

    func testBatteryPercentageSurvivesUnsupportedVoltage() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        link.powerReplies[4] = Data([0, 0, 4, 82])
        manager.connect(to: id)
        try await waitUntil { link.powerRequests.contains(2) }
        XCTAssertEqual(link.powerRequests.first, 4)
        XCTAssertEqual(manager.batteryLevel, 82)
        XCTAssertEqual(manager.batteryVoltage, 0)
    }

    func testBatteryZeroIsDistinctFromUnavailableAndResetsOnReconnect() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        XCTAssertNil(manager.batteryLevel)
        link.powerReplies[4] = Data([0, 0, 4, 0])
        manager.connect(to: id)
        try await waitUntil { manager.batteryLevel == 0 && link.powerRequests.contains(2) }
        XCTAssertEqual(manager.batteryVoltage, 0)
        link.powerReplies[4] = Data([0, 0, 4, 100])
        link.interrupt()
        XCTAssertNil(manager.batteryLevel)
        try await waitUntil { manager.isConnected && manager.batteryLevel == 100 }
    }

    func testBatteryInvalidPercentageStillShowsVoltage() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        link.powerReplies[4] = Data([0, 0, 4, 255])
        link.powerReplies[2] = Data([0, 0, 2, 0x1c, 0xf2])
        manager.connect(to: id)
        try await waitUntil { manager.batteryVoltage == 7.410 }
        XCTAssertNil(manager.batteryLevel)
        link.interrupt()
        XCTAssertEqual(manager.batteryVoltage, 0)
    }

    func testBatteryRetriesUnavailableInitialReading() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { link.powerRequests.contains(2) }
        XCTAssertNil(manager.batteryLevel)
        link.powerReplies[4] = Data([0, 0, 4, 61])
        try await Task.sleep(for: .seconds(2))
        try await waitUntil { manager.batteryLevel == 61 }
        XCTAssertEqual(link.powerRequests.filter { $0 == 4 }.count, 2)
    }

    func testDirectMemoryAndVFOWritesRequireReadbackBeforePublishing() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames == ["Group One", "Group Two"] }
        let radio = try XCTUnwrap(manager.radioController)
        for slot in [1, 252] {
            let original = try XCTUnwrap(radio.channel(channelID: slot))
            var changed = original
            changed.name = "VERIFIED"
            link.ignoreNextChannelWrite = true
            do {
                try await radio.setChannel(changed)
                XCTFail("A positive ACK alone must not publish the requested channel")
            } catch RadioError.channelWriteUnconfirmed {}
            XCTAssertEqual(radio.channel(channelID: slot), original)
            try await radio.setChannel(changed)
            XCTAssertEqual(radio.channel(channelID: slot)?.name, "VERIFIED")
            XCTAssertEqual(link.channelRecords[slot]?.name, "VERIFIED")
        }
        XCTAssertEqual(link.directChannelWrites, [1, 1, 252, 252])
    }

    func testReviewedBatchCancellationConfirmsFirstSlotAndSkipsNext() async throws {
        let (manager, link, id) = makeFixture()
        defer { link.releaseHeldChannelReply(); manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames == ["Group One", "Group Two"] }
        let radio = try XCTUnwrap(manager.radioController)
        let writes = try [0, 1].map { slot in
            let original = try XCTUnwrap(radio.channel(channelID: slot))
            var changed = original
            changed.name = "NEW"
            return ReviewedChannelWrite(previous: original, channel: changed)
        }
        link.holdRegionWriteReadback = true
        let task = Task { try await radio.writeReviewedChannels(writes, inRegion: 0) }
        try await waitUntil { link.heldChannelReply != nil }
        task.cancel()
        link.releaseHeldChannelReply()
        do {
            try await task.value
            XCTFail("Cancellation must prevent the second slot from being written")
        } catch ChannelPlanError.writeFailed(let confirmed, let slot, _) {
            XCTAssertEqual(confirmed, 1)
            XCTAssertEqual(slot, 1)
        }
        XCTAssertEqual(link.regionChannelWrites.count, 1)
        XCTAssertEqual(radio.channel(channelID: 0)?.name, "NEW")
        XCTAssertEqual(radio.channel(channelID: 1), writes[1].previous)
        XCTAssertFalse(radio.isPerformingMaintenance)
        try await radio.writeReviewedChannels([writes[1]], inRegion: 0)
        XCTAssertEqual(link.regionChannelWrites.count, 2)
        XCTAssertEqual(radio.channel(channelID: 1)?.name, "NEW")
    }

    func testLockedChannelPreservesExactFrequencyAndFlags() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        var memory = Channel.empty(channelID: 0)
        memory.rxFreq = 146.520001
        memory.txFreq = 146.520001
        memory.fixedFreq = true
        memory.fixedBandwidth = true
        memory.busyChannelLockout = true
        memory.reverseFrequency = true
        memory.reservedChannelFlags = 9
        link.channelRecords[0] = memory
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        let original = try await radio.memoryChannel(inRegion: 0, slot: 0)
        for index in 0..<3 {
            var invalid = original
            if index == 0 { invalid.rxFreq = 146.55 }
            if index == 1 { invalid.txFreq = 146.55 }
            if index == 2 { invalid.bandwidth = original.bandwidth == .wide ? .narrow : .wide }
            do {
                _ = try await radio.saveChannelEdit(invalid, replacing: original, inRegion: 0)
                XCTFail("Locked field changed")
            } catch ChannelPlanError.invalid {}
        }
        XCTAssertTrue(link.directChannelWrites.isEmpty)
        var edited = original
        edited.name = "LOCKED"
        edited.rxSubAudio = .frequency(100)
        edited.preDeEmphBypass.toggle()
        let result = try await radio.saveChannelEdit(edited, replacing: original, inRegion: 0)
        XCTAssertEqual(result, edited)
        edited.busyChannelLockout = false
        link.ignoreNextChannelWrite = true
        do {
            _ = try await radio.saveChannelEdit(edited, replacing: result, inRegion: 0)
            XCTFail("Missing BCLO change must fail readback")
        } catch RadioError.channelWriteUnconfirmed {}
    }

    func testChannelEditorWritesOnceAndWaitsForReadback() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        let original = try await radio.memoryChannel(inRegion: 0, slot: 0)
        var draft = original
        draft.name = "NEW NAME"
        link.ignoreNextChannelWrite = true
        do {
            _ = try await radio.saveChannelEdit(draft, replacing: original, inRegion: 0)
            XCTFail("An acknowledged but ignored write must fail.")
        } catch RadioError.channelWriteUnconfirmed {}
        let confirmed = try await radio.saveChannelEdit(draft, replacing: original, inRegion: 0)
        XCTAssertEqual(confirmed.name, draft.name)
        XCTAssertEqual(link.directChannelWrites, [0, 0])
        XCTAssertTrue(link.regionChannelWrites.isEmpty)
        try await radio.setRegion(1)
        do {
            _ = try await radio.saveChannelEdit(draft, replacing: original, inRegion: 0)
            XCTFail("An editor for another group must not write.")
        } catch ChannelPlanError.radioChanged {}
        XCTAssertEqual(link.directChannelWrites, [0, 0])
    }

    func testSettingsDraftPreservesAnIndependentHandsetChangeAndVerifiesTheEdit() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        let original = radio.settings
        var changed = original
        changed.micGain = 3
        changed.kissEnabled = true
        try link.changeSettingsOnRadio { $0.disTone = true; $0.kissUploadTxMessage = true }
        try await radio.setSettings(changed, basedOn: original)
        let verified = radio.settings
        XCTAssertTrue(verified.disTone && verified.kissEnabled && verified.kissUploadTxMessage)
        XCTAssertEqual(verified.micGain, 3)
        link.ignoreNextSettingsWrite = true
        do {
            try await radio.updateSettings { $0.micGain = 5 }
            XCTFail("An ignored settings write must fail.")
        } catch ProtocolError.decodeError {}
        XCTAssertEqual(radio.settings.micGain, 3)
    }

    func testCustomRadioLocationWritesAndClearsOnlyTheEnableBit() async throws {
        let (manager, link, id) = makeFixture()
        try link.changeSettingsOnRadio { $0.rawExtensionData = Data(repeating: 0, count: 6) }
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        let location = try XCTUnwrap(RadioCustomLocation(latitude: -37.5, longitude: -122.5))
        try await radio.updateSettings { RadioCustomLocation.apply(location, to: &$0) }
        XCTAssertTrue(radio.settings.useCustomLocation)
        XCTAssertEqual(RadioCustomLocation(settings: radio.settings), location)
        let coordinates = radio.settings.rawExtensionData
        try await radio.updateSettings { $0.disTone.toggle() }
        XCTAssertEqual(radio.settings.rawExtensionData, coordinates)
        try await radio.updateSettings { RadioCustomLocation.apply(nil, to: &$0) }
        XCTAssertFalse(radio.settings.useCustomLocation)
        XCTAssertEqual(radio.settings.rawExtensionData, coordinates)
    }

    func testMemoryScanRequiresConfirmedStatusAndRestoresDualWatch() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let enabled = try await manager.setScanningAndVerify(true)
        XCTAssertTrue(enabled)
        XCTAssertTrue(manager.isScanning)
        let stopped = try await manager.setScanningAndVerify(false)
        XCTAssertFalse(stopped)
        XCTAssertFalse(manager.isScanning)
        XCTAssertEqual(manager.radioController?.settings.doubleChannel, 1)
        link.rejectScanToggle = true
        do {
            _ = try await manager.setScanningAndVerify(true)
            XCTFail("A rejected scan request must fail.")
        } catch ProtocolError.commandFailed(.invalidParameter, _) {}
        link.rejectScanToggle = false
        link.ignoreScanToggle = true
        do {
            _ = try await manager.setScanningAndVerify(true)
            XCTFail("An acknowledgment without scan status must never succeed.")
        } catch ProtocolError.decodeError {}
        XCTAssertFalse(manager.isScanning)
        XCTAssertEqual(link.scanToggleBodies, Array(repeating: Data([0, 12]), count: 4))
    }

    func testV147BeaconRequestsExtendedLayoutThenFallsBackOnRejection() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        link.configureExtendedBeacon()
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        var draft = try await radio.getBeaconSettings()
        XCTAssertEqual(draft.micEType, 0)
        draft.micEType = 14
        draft.smartBeaconMaximumInterval = 12
        let confirmed = try await radio.setBeaconSettings(draft)
        XCTAssertEqual(confirmed.micEType, 14)
        XCTAssertEqual(confirmed.smartBeaconMaximumInterval, 12)
        link.rejectExtendedBeacon = true
        let shorter = try await radio.getBeaconSettings()
        XCTAssertNil(shorter.micEType)
        XCTAssertEqual(Array(link.beaconSelectors.suffix(2)), [3, 2])
    }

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

    func testOfflineScreensRenderWithoutChannelWrites() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        link.configureExtendedBeacon()
        var memory = Channel.empty(channelID: 0)
        memory.name = "W1AW"
        memory.rxFreq = 146.52
        memory.txFreq = 146.52
        memory.txDisable = true
        link.channelRecords[0] = memory
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames == ["Group One", "Group Two"] }
        let radio = try XCTUnwrap(manager.radioController)
        var beacon = try await radio.getBeaconSettings()
        beacon.packetFormat = .aprs
        beacon.aprsCallsign = "N0CALL"
        beacon.aprsSymbol = "/>"
        beacon.micEType = 7
        _ = try await radio.setBeaconSettings(beacon)
        let channels = ChannelViewModel()
        channels.setRadioController(radio)
        let settings = SettingsViewModel()
        settings.setRadioController(radio)
        XCTAssertEqual(channels.selectableMemories.map(\.channelID), [0])
        let review = ChannelPlanReview(plan: ChannelPlan(channels: [memory], notes: []),
                                       controller: radio, region: 0, groupName: "Group One",
                                       slots: manager.channels, ranges: nil)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let screens: [(String, AnyView)] = [
            ("Radio", AnyView(RadioControlView())),
            ("Channels", AnyView(ChannelListView(radioController: radio))),
            ("Groups", AnyView(RegionManagementView(viewModel: channels))),
            ("Channel", AnyView(ChannelDetailView(channel: memory, viewModel: channels))),
            ("Selection", AnyView(ChannelSelectionView(viewModel: channels, selectedID: 0, onSelect: { _ in }))),
            ("VFO", AnyView(VFOEditSheet(channel: memory, onUpdate: { _ in }))),
            ("Import", AnyView(AIImportPreviewSheet(channels: [memory], onImport: { _ in }))),
            ("Review", AnyView(ReviewedChannelPlanView(review: review, onWrite: { _ in }))),
            ("Settings", AnyView(SettingsView())),
            ("Setup", AnyView(RepeaterBookSettingsView(hasToken: .constant(false)))),
            ("Saved", AnyView(RepeaterBookSettingsView(hasToken: .constant(true)))),
            ("Startup", AnyView(StartupTextEditor(read: radio.readStartupText, saveWithColor: radio.saveStartupText))),
            ("Beacon", AnyView(BeaconSettingsView())),
            ("Scan", AnyView(ScanSettingsView())),
            ("Advanced", AnyView(AdvancedFrequencyScanView())),
            ("Tools", AnyView(RadioToolsView(controller: radio))),
            ("Layout", AnyView(RadioControlCustomizationView())),
            ("Speaker", AnyView(SpeakerMicView(viewModel: settings))),
            ("Buttons", AnyView(PFSettingsView(radioController: radio, viewModel: settings))),
            ("FM", AnyView(FMRadioView(controller: radio)))
        ]
        for (name, screen) in screens {
            let root = NavigationStack { screen }
                .environmentObject(manager)
                .environmentObject(RadioControlLayoutStore.shared)
            window.rootViewController = UIHostingController(rootView: root)
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(300))
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true), name)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCTAssertEqual(settings.pfConfig?.pf.count, 2)
        XCTAssertEqual(radio.fmRadioStatus?.frequencyMHz, 105.10)
        XCTAssertTrue(link.directChannelWrites.isEmpty)
        XCTAssertTrue(link.regionWrites.isEmpty)
        XCTAssertTrue(link.volumeWrites.isEmpty)
        XCTAssertTrue(link.frequencyModeWrites.isEmpty)
    }

    func testStaleBeaconEditorPreservesNewPrivacySettingsOnRadio() async throws {
        let (manager, _, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        var draft = try await radio.getBeaconSettings()
        draft.shouldShareLocation = true
        draft.allowPositionCheck = true
        draft.locationShareInterval = 300
        draft = try await radio.setBeaconSettings(draft)
        var privacy = draft
        privacy.shouldShareLocation = false
        privacy.allowPositionCheck = false
        privacy.locationShareInterval = 0
        _ = try await radio.setBeaconSettings(privacy)
        draft.beaconMessage = "TEST"
        let actual = try await radio.setBeaconSettings(draft)
        XCTAssertFalse(actual.shouldShareLocation)
        XCTAssertFalse(actual.allowPositionCheck)
        XCTAssertEqual(actual.locationShareInterval, 0)
        XCTAssertEqual(actual.beaconMessage, "TEST")
    }

    func testShortcutsAwaitRadioAndRejectInvalidSelections() async throws {
        let (manager, link, id) = makeFixture()
        let old = RadioIntentBridge.shared.manager
        RadioIntentBridge.shared.manager = manager
        defer { RadioIntentBridge.shared.manager = old; manager.disconnect() }
        var memory = Channel.empty(channelID: 1)
        memory.rxFreq = 146.52
        memory.name = "LOCAL"
        link.channelRecords[1] = memory
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames == ["Group One", "Group Two"] }
        let radio = try XCTUnwrap(manager.radioController)
        let zones = try await ZoneQuery().entities(for: ["-1", "0", "1", "2", "invalid"])
        XCTAssertEqual(zones.map(\.id), ["0", "1"])
        let memories = try await ChannelQuery().entities(for: ["0", "1", "252"])
        XCTAssertEqual(memories.map(\.id), ["1"])
        let channel = SwitchChannelIntent()
        channel.channel = try XCTUnwrap(memories.first)
        channel.slot = .b
        _ = try await channel.perform()
        XCTAssertEqual(radio.settings.channelB, 1)
        let vfo = EnterVFOModeIntent()
        vfo.slot = .a
        _ = try await vfo.perform()
        XCTAssertEqual(radio.settings.channelA, 252)
        let squelch = SetSquelchIntent()
        squelch.level = 5
        link.ignoreNextSettingsWrite = true
        do {
            _ = try await squelch.perform()
            XCTFail("An ignored write must not be announced as successful.")
        } catch ProtocolError.decodeError {}
        _ = try await squelch.perform()
        XCTAssertEqual(radio.settings.squelchLevel, 5)
        let power = SetPowerSavingIntent()
        power.enabled = true
        _ = try await power.perform()
        XCTAssertTrue(radio.settings.powerSavingMode)
        let dual = SetDualWatchIntent()
        dual.enabled = true
        _ = try await dual.perform()
        XCTAssertEqual(radio.settings.doubleChannel, ChannelType.a.toProtocolValue())
        let zone = SwitchZoneIntent()
        zone.zone = try XCTUnwrap(zones.last)
        _ = try await zone.perform()
        XCTAssertEqual(manager.activeRegionIndex, 1)
        XCTAssertNil(manager.switchingRegion)
        do {
            _ = try await channel.perform()
            XCTFail("A shortcut must not select an unrelated slot in another group.")
        } catch RadioError.invalidChannelID {}
    }

    func testInterruptedSavesNeverReplayAfterReconnect() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames == ["Group One", "Group Two"] }
        for command in [BasicCommand.readSettings, .writeSettings, .writeBSSSettings] {
            let radio = try XCTUnwrap(manager.radioController)
            let originalSession = radio.sessionID
            var draft = radio.settings
            draft.squelchLevel = 7
            var beacon = try await radio.getBeaconSettings()
            beacon.beaconMessage = "CHECK"
            link.interruptBeforeReply = command
            do {
                if command == .writeBSSSettings {
                    _ = try await radio.setBeaconSettings(beacon)
                } else {
                    try await radio.setSettings(draft)
                }
                XCTFail("A lost reply must not confirm a save")
            } catch {
                XCTAssertNil(link.interruptBeforeReply)
            }
            try await waitUntil { manager.isConnected && manager.radioController?.sessionID != originalSession }
            let reconnected = try XCTUnwrap(manager.radioController)
            XCTAssertEqual(link.generalWrites, command == .readSettings ? 0 : 1)
            XCTAssertEqual(link.beaconWrites, command == .writeBSSSettings ? 1 : 0)
            if command == .readSettings {
                XCTAssertNotEqual(reconnected.settings.squelchLevel, 7)
            } else {
                XCTAssertEqual(reconnected.settings.squelchLevel, 7)
            }
            let readback = try await reconnected.getBeaconSettings()
            XCTAssertEqual(readback.beaconMessage, command == .writeBSSSettings ? "CHECK" : "")
        }
    }

    func testConsecutiveGroupSwitchesWithReconnectAndSettingsChanges() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        link.memorySlotCount = 30
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames == ["Group One", "Group Two"] }
        for n in 0..<10 {
            let group = 1 - manager.activeRegionIndex
            let previous = manager.radioController?.sessionID
            manager.setRegion(group)
            if n == 3 || n == 6 {
                try await waitUntil { manager.activeRegionIndex == group && (manager.groupProgress?.read ?? 0) >= 5 }
                link.interrupt()
                try await waitUntil { manager.isConnected && manager.radioController?.sessionID != previous &&
                    manager.radioController?.regionNames == ["Group One", "Group Two"] }
            }
            try await waitUntil { manager.switchingRegion == nil && manager.channels.count == 32 }
            XCTAssertEqual(manager.activeRegionIndex, group)
            XCTAssertFalse(manager.isBusy)
            XCTAssertEqual(Set(manager.channels.map(\.channelID)), Set(Array(0..<30) + [251, 252]))
            let radio = try XCTUnwrap(manager.radioController)
            try await radio.updateSettings { $0.squelchLevel = n }
            XCTAssertEqual(radio.settings.squelchLevel, n)
        }
        XCTAssertEqual(link.regionWrites.count, 10)
    }

    func testSettingsReturnKeepsPendingEditAndReflectsReconnect() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        let model = SettingsViewModel()
        let reads = link.settingsReads
        model.setRadioController(radio)
        var draft = try XCTUnwrap(model.settings)
        for _ in 0..<5 { model.setRadioController(radio) }
        XCTAssertEqual(link.settingsReads, reads)
        draft.micGain = 4
        model.updateSettings(draft)
        model.setRadioController(radio)
        XCTAssertEqual(model.settings?.micGain, 4)
        try await waitUntil { radio.settings.micGain == 4 && !model.isSaving }
        let session = radio.sessionID
        let beforeReconnect = link.settingsReads
        try link.changeSettingsOnRadio { $0.micGain = 6 }
        link.interrupt()
        try await waitUntil { manager.isConnected && manager.radioController?.sessionID != session }
        model.setRadioController(manager.radioController)
        XCTAssertEqual(model.settings?.micGain, 6)
        XCTAssertEqual(link.settingsReads, beforeReconnect + 1)
        model.setRadioController(nil)
        XCTAssertNil(model.settings)
    }

    func testRadioControlDoesNotBlockAfterLastMemoryWhileVFOIsPending() async throws {
        let (manager, link, id) = makeFixture()
        link.memorySlotCount = 30
        defer { link.releaseHeldChannelReply(); manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames == ["Group One", "Group Two"] }
        let start = link.channelReads.count
        link.holdNextVFO = true
        manager.setRegion(1)
        try await waitUntil { link.heldChannelReply != nil }
        XCTAssertEqual(manager.activeRegionIndex, 1)
        XCTAssertEqual(manager.channels.filter { $0.channelID < 30 }.count, 30)
        XCTAssertEqual(manager.groupProgress?.read, 30)
        XCTAssertFalse(manager.isReadingGroupMemories)
        XCTAssertFalse(manager.isBusy, "A delayed VFO reply must not disable Radio Control")
        link.releaseHeldChannelReply()
        try await waitUntil { manager.channels.count == 32 && manager.switchingRegion == nil && !manager.isBusy }
        XCTAssertEqual(link.channelReads.count - start, 32)
    }

    func testRadioControlMissingVFORepliesAllowAnotherGroupSwitch() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames == ["Group One", "Group Two"] }
        link.dropVFOReplies = true
        manager.setRegion(1)
        manager.setRegion(0)
        XCTAssertTrue(manager.isReadingGroupMemories)
        try await waitUntil { link.channelReads.last == 252 && manager.activeRegionIndex == 1 }
        let start = ContinuousClock.now
        try await waitUntil { manager.switchingRegion == nil }
        print("Group switch with both VFO replies dropped finished after \(ContinuousClock.now - start) from first VFO request.")
        XCTAssertEqual(link.regionWrites, [1])
        XCTAssertFalse(manager.isBusy)
        link.dropVFOReplies = false
        manager.setRegion(0)
        try await waitUntil { manager.activeRegionIndex == 0 && manager.switchingRegion == nil }
        XCTAssertEqual(link.regionWrites, [1, 0])
        XCTAssertEqual(manager.channels.count, 4)
    }

    func testRadioControlDisconnectClearsPendingGroupSwitch() async throws {
        let (manager, link, id) = makeFixture()
        defer { link.releaseHeldChannelReply(); manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames == ["Group One", "Group Two"] }
        link.holdFirstChannelReply = true
        manager.setRegion(1)
        try await waitUntil { link.heldChannelReply != nil }
        XCTAssertTrue(manager.isReadingGroupMemories)
        manager.disconnect()
        XCTAssertNil(manager.switchingRegion)
        XCTAssertFalse(manager.isBusy)
    }

    func testGroupProgressExcludesCachedRowsAndFailedSlots() async throws {
        let (manager, link, id) = makeFixture()
        link.memorySlotCount = 30
        defer { link.releaseHeldChannelReply(); manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames == ["Group One", "Group Two"] }
        let radio = try XCTUnwrap(manager.radioController)
        try await radio.setRegion(1)
        let model = ChannelViewModel()
        model.setRadioController(radio)
        link.holdFirstChannelReply = true
        link.failedChannelSlots = [11]
        let returning = Task { try await radio.setRegion(0) }
        try await waitUntil { link.heldChannelReply != nil && model.activeRegionIndex == 0 }
        XCTAssertTrue(model.channels.isEmpty)
        link.releaseHeldChannelReply()
        try await returning.value
        model.loadChannels()
        XCTAssertEqual(model.channels.filter { $0.channelID < 30 }.count, 29)
        XCTAssertNil(model.channel(withID: 11))
        link.failedChannelSlots = []
        let reads = link.channelReads.count
        try await radio.hydrateChannels(refreshRegionNames: false, missingOnly: true)
        XCTAssertEqual(Array(link.channelReads.dropFirst(reads)), [11])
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

    func testRejectedScanPreservesSatelliteRestoreOwnership() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        let owner = UUID()
        try await radio.setFreqModeParameters(rxMHz: 145.8, txMHz: 145.99, satelliteOwner: owner)
        _ = try await radio.getFrequencyScanStatus()
        link.nextFrequencyModeRejection = .invalidParameter
        do {
            try await radio.setFrequencyScan(frequencyMHz: 146.52, mode: .scanDown, step: .fiveKHz,
                                             rxSubAudio: nil, txSubAudio: nil)
            XCTFail("A rejected scan must surface")
        } catch ProtocolError.commandFailed(let status, _) {
            XCTAssertEqual(status, .invalidParameter)
        }
        try await radio.leaveOwnedSatelliteMode(owner: owner)
        XCTAssertEqual(link.frequencyModeWrites, [.satellite, .scanDown, .off])
        let restored = try ProtocolDecoder.decodeFrequencyModeStatus(XCTUnwrap(link.frequencyModeBodies.last))
        XCTAssertEqual(restored.rxMHz, 146.52, accuracy: 0.000_001)
    }

    func testFrequencyModeRejectsOverflowAfterRoundingToHertz() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        let tooHigh = 1073.7418239
        for (rx, tx) in [(tooHigh, 145.99), (145.8, tooHigh)] {
            do {
                try await radio.setFreqModeParameters(rxMHz: rx, txMHz: tx)
                XCTFail("The rounded frequency must fit in 30 bits")
            } catch ProtocolError.decodeError {}
        }
        do {
            try await radio.setFrequencyScan(frequencyMHz: tooHigh, mode: .scanUp, step: .fiveKHz,
                                             rxSubAudio: nil, txSubAudio: nil)
            XCTFail("The rounded scan frequency must fit in 30 bits")
        } catch ProtocolError.decodeError {}
        XCTAssertTrue(link.frequencyModeWrites.isEmpty)
    }

    func testCancelledRenameWhileWaitingForChannelsReleasesGroupLock() async throws {
        let (manager, link, id) = makeFixture()
        link.holdFirstChannelReply = true
        defer { link.releaseHeldChannelReply(); manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected && link.heldChannelReply != nil }
        let radio = try XCTUnwrap(manager.radioController)
        var started = false
        let rename = Task {
            started = true
            try await radio.setRegionName(1, name: "CANCEL")
        }
        try await waitUntil { started }
        rename.cancel()
        link.releaseHeldChannelReply()
        do {
            try await rename.value
            XCTFail("A cancelled rename must stop before sending anything")
        } catch is CancellationError {}
        XCTAssertEqual(link.regionNames, ["Group One", "Group Two"])
        XCTAssertTrue(link.regionWrites.isEmpty)
        manager.setRegion(1)
        try await waitUntil { manager.activeRegionIndex == 1 && manager.switchingRegion == nil }
        XCTAssertEqual(link.regionWrites, [1])
    }

    func testLostConnectionDuringGroupConfirmationCannotRestoreIntoNewSession() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.radioController?.regionNames == ["Group One", "Group Two"] }
        let radio = try XCTUnwrap(manager.radioController)
        let session = radio.sessionID
        manager.setRegion(1)
        try await waitUntil { link.regionWrites == [1] }
        link.interrupt()
        try await waitUntil { manager.isConnected && manager.radioController?.sessionID != session }
        try await waitUntil { manager.radioController?.regionNames == ["Group One", "Group Two"] }
        XCTAssertNil(manager.switchingRegion)
        XCTAssertEqual(manager.activeRegionIndex, 1)
        XCTAssertEqual(link.regionWrites, [1])
        manager.setRegion(0)
        try await waitUntil { manager.activeRegionIndex == 0 && manager.switchingRegion == nil }
        XCTAssertEqual(link.regionWrites, [1, 0])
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


    func testVerifiedVolumeScalesAgainstReportedLimitAndRejectsMissingReadback() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        let before = try await radio.volume()
        XCTAssertEqual(before, 47)
        for (request, expected) in [(50, 53), (0, 0), (100, 100)] {
            let actual = try await radio.setVolume(request)
            XCTAssertEqual(actual, expected)
        }
        XCTAssertEqual(link.volumeWrites, [8, 0, 15])
        link.ignoreVolumeWrite = true
        do {
            try await radio.setVolume(0)
            XCTFail("An ACK alone cannot confirm a volume change.")
        } catch ProtocolError.decodeError(_) {}
        link.ignoreVolumeWrite = false
        for malformed in [Data([0]), Data([0, 8]), Data([0, 0, 0])] {
            link.volumeReply = malformed
            do {
                try await radio.setVolume(100)
                XCTFail("No write should occur without a valid volume range.")
            } catch ProtocolError.invalidReply {}
        }
        XCTAssertEqual(link.volumeWrites, [8, 0, 15, 0])
        link.volumeReply = Data([0, 127, 15])
        let repaired = try await radio.setVolume(20)
        XCTAssertEqual(repaired, 20)
        XCTAssertEqual(link.volumeWrites.last, 3)
    }

    func testGPSActionsUseFreshRadioStateAndWeatherSkipsInvalidChoices() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        try link.changeSettingsOnRadio {
            $0.positioningSystem = 12
            $0.noaaCh = 14
            $0.wxMode = 3
            $0.rawExtensionData = Data(repeating: 0, count: 6)
        }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let radio = try XCTUnwrap(manager.radioController)
        let model = SettingsViewModel()
        model.setRadioController(radio)
        XCTAssertEqual(model.settings?.gpsMode, .on)
        model.updateNoaaCh(7)
        model.updateWxMode(3)
        XCTAssertEqual(model.settings?.noaaCh, 14)
        try link.changeSettingsOnRadio { $0.useCustomLocation = true }
        model.updateGPSOn(false)
        try await waitUntil { !model.isSaving }
        XCTAssertEqual(radio.settings.gpsMode, .off)
        XCTAssertEqual(radio.settings.noaaCh, 14)
        XCTAssertEqual(radio.settings.wxMode, 3)
        model.updateGPSOn(true)
        try await waitUntil { !model.isSaving }
        XCTAssertEqual(radio.settings.positioningSystem, 7)
        XCTAssertFalse(radio.settings.useCustomLocation)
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
