import Foundation
import FieldHTProtocol

public enum DigitalTransmitMode: String, CaseIterable, Identifiable {
    case radioTNC = "Radio TNC (AX.25)"
    case audioAFSK = "Audio AFSK 1200 (experimental)"
    public var id: String { rawValue }
}

public enum DigitalPacket {
    /// Reject malformed callsigns/routes rather than silently changing an on-air address.
    public static func build(source: String, destination: String, path: String, information: String) throws -> Data {
        func valid(_ text: String) -> Bool {
            let pieces = text.split(separator: "-", omittingEmptySubsequences: false)
            guard (1...2).contains(pieces.count), (1...6).contains(pieces[0].count),
                  pieces[0].utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else { return false }
            if pieces.count == 2 {
                guard !pieces[1].isEmpty, pieces[1].allSatisfy(\.isNumber),
                      let ssid = Int(pieces[1]), (0...15).contains(ssid) else { return false }
            }
            return true
        }
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let destination = destination.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let route = path.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let hops = route.isEmpty ? [] : route.split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard valid(source), valid(destination), hops.count <= 8, hops.allSatisfy(valid),
              !information.isEmpty, information.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw MacRadioError.unsupported("Use valid AX.25 callsigns (up to six letters/numbers and SSID 0-15), a comma-separated path, and printable ASCII text.")
        }
        let frame = APRSFrame(source: source, destination: destination, path: hops.map { APRSAddress($0) }, information: information)
        guard !frame.ax25Data.isEmpty, frame.ax25Data.count <= 330 else {
            throw MacRadioError.unsupported("The complete AX.25 packet must fit within the radio's 330-byte limit.")
        }
        return frame.ax25Data
    }
}
