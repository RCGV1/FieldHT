import Foundation
import FieldHTProtocol

public struct MacChannelRow: Identifiable {
    public let id: Int
    public let rx: Double?
    public let tx: Double?
    public let name: String?

    public var shortenedName: Bool { name.map { ProtocolEncoder.channelNameForWire($0) != $0 } ?? false }

    public func applying(to channel: Channel) throws -> Channel {
        var draft = channel
        if let rx { draft.rxFreq = rx }
        if let tx { draft.txFreq = tx }
        else if channel.rxFreq == 0, draft.rxFreq > 0 {
            draft.txFreq = draft.rxFreq
            draft.txDisable = true
        }
        guard draft.rxFreq > 0 else {
            throw MacRadioError.unsupported("Slot \(id + 1) needs an RX frequency.")
        }
        if let name { draft.name = ProtocolEncoder.channelNameForWire(name) }
        else if draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draft.name = "CH \(id + 1)" }
        return draft
    }
}

public enum MacChannelImport {
    public static func read(at url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: 65_537) ?? Data()
        guard data.count <= 65_536, let text = String(data: data, encoding: .utf8) else {
            throw MacRadioError.unsupported("Choose a UTF-8 CSV file up to 64 KB.")
        }
        return text
    }

    public static func parse(_ text: String, slotCount: Int) throws -> [MacChannelRow] {
        let text = text.first == "\u{FEFF}" ? String(text.dropFirst()) : text
        var slots = Set<Int>()
        var rows: [MacChannelRow] = []
        for (index, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            let issue = { (message: String) in MacRadioError.unsupported("Row \(index + 1). \(message)") }
            guard let fields = fields(in: line), fields.count == 4 else {
                throw issue("Use four CSV columns for slot, RX MHz, TX MHz and name.")
            }
            if rows.isEmpty && fields[0].lowercased() == "slot" { continue }
            guard let slot = Int(fields[0]), slot > 0, slot <= min(slotCount, 250),
                  slots.insert(slot).inserted else {
                throw issue("Enter a unique slot from 1 to \(min(slotCount, 250)).")
            }
            func frequency(_ text: String) throws -> Double? {
                if text.isEmpty { return nil }
                guard let value = Double(text), value.isFinite, value > 0, value <= 1073.741823 else {
                    throw issue("Enter a valid frequency in MHz.")
                }
                return value
            }
            let name = fields[3]
            guard !name.utf8.contains(0), name.isEmpty || !ProtocolEncoder.channelNameForWire(name).isEmpty else {
                throw issue("The channel name cannot be encoded.")
            }
            rows.append(MacChannelRow(id: slot - 1, rx: try frequency(fields[1]), tx: try frequency(fields[2]),
                                      name: name.isEmpty ? nil : name))
        }
        return rows
    }

    public static func missingNames(in channels: [Channel]) -> [MacChannelRow] {
        channels.compactMap { channel in
            guard channel.channelID < 250, channel.rxFreq > 0,
                  channel.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return MacChannelRow(id: channel.channelID, rx: nil, tx: nil, name: nil)
        }
    }

    /// Change only edited bits so unknown per-channel fields survive read-modify-write.
    public static func patch(_ raw: Data, from original: Channel, to updated: Channel) throws -> Data {
        let before = ProtocolEncoder.encodeChannel(original)
        let after = ProtocolEncoder.encodeChannel(updated)
        guard raw.count >= before.count else { throw MacRadioError.invalidPacket }
        var result = Data(raw)
        for index in before.indices { result[index] ^= before[index] ^ after[index] }
        return result
    }

    private static func fields(in line: Substring) -> [String]? {
        var fields: [String] = []
        var field = ""
        var inQuotes = false
        var closedQuote = false
        var iterator = line.makeIterator()
        var next = iterator.next()
        while let ch = next {
            next = iterator.next()
            if inQuotes {
                if ch == "\"" && next == "\"" { field.append(ch); next = iterator.next() }
                else if ch == "\"" { inQuotes = false; closedQuote = true }
                else { field.append(ch) }
            } else if ch == "," {
                fields.append(field.trimmingCharacters(in: .whitespaces))
                field = ""; closedQuote = false
            } else if ch == "\"" && !closedQuote && field.trimmingCharacters(in: .whitespaces).isEmpty {
                field = ""; inQuotes = true
            } else if ch == "\"" || (closedQuote && !ch.isWhitespace) {
                return nil
            } else {
                field.append(ch)
            }
        }
        guard !inQuotes else { return nil }
        fields.append(field.trimmingCharacters(in: .whitespaces))
        return fields
    }
}
