import XCTest
import Foundation
import AppKit
import FieldHTMacCore
@testable import FieldHTMac

@MainActor
private final class FakeAudioTransport: MacAudioTransport {
    var audioIsOpen = true
    var controlIsConnected = true
    var onAudioData: ((Data) -> Void)?
    var onAudioClose: ((Error?) -> Void)?
    var sent = [Data]()
    var aborts = 0
    var failRelease = false
    var opens = 0
    var openGate: CheckedContinuation<Void, Never>?
    var holdOpen = false
    func openAudio() async throws {
        opens += 1
        if holdOpen { await withCheckedContinuation { openGate = $0 } }
        audioIsOpen = true
    }
    func sendAudio(_ bytes: Data) async throws {
        sent.append(bytes)
        if failRelease, bytes == RadioAudioFramer.endTransmission { throw MacRadioError.transport("test write failure") }
    }
    func abortAudio() { aborts += 1; audioIsOpen = false; controlIsConnected = false; onAudioClose?(nil) }
}

private final class FakeAudioProcessor: MacAudioProcessing, @unchecked Sendable {
    var onReceive: (@Sendable (AudioLevel, ReceiveAudioStatistics, UUID) -> Void)?
    var onInput: (@Sendable (AudioLevel, UUID) -> Void)?
    var onError: (@Sendable (Error, UUID) -> Void)?
    var onRecordingError: (@Sendable (Error, UUID) -> Void)?
    var configurations = [(enabled: Bool, volume: Float, generation: UUID)]()
    var inputID: UUID?
    var inputTransmits = false
    var packet: ((Data) -> Void)?
    var preparations = 0
    var holdNextPreparation = false
    var failNextPreparation = false
    var preparationGate: CheckedContinuation<Void, Never>?
    var receiveEnabled = false
    var holdEncode = false
    var encodeGate: CheckedContinuation<Void, Never>?
    var encodes = 0
    var holdRead = false
    var readGate: CheckedContinuation<Void, Never>?
    var holdRecording = false
    var recordingGate: CheckedContinuation<Void, Never>?
    var recordingID: UUID?
    func receive(_ data: Data) {}
    func setReceiveEnabled(_ enabled: Bool, generation: UUID) { receiveEnabled = enabled }
    func configureMonitor(enabled: Bool, volume: Float, generation: UUID) { configurations.append((enabled, volume, generation)) }
    func prepareMicrophone(generation: UUID, transmit: Bool, onPacket: AudioPacketReceiver?) async throws {
        preparations += 1; inputID = generation; inputTransmits = transmit; packet = onPacket
        let fail = failNextPreparation; failNextPreparation = false
        if holdNextPreparation { holdNextPreparation = false; await withCheckedContinuation { preparationGate = $0 } }
        if fail { throw MacRadioError.transport("old microphone setup failed") }
    }
    func finishMicrophone(matching id: UUID) { if inputID == id { inputID = nil; packet = nil } }
    func encode(_ samples: [Int16], digital: Bool) async throws -> [Data] {
        encodes += 1
        if holdEncode { await withCheckedContinuation { encodeGate = $0 } }
        return [Data([0x7e, 0, 0x9c, 0x7e])]
    }
    func readAudioFile(_ url: URL) async throws -> [Int16] {
        if holdRead { await withCheckedContinuation { readGate = $0 } }
        return [Int16](repeating: 0, count: 128)
    }
    func startRecording(_ url: URL, id: UUID) async throws {
        recordingID = id
        if holdRecording { await withCheckedContinuation { recordingGate = $0 } }
    }
    func stopRecording(matching id: UUID?) { if id == nil || recordingID == id { recordingID = nil } }
    func finishRecording() async {}
    func reset() { inputID = nil; packet = nil; receiveEnabled = false }
}

final class MacAudioEngineTests: XCTestCase {
    @MainActor func testLateMicrophoneSetupFailureDoesNotDisturbNewPTT() async {
        let (audio, _, processor) = await engine()
        processor.holdNextPreparation = true; processor.failNextPreparation = true
        audio.pttPressed(.pointer)
        let waiting = await settle { processor.preparationGate != nil }; XCTAssertTrue(waiting)
        audio.pttReleased(.pointer); audio.pttPressed(.keyboard)
        let started = await settle { audio.transmitting }; XCTAssertTrue(started)
        processor.preparationGate?.resume(); processor.preparationGate = nil
        for _ in 0..<30 { await Task.yield() }
        XCTAssertNil(audio.error); XCTAssertTrue(audio.transmitting)
        audio.pttReleased(.keyboard); await audio.waitForTransmissionEnd()
    }

