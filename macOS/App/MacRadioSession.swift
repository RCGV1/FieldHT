import Foundation
import Observation
import FieldHTProtocol
import FieldHTMacCore

struct PacketEntry: Identifiable {
    enum Direction: String { case received = "RX", queued = "Queued", sent = "TX", failed = "Failed" }
    let id = UUID()
    let date = Date()
    var direction: Direction
    let bytes: Data
    let description: String
}

struct RadioLogEntry: Identifiable {
    let id = UUID()
    let date = Date()
    let message: String
}

@MainActor @Observable
final class MacRadioSession {
    private(set) var radios = [PairedRadio]()
    private(set) var connected = false
    private(set) var connecting = false
    private(set) var connectionMessage = "Not connected"
    private(set) var connectedName = "No radio"
    private(set) var deviceInfo: DeviceInfo?
    private(set) var settings: Settings?
    private(set) var status: Status?
    private(set) var channels = [Channel]()
    private(set) var regionNames = [String]()
    private(set) var battery: String = "--"
    private(set) var loadingChannels = false
    private(set) var channelLoadMessage = ""
    private(set) var packets = [PacketEntry]()
    private(set) var log = [RadioLogEntry]()
    private(set) var performingCommand = false
    var error: String?
    var transmitArmed = false { didSet { if !transmitArmed { audio.stopTransmitting() } } }
    var autoReconnect = true {
        didSet { if !autoReconnect, reconnectTask != nil, !connected { disconnect() } }
    }
    let audio: MacAudioEngine
    let firmware = MacFirmwareFlasher()
    private let link: any MacSessionTransport
    private let offlineRadios: [PairedRadio]?
    var isOffline: Bool { offlineRadios != nil }
    private let client: MacCommandClient
    private var connectionTask: Task<Void, Never>?
    private var channelTask: Task<Void, Never>?
    private var channelLoadID: UUID?
    private var channelGroupID = UUID()
    private var refreshGroupSettings = false
    private var loadedRegionNames = Set<Int>()
    private var batteryTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var transportCleanup: Task<Void, Never>?
    private var epoch = UUID()
    private var lastAddress: String?
    private var manualDisconnect = false
    private var receivedAssembler = TncPacketAssembler()
    private var transmittedAssembler = TncPacketAssembler()
    private var frequencyRanges: DeviceFrequencyRanges?
    private var doubleBeforeScan: Int?
    private var memorySelection = MemorySelection()

