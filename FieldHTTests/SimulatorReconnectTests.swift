#if DEBUG && targetEnvironment(simulator)
import Foundation
import XCTest
@testable import FieldHT

@MainActor
private final class RadioLinkFixture: BLEConnection {
    override var isConnected: Bool { ready }
    private var ready = false
    private(set) var attempts: [ContinuousClock.Instant] = []
    var nextError: BLEError?
    private var status = Data([0x81, 0, 0x60, 0])

    override func connect() async throws {
        attempts.append(.now)
        try Task.checkCancellation()
        if let nextError { throw nextError }
        ready = true
    }

    override func disconnect() async {
        ready = false
    }

    func interrupt() {
        ready = false
        delegate?.connectionDidDisconnect(self, error: BLEError.notConnected)
        radioManager?.handleTransportDidDisconnect(error: BLEError.notConnected)
    }

    func publishHeadsetAudio(_ connected: Bool) {
        status[1] = connected ? 0x04 : 0
        guard ready else { return }
        let event = ProtocolEncoder.encodeMessage(
            commandGroup: .basic, command: BasicCommand.eventNotification.rawValue,
            body: Data([EventType.htStatusChanged.rawValue]) + status
        )
        delegate?.connection(self, didReceiveData: event)
    }

    override func send(_ data: Data) throws {
        guard ready else { throw BLEError.notConnected }
        let request = try ProtocolDecoder.decodeMessage(data)
        guard let command = BasicCommand(rawValue: request.command) else { return }
        let response: Data
        switch command {
        case .getDevInfo: response = Data([0, 1, 0, 1, 1, 0, 147, 0xc0, 0x20, 2, 0])
        case .readSettings: response = Data([0]) + ProtocolEncoder.encodeSettings(.empty())
        case .getHTStatus: response = Data([0]) + status
        case .readRFCh:
            let slot = Int(request.body.first ?? 0)
            response = Data([0]) + ProtocolEncoder.encodeChannel(.empty(channelID: slot))
        case .readBSSSettings: response = Data([0]) + ProtocolEncoder.encodeBeaconSettings(.empty())
        case .setTime: response = Data([0])
        case .registerNotification: return
        default: response = Data([1])
        }
        let reply = ProtocolEncoder.encodeMessage(commandGroup: .basic, command: request.command,
                                                  isReply: true, body: response)
        delegate?.connection(self, didReceiveData: reply)
    }
}

@MainActor
final class SimulatorReconnectTests: XCTestCase {
    func testRepeatedBluetoothAvailableSignalKeepsRetryBudget() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        link.nextError = .connectionFailed
        link.interrupt()
        try await waitUntil { manager.reconnectAttempt == 1 && !manager.isConnecting }

        manager.handleTransportBluetoothAvailable()
        manager.handleTransportBluetoothAvailable()
        XCTAssertEqual(manager.reconnectAttempt, 1)
        try await waitUntil { manager.isRadioReconnectPaused && !manager.isAutoReconnecting }
        let failed = Array(link.attempts.dropFirst())
        XCTAssertEqual(failed.count, 3)
        guard failed.count == 3 else { return }
        XCTAssertGreaterThanOrEqual(failed[1] - failed[0], .milliseconds(240))
        XCTAssertGreaterThanOrEqual(failed[2] - failed[1], .milliseconds(490))
        XCTAssertEqual(manager.lastPairedDeviceUUID, id)
        XCTAssertTrue(manager.autoReconnectEnabled)
    }

    func testBluetoothOffWaitsForAvailabilityAndReusesTheController() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        let original = try XCTUnwrap(manager.radioController)
        manager.handleTransportBluetoothUnavailable()
        link.nextError = .bluetoothPoweredOff
        link.interrupt()
        try await waitUntil { !manager.isAutoReconnecting && !manager.isConnecting }
        XCTAssertFalse(manager.isConnected)
        XCTAssertEqual(manager.connectionError, BLEError.bluetoothPoweredOff.localizedDescription)
        XCTAssertTrue(manager.autoReconnectEnabled)
        XCTAssertEqual(link.attempts.count, 2)

        link.nextError = nil
        manager.handleTransportBluetoothAvailable()
        manager.handleTransportBluetoothAvailable()
        try await waitUntil { manager.isConnected }
        XCTAssertEqual(link.attempts.count, 3)
        XCTAssertTrue(manager.radioController === original)
        XCTAssertNil(manager.connectionError)
    }

    func testCancellingDuringBackoffIgnoresLateDisconnectCallback() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        link.nextError = .connectionFailed
        link.interrupt()
        try await waitUntil { manager.reconnectAttempt == 1 && !manager.isConnecting }
        let attemptsBeforeCancellation = link.attempts.count

        manager.cancelRadioConnection()
        link.interrupt() // A callback already queued by the original transport.
        try await Task.sleep(for: .milliseconds(360))
        XCTAssertEqual(link.attempts.count, attemptsBeforeCancellation)
        XCTAssertFalse(link.isConnected)
        XCTAssertFalse(manager.isConnected)
        XCTAssertFalse(manager.isAutoReconnecting)
        XCTAssertFalse(manager.isConnecting)
        XCTAssertTrue(manager.isRadioReconnectPaused)
        XCTAssertNil(manager.connectionError)
    }

    func testRadioReportedHeadsetAudioChangesAndClearsOnReconnect() async throws {
        let (manager, link, id) = makeFixture()
        defer { manager.disconnect() }
        manager.connect(to: id)
        try await waitUntil { manager.isConnected }
        XCTAssertFalse(manager.isBluetoothAudioConnected)
        link.publishHeadsetAudio(true)
        try await waitUntil { manager.isBluetoothAudioConnected }
        link.publishHeadsetAudio(false)
        try await waitUntil { !manager.isBluetoothAudioConnected }

        link.publishHeadsetAudio(true)
        try await waitUntil { manager.isBluetoothAudioConnected }
        link.interrupt()
        XCTAssertFalse(manager.isBluetoothAudioConnected)
        link.publishHeadsetAudio(false)
        try await waitUntil { manager.isConnected }
        XCTAssertFalse(manager.isBluetoothAudioConnected)
    }

    private func makeFixture() -> (RadioManager, RadioLinkFixture, UUID) {
        let id = UUID()
        let suite = "FieldHT.SimulatorReconnectTests.\(id)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let link = RadioLinkFixture(fixtureDeviceUUID: id)
        let manager = RadioManager(restoreSavedRadio: false, defaults: defaults) { _, manager in
            link.radioManager = manager
            return RadioController(connection: CommandConnection(bleConnection: link))
        }
        return (manager, link, id)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        guard condition() else { throw BLEError.connectionTimeout }
    }
}
#endif
