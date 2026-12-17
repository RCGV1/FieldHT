//
//  BeaconSettingsView.swift
//  FieldHT
//
//  Created by FieldHT on today.
//

import SwiftUI

struct BeaconSettingsView: View {
    @EnvironmentObject var radioManager: RadioManager

    @State private var isLoading = false
    @State private var isSaving = false
    @State private var settings: BeaconSettings?
    @State private var loadError: String?
    @State private var saveFeedback: String?
    @State private var saveFailed = false
    @State private var savedPath: String?
    @State private var generalBaseline: Settings?
    @State private var loadedSession: UUID?
    
    // Binding states
    @State private var packetFormat: PacketFormat = .bss
    @State private var beaconTransmitChannel: Int?
    @State private var kissTNCEnabled = false
    @State private var aprsCallsign: String = ""
    @State private var aprsSSID = "0"
    @State private var aprsSymbol: String = ""
    @State private var beaconMessage: String = ""
    @State private var aprsPath: String = ""
    @State private var supportsAPRSPath = false
    
    @State private var shouldShareLocation: Bool = false
    @State private var pttReleaseMode: PTTReleaseMode?
    @State private var sendPwrVoltage: Bool = false
    @State private var allowPositionCheck: Bool = false
    @State private var micEEnabled: Bool = false
    @State private var micEType: Int?
    
    @State private var locationShareInterval: Int = BeaconTimingPolicy.defaultInterval
    @State private var timeToLive: Int = 0
    @State private var maxFwdTimes: Int = 0
    @State private var smartBeaconEnabled: Bool = false
    @State private var smartBeaconMaximumInterval: Int = 0
    @State private var supportsSmartBeaconIntervals = false

    private var firmwareVersion: Int {
        radioManager.radioController?.deviceInfo.firmwareVersion ?? 0
    }

    private var supportsMicE: Bool {
        firmwareVersion >= 135
    }

    private var supportsExtendedSmartBeaconing: Bool {
        firmwareVersion >= 146
    }

    private var memoryChannels: [Channel] {
        radioManager.channels
            .filter { $0.channelID < 250 && $0.rxFreq > 0 }
            .sorted { $0.channelID < $1.channelID }
    }
    
