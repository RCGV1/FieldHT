import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var radioManager: RadioManager
    @StateObject private var viewModel = SettingsViewModel()
    @State private var repeaterBookAPIToken = ""
    @State private var hasRepeaterBookToken = false
    @State private var repeaterBookTokenError: String?

    var body: some View {
        Group {
            if !radioManager.isConnected {
                NotConnectedView()
            } else if viewModel.isLoading {
                ProgressView("Loading settings...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewModel.settings != nil {
                settingsList
            } else if let error = viewModel.errorMessage {
                ContentUnavailableView(
                    "Unable to Load Settings",
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
            } else {
                ContentUnavailableView("Settings Unavailable", systemImage: "gearshape")
            }
        }
        .navigationTitle("Settings")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if viewModel.isSaving {
                    ProgressView()
                }
            }
        }
        .onChange(of: radioManager.isConnected) { _, isConnected in
            viewModel.setRadioController(isConnected ? radioManager.radioController : nil)
        }
        .onAppear {
            hasRepeaterBookToken = RepeaterBookCredential.load() != nil
            if radioManager.isConnected {
                viewModel.setRadioController(radioManager.radioController)
            }
        }
    }

    private var settingsList: some View {
        Form {
            Section {
                NavigationLink {
                    RadioSetupSettingsView(viewModel: viewModel)
                } label: {
                    Label("Radio Setup", systemImage: "gearshape.2")
                }

                if let radio = radioManager.radioController,
                   StartupText.supports(firmwareVersion: radio.deviceInfo.firmwareVersion) {
                    NavigationLink {
                        StartupTextEditor(read: radio.readStartupText, saveWithColor: radio.saveStartupText)
                    } label: {
                        Label("Startup Text", systemImage: "text.alignleft")
                    }
                }

                NavigationLink {
                    AudioSettingsView(viewModel: viewModel)
                } label: {
                    Label("Audio", systemImage: "speaker.wave.2")
                }

                NavigationLink {
                    TransmissionSettingsView(viewModel: viewModel)
                } label: {
                    Label("Transmission", systemImage: "antenna.radiowaves.left.and.right")
                }

                NavigationLink {
                    PowerSettingsView(viewModel: viewModel)
                } label: {
                    Label("Power", systemImage: "bolt")
                }

                NavigationLink {
                    DisplaySettingsView(viewModel: viewModel)
                } label: {
                    Label("Display", systemImage: "display")
                }

                NavigationLink {
                    AdvancedSettingsView(viewModel: viewModel)
                } label: {
                    Label("Advanced", systemImage: "wrench.and.screwdriver")
                }
            }

            Section {
                SecureField("API token", text: $repeaterBookAPIToken)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Button("Save RepeaterBook Token") {
                    guard RepeaterBookCredential.normalized(repeaterBookAPIToken) != nil else {
                        repeaterBookTokenError = "Enter a personal RepeaterBook token issued for FieldHT."
                        return
                    }
                    guard RepeaterBookCredential.save(repeaterBookAPIToken) else {
                        repeaterBookTokenError = "The token could not be saved to the Keychain."
                        return
                    }
                    hasRepeaterBookToken = true
                    repeaterBookAPIToken = ""
                    repeaterBookTokenError = nil
                }
                .disabled(repeaterBookAPIToken.isEmpty)

                if hasRepeaterBookToken {
                    Button(role: .destructive) {
                        if RepeaterBookCredential.clear() {
                            hasRepeaterBookToken = false
                            repeaterBookTokenError = nil
                        } else {
                            repeaterBookTokenError = "The token could not be removed from the Keychain."
                        }
                    } label: {
                        Label("Clear Saved Token", systemImage: "trash")
                    }
                }
                if let repeaterBookTokenError {
                    Text(repeaterBookTokenError).foregroundStyle(.red)
                }

                Link(destination: URL(string: "https://www.repeaterbook.com/user/api_apps.php")!) {
                    Label("Manage RepeaterBook API Tokens", systemImage: "key")
                }
            } header: {
                Label("RepeaterBook", systemImage: "antenna.radiowaves.left.and.right")
            } footer: {
                Text("Online lookup requires a personal token issued specifically for FieldHT by RepeaterBook. You can also import a CHIRP CSV using Find Repeaters in Channels.")
            }
        }
        .disabled(viewModel.isSaving)
    }
}

