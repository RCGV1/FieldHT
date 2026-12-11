import Foundation
import XCTest
@testable import FieldHTMac
import FieldHTMacCore

@MainActor
private final class FakeFirmwareRadio: MacFirmwareTransport {
    var onData: ((Data) -> Void)?
    var onDisconnect: ((Error?) -> Void)?
    private(set) var isConnected = false
    private(set) var connections = 0
    private(set) var receivedImage = Data()
    private(set) var sentCommands = [FirmwareControlCommand]()
    private(set) var trialActivated = false
    private(set) var finalized = false
    private(set) var abortAcknowledgedWhileConnected = false
    private(set) var disconnectedBeforeAbortAck = false
    private(set) var disconnectAcknowledgedWhileConnected = false
    private(set) var disconnectedBeforeDisconnectAck = false
    private var abortPending = false
    private var disconnectReplyPending = false
    var failedConnectionsRemaining = 0
    var failSendCommand: FirmwareControlCommand?
    var disconnectOnFinalize = false
    var omitRebootDisconnect = false
    var omitSyncConfirmation = false
    var acknowledgeSyncControl = false
    var abortReplyDelay: TimeInterval = 0
    var disconnectReplyDelay: TimeInterval = 0
    var resumeState: UInt8 = 3
    var imageIdentifier = Data()

    func connect(address: String) async throws {
        if failedConnectionsRemaining > 0 {
            failedConnectionsRemaining -= 1
            throw MacFirmwareFlashError.disconnected
        }
        connections += 1
        isConnected = true
    }

    func disconnect() {
        guard isConnected else { return }
        if abortPending { disconnectedBeforeAbortAck = true }
        if disconnectReplyPending { disconnectedBeforeDisconnectAck = true }
        isConnected = false
        onDisconnect?(nil)
    }

    func send(_ data: Data) async throws {
        let frame = try FirmwareControlFrame(encoded: data)
        sentCommands.append(frame.command)
        if frame.command == failSendCommand {
            throw MacFirmwareFlashError.disconnected
        }
        switch frame.command {
        case .connect:
            try reply(.connect)
        case .notification:
            break
        case .disconnect:
            disconnectReplyPending = true
            if disconnectReplyDelay > 0 {
                let delay = disconnectReplyDelay
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(delay))
                    guard let self else { return }
                    self.disconnectAcknowledgedWhileConnected = self.isConnected
                    self.disconnectReplyPending = false
                    try? self.reply(.disconnect)
                }
            } else {
                disconnectAcknowledgedWhileConnected = isConnected
                disconnectReplyPending = false
                try reply(.disconnect)
            }
        case .eventNotification:
            XCTFail("Host must not send radio events")
        case .control:
            let packet = try VMUpdatePacket(encoded: frame.payload)
            switch packet.command {
            case .syncRequest:
                XCTAssertEqual(packet.payload, imageIdentifier)
                if acknowledgeSyncControl { try reply(.control) }
                if omitSyncConfirmation { break }
                let state: UInt8 = trialActivated ? resumeState : 0
                try event(.syncConfirmation, Data([state]) + imageIdentifier + Data([3]))
            case .startRequest:
                try event(.startConfirmation, Data([0, 6, 0x66]))
            case .startDataRequest:
                try requestBlock()
            case .data:
                XCTAssertLessThanOrEqual(packet.payload.count - 1, 250)
                receivedImage.append(contentsOf: packet.payload.dropFirst())
                if packet.payload.first != 1 { try requestBlock() }
            case .validationDoneRequest:
                try event(.transferComplete)
            case .transferCompleteResponse:
                XCTAssertEqual(packet.payload, Data([0]))
                trialActivated = true
                if !omitRebootDisconnect { disconnect() }
            case .updateInProgressResponse:
                XCTAssertEqual(packet.payload, Data([0]))
                finalized = true
                if disconnectOnFinalize { disconnect() }
                else { try event(.complete) }
            case .abortRequest:
                abortPending = true
                if abortReplyDelay > 0 {
                    let delay = abortReplyDelay
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(delay))
                        guard let self else { return }
                        self.abortAcknowledgedWhileConnected = self.isConnected
                        self.abortPending = false
                        try? self.event(.abortConfirmation)
                    }
                } else {
                    abortAcknowledgedWhileConnected = isConnected
                    abortPending = false
                    try event(.abortConfirmation)
                }
            default:
                XCTFail("Unexpected outgoing VM command: \(packet.command)")
            }
        }
    }

    private func requestBlock() throws {
        try event(.dataBytesRequest, Data([0, 0, 0, 250, 0, 0, 0, 0]))
    }

    private func reply(_ command: FirmwareControlCommand) throws {
        onData?(try FirmwareControlFrame(command: command, payload: Data([0]), isReply: true).encoded)
    }

    private func event(_ command: VMUpdateCommand, _ payload: Data = Data()) throws {
        let packet = try VMUpdatePacket(command: command, payload: payload).encoded
        onData?(try FirmwareControlFrame(command: .eventNotification,
                                         payload: Data([FirmwareUpdateDriver.vmuNotification]) + packet).encoded)
    }
}

