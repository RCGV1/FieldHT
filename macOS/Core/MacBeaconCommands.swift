import Foundation
import FieldHTProtocol

extension MacCommandClient {
    public func readBeaconSettings(firmwareVersion: Int = 0) async throws -> BeaconSettings {
        if firmwareVersion >= 147 {
            do {
                return try ProtocolDecoder.decodeBeaconSettings(
                    await request(.readBSSSettings, body: Data([3]), timeoutBehavior: .quarantineCommand)
                )
            } catch MacRadioError.rejected(1) {
            } catch MacRadioError.rejected(5) {}
        }
        return try ProtocolDecoder.decodeBeaconSettings(
            await request(.readBSSSettings, body: Data([2]), timeoutBehavior: .quarantineCommand)
        )
    }

    public func writeBeaconSettings(_ draft: BeaconSettings, from baseline: BeaconSettings, firmwareVersion: Int = 0) async throws -> BeaconSettings {
        let latest = try await readBeaconSettings(firmwareVersion: firmwareVersion)
        let expected = try draft.mergingChanges(from: baseline, into: latest)
        _ = try await request(.writeBSSSettings, body: ProtocolEncoder.encodeBeaconSettings(expected))
        let confirmed = try await readBeaconSettings(firmwareVersion: firmwareVersion)
        try expected.confirmReadback(confirmed)
        return confirmed
    }
}