private struct RadioSetupSettingsView: View {
    @EnvironmentObject private var radioManager: RadioManager
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        Form {
            Section {
                if let radioController = radioManager.radioController {
                    NavigationLink {
                        RadioToolsView(controller: radioController)
                    } label: {
                        Label("Radio Tools", systemImage: "wrench.adjustable")
                    }

                    NavigationLink {
                        RadioControlCustomizationView()
                    } label: {
                        Label("Customize Radio Control", systemImage: "rectangle.3.group")
                    }

                    NavigationLink {
                        PFSettingsView(radioController: radioController, viewModel: viewModel)
                    } label: {
                        Label("Programmable Buttons", systemImage: "button.vertical.left.press")
                    }

                    NavigationLink {
                        BeaconSettingsView()
                            .environmentObject(radioManager)
                    } label: {
                        Label("APRS Settings", systemImage: "location.fill")
                    }

                    NavigationLink {
                        ScanSettingsView()
                            .environmentObject(radioManager)
                    } label: {
                        Label("Scan", systemImage: "dot.radiowaves.left.and.right")
                    }
                }
            } header: {
                Text("Radio Setup")
            }

            Section("Positioning") {
                Picker("Positioning System", selection: settingBinding(\.positioningSystem, update: viewModel.updatePositioningSystem)) {
                    Text("GPS").tag(0)
                    Text("GLONASS").tag(1)
                    Text("Beidou").tag(2)
                    Text("GPS + GLONASS").tag(3)
                }
            }

            if radioManager.radioController?.deviceInfo.supportsNOAA == true {
                Section("Weather") {
                    Picker("Weather Mode", selection: settingBinding(\.wxMode, update: viewModel.updateWxMode)) {
                        Text("Off").tag(0)
                        Text("Monitor").tag(1)
                        Text("Alert").tag(2)
                    }
                    Picker("NOAA Channel", selection: settingBinding(\.noaaCh, update: viewModel.updateNoaaCh)) {
                        ForEach(0..<10) { channel in
                            Text("NOAA \(channel + 1)").tag(channel)
                        }
                    }
                }
            }
        }
        .navigationTitle("Radio Setup")
    }

    private func settingBinding(_ keyPath: KeyPath<Settings, Int>, update: @escaping (Int) -> Void) -> Binding<Int> {
        Binding(get: { viewModel.settings?[keyPath: keyPath] ?? 0 }, set: update)
    }
}