    @MainActor func testOpeningReceiveRecordingSurvivesPTTStarting() async {
        let (audio, _, processor) = await engine()
        processor.holdRecording = true
        let url = URL(fileURLWithPath: "/tmp/fieldht-output.wav")
        let opening = Task { await audio.record(to: url) }
        let waiting = await settle { processor.recordingGate != nil }; XCTAssertTrue(waiting)
        audio.pttPressed(.pointer)
        let started = await settle { audio.transmitting }; XCTAssertTrue(started)
        processor.recordingGate?.resume(); processor.recordingGate = nil
        await opening.value
        XCTAssertEqual(audio.recordingURL, url); XCTAssertNotNil(processor.recordingID)
        audio.pttReleased(.pointer); await audio.waitForTransmissionEnd()
        audio.stopRecording()
    }

    @MainActor func testCancelledEncodingCannotStartTransmission() async {
        let (audio, transport, processor) = await engine()
        processor.holdEncode = true
        let task = Task { await audio.transmit(samples: [0], digital: false) }
        let waiting = await settle { processor.encodeGate != nil }; XCTAssertTrue(waiting)
        task.cancel(); processor.encodeGate?.resume(); processor.encodeGate = nil
        await task.value
        let started = audio.transmitting
        audio.stopTransmitting(); await audio.waitForTransmissionEnd()
        XCTAssertFalse(started)
        XCTAssertTrue(transport.sent.isEmpty)
    }

    @MainActor func testCancelledFileReadCannotStartEncodingOrTransmission() async {
        let (audio, transport, processor) = await engine()
        processor.holdRead = true
        let task = Task { await audio.transmitFile(URL(fileURLWithPath: "/tmp/fieldht-input.wav")) }
        let waiting = await settle { processor.readGate != nil }; XCTAssertTrue(waiting)
        task.cancel(); processor.readGate?.resume(); processor.readGate = nil
        await task.value
        let started = audio.transmitting
        audio.stopTransmitting(); await audio.waitForTransmissionEnd()
        XCTAssertFalse(started); XCTAssertEqual(processor.encodes, 0)
        XCTAssertTrue(transport.sent.isEmpty)
    }

    @MainActor func testStopRecordingWhileFileOpensCannotRestartIt() async {
        let (audio, _, processor) = await engine()
        processor.holdRecording = true
        let task = Task { await audio.record(to: URL(fileURLWithPath: "/tmp/fieldht-output.wav")) }
        let waiting = await settle { processor.recordingGate != nil }; XCTAssertTrue(waiting)
        audio.stopRecording(); processor.recordingGate?.resume(); processor.recordingGate = nil
        await task.value
        XCTAssertNil(audio.recordingURL); XCTAssertNil(processor.recordingID)
        XCTAssertFalse(audio.recordingPreparing)
    }

    @MainActor func testRecordingFailureKeepsReceiveMonitoringEnabled() async {
        let (audio, transport, processor) = await engine()
        await audio.record(to: URL(fileURLWithPath: "/tmp/fieldht-output.wav"))
        let id = processor.recordingID!
        processor.onRecordingError?(MacRadioError.transport("disk full"), id)
        let failed = await settle { audio.recordingURL == nil }; XCTAssertTrue(failed)
        XCTAssertTrue(audio.enabled); XCTAssertTrue(audio.monitor); XCTAssertTrue(processor.receiveEnabled)
        XCTAssertNil(processor.recordingID); XCTAssertTrue(audio.error?.contains("Recording stopped") == true)
        XCTAssertTrue(transport.sent.isEmpty)
    }

