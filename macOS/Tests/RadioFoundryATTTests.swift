import Foundation
import XCTest
@testable import FieldHTMacCore

final class RadioFoundryATTTests: XCTestCase {
    func testRejectsUnsupportedFlagsAndTruncatedValue() {
        XCTAssertThrowsError(try RadioFoundryATTState(value: Data([1])))
        var bytes: [UInt8] = [1, 3, 220, 0, 0, 0, 0, 0, 1, 0, 0, 0]
        XCTAssertThrowsError(try RadioFoundryATTState(value: Data(bytes)))
        bytes[1] = 1
        XCTAssertEqual(try RadioFoundryATTState(value: Data(bytes)).rssi, 220)
    }

    func testReadsLiveRadioFoundryThroughFirmwareATT() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["FIELDHT_LIVE_RADIOFOUNDRY_ATT"] == "1")
        let port = ProcessInfo.processInfo.environment["FIELDHT_RADIOFOUNDRY_ATT_PORT"] ?? "8774"
        let client = RadioFoundryATTClient(port: try XCTUnwrap(UInt16(port)))
        try await client.connect()
        let state = try await client.readState()
        XCTAssertGreaterThan(state.frequencyHz, 0)
        XCTAssertGreaterThan(state.revision, 0)
        switch ProcessInfo.processInfo.environment["FIELDHT_RADIOFOUNDRY_EXPECT_MODE"] {
        case "rx":
            XCTAssertTrue(state.receiving)
            XCTAssertFalse(state.transmitting)
            XCTAssertEqual(state.rssi, 220)
        case "tx":
            XCTAssertFalse(state.receiving)
            XCTAssertTrue(state.transmitting)
            XCTAssertEqual(state.rssi, 0)
        case "idle":
            XCTAssertFalse(state.receiving)
            XCTAssertFalse(state.transmitting)
            XCTAssertEqual(state.rssi, 0)
        default: break
        }
        print("FieldHT native ATT preview read: \(state)")
        let packet = try await client.readKISSTestPacket()
        XCTAssertEqual(packet.source.callsign, "N0CALL")
        XCTAssertEqual(packet.destination.callsign, "APRF")
        XCTAssertEqual(packet.information, "RF")
        print("FieldHT native ATT KISS test: \(packet.source.callsign)>\(packet.destination.callsign):\(packet.information)")
    }
}
