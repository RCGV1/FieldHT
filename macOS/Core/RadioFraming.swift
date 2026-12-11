import Foundation

public enum MacRadioError: LocalizedError {
    case invalidPacket, notConnected, timedOut, cancelled, unsupported(String), rejected(Int), transport(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPacket: return "The radio returned an invalid packet."
        case .notConnected: return "Connect a radio first."
        case .timedOut: return "The radio did not respond in time."
        case .cancelled: return "The operation was cancelled."
        case .unsupported(let detail), .transport(let detail): return detail
        case .rejected(let code): return "The radio rejected the command (status \(code))."
        }
    }
}

/// Incremental RFCOMM GAIA framing; a single callback may contain partial or multiple packets.
public struct GAIAFramer {
    private var buffer = [UInt8]()
    public init() {}

    public static func encode(_ command: Data) throws -> Data {
        guard (4...259).contains(command.count) else { throw MacRadioError.invalidPacket }
        return Data([0xff, 0x01, 0x00, UInt8(command.count - 4)]) + command
    }

    public mutating func append(_ bytes: Data) -> [Data] {
        buffer.append(contentsOf: bytes)
        var packets = [Data]()
        while buffer.count >= 2 {
            guard buffer[0] == 0xff, buffer[1] == 1 else { buffer.removeFirst(); continue }
            guard buffer.count >= 8 else { break }
            guard buffer[2] & 0xfe == 0 else { buffer.removeFirst(); continue }
            let checksum = Int(buffer[2] & 1)
            let count = Int(buffer[3]) + 8 + checksum
            guard buffer.count >= count else { break }
            if checksum == 0 || buffer.prefix(count).reduce(0, ^) == 0 {
                packets.append(Data(buffer[4..<(count - checksum)]))
            }
            buffer.removeFirst(count)
        }
        return packets
    }
}

/// BS AOC audio uses HDLC-style escaping but no AX.25 FCS.
public struct RadioAudioFramer {
    private var buffer = [UInt8]()
    private var inFrame = false
    private var escaped = false
    public init() {}
    public static let endTransmission = Data([0x7e, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0x7e])

    public static func encode(command: UInt8 = 0, payload: Data) -> Data {
        var result = Data([0x7e])
        for byte in [command] + payload {
            if byte == 0x7e || byte == 0x7d {
                result.append(contentsOf: [0x7d, byte ^ 0x20])
            } else { result.append(byte) }
        }
        result.append(0x7e)
        return result
    }

    public mutating func append(_ bytes: Data) -> [Data] {
        var packets = [Data]()
        for byte in bytes {
            if byte == 0x7e {
                if inFrame && !buffer.isEmpty && !escaped { packets.append(Data(buffer)) }
                buffer.removeAll(keepingCapacity: true)
                escaped = false
                inFrame = true
            } else if inFrame {
                if escaped { buffer.append(byte ^ 0x20); escaped = false }
                else if byte == 0x7d { escaped = true }
                else { buffer.append(byte) }
                if buffer.count > 4096 {
                    buffer.removeAll(keepingCapacity: true)
                    inFrame = false
                    escaped = false
                }
            }
        }
        return packets
    }
}
