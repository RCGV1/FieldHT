import Foundation

/// Packet format
public enum PacketFormat: String, Codable, CaseIterable {
    case bss = "BSS"
    case aprs = "APRS"
    
    /// Convert from protocol integer value
    public static func fromProtocolValue(_ value: Int) -> PacketFormat {
        switch value {
        case 0: return .bss
        case 1: return .aprs
        default: return .bss
        }
    }
    
    /// Convert to protocol integer value
    public func toProtocolValue() -> Int {
        switch self {
        case .bss: return 0
        case .aprs: return 1
        }
    }
}

public enum PTTReleaseMode: String, CaseIterable {
    case none = "None"
    case idAndGPS = "ID + GPS"
    case id = "ID"
    case gps = "GPS"
    case aprs = "APRS"
    case rogerBeep = "Roger Beep"

    /// Keep a legacy stored value visible, but never introduce its APRS bit on older firmware.
    public static func choices(firmwareVersion: Int, current: PTTReleaseMode?) -> [PTTReleaseMode] {
        allCases.filter { $0 != .aprs || firmwareVersion >= 138 || current == .aprs }
    }

    fileprivate var bits: UInt16 {
        switch self {
        case .none: 0x0000
        case .idAndGPS: 0xE000
        case .id: 0x6000
        case .gps: 0x8000
        case .aprs: 0xE002
        case .rogerBeep: 0x0100
        }
    }
}

/// Beacon settings
public struct BeaconSettings: Codable, Equatable {
    // Retained from the radio so writes preserve bits FieldHT does not model yet.
    var rawProtocolPayload: Data?
    public var maxFwdTimes: Int
    public var timeToLive: Int
    public var pttReleaseSendLocation: Bool
    public var pttReleaseSendIDInfo: Bool
    public var pttReleaseSendBSSUserID: Bool
    private var rogerBeepOnPTTRelease: Bool?
    public var shouldShareLocation: Bool
    public var sendPwrVoltage: Bool
    public var packetFormat: PacketFormat
    public var allowPositionCheck: Bool
    public var aprsSSID: Int
    public var smartBeaconEnabled: Bool
    public var micEEnabled: Bool
    public var sendIDByAPRS: Bool
    // Keep the historical Codable key for existing saved settings.
    private var smartBeaconMinimumInterval: Int?
    public var micEType: Int? {
        get { smartBeaconMinimumInterval }
        set { smartBeaconMinimumInterval = newValue }
    }
    public var smartBeaconMaximumInterval: Int?
    public var locationShareInterval: Int
    public var bssUserID: Int
    public var pttReleaseIDInfo: String
    public var beaconMessage: String
    public var aprsSymbol: String
    public var aprsCallsign: String
    
    public init(
        maxFwdTimes: Int,
        timeToLive: Int,
        pttReleaseSendLocation: Bool,
        pttReleaseSendIDInfo: Bool,
        pttReleaseSendBSSUserID: Bool,
        shouldShareLocation: Bool,
        sendPwrVoltage: Bool,
        packetFormat: PacketFormat,
        allowPositionCheck: Bool,
        aprsSSID: Int,
        locationShareInterval: Int,
        bssUserID: Int,
        pttReleaseIDInfo: String,
        beaconMessage: String,
        aprsSymbol: String,
        aprsCallsign: String,
        smartBeaconEnabled: Bool = false,
        micEEnabled: Bool = false,
        sendIDByAPRS: Bool = false,
        micEType: Int? = nil,
        smartBeaconMaximumInterval: Int? = nil
    ) {
        self.rawProtocolPayload = nil
        self.maxFwdTimes = maxFwdTimes
        self.timeToLive = timeToLive
        self.pttReleaseSendLocation = pttReleaseSendLocation
        self.pttReleaseSendIDInfo = pttReleaseSendIDInfo
        self.pttReleaseSendBSSUserID = pttReleaseSendBSSUserID
        self.shouldShareLocation = shouldShareLocation
        self.sendPwrVoltage = sendPwrVoltage
        self.packetFormat = packetFormat
        self.allowPositionCheck = allowPositionCheck
        self.aprsSSID = aprsSSID
        self.smartBeaconEnabled = smartBeaconEnabled
        self.micEEnabled = micEEnabled
        self.sendIDByAPRS = sendIDByAPRS
        self.smartBeaconMinimumInterval = micEType
        self.smartBeaconMaximumInterval = smartBeaconMaximumInterval
        self.locationShareInterval = locationShareInterval
        self.bssUserID = bssUserID
        self.pttReleaseIDInfo = pttReleaseIDInfo
        self.beaconMessage = beaconMessage
        self.aprsSymbol = aprsSymbol
        self.aprsCallsign = aprsCallsign
    }
    public var pttReleaseMode: PTTReleaseMode? {
        PTTReleaseMode.allCases.first { $0.bits == pttReleaseBits }
    }

