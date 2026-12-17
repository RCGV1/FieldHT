import Foundation
import FieldHTProtocol

public typealias MacChannelRow = SlotChannelRow

public enum MacChannelImport {
    public static func read(at url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: 65_537) ?? Data()
        guard data.count <= 65_536, let text = String(data: data, encoding: .utf8) else {
            throw MacRadioError.unsupported("Choose a UTF-8 CSV file up to 64 KB.")
        }
        return text
    }

    public static func parse(_ text: String, slotCount: Int) throws -> [MacChannelRow] {
        try SlotChannelCSV.parse(text, slotCount: slotCount)
    }

    public static func missingNames(in channels: [Channel]) -> [MacChannelRow] {
        channels.compactMap { channel in
            guard channel.channelID < 250, channel.rxFreq > 0,
                  channel.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return MacChannelRow(id: channel.channelID, rx: nil, tx: nil, name: nil)
        }
    }

    /// Change only edited bits so unknown per-channel fields survive read-modify-write.
    public static func patch(_ raw: Data, from original: Channel, to updated: Channel) throws -> Data {
        try ProtocolEncoder.patchChannelPayload(raw, from: original, to: updated)
    }
}
