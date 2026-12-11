import Foundation
import XCTest
@testable import FieldHT

final class KISSReceiverTests: XCTestCase {
    func testFragmentedAndCoalescedNotifications() {
        var receiver = KISSReceiver()
        receiver.setSubscribed(true)
        XCTAssertTrue(receiver.receive(Data([0xC0, 0x20, 0x41, 0xDB])).isEmpty)
        let packets = receiver.receive(Data([0xDC, 0xDB, 0xDD, 0xC0, 0x01, 0x10, 0xC0, 0x00, 0x42, 0xC0]))
        XCTAssertEqual(packets.map(\.port), [2, 0])
        XCTAssertEqual(packets.map(\.payload), [Data([0x41, 0xC0, 0xDB]), Data([0x42])])
    }

    func testNotificationErrorDropsPartialFrameWithoutUnsubscribing() {
        var receiver = KISSReceiver()
        receiver.setSubscribed(true)
        XCTAssertTrue(receiver.receive(Data([0xC0, 0x00, 0x41, 0xDB])).isEmpty)
        receiver.discardPartialFrame()
        XCTAssertTrue(receiver.receive(Data([0xDC, 0xC0])).isEmpty)
        XCTAssertEqual(receiver.receive(Data([0x00, 0x42, 0xC0])).map(\.payload), [Data([0x42])])
    }

    func testReconnectionDiscardsOldEscapeAndRequiresSubscription() {
        var receiver = KISSReceiver()
        for _ in 0..<6 {
            receiver.setSubscribed(true)
            XCTAssertTrue(receiver.receive(Data([0xC0, 0x00, 0x41, 0xDB])).isEmpty)
            receiver.setSubscribed(false)
            XCTAssertTrue(receiver.receive(Data([0xDC, 0xC0, 0x00, 0x42, 0xC0])).isEmpty)
            receiver.setSubscribed(true)
            XCTAssertTrue(receiver.receive(Data([0xDC, 0xC0])).isEmpty)
            XCTAssertEqual(receiver.receive(Data([0x00, 0x43, 0xC0])).map(\.payload), [Data([0x43])])
        }
    }
}