    public mutating func setPTTReleaseMode(_ mode: PTTReleaseMode) {
        applyPTTReleaseBits(mode.bits)
    }

    var pttReleaseRogerBeep: Bool {
        rogerBeepOnPTTRelease ?? (Self.pttReleaseBits(in: rawProtocolPayload) & 0x0100 != 0)
    }

    private var pttReleaseBits: UInt16 {
        (pttReleaseSendLocation ? 0x8000 : 0) |
        (pttReleaseSendIDInfo ? 0x4000 : 0) |
        (pttReleaseSendBSSUserID ? 0x2000 : 0) |
        (pttReleaseRogerBeep ? 0x0100 : 0) |
        (sendIDByAPRS ? 0x0002 : 0)
    }

    private static func pttReleaseBits(in payload: Data?) -> UInt16 {
        guard let payload, payload.count >= 3 else { return 0 }
        let body = payload.dropFirst()
        return UInt16(body[body.startIndex] & 0xE1) << 8 | UInt16(body[body.startIndex + 1] & 0x02)
    }

    private mutating func applyPTTReleaseBits(_ bits: UInt16) {
        pttReleaseSendLocation = bits & 0x8000 != 0
        pttReleaseSendIDInfo = bits & 0x4000 != 0
        pttReleaseSendBSSUserID = bits & 0x2000 != 0
        rogerBeepOnPTTRelease = bits & 0x0100 != 0
        sendIDByAPRS = bits & 0x0002 != 0
    }

    public static func empty() -> BeaconSettings {
        return BeaconSettings(
            maxFwdTimes: 0,
            timeToLive: 0,
            pttReleaseSendLocation: false,
            pttReleaseSendIDInfo: false,
            pttReleaseSendBSSUserID: false,
            shouldShareLocation: false,
            sendPwrVoltage: false,
            packetFormat: .bss,
            allowPositionCheck: false,
            aprsSSID: 0,
            locationShareInterval: 0,
            bssUserID: 0,
            pttReleaseIDInfo: "",
            beaconMessage: "",
            aprsSymbol: "",
            aprsCallsign: "",
            smartBeaconEnabled: false,
            micEEnabled: false,
            sendIDByAPRS: false,
            micEType: nil,
            smartBeaconMaximumInterval: nil
        )
    }
}

public enum BeaconSaveError: LocalizedError {
    case invalid(String)
    case unconfirmed([String])

    public var errorDescription: String? {
        switch self {
        case .invalid(let message): return message
        case .unconfirmed(let fields):
            return "The radio did not confirm these changes: \(fields.joined(separator: ", "))."
        }
    }
}

