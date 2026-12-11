import Foundation
import XCTest
import FieldHTProtocol

final class MacKISSReceiverTests: XCTestCase {
    func testReconnectDropsPartialFramesAndRecoversFromOversizeAndBadEscape() {
        var receiver = KISSReceiver()
        receiver.setSubscribed(true)
        XCTAssertTrue(receiver.receive(Data([0xC0, 0x00, 0x41])).isEmpty)
        receiver.setSubscribed(false)
        XCTAssertTrue(receiver.receive(Data([0x42, 0xC0])).isEmpty)
        receiver.setSubscribed(true)
        XCTAssertTrue(receiver.receive(Data([0x42, 0xC0])).isEmpty)
        XCTAssertTrue(receiver.receive(Data([0x00]) + Data(repeating: 0x41, count: 331) + Data([0xC0])).isEmpty)
        XCTAssertTrue(receiver.receive(Data([0x00, 0xDB, 0x00, 0xC0])).isEmpty)
        let frame = APRSFrame(source: "N0CALL", destination: "APRS", information: ">Offline KISS")
        XCTAssertTrue(receiver.receive(Data([0x00]) + frame.ax25Data).isEmpty)
        let decoded = receiver.receive(Data([0xC0])).compactMap { APRSFrame(ax25Data: $0.payload) }
        XCTAssertEqual(decoded, [frame])
    }
}
