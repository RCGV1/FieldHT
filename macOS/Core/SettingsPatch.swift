import Foundation
import FieldHTProtocol

public enum SettingsPatch {
    /// Change only the bits affected by a known field; preserve all opaque firmware bytes.
    public static func apply(to raw: Data, update: (inout Settings) -> Void) throws -> Data {
        var settings = try ProtocolDecoder.decodeSettings(raw)
        let before = ProtocolEncoder.encodeSettings(settings)
        update(&settings)
        let after = ProtocolEncoder.encodeSettings(settings)
        guard before.count == after.count, before.count <= raw.count else { throw MacRadioError.invalidPacket }
        var result = raw
        for index in before.indices { result[index] ^= before[index] ^ after[index] }
        return result
    }
}
