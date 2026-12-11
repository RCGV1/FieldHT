import Foundation
import Observation
import FieldHTMacCore

@MainActor
protocol MacFirmwareTransport: AnyObject {
    var onData: ((Data) -> Void)? { get set }
    var onDisconnect: ((Error?) -> Void)? { get set }
    var isConnected: Bool { get }
    func connect(address: String) async throws
    func send(_ data: Data) async throws
    func disconnect()
}

extension ClassicRadioTransport: MacFirmwareTransport {}

enum MacFirmwareFlashError: LocalizedError {
    case busy
    case timeout
    case disconnected
    case invalidReply
    case invalidPhase
    case stageTimeout(String)
    case writeFailed(FirmwareControlCommand, String)
    case recoveryConnection(String)
    case recoveryHandshake(String)
    case recoveryVerification(String)

    var errorDescription: String? {
        switch self {
        case .busy: "A firmware update is already running."
        case .timeout: "The radio did not answer the firmware update request in time."
        case .disconnected: "The radio disconnected before the expected reboot."
        case .invalidReply: "The radio returned an unexpected firmware update response."
        case .invalidPhase: "The firmware update is not at the expected stage."
        case .stageTimeout(let step): "Firmware staging timed out at \(step)."
        case .writeFailed(let command, let detail): "Could not send firmware command \(command.rawValue): \(detail)"
        case .recoveryConnection(let detail): "Could not reconnect to the radio for trial recovery: \(detail)"
        case .recoveryHandshake(let detail): "Could not open the firmware control link during trial recovery: \(detail)"
        case .recoveryVerification(let detail): "Could not verify trial state 3 for this image: \(detail)"
        }
    }
}

@MainActor @Observable
final class MacFirmwareFlasher {
    enum Phase: Equatable {
        case idle, connecting, transferring, awaitingActivation, rebooting
        case awaitingReconnect, reconnecting, awaitingFinalization, finalizing, completionUnconfirmed, completed, failed
    }

    private(set) var phase: Phase = .idle
    private(set) var message = "Choose an image and a paired radio."
    private(set) var bytesSent = 0
    private(set) var imageBytes = 0
    private(set) var error: String?

    private let transport: any MacFirmwareTransport
    private let rebootDisconnectTimeout: TimeInterval
    private let responseTimeout: TimeInterval
    private var driver: FirmwareUpdateDriver?
    private var image: FirmwareImage?
    private var radioAddress: String?
    private var frames = [FirmwareControlFrame]()
    private var stream = FirmwareControlStream()
    private var rawReceivedBytes = 0
    private var syncReceivedBaseline = 0
    private var syncFrameSummaries = [String]()
    private var syncTracking = false
    private var frameWaiter: (id: UUID, continuation: CheckedContinuation<FirmwareControlFrame, Error>)?
    private var frameTimeoutTask: Task<Void, Never>?
    private var disconnectWaiter: CheckedContinuation<Void, Error>?
    private var expectedReboot = false
    private var operationID = UUID()

    convenience init() {
        self.init(transport: ClassicRadioTransport())
    }

    init(transport: any MacFirmwareTransport, rebootDisconnectTimeout: TimeInterval = 45,
         responseTimeout: TimeInterval = 30) {
        self.transport = transport
        self.rebootDisconnectTimeout = rebootDisconnectTimeout
        self.responseTimeout = responseTimeout
        transport.onData = { [weak self] bytes in self?.receive(bytes) }
        transport.onDisconnect = { [weak self] error in self?.disconnected(error) }
    }

    func probeLink(on radio: PairedRadio) async throws {
        guard [.idle, .completed, .failed].contains(phase) else { throw MacFirmwareFlashError.busy }
        resetConnection()
        driver = FirmwareUpdateDriver(image: try FirmwareImage(data: Data([0])), policy: .validationOnly)
        error = nil
        phase = .connecting
        message = "Checking the firmware control link..."
        do {
            try await connectWithRetry(address: radio.id)
            try await openVMConnection()
            try await send(FirmwareControlFrame(command: .disconnect))
            try? await waitForControlReply(.disconnect, seconds: 2)
            phase = .idle
            transport.disconnect()
            resetConnection()
            driver = nil
            error = nil
            message = "Firmware control link is available. No image was transferred."
        } catch {
            await fail(error, abort: false)
            throw error
        }
    }

