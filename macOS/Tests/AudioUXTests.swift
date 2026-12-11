import XCTest
import Foundation
import CoreGraphics
import FieldHTMacCore

final class AudioUXTests: XCTestCase {
    func testSetupOffersTheNextActionInOrder() {
        func state(connected: Bool = true, connecting: Bool = false, supported: Bool = true,
                   enabled: Bool = true, opening: Bool = false, armed: Bool = true, issue: String? = nil) -> AudioConsoleReadiness {
            .resolve(connected: connected, connecting: connecting, supportsAudio: supported,
                     audioEnabled: enabled, audioConnecting: opening, armed: armed, transmitIssue: issue)
        }
        XCTAssertEqual(state(connected: false, enabled: false, armed: false), .connectRadio)
        XCTAssertEqual(state(connected: false, connecting: true), .connecting)
        XCTAssertEqual(state(supported: false), .audioUnavailable)
        XCTAssertEqual(state(enabled: false, opening: true), .openingAudio)
        XCTAssertEqual(state(enabled: false, armed: false), .enableAudio)
        XCTAssertEqual(state(armed: false), .armPTT)
        XCTAssertEqual(state(), .ready)
    }

    func testReceiveOnlyOrLockedRadioNeverOffersToArmPTT() {
        let reason = "This channel is receive-only."
        let state = AudioConsoleReadiness.resolve(connected: true, connecting: false, supportsAudio: true,
                                                  audioEnabled: true, audioConnecting: false, armed: false, transmitIssue: reason)
        XCTAssertEqual(state, .transmitUnavailable(reason))
        XCTAssertEqual(state.detail, reason)
        XCTAssertEqual(AudioConsoleReadiness.resolve(connected: true, connecting: false, supportsAudio: true,
                                                     audioEnabled: false, audioConnecting: false, armed: false, transmitIssue: reason), .enableAudio)
    }

    func testConsoleUsesAtMostTwoColumnsAndStaysWithinBounds() {
        for width: CGFloat in [0, 320, 542, 655, 656, 900, 1600, 2400] {
            let metrics = ConsoleGridMetrics(width: width)
            let frames = metrics.frames(heights: [240, 300, 160, 180])
            XCTAssertEqual(frames.count, 4)
            XCTAssertEqual(metrics.columns, width < 656 ? 1 : 2)
            for frame in frames {
                XCTAssertGreaterThanOrEqual(frame.minX, 0)
                XCTAssertLessThanOrEqual(frame.maxX, width + 0.001)
            }
        }
    }

    func testConsoleRowsAlignAndLeaveNoExtraTrailingSpace() {
        let frames = ConsoleGridMetrics(width: 900).frames(heights: [240, 300, 160, 180])
        XCTAssertEqual(frames[0].minY, frames[1].minY)
        XCTAssertEqual(frames[0].height, 300)
        XCTAssertEqual(frames[2].minY, 316)
        XCTAssertEqual(frames[2].height, 180)
        XCTAssertEqual(frames.last!.maxY, 496)
        XCTAssertTrue(ConsoleGridMetrics(width: 900).frames(heights: []).isEmpty)
    }
}
