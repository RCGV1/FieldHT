//
//  RadioManager.swift
//  FieldHT
//
//  Consolidated RadioManager
//

import Foundation
import Combine
import SwiftUI
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif

/// Manages the radio connection state and provides access to radio control
@MainActor
public class RadioManager: ObservableObject {
    // Connection State
    @Published public var radioController: RadioController?
    @Published public var speakerMicController: SpeakerMicController?
    @Published public var isConnected: Bool = false
    @Published public var connectionError: String?
    @Published public var isConnecting: Bool = false
    @Published public private(set) var isDisconnecting = false
    @Published public var isSpeakerMicConnecting: Bool = false
    @Published public var speakerMicConnectionError: String?
    @Published public var isAutoReconnecting: Bool = false
    @Published public private(set) var isRadioReconnectPaused = false
    @Published public private(set) var reconnectAttempt = 0
    @Published public var autoReconnectEnabled: Bool {
        didSet {
            defaults.set(autoReconnectEnabled, forKey: autoReconnectEnabledKey)
            if !autoReconnectEnabled {
                if !isConnected { cancelRadioConnection() }
                isAutoReconnecting = false
                if !isConnected { isConnecting = false }
                updateIdleTimerForCapture()
            } else if !oldValue {
                isRadioReconnectPaused = false
                if !isConnected, !isConnecting, !isDisconnecting, let uuid = lastPairedDeviceUUID {
                    startAutoReconnect(to: uuid)
                }
            }
        }
    }
    
    // Derived Radio State (Convenience for UI Binding)
    // These properties forward values from radioController?.state
    // In a pure MVVM + ObservableObject world, views could observe radioController.state directly,
    // but exposing them here keeps the API similar to before and handles the optional controller gracefully.
    
    var vfoAIndex: Int { radioController?.state?.settings.channelA ?? 0 }
    var vfoBIndex: Int { radioController?.state?.settings.channelB ?? 0 }
    var activeRegionIndex: Int { radioController?.state?.status.currRegion ?? 0 }
    var squelchLevel: Int { radioController?.state?.settings.squelchLevel ?? 0 }
    var doubleChannel: Int { radioController?.state?.settings.doubleChannel ?? 1 }
    var vfoAFrequency: Int { radioController?.state?.settings.vfo1ModFreqX ?? 0 }
    var vfoBFrequency: Int { radioController?.state?.settings.vfo2ModFreqX ?? 0 }
    
    var channels: [Channel] { radioController?.channelsForCurrentRegion ?? [] }
    var regionNames: [String] { radioController?.regionNames ?? [] }
    var memoryChannelCount: Int { radioController?.deviceInfo.channelCount ?? 0 }
    var currentStatus: Status? { radioController?.state?.status }
    private var hasValidRadioReportedSpeakerMicBattery: Bool { (1...100).contains(hmBatteryLevel) }
    var supportsSpeakerMicAccessory: Bool {
        (radioController?.deviceInfo.hasHandMicrophoneSpeaker ?? false) ||
        speakerMicController != nil ||
        lastSpeakerMicDeviceUUID != nil ||
        speakerMicEvidenceIsFresh ||
        hasValidRadioReportedSpeakerMicBattery
    }
    var isSpeakerMicConnected: Bool {
        (speakerMicController?.isConnected ?? false) ||
        speakerMicEvidenceIsFresh ||
        hasValidRadioReportedSpeakerMicBattery ||
        (currentStatus?.isAOCConnected ?? false)
    }
    var isBluetoothAudioConnected: Bool { currentStatus?.isHFPConnected ?? false }
    var speakerMicBatteryPercent: Int {
        let directBattery = speakerMicController?.batteryPercent ?? 0
        if (1...100).contains(directBattery) {
            return directBattery
        }
        return hasValidRadioReportedSpeakerMicBattery ? hmBatteryLevel : 0
    }
    
    // Channel IDs for special functions:
    // VFO A: 252
    // VFO B: 251
    // NOAA Monitoring: 253
    

    
    var isTransmitting: Bool { radioController?.state?.status.isInTx ?? false }
    var isReceiving: Bool { radioController?.state?.status.isInRx ?? false }
    var rssi: Int { Int(radioController?.state?.status.rssi ?? 0) }
    var currentReceivingChannelID: Int? {
        guard isReceiving, let status = currentStatus else { return nil }

        let channelID = status.currChID
        if channelID >= 0 {
            return channelID
        }

        return nil
    }
    var activeChannel: ChannelType { 
        if let val = radioController?.state?.settings.doubleChannel {
            return ChannelType.fromProtocolValue(val)
        }
        return .off
    }
    var currChIDUpper: Int { radioController?.state?.status.currChIDUpper ?? 0 }
    var isScanning: Bool {
        return radioController?.state?.status.isScan ?? radioController?.state?.settings.scan ?? false
    }

    var effectiveMonitorMode: ChannelType {
        if isScanning {
            return .off
        }
        if let val = radioController?.state?.settings.doubleChannel {
            return ChannelType.fromProtocolValue(val)
        }
        return .off
    }

    var monitorModeLabel: String {
        if isScanning {
            return "Scanning"
        }
        return isDualWatchOn ? "Dual Monitor" : "Single Watch"
    }

    var monitorModeSystemImage: String {
        if isScanning {
            return "dot.radiowaves.left.and.right"
        }
        return isDualWatchOn ? "rectangle.split.2x1.fill" : "rectangle"
    }

    
    @Published public var batteryVoltage: Double = 0.0
    @Published public private(set) var batteryLevel: Int?
    @Published public var hmBatteryLevel: Int = 0
    private var hasNotifiedLowBattery = false
    private var lastSpeakerMicEvidenceAt: Date?
    private var lastMemoryChannelAIndex: Int?
    private var lastMemoryChannelBIndex: Int?
    
    @Published public var isBusy: Bool = false
    @Published private(set) var switchingRegion: Int?
    private var regionSwitchTask: Task<Void, Never>?

    var groupProgress: (read: Int, total: Int)? {
        guard let switchingRegion else { return nil }
        let total = min(30, memoryChannelCount)
        let read = activeRegionIndex == switchingRegion ? channels.count { (0..<total).contains($0.channelID) } : 0
        return (read, total)
    }

    var isReadingGroupMemories: Bool {
        guard let progress = groupProgress else { return false }
        return switchingRegion != activeRegionIndex || progress.read < progress.total
    }
    @Published public var errorMessage: String?
    