    func stage(_ prepared: PreparedMacFirmware, on radio: PairedRadio) async throws {
        guard [.idle, .completed, .failed].contains(phase) else { throw MacFirmwareFlashError.busy }
        operationID = UUID()
        let operationID = operationID
        resetConnection()
        let token = FirmwareUpdateDriver(image: prepared.image, policy: .trialBoot)
        driver = token
        image = prepared.image
        radioAddress = radio.id
        imageBytes = prepared.image.data.count
        bytesSent = 0
        error = nil
        phase = .connecting
        message = "Connecting to \(radio.name)..."
        do {
            try await connectWithRetry(address: radio.id)
            try await openVMConnection()
            guard var driver else { throw MacFirmwareFlashError.invalidPhase }
            syncReceivedBaseline = rawReceivedBytes
            syncFrameSummaries.removeAll()
            syncTracking = true
            try await send(driver.beginUpdate())
            self.driver = driver
            phase = .transferring
            message = "Waiting for firmware image sync..."
            try await pump(until: .awaitingTransferConfirmation)
            phase = .awaitingActivation
            message = "Image validated by radio. Activate trial firmware when ready."
        } catch {
            let failure: Error
            if case MacFirmwareFlashError.timeout = error {
                let step: String
                switch driver?.state {
                case .awaitingSync:
                    step = "image sync; \(syncResponseSummary) and no firmware blocks were requested"
                case .awaitingStart: step = "update start confirmation"
                case .transferring: step = "firmware block request after \(bytesSent) bytes"
                case .awaitingValidation: step = "image validation"
                default: step = "an unknown update step"
                }
                failure = MacFirmwareFlashError.stageTimeout(step)
            } else { failure = error }
            if operationID == self.operationID { await fail(failure, abort: true) }
            throw failure
        }
    }

    func activateTrial() async throws {
        guard phase == .awaitingActivation, var driver else { throw MacFirmwareFlashError.invalidPhase }
        phase = .rebooting
        message = "Activating trial image; waiting for radio reboot..."
        do {
            let confirmation = try driver.confirmTransfer()
            self.driver = driver
            expectedReboot = true
            try await send(confirmation)
        } catch {
            expectedReboot = false
            await fail(error, abort: false)
            throw error
        }
        let disconnectObserved: Bool
        do {
            try await waitForDisconnect(seconds: rebootDisconnectTimeout)
            disconnectObserved = true
        } catch MacFirmwareFlashError.timeout {
            disconnectObserved = false
        } catch {
            expectedReboot = false
            throw error
        }
        transport.disconnect()
        expectedReboot = false
        self.driver?.connectionLost()
        phase = .awaitingReconnect
        message = disconnectObserved
            ? "Radio disconnected after activation. Reconnect to verify trial state 3."
            : "No reboot disconnect was observed. Reconnect to check whether the radio entered trial state 3."
    }

    func reconnectTrial() async throws {
        guard phase == .awaitingReconnect, let radioAddress, let image else { throw MacFirmwareFlashError.invalidPhase }
        phase = .reconnecting
        message = "Reconnecting to trial firmware..."
        error = nil
        do {
            resetConnection()
            driver = FirmwareUpdateDriver(resumingTrialImage: image)
            do { try await connectWithRetry(address: radioAddress) }
            catch { throw MacFirmwareFlashError.recoveryConnection(error.localizedDescription) }
            do { try await openVMConnection() }
            catch { throw MacFirmwareFlashError.recoveryHandshake(error.localizedDescription) }
            do {
                guard var driver else { throw MacFirmwareFlashError.invalidPhase }
                syncReceivedBaseline = rawReceivedBytes
                syncFrameSummaries.removeAll()
                syncTracking = true
                try await send(driver.resumeAfterReconnect())
                self.driver = driver
                try await pump(until: .awaitingCommitConfirmation)
            } catch MacFirmwareFlashError.timeout {
                let step: String
                switch driver?.state {
                case .awaitingSync:
                    step = "The radio did not answer the image-specific sync request; \(syncResponseSummary)."
                case .awaitingStart: step = "The radio did not answer the trial start request."
                default: step = "The radio stopped answering during trial verification."
                }
                throw MacFirmwareFlashError.recoveryVerification(step)
            } catch { throw MacFirmwareFlashError.recoveryVerification(error.localizedDescription) }
            phase = .awaitingFinalization
            message = "Radio reports trial state 3. Finalize to make this image permanent."
        } catch {
            transport.disconnect()
            resetConnection()
            driver = FirmwareUpdateDriver(resumingTrialImage: image)
            phase = .awaitingReconnect
            self.error = error.localizedDescription
            message = "Trial state not verified. Check the error below, then retry Reconnect After Reboot."
            throw error
        }
    }

