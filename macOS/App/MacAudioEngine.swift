import Foundation
import AVFoundation
import CoreAudio
import Observation
import FieldHTMacCore

/// All codec, converter and playback work stays on one queue, never the SwiftUI or audio render thread.
final class AudioDSPWorker: MacAudioProcessing, @unchecked Sendable {
    let queue = DispatchQueue(label: "FieldHT.mac.audio", qos: .userInitiated)
    private let codec: SBCCodec
    private var framer = RadioAudioFramer()
    private let playback = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var hasOutputSelection = false
    private var selectedOutput: AudioDeviceID?
    private var outputAvailable: Bool { !hasOutputSelection || selectedOutput != nil }
    private var microphone: AVAudioEngine?
    private let format = AVAudioFormat(standardFormatWithSampleRate: 32_000, channels: 1)!
    private var microphoneConverter: AVAudioConverter?
    private var microphoneGeneration: UUID?
    private var pendingPCM = [Int16]()
    private var scheduledSamples = 0
    private var playbackGeneration = UUID()
    private var jitter = ReceiveJitterBuffer()
    private var receiveRunActive = false
    private var receiveEnabled = false
    private let recorder: ReceiveAudioRecorder
    private var recordingID: UUID?
    private var lastReceiveMeter: TimeInterval = 0
    private var lastInputMeter: TimeInterval = 0
    private var monitorEnabled = true
    private var outputVolume: Float = 0.8
    private var streamGeneration = UUID()
    private var statistics = ReceiveAudioStatistics()
    private var reportedReceiveError = false
    var onReceive: (@Sendable (AudioLevel, ReceiveAudioStatistics, UUID) -> Void)?
    var onInput: (@Sendable (AudioLevel, UUID) -> Void)?
    var onError: (@Sendable (Error, UUID) -> Void)?
    var onRecordingError: (@Sendable (Error, UUID) -> Void)?

    init(recorder: ReceiveAudioRecorder = ReceiveAudioRecorder()) throws {
        self.recorder = recorder
        codec = try SBCCodec()
        playback.attach(player)
        playback.connect(player, to: playback.mainMixerNode, format: format)
        recorder.onError = { [weak self] error, id in self?.onRecordingError?(error, id) }
    }

    func setReceiveEnabled(_ enabled: Bool, generation: UUID) {
        queue.async { self.receiveEnabled = enabled; self.streamGeneration = generation }
    }

    func configureMonitor(enabled: Bool, volume: Float, generation: UUID) {
        queue.async {
            if enabled && !self.monitorEnabled { self.reportedReceiveError = false }
            self.streamGeneration = generation
            self.monitorEnabled = enabled
            self.outputVolume = max(0, min(1, volume))
            self.player.volume = enabled ? self.outputVolume : 0
            if !enabled { self.flushPlayback(); self.playback.pause() }
        }
    }

    func setOutputDevice(_ device: AudioDeviceID?) {
        queue.async {
            self.hasOutputSelection = true
            self.selectedOutput = device
            self.flushPlayback()
            self.playback.stop()
            self.reportedReceiveError = false
        }
    }

    private func flushPlayback() {
        player.stop(); scheduledSamples = 0; statistics.bufferedSamples = 0
        playbackGeneration = UUID(); jitter.reset()
    }

    private func playPending(force: Bool = false) throws {
        guard outputAvailable else { return }
        let chunks = jitter.drain(force: force)
        guard !chunks.isEmpty else { return }
        if scheduledSamples > 25_600 {
            statistics.discardedSamples += scheduledSamples
            player.stop(); scheduledSamples = 0; playbackGeneration = UUID()
        }
        if !playback.isRunning {
            if let selectedOutput {
                guard let unit = playback.outputNode.audioUnit else {
                    throw MacRadioError.unsupported("The receive output unit is unavailable.")
                }
                try MacAudioOutputRouting.bind(unit, to: selectedOutput)
            }
            try playback.start()
        }
        player.volume = outputVolume
        for samples in chunks {
            scheduledSamples += samples.count
            let generation = playbackGeneration
            player.scheduleBuffer(makeBuffer(samples), completionCallbackType: .dataConsumed) { [weak self] _ in
                self?.queue.async { [weak self] in
                    guard let self, self.playbackGeneration == generation else { return }
                    self.scheduledSamples = max(0, self.scheduledSamples - samples.count)
                    self.statistics.bufferedSamples = self.scheduledSamples + self.jitter.sampleCount
                    if self.scheduledSamples == 0, self.receiveRunActive, self.jitter.reprime() {
                        self.statistics.rebufferEvents += 1
                    }
                }
            }
        }
        if !player.isPlaying { player.play() }
    }