    private var connectionTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var connectionCleanupTask: Task<Void, Never>?
    private var connectionGeneration = UUID()
    private var speakerMicConnectionTask: Task<Void, Never>?
    private var speakerMicCleanupTask: Task<Void, Never>?
    private var speakerMicGeneration = UUID()
    private var speakerMicConnectionController: SpeakerMicController?
    private var speakerMicObservation: AnyCancellable?
    private let defaults: UserDefaults
    private let makeRadioController: (UUID, RadioManager) -> RadioController
    private var transportBluetoothAvailable = false
    private var connectionHealthTask: Task<Void, Never>?
    private var radioPollTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var lastRadioBatteryRefreshAt: Date?

    // Reuse the underlying transport/controller across reconnect attempts to avoid
    // recreating CoreBluetooth managers repeatedly (can lead to XPC invalid loops).
    private var connectionController: RadioController?
    private var connectionControllerDeviceUUID: UUID?

    private let lastPairedDeviceKey = "com.fieldHT.lastPairedDeviceUUID"
    private let lastSpeakerMicDeviceKey = "com.fieldHT.lastSpeakerMicDeviceUUID"
    private let autoReconnectEnabledKey = "com.fieldHT.autoReconnectEnabled"

    private let maxAutoReconnectDelaySeconds: Double = 15
    private let speakerMicEvidenceTimeout: TimeInterval = 90
    private let normalRadioPollInterval: TimeInterval = 60
    private let speakerMicQuietRadioPollInterval: TimeInterval = 300
    
    public convenience init(restoreSavedRadio: Bool = true, defaults: UserDefaults = .standard) {
        self.init(restoreSavedRadio: restoreSavedRadio, defaults: defaults, makeRadioController: RadioController.newBLE)
    }

    init(restoreSavedRadio: Bool, defaults: UserDefaults,
         makeRadioController: @escaping (UUID, RadioManager) -> RadioController) {
        self.defaults = defaults
        self.makeRadioController = makeRadioController
        if defaults.object(forKey: autoReconnectEnabledKey) == nil {
            defaults.set(true, forKey: autoReconnectEnabledKey)
        }
        self.autoReconnectEnabled = defaults.bool(forKey: autoReconnectEnabledKey)

        if restoreSavedRadio, autoReconnectEnabled, let lastUUID = lastPairedDeviceUUID {
            startAutoReconnect(to: lastUUID)
        }
    }

    public var lastPairedDeviceUUID: UUID? {
        get {
            guard let uuidString = defaults.string(forKey: lastPairedDeviceKey),
                  let uuid = UUID(uuidString: uuidString) else {
                return nil
            }
            return uuid
        }
        set {
            if let uuid = newValue {
                defaults.set(uuid.uuidString, forKey: lastPairedDeviceKey)
            } else {
                defaults.removeObject(forKey: lastPairedDeviceKey)
            }
        }
    }

    public var lastSpeakerMicDeviceUUID: UUID? {
        get {
            guard let uuidString = defaults.string(forKey: lastSpeakerMicDeviceKey),
                  let uuid = UUID(uuidString: uuidString) else {
                return nil
            }
            return uuid
        }
        set {
            if let uuid = newValue {
                defaults.set(uuid.uuidString, forKey: lastSpeakerMicDeviceKey)
            } else {
                defaults.removeObject(forKey: lastSpeakerMicDeviceKey)
            }
        }
    }

    public func forgetLastPairedRadio() {
        let savedUUID = lastPairedDeviceUUID

        autoReconnectEnabled = false
        reconnectTask?.cancel()
        reconnectTask = nil
        isAutoReconnecting = false
        reconnectAttempt = 0
        lastPairedDeviceUUID = nil

        guard savedUUID == connectionControllerDeviceUUID else {
            return
        }

        disconnect()
    }

    private func recordConnectionNote(category: String, message: String, fields: [String: String] = [:]) {
        guard BLECaptureStore.isEnabled else { return }
        Task {
            await BLECaptureStore.shared.recordNote(category: category, message: message, fields: fields)
        }
    }

    private func updateIdleTimerForCapture() {
        #if DEBUG && canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled =
            BLECaptureStore.isEnabled &&
            (isConnected || isConnecting || isAutoReconnecting)
        #endif
    }
    
    private func cancelConnectionTasks() -> Task<Void, Never> {
        let previousCleanup = connectionCleanupTask
        let previousConnection = connectionTask
        let previousReconnect = reconnectTask
        connectionGeneration = UUID()
        regionSwitchTask?.cancel()
        regionSwitchTask = nil
        switchingRegion = nil
        previousConnection?.cancel()
        previousReconnect?.cancel()
        connectionTask = nil
        reconnectTask = nil
        // Finish the old controller's disconnect cleanup before reusing its transport.
        let cleanup = Task {
            await previousCleanup?.value
            await previousConnection?.value
            await previousReconnect?.value
        }
        connectionCleanupTask = cleanup
        return cleanup
    }

    /// Connect to a radio device
    public func connect(to deviceUUID: UUID) {
        guard !isConnecting && !isConnected && !isDisconnecting else { return }

        isRadioReconnectPaused = false
        
        isConnecting = true
        connectionError = nil

        let cleanup = cancelConnectionTasks()
        let generation = connectionGeneration
        isAutoReconnecting = false
        reconnectAttempt = 0
        updateIdleTimerForCapture()

        let startedAt = Date()
        recordConnectionNote(category: "radio_connect_requested", message: "User requested radio connection", fields: [
            "device_uuid": deviceUUID.uuidString
        ])
        
        connectionTask = Task {
            await cleanup.value
            guard !Task.isCancelled, self.connectionGeneration == generation else { return }
            do {
                if let existing = self.connectionController,
                   let existingUUID = self.connectionControllerDeviceUUID,
                   existingUUID != deviceUUID {
                    // Switching devices: tear down the prior controller before reusing state.
                    await existing.disconnect()
                    try Task.checkCancellation()
                    self.connectionController = nil
                    self.connectionControllerDeviceUUID = nil
                }

                let controller = self.connectionController ?? self.makeRadioController(deviceUUID, self)
                self.connectionController = controller
                self.connectionControllerDeviceUUID = deviceUUID

                // Subscribe to changes from the controller before connecting
                subscribeToRadio(controller)

                try await controller.connect()
                try Task.checkCancellation()
                guard self.connectionGeneration == generation else { return }

                self.radioController = controller
                self.lastPairedDeviceUUID = deviceUUID
                self.isConnected = true
                self.isConnecting = false
                self.connectionError = nil
                self.updateIdleTimerForCapture()
                self.recordConnectionNote(category: "radio_connect_completed", message: "Radio connected", fields: [
                    "device_uuid": deviceUUID.uuidString,
                    "elapsed_ms": String(Int(Date().timeIntervalSince(startedAt) * 1000.0))
                ])
                
                // Start polling for battery. Speaker-mic direct BLE is manual-only for now;
                // auto-restoring that second link was causing connection churn.
                startPolling()
            } catch {
                guard self.connectionGeneration == generation else { return }
                if error is CancellationError {
                    self.connectionError = nil
                    self.isConnecting = false
                    self.radioController = nil
                    self.cancellables.removeAll()
                    self.updateIdleTimerForCapture()
                    return
                }

                self.connectionError = BLEError.normalizePairingError(error).localizedDescription
                self.isConnecting = false
                self.radioController = nil
                self.cancellables.removeAll()
                self.updateIdleTimerForCapture()
                self.recordConnectionNote(category: "radio_connect_failed", message: "Radio connection failed", fields: [
                    "device_uuid": deviceUUID.uuidString,
                    "elapsed_ms": String(Int(Date().timeIntervalSince(startedAt) * 1000.0)),
                    "error": error.localizedDescription
                ])

                // A failed manual selection stays failed until the user retries or chooses another device.
                self.isRadioReconnectPaused = true
            }
        }
    }
    
