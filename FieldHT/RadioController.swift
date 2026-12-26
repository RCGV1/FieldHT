import Foundation
import Combine

/// High-level interface for controlling Benshi radios
public class RadioController: ObservableObject {
    private enum ChannelHydrationDecision {
        case suspended
        case waitForRegionSwitch
        case waitForExisting(Task<Void, Error>, canJoin: Bool)
        case started(UUID, Task<Void, Error>)
    }

    private let connection: CommandConnection
    private let beaconWritePermit = AsyncSemaphore(value: 1)
    private let settingsWritePermit = AsyncSemaphore(value: 1)
    private let memoryScanPermit = AsyncSemaphore(value: 1)
    private var dualWatchBeforeScan: Int?
    private let frequencyModePermit = AsyncSemaphore(value: 1)
    private var frequencyModeSession = UUID()
    private var ownedSatelliteMode: (id: UUID, rxHz: UInt32, txHz: UInt32, previous: FrequencyModeStatus?)?
    
    @Published public private(set) var state: RadioState?
    @Published public private(set) var frequencyScanStatus: FrequencyModeStatus?
    @Published public private(set) var frequencyScanStatusUpdatedAt: Date?
    @Published public private(set) var frequencyRanges: DeviceFrequencyRanges?
    @Published public private(set) var fmRadioStatus: FMRadioStatus?
    @Published public private(set) var isPerformingMaintenance = false
    private var channels: [Int: [Int: Channel]] = [:] // regionID -> channelID -> Channel
    private var backgroundHydrationTask: Task<Void, Never>?
    private var channelHydrationTask: (id: UUID, regionID: Int, missingOnly: Bool, task: Task<Void, Error>)?
    private let channelHydrationLock = NSLock()
    private var regionSwitchInProgress = false
    private var accessingTemporaryMemoryGroup = false
    private var channelHydrationSuspended = false
    private var removeConnectionEventHandler: (() -> Void)?
    private var vfoRefreshTasks: [Int: Task<Void, Never>] = [:]
    private let channelHydrationAttempts = 2
    private let channelHydrationBatchSize = 5
    private let channelHydrationPacingNanoseconds: UInt64 = 35_000_000
    private let channelHydrationRetryBackoffNanoseconds: UInt64 = 120_000_000
    
    init(connection: CommandConnection) {
        self.connection = connection
    }
    
    /// Create a new BLE radio controller
    public static func newBLE(deviceUUID: UUID, radioManager: RadioManager) -> RadioController {
        let connection = CommandConnection.newBLE(
            deviceUUID: deviceUUID,
            radioManager: radioManager,
            enableStateRestoration: true
        )
        return RadioController(connection: connection)
    }
    
    /// Check if connected
    public var isConnected: Bool {
        return connection.isConnected && state != nil
    }
    
    /// Device info
    public var deviceInfo: DeviceInfo {
        return state?.deviceInfo ?? DeviceInfo.empty()
    }

    public var supportsFrequencyScanStatusNotifications: Bool {
        deviceInfo.firmwareVersion >= 143
    }

    private var supportsExtendedFrequencyModeParameters: Bool {
        deviceInfo.firmwareVersion >= 137
    }

    private func isValidChannelID(_ channelID: Int, deviceInfo: DeviceInfo) -> Bool {
        (0..<deviceInfo.channelCount).contains(channelID) || [251, 252, 253].contains(channelID)
    }

    private func clampedRegionID(_ regionID: Int, regionCount: Int? = nil) -> Int {
        let availableRegionCount = regionCount ?? state?.regionNames.count ?? state?.deviceInfo.regionCount ?? 0
        guard availableRegionCount > 0 else { return 0 }
        guard (0..<availableRegionCount).contains(regionID) else { return 0 }
        return regionID
    }

    private func sanitizedStatus(_ status: Status, fallback: Status) -> Status {
        var sanitized = status
        sanitized.currRegion = clampedRegionID(status.currRegion)
        return sanitized
    }

    private func publishHydratedState(status: Status? = nil, regionNames: [String]? = nil) async {
        await MainActor.run {
            guard var currentState = self.state else { return }

            if let status {
                currentState.status = self.sanitizedStatus(status, fallback: currentState.status)
            }
            if let regionNames {
                currentState.regionNames = regionNames
            }

            self.state = currentState
        }
    }

    private func readChannelForHydration(_ channelID: Int) async throws -> Channel {
        var lastError: Error?

        for attempt in 1...channelHydrationAttempts {
            do {
                return try await connection.getChannel(channelID)
            } catch {
                if error is CancellationError {
                    throw error
                }

                lastError = error
                guard attempt < channelHydrationAttempts else { break }

                print("RadioController: retrying channel \(channelID) read after failure \(attempt)/\(channelHydrationAttempts): \(error)")
                try await Task.sleep(nanoseconds: channelHydrationRetryBackoffNanoseconds * UInt64(attempt))
            }
        }

        throw lastError ?? ProtocolError.invalidReply
    }

    private func withChannelHydrationLock<T>(_ body: () throws -> T) rethrows -> T {
        channelHydrationLock.lock()
        defer { channelHydrationLock.unlock() }
        return try body()
    }

    private func cancelChannelHydration() {
        vfoRefreshTasks.values.forEach { $0.cancel() }
        vfoRefreshTasks.removeAll()
        let task = withChannelHydrationLock {
            let task = channelHydrationTask?.task
            channelHydrationTask = nil
            return task
        }
        task?.cancel()
    }

    private func setChannelHydrationSuspended(_ suspended: Bool) {
        withChannelHydrationLock {
            channelHydrationSuspended = suspended
        }
    }

    private func clearChannelHydrationTask(id: UUID) {
        withChannelHydrationLock {
            if channelHydrationTask?.id == id {
                channelHydrationTask = nil
            }
        }
    }

    private func beginRegionSwitch() async throws {
        let session = sessionID
        while true {
            try Task.checkCancellation()
            guard session == sessionID, isConnected else { throw BLEError.notConnected }

            let activeHydration = withChannelHydrationLock {
                if regionSwitchInProgress {
                    return (isSwitching: true, task: nil as Task<Void, Error>?)
                }

                regionSwitchInProgress = true
                return (isSwitching: false, task: channelHydrationTask?.task)
            }

            if activeHydration.isSwitching {
                try await Task.sleep(nanoseconds: 50_000_000)
                continue
            }

            if let task = activeHydration.task {
                _ = try? await task.value
            }
            // Callers install their defer only after acquisition succeeds.
            guard session == sessionID, isConnected, !Task.isCancelled else {
                endRegionSwitch()
                try Task.checkCancellation()
                throw BLEError.notConnected
            }
            return
        }
    }

    private func endRegionSwitch() {
        withChannelHydrationLock {
            regionSwitchInProgress = false
        }
    }

    private func restoreRegionAfterFailedSwitch(_ regionID: Int) async -> Bool {
        let session = sessionID
        guard isConnected else { return false }
        do {
            try await connection.setRegion(regionID)
        } catch {
            print("RadioController: restore region \(regionID) command failed, checking status: \(error)")
        }

        try? await Task.sleep(nanoseconds: 200_000_000)

        guard isConnected, session == sessionID,
              let restoredStatus = await pollStatusUntilRegionMatches(regionID),
              isConnected, session == sessionID, restoredStatus.currRegion == regionID else {
            return false
        }

        await publishHydratedState(status: restoredStatus)
        return true
    }

    private func switchHardwareRegionConfirming(_ regionID: Int, restoreRegionID: Int?, reloadBank: Bool = false) async throws -> Status {
        let session = sessionID
        guard isConnected else { throw BLEError.notConnected }
        var commandError: Error?

        do {
            try await connection.setRegion(regionID)
        } catch {
            commandError = error
        }

        try? await Task.sleep(nanoseconds: 200_000_000)

        // A disconnect during the settle delay can reconnect the same controller.
        // Never publish, restore or tear down that new session for an old switch.
        guard isConnected, session == sessionID else { throw BLEError.notConnected }
        let confirmation = await pollStatusUntilRegionMatches(regionID)
        guard isConnected, session == sessionID else { throw BLEError.notConnected }
        if let confirmedStatus = confirmation, confirmedStatus.currRegion == regionID {
            // A full switch must not count old slots as successful reads on a return visit.
            // Temporary switches for names and single-slot operations keep the cache.
            if reloadBank { channels[regionID] = [:] }
            await publishHydratedState(status: confirmedStatus)
            return confirmedStatus
        }

        if let restoreRegionID, await restoreRegionAfterFailedSwitch(restoreRegionID) {
            throw commandError ?? RadioError.regionSwitchFailed
        }

        guard isConnected, session == sessionID else { throw BLEError.notConnected }
        setChannelHydrationSuspended(true)
        await disconnect()
        throw commandError ?? RadioError.regionSwitchFailed
    }

