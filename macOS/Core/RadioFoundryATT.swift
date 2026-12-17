import Foundation
import FieldHTProtocol

public struct RadioFoundryATTState: Equatable, Sendable {
    public let receiving: Bool
    public let transmitting: Bool
    public let rssi: UInt16
    public let frequencyHz: UInt32
    public let revision: UInt32

    public init(value: Data) throws {
        guard value.count == 12 else { throw RadioFoundryATTError.invalidPayload }
        let bytes = Array(value)
        let flags = bytes[1]
        let rssi = UInt16(bytes[2]) | UInt16(bytes[3]) << 8
        guard bytes[0] == 1, flags <= 2, rssi <= 511 else { throw RadioFoundryATTError.invalidPayload }
        func word(_ index: Int) -> UInt32 {
            UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8
                | UInt32(bytes[index + 2]) << 16 | UInt32(bytes[index + 3]) << 24
        }
        receiving = flags == 1
        transmitting = flags == 2
        self.rssi = rssi
        frequencyHz = word(4)
        revision = word(8)
    }
}

public enum RadioFoundryATTError: LocalizedError {
    case unavailable, invalidPayload

    public var errorDescription: String? {
        switch self {
        case .unavailable: "The local firmware ATT bridge is unavailable."
        case .invalidPayload: "The firmware ATT response is invalid."
        }
    }
}

public struct RadioFoundryATTClient: Sendable {
    static let uuid = "7de3a7bc-c417-4e9a-930b-08a9d002b8a3"
    private let endpoint: URL

    public init(port: UInt16 = 8774) {
        endpoint = URL(string: "http://127.0.0.1:\(port)/att/")!
    }

    private struct Reply: Decodable {
        let bearer: String
        let characteristic: String
        let valueHandle: Int
        let declaration: Declaration
        let value: Data?
        let att: [String]?

        struct Declaration: Decodable {
            let att: [String]
        }
    }

    private func request(_ path: String) async throws -> Reply {
        let request = URLRequest(url: endpoint.appendingPathComponent(path), timeoutInterval: 3)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw RadioFoundryATTError.unavailable }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.bearer == "firmware-att-local", reply.characteristic == Self.uuid, reply.valueHandle == 25,
              reply.declaration.att == ["0a1800", "0b021900a3b802d0a9080b939a4e17c4bca7e37d"] else {
            throw RadioFoundryATTError.invalidPayload
        }
        return reply
    }

    public func readKISSTestPacket() async throws -> APRSFrame {
        struct KISSReply: Decodable {
            let bearer: String
            let characteristic: String
            let value: Data
            let att: [String]
        }
        let request = URLRequest(url: endpoint.appendingPathComponent("kiss-fixture"), timeoutInterval: 3)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw RadioFoundryATTError.unavailable }
        let reply = try JSONDecoder().decode(KISSReply.self, from: data)
        guard reply.bearer == "firmware-att-local",
              reply.characteristic == "00000003-ba2a-46c9-ae49-01b0961f68bb",
              reply.value.count <= 22,
              reply.att == ["0a0c00", "0b" + reply.value.map { String(format: "%02x", $0) }.joined()] else {
            throw RadioFoundryATTError.invalidPayload
        }
        return try Self.decodeKISS(reply.value)
    }

    static func decodeKISS(_ packet: Data) throws -> APRSFrame {
        guard packet.first == 0xC0, packet.last == 0xC0 else { throw RadioFoundryATTError.invalidPayload }
        var bytes = Data()
        var escaped = false
        for byte in packet.dropFirst().dropLast() {
            if escaped {
                switch byte {
                case 0xDC: bytes.append(0xC0)
                case 0xDD: bytes.append(0xDB)
                default: throw RadioFoundryATTError.invalidPayload
                }
                escaped = false
            } else if byte == 0xDB {
                escaped = true
            } else if byte == 0xC0 {
                throw RadioFoundryATTError.invalidPayload
            } else {
                bytes.append(byte)
            }
        }
        guard !escaped, bytes.first == 0, let frame = APRSFrame(ax25Data: Data(bytes.dropFirst())) else {
            throw RadioFoundryATTError.invalidPayload
        }
        return frame
    }

    public func connect() async throws {
        _ = try await request("connect")
    }

    public func readState() async throws -> RadioFoundryATTState {
        let reply = try await request("radio-state")
        guard let value = reply.value, value.count == 12,
              reply.att == ["0a1900", "0b" + value.map { String(format: "%02x", $0) }.joined()] else {
            throw RadioFoundryATTError.invalidPayload
        }
        return try RadioFoundryATTState(value: value)
    }
}