    public func cancelRadioConnection() {
        guard !isConnected else { return }
        isRadioReconnectPaused = true
        let cleanup = cancelConnectionTasks()
        let controller = connectionController
        connectionCleanupTask = Task {
            await cleanup.value
            await controller?.disconnect()
        }
        isConnecting = false
        isAutoReconnecting = false
        connectionError = nil
        radioController = nil
        cancellables.removeAll()
        updateIdleTimerForCapture()
    }

    private func subscribeToRadio(_ radio: RadioController) {
        cancellables.removeAll()
        radio.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshSpeakerMicEvidenceFromStatus()
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
            
        radio.$state.sink { [weak self] state in
            guard let state else { return }
            let memoryRange = 0..<state.deviceInfo.channelCount
            if memoryRange.contains(state.settings.channelA) { self?.lastMemoryChannelAIndex = state.settings.channelA }
            if memoryRange.contains(state.settings.channelB) { self?.lastMemoryChannelBIndex = state.settings.channelB }
        }
        .store(in: &cancellables)
    }
    
    /// Disconnect from the radio
    public func disconnect() {
        guard !isDisconnecting else { return }
        isDisconnecting = true
        // A user action implies we should stop trying to reconnect.
        autoReconnectEnabled = false

        let cleanup = cancelConnectionTasks()
        let generation = connectionGeneration
        isAutoReconnecting = false
        reconnectAttempt = 0
        stopConnectionHealthLogging()

        stopPolling()
        cancellables.removeAll()
        disconnectSpeakerMic()
        
        let controller = connectionController ?? radioController
        Task {
            defer { self.isDisconnecting = false }
            await cleanup.value
            guard self.connectionGeneration == generation else { return }
            if let controller {
                await controller.disconnect()
            }

            await MainActor.run {
                guard self.connectionGeneration == generation else { return }
                // Keep the main controller alive so a manual reconnect uses the same
                // CBCentralManager instead of recreating it in a transient state.
                self.radioController = nil
                self.speakerMicController = nil
                self.isConnected = false
                self.isConnecting = false
                self.connectionError = nil
                self.speakerMicConnectionError = nil
                self.isSpeakerMicConnecting = false
                self.hmBatteryLevel = 0
                self.lastSpeakerMicEvidenceAt = nil
                self.lastMemoryChannelAIndex = nil
                self.lastMemoryChannelBIndex = nil
                self.updateIdleTimerForCapture()
            }
        }
    }

    /// Called by the BLE layer when the transport drops unexpectedly.
    /// This is intentionally lightweight and safe to call multiple times.
    public func handleTransportDidDisconnect(error: Error?) {
        guard !isDisconnecting, isConnected || isConnecting || isAutoReconnecting else { return }
        cancelSpeakerMicConnection()
        let status = currentStatus
        print(
            "RadioManager: transport disconnected " +
            "error=\(error?.localizedDescription ?? "nil") " +
            "aoc=\(status?.isAOCConnected ?? false) " +
            "hfp=\(status?.isHFPConnected ?? false) " +
            "tx=\(status?.isInTx ?? false) " +
            "rx=\(status?.isInRx ?? false)"
        )
        // Prevent an in-flight connect task from racing with the disconnect callback.
        _ = cancelConnectionTasks()

        stopPolling()
        stopConnectionHealthLogging()
        cancellables.removeAll()

        connectionController?.handleTransportDidDisconnect()
        radioController = nil
        isConnected = false
        isConnecting = false
        isSpeakerMicConnecting = false
        updateIdleTimerForCapture()
        lastMemoryChannelAIndex = nil
        lastMemoryChannelBIndex = nil

        let failure = error.map { BLEError.normalizePairingError($0) }
        connectionError = failure?.localizedDescription

        recordConnectionNote(category: "radio_transport_disconnected", message: "Radio transport disconnected", fields: [
            "device_uuid": connectionControllerDeviceUUID?.uuidString ?? lastPairedDeviceUUID?.uuidString ?? "unknown",
            "error": error?.localizedDescription ?? "nil"
        ])

        if (failure as? BLEError) == .pairingRequired {
            isRadioReconnectPaused = true
            isAutoReconnecting = false
            reconnectAttempt = 0
            updateIdleTimerForCapture()
            return
        }

        if autoReconnectEnabled, let uuid = lastPairedDeviceUUID {
            startAutoReconnect(to: uuid)
        }
    }

    public func handleTransportBluetoothUnavailable() {
        transportBluetoothAvailable = false
    }

    public func handleTransportBluetoothAvailable() {
        transportBluetoothAvailable = true
        guard autoReconnectEnabled, !isRadioReconnectPaused, !isConnected, !isConnecting, !isDisconnecting,
              reconnectTask == nil, let uuid = lastPairedDeviceUUID else { return }
        startAutoReconnect(to: uuid)
    }

