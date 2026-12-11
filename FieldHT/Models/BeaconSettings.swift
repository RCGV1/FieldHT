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

/// Beacon settings
public struct BeaconSettings: Codable, Equatable {
    // Retained from the radio so writes preserve bits FieldHT does not model yet.
    var rawProtocolPayload: Data?
    public var maxFwdTimes: Int
    public var timeToLive: Int
    public var pttReleaseSendLocation: Bool
    public var pttReleaseSendIDInfo: Bool
    public var pttReleaseSendBSSUserID: Bool
    public var shouldShareLocation: Bool
    public var sendPwrVoltage: Bool
    public var packetFormat: PacketFormat
    public var allowPositionCheck: Bool
    public var aprsSSID: Int
    public var smartBeaconEnabled: Bool
    public var micEEnabled: Bool
    public var sendIDByAPRS: Bool
    public var smartBeaconMinimumInterval: Int?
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
        smartBeaconMinimumInterval: Int? = nil,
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
        self.smartBeaconMinimumInterval = smartBeaconMinimumInterval
        self.smartBeaconMaximumInterval = smartBeaconMaximumInterval
        self.locationShareInterval = locationShareInterval
        self.bssUserID = bssUserID
        self.pttReleaseIDInfo = pttReleaseIDInfo
        self.beaconMessage = beaconMessage
        self.aprsSymbol = aprsSymbol
        self.aprsCallsign = aprsCallsign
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
            smartBeaconMinimumInterval: nil,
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

    /// Use the latest frame's size and opaque bits when serializing a draft.
    public func preservingWireFormat(of current: BeaconSettings) -> BeaconSettings {
        var updated = self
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
            ("Location on PTT Release", pttReleaseSendLocation == actual.pttReleaseSendLocation),
            ("ID on PTT Release", pttReleaseSendIDInfo == actual.pttReleaseSendIDInfo),
            ("BSS ID on PTT Release", pttReleaseSendBSSUserID == actual.pttReleaseSendBSSUserID),
            ("Include Battery Voltage", sendPwrVoltage == actual.sendPwrVoltage),
            ("Allow Position Check", allowPositionCheck == actual.allowPositionCheck),
            ("Smart Beacon", smartBeaconEnabled == actual.smartBeaconEnabled),
            ("Smart Beacon Maximum", smartBeaconMaximumInterval == nil || smartBeaconMaximumInterval == actual.smartBeaconMaximumInterval),
            ("Mic-E", micEEnabled == actual.micEEnabled),
            ("Send ID by APRS", sendIDByAPRS == actual.sendIDByAPRS),
            ("Time to Live", timeToLive == actual.timeToLive),
            ("Maximum Forwards", maxFwdTimes == actual.maxFwdTimes)
        ]
        let mismatches = checks.filter { !$0.1 }.map(\.0)
        guard mismatches.isEmpty else { throw BeaconSaveError.unconfirmed(mismatches) }
    }
}
