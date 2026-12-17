import Foundation

public struct RadioChoice: Identifiable, Equatable {
    public let value: Int
    public let label: String

    public var id: Int { value }
}

public enum RadioPresentation {
    public static func kissTimingLabel(_ value: Int) -> String {
        value == 0 ? "Default" : "\(value * 10) ms"
    }

    public static func kissTimingChoices(current: Int) -> [Int] {
        let known = Array(0...200)
        return known.contains(current) ? known : known + [current]
    }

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

    // Stock v147 doubles the shutdown interval at each step from raw 1 through 7.
    public static let autoPowerOffOptions: [RadioChoice] = [
        RadioChoice(value: 0, label: "Off"),
        RadioChoice(value: 1, label: "15 minutes"),
        RadioChoice(value: 2, label: "30 minutes"),
        RadioChoice(value: 3, label: "1 hour"),
        RadioChoice(value: 4, label: "2 hours"),
        RadioChoice(value: 5, label: "4 hours"),
        RadioChoice(value: 6, label: "8 hours"),
        RadioChoice(value: 7, label: "16 hours")
    ]

    private static let radioSpeakerOptions: [RadioChoice] = [
        RadioChoice(value: 0, label: "Automatic"),
        RadioChoice(value: 1, label: "On"),
        RadioChoice(value: 2, label: "Off")
    ]

    public static func radioSpeakerChoices(current: Int) -> [RadioChoice] {
        // The v147 menu shows raw 3 as Auto. Retain it until the user selects a stock value.
        if current == 3 {
            return radioSpeakerOptions + [RadioChoice(value: 3, label: "Automatic (current)")]
        }
        return includingCurrent(current, in: radioSpeakerOptions)
    }

    public static let speakerMicAudioOptions = radioSpeakerOptions + [
        RadioChoice(value: 3, label: "Squelch (SQ)")
    ]

    private static let voxDelayOptions: [RadioChoice] = (0...5).map { value in
        RadioChoice(value: value, label: "\(500 * (value + 1)) ms")
    }

    public static func voxDelayChoices(current: Int) -> [RadioChoice] {
        includingCurrent(current, in: voxDelayOptions)
    }

    public static let txHoldOptions: [RadioChoice] = [
        RadioChoice(value: 0, label: "Off")
    ] + (1...10).map { value in
        RadioChoice(value: value, label: String(format: "%.1f seconds", Double(value) / 10))
    }

    public static let txLimitOptions: [RadioChoice] = [
        RadioChoice(value: 0, label: "Off")
    ] + [1, 2, 3, 4, 5, 6, 12, 18, 24, 30].map { value in
        RadioChoice(value: value, label: "\(value * 10) seconds")
    }

    public static func txLimitChoices(current: Int) -> [RadioChoice] {
        includingCurrent(current, in: txLimitOptions)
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