    private func startAutoReconnect(to deviceUUID: UUID) {
        guard autoReconnectEnabled, !isRadioReconnectPaused else { return }
        guard !isConnected, !isDisconnecting else { return }

        // Avoid multiple loops.
        if reconnectTask != nil { return }

        let cleanup = cancelConnectionTasks()
        let generation = connectionGeneration
        isAutoReconnecting = true
        reconnectAttempt = 0
        connectionError = "Connection lost. Reconnecting..."
        updateIdleTimerForCapture()
        recordConnectionNote(category: "radio_reconnect_started", message: "Started auto reconnect loop", fields: [
            "device_uuid": deviceUUID.uuidString
        ])

        reconnectTask = Task { [weak self] in
            await cleanup.value
            guard let self else { return }
            guard !Task.isCancelled, self.connectionGeneration == generation else { return }

            while !Task.isCancelled, self.connectionGeneration == generation {
                if !self.autoReconnectEnabled || self.isRadioReconnectPaused {
                    break
                }
                if self.isConnected {
                    break
                }
                if self.isConnecting {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    continue
                }

                self.isConnecting = true
                self.connectionError = "Connection lost. Reconnecting..."
                self.updateIdleTimerForCapture()
                self.recordConnectionNote(category: "radio_reconnect_attempt", message: "Attempting radio reconnect", fields: [
                    "device_uuid": deviceUUID.uuidString,
                    "attempt": String(self.reconnectAttempt + 1)
                ])

                do {
                    if let existing = self.connectionController,
                       let existingUUID = self.connectionControllerDeviceUUID,
                       existingUUID != deviceUUID {
                        await existing.disconnect()
                        try Task.checkCancellation()
                        self.connectionController = nil
                        self.connectionControllerDeviceUUID = nil
                    }

                    let controller = self.connectionController ?? self.makeRadioController(deviceUUID, self)
                    self.connectionController = controller
                    self.connectionControllerDeviceUUID = deviceUUID

                    self.subscribeToRadio(controller)
                    try await controller.connect()
                    try Task.checkCancellation()
                    guard self.connectionGeneration == generation else { return }

                    self.radioController = controller
                    self.isConnected = true
                    self.isConnecting = false
                    self.isAutoReconnecting = false
                    self.reconnectAttempt = 0
                    self.connectionError = nil
                    self.updateIdleTimerForCapture()
                    self.recordConnectionNote(category: "radio_reconnect_completed", message: "Radio reconnect succeeded", fields: [
                        "device_uuid": deviceUUID.uuidString
                    ])
                    self.startPolling()
                    break
                } catch {
                    guard self.connectionGeneration == generation else { return }
                    if error is CancellationError || Task.isCancelled {
                        break
                    }

                    self.radioController = nil
                    self.isConnected = false
                    self.isConnecting = false
                    self.cancellables.removeAll()
                    self.updateIdleTimerForCapture()

                    let failure = BLEError.normalizePairingError(error)
                    if (failure as? BLEError) == .pairingRequired {
                        self.isRadioReconnectPaused = true
                        self.connectionError = failure.localizedDescription
                        break
                    }

                    self.connectionError = "Connection lost. Reconnecting..."

                    // Keep the user's reconnect preference; the powered-on callback resumes it.
                    if let bleError = error as? BLEError,
                       (bleError == .bluetoothUnavailable || bleError == .bluetoothPoweredOff || bleError == .bluetoothUnauthorized),
                       !self.transportBluetoothAvailable {
                        self.isConnecting = false
                        self.radioController = nil
                        self.cancellables.removeAll()
                        self.connectionError = error.localizedDescription
                        self.updateIdleTimerForCapture()
                        self.recordConnectionNote(category: "radio_reconnect_waiting", message: "Waiting for Bluetooth before reconnecting", fields: [
                            "device_uuid": deviceUUID.uuidString,
                            "error": error.localizedDescription
                        ])
                        break
                    }

                    if !ConnectionUXPolicy.shouldRetryRadio(afterFailedAttempts: self.reconnectAttempt + 1) {
                        self.isRadioReconnectPaused = true
                        self.connectionError = "Could not reach the saved radio. Reconnect when it is nearby, or choose another radio."
                        break
                    }

                    let delaySeconds = self.nextReconnectDelaySeconds(attempt: self.reconnectAttempt)
                    self.recordConnectionNote(category: "radio_reconnect_retry_scheduled", message: "Scheduling next radio reconnect attempt", fields: [
                        "device_uuid": deviceUUID.uuidString,
                        "attempt": String(self.reconnectAttempt + 1),
                        "delay_seconds": String(format: "%.2f", delaySeconds),
                        "error": error.localizedDescription
                    ])
                    self.reconnectAttempt += 1
                    try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
                }
            }

            await MainActor.run {
                guard self.connectionGeneration == generation else { return }
                self.reconnectTask = nil
                self.isConnecting = false
                self.isAutoReconnecting = false
                self.updateIdleTimerForCapture()
            }
        }
    }

    private func nextReconnectDelaySeconds(attempt: Int) -> Double {
        let schedule: [Double] = [0.25, 0.5, 1.0, 2.0, 4.0, 8.0, maxAutoReconnectDelaySeconds]
        let index = min(attempt, schedule.count - 1)
        let base = schedule[index]
        let jitter = Double.random(in: 0...(base * 0.15))
        return min(maxAutoReconnectDelaySeconds, base + jitter)
    }

    private var speakerMicEvidenceIsFresh: Bool {
        guard let lastSpeakerMicEvidenceAt else { return false }
        return Date().timeIntervalSince(lastSpeakerMicEvidenceAt) < speakerMicEvidenceTimeout
    }

    private func noteSpeakerMicEvidence() {
        lastSpeakerMicEvidenceAt = Date()
    }

    private func refreshSpeakerMicEvidenceFromStatus() {
        if currentStatus?.isAOCConnected == true {
            noteSpeakerMicEvidence()
        }

        if !speakerMicEvidenceIsFresh && currentStatus?.isAOCConnected != true && hmBatteryLevel <= 0 {
            objectWillChange.send()
        }
    }

    private func cancelSpeakerMicTasks() -> Task<Void, Never> {
        let previousCleanup = speakerMicCleanupTask
        let previousAttempt = speakerMicConnectionTask
        speakerMicGeneration = UUID()
        previousAttempt?.cancel()
        speakerMicConnectionTask = nil
        let cleanup = Task {
            await previousCleanup?.value
            await previousAttempt?.value
        }
        speakerMicCleanupTask = cleanup
        return cleanup
    }