    @MainActor func testOldRecordingCompletionAndFailureCannotReplaceNewRecording() async {
        let (audio, _, processor) = await engine()
        processor.holdRecording = true
        let first = Task { await audio.record(to: URL(fileURLWithPath: "/tmp/fieldht-old.wav")) }
        let waiting = await settle { processor.recordingGate != nil }; XCTAssertTrue(waiting)
        let oldID = processor.recordingID!
        audio.stopRecording(); processor.holdRecording = false
        let replacement = URL(fileURLWithPath: "/tmp/fieldht-new.wav")
        await audio.record(to: replacement)
        let newID = processor.recordingID
        processor.recordingGate?.resume(); processor.recordingGate = nil
        await first.value
        processor.onRecordingError?(MacRadioError.transport("late error"), oldID)
        for _ in 0..<30 { await Task.yield() }
        XCTAssertEqual(audio.recordingURL, replacement); XCTAssertEqual(processor.recordingID, newID)
        XCTAssertNil(audio.error)
        audio.stopRecording()
    }

    @MainActor func testCancelledRecordingOpenClosesFileWithoutShowingAnError() async {
        let (audio, _, processor) = await engine()
        processor.holdRecording = true
        let task = Task { await audio.record(to: URL(fileURLWithPath: "/tmp/fieldht-output.wav")) }
        let waiting = await settle { processor.recordingGate != nil }; XCTAssertTrue(waiting)
        task.cancel(); processor.recordingGate?.resume(); processor.recordingGate = nil
        await task.value
        XCTAssertNil(audio.recordingURL); XCTAssertNil(processor.recordingID)
        XCTAssertFalse(audio.recordingPreparing); XCTAssertNil(audio.error)
    }

    @MainActor func testCancelledMicrophoneTestCannotStartCaptureAfterPermissionReturns() async {
        var permission: CheckedContinuation<Bool, Never>?
        let (audio, transport, processor) = await engine(permission: { await withCheckedContinuation { permission = $0 } })
        let task = Task { await audio.startMicrophoneTest() }
        let waiting = await settle { permission != nil }; XCTAssertTrue(waiting)
        task.cancel(); permission?.resume(returning: true)
        await task.value
        let running = audio.microphoneTesting
        audio.stopMicrophoneTest()
        XCTAssertFalse(running); XCTAssertEqual(processor.preparations, 0)
        XCTAssertTrue(transport.sent.isEmpty)
    }

    @MainActor func testDisableDuringAudioOpenCannotEnableReceiveLater() async {
        let transport = FakeAudioTransport(), processor = FakeAudioProcessor()
        transport.holdOpen = true
        let audio = MacAudioEngine(transport: transport, worker: processor, requestMicrophone: { true })
        let opening = Task { await audio.enable() }
        let waiting = await settle { transport.openGate != nil }; XCTAssertTrue(waiting)
        audio.disable(); transport.openGate?.resume(); transport.openGate = nil
        await opening.value
        XCTAssertFalse(audio.enabled); XCTAssertFalse(audio.connecting); XCTAssertFalse(processor.receiveEnabled)
    }

    @MainActor func testAudioOnlyDropRecoversReceiveWithoutStartingMicrophone() async throws {
        let (audio, transport, processor) = await engine()
        transport.audioIsOpen = false; transport.onAudioClose?(nil)
        XCTAssertFalse(audio.enabled); XCTAssertTrue(audio.connecting)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(audio.enabled); XCTAssertTrue(processor.receiveEnabled)
        XCTAssertEqual(transport.opens, 2); XCTAssertEqual(processor.preparations, 0)
        XCTAssertTrue(transport.sent.isEmpty); XCTAssertFalse(audio.ptt.requested)
    }

    @MainActor func testDisableCancelsPendingReceiveRecovery() async throws {
        let (audio, transport, _) = await engine()
        transport.audioIsOpen = false; transport.onAudioClose?(nil)
        audio.disable()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(transport.opens, 1); XCTAssertFalse(audio.enabled)
    }

    @MainActor private func settle(until predicate: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return predicate()
    }

    @MainActor private func engine(limit: Duration = .seconds(60), permission: @escaping () async -> Bool = { true }) async -> (MacAudioEngine, FakeAudioTransport, FakeAudioProcessor) {
        let transport = FakeAudioTransport()
        let processor = FakeAudioProcessor()
        let audio = MacAudioEngine(transport: transport, worker: processor, microphoneTimeLimit: limit, requestMicrophone: permission)
        audio.canTransmit = { true }
        await audio.enable()
        return (audio, transport, processor)
    }

