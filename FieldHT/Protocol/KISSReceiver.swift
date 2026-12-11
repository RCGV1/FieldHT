import Foundation

/// Decodes KISS data frames from a single subscribed notification stream.
public struct KISSReceiver {
    public struct Packet: Equatable {
        public let port: UInt8
        public let payload: Data
    }

    private enum State { case waiting, collecting, escaped }
    private var state = State.waiting
    private var bytes = Data()
    private var subscribed = false
    private static let maximumFrameBytes = 331 // Command byte plus the app's AX.25 packet limit.

    public init() {}

    public mutating func setSubscribed(_ subscribed: Bool) {
        guard subscribed != self.subscribed else { return }
        self.subscribed = subscribed
        discardPartialFrame()
    }

    public mutating func discardPartialFrame() {
        bytes.removeAll()
        state = .waiting
    }

    public mutating func receive(_ chunk: Data) -> [Packet] {
        guard subscribed else { return [] }
        var packets: [Packet] = []
        for byte in chunk {
            if byte == 0xC0 {
                if state == .collecting, bytes.count > 1, let header = bytes.first, header & 0x0F == 0 {
                    packets.append(Packet(port: header >> 4, payload: Data(bytes.dropFirst())))
                }
                bytes.removeAll(keepingCapacity: true)
                state = .collecting
                continue
            }

            switch state {
            case .waiting: continue
            case .collecting:
                if byte == 0xDB { state = .escaped; continue }
                bytes.append(byte)
            case .escaped:
                switch byte {
                case 0xDC: bytes.append(0xC0)
                case 0xDD: bytes.append(0xDB)
                default: bytes.removeAll(keepingCapacity: true); state = .waiting; continue
                }
                state = .collecting
            }

            if bytes.count > Self.maximumFrameBytes {
                bytes.removeAll(keepingCapacity: true)
                state = .waiting
            }
        }
        return packets
    }
}
