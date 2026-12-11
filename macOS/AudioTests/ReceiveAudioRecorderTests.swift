import XCTest
import AVFoundation
import FieldHTMacCore
@testable import FieldHTMac

private enum RecordingFailure: Error { case diskFull }

private final class RecordingProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var pcm = [Int16]()
    private var failures = [UUID]()
    private var receivedFrames = 0
    var samples: [Int16] { lock.lock(); defer { lock.unlock() }; return pcm }
    var errors: [UUID] { lock.lock(); defer { lock.unlock() }; return failures }
    var frames: Int { lock.lock(); defer { lock.unlock() }; return receivedFrames }
    func append(_ samples: [Int16]) { lock.lock(); pcm.append(contentsOf: samples); lock.unlock() }
    func failed(_ id: UUID) { lock.lock(); failures.append(id); lock.unlock() }
    func received(_ count: Int) { lock.lock(); receivedFrames = count; lock.unlock() }
}

private final class TestRecordingSink: AudioRecordingSink, @unchecked Sendable {
    let probe: RecordingProbe
    let beforeWrite: @Sendable () throws -> Void
    init(probe: RecordingProbe, beforeWrite: @escaping @Sendable () throws -> Void = {}) {
        self.probe = probe; self.beforeWrite = beforeWrite
    }
    func write(_ samples: [Int16]) throws { try beforeWrite(); probe.append(samples) }
}

final class ReceiveAudioRecorderTests: XCTestCase {
    private let url = URL(fileURLWithPath: "/tmp/fieldht-recorder-test.wav")

