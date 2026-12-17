import Foundation

public struct SlotChannelRow: Identifiable {
    public let id: Int
    public let rx: Double?
    public let tx: Double?
    public let name: String?

    public init(id: Int, rx: Double?, tx: Double?, name: String?) {
        self.id = id
        self.rx = rx
        self.tx = tx
        self.name = name
    }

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
            throw SlotChannelCSV.Failure.invalid("Slot \(id + 1) needs an RX frequency.")
        }
        if let name { draft.name = ProtocolEncoder.channelNameForWire(name) }
        else if draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draft.name = "CH \(id + 1)" }
        return draft
    }
}

public enum SlotChannelCSV {
    public enum Failure: LocalizedError {
        case invalid(String)
        public var errorDescription: String? {
            if case let .invalid(reason) = self { return reason }
            return nil
        }
    }

    public static func hasSlotHeader(_ text: String) throws -> Bool {
        let firstLine = text.prefix { !$0.isNewline }
        return try records(String(firstLine)).first?.first?.trimmingCharacters(in: .whitespaces).lowercased() == "slot"
    }

    public static func parse(_ text: String, slotCount: Int) throws -> [SlotChannelRow] {
        let text = text.first == "\u{FEFF}" ? String(text.dropFirst()) : text
        var slots = Set<Int>()
        var rows: [SlotChannelRow] = []
        for (index, record) in try records(text).enumerated() {
            let fields = record.map { $0.trimmingCharacters(in: .whitespaces) }
            let issue = { (message: String) in Failure.invalid("Row \(index + 1). \(message)") }
            guard fields.count == 4 else {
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
            rows.append(SlotChannelRow(id: slot - 1, rx: try frequency(fields[1]), tx: try frequency(fields[2]),
                                      name: name.isEmpty ? nil : name))
        }
        return rows
    }

    /// Parses quoted cells, escaped quotes, and line breaks within cells.
    public static func records(_ text: String) throws -> [[String]] {
        var rows = [[String]]()
        var row = [String]()
        var field = ""
        var quoted = false
        var afterQuote = false
        var iterator = text.trimmingPrefix("\u{FEFF}").makeIterator()
        var current = iterator.next()

        while let character = current {
            current = iterator.next()
            if quoted {
                if character == "\"" {
                    if current == "\"" {
                        field.append("\"")
                        current = iterator.next()
                    } else {
                        quoted = false
                        afterQuote = true
                    }
                } else {
                    field.append(character)
                }
            } else if character == "," || character.isNewline {
                row.append(field)
                field = ""
                afterQuote = false
                if character.isNewline {
                    if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
                    row = []
                }
            } else if character == "\"", field.isEmpty, !afterQuote {
                quoted = true
            } else if !afterQuote, character != "\"" {
                field.append(character)
            } else {
                throw Failure.invalid("The CSV contains an invalid quoted cell.")
            }
        }

        guard !quoted else { throw Failure.invalid("The CSV contains an unfinished quoted cell.") }
        row.append(field)
        if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
        return rows
    }
}
