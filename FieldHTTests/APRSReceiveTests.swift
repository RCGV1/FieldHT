import Foundation
import XCTest
@testable import FieldHT

final class APRSReceiveTests: XCTestCase {
    func testIGateLoginRequiresExactVerificationForConfiguredCallsign() {
        let parse = { (line: String) in APRSIGateService.loginResult(line, expectedCallsign: "N0CALL-7") }
        XCTAssertEqual(parse("# logresp n0call-7 verified, server TEST"), true)
        XCTAssertEqual(parse("# logresp N0CALL-7 unverified, server TEST"), false)
        XCTAssertEqual(parse("# logresp N0CALL-7 invalid"), false)
        XCTAssertEqual(parse("# logresp N0CALL-7"), false)
        XCTAssertEqual(parse("# logresp OTHER verified, server TEST"), false)
        XCTAssertNil(parse("# server banner"))
        XCTAssertNil(parse("W1AW>APRS:>logresp N0CALL-7 verified"))
    }

    func testFragmentMissingItsAdvertisedChannelThrows() {
        XCTAssertThrowsError(try ProtocolDecoder.decodeTncDataFragment(Data([0xC0]))) { error in
            guard case BitfieldError.endOfStream = error else {
                return XCTFail("Expected a truncation error, got \(error)")
            }
        }
    }

    func testFragmentsRejectConflictingChannelsAndAcceptMissingChannel() {
        let frame = APRSFrame(source: "N0CALL", destination: "APRS", information: ">Simulator check").ax25Data
        XCTAssertFalse(frame.isEmpty)
        var assembler = TncPacketAssembler()
        let start = TncDataFragment(isFinalFragment: false, fragmentID: 0, data: frame.prefix(12), channelID: 3)
        let tail = TncDataFragment(isFinalFragment: true, fragmentID: 1, data: Data(frame.dropFirst(12)), channelID: 4)
        let untaggedTail = TncDataFragment(isFinalFragment: true, fragmentID: 1, data: tail.data)
        XCTAssertNil(assembler.append(start))
        XCTAssertNil(assembler.append(tail))
        XCTAssertNil(assembler.append(untaggedTail))
        XCTAssertNil(assembler.append(start))
        XCTAssertEqual(assembler.append(untaggedTail), frame)
    }
}
