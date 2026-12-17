import Foundation

struct ChannelPlan {
    let channels: [Channel]
    let notes: [String]
    var preservesSlots = false

    static func isRadioFrequency(_ mhz: Double) -> Bool {
        let hz = mhz * 1_000_000
        return hz.isFinite && hz >= 1 && hz.rounded() <= 1_073_741_823 && abs(hz.rounded() - hz) < 0.000_001
    }

    static func analogMode(_ mode: String) -> (modulation: ModulationType, bandwidth: BandwidthType)? {
        switch mode {
        case "FM": (.fm, .wide)
        case "NFM": (.fm, .narrow)
        case "AM": (.am, .wide)
        default: nil
        }
    }
}

struct ReviewedChannelWrite: Identifiable {
    let previous: Channel
    let channel: Channel

    var id: Int { previous.channelID }
    var replacesChannel: Bool { !Self.isEmpty(previous) }

    static func allocate(_ channels: [Channel], to slots: [Channel], allowingReplacement: Bool) -> [Self] {
        let available = slots
            .filter { !$0.fixedFreq && !$0.fixedBandwidth && !$0.fixedTxPower }
            .sorted { $0.channelID < $1.channelID }
        let emptySlots = available.filter { isEmpty($0) }
        let occupiedSlots = allowingReplacement ? available.filter { !isEmpty($0) } : []
        return zip(channels, emptySlots + occupiedSlots).map { channel, previous in
            var assigned = channel
            assigned.channelID = previous.channelID
            return Self(previous: previous, channel: assigned)
        }
    }

    static func assignExact(_ channels: [Channel], to slots: [Channel], allowingReplacement: Bool) -> [Self] {
        let byID = Dictionary(uniqueKeysWithValues: slots.map { ($0.channelID, $0) })
        return channels.compactMap { channel in
            guard let previous = byID[channel.channelID], channel != previous,
                  !previous.fixedFreq, !previous.fixedBandwidth, !previous.fixedTxPower,
                  allowingReplacement || isEmpty(previous) else { return nil }
            return Self(previous: previous, channel: channel)
        }
    }

    private static func isEmpty(_ channel: Channel) -> Bool {
        channel.rxFreq == 0 && channel.txFreq == 0 && channel.name.isEmpty
    }
}

enum ChannelPlanError: LocalizedError {
    case invalid(String)
    case radioChanged
    case slotChanged(Int)
    case writeFailed(confirmed: Int, slot: Int, detail: String)

    var errorDescription: String? {
        switch self {
        case .invalid(let detail): detail
        case .radioChanged: "The radio or active memory group changed. Open a new preview."
        case .slotChanged(let slot): "Channel \(slot + 1) changed on the radio. Open a new preview."
        case .writeFailed(let confirmed, let slot, let detail):
            "The radio verified \(confirmed) writes. Slot \(slot + 1) could not be confirmed. \(detail) Refresh the group before retrying."
        }
    }
}