    func resumeTrial(_ prepared: PreparedMacFirmware, on radio: PairedRadio) async throws {
        guard [.idle, .completed, .failed].contains(phase) else { throw MacFirmwareFlashError.busy }
        resetConnection()
        image = prepared.image
        radioAddress = radio.id
        imageBytes = prepared.image.data.count
        bytesSent = 0
        driver = FirmwareUpdateDriver(resumingTrialImage: prepared.image)
        phase = .awaitingReconnect
        error = nil
        try await reconnectTrial()
    }

    func finalize() async throws {
        guard phase == .awaitingFinalization, var driver else { throw MacFirmwareFlashError.invalidPhase }
        phase = .finalizing
        message = "Waiting for permanent-install confirmation..."
        do {
            try await send(driver.confirmCommit())
            self.driver = driver
            try await pump(until: .completed)
            phase = .completed
            message = "Firmware update completed. Reconnect in FieldHT to read the new version."
            transport.disconnect()
        } catch {
            transport.disconnect()
            resetConnection()
            phase = .completionUnconfirmed
            self.error = error.localizedDescription
            message = "Final confirmation was not received. Check the installed version before starting another update."
            throw error
        }
    }

    func abort() async {
        operationID = UUID()
        if phase != .completionUnconfirmed { await bestEffortAbort() }
        transport.disconnect()
        resetConnection()
        driver = nil
        image = nil
        radioAddress = nil
        phase = .idle
        error = nil
        message = "Update session stopped."
    }

