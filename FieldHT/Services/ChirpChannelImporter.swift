import Foundation

enum ChirpChannelImporter {
    static let repeaterBookURL = URL(string: "https://www.repeaterbook.com/")!

    /// Returns nil for other CSV formats so the regular FieldHT importer can handle them.
    static func parse(_ text: String) throws -> ChannelPlan? {
        let text = text.trimmingPrefix("\u{FEFF}")
        let firstLine = text.prefix(while: { !$0.isNewline })
        let required = ["location", "name", "frequency", "duplex", "offset", "tone", "mode"]
        let firstRow = try SlotChannelCSV.records(String(firstLine)).first ?? []
        let headers = firstRow.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard required.allSatisfy(headers.contains) else { return nil }

        let rows = try SlotChannelCSV.records(String(text))
        var plan = [Channel]()
        var issues = [String]()
        for (index, row) in rows.dropFirst().enumerated() {
            do {
                guard row.count == headers.count else { throw ChannelPlanError.invalid("Check the CSV columns.") }
                let entry = try channel { field in
                    guard let column = headers.firstIndex(of: field) else { return "" }
                    return row[column].trimmingCharacters(in: .whitespacesAndNewlines)
                }
                plan.append(entry)
            } catch {
                issues.append("CSV record \(index + 2): \(error.localizedDescription)")
            }
        }
        return ChannelPlan(channels: plan, notes: issues)
    }

    private static func channel(_ value: (String) -> String) throws -> Channel {
        let name = value("name").replacingOccurrences(of: "\0", with: "")
        guard let rx = Double(value("frequency")), ChannelPlan.isRadioFrequency(rx) else {
            throw ChannelPlanError.invalid("Invalid receive frequency.")
        }
        let duplex = value("duplex").lowercased()
        let tx: Double
        switch duplex {
        case "", "off": tx = rx
        case "+", "-", "split":
            guard let offset = Double(value("offset")), offset.isFinite, offset > 0 else {
                throw ChannelPlanError.invalid("Invalid offset or split transmit frequency.")
            }
            tx = switch duplex {
            case "+": rx + offset
            case "-": rx - offset
            default: offset
            }
        default: throw ChannelPlanError.invalid("Unsupported duplex setting.")
        }
        guard ChannelPlan.isRadioFrequency(tx) else { throw ChannelPlanError.invalid("Invalid transmit frequency.") }

        let mode = value("mode").uppercased()
        guard let analogMode = ChannelPlan.analogMode(mode) else {
            throw ChannelPlanError.invalid("Unsupported mode \(mode). Export FM, NFM, or AM channels.")
        }

        func ctcss(_ field: String) throws -> SubAudio {
            guard let hz = Double(value(field)), ChannelTone.ctcssFrequencies.contains(hz) else {
                throw ChannelPlanError.invalid("Invalid CTCSS tone.")
            }
            return .frequency(hz)
        }

        func dcs(_ field: String, direction: Int) throws -> SubAudio {
            let polarity = value("dtcspolarity").uppercased()
            let flags = polarity.isEmpty ? Array("NN") : Array(polarity)
            guard flags.count == 2, flags.allSatisfy({ $0 == "N" || $0 == "R" }),
                  let code = Int(value(field)), let inverse = DCS.inverseCodes[code] else {
                throw ChannelPlanError.invalid("Invalid or unsupported DCS code or polarity.")
            }
            return .dcs(DCS(n: flags[direction] == "R" ? inverse : code))
        }

        var rxTone: SubAudio?
        var txTone: SubAudio?
        switch value("tone").uppercased() {
        case "": break
        case "TONE": txTone = try ctcss("rtonefreq")
        case "TSQL":
            let tone = try ctcss("ctonefreq")
            rxTone = tone
            txTone = tone
        case "DTCS":
            txTone = try dcs("dtcscode", direction: 0)
            rxTone = try dcs("dtcscode", direction: 1)
        case "CROSS":
            let directions = value("crossmode").uppercased().components(separatedBy: "->")
            guard directions.count == 2, directions.allSatisfy({ ["", "TONE", "DTCS"].contains($0) }) else {
                throw ChannelPlanError.invalid("This split tone uses an unsupported tone type.")
            }
            if directions[0] == "TONE" { txTone = try ctcss("rtonefreq") }
            if directions[1] == "TONE" { rxTone = try ctcss("ctonefreq") }
            if directions[0] == "DTCS" { txTone = try dcs("dtcscode", direction: 0) }
            if directions[1] == "DTCS" { rxTone = try dcs("rxdtcscode", direction: 1) }
        default: throw ChannelPlanError.invalid("This channel uses an unsupported tone type.")
        }

        var result = Channel.empty()
        for character in name {
            guard result.name.utf8.count + String(character).utf8.count <= 10 else { break }
            result.name.append(character)
        }
        result.rxFreq = rx
        result.txFreq = tx
        result.txDisable = duplex == "off"
        result.rxSubAudio = rxTone
        result.txSubAudio = result.txDisable ? nil : txTone
        result.rxMod = analogMode.modulation
        result.txMod = analogMode.modulation
        result.bandwidth = analogMode.bandwidth
        result.scan = value("skip").isEmpty
        return result
    }
}
