import Foundation
import FieldHTMacCore

@MainActor
protocol MacAudioTransport: AnyObject {
    var audioIsOpen: Bool { get }
    var controlIsConnected: Bool { get }
    var onAudioData: ((Data) -> Void)? { get set }
    var onAudioClose: ((Error?) -> Void)? { get set }
    func openAudio() async throws
    func sendAudio(_ bytes: Data) async throws
    func abortAudio()
    func makeAudioSender() -> AudioPacketSender
    func installAudioReceiver(_ receiver: AudioPacketReceiver?)
}

extension MacAudioTransport {
    func makeAudioSender() -> AudioPacketSender { { bytes in try await self.sendAudio(bytes) } }
    func installAudioReceiver(_ receiver: AudioPacketReceiver?) { onAudioData = receiver }
}

protocol MacAudioProcessing: AnyObject, Sendable {
    var onReceive: (@Sendable (AudioLevel, ReceiveAudioStatistics, UUID) -> Void)? { get set }
    var onInput: (@Sendable (AudioLevel, UUID) -> Void)? { get set }
    var onError: (@Sendable (Error, UUID) -> Void)? { get set }
    var onRecordingError: (@Sendable (Error, UUID) -> Void)? { get set }
    func receive(_ data: Data)
    func setReceiveEnabled(_ enabled: Bool, generation: UUID)
    func configureMonitor(enabled: Bool, volume: Float, generation: UUID)
    func prepareMicrophone(generation: UUID, transmit: Bool, onPacket: AudioPacketReceiver?) async throws
    func finishMicrophone(matching id: UUID)
    func encode(_ samples: [Int16], digital: Bool) async throws -> [Data]
    func readAudioFile(_ url: URL) async throws -> [Int16]
    func startRecording(_ url: URL, id: UUID) async throws
    func stopRecording(matching id: UUID?)
    func finishRecording() async
    func reset()
}

@MainActor
protocol MacSessionTransport: MacControlTransport, MacAudioTransport {
    var supportsAudio: Bool { get }
    func connect(address: String) async throws
    func waitForPendingIO() async
}