    private func openVMConnection() async throws {
        guard var driver else { throw MacFirmwareFlashError.invalidPhase }
        let outgoing = try driver.connectionFrames()
        self.driver = driver
        for frame in outgoing { try await send(frame) }
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let frame = try await nextFrame(seconds: min(5, max(0.1, deadline.timeIntervalSinceNow)))
            guard var current = self.driver else { throw MacFirmwareFlashError.invalidPhase }
            let replies = try current.receive(frame)
            self.driver = current
            for reply in replies { try await send(reply) }
            if frame.command == .connect && frame.isReply { return }
        }
        throw MacFirmwareFlashError.timeout
    }

    private func connectWithRetry(address: String) async throws {
        for attempt in 0..<2 {
            try Task.checkCancellation()
            do {
                try await transport.connect(address: address)
                return
            } catch {
                transport.disconnect()
                if attempt == 1 { throw error }
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func pump(until target: FirmwareUpdateSession.State) async throws {
        while driver?.state != target {
            try Task.checkCancellation()
            let timeout: TimeInterval = driver?.state == .awaitingValidation ? 180 : responseTimeout
            let frame = try await nextFrame(seconds: timeout)
            guard var driver else { throw MacFirmwareFlashError.invalidPhase }
            let previousState = driver.state
            let outgoing = try driver.receive(frame)
            self.driver = driver
            for item in outgoing { try await send(item) }
            if phase == .transferring && driver.state != previousState {
                switch driver.state {
                case .awaitingStart: message = "Image sync accepted; waiting for update start..."
                case .transferring: message = "Waiting for firmware block requests..."
                case .awaitingValidation: message = "Waiting for firmware image validation..."
                default: break
                }
            }
        }
    }

    private func send(_ frame: FirmwareControlFrame) async throws {
        try Task.checkCancellation()
        do { try await transport.send(frame.encoded) }
        catch { throw MacFirmwareFlashError.writeFailed(frame.command, error.localizedDescription) }
        if frame.command == .control,
           let packet = try? VMUpdatePacket(encoded: frame.payload), packet.command == .data {
            bytesSent += max(0, packet.payload.count - 1)
            message = "Sent \(bytesSent.formatted()) of \(imageBytes.formatted()) image bytes..."
        }
    }

    private func receive(_ bytes: Data) {
        rawReceivedBytes += bytes.count
        do {
            for frame in try stream.append(bytes) {
                if syncTracking && syncFrameSummaries.count < 4 {
                    syncFrameSummaries.append("\(frame.command)\(frame.isReply ? " reply" : " event") status=\(frame.payload.first.map(String.init) ?? "none")")
                }
                if let waiter = frameWaiter {
                    frameWaiter = nil
                    frameTimeoutTask?.cancel(); frameTimeoutTask = nil
                    waiter.continuation.resume(returning: frame)
                } else {
                    frames.append(frame)
                }
            }
        } catch {
            let prefix = bytes.prefix(16).map { String(format: "%02x", $0) }.joined()
            NSLog("FieldHT firmware RX parse failed: count=%ld prefix=%@ error=%@",
                  bytes.count, prefix, error.localizedDescription)
            if let waiter = frameWaiter {
                frameWaiter = nil
                frameTimeoutTask?.cancel(); frameTimeoutTask = nil
                waiter.continuation.resume(throwing: error)
            } else {
                self.error = error.localizedDescription
            }
        }
    }

    private func disconnected(_ error: Error?) {
        if let waiter = disconnectWaiter {
            disconnectWaiter = nil
            waiter.resume(returning: ())
        }
        if let waiter = frameWaiter {
            frameWaiter = nil
            frameTimeoutTask?.cancel(); frameTimeoutTask = nil
            waiter.continuation.resume(throwing: MacFirmwareFlashError.disconnected)
        }
        if !expectedReboot && phase != .idle && phase != .completed && phase != .awaitingReconnect {
            self.error = error?.localizedDescription ?? MacFirmwareFlashError.disconnected.localizedDescription
        }
    }

    private func nextFrame(seconds: TimeInterval) async throws -> FirmwareControlFrame {
        if !frames.isEmpty { return frames.removeFirst() }
        guard transport.isConnected else { throw MacFirmwareFlashError.disconnected }
        let id = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            frameWaiter = (id, continuation)
            frameTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled, let self, self.frameWaiter?.id == id else { return }
                self.frameWaiter = nil
                self.frameTimeoutTask = nil
                continuation.resume(throwing: MacFirmwareFlashError.timeout)
            }
        }
    }

    private func waitForDisconnect(seconds: TimeInterval) async throws {
        if !transport.isConnected { return }
        try await withCheckedThrowingContinuation { continuation in
            disconnectWaiter = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard let self, self.disconnectWaiter != nil else { return }
                self.disconnectWaiter = nil
                continuation.resume(throwing: MacFirmwareFlashError.timeout)
            }
        }
    }

    private func resetConnection() {
        frames.removeAll()
        stream = FirmwareControlStream()
        rawReceivedBytes = 0
        syncReceivedBaseline = 0
        syncFrameSummaries.removeAll()
        syncTracking = false
        frameTimeoutTask?.cancel(); frameTimeoutTask = nil
        if let waiter = frameWaiter {
            frameWaiter = nil
            waiter.continuation.resume(throwing: CancellationError())
        }
        if let waiter = disconnectWaiter {
            disconnectWaiter = nil
            waiter.resume(throwing: CancellationError())
        }
    }

    private func fail(_ error: Error, abort shouldAbort: Bool) async {
        if shouldAbort { await bestEffortAbort() }
        transport.disconnect()
        phase = .failed
        self.error = error.localizedDescription
        message = "Update paused: \(error.localizedDescription)"
    }

    private func bestEffortAbort() async {
        guard var driver, transport.isConnected, let frame = try? driver.abort() else { return }
        self.driver = driver
        guard (try? await send(frame)) != nil else { return }
        try? await waitForVMReply(.abortConfirmation, seconds: 2)
    }

    private func waitForControlReply(_ command: FirmwareControlCommand, seconds: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let frame = try await nextFrame(seconds: max(0.01, deadline.timeIntervalSinceNow))
            guard frame.command == command, frame.isReply else { continue }
            guard frame.payload == Data([0]) else { throw MacFirmwareFlashError.invalidReply }
            return
        }
        throw MacFirmwareFlashError.timeout
    }

    private func waitForVMReply(_ command: VMUpdateCommand, seconds: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let frame = try await nextFrame(seconds: max(0.01, deadline.timeIntervalSinceNow))
            guard frame.command == .eventNotification,
                  frame.payload.first == FirmwareUpdateDriver.vmuNotification,
                  let packet = try? VMUpdatePacket(encoded: Data(frame.payload.dropFirst())),
                  packet.command == command else { continue }
            return
        }
        throw MacFirmwareFlashError.timeout
    }

    #if DEBUG
    var hasPendingFrameTimeout: Bool { frameTimeoutTask != nil }
    #endif

    private var syncResponseSummary: String {
        let byteCount = rawReceivedBytes - syncReceivedBaseline
        let detail = syncFrameSummaries.isEmpty ? "no complete control frame" : syncFrameSummaries.joined(separator: ", ")
        return "\(byteCount) RFCOMM bytes arrived after SYNC (\(detail))"
    }
}