    @MainActor func testHoldReleaseSendsEndMarkerAndRestoresReceiveMonitor() async {
        let (audio, transport, processor) = await engine()
        audio.pttPressed(.pointer)
        let started = await settle { audio.transmitting }
        XCTAssertTrue(started)
        XCTAssertFalse(processor.configurations.last!.enabled)
        for _ in 0..<4 { processor.packet?(Data([0x7e, 0, 7, 0x7e])) }
        let sent = await settle { !transport.sent.isEmpty }
        XCTAssertTrue(sent)
        audio.pttReleased(.pointer)
        await audio.waitForTransmissionEnd()
        XCTAssertEqual(transport.sent.last, RadioAudioFramer.endTransmission)
        XCTAssertFalse(audio.transmitting)
        XCTAssertFalse(audio.stopping)
        XCTAssertTrue(processor.configurations.last!.enabled)
    }

    @MainActor func testReleaseWhilePermissionPendingCannotStartLater() async {
        var permission: CheckedContinuation<Bool, Never>?
        let (audio, transport, processor) = await engine(permission: { await withCheckedContinuation { permission = $0 } })
        audio.pttPressed(.keyboard)
        let requested = await settle { permission != nil }
        XCTAssertTrue(requested)
        audio.pttReleased(.keyboard)
        permission?.resume(returning: true)
        for _ in 0..<30 { await Task.yield() }
        XCTAssertFalse(audio.transmitting)
        XCTAssertFalse(audio.ptt.requested)
        XCTAssertEqual(processor.preparations, 0)
        XCTAssertTrue(transport.sent.isEmpty)
    }

    @MainActor func testOldPreparationCannotStopANewPress() async {
        let (audio, _, processor) = await engine()
        processor.holdNextPreparation = true
        audio.pttPressed(.pointer)
        let pending = await settle { processor.preparationGate != nil }
        XCTAssertTrue(pending)
        audio.pttReleased(.pointer)
        audio.pttPressed(.keyboard)
        let started = await settle { audio.transmitting }
        XCTAssertTrue(started)
        let newID = processor.inputID
        processor.preparationGate?.resume(); processor.preparationGate = nil
        for _ in 0..<30 { await Task.yield() }
        XCTAssertEqual(processor.inputID, newID)
        XCTAssertTrue(audio.transmitting)
        XCTAssertTrue(audio.ptt.requested)
        audio.pttReleased(.keyboard)
        await audio.waitForTransmissionEnd()
    }

    @MainActor func testMicrophoneTestHasNoRadioOutputPath() async {
        let (audio, transport, processor) = await engine()
        await audio.startMicrophoneTest()
        XCTAssertTrue(audio.microphoneTesting)
        XCTAssertFalse(audio.transmitting)
        XCTAssertFalse(processor.inputTransmits)
        XCTAssertNil(processor.packet)
        processor.onInput?(AudioLevel(rms: 0.4, peak: 0.8), processor.inputID!)
        for _ in 0..<30 { await Task.yield() }
        XCTAssertEqual(audio.inputMeter.level.rms, 0.4)
        XCTAssertTrue(transport.sent.isEmpty)
        audio.stopMicrophoneTest()
        XCTAssertEqual(audio.inputMeter.level.rms, 0)
    }

    @MainActor func testMuteChangesPlaybackImmediatelyWithoutWaitingForRadioPackets() async {
        let (audio, transport, processor) = await engine()
        audio.monitor = false
        XCTAssertFalse(processor.configurations.last!.enabled)
        audio.volume = 0.2
        XCTAssertEqual(processor.configurations.last!.volume, 0.2)
        XCTAssertTrue(transport.sent.isEmpty)
    }

    @MainActor func testReleaseFailureIsVisibleAndClosesConnection() async {
        let (audio, transport, _) = await engine()
        audio.pttPressed(.pointer)
        let started = await settle { audio.transmitting }
        XCTAssertTrue(started)
        transport.failRelease = true
        audio.stopTransmitting()
        await audio.waitForTransmissionEnd()
        XCTAssertEqual(transport.aborts, 1)
        XCTAssertTrue(audio.error?.contains("PTT release") == true)
        XCTAssertFalse(audio.transmitting)
    }