    private func shouldAcceptRadioStatusEvent(_ status: Status, currentState: RadioState) -> Bool {
        if !status.isPowerOn && currentState.status.isPowerOn {
            return false
        }

        let regionCount = max(currentState.regionNames.count, currentState.deviceInfo.regionCount)
        if regionCount > 0 && !(0..<regionCount).contains(status.currRegion) {
            return false
        }

        if !isValidChannelID(status.currChID, deviceInfo: currentState.deviceInfo) {
            return false
        }

        return true
    }
    
    /// Channels for current region
    public var channelsForCurrentRegion: [Channel] {
        guard let state = state else { return [] }
        let regionDict = channels[clampedRegionID(state.status.currRegion)] ?? [:]
        return regionDict.values.sorted { $0.channelID < $1.channelID }
    }

    /// Get one channel by its radio slot ID from the current region.
    public func channel(channelID: Int) -> Channel? {
        guard let state = state else { return nil }
        return channels[clampedRegionID(state.status.currRegion)]?[channelID]
    }
    
    /// Get channels for a specific region
    public func channels(forRegion regionID: Int) -> [Channel] {
        let regionDict = channels[regionID] ?? [:]
        return regionDict.values.sorted { $0.channelID < $1.channelID }
    }
    
    /// Region Names
    public var regionNames: [String] {
        return state?.regionNames ?? []
    }
    
    /// Settings
    public var settings: Settings {
        return state?.settings ?? Settings.empty()
    }

    /// Refresh settings from the radio and update local state.
    @discardableResult
    public func refreshSettings() async throws -> Settings {
        let refreshedSettings = try await connection.getSettings()

        await MainActor.run {
            if var currentState = self.state {
                currentState.settings = refreshedSettings
                self.state = currentState
            }
        }

        return refreshedSettings
    }
    
    /// Status
    public var status: Status {
        return state?.status ?? Status.empty()
    }
    
    /// Beacon settings
    public var beaconSettings: BeaconSettings {
        return state?.beaconSettings ?? BeaconSettings.empty()
    }
    
    /// Connect to the radio
    private(set) var sessionID = UUID()

    public func connect() async throws {
        resetFrequencyModeSession()
        do {
            try await connection.connect()
            await MainActor.run { self.sessionID = UUID() }
            setChannelHydrationSuspended(false)
            try await hydrate()
        } catch {
            // Ensure a failed connect attempt doesn't leave the transport half-open.
            await disconnect()
            throw error
        }
    }
    
    /// Disconnect from the radio
    public func disconnect() async {
        resetFrequencyModeSession()
        backgroundHydrationTask?.cancel()
        backgroundHydrationTask = nil
        cancelChannelHydration()
        removeConnectionEventHandler?()
        removeConnectionEventHandler = nil
        await connection.disconnect()
        await MainActor.run {
            state = nil
            fmRadioStatus = nil
            frequencyRanges = nil
        }
        channels.removeAll()
    }

    public func handleTransportDidDisconnect() {
        resetFrequencyModeSession()
        backgroundHydrationTask?.cancel()
        backgroundHydrationTask = nil
        cancelChannelHydration()
        removeConnectionEventHandler?()
        removeConnectionEventHandler = nil

        Task { @MainActor in
            self.state = nil
            self.fmRadioStatus = nil
            self.frequencyRanges = nil
        }
        channels.removeAll()
    }
    
    /// Hydrate state from radio
    public func hydrate() async throws {
        let deviceInfo = try await connection.getDeviceInfo()
        let settings = try await connection.getSettings()
        let status = try await connection.getStatus()

        removeConnectionEventHandler?()
        removeConnectionEventHandler = connection.addEventHandler { [weak self] event in
            self?.handleEvent(event)
        }

        var eventTypes: [EventType] = [
            EventType.htStatusChanged,
            .htChChanged,
            .htSettingsChanged,
            .radioStatusChanged,
            .bssSettingsChanged
        ]
        if deviceInfo.firmwareVersion >= 143 {
            eventTypes.append(.frequencyScanStatusChanged)
        }
        for eventType in eventTypes {
            try? await connection.enableEvent(eventType)
        }

        let regionNames = Self.placeholderRegionNames(regionCount: deviceInfo.regionCount)

        let newState = RadioState(
            deviceInfo: deviceInfo,
            beaconSettings: BeaconSettings.empty(),
            status: status,
            settings: settings,
            regionNames: regionNames
        )
        await MainActor.run {
            self.state = newState
        }

        startBackgroundHydration(deviceInfo: deviceInfo, status: status)
    }

    /// Lightweight hydration for just channels and region names
    @discardableResult
    public func hydrateChannels(
        deviceInfo: DeviceInfo? = nil,
        status: Status? = nil,
        regionID: Int? = nil,
        refreshRegionNames: Bool = true,
        preserveLiveStatus: Bool? = nil,
        missingOnly: Bool = false
    ) async throws -> [String] {
        try await hydrateChannelRecords(
            deviceInfo: deviceInfo, status: status, regionID: regionID, preserveLiveStatus: preserveLiveStatus,
            missingOnly: missingOnly
        )
        var names = await MainActor.run { self.regionNames }
        if refreshRegionNames {
            names = try await refreshMemoryGroupNames(count: (deviceInfo ?? self.deviceInfo).regionCount)
        }
        return names
    }

    private func hydrateChannelRecords(
        deviceInfo: DeviceInfo?, status: Status?, regionID: Int?, preserveLiveStatus: Bool?, missingOnly: Bool
    ) async throws {
        while true {
            try Task.checkCancellation()

            let activeDeviceInfo = deviceInfo ?? self.deviceInfo
            var activeStatus = status ?? self.status
            let currentRegion = clampedRegionID(regionID ?? activeStatus.currRegion, regionCount: activeDeviceInfo.regionCount)
            activeStatus.currRegion = currentRegion
            let shouldPreserveLiveStatus = preserveLiveStatus ?? (status == nil && regionID == nil)

            let decision = withChannelHydrationLock {
                if channelHydrationSuspended {
                    return ChannelHydrationDecision.suspended
                }

                if regionSwitchInProgress && regionID == nil {
                    return ChannelHydrationDecision.waitForRegionSwitch
                }

                if let existingHydration = channelHydrationTask {
                    let canJoinExisting = existingHydration.regionID == currentRegion &&
                        (missingOnly || !existingHydration.missingOnly)
                    return ChannelHydrationDecision.waitForExisting(existingHydration.task, canJoin: canJoinExisting)
                }

                let taskID = UUID()
                let task = Task { [self] in
                    try await performChannelHydration(
                        deviceInfo: activeDeviceInfo,
                        status: activeStatus,
                        regionID: currentRegion,
                        preserveLiveStatus: shouldPreserveLiveStatus,
                        missingOnly: missingOnly
                    )
                }
                channelHydrationTask = (
                    id: taskID,
                    regionID: currentRegion,
                    missingOnly: missingOnly,
                    task: task
                )
                return ChannelHydrationDecision.started(taskID, task)
            }

            switch decision {
            case .suspended:
                throw RadioError.connectionFailed
            case .waitForRegionSwitch:
                try await Task.sleep(nanoseconds: 50_000_000)
                continue
            case .waitForExisting(let existingTask, let canJoinExisting):
                if canJoinExisting {
                    try await existingTask.value
                    try Task.checkCancellation()
                    return
                }

                _ = try? await existingTask.value
                continue
            case .started(let taskID, let task):
                do {
                    try await task.value
                    clearChannelHydrationTask(id: taskID)
                    try Task.checkCancellation()
                    return
                } catch {
                    clearChannelHydrationTask(id: taskID)
                    throw error
                }
            }
        }
    }

