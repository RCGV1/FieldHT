import Foundation
@preconcurrency import IOBluetooth
import FieldHTMacCore

/// Native Bluetooth work never depends on the UI run loop being serviced.
final class RadioBluetoothIO: @unchecked Sendable {
    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    }
    static let audioUUID = IOBluetoothSDPUUID(data: Data([0x39, 0x14, 0x43, 0x15, 0x32, 0xfa, 0x40, 0xdb,
                                                        0x85, 0xed, 0xfb, 0xfe, 0xba, 0x2d, 0x86, 0xe6]))
    private final class Query: NSObject {
        let complete: (IOReturn) -> Void
        init(_ complete: @escaping (IOReturn) -> Void) { self.complete = complete }
        @objc func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) { complete(status) }
    }
    private let loop = BluetoothRunLoop.shared
    private lazy var control = RadioRFCOMMEndpoint(loop: loop)
    private lazy var audio = RadioRFCOMMEndpoint(loop: loop)
    private var device: IOBluetoothDevice?
    private var session = UUID()
    private var connected = false
    private var closing = false
    private var query: Query?
    private var retiredQueries = [Query]()
    private var queryTimer: Timer?
    private var connecting: ((Result<Bool, Error>) -> Void)?
    private var receiver: AudioPacketReceiver?
    var onControlData: (@Sendable (UUID, Data) -> Void)?
    var onDisconnect: (@Sendable (UUID, Error?) -> Void)?
    var onAudioClose: (@Sendable (UUID, Error?) -> Void)?

    init() {
        loop.execute { [self] in
            control.onData = { [weak self] bytes in guard let self else { return }; self.onControlData?(self.session, bytes) }
            audio.onData = { [weak self] bytes in self?.receiver?(bytes) }
            control.onClose = { [weak self] error in
                guard let self, !self.closing else { return }
                let notify = self.connected
                self.connected = false
                self.audio.close(error: error)
                if notify { self.onDisconnect?(self.session, error) }
            }
            audio.onClose = { [weak self] error in
                guard let self, !self.closing, self.connected else { return }
                self.onAudioClose?(self.session, error)
            }
        }
    }

    func setReceiver(_ receiver: AudioPacketReceiver?) { loop.execute { self.receiver = receiver } }

    func connect(address: String, id: UUID) async throws -> Bool {
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                loop.execute {
                    guard !cancellation.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                    self.close(notify: false)
                    self.session = id
                    self.connecting = { continuation.resume(with: $0) }
                    guard let host = IOBluetoothHostController.default(), host.powerState == kBluetoothHCIPowerStateON else {
                        self.finishConnect(.failure(MacRadioError.unsupported("Turn on Bluetooth in System Settings."))); return
                    }
                    guard let device = IOBluetoothDevice(addressString: address) else {
                        self.finishConnect(.failure(MacRadioError.notConnected)); return
                    }
                    self.device = device
                    if self.channelID(for: IOBluetoothSDPUUID(uuid16: 0x1101)) != nil {
                        self.openControl(refreshOnFailure: true)
                    } else { self.discover() }
                }
            }
        } onCancel: {
            cancellation.cancel()
            self.loop.execute { if self.session == id { self.close(notify: false) } }
        }
    }

    private func channelID(for uuid: IOBluetoothSDPUUID) -> BluetoothRFCOMMChannelID? {
        var id: BluetoothRFCOMMChannelID = 0
        guard let record = device?.getServiceRecord(for: uuid), record.getRFCOMMChannelID(&id) == kIOReturnSuccess,
              (1...30).contains(id) else { return nil }
        return id
    }

    private func discover() {
        guard let device else { finishConnect(.failure(MacRadioError.notConnected)); return }
        let id = session
        let request = Query { [weak self] status in
            self?.loop.execute { [weak self] in
                guard let self, self.session == id, self.query != nil else { return }
                self.queryTimer?.invalidate(); self.queryTimer = nil
                self.query = nil
                if status == kIOReturnSuccess { self.openControl(refreshOnFailure: false) }
                else { self.finishConnect(.failure(MacRadioError.transport("Radio service discovery failed (\(status))."))) }
            }
        }
        query = request
        let result = device.performSDPQuery(request)
        guard result == kIOReturnSuccess else {
            query = nil
            finishConnect(.failure(MacRadioError.transport("Could not start radio service discovery (\(result))."))); return
        }
        queryTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            guard let self, self.session == id else { return }
            self.finishConnect(.failure(MacRadioError.transport("Radio service discovery timed out. Check that the radio is on and in range.")))
        }
    }

    private func openControl(refreshOnFailure: Bool) {
        guard let device, let channel = channelID(for: IOBluetoothSDPUUID(uuid16: 0x1101)) else {
            finishConnect(.failure(MacRadioError.unsupported("The radio's serial control service is unavailable. Put the radio in Bluetooth pairing mode and pair it in System Settings."))); return
        }
        let id = session
        control.open(device: device, channelID: channel, audio: false) { [weak self] result in
            guard let self, self.session == id, self.connecting != nil else { return }
            switch result {
            case .success:
                self.connected = true
                self.finishConnect(.success(self.channelID(for: Self.audioUUID) != nil))
            case .failure(let error):
                if refreshOnFailure { self.discover() }
                else { self.finishConnect(.failure(error)) }
            }
        }
    }

    private func finishConnect(_ result: Result<Bool, Error>) {
        queryTimer?.invalidate(); queryTimer = nil
        if let query { retiredQueries.append(query); self.query = nil }
        if retiredQueries.count > 8 { retiredQueries.removeFirst(retiredQueries.count - 8) }
        let callback = connecting; connecting = nil
        if case .failure = result {
            closing = true; audio.close(); control.close(); closing = false
            connected = false; device = nil
        }
        callback?(result)
    }

    func openAudio(id: UUID) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            loop.execute { self.attemptAudio(id: id, attempt: 0, completion: { continuation.resume(with: $0) }) }
        }
    }

    private func attemptAudio(id: UUID, attempt: Int, completion: @escaping (Result<Void, Error>) -> Void) {
        guard session == id, connected, let device, let audioID = channelID(for: Self.audioUUID) else {
            completion(.failure(MacRadioError.notConnected)); return
        }
        guard audioID != control.channel?.getID() else {
            completion(.failure(MacRadioError.unsupported("Audio and control resolve to the same Bluetooth channel. Re-pair the radio to refresh its services."))); return
        }
        audio.open(device: device, channelID: audioID, audio: true) { [weak self] result in
            guard let self else { completion(.failure(MacRadioError.notConnected)); return }
            if case .failure = result, attempt < 2, self.session == id, self.connected {
                _ = Timer.scheduledTimer(withTimeInterval: 0.35 * Double(attempt + 1), repeats: false) { [weak self] _ in
                    guard let self else { completion(.failure(MacRadioError.notConnected)); return }
                    self.attemptAudio(id: id, attempt: attempt + 1, completion: completion)
                }
            } else { completion(result) }
        }
    }

    func send(_ bytes: Data, audio: Bool, id: UUID) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            loop.execute {
                guard self.session == id, self.connected else { continuation.resume(throwing: MacRadioError.notConnected); return }
                (audio ? self.audio : self.control).send(bytes) { continuation.resume(with: $0) }
            }
        }
    }

    func disconnect(id: UUID) { loop.execute { if self.session == id { self.close(notify: false) } } }

    func waitForPendingIO() async {
        await withCheckedContinuation { continuation in
            loop.execute { continuation.resume() }
        }
    }

    private func close(notify: Bool) {
        let wasConnected = connected
        let callback = connecting; connecting = nil
        queryTimer?.invalidate(); queryTimer = nil
        if let query { retiredQueries.append(query); self.query = nil }
        if retiredQueries.count > 8 { retiredQueries.removeFirst(retiredQueries.count - 8) }
        closing = true; connected = false
        audio.close(); control.close(); device = nil
        closing = false
        callback?(.failure(CancellationError()))
        if notify, wasConnected { onDisconnect?(session, nil) }
    }
}