private struct AudioSettingsView: View {
    @EnvironmentObject private var radioManager: RadioManager
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Squelch", systemImage: "speaker.wave.2")
                        Spacer()
                        Text("\(viewModel.settings?.squelchLevel ?? 0)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(viewModel.settings?.squelchLevel ?? 0) },
                            set: { viewModel.updateSquelchLevel(Int($0)) }
                        ),
                        in: 0...9,
                        step: 1
                    )
                }

                Picker("Built-In Mic Gain", selection: Binding(get: { viewModel.settings?.micGain ?? 0 }, set: viewModel.updateMicGain)) {
                    ForEach(RadioPresentation.micGainOptions) { option in
                        Text(option.label).tag(option.value)
                    }
                }

                Picker("Radio Speaker", selection: Binding(get: { viewModel.settings?.localSpeaker ?? 0 }, set: viewModel.updateLocalSpeaker)) {
                    ForEach(RadioPresentation.radioSpeakerChoices(current: viewModel.settings?.localSpeaker ?? 0)) { option in
                        Text(option.label).tag(option.value)
                    }
                }

                Toggle("Enable Bluetooth Mic", isOn: Binding(
                    get: { viewModel.settings?.disableBluetoothMic == false },
                    set: { viewModel.updateDisableBluetoothMic(!$0) }
                ))
                if viewModel.showsNoiseReduction {
                    Toggle("AI Noise Reduction", isOn: Binding(
                        get: { viewModel.settings?.noiseSuppressionEnabled ?? false },
                        set: viewModel.updateNoiseSuppressionEnabled
                    ))
                }
            } header: {
                Text("Radio Audio")
            } footer: {
                Text("Built-in mic gain adjusts the radio’s own microphone. Bluetooth mic gain is under Speaker Mic & BT Audio when a headset is connected.")
            }

            if hasSpeakerMicControls {
                Section {
                    NavigationLink {
                        SpeakerMicView(viewModel: viewModel)
                            .environmentObject(radioManager)
                    } label: {
                        Label("Speaker Mic & BT Audio", systemImage: "mic.badge.plus")
                    }
                } footer: {
                    Text("Speaker-mic routing, battery, and Bluetooth audio controls are kept with the accessory.")
                }
            }
        }
        .navigationTitle("Audio")
    }

    private var hasSpeakerMicControls: Bool {
        radioManager.supportsSpeakerMicAccessory || radioManager.isBluetoothAudioConnected || radioManager.speakerMicController != nil || radioManager.lastSpeakerMicDeviceUUID != nil
    }
}

private struct TransmissionSettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        Form {
            Section {
                Picker("Transmission Hold", selection: Binding(get: { viewModel.settings?.txHoldTime ?? 0 }, set: viewModel.updateTxHoldTime)) {
                    ForEach(RadioPresentation.txHoldOptions) { option in
                        Text(option.label).tag(option.value)
                    }
                }

                Picker("Time-Out Timer", selection: Binding(get: { viewModel.settings?.txTimeLimit ?? 0 }, set: viewModel.updateTxTimeLimit)) {
                    ForEach(RadioPresentation.txLimitChoices(current: viewModel.settings?.txTimeLimit ?? 0)) { option in
                        Text(option.label).tag(option.value)
                    }
                }

                Toggle("Tail Eliminator", isOn: Binding(get: { viewModel.settings?.tailElim ?? false }, set: viewModel.updateTailElim))
                Toggle("PTT Lock", isOn: Binding(get: { viewModel.settings?.pttLock ?? false }, set: viewModel.updatePttLock))
                Toggle("Dual Watch", isOn: Binding(get: { viewModel.isDualWatchOn }, set: viewModel.setDualWatch))
            } header: {
                Text("Transmission")
            } footer: {
                Text("Transmission Hold keeps the transmitter active briefly after PTT release. Time-Out Timer limits continuous transmission.")
            }

            Section {
                Toggle("Enable VOX", isOn: Binding(get: { viewModel.settings?.voxEnabled ?? false }, set: viewModel.updateVoxEnabled))

                Picker("Sensitivity", selection: Binding(get: { viewModel.settings?.voxLevel ?? 0 }, set: viewModel.updateVoxLevel)) {
                    ForEach(0...7, id: \.self) { value in
                        Text("Level \(value + 1)").tag(value)
                    }
                }
                .disabled(!(viewModel.settings?.voxEnabled ?? false))

                Picker("Release Delay", selection: Binding(get: { viewModel.settings?.voxDelay ?? 0 }, set: viewModel.updateVoxDelay)) {
                    ForEach(RadioPresentation.voxDelayChoices(current: viewModel.settings?.voxDelay ?? 0)) { option in
                        Text(option.label).tag(option.value)
                    }
                }
                .disabled(!(viewModel.settings?.voxEnabled ?? false))

            } header: {
                Text("VOX")
            } footer: {
                Text("VOX starts transmission when the selected microphone detects sound. Release Delay is how long it waits after the sound stops.")
            }
        }
        .navigationTitle("Transmission")
    }
}

