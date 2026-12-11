import Foundation
import FieldHTProtocol

extension MacCommandClient {
    public func readBeaconSettings() async throws -> BeaconSettings {
        try ProtocolDecoder.decodeBeaconSettings(
            await request(.readBSSSettings, body: Data([2]), timeoutBehavior: .quarantineCommand)
        )
    }

    public func writeBeaconSettings(_ draft: BeaconSettings) async throws -> BeaconSettings {
        let validated = try draft.validatedForWriting()
        let latest = try await readBeaconSettings()
        let expected = validated.preservingWireFormat(of: latest)
        _ = try await request(.writeBSSSettings, body: ProtocolEncoder.encodeBeaconSettings(expected))
        let confirmed = try await readBeaconSettings()
        try expected.confirmReadback(confirmed)
        return confirmed
    }
}
