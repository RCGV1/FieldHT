import Foundation
import FieldHTProtocol

@MainActor
public protocol MacControlTransport: AnyObject {
    var isConnected: Bool { get }
    var onData: ((Data) -> Void)? { get set }
    var onDisconnect: ((Error?) -> Void)? { get set }
    func send(_ data: Data) async throws
    func disconnect()
}

/// Serializes requests because the radio does not provide transaction identifiers.
@MainActor
public final class MacCommandClient {
    public enum TimeoutBehavior { case disconnect, quarantineCommand }
    private struct Request {
        let id: UUID
        let command: BasicCommand
        let body: Data
        let timeoutBehavior: TimeoutBehavior
        let continuation: CheckedContinuation<Data, Error>
    }
    private let transport: MacControlTransport
    private let timeout: Duration
    private var framer = GAIAFramer()
    private var queue = [Request]()
    private var current: Request?
    private var reply: Result<Data, Error>?
    private var didWrite = false
    private var deadline: Task<Void, Never>?
    private var writeTask: Task<Void, Never>?
    private var quarantined = Set<BasicCommand>()
    public var onEvent: ((ProtocolMessage) -> Void)?
    public var onDisconnect: ((Error?) -> Void)?

    public init(transport: MacControlTransport, timeout: Duration = .seconds(5)) {
        self.transport = transport
        self.timeout = timeout
        transport.onData = { [weak self] in self?.receive($0) }
        transport.onDisconnect = { [weak self] error in
            self?.reset(error: error ?? MacRadioError.notConnected)
            self?.onDisconnect?(error)
        }
    }

    public func request(_ command: BasicCommand, body: Data = Data(), timeoutBehavior: TimeoutBehavior = .disconnect) async throws -> Data {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                guard transport.isConnected else {
                    continuation.resume(throwing: MacRadioError.notConnected)
                    return
                }
                guard !quarantined.contains(command) else { continuation.resume(throwing: MacRadioError.timedOut); return }
                queue.append(Request(id: id, command: command, body: body, timeoutBehavior: timeoutBehavior, continuation: continuation))
                startNext()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id) }
        }
    }

    public func reset(error: Error = MacRadioError.notConnected) {
        deadline?.cancel(); deadline = nil
        writeTask?.cancel(); writeTask = nil
        let pending = current.map { [$0] } ?? []
        let waiting = queue
        current = nil
        reply = nil; didWrite = false
        queue.removeAll()
        framer = GAIAFramer()
        quarantined.removeAll()
        for item in pending + waiting { item.continuation.resume(throwing: error) }
    }

    private func cancel(_ id: UUID) {
        if let index = queue.firstIndex(where: { $0.id == id }) {
            queue.remove(at: index).continuation.resume(throwing: CancellationError())
        } else if current?.id == id {
            // A late reply cannot be correlated after cancellation; discard this connection.
            reset(error: CancellationError())
            transport.disconnect()
        }
    }

    private func startNext() {
        guard current == nil, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        current = next
        reply = nil; didWrite = false
        deadline = Task { [weak self, timeout] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, self.current?.id == next.id else { return }
            if self.didWrite, next.timeoutBehavior == .quarantineCommand {
                // Never reuse this command on this connection: a late reply has no transaction ID.
                self.quarantined.insert(next.command)
                self.current = nil; self.reply = nil; self.didWrite = false; self.writeTask = nil
                let matching = self.queue.filter { $0.command == next.command }
                self.queue.removeAll { $0.command == next.command }
                for item in [next] + matching { item.continuation.resume(throwing: MacRadioError.timedOut) }
                self.startNext()
            } else {
                self.reset(error: MacRadioError.timedOut)
                self.transport.disconnect()
            }
        }
        writeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let command = ProtocolEncoder.encodeMessage(commandGroup: .basic, command: next.command.rawValue, body: next.body)
                try await self.transport.send(GAIAFramer.encode(command))
                guard self.current?.id == next.id else { return }
                self.didWrite = true
                self.finishIfReady()
            } catch {
                guard self.current?.id == next.id else { return }
                self.reset(error: error)
                self.transport.disconnect()
            }
        }
    }

    private func receive(_ data: Data) {
        for packet in framer.append(data) {
            guard let message = try? ProtocolDecoder.decodeMessage(packet) else { continue }
            guard message.isReply else { onEvent?(message); continue }
            guard message.commandGroup == .basic, let request = current,
                  message.command == request.command.rawValue else { continue }
            guard reply == nil else { continue }
            if let status = message.body.first {
                if status == 0 { reply = .success(Data(message.body.dropFirst())) }
                else { reply = .failure(MacRadioError.rejected(Int(status))) }
            } else { reply = .failure(MacRadioError.invalidPacket) }
            finishIfReady()
        }
    }

    private func finishIfReady() {
        guard didWrite, let result = reply, let request = current else { return }
        current = nil; reply = nil; didWrite = false
        deadline?.cancel(); deadline = nil
        writeTask = nil
        request.continuation.resume(with: result)
        startNext()
    }
}
