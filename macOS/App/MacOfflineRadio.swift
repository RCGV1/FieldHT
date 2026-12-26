#if DEBUG
import Foundation
import FieldHTProtocol
import FieldHTMacCore

/// In-process GAIA command peer. It never opens a radio, audio input, network, or firmware link.
@MainActor
final class MacOfflineRadio: MacSessionTransport {
    static let peer = PairedRadio(id: "offline-v147", name: "Offline Test Radio", hasAudioService: false)
    private(set) var isConnected = false
    let supportsAudio: Bool
    private(set) var audioIsOpen = false
    private(set) var audioOpenCount = 0
    var holdNextAudioOpen = false
    private var audioOpenGate: CheckedContinuation<Void, Never>?
    var hasHeldAudioOpen: Bool { audioOpenGate != nil }
    var controlIsConnected: Bool { isConnected }
    var onData: ((Data) -> Void)?
    var onDisconnect: ((Error?) -> Void)?
    var onAudioData: ((Data) -> Void)?
    var onAudioClose: ((Error?) -> Void)?
    private var framer = GAIAFramer()
    private var generation = UUID()
    private var region = 0
    private var channels: [Int: [Int: Channel]] = [:]
    private var settings = Settings.empty()
    var supportsNoiseReduction = false
    var supportsNOAA = false
    private var beacon: BeaconSettings
    var ignoreNextBeaconWrite = false
    var ignoreNextStartupWrite = false
    private var startupRecord: Data
    var disconnectBeforeBeaconReadback = false
    private var pendingBeaconReadback = false
    var rejectedSlot: Int?
    var remainingRejectedDeviceInfoReads = 0
    var groupChangeBeforeNextChannelReply: (region: Int, selectedSlot: Int)?
    private(set) var regionNameReads = 0
    private(set) var connectionAttempts: [ContinuousClock.Instant] = []

    init(supportsAudio: Bool = false,
         startupRecord: Data = Data([0x12, 0x34, 0x56, 0x78]) + Data("K06CNT".utf8),
         beaconBodyLength: Int = 50, settingsExtension: Data = Data()) {
        settings.rawExtensionData = settingsExtension
        self.supportsAudio = supportsAudio
        self.startupRecord = startupRecord
        var initial = BeaconSettings.empty()
        initial.aprsSymbol = "/>"
        initial.micEType = 0
        initial.smartBeaconMaximumInterval = 15
        beacon = try! ProtocolDecoder.decodeBeaconSettings(Data(ProtocolEncoder.encodeBeaconSettings(initial).prefix(beaconBodyLength)))
        var initialChannel = Self.emptyChannel(0)
        initialChannel.name = "Local Test"
        initialChannel.rxFreq = 146.52
        initialChannel.txFreq = 146.52
        channels[0] = [0: initialChannel]
        initialChannel.channelID = 1
        initialChannel.name = ""
        initialChannel.rxFreq = 145.50
        initialChannel.txFreq = 145.50
        channels[0]?[1] = initialChannel
    }

    func connect(address: String) async throws {
        guard address == Self.peer.id else { throw MacRadioError.notConnected }
        connectionAttempts.append(.now)
        try await Task.sleep(for: .milliseconds(40))
        isConnected = true
    }

    func changeRegionOnRadio(_ region: Int) { self.region = region }

    func setStoredNoiseReduction(_ value: Bool) { settings.noiseSuppressionEnabled = value }

    func announceRegionFromRadio(_ region: Int, selectedSlot: Int) throws {
        changeRegionOnRadio(region)
        settings.channelA = selectedSlot
        let status = try response(.getHTStatus, body: Data()).dropFirst()
        try deliverEvent(.htStatusChanged, body: Data(status))
    }

    func setMemoryFixture(_ channel: Channel, region: Int) {
        channels[region, default: [:]][channel.channelID] = channel
    }

    func waitForPendingIO() async {}
    func openAudio() async throws {
        guard isConnected, supportsAudio else {
            throw MacRadioError.unsupported("Audio is unavailable on this offline command fixture.")
        }
        let openingGeneration = generation
        audioOpenCount += 1
        if holdNextAudioOpen {
            holdNextAudioOpen = false
            await withCheckedContinuation { audioOpenGate = $0 }
        }
        guard generation == openingGeneration, isConnected else { throw MacRadioError.notConnected }
        audioIsOpen = true
    }
    func releaseHeldAudioOpen() {
        audioOpenGate?.resume()
        audioOpenGate = nil
    }

    func sendAudio(_ bytes: Data) async throws { throw MacRadioError.notConnected }
    func abortAudio() {}

    func disconnect() {
        let notify = isConnected
        isConnected = false
        let wasAudioOpen = audioIsOpen
        audioIsOpen = false
        generation = UUID()
        framer = GAIAFramer()
        pendingBeaconReadback = false
        if notify { onDisconnect?(nil) }
        if wasAudioOpen { onAudioClose?(nil) }
    }

    /// Delivers raw RX data, including callbacks already queued before disconnect.
    func deliverReceivedFragment(_ body: Data) throws {
        try deliverEvent(.dataRxd, body: body)
    }

