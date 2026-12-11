import Foundation

public typealias AudioPacketSender = @Sendable (Data) async throws -> Void
public typealias AudioPacketReceiver = @Sendable (Data) -> Void

public struct AudioTransmissionOutcome: @unchecked Sendable {
    public var streamError: Error?
    public var releaseError: Error?
}

/// Bounded audio delivery and the release marker run independently of the UI executor.
public final class AudioTransmission: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var failure: Error?
    private let stream: AsyncThrowingStream<Data, Error>?
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation?
    private let packets: [Data]?
    private let prerollPackets: Int
    private let inputTimeout: Duration
    private var lastPacketAt = ContinuousClock.now

    public init(capacity: Int = 24, prerollPackets: Int = 4, inputTimeout: Duration = .seconds(2)) {
        let pair = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .bufferingOldest(max(1, capacity)))
        stream = pair.stream; continuation = pair.continuation; packets = nil
        self.prerollPackets = max(1, prerollPackets)
        self.inputTimeout = inputTimeout
    }
    public init(packets: [Data]) {
        self.packets = packets; stream = nil; continuation = nil; prerollPackets = 0; inputTimeout = .seconds(2)
    }

    @discardableResult public func enqueue(_ packet: Data) -> Bool {
        guard !isStopped, let continuation else { return false }
        lock.lock(); lastPacketAt = .now; lock.unlock()
        switch continuation.yield(packet) {
        case .enqueued: return true
        case .dropped:
            cancel(error: MacRadioError.transport("Bluetooth audio fell behind. Transmission stopped rather than sending a delayed microphone stream."))
            return false
        case .terminated: return false
        @unknown default: return false
        }
    }
    public func cancel(error: Error? = nil) {
        lock.lock()
        stopped = true
        if failure == nil { failure = error }
        lock.unlock()
        continuation?.finish()
    }
    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    private var streamFailure: Error? { lock.lock(); defer { lock.unlock() }; return failure }
    private var inputStalled: Bool {
        lock.lock(); defer { lock.unlock() }; return ContinuousClock.now - lastPacketAt >= inputTimeout
    }

    public func run(sender: @escaping AudioPacketSender, timeLimit: Duration) async -> AudioTransmissionOutcome {
        await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) { [self] in
                var outcome = AudioTransmissionOutcome()
                do {
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        group.addTask { try await self.deliver(sender: sender) }
                        group.addTask { try await Task.sleep(for: timeLimit); self.cancel() }
                        if stream != nil {
                            group.addTask {
                                while !self.isStopped {
                                    try await Task.sleep(for: min(self.inputTimeout, .milliseconds(100)))
                                    if self.inputStalled {
                                        self.cancel(error: MacRadioError.transport("Microphone audio stopped arriving."))
                                        return
                                    }
                                }
                            }
                        }
                        do { _ = try await group.next(); group.cancelAll() }
                        catch { group.cancelAll(); throw error }
                    }
                } catch is CancellationError { }
                catch { outcome.streamError = error }
                outcome.streamError = outcome.streamError ?? streamFailure
                cancel()
                // Cancellation must never cancel the release write itself.
                do { try await Task.detached { try await sender(RadioAudioFramer.endTransmission) }.value }
                catch { outcome.releaseError = error }
                return outcome
            }.value
        } onCancel: { self.cancel() }
    }

    private func deliver(sender: @escaping AudioPacketSender) async throws {
        let clock = ContinuousClock()
        var started: ContinuousClock.Instant?
        var sent = 0
        func write(_ packet: Data) async throws {
            guard !isStopped else { return }
            try Task.checkCancellation()
            if started == nil { started = clock.now }
            try await sender(packet)
            sent += 1
            let target = started!.advanced(by: .milliseconds(max(0, sent * 24 - 96)))
            if clock.now < target { try await clock.sleep(until: target) }
        }
        if let packets {
            for packet in packets {
                guard !isStopped else { return }
                try await write(packet)
            }
            if !isStopped { try await Task.sleep(for: .milliseconds(120)) }
        } else if let stream {
            var lead = [Data]()
            var primed = false
            for try await packet in stream {
                guard !isStopped else { return }
                if !primed {
                    lead.append(packet)
                    if lead.count < prerollPackets { continue }
                    primed = true
                    for buffered in lead { try await write(buffered) }
                    lead.removeAll()
                } else { try await write(packet) }
            }
        }
    }
}
