import XCTest
@testable import FieldHT

final class ReviewedChannelWriteTests: XCTestCase {
    func testReviewedSlotsUseEmptiesFirstAndRequireOptInToReplace() {
        let incoming = [Channel.empty(), Channel.empty(), Channel.empty()]
        var occupied = Channel.empty(channelID: 0)
        occupied.name = "Existing"
        var protected = Channel.empty(channelID: 1)
        protected.fixedFreq = true
        let slots = [occupied, protected, Channel.empty(channelID: 5), Channel.empty(channelID: 3)]

        let emptyOnly = ReviewedChannelWrite.allocate(incoming, to: slots, allowingReplacement: false)
        XCTAssertEqual(emptyOnly.map(\.id), [3, 5])
        XCTAssertTrue(emptyOnly.allSatisfy { !$0.replacesChannel })

        let withReplacement = ReviewedChannelWrite.allocate(incoming, to: slots, allowingReplacement: true)
        XCTAssertEqual(withReplacement.map(\.id), [3, 5, 0])
        XCTAssertEqual(withReplacement.map(\.channel.channelID), [3, 5, 0])
        XCTAssertEqual(withReplacement.last?.replacesChannel, true)
        XCTAssertEqual(withReplacement.last?.previous.name, "Existing")
    }
}
