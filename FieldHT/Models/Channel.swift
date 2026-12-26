import Foundation

/// Modulation type
public enum ModulationType: String, Codable, CaseIterable {
    case am = "AM"
    case fm = "FM"
    case dmr = "DMR"
    
    /// Convert from protocol integer value
    public static func fromProtocolValue(_ value: Int) -> ModulationType {
        switch value {
        case 0: return .fm
        case 1: return .am
        case 2: return .dmr
        default: return .fm
        }
    }
    
    /// Convert to protocol integer value
    public func toProtocolValue() -> Int {
        switch self {
        case .fm: return 0
        case .am: return 1
        case .dmr: return 2
        }
    }
}

/// Bandwidth type
public enum BandwidthType: String, Codable, CaseIterable {
    case narrow = "NARROW"
    case wide = "WIDE"
    
    /// Convert from protocol integer value
    public static func fromProtocolValue(_ value: Int) -> BandwidthType {
        switch value {
        case 0: return .narrow
        case 1: return .wide
        default: return .narrow
        }
    }
    
    /// Convert to protocol integer value
    public func toProtocolValue() -> Int {
        switch self {
        case .narrow: return 0
        case .wide: return 1
        }
    }
}

/// Digital Coded Squelch (DCS)
public struct DCS: Codable, Equatable, Hashable, Sendable {
    public let n: Int
    
    /// Decimal labels and inverse partners from the UV-Pro v147 firmware menu.
    public static let inverseCodes: [Int: Int] = [
        23: 47, 25: 244, 26: 464, 31: 627, 32: 51, 36: 172, 43: 445, 47: 23,
        51: 32, 53: 452, 54: 413, 65: 271, 71: 306, 72: 245, 73: 506, 74: 174,
        114: 712, 115: 152, 116: 754, 122: 225, 125: 365, 131: 364, 132: 546, 134: 223,
        143: 412, 145: 274, 152: 115, 155: 731, 156: 265, 162: 503, 165: 251, 172: 36,
        174: 74, 205: 263, 212: 356, 223: 134, 225: 122, 226: 411, 243: 351, 244: 25,
        245: 72, 246: 523, 251: 165, 252: 462, 255: 446, 261: 732, 263: 205, 265: 156,
        266: 454, 271: 65, 274: 145, 306: 71, 311: 664, 315: 423, 325: 526, 331: 465,
        332: 455, 343: 532, 346: 612, 351: 243, 356: 212, 364: 131, 365: 125, 371: 734,
        411: 226, 412: 143, 413: 54, 423: 315, 431: 723, 432: 516, 445: 43, 446: 255,
        452: 53, 454: 266, 455: 332, 462: 252, 464: 26, 465: 331, 466: 662, 503: 162,
        506: 73, 516: 432, 523: 246, 526: 325, 532: 343, 546: 132, 565: 703, 606: 631,
        612: 346, 624: 632, 627: 31, 631: 606, 632: 624, 654: 743, 662: 466, 664: 311,
        703: 565, 712: 114, 723: 431, 731: 155, 732: 261, 734: 371, 743: 654, 754: 116
    ]

    public static var selectableCodes: [Int] { inverseCodes.keys.sorted() }

    public var label: String {
        let normal = String(format: "%03d", n)
        guard let inverse = Self.inverseCodes[n] else { return "DCS \(normal)" }
        return "DCS \(normal)N / \(String(format: "%03d", inverse))I"
    }

    public init(n: Int) {
        self.n = n
    }
}

/// Sub-audio type (can be a frequency, DCS, or nil)
public enum SubAudio: Codable, Equatable, Hashable, Sendable {
    case frequency(Double)
    case dcs(DCS)
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let dcs = try? container.decode(DCS.self) {
            self = .dcs(dcs)
        } else if let freq = try? container.decode(Double.self) {
            self = .frequency(freq)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid SubAudio")
        }
    }
    
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .frequency(let freq):
            try container.encode(freq)
        case .dcs(let dcs):
            try container.encode(dcs)
        }
    }
}