final class MacFirmwareFlasherTests: XCTestCase {
    @MainActor
    private func image() throws -> PreparedMacFirmware {
        var data = Data(repeating: 0x5A, count: 64 * 1024)
        data.replaceSubrange(0..<8, with: "APPUHDR2".utf8)
        data.replaceSubrange(0x800..<0x804, with: "iFel".utf8)
        return try PreparedMacFirmware(data: data, origin: .custom(fileName: "test.bin"))
    }

    @MainActor
    func testStagesRebootsReconnectsAndFinalizes() async throws {
        let prepared = try image()
        let radio = FakeFirmwareRadio()
        radio.imageIdentifier = prepared.image.syncIdentifier
        let flasher = MacFirmwareFlasher(transport: radio)
        let paired = PairedRadio(id: "00-11-22-33-44-55", name: "Fake UV-Pro", hasAudioService: true)

        try await flasher.stage(prepared, on: paired)
        XCTAssertEqual(flasher.phase, .awaitingActivation)
        XCTAssertFalse(flasher.hasPendingFrameTimeout)
        XCTAssertEqual(flasher.bytesSent, prepared.image.data.count)
        XCTAssertEqual(radio.receivedImage, prepared.image.data)
        XCTAssertFalse(radio.trialActivated)

        try await flasher.activateTrial()
        XCTAssertEqual(flasher.phase, .awaitingReconnect)
        XCTAssertTrue(radio.trialActivated)
        XCTAssertFalse(radio.finalized)

        radio.failedConnectionsRemaining = 2
        do {
            try await flasher.reconnectTrial()
            XCTFail("Expected transient reconnect failure")
        } catch {
            XCTAssertEqual(flasher.phase, .awaitingReconnect)
            XCTAssertTrue(error.localizedDescription.contains("Could not reconnect"))
            XCTAssertEqual(flasher.error, error.localizedDescription)
        }

        try await flasher.reconnectTrial()
        XCTAssertEqual(flasher.phase, .awaitingFinalization)
        XCTAssertFalse(radio.finalized)
        try await flasher.finalize()
        XCTAssertEqual(flasher.phase, .completed)
        XCTAssertFalse(flasher.hasPendingFrameTimeout)
        XCTAssertTrue(radio.finalized)
        XCTAssertEqual(radio.connections, 2)
    }

    @MainActor
    func testWrongPostRebootStateCannotFinalizeAndCanRetry() async throws {
        let prepared = try image()
        let radio = FakeFirmwareRadio()
        radio.imageIdentifier = prepared.image.syncIdentifier
        let flasher = MacFirmwareFlasher(transport: radio)
        let paired = PairedRadio(id: "00-11-22-33-44-55", name: "Fake UV-Pro", hasAudioService: true)

        try await flasher.stage(prepared, on: paired)
        try await flasher.activateTrial()
        radio.resumeState = 0
        do {
            try await flasher.reconnectTrial()
            XCTFail("Expected invalid trial state")
        } catch {
            XCTAssertEqual(flasher.phase, .awaitingReconnect)
            XCTAssertFalse(radio.finalized)
            XCTAssertTrue(error.localizedDescription.contains("state 0"))
            XCTAssertTrue(error.localizedDescription.contains("trial state 3"))
        }
        radio.resumeState = 3
        try await flasher.reconnectTrial()
        XCTAssertEqual(flasher.phase, .awaitingFinalization)
    }