    public func connectSpeakerMic(to deviceUUID: UUID) {
        guard isConnected, !isDisconnecting else { return }
        if speakerMicController?.deviceUUID == deviceUUID, speakerMicController?.isConnected == true { return }
        let cleanup = cancelSpeakerMicTasks()
        let generation = speakerMicGeneration
        isSpeakerMicConnecting = true
        speakerMicConnectionError = nil
        if speakerMicController?.deviceUUID != deviceUUID { speakerMicController = nil }
        speakerMicConnectionTask = Task { [weak self] in
            await cleanup.value
            guard let self, !Task.isCancelled, self.speakerMicGeneration == generation else { return }
            if let existing = self.speakerMicConnectionController, existing.deviceUUID != deviceUUID {
                await existing.disconnect()
                guard !Task.isCancelled, self.speakerMicGeneration == generation else { return }
                self.speakerMicConnectionController = nil
                self.speakerMicController = nil
            }
            let controller = self.speakerMicConnectionController ?? SpeakerMicController.newBLE(deviceUUID: deviceUUID)
            self.speakerMicConnectionController = controller
            self.speakerMicObservation = controller.objectWillChange.receive(on: RunLoop.main).sink { [weak self, weak controller] _ in
                guard let self, let controller, self.speakerMicConnectionController === controller else { return }
                if !controller.isConnected && !self.isSpeakerMicConnecting {
                    self.speakerMicController = nil
                    self.speakerMicConnectionError = controller.errorMessage
                }
                self.objectWillChange.send()
            }
            do {
                try await controller.connect()
                try Task.checkCancellation()
                guard self.speakerMicGeneration == generation else { return }
                self.speakerMicController = controller
                self.lastSpeakerMicDeviceUUID = deviceUUID
                self.isSpeakerMicConnecting = false
                self.speakerMicConnectionError = nil
                self.noteSpeakerMicEvidence()
            } catch {
                await controller.disconnect()
                guard self.speakerMicGeneration == generation else { return }
                self.speakerMicController = nil
                self.isSpeakerMicConnecting = false
                self.speakerMicConnectionError = error is CancellationError ? nil : error.localizedDescription
            }
        }
    }

    public func cancelSpeakerMicConnection() {
        guard isSpeakerMicConnecting else { return }
        disconnectSpeakerMic()
    }

    public func disconnectSpeakerMic() {
        let cleanup = cancelSpeakerMicTasks()
        let controller = speakerMicConnectionController ?? speakerMicController
        speakerMicObservation = nil
        speakerMicCleanupTask = Task {
            await cleanup.value
            await controller?.disconnect()
        }
        speakerMicController = nil
        isSpeakerMicConnecting = false
        speakerMicConnectionError = nil
    }

    public func forgetLastSpeakerMic() {
        disconnectSpeakerMic()
        lastSpeakerMicDeviceUUID = nil
        objectWillChange.send()
    }
    
    // MARK: - Polling
    
    private func startPolling() {
        stopPolling()
        startConnectionHealthLogging()
        radioPollTask = Task { [weak self] in
            await self?.runRadioBatteryPollLoop()
        }
    }
    
    private func stopPolling() {
        radioPollTask?.cancel()
        radioPollTask = nil
        batteryLevel = nil
        batteryVoltage = 0
        lastRadioBatteryRefreshAt = nil
        hasNotifiedLowBattery = false
    }

    private var shouldReduceRadioPollingForSpeakerMic: Bool {
        (speakerMicController?.isConnected ?? false) ||
        speakerMicEvidenceIsFresh ||
        (currentStatus?.isAOCConnected ?? false) ||
        (currentStatus?.isHFPConnected ?? false)
    }

    private var currentRadioPollInterval: TimeInterval {
        shouldReduceRadioPollingForSpeakerMic ? speakerMicQuietRadioPollInterval : normalRadioPollInterval
    }