    func receive(_ data: Data) {
        queue.async { [self] in
            guard receiveEnabled else { return }
            for packet in framer.append(data) {
                guard let command = packet.first else { continue }
                if command == 1 {
                    receiveRunActive = false
                    if monitorEnabled { playPendingReportingErrors(force: true) }
                    jitter.reprime()
                    statistics.bufferedSamples = scheduledSamples + jitter.sampleCount
                    codec.resetDecoder()
                    onReceive?(AudioLevel(), statistics, streamGeneration)
                    continue
                }
                guard command == 0 || command == 3 else { continue }
                let samples: [Int16]
                do { samples = try codec.decode(Data(packet.dropFirst())) }
                catch {
                    statistics.decodeErrors += 1
                    codec.resetDecoder()
                    onReceive?(AudioLevel(), statistics, streamGeneration)
                    continue
                }
                guard !samples.isEmpty else { continue }
                receiveRunActive = true
                statistics.frames += 1; statistics.samples += samples.count
                statistics.lastAudioAt = ProcessInfo.processInfo.systemUptime
                if let recordingID { recorder.append(samples, id: recordingID) }
                if monitorEnabled && outputAvailable {
                    let dropped = jitter.discardedSamples
                    jitter.append(samples)
                    statistics.discardedSamples += jitter.discardedSamples - dropped
                    playPendingReportingErrors()
                }
                statistics.bufferedSamples = scheduledSamples + jitter.sampleCount
                let now = ProcessInfo.processInfo.systemUptime
                if now - lastReceiveMeter >= 0.1 {
                    onReceive?(AudioLevel(samples: samples), statistics, streamGeneration)
                    lastReceiveMeter = now
                }
            }
        }
    }

    private func playPendingReportingErrors(force: Bool = false) {
        do { try playPending(force: force) }
        catch {
            guard !reportedReceiveError else { return }
            reportedReceiveError = true
            onError?(error, streamGeneration)
        }
    }