    private func performChannelHydration(
        deviceInfo activeDeviceInfo: DeviceInfo,
        status activeStatus: Status,
        regionID currentRegion: Int,
        preserveLiveStatus: Bool,
        missingOnly: Bool
    ) async throws {
        let publishStatus = preserveLiveStatus ? nil : activeStatus
        var regionDict = channels[currentRegion] ?? [:]
        let startedAt = Date()
        var loadedCount = 0
        var failedChannelIDs: [Int] = []
        var lastError: Error?
        
        // Load region memory slots
        let maxChannelsToLoad = min(30, activeDeviceInfo.channelCount)
        let selectedSlots = await MainActor.run {
            [activeStatus.currChID, self.state?.settings.channelA, self.state?.settings.channelB].compactMap { $0 }
        }
        var seen = Set<Int>()
        let slots = (selectedSlots + Array(0..<maxChannelsToLoad))
            .filter { (0..<maxChannelsToLoad).contains($0) && seen.insert($0).inserted }
            .filter { !missingOnly || regionDict[$0] == nil }
        let vfoSlots = [252, 251].filter { !missingOnly || regionDict[$0] == nil }
        guard !slots.isEmpty || !vfoSlots.isEmpty else { return }
        for (index, slot) in slots.enumerated() {
            try Task.checkCancellation()

            do {
                let channel = try await readChannelForHydration(slot)
                regionDict[channel.channelID] = channel
                channels[currentRegion] = regionDict
                loadedCount += 1

                if loadedCount == 1 || loadedCount % channelHydrationBatchSize == 0 || index == slots.count - 1 {
                    await publishHydratedState(status: publishStatus)
                }
            } catch {
                if error is CancellationError {
                    throw error
                }

                lastError = error
                failedChannelIDs.append(slot)
                print("RadioController: failed to hydrate channel \(slot): \(error)")
            }

            if index + 1 < slots.count {
                try await Task.sleep(nanoseconds: channelHydrationPacingNanoseconds)
            }
        }
        
        // Explicitly load VFO channels (ids 252, 251)
        for vfoID in vfoSlots {
            try Task.checkCancellation()

            do {
                // Supplemental VFO reads share the command queue with user actions.
                // Bound their delay on a bank switch, keeping normal retries on initial sync.
                let channel: Channel
                if withChannelHydrationLock({ regionSwitchInProgress }) {
                    channel = try await connection.getChannel(vfoID, timeout: 1.25)
                } else {
                    channel = try await readChannelForHydration(vfoID)
                }
                regionDict[channel.channelID] = channel
                loadedCount += 1
            } catch {
                if error is CancellationError {
                    throw error
                }

                lastError = error
                failedChannelIDs.append(vfoID)
                print("Could not load VFO channel \(vfoID): \(error)")
            }
        }
        
        guard loadedCount > 0 || maxChannelsToLoad == 0 else {
            throw lastError ?? ProtocolError.timeout
        }

        // Store and publish before region-name reads so the UI gets useful channel rows quickly.
        channels[currentRegion] = regionDict
        await publishHydratedState(status: publishStatus)
        
        let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000.0)
        let failureSummary = failedChannelIDs.isEmpty ? "none" : failedChannelIDs.map(String.init).joined(separator: ",")
        print("RadioController: hydrated \(loadedCount) channels for region \(currentRegion) in \(elapsedMs)ms; failed=\(failureSummary)")
    }

    private func refreshMemoryGroupNames(count: Int) async throws -> [String] {
        let original = await MainActor.run { self.regionNames }
        var names = original
        let limit = min(count, original.count)
        for index in 0..<limit {
            try Task.checkCancellation()
            if let name = try? await connection.getRegionName(index).trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty {
                names[index] = name
            }
            if index + 1 < limit {
                try await Task.sleep(nanoseconds: 80_000_000)
            }
        }
        try Task.checkCancellation()
        let refreshed = names
        return try await MainActor.run {
            try Task.checkCancellation()
            guard var state = self.state else { throw RadioError.stateNotInitialized }
            for index in 0..<min(limit, state.regionNames.count) where state.regionNames[index] == original[index] {
                state.regionNames[index] = refreshed[index]
            }
            self.state = state
            return state.regionNames
        }
    }

    private func startBackgroundHydration(deviceInfo: DeviceInfo, status: Status) {
        backgroundHydrationTask?.cancel()
        backgroundHydrationTask = Task { [weak self] in
            guard let self else { return }

            let startedAt = Date()

            do {
                do {
                    _ = try await self.hydrateChannels(
                        deviceInfo: deviceInfo,
                        refreshRegionNames: true,
                        preserveLiveStatus: true
                    )
                } catch {
                    guard !Task.isCancelled else { return }
                    print("RadioController: background channel hydration failed: \(error)")
                    if BLECaptureStore.isEnabled {
                        await BLECaptureStore.shared.recordNote(
                            category: "background_channel_hydration_failed",
                            message: "Radio background channel hydration failed",
                            fields: ["error": error.localizedDescription]
                        )
                    }
                }

                if Task.isCancelled { return }

                let beaconSettings = try await self.loadBeaconSettingsWithTimeout()
                if Task.isCancelled { return }

                await MainActor.run {
                    if var currentState = self.state {
                        currentState.beaconSettings = beaconSettings
                        self.state = currentState
                    }
                }

                for eventType in [
                    EventType.userAction,
                    .systemEvent,
                    .positionChanged,
                    .dataRxd,
                    .dataTxd,
                    .newInquiryData,
                    .restoreFactorySettings,
                    .ringingStopped
                ] {
                    if Task.isCancelled { return }
                    try? await self.connection.enableEvent(eventType)
                }

                do {
                    try await self.connection.syncTime()
                    print("RadioController: synced radio time")
                } catch {
                    print("RadioController: failed to sync radio time: \(error)")
                }

                let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000.0)
                print("RadioController: background hydration finished in \(elapsedMs)ms")
                if BLECaptureStore.isEnabled {
                    await BLECaptureStore.shared.recordNote(
                        category: "background_hydration_complete",
                        message: "Finished radio background hydration",
                        fields: ["elapsed_ms": String(elapsedMs)]
                    )
                }
            } catch {
                guard !Task.isCancelled else { return }
                print("RadioController: background hydration failed: \(error)")
                if BLECaptureStore.isEnabled {
                    await BLECaptureStore.shared.recordNote(
                        category: "background_hydration_failed",
                        message: "Radio background hydration failed",
                        fields: ["error": error.localizedDescription]
                    )
                }
            }
        }
    }

    private func loadBeaconSettingsWithTimeout(timeoutNanoseconds: UInt64 = 1_000_000_000) async throws -> BeaconSettings {
        let beaconTask = Task<BeaconSettings, Error> {
            try await connection.getBeaconSettings(firmwareVersion: self.deviceInfo.firmwareVersion)
        }

        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            beaconTask.cancel()
        }
        defer { timeoutTask.cancel() }

        return (try? await beaconTask.value) ?? BeaconSettings.empty()
    }

    private static func placeholderRegionNames(regionCount: Int) -> [String] {
        guard regionCount > 0 else { return [] }
        return (0..<regionCount).map { "Group \($0 + 1)" }
    }

    public func syncTime(_ date: Date = Date()) async throws {
        try await connection.syncTime(date)
    }

    private func pollStatusUntilRegionMatches(_ regionID: Int, timeoutNanoseconds: UInt64 = 2_000_000_000, pollEveryNanoseconds: UInt64 = 200_000_000) async -> Status? {
        let start = DispatchTime.now().uptimeNanoseconds
        let session = sessionID
        while isConnected, session == sessionID {
            let status = try? await connection.getStatus()
            guard isConnected, session == sessionID else { return nil }
            if status?.currRegion == regionID || DispatchTime.now().uptimeNanoseconds - start >= timeoutNanoseconds {
                return status
            }
            do {
                try await Task.sleep(nanoseconds: pollEveryNanoseconds)
            } catch {
                return status
            }
        }
        return nil
    }
    
    /// Handle incoming events
    private func refreshSelectedVFOs(previous: Settings, current: Settings) {
        guard !isPerformingMaintenance, let state else { return }
        let region = state.status.currRegion
        let selected = [(previous.channelA, current.channelA), (previous.channelB, current.channelB)]
        for (oldID, id) in selected where [251, 252].contains(id) {
            guard oldID != id || channels[region]?[id] == nil, vfoRefreshTasks[id] == nil else { continue }
            vfoRefreshTasks[id] = Task { [weak self] in
                guard let self else { return }
                defer { if !Task.isCancelled { self.vfoRefreshTasks[id] = nil } }
                do {
                    let channel = try await self.connection.getChannel(id)
                    guard !Task.isCancelled, self.isConnected, !self.isPerformingMaintenance,
                          self.state?.status.currRegion == region, channel.channelID == id else { return }
                    self.channels[region, default: [:]][id] = channel
                    self.objectWillChange.send()
                } catch {
                    if !Task.isCancelled { print("RadioController: unable to refresh VFO \(id): \(error)") }
                }
            }
        }
    }

    private func handleEvent(_ event: EventMessage) {
        Task { @MainActor in
            guard var currentState = self.state else { return }

            switch event {
            case .statusChanged(let status):
                guard !self.accessingTemporaryMemoryGroup else { return }
                currentState.status = sanitizedStatus(status, fallback: currentState.status)
                self.state = currentState
            case .radioStatusChanged(let status):
                self.fmRadioStatus = status
            case .channelChanged(let channel):
                guard !self.accessingTemporaryMemoryGroup,
                      self.isValidChannelID(channel.channelID, deviceInfo: currentState.deviceInfo) else { return }
                self.vfoRefreshTasks.removeValue(forKey: channel.channelID)?.cancel()
                // Update channel in the appropriate region
                let currentRegion = currentState.status.currRegion
                var regionDict = self.channels[currentRegion] ?? [:]
                regionDict[channel.channelID] = channel
                self.channels[currentRegion] = regionDict
                
                // We might need to trigger an update if the current channel changed
                // but since channels are separate from state struct (except for convenience),
                // we might want to consider putting channels IN state.
                // For now, simple state update to trigger UI:
                self.objectWillChange.send()
                
            case .settingsChanged(let settings):
                let previous = currentState.settings
                currentState.settings = settings
                self.state = currentState
                self.refreshSelectedVFOs(previous: previous, current: settings)
            case .beaconSettingsChanged(let settings):
                currentState.beaconSettings = settings
                self.state = currentState
            case .positionChanged:
                break
            case .tncDataFragmentReceived(let fragment):
                print("RadioController: dataRxd fragment=\(fragment.fragmentID) final=\(fragment.isFinalFragment) bytes=\(fragment.data.count)")
            case .tncDataFragmentTransmitted(let fragment):
                print("RadioController: dataTxd fragment=\(fragment.fragmentID) final=\(fragment.isFinalFragment) bytes=\(fragment.data.count)")
            case .frequencyModeStatus(let status):
                self.frequencyScanStatus = status
                self.frequencyScanStatusUpdatedAt = .now
            case .raw(let eventType, let data):
                #if DEBUG
                let hex = data.map { String(format: "%02hhx", $0) }.joined()
                print("RadioController: raw event \(eventType) body=\(hex)")
                #else
                break
                #endif
            }
        }
    }
    
    /// Direct writes share the editor's slot check, opaque-bit patch and verified readback.
    public func setChannel(_ channel: Channel) async throws {
        guard let state else { throw RadioError.stateNotInitialized }
        let region = state.status.currRegion
        let previous = channels[region]?[channel.channelID]
        _ = try await writeVerifiedChannel(channel, replacing: previous, inRegion: region)
    }

    /// Save an editor draft only while its original radio slot and group still match.
    func saveChannelEdit(_ draft: Channel, replacing original: Channel, inRegion region: Int) async throws -> Channel {
        try await writeVerifiedChannel(draft, replacing: original, inRegion: region)
    }

    private func writeVerifiedChannel(_ draft: Channel, replacing expected: Channel?, inRegion region: Int) async throws -> Channel {
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        try await beginRegionSwitch()
        defer { endRegionSwitch() }
        guard isConnected, !isPerformingMaintenance,
              (0..<deviceInfo.regionCount).contains(region), expected == nil || draft.channelID == expected?.channelID,
              isValidChannelID(draft.channelID, deviceInfo: deviceInfo) else { throw ChannelPlanError.radioChanged }

        let session = frequencyModeSession
        try await validateChannelForWrite(draft)
        let status = try await connection.getStatus()
        guard status.currRegion == region, session == frequencyModeSession else { throw ChannelPlanError.radioChanged }
        guard !status.isInTx else { throw RadioMaintenanceError.radioBusy }
        let raw = try await connection.readChannelPayload(draft.channelID)
        let original = try ProtocolDecoder.decodeChannel(raw)
        if let expected, expected != original { throw ChannelPlanError.slotChanged(draft.channelID) }
        var draft = draft
        guard (!original.fixedFreq || (draft.rxFreq == original.rxFreq && draft.txFreq == original.txFreq)),
              !original.fixedBandwidth || draft.bandwidth == original.bandwidth else {
            throw ChannelPlanError.invalid("The radio has locked this frequency or bandwidth.")
        }
        draft.preserveSlotFlags(from: original)
        let beforeWrite = try await connection.getStatus()
        guard beforeWrite.currRegion == region, frequencyModeSession == session else { throw ChannelPlanError.radioChanged }
        guard !beforeWrite.isInTx else { throw RadioMaintenanceError.radioBusy }
        try Task.checkCancellation()
        let patched = try ProtocolEncoder.patchChannelPayload(raw, from: original, to: draft)
        try await connection.writeChannelPayload(patched)
        let readback = try await connection.getChannel(draft.channelID)
        guard try await connection.getStatus().currRegion == region, frequencyModeSession == session else {
            throw ChannelPlanError.radioChanged
        }
        guard ProtocolEncoder.encodeChannel(readback) == ProtocolEncoder.encodeChannel(draft) else {
            throw RadioError.channelWriteUnconfirmed
        }
        channels[region, default: [:]][draft.channelID] = readback
        objectWillChange.send()
        return readback
    }

    /// Update specific fields of a channel
    public func setChannel(_ channelID: Int, name: String? = nil, txFreq: Double? = nil, rxFreq: Double? = nil) async throws {
        guard let currentState = state else {
            throw RadioError.stateNotInitialized
        }
        
        let currentRegion = currentState.status.currRegion
        let regionDict = self.channels[currentRegion] ?? [:]
        var channel: Channel
        if let existing = regionDict[channelID] {
            channel = existing
        } else if [251, 252, 253].contains(channelID) {
            // A timed-out supplemental VFO read must not turn a tuning edit into a blank record.
            let session = sessionID
            channel = try await connection.getChannel(channelID)
            guard session == sessionID, status.currRegion == currentRegion else { throw ChannelPlanError.radioChanged }
        } else {
            throw RadioError.invalidChannelID
        }
        
        let original = channel
        // Update channel properties if provided
        if let name = name {
            channel.name = name
        }
        if let txFreq = txFreq {
            channel.txFreq = txFreq
        }
        if let rxFreq = rxFreq {
            channel.rxFreq = rxFreq
        }
        
        _ = try await writeVerifiedChannel(channel, replacing: original, inRegion: currentRegion)
    }
    
    /// Get battery voltage
    public func batteryVoltage() async throws -> Double {
        return try await connection.getBatteryVoltage()
    }
    
    /// Get battery level
    public func batteryLevel() async throws -> Int {
        return try await connection.getBatteryLevel()
    }
    
    /// Get battery level as percentage (0-100)
    public func batteryLevelAsPercentage() async throws -> Int {
        return try await connection.getBatteryLevelAsPercentage()
    }

    /// Get RC (hand microphone / speaker-mic) battery level
    public func rcBatteryLevel() async throws -> Int {
        return try await connection.getRCBatteryLevel()
    }
    
    /// Get position
    public func position() async throws -> Position {
        return try await connection.getPosition()
    }

    @MainActor
    func readStartupText() async throws -> StartupText {
        guard isConnected, !isPerformingMaintenance else { throw BLEError.notConnected }
        return try await connection.readStartupText()
    }

    @MainActor
    func saveStartupText(_ text: String, color: UInt32? = nil, replacing previous: StartupText) async throws -> StartupText {
        try await StartupText.save(text, color: color, replacing: previous, read: readStartupText) { body in
            guard self.isConnected, !self.isPerformingMaintenance else { throw BLEError.notConnected }
            try await self.connection.writeStartupText(body)
        }
    }

    /// Get beacon settings
    public func getBeaconSettings() async throws -> BeaconSettings {
        return try await connection.getBeaconSettings(firmwareVersion: self.deviceInfo.firmwareVersion)
    }

    /// Set beacon settings
    @discardableResult
    public func setBeaconSettings(_ settings: BeaconSettings) async throws -> BeaconSettings {
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        guard state != nil else {
            throw RadioError.stateNotInitialized
        }
        
        let session = sessionID
        let baseline = try settings.rawProtocolPayload.map { try ProtocolDecoder.decodeBeaconSettings($0) }
        return try await beaconWritePermit.withPermit {
            try Task.checkCancellation()
            guard self.isConnected, self.sessionID == session else { throw BLEError.notConnected }
            let current = try await self.getBeaconSettings()
            let expected = try settings.mergingChanges(from: baseline ?? current, into: current)
            try Task.checkCancellation()
            guard self.isConnected, self.sessionID == session else { throw BLEError.notConnected }
            guard !self.isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
            try await self.connection.setBeaconSettings(expected)
            guard self.isConnected, self.sessionID == session else { throw BLEError.notConnected }
            let confirmed = try await self.getBeaconSettings()
            guard self.isConnected, self.sessionID == session else { throw BLEError.notConnected }
            self.state?.beaconSettings = confirmed
            try expected.confirmReadback(confirmed)
            return confirmed
        }
    }

    public func getAPRSPath() async throws -> String {
        try await connection.getAPRSPath()
    }

    public func setAPRSPath(_ path: String) async throws {
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        try await connection.setAPRSPath(path)
    }
    
    /// Apply only the changes made to a settings draft.
    public func setSettings(_ newSettings: Settings, basedOn baseline: Settings? = nil) async throws {
        guard let original = baseline ?? state?.settings else { throw RadioError.stateNotInitialized }
        try await updateSettings { latest in newSettings.applyEdits(from: original, to: &latest) }
    }

    func updateSettings(_ update: @escaping (inout Settings) -> Void) async throws {
        let session = frequencyModeSession
        try await settingsWritePermit.withPermit {
            try Task.checkCancellation()
            guard session == frequencyModeSession, isConnected, let state else { throw BLEError.notConnected }
            guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
            let apply: (inout Settings) -> Void = { settings in
                let storedNoiseReduction = settings.noiseSuppressionEnabled
                update(&settings)
                if state.deviceInfo.supportsNoiseReduction == false {
                    settings.noiseSuppressionEnabled = storedNoiseReduction
                }
            }
            let raw = try await connection.readSettingsPayload()
            let patched = try ProtocolEncoder.patchSettingsPayload(raw, update: apply)
            try Task.checkCancellation()
            guard session == frequencyModeSession, isConnected else { throw BLEError.notConnected }
            if patched != raw { try await connection.writeSettingsPayload(patched) }
            let readback = patched == raw ? raw : try await connection.readSettingsPayload()
            guard session == frequencyModeSession, isConnected else { throw BLEError.notConnected }
            let confirmed = try ProtocolDecoder.decodeSettings(readback)
            await MainActor.run {
                guard var latest = self.state, session == self.frequencyModeSession else { return }
                let previous = latest.settings
                latest.settings = confirmed
                self.state = latest
                self.refreshSelectedVFOs(previous: previous, current: confirmed)
            }
            guard try ProtocolEncoder.settingsWriteMatches(original: raw, written: patched, readback: confirmed) else {
                throw ProtocolError.decodeError("The radio did not confirm the settings change.")
            }
        }
    }

    // MARK: - Power & Scan Commands

    @discardableResult
    public func setAudioRelayEnabled(_ enabled: Bool) async throws -> Settings {
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        guard isConnected else { throw BLEError.notConnected }
        let original = try await connection.readSettingsPayload()
        let updated = try RadioMaintenanceCodec.settingAudioRelay(enabled, in: original)
        if updated != original { try await connection.writeSettingsPayload(updated) }
        let confirmed = try await refreshSettings()
        guard confirmed.autoRelayEn == enabled else {
            throw ProtocolError.decodeError("The radio did not confirm the Audio Relay change")
        }
        return confirmed
    }

    public func setHTOnOff(_ isOn: Bool) async throws {
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        try await connection.setHTOnOff(isOn)
    }

    public func setRadioMode(_ mode: Int) async throws {
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        try await connection.setRadioMode(mode)
    }

    public func setDigitalSignalEnabled(_ isEnabled: Bool) async throws {
        try await connection.setDigitalSignalEnabled(isEnabled)
    }

    @discardableResult
    public func setMemoryScanning(_ requested: Bool?) async throws -> Bool {
        try await memoryScanPermit.withPermit {
            let session = frequencyModeSession
            let current = try await connection.getStatus()
            guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
            guard !current.isInTx else { throw RadioMaintenanceError.radioBusy }
            let desired = requested ?? !current.isScan
            guard desired != current.isScan else {
                await publishHydratedState(status: current)
                return desired
            }
            if deviceInfo.firmwareVersion >= 147 {
                let prior = desired ? try await connection.getSettings().doubleChannel : nil
                try Task.checkCancellation()
                guard isConnected, session == frequencyModeSession else { throw BLEError.notConnected }
                try await connection.executePFAction(12)
                if let prior { dualWatchBeforeScan = prior }
            } else {
                try await updateSettings { $0.scan = desired }
            }
            for attempt in 0..<8 {
                try Task.checkCancellation()
                guard isConnected, session == frequencyModeSession else { throw BLEError.notConnected }
                let status = try await connection.getStatus()
                await publishHydratedState(status: status)
                if status.isScan == desired {
                    if !desired, let prior = dualWatchBeforeScan {
                        try await updateSettings { latest in
                            if latest.doubleChannel == 0 { latest.doubleChannel = prior }
                        }
                        dualWatchBeforeScan = nil
                    } else {
                        _ = try await refreshSettings()
                    }
                    return desired
                }
                if attempt < 7 { try await Task.sleep(for: .milliseconds(150)) }
            }
            throw ProtocolError.decodeError("The radio did not confirm the scan state.")
        }
    }

    // MARK: - Frequency mode

    private func resetFrequencyModeSession() {
        frequencyModeSession = UUID()
        ownedSatelliteMode = nil
        dualWatchBeforeScan = nil
    }

    private static func frequencyModeHertz(_ mhz: Double) throws -> UInt32 {
        // Validate the integer sent to the 30-bit field, including rounding at its upper bound.
        let hz = (mhz * 1_000_000).rounded()
        guard mhz >= 0, hz < Double(1 << 30) else {
            throw ProtocolError.decodeError("Frequency cannot be represented in 30 bits")
        }
        return UInt32(hz)
    }

    public func setFreqModeParameters(
        rxMHz: Double,
        txMHz: Double,
        rxSubAudio: SubAudio? = nil,
        txSubAudio: SubAudio? = nil,
        satelliteOwner: UUID? = nil
    ) async throws {
        let rxHzX = try Self.frequencyModeHertz(rxMHz)
        let txHzX = try Self.frequencyModeHertz(txMHz)
        let session = frequencyModeSession
        await frequencyModePermit.wait()
        defer { frequencyModePermit.signal() }
        try Task.checkCancellation()
        guard session == frequencyModeSession, isConnected else { throw BLEError.notConnected }
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        guard !status.isInTx else { throw RadioMaintenanceError.radioBusy }

        var previous: FrequencyModeStatus?
        if let satelliteOwner {
            if let ownedSatelliteMode, ownedSatelliteMode.id == satelliteOwner {
                previous = ownedSatelliteMode.previous
            } else {
                let current = try? await connection.getFreqModeStatus()
                try Task.checkCancellation()
                guard session == frequencyModeSession, isConnected else { throw BLEError.notConnected }
                guard !isPerformingMaintenance, !status.isInTx else { throw RadioMaintenanceError.radioBusy }
                if let current, current.mode == .off, current.rxMHz > 0, current.txMHz > 0 {
                    previous = current
                } else {
                    previous = ownedSatelliteMode?.previous
                }
            }
        }
        try await connection.setFreqModeParameters(
            rxFreqHzX: rxHzX,
            txFreqHzX: txHzX,
            rxSubAudio: rxSubAudio,
            txSubAudio: txSubAudio,
            mode: .satellite,
            extendedParameter: 0x61A8,
            includeExtendedParameters: supportsExtendedFrequencyModeParameters
        )
        if session == frequencyModeSession {
            ownedSatelliteMode = satelliteOwner.map { ($0, rxHzX, txHzX, previous) }
        }
        if !supportsFrequencyScanStatusNotifications { _ = try await connection.getFreqModeStatus() }
    }

    enum SatelliteModeExit: Equatable {
        case finished
        case transmitting
    }

    /// Leave native satellite mode only if the previous command still matches this tracking session.
    @discardableResult
    func leaveOwnedSatelliteMode(owner: UUID) async throws -> SatelliteModeExit {
        let session = frequencyModeSession
        await frequencyModePermit.wait()
        defer { frequencyModePermit.signal() }
        try Task.checkCancellation()
        guard session == frequencyModeSession, isConnected, !isPerformingMaintenance,
              let owned = ownedSatelliteMode, owned.id == owner else { return .finished }
        guard !(try await connection.getStatus()).isInTx else { return .transmitting }
        let mode = try await connection.getFreqModeStatus()
        guard session == frequencyModeSession, isConnected, !isPerformingMaintenance else { return .finished }
        guard mode.mode == .satellite, Int((mode.rxMHz * 1_000_000).rounded()) == Int(owned.rxHz),
              Int((mode.txMHz * 1_000_000).rounded()) == Int(owned.txHz) else {
            ownedSatelliteMode = nil
            return .finished
        }
        guard !status.isInTx else { return .transmitting }
        try Task.checkCancellation()
        let previous = owned.previous
        try await connection.setFreqModeParameters(
            rxFreqHzX: previous.map { UInt32(($0.rxMHz * 1_000_000).rounded()) } ?? owned.rxHz,
            txFreqHzX: previous.map { UInt32(($0.txMHz * 1_000_000).rounded()) } ?? owned.txHz,
            rxSubAudio: previous == nil ? mode.rxSubAudio : previous?.rxSubAudio,
            txSubAudio: previous == nil ? mode.txSubAudio : previous?.txSubAudio,
            mode: .off, step: previous?.step ?? mode.step,
            includeExtendedParameters: supportsExtendedFrequencyModeParameters,
            readAcknowledgment: deviceInfo.firmwareVersion >= 147
        )
        if session == frequencyModeSession { ownedSatelliteMode = nil }
        return .finished
    }

    public func setFrequencyScan(
        frequencyMHz: Double,
        mode: FrequencyMode,
        step: FrequencyScanStep,
        rxSubAudio: SubAudio?,
        txSubAudio: SubAudio?
    ) async throws {
        let frequencyHz = try Self.frequencyModeHertz(frequencyMHz)
        let session = frequencyModeSession
        await frequencyModePermit.wait()
        defer { frequencyModePermit.signal() }
        try Task.checkCancellation()
        guard session == frequencyModeSession, isConnected else { throw BLEError.notConnected }
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        do {
            try await connection.setFreqModeParameters(
                rxFreqHzX: frequencyHz,
                txFreqHzX: frequencyHz,
                rxSubAudio: rxSubAudio,
                txSubAudio: txSubAudio,
                mode: mode,
                step: step,
                includeExtendedParameters: supportsExtendedFrequencyModeParameters,
                readAcknowledgment: deviceInfo.firmwareVersion >= 147
            )
        } catch ProtocolError.timeout {
            // The monitor reads back the actual mode if the short acknowledgment is lost.
        }
        // An explicit rejection leaves the previous pass active and still eligible for restoration.
        if session == frequencyModeSession { ownedSatelliteMode = nil }
    }

    public func getFrequencyScanStatus() async throws -> FrequencyModeStatus {
        try await connection.getFreqModeStatus()
    }

    public func getFrequencyRanges() async throws -> DeviceFrequencyRanges {
        let ranges = try await connection.getFrequencyRanges()
        guard deviceInfo.frequencyRangeCount == 0 || !ranges.ranges.isEmpty else {
            throw ProtocolError.decodeError("The radio returned no supported frequency bands")
        }
        await MainActor.run {
            self.frequencyRanges = ranges
        }
        return ranges
    }

    public func setSatModeInfo(
        name: String,
        rangeKm: Double,
        dopplerShiftHz: Int,
        azimuthDeg: Double,
        elevationDeg: Double,
        altitudeKm: Double
    ) async throws {
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        try await connection.setSatModeInfo(
            name: name,
            rangeKm: rangeKm,
            dopplerShiftHz: dopplerShiftHz,
            azimuthDeg: azimuthDeg,
            elevationDeg: elevationDeg,
            altitudeKm: altitudeKm
        )
    }
    
    /// Send TNC data
    public func sendTncData(_ data: Data) async throws {
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        if data.count > 330 {
            throw RadioError.dataTooLong
        }

        for fragment in TncDataFragment.fragments(for: data) {
            try await connection.sendTncDataFragment(fragment)
        }
    }
    
    /// Set region name
    public func setRegionName(_ regionID: Int, name: String) async throws {
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        guard let deviceInfo = state?.deviceInfo else { throw RadioError.stateNotInitialized }
        let groups = 0..<deviceInfo.regionCount
        guard groups.contains(regionID) else { throw RadioError.invalidChannelID }

        try await beginRegionSwitch()
        defer { endRegionSwitch() }

        let priorRegion = try await connection.getStatus().currRegion
        guard groups.contains(priorRegion) else { throw RadioError.regionSwitchFailed }
        let switching = priorRegion != regionID
        if switching {
            _ = try await switchHardwareRegionConfirming(regionID, restoreRegionID: priorRegion)
        }

        let expected = ProtocolEncoder.channelNameForWire(name)
        let confirmed: String
        do {
            do {
                try await connection.setCurrentRegionName(expected)
            } catch ProtocolError.commandFailed(let status, _) where status == .notSupported || status == .invalidParameter {
                try await connection.setRegionName(regionID, name: expected)
            }
            confirmed = try await connection.getRegionName(regionID)
            guard confirmed == expected else { throw RadioError.regionNameUnconfirmed }
        } catch {
            if switching {
                _ = try await switchHardwareRegionConfirming(priorRegion, restoreRegionID: nil)
            }
            throw error
        }

        if switching {
            _ = try await switchHardwareRegionConfirming(priorRegion, restoreRegionID: nil)
        }
        await MainActor.run {
            guard var latestState = self.state, latestState.regionNames.indices.contains(regionID) else { return }
            latestState.regionNames[regionID] = confirmed
            self.state = latestState
        }
    }

    /// Set current region
    public func setRegion(_ regionID: Int) async throws {
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        guard let currentState = state else {
            throw RadioError.stateNotInitialized
        }
        
        guard (0..<currentState.deviceInfo.regionCount).contains(regionID) else {
            throw RadioError.invalidChannelID
        }
        
        try await beginRegionSwitch()
        defer { endRegionSwitch() }
        try Task.checkCancellation()

        let restoreRegionID = await MainActor.run {
            self.state?.status.currRegion ?? currentState.status.currRegion
        }

        let updatedStatus = try await switchHardwareRegionConfirming(
            regionID,
            restoreRegionID: restoreRegionID,
            reloadBank: true
        )

        // Hydrate channels explicitly for the target region, independent of any delayed status event.
        _ = try await hydrateChannels(
            deviceInfo: currentState.deviceInfo,
            status: updatedStatus,
            regionID: regionID,
            refreshRegionNames: false,
            preserveLiveStatus: true
        )
    }
    
    /// Assign channel to region
    public func assignChannelToRegion(regionID: Int, channelID: Int) async throws {
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        guard let currentState = state else {
            throw RadioError.stateNotInitialized
        }
        
        guard regionID < currentState.deviceInfo.regionCount else {
            throw RadioError.invalidChannelID
        }
        
        try await connection.setRegionChannel(regionID: regionID, channelID: channelID)
    }

    /// Read a single memory slot without leaving the radio in another group.
    public func memoryChannel(inRegion regionID: Int, slot: Int) async throws -> Channel {
        try await withScanHitMemoryGroup(regionID, slot: slot) {
            try await connection.getChannel(slot)
        }
    }

    private func withScanHitMemoryGroup<T>(
        _ regionID: Int, slot: Int, _ operation: () async throws -> T
    ) async throws -> T {
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        try await beginRegionSwitch()
        defer { endRegionSwitch() }
        try Task.checkCancellation()
        guard isConnected else { throw BLEError.notConnected }
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        guard (0..<deviceInfo.regionCount).contains(regionID),
              (0..<min(30, deviceInfo.channelCount)).contains(slot) else { throw RadioError.invalidChannelID }
        isPerformingMaintenance = true
        defer {
            accessingTemporaryMemoryGroup = false
            isPerformingMaintenance = false
        }

        let session = frequencyModeSession
        let initial = try await connection.getStatus()
        guard !initial.isInTx else { throw RadioMaintenanceError.radioBusy }
        let priorRegion = initial.currRegion
        guard (0..<deviceInfo.regionCount).contains(priorRegion) else { throw ChannelPlanError.radioChanged }
        let switched = priorRegion != regionID
        accessingTemporaryMemoryGroup = switched

        let result: Result<T, Error>
        do {
            if switched {
                try await connection.setRegion(regionID)
                guard await pollStatusUntilRegionMatches(regionID)?.currRegion == regionID else {
                    throw RadioError.regionSwitchFailed
                }
            }
            try Task.checkCancellation()
            let value = try await operation()
            guard try await connection.getStatus().currRegion == regionID else { throw ChannelPlanError.radioChanged }
            result = .success(value)
        } catch {
            result = .failure(error)
        }

        guard session == frequencyModeSession, isConnected else { throw BLEError.notConnected }
        if switched {
            if let current = try? await connection.getStatus(), current.currRegion != regionID {
                await publishHydratedState(status: current)
                guard current.currRegion == priorRegion else { throw ChannelPlanError.radioChanged }
            } else if !(await restoreRegionAfterFailedSwitch(priorRegion)) {
                guard session == frequencyModeSession, isConnected else { throw BLEError.notConnected }
                setChannelHydrationSuspended(true)
                await disconnect()
                throw RadioError.regionSwitchFailed
            }
        }
        return try result.get()
    }

    /// Applies the exact slots approved in a channel plan after checking the live radio.
    func writeReviewedChannels(_ writes: [ReviewedChannelWrite], inRegion region: Int) async throws {
        guard isConnected, !writes.isEmpty else { throw ChannelPlanError.radioChanged }
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        try await beginRegionSwitch()
        defer { endRegionSwitch() }
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        isPerformingMaintenance = true
        defer { isPerformingMaintenance = false }

        let session = sessionID
        guard (0..<deviceInfo.regionCount).contains(region),
              try await connection.getStatus().currRegion == region else {
            throw ChannelPlanError.radioChanged
        }
        for write in writes {
            try Task.checkCancellation()
            guard session == sessionID, isConnected else { throw ChannelPlanError.radioChanged }
            guard (0..<min(30, deviceInfo.channelCount)).contains(write.id),
                  write.channel.channelID == write.id else { throw RadioError.invalidChannelID }
            try await validateChannelForWrite(write.channel)
        }
        var payloads: [Int: Data] = [:]
        for write in writes {
            try Task.checkCancellation()
            guard session == sessionID, isConnected else { throw ChannelPlanError.radioChanged }
            let raw = try await connection.readChannelPayload(write.id)
            guard try ProtocolDecoder.decodeChannel(raw) == write.previous else {
                throw ChannelPlanError.slotChanged(write.id)
            }
            var draft = write.channel
            draft.preserveSlotFlags(from: write.previous)
            payloads[write.id] = try ProtocolEncoder.patchChannelPayload(raw, from: write.previous, to: draft)
        }

        var confirmed = 0
        for write in writes {
            do {
                try Task.checkCancellation()
                guard session == sessionID, isConnected else { throw ChannelPlanError.radioChanged }
                let status = try await connection.getStatus()
                try Task.checkCancellation()
                guard session == sessionID, isConnected, status.currRegion == region else { throw ChannelPlanError.radioChanged }
                guard !status.isInTx else { throw RadioMaintenanceError.radioBusy }
                guard let payload = payloads[write.id] else { throw ProtocolError.invalidReply }
                try await connection.writeChannelPayload(payload, region: region)
                // Verify an already-issued write even if cancellation arrives in flight.
                guard session == sessionID, isConnected else { throw ChannelPlanError.radioChanged }
                let readback = try await connection.getChannel(write.id)
                guard try await connection.getStatus().currRegion == region, session == sessionID, isConnected,
                      ProtocolEncoder.encodeChannel(readback) == ProtocolEncoder.encodeChannel(try ProtocolDecoder.decodeChannel(payload)) else {
                    throw RadioError.channelWriteUnconfirmed
                }
                channels[region, default: [:]][write.id] = readback
                confirmed += 1
            } catch {
                throw ChannelPlanError.writeFailed(confirmed: confirmed, slot: write.id, detail: error.localizedDescription)
            }
        }
        objectWillChange.send()
    }

    /// Save a reviewed receive-only channel and publish it after radio readback.
    public func saveScanHit(
        frequencyMHz: Double,
        rxSubAudio: SubAudio?,
        inRegion regionID: Int,
        replacing previous: Channel
    ) async throws {
        let slot = previous.channelID
        var channel = Channel.empty(channelID: slot)
        channel.preserveSlotFlags(from: previous)
        channel.rxFreq = frequencyMHz
        channel.txFreq = frequencyMHz
        channel.rxSubAudio = rxSubAudio
        channel.txDisable = true
        channel.scan = true
        channel.name = String(format: "SCAN %.1f", frequencyMHz)

        let confirmed = try await withScanHitMemoryGroup(regionID, slot: slot) {
            try await validateChannelForWrite(channel)
            guard !previous.fixedFreq, !previous.fixedBandwidth, !previous.fixedTxPower else {
                throw ChannelPlanError.invalid("This channel is locked on the radio. Choose another slot.")
            }
            guard try await connection.getChannel(slot) == previous else {
                throw ChannelPlanError.slotChanged(slot)
            }
            let status = try await connection.getStatus()
            guard status.currRegion == regionID else { throw ChannelPlanError.radioChanged }
            guard !status.isInTx else { throw RadioMaintenanceError.radioBusy }
            try Task.checkCancellation()
            try await connection.setRegionChannel(regionID: regionID, slot: slot, channel: channel)
            let readback = try await connection.getChannel(slot)
            guard ProtocolEncoder.encodeChannel(readback) == ProtocolEncoder.encodeChannel(channel) else {
                throw RadioError.scanHitUnconfirmed
            }
            return readback
        }
        channels[regionID, default: [:]][slot] = confirmed
        objectWillChange.send()
    }

    /// Add event handler
    @discardableResult
    public func addEventHandler(_ handler: @escaping EventHandler) -> () -> Void {
        return connection.addEventHandler(handler)
    }
    
    /// Get PF configuration
    public func getPF() async throws -> PFConfig {
        return try await connection.getPF()
    }
    
    /// Set PF configuration
    public func setPF(_ config: PFConfig) async throws {
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        try await connection.setPF(config)
    }

    public func getPFActionsRaw() async throws -> Data {
        try await connection.getPFActionsRaw()
    }

    @MainActor
    public func refreshFMRadioStatus() async throws {
        let session = sessionID
        guard isConnected else { throw BLEError.notConnected }
        guard deviceInfo.supportsRadio else { throw ProtocolError.commandFailed(.notSupported, "This radio has no FM broadcast receiver") }
        let status = try await connection.getFMRadioStatus()
        guard isConnected, session == sessionID else { throw BLEError.notConnected }
        if fmRadioStatus != status { fmRadioStatus = status }
    }

    // The ACK can precede both the start and the end of a seek. Only poll status,
    // never repeat the write, and do not carry an operation across connections.
    @MainActor
    private func performFMCommand(timeout: Duration, send: () async throws -> Void,
                                  confirmed: (FMRadioStatus) -> Bool) async throws {
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        guard isConnected else { throw BLEError.notConnected }
        let session = sessionID
        try Task.checkCancellation()
        try await send()
        let deadline = ContinuousClock.now + timeout
        repeat {
            try Task.checkCancellation()
            guard session == sessionID, isConnected else { throw BLEError.notConnected }
            guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
            try await refreshFMRadioStatus()
            if let status = fmRadioStatus, confirmed(status) { return }
            try await Task.sleep(for: .milliseconds(300))
        } while ContinuousClock.now < deadline
        throw RadioMaintenanceError.fmUnconfirmed
    }

    @MainActor
    public func setFMRadioEnabled(_ enabled: Bool) async throws {
        try await performFMCommand(timeout: .seconds(3)) {
            try await connection.setRadioMode(enabled ? 2 : 0)
        } confirmed: { $0.isOn == enabled }
    }

    public var fmBand: ClosedRange<Double> {
        deviceInfo.firmwareVersion == 147 ? 87...108 : 64...108
    }

    public func acceptsFMFrequency(_ value: Double) -> Bool {
        guard value.isFinite, fmBand.contains(value) else { return false }
        // v147 converts to a 100 kHz tuner channel relative to 87 MHz.
        return deviceInfo.firmwareVersion != 147 || (value * 10).rounded() / 10 == value
    }

    @MainActor
    public func tuneFMRadio(_ frequencyMHz: Double) async throws {
        guard acceptsFMFrequency(frequencyMHz) else {
            throw deviceInfo.firmwareVersion == 147 ? RadioMaintenanceError.invalidV147Station : .unsupportedFrequency
        }
        try await performFMCommand(timeout: .seconds(3)) {
            try await connection.tuneFMRadio(frequencyMHz)
        } confirmed: {
            $0.isOn && !$0.isSeeking && ($0.frequencyMHz * 100).rounded() == (frequencyMHz * 100).rounded()
        }
    }

    @MainActor
    public func seekFMRadio(up: Bool) async throws {
        let previous = fmRadioStatus?.frequencyMHz
        var sawSeek = false
        var candidate: Double?
        try await performFMCommand(timeout: .seconds(15)) {
            try await connection.seekFMRadio(up: up, expectsReply: deviceInfo.firmwareVersion != 147)
        } confirmed: { status in
            if status.isSeeking { sawSeek = true }
            guard status.isOn, !status.isSeeking, acceptsFMFrequency(status.frequencyMHz),
                  sawSeek || (previous != nil && previous != status.frequencyMHz) else {
                candidate = nil
                return false
            }
            defer { candidate = status.frequencyMHz }
            return candidate == status.frequencyMHz
        }
    }

    public func trustedBluetoothDevices() async throws -> [TrustedBluetoothDevice] {
        try await connection.getTrustedDevices()
    }

    public func forgetBluetoothDevice(_ device: TrustedBluetoothDevice) async throws {
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        try await connection.deleteTrustedDevice(device.address)
    }

    public func validateChannelForWrite(_ channel: Channel) async throws {
        let numericIssues = ChannelFrequencyValidator.issues(for: channel, ranges: nil)
        if !numericIssues.isEmpty { throw ProtocolError.decodeError(numericIssues.joined(separator: " ")) }
        if channel.rxFreq == 0 && channel.txFreq == 0 { return }
        var ranges = frequencyRanges
        if ranges == nil && deviceInfo.frequencyRangeCount > 0 {
            ranges = try await getFrequencyRanges()
        }
        let issues = ChannelFrequencyValidator.issues(for: channel, ranges: ranges)
        if !issues.isEmpty { throw ProtocolError.decodeError(issues.joined(separator: " ")) }
    }

    // MARK: - Volume Control

    /// Get the current volume level (0-100)
    public func volume() async throws -> Int {
        return try await connection.getVolume()
    }

    /// Set the volume level (0-100)
    @discardableResult
    public func setVolume(_ level: Int) async throws -> Int {
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        return try await connection.setVolume(level)
    }
}

