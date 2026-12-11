import XCTest
import FieldHTMacCore

final class PushToTalkStateTests: XCTestCase {
    func testHoldOwnershipAndKeyRepeat() {
        var ptt = PushToTalkState()
        XCTAssertEqual(ptt.press(.pointer, permitted: false), .none)
        XCTAssertFalse(ptt.requested)
        XCTAssertEqual(ptt.press(.keyboard, permitted: true), .start)
        XCTAssertEqual(ptt.press(.keyboard, permitted: true), .none)
        XCTAssertEqual(ptt.press(.pointer, permitted: true), .none)
        XCTAssertEqual(ptt.release(.keyboard), .none)
        XCTAssertTrue(ptt.requested)
        XCTAssertEqual(ptt.release(.pointer), .stop)
        XCTAssertEqual(ptt.release(.pointer), .none)
    }

    func testLatchedPTTCanAlwaysBeReleasedEvenWhenPermissionChanges() {
        var ptt = PushToTalkState()
        XCTAssertEqual(ptt.toggle(permitted: true), .start)
        XCTAssertTrue(ptt.latched)
        XCTAssertEqual(ptt.toggle(permitted: false), .stop)
        XCTAssertFalse(ptt.requested)
        XCTAssertEqual(ptt.toggle(permitted: false), .none)
    }

    func testFocusLossClearsEverySource() {
        var ptt = PushToTalkState()
        _ = ptt.press(.pointer, permitted: true)
        _ = ptt.press(.keyboard, permitted: true)
        ptt.cancel()
        XCTAssertFalse(ptt.requested)
        XCTAssertEqual(ptt.release(.keyboard), .none)
    }
}

final class AudioMeterTests: XCTestCase {
    func testLevelsHandleSilenceClippingAndInt16Minimum() {
        XCTAssertEqual(AudioLevel(samples: []).rmsDB, -60)
        let clipping = AudioLevel(samples: [-32768, 32767])
        XCTAssertEqual(clipping.clippedSamples, 2)
        XCTAssertEqual(clipping.peak, 1)
        XCTAssertGreaterThan(clipping.rmsDB, -0.1)
        XCTAssertEqual(AudioLevel(rms: .nan, peak: .infinity).rms, 0)
    }

    func testMetersDecayWithoutAdditionalPacketsAndPeakHolds() {
        var meter = MeterSnapshot()
        meter.update(AudioLevel(rms: 0.5, peak: 1, clippedSamples: 1), at: 10)
        meter.update(AudioLevel(rms: 0.1, peak: 0.2), at: 10.1)
        XCTAssertEqual(meter.displayPeak(at: 10.7), 1, accuracy: 0.0001)
        XCTAssertLessThan(meter.displayRMS(at: 12), 0.001)
        XCTAssertLessThan(meter.displayPeak(at: 13), 0.01)
        XCTAssertTrue(meter.isClipping(at: 11))
        XCTAssertFalse(meter.isClipping(at: 12))
    }

    func testHistoryIsBoundedAndQueueUnitsAreCorrect() {
        var meter = MeterSnapshot()
        for i in 0..<500 { meter.update(AudioLevel(rms: 0.2), at: Double(i) / 10) }
        XCTAssertEqual(meter.history.count, 100)
        var statistics = ReceiveAudioStatistics()
        statistics.bufferedSamples = 3200
        XCTAssertEqual(statistics.bufferedMilliseconds, 100)
    }
}