    private func deliverEvent(_ event: EventType, body: Data) throws {
        let message = ProtocolEncoder.encodeMessage(
            commandGroup: .basic, command: BasicCommand.eventNotification.rawValue,
            body: Data([event.rawValue]) + body
        )
        onData?(try GAIAFramer.encode(message))
    }

    func send(_ data: Data) async throws {
        guard isConnected else { throw MacRadioError.notConnected }
        let current = generation
        for packet in framer.append(data) {
            let message = try ProtocolDecoder.decodeMessage(packet)
            guard message.commandGroup == .basic, let command = BasicCommand(rawValue: message.command) else {
                continue
            }
            if command == .readBSSSettings, pendingBeaconReadback, disconnectBeforeBeaconReadback {
                disconnectBeforeBeaconReadback = false
                disconnect()
                throw MacRadioError.notConnected
            }
            let body = try response(command, body: message.body)
            if command == .readRFCh, let change = groupChangeBeforeNextChannelReply {
                groupChangeBeforeNextChannelReply = nil
                try announceRegionFromRadio(change.region, selectedSlot: change.selectedSlot)
            }
            let reply = try GAIAFramer.encode(ProtocolEncoder.encodeMessage(
                commandGroup: .basic, command: command.rawValue, isReply: true, body: body
            ))
            try await Task.sleep(for: .milliseconds(4))
            guard generation == current, isConnected else { throw MacRadioError.notConnected }
            onData?(reply)
        }
    }

    private func response(_ command: BasicCommand, body: Data) throws -> Data {
        switch command {
        case .getDevInfo:
            if remainingRejectedDeviceInfoReads > 0 {
                remainingRejectedDeviceInfoReads -= 1
                return Data([4])
            }
            return Data([0, 1, 0, 1, 1, 0, 147, 0xc0, supportsNOAA ? 0x28 : 0x20, 64, supportsNoiseReduction ? 8 : 0])
        case .readSettings: return Data([0]) + ProtocolEncoder.encodeSettings(settings)
        case .writeSettings:
            settings = try ProtocolDecoder.decodeSettings(body)
            return Data([0])
        case .getHTStatus:
            return Data([0, 0x81, 0, UInt8(0x60 | (region >> 2)), UInt8((region & 3) << 6)])
        case .readStatus:
            switch body.last {
            case 2: return Data([0, 0, 2, 0x1c, 0x84])
            case 4: return Data([0, 0, 4, 82])
            default: return Data([4])
            }
        case .readRFCh:
            guard let id = body.first, id < 64 || ([251, 252].contains(id) && channels[region]?[Int(id)] != nil) else { return Data([4]) }
            let channel = channels[region]?[Int(id)] ?? Self.emptyChannel(Int(id))
            return Data([0]) + ProtocolEncoder.encodeChannel(channel)
        case .writeRFCh:
            let channel = try ProtocolDecoder.decodeChannel(body)
            guard channel.channelID != rejectedSlot else { return Data([4]) }
            channels[region, default: [:]][channel.channelID] = channel
            return Data([0, UInt8(channel.channelID)])
        case .getMSG:
            return Data([0]) + startupRecord
        case .setMSG:
            if ignoreNextStartupWrite { ignoreNextStartupWrite = false }
            else {
                startupRecord = body.count.isMultiple(of: 2) ? body : body + Data([0])
            }
            return Data([0])
        case .readBSSSettings:
            pendingBeaconReadback = false
            return Data([0]) + ProtocolEncoder.encodeBeaconSettings(beacon)
        case .writeBSSSettings:
            guard body.count == ProtocolEncoder.encodeBeaconSettings(beacon).count else { return Data([4]) }
            if ignoreNextBeaconWrite { ignoreNextBeaconWrite = false }
            else {
                beacon = try ProtocolDecoder.decodeBeaconSettings(body)
                pendingBeaconReadback = true
            }
            return Data([0])
        case .readRegionName:
            regionNameReads += 1
            guard let index = body.first, index < 2 else { return Data([5]) }
            let name = index == 0 ? "Fixture 1" : "Fixture 2"
            return Data([0, index]) + ProtocolEncoder.encodeWriteRegionNameNameOnly(name)
        case .setRegion:
            guard let value = body.first, value < 2 else { return Data([4]) }
            region = Int(value)
            return Data([0])
        case .registerNotification, .setTime: return Data([0])
        default: return Data([1])
        }
    }

    private static func emptyChannel(_ id: Int) -> Channel {
        Channel(channelID: id, txMod: .fm, txFreq: 0, rxMod: .fm, rxFreq: 0,
                txSubAudio: nil, rxSubAudio: nil, scan: false, txAtMaxPower: false,
                talkAround: false, bandwidth: .narrow, preDeEmphBypass: false,
                sign: false, txAtMedPower: false, txDisable: true, fixedFreq: false,
                fixedBandwidth: false, fixedTxPower: false, mute: false, name: "")
    }
}
#endif