    private func runRadioBatteryPollLoop() async {
        await performRadioBatteryPollIfNeeded(reason: "initial")
        if batteryLevel == nil {
            // Some radios finish initializing their power status after connecting.
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            await performRadioBatteryPollIfNeeded(reason: "startup retry")
        }

        while !Task.isCancelled {
            let interval = currentRadioPollInterval
            let nanoseconds = UInt64(interval * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            await performRadioBatteryPollIfNeeded(reason: "periodic")
        }
    }

    private func performRadioBatteryPollIfNeeded(reason: String) async {
        guard radioController != nil else { return }

        let quietMode = shouldReduceRadioPollingForSpeakerMic
        if quietMode {
            let now = Date()
            if let lastRadioBatteryRefreshAt,
               now.timeIntervalSince(lastRadioBatteryRefreshAt) < speakerMicQuietRadioPollInterval {
                recordConnectionNote(category: "radio_poll_quiet_skip", message: "Skipped radio poll during speaker mic quiet mode", fields: [
                    "reason": reason,
                    "quiet_interval_seconds": String(Int(speakerMicQuietRadioPollInterval)),
                    "last_refresh_age_seconds": String(Int(now.timeIntervalSince(lastRadioBatteryRefreshAt)))
                ])
                return
            }
        }

        await refreshBattery(reason: reason, quietMode: quietMode)
    }

    private func startConnectionHealthLogging() {
        stopConnectionHealthLogging()

        guard let uuid = lastPairedDeviceUUID else { return }
        let startedAt = Date()
        recordConnectionNote(category: "connection_health_started", message: "Started connection health logging", fields: [
            "device_uuid": uuid.uuidString
        ])

        connectionHealthTask = Task { [weak self] in
            guard let self else { return }

            while !Task.isCancelled {
                guard self.isConnected, let controller = self.radioController else {
                    break
                }

                let uptimeMs = Int(Date().timeIntervalSince(startedAt) * 1000.0)
                let status = controller.state?.status
                self.recordConnectionNote(category: "connection_health", message: "Radio connection health heartbeat", fields: [
                    "device_uuid": uuid.uuidString,
                    "uptime_ms": String(uptimeMs),
                    "transport_ready": String(controller.isConnected),
                    "scan": String(controller.state?.settings.scan ?? false),
                    "rx": String(status?.isInRx ?? false),
                    "tx": String(status?.isInTx ?? false),
                    "rssi": String(Int(status?.rssi ?? 0))
                ])

                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    private func stopConnectionHealthLogging() {
        connectionHealthTask?.cancel()
        connectionHealthTask = nil
    }
    
    private func refreshBattery(reason: String, quietMode: Bool) async {
        guard let controller = radioController, !Task.isCancelled else { return }
        let generation = connectionGeneration
        func stillConnected() -> Bool {
            !Task.isCancelled && connectionGeneration == generation && radioController === controller && isConnected
        }

        // The percentage and voltage selectors can succeed independently.
        let percent = try? await controller.batteryLevelAsPercentage()
        guard stillConnected() else { return }
        batteryLevel = percent.flatMap { (0...100).contains($0) ? $0 : nil }
        if batteryLevel != nil { lastRadioBatteryRefreshAt = Date() }

        if !quietMode {
            let volts = try? await controller.batteryVoltage()
            guard stillConnected() else { return }
            batteryVoltage = volts ?? 0
        } else {
            batteryVoltage = 0
        }

        if currentStatus?.isAOCConnected == true {
            noteSpeakerMicEvidence()
        }

        // The live AOC status bit appears noisy on some radios, so keep trying the
        // accessory battery read while we have recent evidence the speaker mic exists.
        if !quietMode && (supportsSpeakerMicAccessory || speakerMicEvidenceIsFresh || hasValidRadioReportedSpeakerMicBattery) {
            let accessoryLevel = try? await controller.rcBatteryLevel()
            guard stillConnected() else { return }
            if let hmLevel = accessoryLevel, (1...100).contains(hmLevel) {
                self.hmBatteryLevel = hmLevel
                noteSpeakerMicEvidence()
            } else if !speakerMicEvidenceIsFresh && currentStatus?.isAOCConnected != true {
                self.hmBatteryLevel = 0
            }
        }

        guard let level = batteryLevel else {
            recordConnectionNote(category: "radio_poll_failed", message: "Radio percentage unavailable", fields: ["reason": reason])
            return
        }
        recordConnectionNote(category: "radio_poll_completed", message: "Radio battery poll completed", fields: [
            "reason": reason,
            "quiet_mode": String(quietMode),
            "include_voltage": String(!quietMode),
            "include_speaker_mic_battery": String(!quietMode)
        ])

        // Fire a low-battery notification once when crossing below 10%.
        // Reset the flag when the battery recovers above 15% (e.g. plugged in).
        if level > 15 {
            hasNotifiedLowBattery = false
        } else if level <= 10 && level > 0 && !hasNotifiedLowBattery {
            hasNotifiedLowBattery = true
            print("RadioManager: low battery threshold reached at \(level)%")
            NotificationManager.shared.scheduleLowBatteryNotification(level: level)
        }
    }

    /// Enable low power (power saving) mode on the radio.
    public func enableLowPowerMode() {
        guard let controller = radioController else {
            print("RadioManager: enableLowPowerMode ignored because radio is not connected")
            errorMessage = "Radio is not connected."
            return
        }
        print("RadioManager: enabling low power mode")
        isBusy = true
        Task {
            do {
                guard var settings = controller.state?.settings else {
                    throw NSError(
                        domain: "FieldHT.RadioManager",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Radio settings are unavailable."]
                    )
                }
                if settings.powerSavingMode {
                    print("RadioManager: low power mode already enabled")
                    await MainActor.run {
                        self.isBusy = false
                    }
                    return
                }
                settings.powerSavingMode = true
                try await controller.setSettings(settings)
                print("RadioManager: low power mode enabled successfully")
                await MainActor.run {
                    self.isBusy = false
                }
            } catch {
                print("RadioManager: failed to enable low power mode: \(error.localizedDescription)")
                await MainActor.run {
                    self.errorMessage = "Failed to enable low power mode: \(error.localizedDescription)"
                    self.isBusy = false
                }
            }
        }
    }
    
    // MARK: - Actions
    
    var isDualWatchOn: Bool {
        return effectiveMonitorMode != .off
    }

    func setDualWatch(_ isOn: Bool) {
        let newValue: ChannelType = isOn ? .a : .off
        guard let controller = radioController, var settings = controller.state?.settings else {
            print("RadioManager: No controller or state!")
            return
        }
        isBusy = true
        Task {
            do {
                settings.doubleChannel = newValue.toProtocolValue()
                try await controller.setSettings(settings)
                print("RadioManager: Squelch set doubleChannel")
                isBusy = false
            } catch {
                print("RadioManager: Failed to set doubleChannel: \(error)")
                errorMessage = "Failed to set doubleChannel: \(error.localizedDescription)"
                isBusy = false
            }
        }
    }
    
    // MARK: - Scanning Control
    
    public func setScanning(_ shouldScan: Bool) {
        guard !isBusy else { return }
        Task {
            do { _ = try await setScanningAndVerify(shouldScan) }
            catch { errorMessage = "Failed to set scan state: \(error.localizedDescription)" }
        }
    }

    @discardableResult
    func setScanningAndVerify(_ requested: Bool?) async throws -> Bool {
        guard let controller = radioController else { throw BLEError.notConnected }
        guard !isBusy else { throw RadioMaintenanceError.operationInProgress }
        isBusy = true
        defer { isBusy = false }
        let scanning = try await controller.setMemoryScanning(requested)
        guard radioController === controller else { throw BLEError.notConnected }
        return scanning
    }

    // MARK: - Radio Control Actions
    
    public func setChannelA(_ index: Int) {
        print("RadioManager: setChannelA(\(index))")
        guard let controller = radioController, var settings = controller.state?.settings else {
            print("RadioManager: No controller or state!")
            return
        }
        if index < 250 {
            lastMemoryChannelAIndex = index
        }
        isBusy = true
        Task {
            do {
                settings.channelA = index
                try await controller.setSettings(settings)
                print("RadioManager: Channel A set successfully")
                isBusy = false
            } catch {
                print("RadioManager: Failed to set Channel A: \(error)")
                errorMessage = "Failed to set Channel A: \(error.localizedDescription)"
                isBusy = false
            }
        }
    }
    
    public func setChannelB(_ index: Int) {
        guard let controller = radioController, var settings = controller.state?.settings else { return }
        if index < 250 {
            lastMemoryChannelBIndex = index
        }
        isBusy = true
        Task {
            do {
                settings.channelB = index
                try await controller.setSettings(settings)
                isBusy = false
            } catch {
                errorMessage = "Failed to set Channel B: \(error.localizedDescription)"
                isBusy = false
            }
        }
    }
    
    public func setRegion(_ index: Int) {
        guard isConnected, !isBusy, switchingRegion == nil else { return }
        let generation = connectionGeneration
        switchingRegion = index
        regionSwitchTask = Task {
            do {
                try Task.checkCancellation()
                try await switchRegionAndVerify(index, generation: generation)
            } catch {
                guard !Task.isCancelled, generation == connectionGeneration else { return }
                errorMessage = "Failed to set Region: \(error.localizedDescription)"
            }
        }
    }

    func setRegionAndVerify(_ index: Int) async throws {
        guard !isBusy, switchingRegion == nil else { throw RadioMaintenanceError.operationInProgress }
        switchingRegion = index
        try await switchRegionAndVerify(index, generation: connectionGeneration)
    }

    private func switchRegionAndVerify(_ index: Int, generation: UUID) async throws {
        defer {
            if generation == connectionGeneration {
                switchingRegion = nil
                regionSwitchTask = nil
            }
        }
        guard generation == connectionGeneration, isConnected, let controller = radioController else {
            throw BLEError.notConnected
        }
        try await controller.setRegion(index)
        guard generation == connectionGeneration, isConnected, radioController === controller else {
            throw BLEError.notConnected
        }
        guard activeRegionIndex == index else { throw RadioError.regionSwitchFailed }
    }

    public func setSquelch(_ level: Int) {
        print("RadioManager: setSquelch(\(level))")
        guard let controller = radioController, var settings = controller.state?.settings else {
            print("RadioManager: No controller or state!")
            return
        }
        isBusy = true
        Task {
            do {
                settings.squelchLevel = level
                try await controller.setSettings(settings)
                print("RadioManager: Squelch set successfully")
                isBusy = false
            } catch {
                print("RadioManager: Failed to set Squelch: \(error)")
                errorMessage = "Failed to set Squelch: \(error.localizedDescription)"
                isBusy = false
            }
        }
    }

    // MARK: - Volume Control

    /// Get current volume level
    public func getVolume() async -> Int {
        guard let controller = radioController else { return 0 }
        do {
            return try await controller.volume()
        } catch {
            print("RadioManager: Failed to get volume: \(error)")
            return 0
        }
    }

    /// Set volume level (0-100)
    public func setVolume(_ level: Int) {
        guard let controller = radioController else { return }
        Task {
            do {
                try await controller.setVolume(level)
                print("RadioManager: Volume set to \(level)")
            } catch {
                print("RadioManager: Failed to set volume: \(error)")
                errorMessage = "Failed to set volume: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - VFO Control
    
    /// Check if VFO mode is active for channel A
    var isVFOA: Bool {
        return [251, 252].contains(vfoAIndex)
    }
    
    /// Check if VFO mode is active for channel B
    var isVFOB: Bool {
        return [251, 252].contains(vfoBIndex)
    }
    
    /// Toggle VFO mode for a channel
    public func toggleVFO(for channel: ChannelType) {
        let vfoIndex = 252 // VFO A
        
        if channel == .a {
            if isVFOA {
                setChannelA(restoredMemoryChannelIndex(for: .a))
            } else {
                setChannelA(vfoIndex)
            }
        } else if channel == .b {
             if isVFOB {
                setChannelB(restoredMemoryChannelIndex(for: .b))
            } else {
                setChannelB(vfoIndex - 1) // confirmed on 251
            }
        }
    }

    private func restoredMemoryChannelIndex(for channel: ChannelType) -> Int {
        let rememberedIndex: Int?
        let currentIndex: Int

        switch channel {
        case .a:
            rememberedIndex = lastMemoryChannelAIndex
            currentIndex = vfoAIndex
        case .b:
            rememberedIndex = lastMemoryChannelBIndex
            currentIndex = vfoBIndex
        case .off:
            return 0
        }

        let memoryRange = 0..<memoryChannelCount
        if let rememberedIndex, memoryRange.contains(rememberedIndex) {
            return rememberedIndex
        }

        if memoryRange.contains(currentIndex) {
            return currentIndex
        }

        return 0
    }
    
    /// Get calculated VFO Frequency in MHz
    var vfoAFrequencyMHz: Double {
        return vfoAChannel?.rxFreq ?? 0.0
    }
    
    var vfoBFrequencyMHz: Double {
        return vfoBChannel?.rxFreq ?? 0.0
    }

    /// Get VFO A Channel object
    var vfoAChannel: Channel? {
        let id = isVFOA ? vfoAIndex : 252
        return radioController?.channelsForCurrentRegion.first(where: { $0.channelID == id })
    }

    /// Get VFO B Channel object
    var vfoBChannel: Channel? {
        let id = isVFOB ? vfoBIndex : 251
        return radioController?.channelsForCurrentRegion.first(where: { $0.channelID == id })
    }
    
    /// Selects a VFO and tunes it directly.
    public func tuneVFO(_ frequency: Double, for channel: ChannelType) async throws {
        guard let controller = radioController, channel != .off else {
            throw BLEError.notConnected
        }

        let vfoID = channel == .a ? 252 : 251
        isBusy = true
        defer { isBusy = false }

        var settings = try await controller.refreshSettings()
        switch channel {
        case .a:
            if settings.channelA < 250 {
                lastMemoryChannelAIndex = settings.channelA
            }
            settings.channelA = vfoID
        case .b:
            if settings.channelB < 250 {
                lastMemoryChannelBIndex = settings.channelB
            }
            settings.channelB = vfoID
        case .off:
            throw BLEError.notConnected
        }

        try await controller.setChannel(vfoID, txFreq: frequency, rxFreq: frequency)
        try await controller.setSettings(settings)
    }

    /// Set frequency for VFO without requiring callers to manage an asynchronous task.
    public func setFrequency(_ frequency: Double, for channel: ChannelType) {
        Task {
            do {
                try await tuneVFO(frequency, for: channel)
            } catch {
                print("Failed to set VFO frequency: \(error)")
                errorMessage = "Failed to set VFO frequency: \(error.localizedDescription)"
            }
        }
    }

    public func setFrequencyScan(
        frequencyMHz: Double,
        mode: FrequencyMode,
        stepKHz: Double,
        rxSubAudio: SubAudio?,
        txSubAudio: SubAudio?
    ) async throws {
        guard let controller = radioController else { throw BLEError.notConnected }
        isBusy = true
        defer { isBusy = false }
        try await controller.setFrequencyScan(
            frequencyMHz: frequencyMHz,
            mode: mode,
            step: FrequencyScanStep(kHz: stepKHz),
            rxSubAudio: rxSubAudio,
            txSubAudio: txSubAudio
        )
    }

    public func getFrequencyScanStatus() async throws -> FrequencyModeStatus {
        guard let controller = radioController else { throw BLEError.notConnected }
        return try await controller.getFrequencyScanStatus()
    }

    public func getFrequencyRanges() async throws -> DeviceFrequencyRanges {
        guard let controller = radioController else { throw BLEError.notConnected }
        return try await controller.getFrequencyRanges()
    }

    public func memoryChannel(inRegion regionID: Int, slot: Int) async throws -> Channel {
        guard let controller = radioController else { throw BLEError.notConnected }
        isBusy = true
        defer { isBusy = false }
        return try await controller.memoryChannel(inRegion: regionID, slot: slot)
    }

    public func saveScanHit(
        frequencyMHz: Double,
        rxSubAudio: SubAudio?,
        inRegion regionID: Int,
        replacing previous: Channel,
        on expectedController: RadioController
    ) async throws {
        guard let controller = radioController, controller === expectedController else {
            throw ChannelPlanError.radioChanged
        }
        isBusy = true
        defer { isBusy = false }
        try await controller.saveScanHit(
            frequencyMHz: frequencyMHz,
            rxSubAudio: rxSubAudio,
            inRegion: regionID,
            replacing: previous
        )
    }

    public func setSplitFrequency(rxMHz: Double, txMHz: Double, for channel: ChannelType) {
        guard let controller = radioController else { return }

        let vfoID = channel == .a ? 252 : 251
        isBusy = true
        Task {
            do {
                try await controller.setChannel(vfoID, txFreq: txMHz, rxFreq: rxMHz)
                isBusy = false
            } catch {
                errorMessage = "Failed to set VFO split frequency: \(error.localizedDescription)"
                isBusy = false
            }
        }
    }

    public func setSplitFrequencyAndCTCSS(
        rxMHz: Double,
        txMHz: Double,
        rxCTCSSHz: Double?,
        txCTCSSHz: Double?,
        for channel: ChannelType
    ) {
        guard let controller = radioController else { return }

        let vfoID = channel == .a ? 252 : 251
        isBusy = true
        Task {
            do {
                // Prefer updating the full channel to preserve existing settings.
                let existing = controller.channelsForCurrentRegion.first(where: { $0.channelID == vfoID })
                var ch = existing ?? Channel.empty(channelID: vfoID)
                if existing == nil {
                    // If we didn't have a hydrated VFO channel, default to HIGH power instead of
                    // unintentionally forcing LOW by using Channel.empty().
                    ch.txAtMaxPower = true
                    ch.txAtMedPower = false
                    ch.fixedTxPower = false
                }
                ch.rxFreq = rxMHz
                ch.txFreq = txMHz
                ch.rxSubAudio = rxCTCSSHz.map { .frequency($0) }
                ch.txSubAudio = txCTCSSHz.map { .frequency($0) }
                try await controller.setChannel(ch)
                isBusy = false
            } catch {
                errorMessage = "Failed to set VFO tones: \(error.localizedDescription)"
                isBusy = false
            }
        }
    }
    
    public func switchActiveChannel(to channel: ChannelType) {
        print("RadioManager: switchActiveChannel(\(channel))")
        guard let controller = radioController, var settings = controller.state?.settings else {
            print("RadioManager: No controller or state!")
            return
        }
        isBusy = true
        Task {
            do {
                settings.doubleChannel = channel.toProtocolValue()
                try await controller.setSettings(settings)
                // The activeChannel derived property will update automatically when state changes
                print("RadioManager: Active channel switched to \(channel)")
                isBusy = false
            } catch {
                print("RadioManager: Failed to switch channel: \(error)")
                errorMessage = "Failed to switch channel: \(error.localizedDescription)"
                isBusy = false
            }
        }
    }
    public func updateChannel(_ channel: Channel) {
        guard let controller = radioController else { return }
        isBusy = true
        Task {
            do {
                try await controller.setChannel(channel)
                isBusy = false
            } catch {
                errorMessage = "Failed to update channel: \(error.localizedDescription)"
                isBusy = false
            }
        }
    }

    // MARK: - Satellite mode (reverse-engineered)

    public func setFreqModeParameters(
        rxMHz: Double,
        txMHz: Double,
        rxCTCSSHz: Double? = nil,
        txCTCSSHz: Double? = nil
    ) {
        guard let controller = radioController else { return }
        Task {
            do {
                let rxTone = rxCTCSSHz.map { SubAudio.frequency($0) }
                let txTone = txCTCSSHz.map { SubAudio.frequency($0) }
                try await controller.setFreqModeParameters(
                    rxMHz: rxMHz,
                    txMHz: txMHz,
                    rxSubAudio: rxTone,
                    txSubAudio: txTone
                )
            } catch {
                print("Failed to set freq mode parameters: \(error)")
            }
        }
    }

    public func setSatModeInfo(
        name: String,
        rangeKm: Double,
        dopplerShiftHz: Int,
        azimuthDeg: Double,
        elevationDeg: Double,
        altitudeKm: Double
    ) {
        guard let controller = radioController else { return }
        Task {
            do {
                try await controller.setSatModeInfo(
                    name: name,
                    rangeKm: rangeKm,
                    dopplerShiftHz: dopplerShiftHz,
                    azimuthDeg: azimuthDeg,
                    elevationDeg: elevationDeg,
                    altitudeKm: altitudeKm
                )
            } catch {
                print("Failed to set satellite mode info: \(error)")
            }
        }
    }

    // MARK: - Beacon Settings

    /// Get beacon settings from radio
    public func getBeaconSettings() async throws -> BeaconSettings {
        guard let controller = radioController else {
            throw RadioError.stateNotInitialized
        }
        return try await controller.getBeaconSettings()
    }

    /// Set beacon settings on radio
    @discardableResult
    public func setBeaconSettings(_ settings: BeaconSettings) async throws -> BeaconSettings {
        guard let controller = radioController else {
            throw RadioError.stateNotInitialized
        }
        return try await controller.setBeaconSettings(settings)
    }

    public func setDigitalSignalEnabled(_ isEnabled: Bool) async throws {
        guard let controller = radioController else {
            throw RadioError.stateNotInitialized
        }
        isBusy = true
        defer { isBusy = false }
        try await controller.setDigitalSignalEnabled(isEnabled)
    }

    public func setKISSTNCEnabled(_ isEnabled: Bool) async throws {
        guard let controller = radioController, var currentSettings = controller.state?.settings else {
            throw RadioError.stateNotInitialized
        }
        isBusy = true
        defer { isBusy = false }
        currentSettings.kissEnabled = isEnabled
        try await controller.setSettings(currentSettings)
    }

    public func setAutoShareLocationChannel(_ channelID: Int?) async throws {
        guard let controller = radioController, var currentSettings = controller.state?.settings else {
            throw RadioError.stateNotInitialized
        }
        guard channelID == nil || (0...254).contains(channelID!) else {
            throw RadioError.stateNotInitialized
        }
        isBusy = true
        defer { isBusy = false }
        currentSettings.autoShareLocCh = channelID
        try await controller.setSettings(currentSettings)
    }

    public func getAPRSPath() async throws -> String {
        guard let controller = radioController else {
            throw RadioError.stateNotInitialized
        }
        return try await controller.getAPRSPath()
    }

    public func setAPRSPath(_ path: String) async throws {
        guard let controller = radioController else {
            throw RadioError.stateNotInitialized
        }
        try await controller.setAPRSPath(path)
    }
}