    private func start(_ recorder: ReceiveAudioRecorder, id: UUID, url: URL? = nil) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            recorder.start(url ?? self.url, id: id) { continuation.resume(with: $0) }
        }
    }

    func testCancelledQueuedOpenDoesNotCreateOrTruncateAFile() async throws {
        let probe = RecordingProbe(), release = DispatchSemaphore(value: 0)
        let entered = expectation(description: "first open blocked")
        let firstURL = URL(fileURLWithPath: "/tmp/fieldht-first.wav")
        let secondURL = URL(fileURLWithPath: "/tmp/fieldht-cancelled.wav")
        let sink = TestRecordingSink(probe: probe)
        let recorder = ReceiveAudioRecorder(makeSink: { url in
            if url == firstURL { entered.fulfill(); release.wait() }
            else { XCTFail("Cancelled recording must not open its output file") }
            return sink
        })
        let first = Task { try await self.start(recorder, id: UUID(), url: firstURL) }
        await fulfillment(of: [entered], timeout: 1)
        let secondID = UUID()
        let completion = expectation(description: "cancelled open completed")
        recorder.start(secondURL, id: secondID) { result in
            switch result {
            case .success: XCTFail("Expected cancellation")
            case .failure(let error): XCTAssertTrue(error is CancellationError)
            }
            completion.fulfill()
        }
        recorder.stop(matching: secondID)
        release.signal()
        try await first.value
        await fulfillment(of: [completion], timeout: 1)
        recorder.stop(); await recorder.waitForPendingWrites()
    }

    func testDiskFailureStopsOnlyTheRecordingAndReportsOnce() async throws {
        let probe = RecordingProbe()
        let sink = TestRecordingSink(probe: probe, beforeWrite: { throw RecordingFailure.diskFull })
        let recorder = ReceiveAudioRecorder(makeSink: { _ in sink })
        recorder.onError = { _, id in probe.failed(id) }
        let id = UUID()
        try await start(recorder, id: id)
        XCTAssertTrue(recorder.append([1, 2, 3], id: id))
        _ = recorder.append([4, 5, 6], id: id)
        await recorder.waitForPendingWrites()
        XCTAssertEqual(probe.errors, [id]); XCTAssertTrue(probe.samples.isEmpty)
        XCTAssertFalse(recorder.append([7], id: id))
    }

    func testSlowDiskQueueHasABoundedBacklog() async throws {
        let probe = RecordingProbe(), release = DispatchSemaphore(value: 0)
        let entered = expectation(description: "disk write blocked")
        let sink = TestRecordingSink(probe: probe, beforeWrite: { entered.fulfill(); release.wait() })
        let recorder = ReceiveAudioRecorder(maximumSamples: 3, makeSink: { _ in sink })
        recorder.onError = { _, id in probe.failed(id) }
        let id = UUID()
        try await start(recorder, id: id)
        XCTAssertTrue(recorder.append([1, 2, 3], id: id))
        await fulfillment(of: [entered], timeout: 1)
        XCTAssertFalse(recorder.append([4], id: id))
        XCTAssertFalse(recorder.append([5], id: id))
        release.signal()
        await recorder.waitForPendingWrites()
        XCTAssertEqual(probe.samples, [1, 2, 3]); XCTAssertEqual(probe.errors, [id])
    }

    func testOldRecordingStopCannotCloseItsReplacement() async throws {
        let probe = RecordingProbe(), first = UUID(), second = UUID()
        let sink = TestRecordingSink(probe: probe)
        let recorder = ReceiveAudioRecorder(makeSink: { _ in sink })
        try await start(recorder, id: first)
        try await start(recorder, id: second)
        recorder.stop(matching: first)
        XCTAssertFalse(recorder.append([1], id: first))
        XCTAssertTrue(recorder.append([2], id: second))
        await recorder.waitForPendingWrites()
        XCTAssertEqual(probe.samples, [2])
        recorder.stop(); await recorder.waitForPendingWrites()
    }

    func testStoppedRecordingRejectsFurtherSamplesAndFlushesWAVHeader() async throws {
        let recorder = ReceiveAudioRecorder(), id = UUID()
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("FieldHT-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        try await start(recorder, id: id, url: fileURL)
        let samples = (0..<1024).map { Int16($0.isMultiple(of: 2) ? 16_000 : -16_000) }
        XCTAssertTrue(recorder.append(samples, id: id))
        recorder.stop(matching: id)
        XCTAssertFalse(recorder.append([0], id: id))
        await recorder.waitForPendingWrites()
        let file = try AVAudioFile(forReading: fileURL)
        XCTAssertEqual(file.length, 1024); XCTAssertEqual(file.processingFormat.sampleRate, 32_000)
        let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024)!
        try file.read(into: pcm)
        XCTAssertEqual(pcm.floatChannelData![0][0], Float(16_000) / 32768, accuracy: 0.0001)
    }

    @MainActor
    func testSwitchingPlaybackOutputsKeepsSilentReceiveRecordingIntact() async throws {
        let routing = MacAudioOutputRouting()
        guard let main = routing.current, let alternate = routing.devices.first(where: {
            $0.id != main.id && !$0.name.localizedCaseInsensitiveContains("Aggregate")
        }) else { throw XCTSkip("Two host playback outputs are required for this local audio fixture.") }
        let probe = RecordingProbe()
        let recorder = ReceiveAudioRecorder(makeSink: { _ in TestRecordingSink(probe: probe) })
        let worker = try AudioDSPWorker(recorder: recorder)
        let generation = UUID()
        worker.configureMonitor(enabled: true, volume: 0, generation: generation)
        worker.setReceiveEnabled(true, generation: generation)
        worker.onError = { error, _ in XCTFail("Could not switch receive playback: \(error.localizedDescription)") }
        defer { worker.reset() }
        let recording = UUID()
        try await worker.startRecording(url, id: recording)
        let codec = try SBCCodec()
        let frame = RadioAudioFramer.encode(payload: try codec.encode([Int16](repeating: 0, count: 128)[...]))
        let routes = [main.objectID, alternate.objectID, nil, main.objectID]
        let framesPerRoute = 16
        for output in routes {
            worker.setOutputDevice(output)
            for _ in 0..<framesPerRoute { worker.receive(frame) }
            worker.receive(RadioAudioFramer.endTransmission)
        }
        await withCheckedContinuation { continuation in
            worker.queue.async { continuation.resume() }
        }
        worker.stopRecording(matching: recording)
        await worker.finishRecording()
        XCTAssertEqual(probe.samples.count, routes.count * framesPerRoute * 128)
        XCTAssertTrue(probe.samples.allSatisfy { $0 == 0 })
    }

    func testShortReceiveBurstReportsAnUnavailableOutput() async throws {
        let worker = try AudioDSPWorker()
        defer { worker.reset() }
        let generation = UUID()
        let reported = expectation(description: "receive output error")
        worker.onError = { _, receivedGeneration in
            XCTAssertEqual(receivedGeneration, generation)
            reported.fulfill()
        }
        worker.configureMonitor(enabled: true, volume: 0, generation: generation)
        worker.setReceiveEnabled(true, generation: generation)
        worker.setOutputDevice(0x7fff_fffe)

        let codec = try SBCCodec()
        let frame = RadioAudioFramer.encode(payload: try codec.encode([Int16](repeating: 0, count: 128)[...]))
        worker.receive(frame)
        worker.receive(RadioAudioFramer.endTransmission)
        await fulfillment(of: [reported], timeout: 1)
    }

    func testSlowDiskDoesNotBlockReceiveDecoding() async throws {
        let probe = RecordingProbe(), release = DispatchSemaphore(value: 0)
        let entered = expectation(description: "recording writer blocked")
        let processed = expectation(description: "receive worker still progresses")
        let sink = TestRecordingSink(probe: probe, beforeWrite: { entered.fulfill(); release.wait() })
        let recorder = ReceiveAudioRecorder(makeSink: { _ in sink })
        let worker = try AudioDSPWorker(recorder: recorder)
        let generation = UUID()
        worker.configureMonitor(enabled: false, volume: 0, generation: generation)
        worker.setReceiveEnabled(true, generation: generation)
        worker.onReceive = { _, stats, _ in probe.received(stats.frames) }
        try await worker.startRecording(url, id: UUID())
        let codec = try SBCCodec()
        let frame = RadioAudioFramer.encode(payload: try codec.encode([Int16](repeating: 0, count: 128)[...]))
        worker.receive(frame)
        await fulfillment(of: [entered], timeout: 1)
        worker.stopRecording(matching: nil)
        worker.receive(frame); worker.receive(RadioAudioFramer.endTransmission)
        worker.queue.async { processed.fulfill() }
        await fulfillment(of: [processed], timeout: 1)
        XCTAssertEqual(probe.frames, 2)
        release.signal()
        await worker.finishRecording()
        worker.reset()
    }
}