    var body: some View {
        Form {
            if isLoading {
                Section {
                    HStack {
                        Spacer()
                        ProgressView("Loading Settings...")
                        Spacer()
                    }
                }
            } else if let loadError = loadError {
                VStack(spacing: 20) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 60))
                        .foregroundColor(.red)
                    Text("Failed to Load")
                        .font(.title2).fontWeight(.semibold)
                    Text(loadError)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    Button("Retry") { loadSettings() }
                        .padding(.top)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if settings != nil {
                if let saveFeedback {
                    Section { Text(saveFeedback).foregroundStyle(.secondary) }
                }
                Section("Digital Mode") {
                    Picker("Packet Format", selection: Binding(get: { packetFormat }, set: { format in
                        packetFormat = format
                        if format != .aprs { smartBeaconEnabled = false }
                    })) {
                        ForEach(PacketFormat.allCases, id: \.self) { format in
                            Text(format.rawValue).tag(format)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("Transmit Channel", selection: $beaconTransmitChannel) {
                        Text("Current Channel").tag(nil as Int?)
                        ForEach(memoryChannels, id: \.channelID) { channel in
                            Text(RadioPresentation.channelMenuLabel(channelID: channel.channelID, name: channel.name))
                                .tag(Optional(channel.channelID))
                        }
                    }

                    Toggle("KISS TNC", isOn: $kissTNCEnabled)
                }
                
                if packetFormat == .aprs {
                    Section(header: Text("APRS Identity"), footer: Text("Enter your amateur radio callsign, optional SSID, and a two-character APRS symbol.")) {
                    TextField("Callsign", text: $aprsCallsign)
                        .textInputAutocapitalization(.characters)
                        .disableAutocorrection(true)
                    
                    HStack {
                        Text("SSID")
                        Spacer()
                        TextField("0-15", text: $aprsSSID)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    
                    APRSSymbolRow(selectedCode: aprsSymbol) { sym in
                        aprsSymbol = sym.code
                    }

                    if supportsMicE {
                        Toggle("Enable Mic-E", isOn: $micEEnabled)
                        if let type = micEType {
                            Picker("Mic-E Type", selection: $micEType) {
                                ForEach(0...14, id: \.self) { Text(BeaconSettings.micETypeLabel($0, firmwareVersion: firmwareVersion)).tag(Optional($0)) }
                                if type > 14 { Text("Current setting (\(type))").tag(Optional(type)) }
                            }
                        }
                    }
                }
                }

                if packetFormat == .aprs, supportsAPRSPath {
                    Section(header: Text("APRS Path"), footer: Text("The path controls which digipeaters relay an APRS packet. FieldHT keeps up to eight path entries, matching the radio programmer.")) {
                        TextField("WIDE1-1,WIDE2-1", text: $aprsPath)
                            .textInputAutocapitalization(.characters)
                            .disableAutocorrection(true)

                        Menu("Use a Common Path") {
                            ForEach(commonAPRSPaths, id: \.self) { path in
                                Button(path) {
                                    aprsPath = path
                                }
                            }
                        }
                    }
                }

                if packetFormat == .aprs {
                    Section("APRS Internet") {
                        NavigationLink {
                            APRSIGateSettingsView()
                                .environmentObject(radioManager)
                        } label: {
                            Label("Internet Gateway", systemImage: "network")
                        }
                    }
                }
                
                Section(header: Text("Location Beaconing"), footer: Text(locationBeaconingFooter)) {
                    Toggle("Share Location", isOn: Binding(get: { shouldShareLocation }, set: setLocationSharing))

                    TextField("Beacon Message", text: $beaconMessage)
                    
                    Picker(smartBeaconEnabled ? "Minimum Interval" : "Beacon Interval", selection: Binding(get: { locationShareInterval }, set: { interval in
                        locationShareInterval = interval
                        if interval == 0 { setLocationSharing(false) }
                    })) {
                        ForEach(BeaconTimingPolicy.baseIntervals, id: \.self) { interval in
                            Text(BeaconTimingPolicy.label(for: interval)).tag(interval)
                        }
                        if !BeaconTimingPolicy.baseIntervals.contains(locationShareInterval) {
                            Text(BeaconTimingPolicy.label(for: locationShareInterval)).tag(locationShareInterval)
                        }
                    }
                    .disabled(!shouldShareLocation && !smartBeaconEnabled)

                    Toggle("Allow Position Check", isOn: $allowPositionCheck)
                    Toggle("Send Power / Voltage", isOn: $sendPwrVoltage)
                }

                if packetFormat == .aprs, radioManager.radioController?.deviceInfo.supportsSmartBeacon == true {
                    Section(header: Text("Smart Beaconing"), footer: Text(smartBeaconFooter)) {
                        Toggle("Enable Smart Beacon", isOn: Binding(
                            get: { smartBeaconEnabled },
                            set: { enabled in
                                smartBeaconEnabled = enabled
                                if enabled { setLocationSharing(true) }
                            }
                        ))

                        if supportsSmartBeaconIntervals {
                            Picker("Maximum Interval", selection: $smartBeaconMaximumInterval) {
                                ForEach(BeaconTimingPolicy.smartBeaconMaximumIntervals, id: \.self) { value in
                                    let unit = value == 1 ? "minute" : "minutes"
                                    let raw = value == 30 && smartBeaconMaximumInterval == 0 ? 0 : value
                                    Text("\(value) \(unit)").tag(raw)
                                }
                                if smartBeaconMaximumInterval > 30 {
                                    Text("Current setting (\(smartBeaconMaximumInterval))")
                                        .tag(smartBeaconMaximumInterval)
                                }
                            }
                        }
                    }
                }
                
                Section {
                    Picker("PTT Release", selection: $pttReleaseMode) {
                        if settings?.pttReleaseMode == nil { Text("Custom").tag(nil as PTTReleaseMode?) }
                        ForEach(PTTReleaseMode.choices(firmwareVersion: firmwareVersion, current: pttReleaseMode), id: \.self) { mode in
                            Text(mode.rawValue).tag(Optional(mode))
                        }
                    }
                }
                
                Section(header: Text("Digipeater"), footer: Text("Set both Time to Live and Maximum Forwards above zero before relying on packet forwarding.")) {
                    HStack {
                        Text("Time to Live")
                        Spacer()
                        TextField("TTL", value: $timeToLive, format: .number)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }

                    HStack {
                        Text("Maximum Forwards")
                        Spacer()
                        TextField("Forwards", value: $maxFwdTimes, format: .number)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                }
                
            } else {
                ContentUnavailableView {
                    Label("Not Connected", systemImage: "antenna.radiowaves.left.and.right.slash")
                } description: {
                    Text("Connect to a radio device to load beacon settings")
                }
            }
        }
        .navigationTitle("APRS & Beacon")
        .scrollDismissesKeyboard(.interactively)
        .fieldHTKeyboardDismissal()
        .disabled(isSaving)
        .alert("Could Not Verify Save", isPresented: $saveFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveFeedback ?? "")
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if isSaving {
                    ProgressView()
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Save") { saveSettings() }
                    .disabled(isSaving || isLoading || settings == nil)
            }
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    loadSettings()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                .disabled(isLoading || isSaving)
            }
        }
        .onChange(of: radioManager.isConnected ? radioManager.radioController?.sessionID : nil, initial: true) {
            settings = nil
            generalBaseline = nil
            loadedSession = nil
            savedPath = nil
            supportsAPRSPath = false
            saveFeedback = nil
            isLoading = false
            loadSettings()
        }
    }
    
    private func loadSettings() {
        guard radioManager.isConnected, let controller = radioManager.radioController else { return }
        let session = controller.sessionID
        isLoading = true
        loadError = nil

        Task {
            do {
                if radioManager.radioController?.state == nil {
                    try? await radioManager.radioController?.hydrate()
                }
                let currentSettings = try await controller.getBeaconSettings()
                guard controller.sessionID == session, radioManager.radioController === controller else { return }
                loadedSession = session

                self.settings = currentSettings
                self.packetFormat = currentSettings.packetFormat
                if let radioSettings = radioManager.radioController?.state?.settings {
                    self.generalBaseline = radioSettings
                    self.beaconTransmitChannel = radioSettings.autoShareLocCh
                    self.kissTNCEnabled = radioSettings.kissEnabled
                }
                self.aprsCallsign = currentSettings.aprsCallsign.trimmingCharacters(in: .whitespacesAndNewlines)
                self.aprsSSID = String(currentSettings.aprsSSID)
                self.aprsSymbol = currentSettings.aprsSymbol.trimmingCharacters(in: .whitespacesAndNewlines)
                self.beaconMessage = currentSettings.beaconMessage
                self.shouldShareLocation = currentSettings.shouldShareLocation
                self.pttReleaseMode = currentSettings.pttReleaseMode
                self.sendPwrVoltage = currentSettings.sendPwrVoltage
                self.allowPositionCheck = currentSettings.allowPositionCheck
                self.micEEnabled = currentSettings.micEEnabled
                self.micEType = currentSettings.micEType
                self.locationShareInterval = currentSettings.locationShareInterval
                self.timeToLive = currentSettings.timeToLive
                self.maxFwdTimes = currentSettings.maxFwdTimes
                self.smartBeaconEnabled = currentSettings.smartBeaconEnabled
                if supportsExtendedSmartBeaconing,
                   let maximum = currentSettings.smartBeaconMaximumInterval {
                    self.smartBeaconMaximumInterval = maximum
                    self.supportsSmartBeaconIntervals = true
                } else {
                    self.supportsSmartBeaconIntervals = false
                }
                guard firmwareVersion >= 86 else {
                    self.supportsAPRSPath = false
                    self.isLoading = false
                    return
                }
                do {
                    let path = try await controller.getAPRSPath()
                    guard session == controller.sessionID, radioManager.radioController === controller else { return }
                    self.aprsPath = path
                    self.savedPath = path
                    self.supportsAPRSPath = true
                } catch {
                    guard session == controller.sessionID, radioManager.radioController === controller else { return }
                    self.supportsAPRSPath = false
                }
                self.isLoading = false
            } catch {
                guard session == controller.sessionID, radioManager.radioController === controller else { return }
                print("Error loading beacon settings: \(error)")
                self.loadError = error.localizedDescription
                self.isLoading = false
            }
        }
    }
    
    private func saveSettings() {
        guard !isSaving, var updatedSettings = settings, let radio = radioManager.radioController,
              let session = loadedSession, session == radio.sessionID, let baseline = generalBaseline else { return }
        let channel = beaconTransmitChannel
        let kiss = kissTNCEnabled
        if packetFormat == .aprs {
            guard let ssid = Int(aprsSSID), (0...15).contains(ssid) else {
                saveFeedback = "Enter an SSID from 0 to 15."
                saveFailed = true
                return
            }
            updatedSettings.aprsCallsign = aprsCallsign
            updatedSettings.aprsSSID = ssid
            updatedSettings.aprsSymbol = aprsSymbol
        }
        isSaving = true
        saveFeedback = nil
        
        updatedSettings.packetFormat = packetFormat
        updatedSettings.beaconMessage = beaconMessage
        
        updatedSettings.shouldShareLocation = shouldShareLocation
        if let pttReleaseMode { updatedSettings.setPTTReleaseMode(pttReleaseMode) }
        updatedSettings.sendPwrVoltage = sendPwrVoltage
        updatedSettings.allowPositionCheck = allowPositionCheck
        updatedSettings.micEEnabled = micEEnabled
        updatedSettings.micEType = micEType
        
        updatedSettings.locationShareInterval = locationShareInterval
        updatedSettings.timeToLive = timeToLive
        updatedSettings.maxFwdTimes = maxFwdTimes
        updatedSettings.smartBeaconEnabled = smartBeaconEnabled
        if supportsSmartBeaconIntervals {
            updatedSettings.smartBeaconMaximumInterval = smartBeaconMaximumInterval
        }
        
        Task {
            defer { isSaving = false }
            var savedBeacon = false
            do {
                guard session == radio.sessionID, radioManager.radioController === radio else { throw BLEError.notConnected }
                let confirmed = try await radio.setBeaconSettings(updatedSettings)
                guard session == radio.sessionID, radioManager.radioController === radio else { throw BLEError.notConnected }
                settings = confirmed
                sendPwrVoltage = confirmed.sendPwrVoltage
                allowPositionCheck = confirmed.allowPositionCheck
                micEEnabled = confirmed.micEEnabled
                timeToLive = confirmed.timeToLive
                maxFwdTimes = confirmed.maxFwdTimes
                savedBeacon = true
                packetFormat = confirmed.packetFormat
                shouldShareLocation = confirmed.shouldShareLocation
                smartBeaconEnabled = confirmed.smartBeaconEnabled
                locationShareInterval = confirmed.locationShareInterval
                pttReleaseMode = confirmed.pttReleaseMode
                micEType = confirmed.micEType
                if let maximum = confirmed.smartBeaconMaximumInterval { smartBeaconMaximumInterval = maximum }
                supportsSmartBeaconIntervals = supportsExtendedSmartBeaconing && confirmed.smartBeaconMaximumInterval != nil
                aprsCallsign = confirmed.aprsCallsign
                aprsSSID = String(confirmed.aprsSSID)
                aprsSymbol = confirmed.aprsSymbol
                beaconMessage = confirmed.beaconMessage
                if channel != baseline.autoShareLocCh || kiss != baseline.kissEnabled {
                    try await radio.updateSettings {
                        if channel != baseline.autoShareLocCh { $0.autoShareLocCh = channel }
                        if kiss != baseline.kissEnabled { $0.kissEnabled = kiss }
                    }
                }
                guard session == radio.sessionID, radioManager.radioController === radio else { throw BLEError.notConnected }
                if let actual = radio.state?.settings {
                    generalBaseline = actual
                    beaconTransmitChannel = actual.autoShareLocCh
                    kissTNCEnabled = actual.kissEnabled
                }
                if supportsAPRSPath, aprsPath != savedPath {
                    let expected = ProtocolDecoder.decodeAPRSPath(ProtocolEncoder.encodeAPRSPath(aprsPath))
                    try await radio.setAPRSPath(expected)
                    guard session == radio.sessionID, radioManager.radioController === radio else { throw BLEError.notConnected }
                    let actual = try await radio.getAPRSPath()
                    guard session == radio.sessionID, radioManager.radioController === radio else { throw BLEError.notConnected }
                    guard actual.uppercased() == expected.uppercased() else {
                        throw BeaconSaveError.unconfirmed(["APRS Path"])
                    }
                    savedPath = actual
                    aprsPath = actual
                }
                saveFeedback = "Beacon readback verified."
            } catch {
                guard session == radio.sessionID, radioManager.radioController === radio else { return }
                saveFeedback = savedBeacon
                    ? "Beacon settings were verified. An additional setting could not be saved. \(error.localizedDescription)"
                    : error.localizedDescription
                saveFailed = true
            }
        }
    }

    private func setLocationSharing(_ enabled: Bool) {
        shouldShareLocation = enabled
        if enabled {
            if locationShareInterval == 0 { locationShareInterval = BeaconTimingPolicy.defaultInterval }
        } else {
            smartBeaconEnabled = false
            locationShareInterval = 0
        }
    }

    private var locationBeaconingFooter: String {
        if smartBeaconEnabled {
            return "Smart Beacon uses this value as its minimum interval. The radio stores it in 10-second steps."
        }
        return "Choose a fixed interval. Selecting Off stops periodic location sharing."
    }

    private var smartBeaconFooter: String {
        if supportsSmartBeaconIntervals {
            return "Smart Beacon adjusts timing based on movement. Minimum Interval is set in Location Beaconing; maximum is stored separately by the radio."
        }
        return "This firmware supports Smart Beacon on/off but does not report a separate maximum interval."
    }

    private let commonAPRSPaths = [
        "WIDE1-1,WIDE2-1",
        "WIDE1-1,WIDE2-2",
        "WIDE2-1",
        "WIDE2-2",
        "ARISS,SGATE,WIDE2-1"
    ]
}

#Preview {
    NavigationView {
        BeaconSettingsView()
            .environmentObject(RadioManager())
    }
}