@MainActor
extension RadioController: RadioBackupTransport {
    public func beginBackupOperation() async throws {
        guard isConnected else { throw BLEError.notConnected }
        guard !isPerformingMaintenance else { throw RadioMaintenanceError.operationInProgress }
        isPerformingMaintenance = true
        var acquiredRegion = false
        do {
            try await beginRegionSwitch()
            acquiredRegion = true
            let latestStatus = try await connection.getStatus()
            let latestSettings = try await connection.getSettings()
            guard !latestStatus.isInTx, !latestStatus.isScan, !latestSettings.scan,
                  frequencyScanStatus?.isSeeking != true else { throw RadioMaintenanceError.radioBusy }
            guard (0..<deviceInfo.regionCount).contains(latestStatus.currRegion) else { throw ProtocolError.invalidReply }
            backgroundHydrationTask?.cancel()
            setChannelHydrationSuspended(true)
        } catch {
            isPerformingMaintenance = false
            if acquiredRegion { endRegionSwitch() }
            throw error
        }
    }

    public func endBackupOperation() {
        channels.removeAll()
        setChannelHydrationSuspended(false)
        endRegionSwitch()
        isPerformingMaintenance = false
        if connection.isConnected { Task { try? await self.hydrate() } }
    }

    public func backupRegion() async throws -> Int {
        try await connection.getStatus().currRegion
    }