    @MainActor
    func testMissingRebootCallbackKeepsRecoveryAvailableWithoutAssumingTrialState() async throws {
        let prepared = try image()
        let radio = FakeFirmwareRadio()
        radio.imageIdentifier = prepared.image.syncIdentifier
        radio.omitRebootDisconnect = true
        let flasher = MacFirmwareFlasher(transport: radio, rebootDisconnectTimeout: 0.01)
        let paired = PairedRadio(id: "00-11-22-33-44-55", name: "Fake UV-Pro", hasAudioService: true)

        try await flasher.stage(prepared, on: paired)
        try await flasher.activateTrial()
        XCTAssertEqual(flasher.phase, .awaitingReconnect)
        XCTAssertNil(flasher.error)
        XCTAssertFalse(radio.isConnected)
        XCTAssertTrue(flasher.message.contains("No reboot disconnect was observed"))

        radio.resumeState = 0
        do {
            try await flasher.reconnectTrial()
            XCTFail("State 0 must not allow finalization")
        } catch {
            XCTAssertEqual(flasher.phase, .awaitingReconnect)
            XCTAssertTrue(error.localizedDescription.contains("state 0"))
            XCTAssertFalse(radio.finalized)
        }
        radio.resumeState = 3
        try await flasher.reconnectTrial()
        XCTAssertEqual(flasher.phase, .awaitingFinalization)
        XCTAssertNil(flasher.error)
    }

    @MainActor
    func testRecoveryHandshakeFailureNamesStageAndCanRetry() async throws {
        let prepared = try image()
        let radio = FakeFirmwareRadio()
        radio.imageIdentifier = prepared.image.syncIdentifier
        let flasher = MacFirmwareFlasher(transport: radio)
        let paired = PairedRadio(id: "00-11-22-33-44-55", name: "Fake UV-Pro", hasAudioService: true)

        try await flasher.stage(prepared, on: paired)
        try await flasher.activateTrial()
        radio.failSendCommand = .connect
        do {
            try await flasher.reconnectTrial()
            XCTFail("Expected control-link handshake failure")
        } catch {
            XCTAssertEqual(flasher.phase, .awaitingReconnect)
            XCTAssertTrue(error.localizedDescription.contains("firmware control link during trial recovery"))
            XCTAssertEqual(flasher.error, error.localizedDescription)
        }
        radio.failSendCommand = nil
        try await flasher.reconnectTrial()
        XCTAssertEqual(flasher.phase, .awaitingFinalization)
    }

    @MainActor
    func testLostFinalReplyDoesNotInviteImmediateRestage() async throws {
        let prepared = try image()
        let radio = FakeFirmwareRadio()
        radio.imageIdentifier = prepared.image.syncIdentifier
        radio.disconnectOnFinalize = true
        let flasher = MacFirmwareFlasher(transport: radio)
        let paired = PairedRadio(id: "00-11-22-33-44-55", name: "Fake UV-Pro", hasAudioService: true)

        try await flasher.stage(prepared, on: paired)
        try await flasher.activateTrial()
        try await flasher.reconnectTrial()
        do {
            try await flasher.finalize()
            XCTFail("Expected missing final confirmation")
        } catch {
            XCTAssertEqual(flasher.phase, .completionUnconfirmed)
            XCTAssertTrue(radio.finalized)
            XCTAssertFalse(radio.isConnected)
        }
    }

    @MainActor
    func testCanRecoverTrialAfterAppRestartWithSameImage() async throws {
        let prepared = try image()
        let radio = FakeFirmwareRadio()
        radio.imageIdentifier = prepared.image.syncIdentifier
        let paired = PairedRadio(id: "00-11-22-33-44-55", name: "Fake UV-Pro", hasAudioService: true)
        let firstRun = MacFirmwareFlasher(transport: radio)
        try await firstRun.stage(prepared, on: paired)
        try await firstRun.activateTrial()
        let imageBytes = radio.receivedImage.count

        let afterRestart = MacFirmwareFlasher(transport: radio)
        try await afterRestart.resumeTrial(prepared, on: paired)
        XCTAssertEqual(afterRestart.phase, .awaitingFinalization)
        XCTAssertEqual(radio.receivedImage.count, imageBytes)
        try await afterRestart.finalize()
        XCTAssertEqual(afterRestart.phase, .completed)
    }

