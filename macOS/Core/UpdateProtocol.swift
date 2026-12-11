import CryptoKit
import Foundation

public enum FirmwareUpdateError: LocalizedError, Equatable {
    case emptyImage
    case malformedPacket
    case unknownCommand(UInt8)
    case malformedDataRequest
    case invalidRequestedBlockSize
    case unexpectedPacket
    case confirmationUnavailable
    case deviceReportedError(UInt16)
    case imageMismatch
    case invalidResumePoint
    case unexpectedTrialResumeState(UInt8)
    case invalidTransferOffset
    case policyProhibitsActivation
    case unsupportedValidationReply
    case malformedControlFrame
    case unsupportedControlCommand(UInt16)
    case invalidControlChecksum
    case payloadTooLarge

    public var errorDescription: String? {
        switch self {
        case .emptyImage:
            return "The firmware image is empty."
        case .malformedPacket:
            return "The firmware update packet is malformed."
        case .unknownCommand(let value):
            return "The firmware update command \(value) is not supported."
        case .malformedDataRequest:
            return "The radio sent an invalid firmware data request."
        case .invalidRequestedBlockSize:
            return "The radio requested an invalid firmware block size."
        case .unexpectedPacket:
            return "The radio sent a firmware update packet out of sequence."
        case .confirmationUnavailable:
            return "That firmware update confirmation is not available yet."
        case .deviceReportedError(let code):
            return "The radio reported firmware update error \(code)."
        case .imageMismatch:
            return "The radio's update identifier does not match this image."
        case .invalidResumePoint:
            return "This resume point is not safe for the current update phase."
        case .unexpectedTrialResumeState(let state):
            return "Radio reported update state \(state), not trial state 3. Do not finalize this image."
        case .invalidTransferOffset:
            return "The requested firmware offset is outside the remaining image."
        case .policyProhibitsActivation:
            return "Validation-only mode cannot activate or commit firmware."
        case .unsupportedValidationReply:
            return "Validation status/backoff format is unverified; stop rather than guessing a retry delay."
        case .malformedControlFrame:
            return "The firmware control frame is malformed."
        case .unsupportedControlCommand(let value):
            return "The firmware control command \(value) is not supported."
        case .invalidControlChecksum:
            return "The firmware control frame checksum is invalid."
        case .payloadTooLarge:
            return "The firmware control payload is too large."
        }
    }
}

public struct FirmwareImage: Equatable {
    public let data: Data
    public let md5: Data

    public init(data: Data) throws {
        guard !data.isEmpty else {
            throw FirmwareUpdateError.emptyImage
        }
        self.data = data
        md5 = Data(Insecure.MD5.hash(data: data))
    }

    public var md5Hex: String {
        md5.map { String(format: "%02x", $0) }.joined()
    }

    public var syncIdentifier: Data {
        Data(md5.suffix(4))
    }
}

public enum VMUpdateCommand: UInt8, Equatable {
    case startRequest = 1
    case startConfirmation = 2
    case dataBytesRequest = 3
    case data = 4
    case abortRequest = 7
    case abortConfirmation = 8
    case transferComplete = 11
    case transferCompleteResponse = 12
    case updateInProgressResponse = 14
    case commitRequest = 15
    case commitConfirmation = 16
    case error = 17
    case complete = 18
    case syncRequest = 19
    case syncConfirmation = 20
    case startDataRequest = 21
    case validationDoneRequest = 22
    case validationDoneConfirmation = 23
    case eraseSQIFRequest = 29
    case eraseSQIFConfirmation = 30
}

public enum FirmwareUpdateResumePoint: UInt8, Equatable {
    case dataTransfer
    case validation
    case transferComplete
    case inProgress
    case commit
}

public struct VMUpdatePacket: Equatable {
    public let command: VMUpdateCommand
    public let payload: Data

    public init(command: VMUpdateCommand, payload: Data = Data()) {
        self.command = command
        self.payload = payload
    }

    public init(encoded: Data) throws {
        guard encoded.count >= 3 else {
            throw FirmwareUpdateError.malformedPacket
        }
        guard let command = VMUpdateCommand(rawValue: encoded[encoded.startIndex]) else {
            throw FirmwareUpdateError.unknownCommand(encoded[encoded.startIndex])
        }
        let length = (Int(encoded[encoded.startIndex + 1]) << 8) | Int(encoded[encoded.startIndex + 2])
        guard encoded.count == length + 3 else {
            throw FirmwareUpdateError.malformedPacket
        }
        self.command = command
        payload = Data(encoded.dropFirst(3))
    }

