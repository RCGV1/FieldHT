import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var radioManager: RadioManager
    @StateObject private var viewModel = SettingsViewModel()
    @State private var hasRepeaterBookToken = false

    var body: some View {
        Form {
            if radioManager.isConnected, viewModel.settings != nil {
                radioSettings
                    .disabled(viewModel.isSaving)
            } else {
                Section {
                    Label("Connect a radio to change its settings.", systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
            }

            Section("Services") {
                NavigationLink {
                    RepeaterBookSettingsView(hasToken: $hasRepeaterBookToken)
                } label: {
                    LabeledContent {
                        Text(hasRepeaterBookToken ? "Token Saved" : "Set Up")
                    } label: {
                        Label("RepeaterBook", systemImage: "antenna.radiowaves.left.and.right")
                    }
                }
            }

            Section {
                Link(destination: URL(string: "https://github.com/RCGV1/FieldHT")!) {
                    Label("FieldHT on GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                Link(destination: URL(string: "https://github.com/RCGV1/FieldHT/issues/new")!) {
                    Label("Have an Issue?", systemImage: "bubble.left.and.exclamationmark.bubble.right")
                }
            } header: {
                Text("Support")
            } footer: {
                Text("GitHub issues are public. Leave out private details like coordinates and access tokens.")
            }
        }
        .navigationTitle("Settings")
        .alert("Settings Couldn’t Be Saved", isPresented: Binding(
            get: { viewModel.settings != nil && viewModel.errorMessage != nil && !viewModel.isSaving },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if viewModel.isSaving {
                    ProgressView()
                }
            }
        }
        .onChange(of: radioManager.isConnected ? radioManager.radioController?.sessionID : nil, initial: true) {
            viewModel.setRadioController(radioManager.isConnected ? radioManager.radioController : nil)
        }
        .onAppear { hasRepeaterBookToken = RepeaterBookCredential.load() != nil }
    }

    private var radioSettings: some View {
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
    }
}

struct RepeaterBookSettingsView: View {
    @Binding var hasToken: Bool
    @State private var draft = ""
    @State private var replacing = false
    @State private var confirmRemoval = false
    @State private var error: String?
    @FocusState private var editing: Bool

    var body: some View {
        Form {
            Section {
                if hasToken {
                    Label("Token Saved in Keychain", systemImage: "checkmark.circle.fill")
                        .labelStyle(.titleAndIcon)
                }
                Link(destination: URL(string: "https://www.repeaterbook.com/user/api_apps.php")!) {
                    Label(hasToken ? "Manage Tokens on RepeaterBook" : "Get a Token on RepeaterBook",
                          systemImage: "arrow.up.right.square")
                }
            } footer: {
                if !hasToken || replacing {
                    Text("Sign in to RepeaterBook and copy the personal API token issued for FieldHT.")
                }
            }

            if !hasToken || replacing {
                Section {
                    SecureField("Paste token here", text: $draft)
                        .focused($editing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit { save() }
                        .onChange(of: draft) { error = nil }
                    Button(replacing ? "Save New Token" : "Save Token", action: save)
                        .disabled(RepeaterBookCredential.normalized(draft) == nil)
                    if replacing {
                        Button("Cancel", role: .cancel) { reset() }
                    }
                } header: {
                    Text(replacing ? "New API Token" : "API Token")
                } footer: {
                    if !draft.isEmpty && RepeaterBookCredential.normalized(draft) == nil {
                        Text("Paste the entire token starting with rbuapp_ without spaces inside it.")
                    } else {
                        Text("Stored in Keychain on this device. RepeaterBook checks the token when you look up a callsign.")
                    }
                }
            } else {
                Section {
                    Button("Replace Token") { replacing = true; editing = true }
                    Button("Remove Token", role: .destructive) { confirmRemoval = true }
                        .confirmationDialog("Remove this token from Keychain?", isPresented: $confirmRemoval,
                                            titleVisibility: .visible) {
                            Button("Remove Token", role: .destructive) {
                                guard RepeaterBookCredential.clear() else {
                                    error = "Couldn’t remove the token from Keychain."
                                    return
                                }
                                hasToken = false
                                reset()
                            }
                        }
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            Section("Look Up a Repeater") {
                Label("Open a channel and enter a callsign like W1AW in its name.", systemImage: "1.circle")
                Label("Tap Look Up to send the callsign to RepeaterBook.", systemImage: "2.circle")
                Label("Choose a match, review the frequencies and tones, then tap Save.", systemImage: "3.circle")
            }
            .font(.subheadline)
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("RepeaterBook")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func save() {
        guard let token = RepeaterBookCredential.normalized(draft) else { return }
        guard RepeaterBookCredential.save(token) else {
            error = "Couldn’t save the token in Keychain."
            return
        }
        hasToken = true
        reset()
    }

    private func reset() {
        editing = false
        replacing = false
        draft = ""
        error = nil
    }
}

private struct RadioSetupSettingsView: View {
    @EnvironmentObject private var radioManager: RadioManager
    @ObservedObject var viewModel: SettingsViewModel

    @State private var showCustomLocation = false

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

            if radioManager.radioController?.deviceInfo.firmwareVersion == 147, let settings = viewModel.settings {
                Section("Positioning") {
                    Menu {
                        Button("On") { viewModel.updateGPSOn(true) }
                        if viewModel.canEditCustomLocation {
                            Button("Custom Location…") { showCustomLocation = true }
                        }
                        Button("Off") { viewModel.updateGPSOn(false) }
                    } label: {
                        LabeledContent("GPS", value: settings.gpsMode.rawValue)
                    }
                    .disabled(viewModel.isSaving)
                    if settings.gpsMode == .custom {
                        Text("The radio uses custom coordinates instead of a live GPS fix.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } else {
                Section("Positioning") {
                    Picker("Positioning System", selection: settingBinding(\.positioningSystem, update: viewModel.updatePositioningSystem)) {
                        Text("GPS").tag(0)
                        Text("GLONASS").tag(1)
                        Text("Beidou").tag(2)
                        Text("GPS + GLONASS").tag(3)
                    }
                }
            }

            if radioManager.radioController?.deviceInfo.supportsNOAA == true {
                Section("Weather") {
                    Picker("Weather Mode", selection: settingBinding(\.wxMode, update: viewModel.updateWxMode)) {
                        Text("Off").tag(0)
                        Text("Monitor").tag(1)
                        Text("Alert").tag(2)
                        if let current = viewModel.settings?.wxMode, !(0...2).contains(current) {
                            Text("Current setting (\(current))").tag(current)
                        }
                    }
                    Picker("NOAA Channel", selection: settingBinding(\.noaaCh, update: viewModel.updateNoaaCh)) {
                        ForEach(Settings.weatherFrequenciesKHz.indices, id: \.self) { channel in
                            let kHz = Settings.weatherFrequenciesKHz[channel]
                            Text("WX\(channel + 1) · \(kHz / 1000).\(kHz % 1000) MHz").tag(channel)
                        }
                        if let current = viewModel.settings?.noaaCh, !Settings.weatherFrequenciesKHz.indices.contains(current) {
                            Text("Current setting (\(current))").tag(current)
                        }
                    }
                }
            }
        }
        .navigationTitle("Radio Setup")
        .sheet(isPresented: $showCustomLocation) {
            if let settings = viewModel.settings {
                CustomRadioLocationEditor(enabled: settings.useCustomLocation,
                                          location: RadioCustomLocation(settings: settings),
                                          save: viewModel.saveCustomLocation)
            }
        }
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

                if radioManager.radioController?.deviceInfo.hasSpeaker == true {
                    Picker("Radio Speaker", selection: Binding(get: { viewModel.settings?.localSpeaker ?? 0 }, set: viewModel.updateLocalSpeaker)) {
                    ForEach(RadioPresentation.radioSpeakerChoices(current: viewModel.settings?.localSpeaker ?? 0)) { option in
                        Text(option.label).tag(option.value)
                    }
                }

                }

                Picker("Alarm Volume", selection: radioSetting(viewModel, \.reservedAlarmVolume, default: 0)) {
                    ForEach(0...15, id: \.self) { Text("\($0)").tag($0) }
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
                Toggle("PTT Follow", isOn: Binding(get: { viewModel.settings?.adaptiveResponse ?? false }, set: viewModel.updateAdaptiveResponse))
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

private func radioSetting<Value>(
    _ viewModel: SettingsViewModel, _ key: WritableKeyPath<Settings, Value>, default fallback: Value
) -> Binding<Value> {
    Binding(get: { viewModel.settings?[keyPath: key] ?? fallback }, set: { value in
        guard var settings = viewModel.settings else { return }
        settings[keyPath: key] = value
        viewModel.updateSettings(settings)
    })
}

private struct AdvancedSettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel
    @State private var showCustomLocation = false

    var body: some View {
        Form {
            Section("Packet Radio") {
                Toggle("Enable KISS TNC", isOn: radioSetting(viewModel, \.kissEnabled, default: false))
                Toggle("Upload Sent KISS Messages", isOn: radioSetting(viewModel, \.kissUploadTxMessage, default: false))
                kissTiming("KISS TX Delay", key: \.kissTxDelay)
                kissTiming("KISS TX Tail", key: \.kissTxTail)
                Toggle("GPWPL Upload", isOn: radioSetting(viewModel, \.gpwplUploadEnabled, default: false))
                if viewModel.canEditCustomLocation {
                    Button("Custom Radio Location…") { showCustomLocation = true }
                }
            }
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
        .sheet(isPresented: $showCustomLocation) {
            if let settings = viewModel.settings {
                CustomRadioLocationEditor(enabled: settings.useCustomLocation,
                                          location: RadioCustomLocation(settings: settings),
                                          save: viewModel.saveCustomLocation)
            }
        }
    }

    private func kissTiming(_ title: String, key: WritableKeyPath<Settings, Int>) -> some View {
        Picker(title, selection: radioSetting(viewModel, key, default: 0)) {
            ForEach(RadioPresentation.kissTimingChoices(current: viewModel.settings?[keyPath: key] ?? 0), id: \.self) {
                Text(RadioPresentation.kissTimingLabel($0)).tag($0)
            }
        }
    }
}

#Preview {
    NavigationStack {
        SettingsView()
            .environmentObject(RadioManager())
    }
}