    convenience init() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["FIELDHT_OFFLINE_FIXTURE"] == "1" {
            self.init(link: MacOfflineRadio(), offlineRadios: [MacOfflineRadio.peer])
            return
        }
        #endif
        self.init(link: ClassicRadioTransport())
    }

    init(link: any MacSessionTransport, offlineRadios: [PairedRadio]? = nil) {
        self.link = link
        self.offlineRadios = offlineRadios
        client = MacCommandClient(transport: link)
        audio = MacAudioEngine(link: link, offline: offlineRadios != nil)
        audio.canTransmit = { [weak self] in self?.canTransmit == true }
        client.onEvent = { [weak self] in self?.handleEvent($0) }
        client.onDisconnect = { [weak self] in self?.handleDisconnect($0) }
    }

    var activeChannel: Channel? {
        let id = status?.currChID ?? settings?.channelA
        return channels.first { $0.channelID == id }
    }
    var supportsAudio: Bool { connected && link.supportsAudio }
    var connectedRadioAddress: String? { connected ? lastAddress : nil }
    var memoryChannels: [Channel] { channels.filter { $0.channelID < 250 && $0.rxFreq > 0 } }
    var activeRegion: Int { status?.currRegion ?? 0 }
    var dualWatch: Bool { settings?.doubleChannel != nil && settings?.doubleChannel != 0 }

    func channel(for side: MacChannelSide) -> Channel? {
        let id = side == .a ? settings?.channelA : settings?.channelB
        return channels.first { $0.channelID == id }
    }
    func isActive(_ side: MacChannelSide) -> Bool { side == .a ? settings?.doubleChannel != 2 : settings?.doubleChannel == 2 }
    var canTransmit: Bool {
        transmissionAllowed && !performingCommand
    }
    var pttUnavailableReason: String? {
        guard connected else { return "Connect your radio first." }
        guard let settings else { return "Radio settings are still loading." }
        if status?.isScan == true || settings.scan { return "Stop scanning before using PTT." }
        if settings.pttLock { return "PTT is locked in the radio's Transmission settings." }
        guard let channel = activeChannel else { return "The active channel is still loading." }
        if channel.txDisable { return "The selected channel is receive-only." }
        if channel.txMod != .fm { return "Mac microphone transmission requires an FM channel." }
        if let issue = ChannelFrequencyValidator.issues(for: channel, ranges: frequencyRanges).first { return issue }
        return performingCommand ? "Wait for the current radio change to finish." : nil
    }
    var audioReadiness: AudioConsoleReadiness {
        .resolve(connected: connected, connecting: connecting, supportsAudio: supportsAudio,
                 audioEnabled: audio.enabled, audioConnecting: audio.connecting, armed: transmitArmed,
                 transmitIssue: pttUnavailableReason)
    }
    private var transmissionAllowed: Bool {
        guard !isOffline, connected, transmitArmed, let channel = activeChannel,
              channel.txMod == .fm, !channel.txDisable, settings?.pttLock != true,
              status?.isScan != true, settings?.scan != true else { return false }
        return ChannelFrequencyValidator.issues(for: channel, ranges: frequencyRanges).isEmpty
    }
    var modeLabel: String {
        if status?.isScan == true || settings?.scan == true { return "Scanning" }
        return settings?.doubleChannel == 0 ? "Single channel" : "Dual channel"
    }

    func refreshDevices() {
        if let offlineRadios { radios = offlineRadios; return }
        Task { [weak self] in
            let discovered = await Task.detached(priority: .userInitiated) {
                ClassicRadioTransport.pairedRadios()
            }.value
            self?.radios = discovered
        }
    }

    func connect(to radio: PairedRadio) {
        let previousConnection = connectionTask
        let previousReconnect = reconnectTask
        disconnect()
        let cleanup = transportCleanup
        manualDisconnect = false
        let token = epoch
        connecting = true; error = nil
        connectionTask = Task { [weak self] in
            guard let self else { return }
            await cleanup?.value
            await previousConnection?.value
            await previousReconnect?.value
            guard !Task.isCancelled, self.epoch == token else { return }
            do { try await self.establish(radio, token: token) }
            catch {
                guard self.epoch == token else { return }
                self.connecting = false
                self.connectionMessage = "Connection stopped"
                self.error = error.localizedDescription
                self.manualDisconnect = true
                self.client.reset()
                self.link.disconnect()
                self.record("Connection failed: \(error.localizedDescription)")
            }
        }
    }

    private func establish(_ radio: PairedRadio, token: UUID) async throws {
        connectionMessage = "Connecting to \(radio.name)..."
        try await link.connect(address: radio.id)
        try Task.checkCancellation()
        connectionMessage = "Reading radio information..."
        let info = try ProtocolDecoder.decodeDeviceInfo(await client.request(.getDevInfo, body: ProtocolEncoder.encodeGetDevInfo()))
        let newSettings = try ProtocolDecoder.decodeSettings(await client.request(.readSettings))
        let newStatus = try ProtocolDecoder.decodeStatus(await client.request(.getHTStatus))
        guard token == epoch else { throw CancellationError() }
        deviceInfo = info; settings = newSettings; status = newStatus
        regionNames = (0..<min(30, info.regionCount)).map { "Group \($0 + 1)" }
        memorySelection.remember(newSettings.channelA, region: newStatus.currRegion, side: .a)
        memorySelection.remember(newSettings.channelB, region: newStatus.currRegion, side: .b)
        connectedName = radio.name; lastAddress = radio.id
        connected = true; connecting = false
        connectionMessage = isOffline ? "Connected to offline command fixture" : "Connected over Bluetooth Classic"
        if !isOffline { UserDefaults.standard.set(radio.id, forKey: "FieldHT.mac.lastRadioAddress") }
        record("Connected to \(radio.name) (firmware \(info.firmwareVersion)).")
        refreshChannels()
        for event in [EventType.htStatusChanged, .htSettingsChanged, .htChChanged, .dataRxd, .dataTxd] {
            _ = try? await client.request(.registerNotification, body: ProtocolEncoder.encodeRegisterNotification(event), timeoutBehavior: .quarantineCommand)
            try Task.checkCancellation()
        }
        _ = try? await client.request(.setTime, body: ProtocolEncoder.encodeSetTime(Date()), timeoutBehavior: .quarantineCommand)
        if let data = try? await client.request(.readFreqRange, timeoutBehavior: .quarantineCommand) {
            guard token == epoch else { throw CancellationError() }
            frequencyRanges = try? ProtocolDecoder.decodeFrequencyRanges(data)
        }
        try Task.checkCancellation()
        guard token == epoch, link.isConnected else { throw CancellationError() }
        await readBattery()
        batteryTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self, self.epoch == token, self.connected else { return }
                // Voice/audio traffic gets priority; the UI never polls through an active transmit.
                if !self.audio.enabled, !self.audio.transmitting, !self.loadingChannels { await self.readBattery() }
            }
        }
    }

    func disconnect() {
        manualDisconnect = true
        epoch = UUID()
        connectionTask?.cancel(); connectionTask = nil
        reconnectTask?.cancel(); reconnectTask = nil
        channelTask?.cancel(); channelTask = nil
        batteryTask?.cancel(); batteryTask = nil
        transmitArmed = false
        audio.stopTransmitting()
        client.reset()
        let previousCleanup = transportCleanup
        transportCleanup = Task { [self] in
            await previousCleanup?.value
            await audio.waitForTransmissionEnd()
            audio.reset()
            link.disconnect()
        }
        connected = false; connecting = false
        clearRadioState()
        connectionMessage = "Not connected"
    }

    private func clearRadioState() {
        channelLoadID = nil
        channelGroupID = UUID()
        loadedRegionNames.removeAll()
        refreshGroupSettings = false
        loadingChannels = false; performingCommand = false
        deviceInfo = nil; settings = nil; status = nil; frequencyRanges = nil
        channels.removeAll(); regionNames.removeAll(); battery = "--"; channelLoadMessage = ""
        receivedAssembler = TncPacketAssembler(); transmittedAssembler = TncPacketAssembler()
        doubleBeforeScan = nil
    }

    #if DEBUG
    func interruptOfflineLink() {
        (link as? MacOfflineRadio)?.disconnect()
    }
    #endif

    func releaseForFirmwareUpdate() async {
        disconnect()
        await transportCleanup?.value
        await link.waitForPendingIO()
    }

    private func handleDisconnect(_ error: Error?) {
        guard connected || connecting else { return }
        let wasReady = connected
        connected = false; transmitArmed = false
        audio.reset(preservingReceiveRequest: autoReconnect && !manualDisconnect)
        channelTask?.cancel(); batteryTask?.cancel()
        clearRadioState()
        if wasReady {
            epoch = UUID()
            connectionTask?.cancel(); connectionTask = nil
        }
        record("Radio disconnected\(error.map { ": \($0.localizedDescription)" } ?? "").")
        guard wasReady, autoReconnect, !manualDisconnect, let address = lastAddress else {
            connecting = false; connectionMessage = "Disconnected"; return
        }
        reconnectTask?.cancel()
        connecting = true
        let token = epoch
        let radio = PairedRadio(id: address, name: connectedName, hasAudioService: true)
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.epoch == token { self.reconnectTask = nil } }
            for attempt in 1...3 {
                self.connecting = true
                self.connectionMessage = "Reconnecting (\(attempt)/3)..."
                do {
                    try await Task.sleep(for: .milliseconds(attempt == 1 ? 350 : attempt * 750))
                    guard self.epoch == token, !self.manualDisconnect, self.autoReconnect else { return }
                    try await self.establish(radio, token: token)
                    if self.epoch == token, self.connected, self.link.supportsAudio {
                        await self.audio.resumeReceive()
                    }
                    return
                } catch {
                    guard self.epoch == token, !Task.isCancelled else { return }
                    self.client.reset()
                    self.link.disconnect()
                }
            }
            guard self.epoch == token else { return }
            self.connecting = false
            self.audio.disable()
            self.connectionMessage = "Reconnect paused. Choose a radio to try again."
            self.record("Automatic reconnect paused after three attempts.")
        }
    }

    func refreshChannels(refreshGroupNames: Bool = false) {
        guard connected, !loadingChannels, !audio.transmitting, let info = deviceInfo else { return }
        loadingChannels = true
        let token = epoch
        let groupID = channelGroupID
        let loadID = UUID()
        channelLoadID = loadID
        channelTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.channelLoadID == loadID {
                    self.channelLoadID = nil
                    self.loadingChannels = false
                    if self.epoch == token, self.channelGroupID != groupID { self.refreshChannels() }
                }
            }
            if self.refreshGroupSettings,
               let raw = try? await self.client.request(.readSettings),
               self.epoch == token, self.channelGroupID == groupID,
               let settings = try? ProtocolDecoder.decodeSettings(raw) {
                self.settings = settings
                self.refreshGroupSettings = false
                self.memorySelection.remember(settings.channelA, region: self.activeRegion, side: .a)
                self.memorySelection.remember(settings.channelB, region: self.activeRegion, side: .b)
            }
            guard !Task.isCancelled, self.epoch == token, self.channelGroupID == groupID else { return }
            let count = min(30, max(0, info.channelCount))
            var seen = Set<Int>()
            let selected = [self.status?.currChID, self.settings?.channelA, self.settings?.channelB]
                .compactMap { $0 }.filter { seen.insert($0).inserted }
            let ids = selected + (0..<count).filter { seen.insert($0).inserted }
            var failures = 0
            for (index, id) in ids.enumerated() {
                guard !Task.isCancelled, self.epoch == token, self.channelGroupID == groupID else { return }
                if self.audio.enabled && index >= selected.count { break }
                do {
                    let (_, channel) = try await self.readMemory(id)
                    guard !Task.isCancelled, self.epoch == token, self.channelGroupID == groupID else { return }
                    self.storeChannel(channel)
                } catch is CancellationError { return }
                catch { failures += 1 }
                self.channelLoadMessage = "Loaded \(self.channels.count) channels"
            }
            guard self.epoch == token, self.channelGroupID == groupID else { return }
            self.loadingChannels = false
            self.channelLoadMessage = "Loaded \(self.channels.count) channels" + (failures > 0 ? "; \(failures) failed. Refresh to retry." : "")
            if !self.audio.enabled {
                for index in self.regionNames.indices where refreshGroupNames || !self.loadedRegionNames.contains(index) {
                    guard !Task.isCancelled, self.channelLoadID == loadID, self.channelGroupID == groupID,
                          self.connected, !self.audio.enabled else { return }
                    if let name = try? await self.readRegionName(index),
                       self.epoch == token, self.channelLoadID == loadID, self.channelGroupID == groupID,
                       self.regionNames.indices.contains(index) {
                        self.loadedRegionNames.insert(index)
                        if !name.isEmpty { self.regionNames[index] = name }
                    }
                }
            }
        }
    }

    private func readRegionName(_ index: Int) async throws -> String {
        let payload = try await client.request(.readRegionName, body: ProtocolEncoder.encodeReadRegionName(index),
                                               timeoutBehavior: .quarantineCommand)
        // The indexed reply has one slot byte followed by ten name bytes.
        if payload.count == 11 {
            guard payload.first == UInt8(index) else { throw MacRadioError.invalidPacket }
            return try ProtocolDecoder.decodeRegionName(Data(payload.dropFirst()))
        }
        return try ProtocolDecoder.decodeRegionName(payload)
    }

    private func updateStatus(_ status: Status, settingsRefreshed: Bool = false) {
        let previousRegion = self.status?.currRegion
        self.status = status
        guard let previousRegion, previousRegion != status.currRegion else { return }
        channelGroupID = UUID()
        refreshGroupSettings = !settingsRefreshed
        if refreshGroupSettings { settings = nil }
        channels.removeAll()
        transmitArmed = false
        refreshChannels()
    }

    func selectChannel(_ id: Int, side: MacChannelSide = .a) async {
        await perform {
            let current = try await self.client.request(.readSettings)
            let raw = try SettingsPatch.apply(to: current) {
                if side == .a { $0.channelA = id } else { $0.channelB = id }
                $0.scan = false
            }
            _ = try await self.client.request(.writeSettings, body: raw)
            self.settings = try ProtocolDecoder.decodeSettings(raw)
            try self.updateStatus(ProtocolDecoder.decodeStatus(await self.client.request(.getHTStatus)))
            self.memorySelection.remember(id, region: self.activeRegion, side: side)
        }
    }

    var showsNoiseReduction: Bool {
        connected && deviceInfo?.supportsNoiseReduction != false
    }

    func updateSettings(_ update: @escaping (inout Settings) -> Void) async {
        await perform { try await self.patchSettings(update) }
    }

    var canEditCustomLocation: Bool {
        RadioCustomLocation.isAvailable(firmware: deviceInfo?.firmwareVersion ?? 0, settings: settings)
    }

    func saveCustomLocation(_ location: RadioCustomLocation?) async throws {
        guard canEditCustomLocation, connected, !performingCommand, !audio.transmitting, !audio.preparing else {
            throw MacRadioError.unsupported("Finish the current radio operation before saving the location.")
        }
        performingCommand = true
        let token = epoch
        defer { if token == epoch { performingCommand = false } }
        try await patchSettings { RadioCustomLocation.apply(location, to: &$0) }
    }

    private func patchSettings(_ update: @escaping (inout Settings) -> Void) async throws {
        let current = try await self.client.request(.readSettings)
        let apply: (inout Settings) -> Void = { settings in
            let storedNoiseReduction = settings.noiseSuppressionEnabled
            update(&settings)
            if self.deviceInfo?.supportsNoiseReduction == false {
                settings.noiseSuppressionEnabled = storedNoiseReduction
            }
        }
        let raw = try SettingsPatch.apply(to: current, update: apply)
        if raw != current { _ = try await self.client.request(.writeSettings, body: raw) }
        let readback = try await self.client.request(.readSettings)
        let confirmed = try ProtocolDecoder.decodeSettings(readback)
        self.settings = confirmed
        guard try ProtocolEncoder.settingsWriteMatches(original: current, written: raw, readback: confirmed) else {
            throw MacRadioError.transport("The radio did not confirm the settings change.")
        }
        try self.updateStatus(ProtocolDecoder.decodeStatus(await self.client.request(.getHTStatus)))
    }

    func setRegion(_ region: Int) async {
        guard !loadingChannels, !audio.enabled, regionNames.indices.contains(region) else { return }
        var changed = false
        await perform {
            _ = try await self.client.request(.setRegion, body: ProtocolEncoder.encodeSetRegion(region))
            self.settings = try ProtocolDecoder.decodeSettings(await self.client.request(.readSettings))
            try self.updateStatus(ProtocolDecoder.decodeStatus(await self.client.request(.getHTStatus)), settingsRefreshed: true)
            if let settings = self.settings {
                self.memorySelection.remember(settings.channelA, region: self.activeRegion, side: .a)
                self.memorySelection.remember(settings.channelB, region: self.activeRegion, side: .b)
            }
            changed = true
        }
        if changed { refreshChannels() }
    }

    var canTryVFO: Bool {
        guard let info = deviceInfo else { return false }
        return info.supportsVFO || (info.vendorID == 6 && info.productID == 260 && info.firmwareVersion == 147)
    }

    func toggleVFO(_ side: MacChannelSide) async {
        guard canTryVFO else { return }
        await perform {
            let current = try await self.client.request(.readSettings)
            let settings = try ProtocolDecoder.decodeSettings(current)
            let selected = side == .a ? settings.channelA : settings.channelB
            let target: Int
            if selected == side.vfoID {
                guard let memory = self.memorySelection.channel(region: self.activeRegion, side: side),
                      self.memoryChannels.contains(where: { $0.channelID == memory }) else {
                    throw MacRadioError.unsupported("Select a memory channel with Change. This session has no previous memory selection for Channel \(side.rawValue).")
                }
                target = memory
            } else {
                self.memorySelection.remember(selected, region: self.activeRegion, side: side)
                let data = try await self.client.request(.readRFCh, body: ProtocolEncoder.encodeReadChannel(side.vfoID))
                let vfo = try ProtocolDecoder.decodeChannel(data)
                guard vfo.channelID == side.vfoID, vfo.rxFreq > 0 else {
                    throw MacRadioError.unsupported("This radio did not report a usable VFO frequency.")
                }
                self.storeChannel(vfo)
                target = side.vfoID
            }
            let raw = try SettingsPatch.apply(to: current) {
                if side == .a { $0.channelA = target } else { $0.channelB = target }
                $0.scan = false
            }
            _ = try await self.client.request(.writeSettings, body: raw)
            let confirmed = try ProtocolDecoder.decodeSettings(await self.client.request(.readSettings))
            self.settings = confirmed
            guard (side == .a ? confirmed.channelA : confirmed.channelB) == target else {
                throw MacRadioError.transport("The radio did not confirm the selected channel.")
            }
            try self.updateStatus(ProtocolDecoder.decodeStatus(await self.client.request(.getHTStatus)))
        }
    }

    func updateVFO(_ channel: Channel, replacing baseline: Channel) async {
        await perform {
            guard [251, 252].contains(channel.channelID) else { throw MacRadioError.invalidPacket }
            let issues = ChannelFrequencyValidator.issues(for: channel, ranges: self.frequencyRanges)
            guard issues.isEmpty else { throw MacRadioError.unsupported(issues.joined(separator: "\n")) }
            let session = self.epoch
            let (raw, current) = try await self.readMemory(channel.channelID)
            guard self.epoch == session, current == baseline else {
                throw MacRadioError.unsupported("The VFO changed. Reopen the editor to refresh it.")
            }
            guard !current.fixedFreq || (channel.rxFreq == current.rxFreq && channel.txFreq == current.txFreq),
                  !current.fixedBandwidth || channel.bandwidth == current.bandwidth else {
                throw MacRadioError.unsupported("The radio has locked this frequency or bandwidth.")
            }
            let payload = try ProtocolEncoder.patchChannelPayload(raw, from: current, to: channel)
            _ = try await self.client.request(.writeRFCh, body: payload)
            let (actual, confirmed) = try await self.readMemory(channel.channelID)
            guard self.epoch == session, actual == payload else {
                throw MacRadioError.unsupported("The radio did not confirm the VFO changes.")
            }
            self.storeChannel(confirmed)
        }
    }

    func setScanning(_ scanning: Bool) async {
        await perform {
            let current = try await self.client.request(.readSettings)
            let settings = try ProtocolDecoder.decodeSettings(current)
            if scanning, !settings.scan { self.doubleBeforeScan = settings.doubleChannel }
            let raw = try SettingsPatch.apply(to: current) {
                $0.scan = scanning
                $0.doubleChannel = scanning ? 0 : self.doubleBeforeScan ?? settings.doubleChannel
            }
            _ = try await self.client.request(.writeSettings, body: raw)
            self.settings = try ProtocolDecoder.decodeSettings(await self.client.request(.readSettings))
            for attempt in 0..<8 {
                let status = try ProtocolDecoder.decodeStatus(await self.client.request(.getHTStatus))
                self.updateStatus(status)
                if status.isScan == scanning {
                    if !scanning { self.doubleBeforeScan = nil }
                    return
                }
                if attempt < 7 { try await Task.sleep(for: .milliseconds(150)) }
            }
            throw MacRadioError.transport("The radio did not confirm the scan state.")
        }
    }

    func readBattery() async {
        guard connected, !audio.transmitting else { return }
        let token = epoch
        if let data = try? await client.request(.readStatus, body: ProtocolEncoder.encodeReadPowerStatus(.batteryLevelAsPercentage), timeoutBehavior: .quarantineCommand),
           connected, epoch == token,
           let value = try? ProtocolDecoder.decodePowerStatus(data), let percent = value.value as? Int {
            battery = "\(percent)%"
        }
    }

    func sendPacket(source: String, destination: String, path: String, information: String, mode: DigitalTransmitMode) async {
        guard canTransmit, !audio.transmitting, !audio.preparing else { error = "Enable transmission and select a valid, non-scanning FM channel first."; return }
        do {
            let data = try DigitalPacket.build(source: source, destination: destination, path: path, information: information)
            if mode == .audioAFSK {
                guard audio.enabled else { throw MacRadioError.unsupported("Enable Bluetooth audio before using the software modem.") }
                await audio.transmit(samples: try AFSK1200.encode(data), digital: true)
            } else {
                performingCommand = true
                defer { performingCommand = false }
                let entry = PacketEntry(direction: .queued, bytes: data, description: "\(source.uppercased())>\(destination.uppercased()):\(information)")
                appendPacket(entry)
                do {
                    for fragment in TncDataFragment.fragments(for: data) {
                        guard self.transmissionAllowed else { throw CancellationError() }
                        _ = try await client.request(.htSendData, body: ProtocolEncoder.encodeTncDataFragment(fragment))
                    }
                    record("AX.25 packet accepted by the radio TNC (\(data.count) bytes).")
                } catch {
                    if let index = packets.firstIndex(where: { $0.id == entry.id }) { packets[index].direction = .failed }
                    throw error
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    struct BulkPlan {
        let address: String
        let region: Int
        let originals: [Data]
        let channels: [Channel]
    }

    func prepareBulkChannels(_ rows: [MacChannelRow]) async throws -> BulkPlan {
        guard let address = connectedRadioAddress, !performingCommand, !loadingChannels,
              !audio.enabled, !audio.preparing else {
            throw MacRadioError.unsupported("Finish loading channels and turn off radio audio before programming.")
        }
        let session = epoch
        let region = activeRegion
        let groupID = channelGroupID
        performingCommand = true
        defer { if epoch == session { performingCommand = false } }
        var originals = [Data]()
        var drafts = [Channel]()
        for row in rows {
            try requireBulkGroup(region, session: session, groupID: groupID)
            let (raw, original) = try await readMemory(row.id)
            try requireBulkGroup(region, session: session, groupID: groupID)
            let channel = try row.applying(to: original)
            try validateBulkChannel(channel)
            originals.append(raw)
            drafts.append(channel)
        }
        return BulkPlan(address: address, region: region, originals: originals, channels: drafts)
    }

    func programBulkChannels(_ plan: BulkPlan, startingAt start: Int,
                             shouldStop: () -> Bool, verified: () -> Void) async throws {
        guard plan.address == connectedRadioAddress, plan.region == activeRegion else {
            throw MacRadioError.unsupported("Reconnect to the same radio and select the original group before resuming.")
        }
        guard !performingCommand, !loadingChannels, !audio.enabled, !audio.preparing else {
            throw MacRadioError.unsupported("Wait for channel loading to finish and turn off radio audio.")
        }
        let session = epoch
        performingCommand = true
        defer { if epoch == session { performingCommand = false } }
        let groupID = channelGroupID
        for (index, expected) in plan.channels.enumerated().dropFirst(start) {
            if shouldStop() { return }
            do {
                try requireBulkGroup(plan.region, session: session, groupID: groupID)
                let (raw, original) = try await readMemory(expected.channelID)
                try requireBulkGroup(plan.region, session: session, groupID: groupID)
                try validateBulkChannel(expected)
                // A resumed slot may already contain the intended write if readback was interrupted.
                // Never apply a preview over a different channel or silently inherit new TX settings.
                if ProtocolEncoder.encodeChannel(original) == ProtocolEncoder.encodeChannel(expected) {
                    storeChannel(original)
                    verified()
                    continue
                }
                guard raw == plan.originals[index] else {
                    throw MacRadioError.unsupported("Channel changed on the radio. Preview the rows again before programming.")
                }
                let payload = try MacChannelImport.patch(raw, from: original, to: expected)
                _ = try await client.request(.writeRFCh, body: payload)
                let (_, actual) = try await readMemory(expected.channelID)
                try requireBulkGroup(plan.region, session: session, groupID: groupID)
                storeChannel(actual)
                guard ProtocolEncoder.encodeChannel(actual) == ProtocolEncoder.encodeChannel(expected) else {
                    throw MacRadioError.unsupported("Readback differed from the requested channel.")
                }
                verified()
            } catch {
                throw MacRadioError.unsupported("Slot \(expected.channelID + 1). \(error.localizedDescription)")
            }
        }
    }

    private func requireBulkGroup(_ region: Int, session: UUID, groupID: UUID) throws {
        guard connected, epoch == session, channelGroupID == groupID, activeRegion == region else {
            throw MacRadioError.unsupported("The connection or memory group changed.")
        }
    }

    private func readMemory(_ id: Int) async throws -> (Data, Channel) {
        let raw = try await client.request(.readRFCh, body: ProtocolEncoder.encodeReadChannel(id))
        let channel = try ProtocolDecoder.decodeChannel(raw, supportsDMR: deviceInfo?.supportsDMR == true)
        guard channel.channelID == id else { throw MacRadioError.invalidPacket }
        return (raw, channel)
    }

    private func validateBulkChannel(_ channel: Channel) throws {
        let issues = ChannelFrequencyValidator.issues(for: channel, ranges: frequencyRanges)
        guard issues.isEmpty else {
            throw MacRadioError.unsupported("Slot \(channel.channelID + 1). \(issues.joined(separator: " "))")
        }
    }

    func readStartupText() async throws -> StartupText {
        let token = epoch
        guard connected else { throw MacRadioError.notConnected }
        let payload = try await client.request(.getMSG, timeoutBehavior: .quarantineCommand)
        guard connected, token == epoch else { throw MacRadioError.notConnected }
        return try StartupText(record: payload)
    }

    func saveStartupText(_ text: String, color: UInt32? = nil, replacing previous: StartupText) async throws -> StartupText {
        guard connected, !performingCommand, !audio.transmitting, !audio.preparing else {
            throw MacRadioError.unsupported("Finish the current radio operation before saving startup text.")
        }
        let token = epoch
        performingCommand = true
        defer { if token == epoch { performingCommand = false } }
        return try await StartupText.save(text, color: color, replacing: previous, read: {
            guard token == self.epoch else { throw MacRadioError.notConnected }
            return try await self.readStartupText()
        }, write: { body in
            guard token == self.epoch, self.connected else { throw MacRadioError.notConnected }
            let reply = try await self.client.request(.setMSG, body: body)
            guard reply.isEmpty else { throw StartupText.Failure.unexpectedReply }
        })
    }

    func readBeaconSettings() async throws -> BeaconSettings {
        let session = epoch
        guard connected else { throw MacRadioError.notConnected }
        let settings = try await client.readBeaconSettings(firmwareVersion: deviceInfo?.firmwareVersion ?? 0)
        guard connected, epoch == session else { throw MacRadioError.notConnected }
        return settings
    }

    func saveBeaconSettings(_ draft: BeaconSettings, from baseline: BeaconSettings) async throws -> BeaconSettings {
        guard connected, !performingCommand, !audio.transmitting, !audio.preparing else {
            throw MacRadioError.unsupported("Finish the current radio operation before saving beacon settings.")
        }
        let session = epoch
        performingCommand = true
        defer { if epoch == session { performingCommand = false } }
        let confirmed = try await client.writeBeaconSettings(draft, from: baseline, firmwareVersion: deviceInfo?.firmwareVersion ?? 0)
        guard connected, epoch == session else { throw MacRadioError.notConnected }
        return confirmed
    }

    private func perform(_ operation: () async throws -> Void) async {
        guard connected, !performingCommand, !audio.transmitting, !audio.preparing else { return }
        performingCommand = true; error = nil
        defer { performingCommand = false }
        do { try await operation() } catch { self.error = error.localizedDescription }
    }

    private func handleEvent(_ message: ProtocolMessage) {
        guard connected, link.controlIsConnected,
              message.commandGroup == .basic, message.command == BasicCommand.eventNotification.rawValue,
              let kind = message.body.first else { return }
        let data = Data(message.body.dropFirst())
        do {
            switch EventType(rawValue: kind) {
            case .htStatusChanged: try updateStatus(ProtocolDecoder.decodeStatus(data))
            case .htSettingsChanged: settings = try ProtocolDecoder.decodeSettings(data)
            case .htChChanged:
                let channel = try ProtocolDecoder.decodeChannel(data, supportsDMR: deviceInfo?.supportsDMR == true)
                storeChannel(channel)
            case .dataRxd, .dataTxd:
                let fragment = try ProtocolDecoder.decodeTncDataFragment(data)
                let packet = kind == EventType.dataRxd.rawValue ? receivedAssembler.append(fragment) : transmittedAssembler.append(fragment)
                if let packet {
                    if kind == EventType.dataTxd.rawValue,
                       let index = packets.firstIndex(where: { $0.direction == .queued && $0.bytes == packet }) {
                        packets[index].direction = .sent
                    } else {
                        let frame = APRSFrame(ax25Data: packet)
                        let description = frame.map { "\($0.source.displayValue)>\($0.destination.displayValue):\($0.information)" }
                            ?? packet.map { String(format: "%02x", $0) }.joined(separator: " ")
                        appendPacket(PacketEntry(direction: kind == EventType.dataRxd.rawValue ? .received : .sent,
                                                bytes: packet, description: description))
                    }
                }
            default: break
            }
            if !transmissionAllowed, audio.transmitting || audio.preparing { audio.stopTransmitting() }
        } catch { record("Could not decode radio event \(kind): \(error.localizedDescription)") }
    }

    private func appendPacket(_ entry: PacketEntry) { packets.insert(entry, at: 0); if packets.count > 500 { packets.removeLast() } }
    private func storeChannel(_ channel: Channel) {
        if let index = channels.firstIndex(where: { $0.channelID == channel.channelID }) { channels[index] = channel }
        else { channels.append(channel); channels.sort { $0.channelID < $1.channelID } }
    }
    private func record(_ message: String) { log.insert(RadioLogEntry(message: message), at: 0); if log.count > 300 { log.removeLast() } }
}