private struct PowerSettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        Form {
            Section {
                Toggle("Auto Power On", isOn: Binding(get: { viewModel.settings?.autoPowerOn ?? false }, set: viewModel.updateAutoPowerOn))

                Picker("Auto Power Off", selection: Binding(get: { viewModel.settings?.autoPowerOff ?? 0 }, set: viewModel.updateAutoPowerOff)) {
                    ForEach(RadioPresentation.autoPowerOffOptions) { option in
                        Text(option.label).tag(option.value)
                    }
                }

                Toggle("Low Power Mode", isOn: Binding(get: { viewModel.settings?.powerSavingMode ?? false }, set: viewModel.updatePowerSavingMode))
            }
        }
        .navigationTitle("Power")
    }
}

private struct DisplaySettingsView: View {
    @AppStorage("FieldHT.appLanguage") private var appLanguage = "system"
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        Form {
            Section("Radio Display") {
                Picker("Radio Screen Timeout", selection: Binding(get: { viewModel.settings?.screenTimeout ?? Settings.alwaysOnScreenTimeout }, set: viewModel.updateScreenTimeout)) {
                    ForEach(RadioPresentation.screenTimeoutChoices(current: viewModel.settings?.screenTimeout ?? Settings.alwaysOnScreenTimeout)) { option in
                        Text(option.label).tag(option.value)
                    }
                }

                Toggle("Imperial Units", isOn: Binding(get: { viewModel.settings?.imperialUnit ?? false }, set: viewModel.updateImperialUnit))

                Picker("Radio Time Zone", selection: Binding(get: { viewModel.settings?.timeOffset ?? 24 }, set: viewModel.updateTimeOffset)) {
                    ForEach(RadioPresentation.timeZoneChoices(current: viewModel.settings?.timeOffset ?? 24)) { option in
                        Text(option.label).tag(option.value)
                    }
                }
            }

            Section {
                Picker("Language", selection: $appLanguage) {
                    Text("System").tag("system")
                    Text("English").tag("en")
                }
            } header: {
                Text("App Appearance")
            }
        }
        .navigationTitle("Display")
    }

}

private struct AdvancedSettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        Form {
            Section {
                Toggle("Audio Relay", isOn: Binding(get: { viewModel.settings?.autoRelayEn ?? false }, set: viewModel.updateAutoRelayEn))
                    .disabled(viewModel.isSaving || viewModel.settings == nil)
                Text("Changes the radio's Audio Relay setting. It does not connect phone audio or a Bluetooth microphone.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Toggle("Keep Headset Connected", isOn: Binding(get: { viewModel.settings?.keepAghfpLink ?? false }, set: viewModel.updateKeepAghfpLink))
                Toggle("Disable Key and Operation Tones", isOn: Binding(get: { viewModel.settings?.disTone ?? false }, set: viewModel.updateDisTone))
                Toggle("Use Freq Range 2", isOn: Binding(get: { viewModel.settings?.useFreqRange2 ?? false }, set: viewModel.updateUseFreqRange2))
                Toggle("Signaling Preamble", isOn: Binding(get: { viewModel.settings?.leadingSyncBitEn ?? false }, set: viewModel.updateLeadingSyncBitEn))
                Toggle("Pairing at Power On", isOn: Binding(get: { viewModel.settings?.pairingAtPowerOn ?? false }, set: viewModel.updatePairingAtPowerOn))
                Toggle("Disable Digital Mute", isOn: Binding(get: { viewModel.settings?.disDigitalMute ?? false }, set: viewModel.updateDisDigitalMute))
                Toggle("Signaling ECC", isOn: Binding(get: { viewModel.settings?.signalingEccEn ?? false }, set: viewModel.updateSignalingEccEn))
                Toggle("Channel Data Lock", isOn: Binding(get: { viewModel.settings?.chDataLock ?? false }, set: viewModel.updateChDataLock))
            } footer: {
                Text("Advanced options use radio firmware settings. Change them only when you know the behavior needed for your system.")
            }
        }
        .navigationTitle("Advanced")
    }
}

#Preview {
    NavigationStack {
        SettingsView()
            .environmentObject(RadioManager())
    }
}