    public func selectBackupRegion(_ index: Int) async throws {
        if try await backupRegion() == index { return }
        try await connection.setRegion(index)
        guard await pollStatusUntilRegionMatches(index)?.currRegion == index else { throw RadioBackupError.regionRestoreFailed }
    }

    public func readBackupChannel(_ slot: Int) async throws -> Channel {
        let channel = try await readChannelForHydration(slot)
        try await Task.sleep(nanoseconds: channelHydrationPacingNanoseconds)
        return channel
    }

    public func writeBackupChannel(_ channel: Channel, region: Int?) async throws {
        if let region {
            try await connection.setRegionChannel(regionID: region, slot: channel.channelID, channel: channel)
        } else {
            try await connection.setChannel(channel)
        }
    }

    public func readBackupRegionName(_ index: Int) async throws -> String { try await connection.getRegionName(index) }
    public func writeBackupRegionName(_ name: String, index: Int) async throws { try await connection.setRegionName(index, name: name) }
    public func readBackupSettings() async throws -> Data { try await connection.readSettingsPayload() }
    public func readBackupStartupText() async throws -> Data? {
        guard StartupText.supports(firmwareVersion: deviceInfo.firmwareVersion) else { return nil }
        do { return try await connection.readStartupTextRecord() }
        catch ProtocolError.commandFailed(.notSupported, _) { return nil }
    }