public enum ChannelTransmitPower: String, CaseIterable {
    case low = "Low"
    case medium = "Medium"
    case high = "High"

    public static func choices(supportsMedium: Bool, current: Self) -> [Self] {
        supportsMedium || current == .medium ? allCases : [.low, .high]
    }
}

/// Radio channel configuration
public struct Channel: Codable, Equatable {
    public var channelID: Int
    public var txMod: ModulationType
    public var txFreq: Double
    public var rxMod: ModulationType
    public var rxFreq: Double
    public var txSubAudio: SubAudio?
    public var rxSubAudio: SubAudio?
    public var scan: Bool
    public var txAtMaxPower: Bool
    public var talkAround: Bool
    public var bandwidth: BandwidthType
    public var preDeEmphBypass: Bool
    public var sign: Bool
    public var txAtMedPower: Bool
    public var txDisable: Bool
    public var fixedFreq: Bool
    public var fixedBandwidth: Bool
    public var fixedTxPower: Bool
    public var mute: Bool
    public var name: String
    /// Absent in backups made before this flag was decoded.
    public var reverseFrequency: Bool?
    public var busyChannelLockout: Bool?
    /// Unidentified bits in BASIC 13 byte 14. Never copy them across slots.
    public var reservedChannelFlags: UInt8?

    public mutating func preserveSlotFlags(from source: Channel) {
        if reverseFrequency == nil { reverseFrequency = source.reverseFrequency }
        if busyChannelLockout == nil { busyChannelLockout = source.busyChannelLockout }
        reservedChannelFlags = source.reservedChannelFlags
    }
    
    public var transmitPower: ChannelTransmitPower {
        get {
            switch (txAtMaxPower, txAtMedPower) {
            case (false, false): .low
            case (false, true): .medium
            case (true, _): .high
            }
        }
        set {
            // v147 displays High whenever the max flag is set. Reapplying the
            // displayed choice during an unrelated edit must preserve both bits.
            guard newValue != transmitPower else { return }
            txAtMaxPower = newValue == .high
            txAtMedPower = newValue == .medium
        }
    }

    public init(
        channelID: Int,
        txMod: ModulationType,
        txFreq: Double,
        rxMod: ModulationType,
        rxFreq: Double,
        txSubAudio: SubAudio?,
        rxSubAudio: SubAudio?,
        scan: Bool,
        txAtMaxPower: Bool,
        talkAround: Bool,
        bandwidth: BandwidthType,
        preDeEmphBypass: Bool,
        sign: Bool,
        txAtMedPower: Bool,
        txDisable: Bool,
        fixedFreq: Bool,
        fixedBandwidth: Bool,
        fixedTxPower: Bool,
        mute: Bool,
        name: String,
        reverseFrequency: Bool? = nil,
        busyChannelLockout: Bool? = nil,
        reservedChannelFlags: UInt8? = nil
    ) {
        self.channelID = channelID
        self.txMod = txMod
        self.txFreq = txFreq
        self.rxMod = rxMod
        self.rxFreq = rxFreq
        self.txSubAudio = txSubAudio
        self.rxSubAudio = rxSubAudio
        self.scan = scan
        self.txAtMaxPower = txAtMaxPower
        self.talkAround = talkAround
        self.bandwidth = bandwidth
        self.preDeEmphBypass = preDeEmphBypass
        self.sign = sign
        self.txAtMedPower = txAtMedPower
        self.txDisable = txDisable
        self.fixedFreq = fixedFreq
        self.fixedBandwidth = fixedBandwidth
        self.fixedTxPower = fixedTxPower
        self.mute = mute
        self.name = name
        self.reverseFrequency = reverseFrequency
        self.busyChannelLockout = busyChannelLockout
        self.reservedChannelFlags = reservedChannelFlags
    }
}