    private func makeBuffer(_ samples: [Int16]) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (i, sample) in samples.enumerated() { buffer.floatChannelData![0][i] = Float(sample) / 32768 }
        return buffer
    }

    func prepareMicrophone(generation: UUID, transmit: Bool, onPacket: AudioPacketReceiver?) async throws {
        try await perform {
            self.stopMicrophone()
            if transmit { self.codec.resetEncoder(digital: false) }
            self.pendingPCM.removeAll()
            let microphone = self.microphone ?? AVAudioEngine()
            self.microphone = microphone
            let input = microphone.inputNode
            let inputFormat = input.outputFormat(forBus: 0)
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
                  let converter = AVAudioConverter(from: inputFormat, to: self.format) else {
                throw MacRadioError.unsupported("No usable microphone input is available. Check System Settings > Sound.")
            }
            self.microphoneGeneration = generation
            self.microphoneConverter = converter
            input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
                guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return }
                copy.frameLength = buffer.frameLength
                let source = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
                let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
                for i in 0..<source.count {
                    if let src = source[i].mData, let dst = destination[i].mData {
                        memcpy(dst, src, Int(source[i].mDataByteSize))
                    }
                }
                self?.queue.async { [weak self] in
                    guard let self, self.microphoneGeneration == generation else { return }
                    do {
                        let samples = try self.convert(copy, converter: converter)
                        let now = ProcessInfo.processInfo.systemUptime
                        if now - self.lastInputMeter >= 0.1 {
                            self.onInput?(AudioLevel(samples: samples), generation)
                            self.lastInputMeter = now
                        }
                        guard transmit, let onPacket else { return }
                        self.pendingPCM.append(contentsOf: samples)
                        while self.pendingPCM.count >= 768 {
                            var encoded = Data()
                            for offset in stride(from: 0, to: 768, by: 128) {
                                encoded.append(try self.codec.encode(self.pendingPCM[offset..<(offset + 128)]))
                            }
                            self.pendingPCM.removeFirst(768)
                            onPacket(RadioAudioFramer.encode(payload: encoded))
                        }
                    } catch { self.onError?(error, generation) }
                }
            }
            do { try microphone.start() }
            catch { self.stopMicrophone(); throw error }
        }
    }

    private func convert(_ input: AVAudioPCMBuffer, converter: AVAudioConverter) throws -> [Int16] {
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * 32_000 / input.format.sampleRate) + 64)
        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity)!
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true; state.pointee = .haveData; return input
        }
        if let error { throw error }
        guard status != .error else { throw MacRadioError.invalidPacket }
        return (0..<Int(output.frameLength)).map { index in
            let sample = output.floatChannelData![0][index]
            return sample.isFinite ? Int16(max(-32768, min(32767, sample * 32767))) : 0
        }
    }

    private func stopMicrophone() {
        if microphoneGeneration != nil { microphone?.inputNode.removeTap(onBus: 0) }
        microphone?.stop()
        microphoneGeneration = nil
        microphoneConverter = nil
        pendingPCM.removeAll()
    }

    func finishMicrophone(matching id: UUID) {
        queue.async { if self.microphoneGeneration == id { self.stopMicrophone() } }
    }

    func encode(_ samples: [Int16], digital: Bool) async throws -> [Data] {
        try await perform {
            self.codec.resetEncoder(digital: digital)
            var pcm = samples
            pcm.append(contentsOf: repeatElement(0, count: (128 - pcm.count % 128) % 128))
            var packets = [Data]()
            var payload = Data()
            for offset in stride(from: 0, to: pcm.count, by: 128) {
                payload.append(try self.codec.encode(pcm[offset..<(offset + 128)]))
                if payload.count == 264 { packets.append(RadioAudioFramer.encode(payload: payload)); payload.removeAll(keepingCapacity: true) }
            }
            if !payload.isEmpty { packets.append(RadioAudioFramer.encode(payload: payload)) }
            return packets
        }
    }

    func readAudioFile(_ url: URL) async throws -> [Int16] {
        try await perform {
            let file = try AVAudioFile(forReading: url)
            guard file.length > 0, Double(file.length) / file.processingFormat.sampleRate <= 60,
                  let converter = AVAudioConverter(from: file.processingFormat, to: self.format) else {
                throw MacRadioError.unsupported("Choose an audio file no longer than 60 seconds.")
            }
            var samples = [Int16]()
            while file.framePosition < file.length {
                let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096)!
                try file.read(into: buffer)
                samples.append(contentsOf: try self.convert(buffer, converter: converter))
            }
            // Drain the resampler's tail so short clips are not truncated.
            let tail = AVAudioPCMBuffer(pcmFormat: self.format, frameCapacity: 4096)!
            var conversionError: NSError?
            converter.convert(to: tail, error: &conversionError) { _, status in status.pointee = .endOfStream; return nil }
            if let conversionError { throw conversionError }
            samples.append(contentsOf: (0..<Int(tail.frameLength)).map { Int16(max(-32768, min(32767, tail.floatChannelData![0][$0] * 32767))) })
            return samples
        }
    }

    func startRecording(_ url: URL, id: UUID) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                self.recordingID = id
                self.recorder.start(url, id: id) { continuation.resume(with: $0) }
            }
        }
    }

    func stopRecording(matching id: UUID? = nil) {
        queue.async {
            if id == nil || self.recordingID == id { self.recordingID = nil }
            self.recorder.stop(matching: id)
        }
    }

    func finishRecording() async {
        _ = try? await perform { }
        await recorder.waitForPendingWrites()
    }

    func reset() {
        queue.async {
            self.stopMicrophone(); self.recorder.stop(); self.recordingID = nil
            self.player.stop(); self.playback.stop(); self.scheduledSamples = 0
            self.playbackGeneration = UUID(); self.framer = RadioAudioFramer(); self.codec.resetDecoder()
            self.statistics = ReceiveAudioStatistics()
            self.receiveEnabled = false; self.receiveRunActive = false; self.jitter.reset()
            self.reportedReceiveError = false
            self.lastReceiveMeter = 0; self.lastInputMeter = 0
        }
    }

    private func perform<T>(_ operation: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try operation() }) }
        }
    }
}

