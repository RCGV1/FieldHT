import XCTest
import Foundation
@testable import FieldHTMacCore

private actor PacketSink {
    var packets = [Data]()
    func append(_ packet: Data) { packets.append(packet) }
}

final class AudioReliabilityTests: XCTestCase {
    private func blockUI(for seconds: TimeInterval) { Foundation.Thread.sleep(forTimeInterval: seconds) }
    func testReceivePrerollPreservesOrderAndReprimesAfterAnUnderrun() {
        var jitter = ReceiveJitterBuffer(prerollSamples: 6, maximumSamples: 10)
        jitter.append([1, 2, 3]); XCTAssertTrue(jitter.drain().isEmpty)
        jitter.append([4, 5, 6]); XCTAssertEqual(jitter.drain(), [[1, 2, 3], [4, 5, 6]])
        jitter.append([7]); XCTAssertEqual(jitter.drain(), [[7]])
        XCTAssertTrue(jitter.reprime())
        jitter.append([8]); XCTAssertTrue(jitter.drain().isEmpty)
        XCTAssertEqual(jitter.drain(force: true), [[8]])
        XCTAssertEqual(jitter.discardedSamples, 0)
    }

    func testReceiveBacklogIsBoundedAndKeepsNewestAudio() {
        var jitter = ReceiveJitterBuffer(prerollSamples: 3, maximumSamples: 5)
        jitter.append([1, 2, 3]); jitter.append([4, 5, 6])
        XCTAssertEqual(jitter.sampleCount, 3)
        XCTAssertEqual(jitter.discardedSamples, 3)
        XCTAssertEqual(jitter.drain(), [[4, 5, 6]])
        jitter.append(Array(0...9)); XCTAssertEqual(jitter.sampleCount, 5)
        XCTAssertEqual(jitter.drain(), [[5, 6, 7, 8, 9]])
        jitter.reset(); XCTAssertFalse(jitter.primed); XCTAssertEqual(jitter.discardedSamples, 0)
    }

    func testMicrophoneDeliveryWaitsForPrerollAndReleasesOnce() async throws {
        let stream = AudioTransmission(prerollPackets: 4)
        let sink = PacketSink()
        let task = Task { await stream.run(sender: { await sink.append($0) }, timeLimit: .seconds(1)) }
        for i in 0..<3 { stream.enqueue(Data([UInt8(i)])) }
        try await Task.sleep(for: .milliseconds(20))
        let before = await sink.packets; XCTAssertTrue(before.isEmpty)
        stream.enqueue(Data([3]))
        try await Task.sleep(for: .milliseconds(20))
        stream.cancel()
        let outcome = await task.value
        let packets = await sink.packets
        XCTAssertEqual(packets, (0..<4).map { Data([UInt8($0)]) } + [RadioAudioFramer.endTransmission])
        XCTAssertNil(outcome.streamError); XCTAssertNil(outcome.releaseError)
    }

    func testOverflowStopsInsteadOfSendingOldMicrophoneAudio() async {
        let stream = AudioTransmission(capacity: 2)
        XCTAssertTrue(stream.enqueue(Data([1]))); XCTAssertTrue(stream.enqueue(Data([2])))
        XCTAssertFalse(stream.enqueue(Data([3])))
        let sink = PacketSink()
        let outcome = await stream.run(sender: { await sink.append($0) }, timeLimit: .seconds(1))
        let packets = await sink.packets
        XCTAssertEqual(packets, [RadioAudioFramer.endTransmission])
        XCTAssertNotNil(outcome.streamError)
    }

    func testStalledMicrophoneReleasesBeforeOverallTimeLimit() async {
        let stream = AudioTransmission(inputTimeout: .milliseconds(20))
        let sink = PacketSink()
        let start = ContinuousClock.now
        let outcome = await stream.run(sender: { await sink.append($0) }, timeLimit: .seconds(1))
        XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(500))
        XCTAssertNotNil(outcome.streamError)
        let packets = await sink.packets; XCTAssertEqual(packets.last, RadioAudioFramer.endTransmission)
    }

    @MainActor func testAudioDeliveryAndSafetyDeadlineDoNotNeedTheMainExecutor() async throws {
        let stream = AudioTransmission(packets: (0..<100).map { Data([UInt8($0)]) })
        let sink = PacketSink()
        let ready = expectation(description: "background stream started")
        let task = Task.detached {
            ready.fulfill()
            return await stream.run(sender: { await sink.append($0) }, timeLimit: .milliseconds(50))
        }
        await fulfillment(of: [ready], timeout: 1)
        blockUI(for: 0.15)
        let packets = await sink.packets
        XCTAssertGreaterThan(packets.count, 1)
        XCTAssertEqual(packets.last, RadioAudioFramer.endTransmission)
        let outcome = await task.value; XCTAssertNil(outcome.releaseError)
    }

    func testCancellationStillSendsReleaseAndDiscardsBufferedAudio() async throws {
        let stream = AudioTransmission(prerollPackets: 1)
        let sink = PacketSink()
        let task = Task { await stream.run(sender: { await sink.append($0) }, timeLimit: .seconds(1)) }
        stream.enqueue(Data([9]))
        try await Task.sleep(for: .milliseconds(10))
        task.cancel()
        _ = await task.value
        XCTAssertFalse(stream.enqueue(Data([10])))
        let packets = await sink.packets
        XCTAssertEqual(packets.filter { $0 == RadioAudioFramer.endTransmission }.count, 1)
    }
}
