import Foundation

public struct RadioChoice: Identifiable, Equatable {
    public let value: Int
    public let label: String

    public var id: Int { value }
}

public enum RadioPresentation {
    public static let screenTimeoutOptions: [RadioChoice] = [
        RadioChoice(value: 31, label: "Never"),
        RadioChoice(value: 3, label: "3 seconds"),
        RadioChoice(value: 4, label: "4 seconds"),
        RadioChoice(value: 5, label: "5 seconds"),
        RadioChoice(value: 6, label: "6 seconds"),
        RadioChoice(value: 7, label: "7 seconds"),
        RadioChoice(value: 8, label: "8 seconds"),
        RadioChoice(value: 9, label: "9 seconds"),
        RadioChoice(value: 10, label: "10 seconds"),
        RadioChoice(value: 11, label: "15 seconds"),
        RadioChoice(value: 12, label: "20 seconds"),
        RadioChoice(value: 14, label: "30 seconds"),
        RadioChoice(value: 20, label: "1 minute"),
        RadioChoice(value: 21, label: "90 seconds"),
        RadioChoice(value: 22, label: "2 minutes"),
        RadioChoice(value: 24, label: "3 minutes"),
        RadioChoice(value: 26, label: "4 minutes"),
        RadioChoice(value: 28, label: "5 minutes")
    ]

    public static let timeZoneOptions: [RadioChoice] = (0...52).map { raw in
        let halfHours = raw - 24
        guard halfHours != 0 else { return RadioChoice(value: raw, label: "UTC") }
        let sign = halfHours < 0 ? "−" : "+"
        let hours = abs(halfHours) / 2
        let minutes = halfHours.isMultiple(of: 2) ? "00" : "30"
        return RadioChoice(value: raw, label: "UTC\(sign)\(hours):\(minutes)")
    }

    public static func screenTimeoutChoices(current: Int) -> [RadioChoice] {
        includingCurrent(current, in: screenTimeoutOptions)
    }

    public static func timeZoneChoices(current: Int) -> [RadioChoice] {
        includingCurrent(current, in: timeZoneOptions)
    }

    private static func includingCurrent(_ current: Int, in choices: [RadioChoice]) -> [RadioChoice] {
        guard !choices.contains(where: { $0.value == current }) else { return choices }
        return choices + [RadioChoice(value: current, label: "Current setting (\(current))")]
    }

    public static let txHoldOptions: [RadioChoice] = [
        RadioChoice(value: 0, label: "Off")
    ] + (1...10).map { value in
        RadioChoice(value: value, label: String(format: "%.1f seconds", Double(value) / 10))
    }

    public static let txLimitOptions: [RadioChoice] = [
        RadioChoice(value: 0, label: "Off")
    ] + (1...30).map { value in
        RadioChoice(value: value, label: "\(value * 10) seconds")
    }

    public static let micGainOptions: [RadioChoice] = (0...7).map { value in
        let decibels = (value - 3) * 3
        let label = decibels > 0 ? "+\(decibels) dB" : "\(decibels) dB"
        return RadioChoice(value: value, label: label)
    }

    public static func sMeterLabel(forPercent value: Int) -> String {
        let clamped = min(max(value, 0), 100)
        if clamped >= 96 {
            return "S9+"
        }
        return "S\(min(9, max(0, clamped / 10)))"
    }

    public static func channelMenuLabel(channelID: Int, name: String) -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? "Unnamed channel" : trimmedName
        return "\(channelID + 1). \(displayName)"
    }

    public static func speakerMicName(model: String?, isBS22: Bool) -> String {
        let trimmedModel = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedModel.isEmpty {
            return trimmedModel
        }
        return isBS22 ? "BS-22 Speaker Mic" : "Speaker Mic"
    }
}