@MainActor @Observable
final class MacAudioEngine {
    private(set) var enabled = false
    private(set) var receiveRequested = false
    private(set) var connecting = false
    private(set) var transmitting = false
    private(set) var stopping = false
    private(set) var preparing = false
    private(set) var microphoneTesting = false
    private(set) var microphoneTestPreparing = false
    private(set) var transmitKind: TransmitKind?
    private(set) var transmitStartedAt: TimeInterval?
    private(set) var recordingURL: URL?
    private(set) var recordingPreparing = false
    private(set) var receiveMeter = MeterSnapshot()
    private(set) var inputMeter = MeterSnapshot()
    private(set) var receiveStatistics = ReceiveAudioStatistics()
    private(set) var ptt = PushToTalkState()
    var pttMode = PTTMode.hold { didSet { if oldValue != pttMode { stopTransmitting() } } }
    var monitor = true { didSet { updateMonitor() } }
    var volume: Float = 0.8 { didSet { updateMonitor() } }
    var error: String?
    var canTransmit: (() -> Bool)?
    private let transport: MacAudioTransport
    private let worker: MacAudioProcessing?
    private(set) var outputRouting: MacAudioOutputRouting?
    private let requestMicrophone: () async -> Bool
    private let microphoneTimeLimit: Duration
    private var transmitTask: Task<Void, Never>?
    private var pttStartTask: Task<Void, Never>?
    private var microphoneTestTimeout: Task<Void, Never>?
    private var microphoneTestID: UUID?
    private var generation = UUID()
    private var monitorGeneration = UUID()
    private var preparationID: UUID?
    private var transmission: AudioTransmission?
    private var enableID = UUID()
    private var recoveryTask: Task<Void, Never>?
    private var recordingID: UUID?

    enum TransmitKind { case microphone, file, digital }
    var level: Float { Float(receiveMeter.level.rms) }
    var canUsePTT: Bool {
        enabled && canTransmit?() == true && !stopping && !microphoneTestPreparing &&
        (!transmitting || transmitKind == .microphone) && (!preparing || transmitKind == .microphone)
    }

    convenience init(link: any MacAudioTransport, offline: Bool = false) {
        let worker = try? AudioDSPWorker()
        self.init(transport: link, worker: worker, requestMicrophone: {
            guard !offline else { return false }
            return await MicrophoneAuthorization.shared.authorize()
        })
        let routing = MacAudioOutputRouting(defaults: offline
            ? UserDefaults(suiteName: "FieldHT.Mac.Offline") ?? .standard : .standard)
        routing.onChange = { [weak worker] device in worker?.setOutputDevice(device) }
        worker?.setOutputDevice(routing.current?.objectID)
        outputRouting = routing
    }