    public func writeBackupStartupText(_ data: Data) async throws {
        _ = try StartupText(record: data)
        try await connection.writeStartupText(data)
    }

    public func writeBackupSettings(_ data: Data) async throws { try await connection.writeSettingsPayload(data) }
    public func writeBackupBeacon(_ data: Data) async throws { try await connection.writeBeaconSettingsPayload(data) }
    public func writeBackupPath(_ path: String) async throws { try await connection.setAPRSPath(path) }
    public func writeBackupButtons(_ config: PFConfig) async throws { try await connection.setPF(config) }

    public func validateBackupChannels(_ channels: [Channel]) async throws {
        for channel in channels { try await validateChannelForWrite(channel) }
    }

    public func readBackupBeacon() async throws -> Data? {
        do { return try await connection.readBeaconSettingsPayload(firmwareVersion: deviceInfo.firmwareVersion) }
        catch ProtocolError.commandFailed(.notSupported, _) { return nil }
    }

    public func readBackupPath() async throws -> String? {
        do { return try await connection.getAPRSPath() }
        catch ProtocolError.commandFailed(.notSupported, _) { return nil }
    }

    public func readBackupButtons() async throws -> PFConfig? {
        do { return try await connection.getPF() }
        catch ProtocolError.commandFailed(.notSupported, _) { return nil }
    }
}