    @MainActor func testDisconnectDisarmsPTTAndClearsMeterHistory() async {
        let (audio, transport, _) = await engine()
        audio.pttPressed(.pointer)
        let started = await settle { audio.transmitting }
        XCTAssertTrue(started)
        transport.audioIsOpen = false; transport.onAudioClose?(nil)
        await audio.waitForTransmissionEnd()
        XCTAssertFalse(audio.enabled)
        XCTAssertFalse(audio.ptt.requested)
        XCTAssertFalse(audio.transmitting)
        XCTAssertTrue(audio.receiveMeter.history.isEmpty)
    }

    @MainActor func testMicrophonePermissionDeniedCannotKeyRadio() async {
        let (audio, transport, _) = await engine(permission: { false })
        audio.pttPressed(.pointer)
        let rejected = await settle { audio.error != nil }
        XCTAssertTrue(rejected)
        XCTAssertFalse(audio.transmitting)
        XCTAssertFalse(audio.ptt.requested)
        XCTAssertTrue(transport.sent.isEmpty)
    }

    @MainActor func testSafetyTimeLimitReleasesWithoutAKeyUp() async {
        let (audio, transport, _) = await engine(limit: .milliseconds(20))
        audio.pttPressed(.keyboard)
        let started = await settle { audio.transmitting }
        XCTAssertTrue(started)
        await audio.waitForTransmissionEnd()
        XCTAssertFalse(audio.ptt.requested)
        XCTAssertFalse(audio.transmitting)
        XCTAssertEqual(transport.sent.last, RadioAudioFramer.endTransmission)
    }

    @MainActor func testPlaybackFailureMutesMonitorButKeepsRecording() async {
        let (audio, transport, processor) = await engine()
        await audio.record(to: URL(fileURLWithPath: "/tmp/fieldht-test-recording.wav"))
        XCTAssertNotNil(audio.recordingURL)
        processor.onError?(MacRadioError.transport("test output failure"), processor.configurations.last!.generation)
        let reported = await settle { audio.error != nil }
        XCTAssertTrue(reported)
        XCTAssertNotNil(audio.recordingURL)
        XCTAssertFalse(audio.monitor)
        XCTAssertTrue(transport.sent.isEmpty)
    }

    @MainActor func testPTTFocusChangeDoesNotCancelMicrophoneTest() async {
        let (audio, transport, _) = await engine()
        await audio.startMicrophoneTest()
        audio.cancelPTTInteraction()
        XCTAssertTrue(audio.microphoneTesting)
        XCTAssertTrue(transport.sent.isEmpty)
        audio.stopMicrophoneTest()
    }

    @MainActor func testPTTFocusChangeDoesNotCancelAudioFileTransmission() async {
        let (audio, _, _) = await engine()
        await audio.transmit(samples: [Int16](repeating: 0, count: 128), digital: false)
        audio.cancelPTTInteraction()
        XCTAssertTrue(audio.transmitting)
        XCTAssertFalse(audio.stopping)
        audio.stopTransmitting()
        await audio.waitForTransmissionEnd()
    }

    @MainActor func testPTTFocusChangeStillReleasesMicrophoneTransmission() async {
        let (audio, transport, _) = await engine()
        audio.pttPressed(.keyboard)
        let started = await settle { audio.transmitting }
        XCTAssertTrue(started)
        audio.cancelPTTInteraction()
        await audio.waitForTransmissionEnd()
        XCTAssertFalse(audio.transmitting)
        XCTAssertEqual(transport.sent.last, RadioAudioFramer.endTransmission)
    }

    @MainActor func testNativePTTControlIgnoresKeyRepeatAndInactiveWindowClickThrough() async {
        let view = PTTControlView(frame: .zero)
        view.enabled = true
        var presses = 0, releases = 0
        view.onDown = { _ in presses += 1 }
        view.onUp = { _, _ in releases += 1 }
        func event(_ type: NSEvent.EventType, repeatKey: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                             context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: repeatKey, keyCode: 49)!
        }
        view.keyDown(with: event(.keyDown))
        view.keyDown(with: event(.keyDown, repeatKey: true))
        view.keyUp(with: event(.keyUp))
        XCTAssertEqual(presses, 1)
        XCTAssertEqual(releases, 1)
        XCTAssertFalse(view.acceptsFirstMouse(for: nil))
        view.enabled = false
        view.keyDown(with: event(.keyDown))
        XCTAssertEqual(presses, 1)
    }
}