    init(transport: MacAudioTransport, worker: MacAudioProcessing?, microphoneTimeLimit: Duration = .seconds(60), requestMicrophone: @escaping () async -> Bool) {
        self.transport = transport; self.worker = worker; self.requestMicrophone = requestMicrophone
        self.microphoneTimeLimit = microphoneTimeLimit
        transport.installAudioReceiver { [weak worker] bytes in worker?.receive(bytes) }
        transport.onAudioClose = { [weak self] _ in
            guard let self else { return }
            let controlIsConnected = self.transport.controlIsConnected
            let recoverReceive = self.receiveRequested && !self.transmitting && controlIsConnected
            self.reset(preservingReceiveRequest: recoverReceive || !controlIsConnected)
            guard recoverReceive else { return }
            let token = self.enableID
            self.connecting = true
            self.recoveryTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard let self, self.enableID == token, self.transport.controlIsConnected else { return }
                self.connecting = false
                await self.resumeReceive()
            }
        }
        worker?.onReceive = { [weak self] level, statistics, id in Task { @MainActor in
            guard let self, self.enabled, self.monitorGeneration == id else { return }
            self.receiveMeter.update(level, at: ProcessInfo.processInfo.systemUptime)
            self.receiveStatistics = statistics
        } }
        worker?.onInput = { [weak self] level, id in Task { @MainActor in
            guard let self, self.microphoneTestID == id || (self.generation == id && self.transmitKind == .microphone && !self.stopping) else { return }
            self.inputMeter.update(level, at: ProcessInfo.processInfo.systemUptime)
        } }
        worker?.onError = { [weak self] error, id in Task { @MainActor in
            guard let self else { return }
            if self.microphoneTestID == id { self.stopMicrophoneTest() }
            else if self.generation == id { self.stopTransmitting() }
            else if self.monitorGeneration == id { self.monitor = false }
            else { return }
            self.error = error.localizedDescription
        } }
        worker?.onRecordingError = { [weak self] error, id in Task { @MainActor in
            guard let self, self.recordingID == id else { return }
            self.stopRecording()
            self.error = "Recording stopped: \(error.localizedDescription)"
        } }
    }

    private func updateMonitor() {
        let audible = enabled && monitor && !transmitting && !(preparing && transmitKind != nil)
        worker?.configureMonitor(enabled: audible, volume: volume, generation: monitorGeneration)
        if !audible { receiveStatistics.bufferedSamples = 0 }
    }

    func pttPressed(_ input: PTTInput) {
        guard pttMode == .hold else { return }
        handlePTT(ptt.press(input, permitted: canUsePTT))
    }
    func pttReleased(_ input: PTTInput, commit: Bool = true) {
        if pttMode == .hold { handlePTT(ptt.release(input)) }
        else if commit { handlePTT(ptt.toggle(permitted: canUsePTT)) }
    }
    func pttAccessibleActivate() { handlePTT(ptt.toggle(permitted: canUsePTT)) }

    private func handlePTT(_ action: PTTAction) {
        switch action {
        case .none: break
        case .stop: stopTransmitting()
        case .start:
            pttStartTask = Task { [weak self] in
                guard let self, self.ptt.requested, !Task.isCancelled else { return }
                await self.startMicrophone()
            }
        }
    }

    func enable() async {
        guard !Task.isCancelled else { return }
        receiveRequested = true
        await resumeReceive()
    }

    func resumeReceive() async {
        guard receiveRequested, !Task.isCancelled, !connecting, !enabled, transport.controlIsConnected else { return }
        connecting = true; error = nil
        let token = UUID(); enableID = token
        defer { if enableID == token { connecting = false } }
        do {
            guard worker != nil else { throw MacRadioError.unsupported("The audio codec could not be initialized.") }
            try await transport.openAudio()
            try Task.checkCancellation()
            guard enableID == token, transport.controlIsConnected, transport.audioIsOpen else { throw CancellationError() }
            enabled = true
            worker?.setReceiveEnabled(true, generation: monitorGeneration)
            updateMonitor()
        } catch is CancellationError { }
        catch { if enableID == token { self.error = error.localizedDescription } }
    }

    func disable() {
        receiveRequested = false
        stopAudio()
    }

    private func stopAudio() {
        recoveryTask?.cancel(); recoveryTask = nil
        enableID = UUID(); connecting = false
        stopTransmitting()
        stopRecording()
        enabled = false; recordingURL = nil
        monitorGeneration = UUID()
        receiveMeter = MeterSnapshot(); receiveStatistics = ReceiveAudioStatistics()
        worker?.reset()
        // Keep the second RFCOMM channel open; closing just audio can also tear down control.
    }

    func reset(preservingReceiveRequest: Bool = false) {
        if !preservingReceiveRequest { receiveRequested = false }
        stopAudio()
        generation = UUID(); preparationID = nil
        preparing = false; transmitting = false; connecting = false; stopping = false
        transmitKind = nil; transmitStartedAt = nil
        inputMeter = MeterSnapshot(); ptt.cancel()
    }

    private func beginPreparation() -> UUID {
        let id = UUID(); preparationID = id; preparing = true; return id
    }

    private func finishPreparation(_ id: UUID) {
        guard preparationID == id else { return }
        preparationID = nil; preparing = false
    }

    private func startMicrophone() async {
        guard !Task.isCancelled, canUsePTT, ptt.requested, !transmitting, !preparing, let worker else { ptt.cancel(); return }
        stopMicrophoneTest()
        transmitKind = .microphone
        let preparation = beginPreparation()
        updateMonitor()
        defer {
            let ownsPreparation = preparationID == preparation
            finishPreparation(preparation)
            if ownsPreparation, !transmitting { transmitKind = nil; ptt.cancel() }
            updateMonitor()
        }
        error = nil
        let token = generation
        do {
            let granted = await requestMicrophone()
            try Task.checkCancellation()
            guard granted else { throw MacRadioError.unsupported("Allow microphone access in System Settings > Privacy & Security > Microphone.") }
            guard enabled, ptt.requested, canTransmit?() == true, token == generation else { throw CancellationError() }
            generation = UUID()
            let transmitID = generation
            let stream = AudioTransmission()
            transmission = stream
            do {
                try await worker.prepareMicrophone(generation: transmitID, transmit: true) { packet in stream.enqueue(packet) }
                try Task.checkCancellation()
            } catch { stream.cancel(); worker.finishMicrophone(matching: transmitID); throw error }
            guard enabled, ptt.requested, canTransmit?() == true, generation == transmitID else {
                stream.cancel(); worker.finishMicrophone(matching: transmitID); throw CancellationError()
            }
            transmitting = true
            transmitStartedAt = ProcessInfo.processInfo.systemUptime
            let sender = transport.makeAudioSender()
            let limit = microphoneTimeLimit
            transmitTask = Task { [weak self] in
                let outcome = await stream.run(sender: sender, timeLimit: limit)
                self?.finishTransmission(id: transmitID, outcome: outcome)
            }
        } catch is CancellationError { }
        catch { if preparationID == preparation, !Task.isCancelled { self.error = error.localizedDescription } }
    }

    func transmit(samples: [Int16], digital: Bool) async {
        guard !Task.isCancelled, enabled, canTransmit?() == true, !transmitting, !preparing, let worker else { return }
        stopMicrophoneTest()
        transmitKind = digital ? .digital : .file
        let preparation = beginPreparation()
        updateMonitor()
        defer {
            let ownsPreparation = preparationID == preparation
            finishPreparation(preparation)
            if ownsPreparation, !transmitting { transmitKind = nil }
            updateMonitor()
        }
        error = nil
        let token = generation
        do {
            guard !samples.isEmpty, samples.count <= 32_000 * 60 else { throw MacRadioError.invalidPacket }
            let packets = try await worker.encode(samples, digital: digital)
            try Task.checkCancellation()
            guard enabled, canTransmit?() == true, generation == token else { throw CancellationError() }
            generation = UUID()
            let id = generation
            let stream = AudioTransmission(packets: packets)
            transmission = stream
            transmitting = true
            transmitStartedAt = ProcessInfo.processInfo.systemUptime
            let sender = transport.makeAudioSender()
            transmitTask = Task { [weak self] in
                let outcome = await stream.run(sender: sender, timeLimit: .seconds(60))
                self?.finishTransmission(id: id, outcome: outcome)
            }
        } catch is CancellationError { }
        catch { if preparationID == preparation, !Task.isCancelled { self.error = error.localizedDescription } }
    }

    func transmitFile(_ url: URL) async {
        guard !Task.isCancelled, enabled, canTransmit?() == true, !transmitting, !preparing, let worker else { return }
        let preparation = beginPreparation()
        defer { finishPreparation(preparation) }
        let token = generation
        do {
            let samples = try await worker.readAudioFile(url)
            try Task.checkCancellation()
            guard enabled, generation == token, canTransmit?() == true else { throw CancellationError() }
            finishPreparation(preparation)
            await transmit(samples: samples, digital: false)
        } catch is CancellationError { }
        catch { if preparationID == preparation, !Task.isCancelled { self.error = error.localizedDescription } }
    }

    func cancelPTTInteraction() {
        guard ptt.requested || transmitKind == .microphone else { return }
        stopTransmitting()
    }

    func stopTransmitting() {
        ptt.cancel()
        pttStartTask?.cancel(); pttStartTask = nil
        stopMicrophoneTest()
        let id = generation
        if preparing && !transmitting { generation = UUID(); preparationID = nil; preparing = false }
        if transmitting { stopping = true }
        transmission?.cancel()
        transmitTask?.cancel()
        worker?.finishMicrophone(matching: id)
        inputMeter.update(AudioLevel(), at: ProcessInfo.processInfo.systemUptime)
        if !transmitting { transmitKind = nil; updateMonitor() }
    }

    func waitForTransmissionEnd() async { await transmitTask?.value }

    private func finishTransmission(id: UUID, outcome: AudioTransmissionOutcome) {
        guard generation == id else { return }
        ptt.cancel()
        worker?.finishMicrophone(matching: id)
        transmitting = false; stopping = false; transmitTask = nil; transmission = nil
        transmitKind = nil; transmitStartedAt = nil
        inputMeter.update(AudioLevel(), at: ProcessInfo.processInfo.systemUptime)
        updateMonitor()
        if let streamError = outcome.streamError { error = streamError.localizedDescription }
        if let releaseError = outcome.releaseError {
            transport.abortAudio()
            error = "PTT release could not be sent. The connection was closed; check that the radio stopped transmitting. \(releaseError.localizedDescription)"
        }
    }

    func startMicrophoneTest() async {
        guard !Task.isCancelled, !transmitting, !preparing, !microphoneTesting, let worker else { return }
        let id = UUID()
        microphoneTestID = id; microphoneTesting = true; microphoneTestPreparing = true
        error = nil
        do {
            let granted = await requestMicrophone()
            try Task.checkCancellation()
            guard microphoneTestID == id else { throw CancellationError() }
            guard granted else { throw MacRadioError.unsupported("Allow microphone access in System Settings > Privacy & Security > Microphone.") }
            try await worker.prepareMicrophone(generation: id, transmit: false, onPacket: nil)
            try Task.checkCancellation()
            guard microphoneTestID == id else { worker.finishMicrophone(matching: id); throw CancellationError() }
            microphoneTestPreparing = false
            microphoneTestTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard self?.microphoneTestID == id else { return }
                self?.stopMicrophoneTest()
            }
        } catch is CancellationError { if microphoneTestID == id { stopMicrophoneTest() } }
        catch { if microphoneTestID == id { self.error = error.localizedDescription; stopMicrophoneTest() } }
    }

    func stopMicrophoneTest() {
        if let id = microphoneTestID { worker?.finishMicrophone(matching: id) }
        microphoneTestID = nil; microphoneTesting = false; microphoneTestPreparing = false
        microphoneTestTimeout?.cancel(); microphoneTestTimeout = nil
        if transmitKind != .microphone { inputMeter = MeterSnapshot() }
    }

    func record(to url: URL) async {
        guard !Task.isCancelled, enabled, recordingID == nil, let worker else { return }
        let token = monitorGeneration
        let id = UUID()
        recordingID = id; recordingPreparing = true
        do {
            try await worker.startRecording(url, id: id)
            try Task.checkCancellation()
            guard enabled, monitorGeneration == token, recordingID == id else {
                worker.stopRecording(matching: id)
                if recordingID == id { recordingID = nil; recordingPreparing = false }
                return
            }
            recordingPreparing = false
            recordingURL = url
        }
        catch {
            worker.stopRecording(matching: id)
            guard recordingID == id else { return }
            stopRecording()
            if !(error is CancellationError) { self.error = error.localizedDescription }
        }
    }
    func stopRecording() {
        if let id = recordingID { worker?.stopRecording(matching: id) }
        recordingID = nil; recordingPreparing = false; recordingURL = nil
    }
    func finishRecording() async {
        stopRecording()
        await worker?.finishRecording()
    }
}