extension BeaconSettings {
    public func validatedForWriting() throws -> BeaconSettings {
        var settings = self
        if packetFormat == .aprs {
            let identity = aprsCallsign.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = identity.split(separator: "-", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count), (1...6).contains(parts[0].utf8.count),
                  parts[0].utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) }) else {
                throw BeaconSaveError.invalid("Enter a callsign with one to six ASCII letters or digits. You can include an SSID suffix like -7.")
            }
            settings.aprsCallsign = parts[0].uppercased()
            if parts.count == 2 {
                guard (1...2).contains(parts[1].utf8.count), parts[1].utf8.allSatisfy({ (48...57).contains($0) }),
                      let suffix = Int(parts[1]), (0...15).contains(suffix) else {
                    throw BeaconSaveError.invalid("Enter an SSID from 0 to 15.")
                }
                settings.aprsSSID = suffix
            }
            let symbol = Array(aprsSymbol.utf8)
            if !symbol.isEmpty {
                guard symbol.count == 2, symbol[0] == 47 || symbol[0] == 92 ||
                        (48...57).contains(symbol[0]) || (65...90).contains(symbol[0]),
                      (33...126).contains(symbol[1]) else {
                    throw BeaconSaveError.invalid("Choose an APRS icon or enter its two-character code, such as />.")
                }
            }
        }
        guard (0...15).contains(settings.aprsSSID) else {
            throw BeaconSaveError.invalid("Enter an SSID from 0 to 15.")
        }
        guard (0...2550).contains(locationShareInterval), locationShareInterval.isMultiple(of: 10) else {
            throw BeaconSaveError.invalid("Enter a beacon interval from 0 to 2550 seconds in steps of 10.")
        }
        guard (0...15).contains(maxFwdTimes), (0...15).contains(timeToLive) else {
            throw BeaconSaveError.invalid("Time to Live and Maximum Forwards must be from 0 to 15.")
        }
        guard beaconMessage.utf8.count <= 18, !beaconMessage.utf8.contains(0) else {
            throw BeaconSaveError.invalid("A beacon message can use up to 18 UTF-8 bytes.")
        }
        return settings
    }

    public static func micETypeLabel(_ type: Int, firmwareVersion: Int) -> String {
        guard (0...14).contains(type) else { return "Current setting (\(type))" }
        guard firmwareVersion == 147 else { return "Type \(type)" }
        let standard = ["Off Duty", "En Route", "In Service", "Returning", "Committed", "Special", "Priority"]
        if type < standard.count { return "M\(type) · \(standard[type])" }
        if type == 7 { return "Emergency" }
        return "C\(type - 8) · Custom-\(type - 8)"
    }

    /// Apply only edits made since the editor opened. Never restore a stale sharing
    /// policy when saving a message, icon or other independent change.
    public func mergingChanges(from baseline: BeaconSettings, into latest: BeaconSettings) throws -> BeaconSettings {
        var merged = latest
        func apply<T: Equatable>(_ key: WritableKeyPath<BeaconSettings, T>) {
            if self[keyPath: key] != baseline[keyPath: key] {
                merged[keyPath: key] = self[keyPath: key]
            }
        }
        apply(\.packetFormat)
        apply(\.maxFwdTimes)
        apply(\.timeToLive)
        apply(\.sendPwrVoltage)
        apply(\.allowPositionCheck)
        apply(\.aprsSSID)
        apply(\.micEEnabled)
        apply(\.micEType)
        apply(\.smartBeaconMaximumInterval)
        apply(\.bssUserID)
        apply(\.pttReleaseIDInfo)
        apply(\.beaconMessage)
        apply(\.aprsSymbol)
        apply(\.aprsCallsign)
        if pttReleaseBits != baseline.pttReleaseBits { merged.applyPTTReleaseBits(pttReleaseBits) }

        let sharingEdited = shouldShareLocation != baseline.shouldShareLocation ||
            smartBeaconEnabled != baseline.smartBeaconEnabled ||
            locationShareInterval != baseline.locationShareInterval
        if sharingEdited {
            let turnedOff = baseline.shouldShareLocation && !shouldShareLocation
            if !turnedOff && (latest.shouldShareLocation != baseline.shouldShareLocation ||
                latest.smartBeaconEnabled != baseline.smartBeaconEnabled ||
                latest.locationShareInterval != baseline.locationShareInterval) &&
                (latest.shouldShareLocation != shouldShareLocation ||
                 latest.smartBeaconEnabled != smartBeaconEnabled ||
                 latest.locationShareInterval != locationShareInterval) {
                throw BeaconSaveError.invalid("Location sharing changed on the radio. Reload before changing its timing.")
            }
            merged.shouldShareLocation = shouldShareLocation
            merged.smartBeaconEnabled = smartBeaconEnabled
            merged.locationShareInterval = locationShareInterval
        }
        return try merged.validatedForWriting().preservingWireFormat(of: latest)
    }

    /// Use the latest frame's size and opaque bits when serializing a draft.
    public func preservingWireFormat(of current: BeaconSettings) -> BeaconSettings {
        var updated = self
        if rawProtocolPayload != nil, pttReleaseBits == Self.pttReleaseBits(in: rawProtocolPayload) {
            // An unrelated edit must not restore an older PTT mode from the draft.
            updated.applyPTTReleaseBits(current.pttReleaseBits)
        } else {
            updated.applyPTTReleaseBits(pttReleaseBits)
        }
        if let original = rawProtocolPayload, original.count >= 52 {
            let high = original[original.startIndex + 50]
            let low = original[original.startIndex + 51]
            if micEType == Int(high >> 4) { updated.micEType = current.micEType }
            if smartBeaconMaximumInterval == Int((high & 0x0F) << 1 | low >> 7) {
                updated.smartBeaconMaximumInterval = current.smartBeaconMaximumInterval
            }
        }
        if current.micEType == nil {
            updated.micEType = nil
            updated.smartBeaconMaximumInterval = nil
        } else {
            // A draft opened on a shorter layout has no values for these fields.
            updated.micEType = updated.micEType ?? current.micEType
            updated.smartBeaconMaximumInterval = updated.smartBeaconMaximumInterval ?? current.smartBeaconMaximumInterval
        }
        updated.rawProtocolPayload = current.rawProtocolPayload
        return updated
    }

    public func confirmReadback(_ actual: BeaconSettings) throws {
        let checks = [
            ("Packet Format", packetFormat == actual.packetFormat),
            ("Callsign", packetFormat != .aprs || aprsCallsign == actual.aprsCallsign.uppercased()),
            ("SSID", packetFormat != .aprs || aprsSSID == actual.aprsSSID),
            ("Icon", packetFormat != .aprs || aprsSymbol == actual.aprsSymbol),
            ("Beacon Message", beaconMessage == actual.beaconMessage),
            ("Beacon Interval", locationShareInterval == actual.locationShareInterval),
            ("Share Location", shouldShareLocation == actual.shouldShareLocation),
            ("PTT Release", pttReleaseBits == actual.pttReleaseBits),
            ("Include Battery Voltage", sendPwrVoltage == actual.sendPwrVoltage),
            ("Allow Position Check", allowPositionCheck == actual.allowPositionCheck),
            ("Smart Beacon", smartBeaconEnabled == actual.smartBeaconEnabled),
            ("Smart Beacon Maximum", smartBeaconMaximumInterval == nil || smartBeaconMaximumInterval == actual.smartBeaconMaximumInterval),
            ("Mic-E", micEEnabled == actual.micEEnabled),
            ("Mic-E Type", micEType == nil || micEType == actual.micEType),
            ("Time to Live", timeToLive == actual.timeToLive),
            ("Maximum Forwards", maxFwdTimes == actual.maxFwdTimes)
        ]
        let mismatches = checks.filter { !$0.1 }.map(\.0)
        guard mismatches.isEmpty else { throw BeaconSaveError.unconfirmed(mismatches) }
    }
}