    @MainActor
    func testProbeDoesNotSendFirmwareOrActivation() async throws {
        let radio = FakeFirmwareRadio()
        radio.disconnectReplyDelay = 0.025
        let flasher = MacFirmwareFlasher(transport: radio)
        let paired = PairedRadio(id: "00-11-22-33-44-55", name: "Fake UV-Pro", hasAudioService: true)
        try await flasher.probeLink(on: paired)
        XCTAssertEqual(flasher.phase, .idle)
        XCTAssertNil(flasher.error)
        XCTAssertTrue(radio.receivedImage.isEmpty)
        XCTAssertFalse(radio.trialActivated)
        XCTAssertFalse(radio.finalized)
        XCTAssertEqual(radio.sentCommands, [.connect, .disconnect])
        XCTAssertTrue(radio.disconnectAcknowledgedWhileConnected)
        XCTAssertFalse(radio.disconnectedBeforeDisconnectAck)
        XCTAssertFalse(flasher.hasPendingFrameTimeout)
    }

    @MainActor
    func testStageTimeoutNamesUnansweredSyncWithoutClaimingTransfer() async throws {
        let prepared = try image()
        let radio = FakeFirmwareRadio()
        radio.imageIdentifier = prepared.image.syncIdentifier
        radio.omitSyncConfirmation = true
        radio.acknowledgeSyncControl = true
        radio.abortReplyDelay = 0.025
        let flasher = MacFirmwareFlasher(transport: radio, responseTimeout: 0.01)
        let paired = PairedRadio(id: "00-11-22-33-44-55", name: "Fake UV-Pro", hasAudioService: true)

        do {
            try await flasher.stage(prepared, on: paired)
            XCTFail("Expected unanswered sync request")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("image sync"))
            XCTAssertTrue(error.localizedDescription.contains("9 RFCOMM bytes"))
            XCTAssertTrue(error.localizedDescription.contains("control reply status=0"))
            XCTAssertEqual(flasher.phase, .failed)
            XCTAssertEqual(flasher.bytesSent, 0)
            XCTAssertFalse(flasher.hasPendingFrameTimeout)
            XCTAssertTrue(radio.receivedImage.isEmpty)
            XCTAssertFalse(radio.trialActivated)
            XCTAssertTrue(radio.abortAcknowledgedWhileConnected)
            XCTAssertFalse(radio.disconnectedBeforeAbortAck)
        }
    }

    @MainActor
    func testProbeReportsFailedConnectWriteWithoutSendingFirmware() async throws {
        let radio = FakeFirmwareRadio()
        radio.failSendCommand = .connect
        let flasher = MacFirmwareFlasher(transport: radio)
        let paired = PairedRadio(id: "00-11-22-33-44-55", name: "Fake UV-Pro", hasAudioService: true)

        do {
            try await flasher.probeLink(on: paired)
            XCTFail("Expected failed VM_CONNECT write")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("firmware command \(FirmwareControlCommand.connect.rawValue)"))
            XCTAssertEqual(flasher.phase, .failed)
            XCTAssertEqual(radio.sentCommands, [.connect])
            XCTAssertTrue(radio.receivedImage.isEmpty)
        }
    }

    @MainActor
    func testLiveFirmwareControlLinkWhenEnabled() async throws {
        guard let address = ProcessInfo.processInfo.environment["FIELDHT_TEST_LIVE_RADIO_ADDRESS"] else {
            throw XCTSkip("Set FIELDHT_TEST_LIVE_RADIO_ADDRESS for a read-only radio link test")
        }
        let flasher = MacFirmwareFlasher()
        let paired = PairedRadio(id: address, name: "UV-PRO", hasAudioService: true)
        try await flasher.probeLink(on: paired)
        XCTAssertEqual(flasher.phase, .idle)
    }
}
