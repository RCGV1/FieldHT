import Foundation
import AVFoundation
import FieldHTMacCore

protocol AudioRecordingSink: AnyObject {
    func write(_ samples: [Int16]) throws
}

private final class WAVRecordingSink: AudioRecordingSink {
    private let file: AVAudioFile
    private let format = AVAudioFormat(standardFormatWithSampleRate: 32_000, channels: 1)!

    init(url: URL) throws {
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 32_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    func write(_ samples: [Int16]) throws {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (index, sample) in samples.enumerated() { buffer.floatChannelData![0][index] = Float(sample) / 32768 }
        try file.write(from: buffer)
    }
}

/// Disk I/O owns its own queue; admission is bounded across recording generations.
final class ReceiveAudioRecorder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "FieldHT.mac.recording", qos: .utility)
    private let lock = NSLock()
    private let maximumSamples: Int
    private let makeSink: @Sendable (URL) throws -> AudioRecordingSink
    private var acceptingID: UUID?
    private var queuedSamples = 0
    private var currentID: UUID?
    private var sink: AudioRecordingSink?
    var onError: (@Sendable (Error, UUID) -> Void)?

    init(maximumSamples: Int = 32_000, makeSink: @escaping @Sendable (URL) throws -> AudioRecordingSink = { try WAVRecordingSink(url: $0) }) {
        self.maximumSamples = max(1, maximumSamples); self.makeSink = makeSink
    }

    func start(_ url: URL, id: UUID, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        lock.lock(); acceptingID = id
        queue.async {
            guard self.isAccepting(id) else { completion(.failure(CancellationError())); return }
            self.sink = nil; self.currentID = nil
            do {
                self.sink = try self.makeSink(url); self.currentID = id
                completion(.success(()))
            } catch {
                self.stopAdmission(matching: id)
                completion(.failure(error))
            }
        }
        lock.unlock()
    }

    @discardableResult func append(_ samples: [Int16], id: UUID) -> Bool {
        guard !samples.isEmpty else { return true }
        lock.lock()
        guard acceptingID == id else { lock.unlock(); return false }
        guard samples.count <= maximumSamples - queuedSamples else {
            acceptingID = nil
            queue.async {
                self.fail(MacRadioError.transport("Recording stopped because disk writes could not keep up. Receive monitoring is unaffected."), id: id)
            }
            lock.unlock(); return false
        }
        queuedSamples += samples.count
        queue.async {
            defer { self.lock.lock(); self.queuedSamples -= samples.count; self.lock.unlock() }
            guard self.currentID == id else { return }
            do { try self.sink?.write(samples) }
            catch { self.fail(error, id: id) }
        }
        lock.unlock(); return true
    }

    func stop(matching id: UUID? = nil) {
        lock.lock()
        if id == nil || acceptingID == id { acceptingID = nil }
        queue.async {
            guard id == nil || self.currentID == id else { return }
            self.sink = nil; self.currentID = nil
        }
        lock.unlock()
    }

    func waitForPendingWrites() async {
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
    }

    private func stopAdmission(matching id: UUID) {
        lock.lock(); defer { lock.unlock() }
        if acceptingID == id { acceptingID = nil }
    }

    private func isAccepting(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }; return acceptingID == id
    }

    private func fail(_ error: Error, id: UUID) {
        guard currentID == id else { return }
        sink = nil; currentID = nil
        stopAdmission(matching: id)
        onError?(error, id)
    }
}
