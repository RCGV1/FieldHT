import Foundation

/// Radio message type (union of all possible messages)
public enum RadioMessage {
    case reply(ReplyMessage)
    case event(EventMessage)
    case rawReply(ProtocolMessage)
}

/// Operating modes carried by the UV-PRO frequency-mode command.
/// The public BTECH app uses the same command for scan and satellite features.
public enum FrequencyMode: Int, Sendable {
    case off = 0
    case scanUp = 1
    case scanDown = 2
    case exact = 3
    case noaa = 6
    case toneScan = 7
    case satellite = 10
}

public enum FrequencyScanStep: Int, CaseIterable, Sendable {
    case fiveKHz = 0
    case sixPointTwoFiveKHz = 1
    case tenKHz = 2
    case twelvePointFiveKHz = 3
    case fifteenKHz = 4
    case twentyFiveKHz = 5

    public init(kHz: Double) {
        switch kHz {
        case 5: self = .fiveKHz
        case 6.25: self = .sixPointTwoFiveKHz
        case 10: self = .tenKHz
        case 12.5: self = .twelvePointFiveKHz
        case 15: self = .fifteenKHz
        default: self = .twentyFiveKHz
        }
    }
}

public struct FrequencyModeStatus: Sendable, Equatable {
    public let rxMHz: Double
    public let txMHz: Double
    public let rxSubAudio: SubAudio?
    public let txSubAudio: SubAudio?
    public let step: FrequencyScanStep
    public let mode: FrequencyMode?
    public let isTuned: Bool
    public let isSeeking: Bool
}

public enum FrequencyRangeDirection: Sendable, Equatable {
    case receive
    case transmit
}

public enum FrequencyRangeModulation: Sendable, Equatable {
    case fm
    case am
    case dmr
}

public struct FrequencyRange: Identifiable, Sendable, Equatable {
    public let lowerMHz: Double
    public let upperMHz: Double
    public let direction: FrequencyRangeDirection
    public let modulation: FrequencyRangeModulation

    public var id: String {
        "\(direction)-\(modulation)-\(lowerMHz)-\(upperMHz)"
    }

    public var displayName: String {
        String(format: "%.0f - %.0f MHz", lowerMHz, upperMHz)
    }

    public func contains(_ frequencyMHz: Double) -> Bool {
        (lowerMHz...upperMHz).contains(frequencyMHz)
    }
}

public struct DeviceFrequencyRanges: Sendable, Equatable {
    public let ranges: [FrequencyRange]

    public var receiveFMRanges: [FrequencyRange] {
        ranges.filter { $0.direction == .receive && $0.modulation == .fm }
    }
}

/// Reply message types
public enum ReplyMessage {
    case fmRadioStatus(FMRadioStatus)
    case trustedDevice(TrustedBluetoothDevice?)
    case deviceInfo(DeviceInfo)
    case channel(Channel)
    case settings(Settings)
    case status(Status)
    case position(Position)
    case batteryVoltage(Double)
    case batteryLevel(Int)
    case batteryLevelAsPercentage(Int)
    case rcBatteryLevel(Int)
    case beaconSettings(BeaconSettings)
    case aprsPath(String)
    case regionName(String)
    case pf(PFConfig)
    case pfActions(Data)
    case volume(level: UInt8, maximum: UInt8)
    case frequencyModeStatus(FrequencyModeStatus)
    case frequencyRanges(DeviceFrequencyRanges)
    case registerNotificationAck(UInt8)
    case success
    case error(ReplyStatus, String)
}
