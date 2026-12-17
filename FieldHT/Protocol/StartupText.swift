import Foundation

/// Stock v147 uses the low three bytes as RGB. All-zero RGB selects the default foreground.
public enum StartupTextColor {
    public static func rgb(_ word: UInt32) -> UInt32? {
        let value = word & 0x00FF_FFFF
        return value == 0 ? nil : value
    }

    public static func encode(rgb: UInt32, preserving original: UInt32) -> UInt32 {
        defaultWord(preserving: original) | (rgb & 0x00FF_FFFF)
    }

    public static func defaultWord(preserving original: UInt32) -> UInt32 {
        original & 0xFF00_0000
    }
}

public struct StartupText: Equatable, Sendable {
    // Keep the command body and status-prefixed reply inside the GAIA envelope.
    public static let maxTextBytes = 250
    public static let maxLines = 6
    public let text: String
    public let color: UInt32

    public init(record: Data) throws {
        // v147 returns a success status with no record when startup text has never been set.
        // A zero color word uses the firmware's default foreground for a new message.
        if record.isEmpty {
            text = ""
            color = 0
            return
        }
        let raw = Array(record)
        guard (4...(4 + Self.maxTextBytes)).contains(raw.count) else { throw Failure.unexpectedReply }
        color = raw.prefix(4).reduce(0) { ($0 << 8) | UInt32($1) }
        let bytes = raw.dropFirst(4)
        let textBytes = bytes.last == 0 && raw.count.isMultiple(of: 2) ? bytes.dropLast() : bytes
        guard !textBytes.contains(0), let text = String(bytes: textBytes, encoding: .utf8) else {
            throw Failure.unexpectedReply
        }
        self.text = text
    }

    public static func supports(firmwareVersion: Int) -> Bool { firmwareVersion == 147 }

    // The v147 startup renderer splits on LF only. Leave spaces and empty rows intact.
    public static func normalizedLineEndings(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    public static func lineCount(in text: String) -> Int {
        text.utf8.reduce(1) { $1 == 0x0A ? $0 + 1 : $0 }
    }

    public static func validate(_ text: String) throws {
        guard text.utf8.count <= maxTextBytes else { throw Failure.tooLong }
        guard lineCount(in: text) <= maxLines else { throw Failure.tooManyLines }
        guard !text.unicodeScalars.contains(where: { $0.value != 10 && CharacterSet.controlCharacters.contains($0) }) else {
            throw Failure.controlCharacter
        }
    }

    @MainActor
    public static func save(_ text: String, color: UInt32? = nil, replacing previous: StartupText,
                            read: () async throws -> StartupText, write: (Data) async throws -> Void) async throws -> StartupText {
        let text = normalizedLineEndings(text)
        try validate(text)
        let current = try await read()
        guard current == previous else { throw Failure.changed }
        let newColor = color.map { StartupTextColor.encode(rgb: $0, preserving: current.color) } ?? current.color
        guard newColor != current.color || !current.text.utf8.elementsEqual(text.utf8) else { return current }
        let header = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: newColor >> $0) }
        try await write(Data(header) + Data(text.utf8))
        let confirmed = try await read()
        guard confirmed.color == newColor, confirmed.text.utf8.elementsEqual(text.utf8) else { throw Failure.unconfirmed }
        return confirmed
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.color == rhs.color && lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }

    public enum Failure: LocalizedError {
        case unexpectedReply, tooLong, tooManyLines, controlCharacter, changed, unconfirmed
        public var errorDescription: String? {
            switch self {
            case .unexpectedReply: "The radio returned an unexpected startup text record. Editing is unavailable."
            case .tooLong: "Startup text can use up to 250 UTF-8 bytes."
            case .tooManyLines: "Startup text can use up to six lines."
            case .controlCharacter: "Startup text contains an unsupported control character."
            case .changed: "The radio's startup text or color changed. Reload before saving."
            case .unconfirmed: "The radio did not return the startup text and color that were sent. Reload to check what it stored."
            }
        }
    }
}
