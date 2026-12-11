#if DEBUG
import Foundation
import XCTest
import FieldHTProtocol
import FieldHTMacCore
@testable import FieldHTMac

@MainActor
final class MacOfflineIntegrationTests: XCTestCase {
    func testAPRSIdentityRequiresActualReadbackAndSurvivesReconnect() async throws {
        let peer = MacOfflineRadio()
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        XCTAssertFalse(session.canTransmit)

        var draft = try await session.readBeaconSettings()
        draft.packetFormat = .aprs
        draft.aprsCallsign = " n0call-7 "
        draft.aprsSymbol = "/b"
        draft.locationShareInterval = 60
        draft.beaconMessage = "Café"

        peer.ignoreNextBeaconWrite = true
        do {
            _ = try await session.saveBeaconSettings(draft)
            XCTFail("An acknowledgment alone must not count as a successful save")
        } catch BeaconSaveError.unconfirmed(let fields) {
            XCTAssertTrue(fields.contains("Packet Format"))
        }

        var invalid = draft
        invalid.aprsCallsign = "TOOLONG"
        do {
            _ = try await session.saveBeaconSettings(invalid)
            XCTFail("An invalid callsign must be rejected")
        } catch BeaconSaveError.invalid {}

        let saved = try await session.saveBeaconSettings(draft)
        XCTAssertEqual(saved.aprsCallsign, "N0CALL")
        XCTAssertEqual(saved.aprsSSID, 7)
        XCTAssertEqual(saved.aprsSymbol, "/b")
        XCTAssertEqual(saved.locationShareInterval, 60)
        XCTAssertEqual(saved.beaconMessage, "Café")

        XCTAssertEqual(session.settings?.kissEnabled, false)
        await session.updateSettings { $0.kissEnabled = true }
        XCTAssertEqual(session.settings?.kissEnabled, true)

        draft.aprsSymbol = "A#"
        peer.ignoreNextBeaconWrite = true
        do {
            _ = try await session.saveBeaconSettings(draft)
            XCTFail("An unchanged icon on the radio must be reported")
        } catch BeaconSaveError.unconfirmed(let fields) {
            XCTAssertEqual(fields, ["Icon"])
        }

        session.disconnect()
        try await connect(session)
        let reopened = try await session.readBeaconSettings()
        XCTAssertEqual(reopened.aprsCallsign, "N0CALL")
        XCTAssertEqual(reopened.aprsSSID, 7)
        XCTAssertEqual(reopened.aprsSymbol, "/b")
        XCTAssertEqual(reopened.beaconMessage, "Café")
        XCTAssertEqual(session.settings?.kissEnabled, true)
        session.disconnect()
    }

    func testBulkProgrammingVerifiesAndResumesAfterPartialFailure() async throws {
        let peer = MacOfflineRadio()
        let session = MacRadioSession(link: peer, offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        let input = """
        slot,rx,tx,name
        1,,,
        2,,,
        3,146.550,,"Café, FM"
        4,146.575,,123456789é
        """
        let rows = try MacChannelImport.parse(input, slotCount: 64)
        let plan = try await session.prepareBulkChannels(rows)
        XCTAssertEqual(plan.channels.map(\.name), ["Local Test", "CH 2", "Café, FM", "123456789"])
        XCTAssertTrue(plan.channels[3].txDisable)
        peer.rejectedSlot = 2
        var verified = 0
        do {
            try await session.programBulkChannels(plan, startingAt: 0, shouldStop: { false }) { verified += 1 }
            XCTFail("A rejected slot must pause the batch")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Slot 3")) }
        XCTAssertEqual(verified, 2)

        peer.rejectedSlot = nil
        try await session.programBulkChannels(plan, startingAt: verified, shouldStop: { verified == 3 }) {
            verified += 1
        }
        XCTAssertEqual(verified, 3)
        session.disconnect()
        try await connect(session)
        try await session.programBulkChannels(plan, startingAt: verified, shouldStop: { false }) { verified += 1 }
        XCTAssertEqual(verified, 4)
        XCTAssertEqual(session.channels.first { $0.channelID == 3 }?.name, "123456789")
        session.disconnect()
    }

    func testBulkBatchTiming() async throws {
        let session = MacRadioSession(link: MacOfflineRadio(), offlineRadios: [MacOfflineRadio.peer])
        try await connect(session)
        for count in [16, 64] {
            let text = (1...count).map { "\($0),146.550,,Memory \($0)" }.joined(separator: "\n")
            let rows = try MacChannelImport.parse(text, slotCount: 64)
            let prepareStart = ContinuousClock.now
            let plan = try await session.prepareBulkChannels(rows)
            let writeStart = ContinuousClock.now
            var verified = 0
            var ticks = 0
            let heartbeat = Task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
                    ticks += 1
                }
            }
            try await session.programBulkChannels(plan, startingAt: 0, shouldStop: { false }) { verified += 1 }
            heartbeat.cancel()
            XCTAssertEqual(verified, count)
            XCTAssertGreaterThan(ticks, 0)
            print("Mac fixture \(count) slots. Preview \(writeStart - prepareStart), program and readback \(ContinuousClock.now - writeStart), main actor ticks \(ticks).")
        }
        session.disconnect()
    }

    func testOutputSelectionPersistsWithoutChangingSystemDefault() throws {
        let suite = "FieldHT.OutputTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let routing = MacAudioOutputRouting(defaults: defaults)
        guard let defaultOutput = routing.current, let chosen = routing.devices.first else {
            throw XCTSkip("No Core Audio playback device is available.")
        }
        routing.select(chosen.id)
        XCTAssertEqual(routing.current, chosen)
        XCTAssertEqual(MacAudioOutputRouting(defaults: defaults).current, chosen)
        routing.select("unavailable-test-output")
        XCTAssertNil(routing.current)
        XCTAssertEqual(routing.selectedUID, "unavailable-test-output")
        routing.select(nil)
        XCTAssertEqual(routing.current, defaultOutput)
    }

    private func connect(_ session: MacRadioSession) async throws {
        session.connect(to: MacOfflineRadio.peer)
        let deadline = ContinuousClock.now + .seconds(4)
        while !(session.connected && !session.loadingChannels) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        guard session.connected && !session.loadingChannels else { throw MacRadioError.timedOut }
    }
}
#endif