    public var encoded: Data {
        get throws {
            guard payload.count <= Int(UInt16.max) else { throw FirmwareUpdateError.payloadTooLarge }
            var packet = Data([command.rawValue, UInt8((payload.count >> 8) & 0xFF), UInt8(payload.count & 0xFF)])
            packet.append(payload)
            return packet
        }
    }
}

public struct FirmwareDataRequest: Equatable {
    public let maxBytes: Int
    public let resumeAdvance: Int

    public init(maxBytes: Int, resumeAdvance: Int) {
        self.maxBytes = maxBytes
        self.resumeAdvance = resumeAdvance
    }

    public init(payload: Data) throws {
        guard payload.count == 8 else {
            throw FirmwareUpdateError.malformedDataRequest
        }
        maxBytes = Self.readUInt32(payload, at: 0)
        resumeAdvance = Self.readUInt32(payload, at: 4)
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> Int {
        data[data.startIndex + offset..<(data.startIndex + offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
    }
}

public struct FirmwareTransfer {
    public static let maximumBlockSize = 250

    private let image: FirmwareImage
    public private(set) var offset = 0

    public init(image: FirmwareImage) {
        self.image = image
    }

    public mutating func packet(for request: FirmwareDataRequest) throws -> VMUpdatePacket {
        guard request.maxBytes > 0, request.maxBytes <= Self.maximumBlockSize else {
            throw FirmwareUpdateError.invalidRequestedBlockSize
        }
        guard request.resumeAdvance >= 0, offset < image.data.count,
              request.resumeAdvance < image.data.count - offset else {
            throw FirmwareUpdateError.invalidTransferOffset
        }
        offset += request.resumeAdvance
        let remaining = image.data.count - offset
        let count = min(request.maxBytes, remaining)
        let isFinal = count == remaining
        let dataStart = image.data.startIndex + offset
        offset += count
        var payload = Data([isFinal ? 1 : 0])
        payload.append(image.data[dataStart..<(dataStart + count)])
        return VMUpdatePacket(command: .data, payload: payload)
    }

    public var isComplete: Bool { offset == image.data.count }

    /// One device request can require several GAIA-sized fragments.
    public mutating func packets(for request: FirmwareDataRequest) throws -> [VMUpdatePacket] {
        guard request.maxBytes > 0 else { throw FirmwareUpdateError.invalidRequestedBlockSize }
        guard request.resumeAdvance >= 0, offset < image.data.count,
              request.resumeAdvance < image.data.count - offset else {
            throw FirmwareUpdateError.invalidTransferOffset
        }
        var remaining = min(request.maxBytes, image.data.count - offset - request.resumeAdvance)
        var skip = request.resumeAdvance
        var result: [VMUpdatePacket] = []
        while remaining > 0 {
            let size = min(remaining, Self.maximumBlockSize)
            result.append(try packet(for: .init(maxBytes: size, resumeAdvance: skip)))
            skip = 0
            remaining -= size
        }
        return result
    }

    public func syncRequest() -> VMUpdatePacket {
        VMUpdatePacket(command: .syncRequest, payload: image.syncIdentifier)
    }
}

public enum FirmwareControlCommand: UInt16, Equatable {
    case connect = 1600
    case disconnect = 1601
    case control = 1602
    case notification = 16385
    case eventNotification = 16387
}

public struct FirmwareControlFrame: Equatable {
    public static let commandGroup: UInt16 = 10

    public let command: FirmwareControlCommand
    public let payload: Data
    public let isReply: Bool

    public init(command: FirmwareControlCommand, payload: Data = Data(), isReply: Bool = false) throws {
        guard payload.count <= 255 else {
            throw FirmwareUpdateError.payloadTooLarge
        }
        self.command = command
        self.payload = payload
        self.isReply = isReply
    }

    public init(encoded: Data) throws {
        guard encoded.count >= 8, encoded[encoded.startIndex] == 0xFF, encoded[encoded.startIndex + 1] == 0x01 else {
            throw FirmwareUpdateError.malformedControlFrame
        }
        let flags = encoded[encoded.startIndex + 2]
        guard flags & ~1 == 0 else { throw FirmwareUpdateError.malformedControlFrame }
        let payloadLength = Int(encoded[encoded.startIndex + 3])
        let hasChecksum = flags & 1 == 1
        guard encoded.count == 8 + payloadLength + (hasChecksum ? 1 : 0) else {
            throw FirmwareUpdateError.malformedControlFrame
        }
        if hasChecksum {
            let checksum = encoded[encoded.endIndex - 1]
            let calculated = encoded.dropLast().reduce(UInt8(0)) { $0 ^ $1 }
            guard checksum == calculated else {
                throw FirmwareUpdateError.invalidControlChecksum
            }
        }
        let group = (UInt16(encoded[encoded.startIndex + 4]) << 8) | UInt16(encoded[encoded.startIndex + 5])
        guard group == Self.commandGroup else {
            throw FirmwareUpdateError.malformedControlFrame
        }
        let commandValue = (UInt16(encoded[encoded.startIndex + 6]) << 8) | UInt16(encoded[encoded.startIndex + 7])
        guard let command = FirmwareControlCommand(rawValue: commandValue & 0x7FFF) else {
            throw FirmwareUpdateError.unsupportedControlCommand(commandValue)
        }
        self.command = command
        isReply = commandValue & 0x8000 != 0
        payload = Data(encoded.dropFirst(8).prefix(payloadLength))
    }

    public var encoded: Data {
        let commandWord = command.rawValue | (isReply ? 0x8000 : 0)
        var frame = Data([
            0xFF, 0x01, 0x00, UInt8(payload.count),
            UInt8((Self.commandGroup >> 8) & 0xFF), UInt8(Self.commandGroup & 0xFF),
            UInt8((commandWord >> 8) & 0xFF), UInt8(commandWord & 0xFF)
        ])
        frame.append(payload)
        return frame
    }
}

public struct FirmwareUpdateSession {
    public enum Policy: Equatable {
        /// Still writes an inactive flash bank if used with a hardware adapter.
        case validationOnly
        case trialBoot
    }

    public enum State: Equatable {
        case idle
        case awaitingSync
        case awaitingStart(FirmwareUpdateResumePoint)
        case transferring
        case awaitingTransferConfirmation
        case awaitingValidation
        case awaitingReboot
        case awaitingReconnect
        case awaitingCommitConfirmation
        case awaitingCompletion
        case completed
        case aborted
    }

    private var transfer: FirmwareTransfer
    private let policy: Policy
    private var postReboot = false
    public private(set) var state: State = .idle

    public init(image: FirmwareImage, policy: Policy = .validationOnly) {
        transfer = FirmwareTransfer(image: image)
        self.policy = policy
    }

    public init(resumingTrialImage image: FirmwareImage) {
        transfer = FirmwareTransfer(image: image)
        policy = .trialBoot
        postReboot = true
        state = .awaitingReconnect
    }

    public mutating func start() throws -> VMUpdatePacket {
        guard state == .idle else { throw FirmwareUpdateError.unexpectedPacket }
        state = .awaitingSync
        return transfer.syncRequest()
    }

    public mutating func receive(_ packet: VMUpdatePacket) throws -> [VMUpdatePacket] {
        switch packet.command {
        case .syncConfirmation:
            guard state == .awaitingSync else { throw FirmwareUpdateError.unexpectedPacket }
            // The last byte is opaque; only the captured v147 format is supported.
            guard packet.payload.count == 6, packet.payload.last == 3 else { throw FirmwareUpdateError.malformedPacket }
            guard Data(packet.payload.dropFirst().prefix(4)) == transfer.syncRequest().payload else {
                throw FirmwareUpdateError.imageMismatch
            }
            let reportedState = packet.payload.first!
            guard let resumePoint = FirmwareUpdateResumePoint(rawValue: reportedState) else {
                throw postReboot ? FirmwareUpdateError.unexpectedTrialResumeState(reportedState)
                                 : FirmwareUpdateError.invalidResumePoint
            }
            if postReboot {
                guard resumePoint == .inProgress else {
                    throw FirmwareUpdateError.unexpectedTrialResumeState(reportedState)
                }
            } else {
                guard [.dataTransfer, .validation, .transferComplete].contains(resumePoint) else {
                    throw FirmwareUpdateError.invalidResumePoint
                }
            }
            state = .awaitingStart(resumePoint)
            return [VMUpdatePacket(command: .startRequest)]
        case .startConfirmation:
            guard case .awaitingStart(let resumePoint) = state else {
                throw FirmwareUpdateError.unexpectedPacket
            }
            guard packet.payload.count == 3 else { throw FirmwareUpdateError.malformedPacket }
            guard packet.payload.first == 0 || (postReboot && packet.payload.first == 9) else {
                throw FirmwareUpdateError.unexpectedPacket
            }
            switch resumePoint {
            case .dataTransfer:
                state = .transferring
                return [VMUpdatePacket(command: .startDataRequest)]
            case .validation:
                state = .awaitingValidation
                return [VMUpdatePacket(command: .validationDoneRequest)]
            case .transferComplete:
                state = .awaitingTransferConfirmation
                return []
            case .inProgress:
                state = .awaitingCommitConfirmation
                return []
            case .commit:
                throw FirmwareUpdateError.invalidResumePoint
            }
        case .dataBytesRequest:
            guard state == .transferring else { throw FirmwareUpdateError.unexpectedPacket }
            var packets = try transfer.packets(for: FirmwareDataRequest(payload: packet.payload))
            if transfer.isComplete {
                state = .awaitingValidation
                packets.append(VMUpdatePacket(command: .validationDoneRequest))
            }
            return packets
        case .validationDoneConfirmation:
            guard state == .awaitingValidation else { throw FirmwareUpdateError.unexpectedPacket }
            // Not present in the published UV-Pro trace; do not assume payload units.
            state = .aborted
            throw FirmwareUpdateError.unsupportedValidationReply
        case .transferComplete:
            guard state == .awaitingValidation, packet.payload.isEmpty else { throw FirmwareUpdateError.unexpectedPacket }
            state = .awaitingTransferConfirmation
            return []
        case .commitRequest:
            // Not part of the captured UV-Pro two-connection flow. Fail closed.
            throw FirmwareUpdateError.invalidResumePoint
        case .complete:
            guard state == .awaitingCompletion, packet.payload.isEmpty else { throw FirmwareUpdateError.unexpectedPacket }
            state = .completed
            return []
        case .error:
            guard packet.payload.count == 2 else { throw FirmwareUpdateError.malformedPacket }
            state = .aborted
            throw FirmwareUpdateError.deviceReportedError(packet.payload.reduce(0) { ($0 << 8) | UInt16($1) })
        case .abortConfirmation:
            guard state == .aborted, packet.payload.isEmpty else { throw FirmwareUpdateError.unexpectedPacket }
            return []
        default:
            throw FirmwareUpdateError.unexpectedPacket
        }
    }

    public mutating func confirmTransfer() throws -> VMUpdatePacket {
        guard policy == .trialBoot else { throw FirmwareUpdateError.policyProhibitsActivation }
        guard state == .awaitingTransferConfirmation else {
            throw FirmwareUpdateError.confirmationUnavailable
        }
        state = .awaitingReboot
        return VMUpdatePacket(command: .transferCompleteResponse, payload: Data([0]))
    }

    public mutating func confirmCommit() throws -> VMUpdatePacket {
        guard policy == .trialBoot else { throw FirmwareUpdateError.policyProhibitsActivation }
        guard state == .awaitingCommitConfirmation else {
            throw FirmwareUpdateError.confirmationUnavailable
        }
        state = .awaitingCompletion
        return VMUpdatePacket(command: .updateInProgressResponse, payload: Data([0]))
    }

    public mutating func connectionLost() {
        if state == .awaitingReboot || state == .awaitingReconnect { state = .awaitingReconnect }
        else if state != .completed && state != .aborted { state = .aborted }
    }

    public mutating func resumeAfterReconnect() throws -> VMUpdatePacket {
        guard policy == .trialBoot, state == .awaitingReconnect else { throw FirmwareUpdateError.unexpectedPacket }
        postReboot = true
        state = .awaitingSync
        return transfer.syncRequest()
    }

    public mutating func abort() -> VMUpdatePacket {
        state = .aborted
        return VMUpdatePacket(command: .abortRequest)
    }
}

public struct FirmwareUpdateDriver {
    public static let vmuNotification = UInt8(18)

    private var session: FirmwareUpdateSession
    private var connected = false
    private var awaitingConnect = false

    public init(image: FirmwareImage, policy: FirmwareUpdateSession.Policy = .validationOnly) {
        session = FirmwareUpdateSession(image: image, policy: policy)
    }

    public init(resumingTrialImage image: FirmwareImage) {
        session = FirmwareUpdateSession(resumingTrialImage: image)
    }

    public var state: FirmwareUpdateSession.State {
        session.state
    }

    public mutating func connectionFrames() throws -> [FirmwareControlFrame] {
        guard !connected, !awaitingConnect else { throw FirmwareUpdateError.unexpectedPacket }
        awaitingConnect = true
        return [try FirmwareControlFrame(command: .connect)]
    }

    public mutating func beginUpdate() throws -> FirmwareControlFrame {
        guard connected else { throw FirmwareUpdateError.unexpectedPacket }
        return try controlFrame(for: session.start())
    }

    public mutating func receive(_ packet: VMUpdatePacket) throws -> [FirmwareControlFrame] {
        guard connected else { throw FirmwareUpdateError.unexpectedPacket }
        let frames = try session.receive(packet).map(controlFrame)
        if session.state == .completed { return frames + [try FirmwareControlFrame(command: .disconnect)] }
        return frames
    }

    public mutating func receive(_ frame: FirmwareControlFrame) throws -> [FirmwareControlFrame] {
        if frame.isReply {
            guard frame.payload.count == 1 else { throw FirmwareUpdateError.malformedControlFrame }
            guard frame.payload.first == 0 else {
                connectionLost()
                throw FirmwareUpdateError.deviceReportedError(UInt16(frame.payload.first!))
            }
            if frame.command == .connect {
                guard awaitingConnect else { throw FirmwareUpdateError.unexpectedPacket }
                awaitingConnect = false
                connected = true
            } else if frame.command == .disconnect {
                connectionLost()
            }
            return []
        }
        guard frame.command == .eventNotification, frame.payload.first == Self.vmuNotification else {
            throw FirmwareUpdateError.unexpectedPacket
        }
        return try receive(VMUpdatePacket(encoded: Data(frame.payload.dropFirst())))
    }

    public mutating func connectionLost() {
        connected = false
        awaitingConnect = false
        session.connectionLost()
    }

    public mutating func resumeAfterReconnect() throws -> FirmwareControlFrame {
        guard connected else { throw FirmwareUpdateError.unexpectedPacket }
        return try controlFrame(for: session.resumeAfterReconnect())
    }

    public mutating func confirmTransfer() throws -> FirmwareControlFrame {
        guard connected else { throw FirmwareUpdateError.unexpectedPacket }
        return try controlFrame(for: session.confirmTransfer())
    }

    public mutating func confirmCommit() throws -> FirmwareControlFrame {
        guard connected else { throw FirmwareUpdateError.unexpectedPacket }
        return try controlFrame(for: session.confirmCommit())
    }

    public mutating func abort() throws -> FirmwareControlFrame {
        guard connected else { throw FirmwareUpdateError.unexpectedPacket }
        return try controlFrame(for: session.abort())
    }

    private func controlFrame(for packet: VMUpdatePacket) throws -> FirmwareControlFrame {
        try FirmwareControlFrame(command: .control, payload: packet.encoded)
    }
}

/// Strict framing for fragmented or coalesced RFCOMM reads. No hardware I/O.
public struct FirmwareControlStream {
    private var pending = Data()
    public init() {}

    public mutating func append(_ bytes: Data) throws -> [FirmwareControlFrame] {
        var frames: [FirmwareControlFrame] = []
        do {
            for byte in bytes {
                pending.append(byte)
                if pending.count >= 2 {
                    guard pending[0] == 0xFF, pending[1] == 1 else { throw FirmwareUpdateError.malformedControlFrame }
                }
                if pending.count >= 4 {
                    guard pending[2] & ~1 == 0 else { throw FirmwareUpdateError.malformedControlFrame }
                    let size = 8 + Int(pending[3]) + Int(pending[2] & 1)
                    if pending.count == size {
                        frames.append(try FirmwareControlFrame(encoded: pending))
                        pending.removeAll(keepingCapacity: true)
                    }
                }
            }
            return frames
        } catch {
            pending.removeAll(keepingCapacity: true)
            throw error
        }
    }

    public func finish() throws {
        guard pending.isEmpty else { throw FirmwareUpdateError.malformedControlFrame }
    }
}