// Extension for empty channel placeholder
extension Channel {
    static func empty(channelID: Int = 0) -> Channel {
        return Channel(
                 channelID: channelID,
                 txMod: ModulationType.fm,
                 txFreq: 0.0,
                 rxMod: ModulationType.fm,
                 rxFreq: 0.0,
                 txSubAudio: nil,
                 rxSubAudio: nil,
                 scan: false,
                 txAtMaxPower: false,
                 talkAround: false,
                 bandwidth: BandwidthType.narrow,
                 preDeEmphBypass: false,
                 sign: false,
                 txAtMedPower: false,
                 txDisable: false,
                 fixedFreq: false,
                 fixedBandwidth: false,
                 fixedTxPower: false,
                 mute: false,
                 name: ""
             )
    }
}

/// Radio errors
public enum RadioError: LocalizedError {
    case stateNotInitialized
    case invalidChannelID
    case connectionFailed
    case dataTooLong
    case regionSwitchFailed
    case regionNameUnconfirmed
    case scanHitUnconfirmed
    case channelWriteUnconfirmed
    
    public var errorDescription: String? {
        switch self {
        case .stateNotInitialized:
            return "Radio state not initialized. Call connect() first."
        case .invalidChannelID:
            return "Invalid channel ID"
        case .connectionFailed:
            return "Connection failed"
        case .dataTooLong:
            return "Data too long (max 330 bytes)."
        case .regionSwitchFailed:
            return "Radio did not confirm the requested memory group."
        case .regionNameUnconfirmed:
            return "The radio returned a different memory group name."
        case .scanHitUnconfirmed, .channelWriteUnconfirmed:
            return "The radio returned different channel data after saving. Check the slot before trying again."
        }
    }
}
