import Foundation
@preconcurrency import IOBluetooth
import FieldHTMacCore

struct PairedRadio: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let hasAudioService: Bool
    var isLikelyRadio: Bool {
        hasAudioService || ["UV-PRO", "UVPRO", "VR-N", "Benshi", "GA-5WB"].contains { name.localizedCaseInsensitiveContains($0) }
    }
}

@MainActor
final class ClassicRadioTransport: MacControlTransport, MacAudioTransport {
    private let io = RadioBluetoothIO()
    private var session = UUID()
    private var connecting = false
    private(set) var isConnected = false
    private(set) var supportsAudio = false
    private(set) var audioIsOpen = false
    var controlIsConnected: Bool { isConnected }
    var onData: ((Data) -> Void)?
    var onDisconnect: ((Error?) -> Void)?
    var onAudioData: ((Data) -> Void)?
    var onAudioClose: ((Error?) -> Void)?

    init() {
        io.onControlData = { [weak self] id, bytes in DispatchQueue.main.async {
            guard let self, self.session == id else { return }
            self.onData?(bytes)
        } }
        io.onDisconnect = { [weak self] id, error in DispatchQueue.main.async {
            guard let self, self.session == id else { return }
            self.isConnected = false; self.audioIsOpen = false
            self.onDisconnect?(error); self.onAudioClose?(error)
        } }
        io.onAudioClose = { [weak self] id, error in DispatchQueue.main.async {
            guard let self, self.session == id else { return }
            self.audioIsOpen = false; self.onAudioClose?(error)
        } }
    }

    nonisolated static func pairedRadios() -> [PairedRadio] {
        var unique = [String: PairedRadio]()
        for device in IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [] {
            guard let address = device.addressString else { continue }
            let id = address.uppercased().replacingOccurrences(of: ":", with: "-")
            let radio = PairedRadio(id: id, name: device.name ?? id,
                                    hasAudioService: device.getServiceRecord(for: RadioBluetoothIO.audioUUID) != nil)
            if unique[id] == nil || radio.hasAudioService { unique[id] = radio }
        }
        return unique.values.sorted { ($0.hasAudioService ? 0 : 1, $0.name, $0.id) < ($1.hasAudioService ? 0 : 1, $1.name, $1.id) }
    }

    func connect(address: String) async throws {
        let previous = session
        io.disconnect(id: previous)
        session = UUID()
        let id = session
        connecting = true; isConnected = false; audioIsOpen = false; supportsAudio = false
        do {
            let supported = try await io.connect(address: address, id: id)
            try Task.checkCancellation()
            guard session == id else { throw CancellationError() }
            supportsAudio = supported; isConnected = true; connecting = false
        } catch {
            io.disconnect(id: id)
            if session == id { connecting = false }
            throw error
        }
    }

    func openAudio() async throws {
        guard isConnected else { throw MacRadioError.notConnected }
        let id = session
        try await io.openAudio(id: id)
        guard session == id, isConnected else { throw CancellationError() }
        audioIsOpen = true
    }
    func send(_ data: Data) async throws { try await io.send(data, audio: false, id: session) }
    func sendAudio(_ data: Data) async throws { try await io.send(data, audio: true, id: session) }
    func makeAudioSender() -> AudioPacketSender {
        let io = io, id = session
        return { bytes in try await io.send(bytes, audio: true, id: id) }
    }
    func installAudioReceiver(_ receiver: AudioPacketReceiver?) { io.setReceiver(receiver) }
    func abortAudio() { disconnect() }

    func disconnect() {
        let previous = session
        let notify = isConnected || connecting
        session = UUID(); isConnected = false; connecting = false; audioIsOpen = false; supportsAudio = false
        io.disconnect(id: previous)
        if notify { onDisconnect?(nil); onAudioClose?(nil) }
    }

    func waitForPendingIO() async { await io.waitForPendingIO() }
}
