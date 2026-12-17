import SwiftUI
import FieldHTProtocol
import FieldHTAPRSUI

struct MacSettingsView: View {
    @Bindable var session: MacRadioSession
    let onConnect: () -> Void
    @State private var showBeacon = false
    @State private var showStartupText = false
    @State private var showCustomLocation = false
    var body: some View {
        if session.connected, session.settings != nil {
            Form {
                Section("Radio Setup") {
                    Toggle("Dual Watch", isOn: Binding(get: { session.dualWatch }, set: { value in
                        Task { await session.updateSettings { $0.doubleChannel = value ? 1 : 0 } }
                    }))
                    LabeledContent("Memory groups", value: "\(session.regionNames.count)")
                    LabeledContent("Firmware", value: "\(session.deviceInfo?.firmwareVersion ?? 0)")
                    if let info = session.deviceInfo, StartupText.supports(firmwareVersion: info.firmwareVersion) {
                        LabeledContent("Startup Text") {
                            Button("Edit…") { showStartupText = true }
                                .accessibilityLabel("Edit Startup Text")
                        }
                    }
                }
                Section("Audio") {
                    Picker("Built-In Mic Gain", selection: integer(\.micGain)) {
                        ForEach(RadioPresentation.micGainOptions) { Text($0.label).tag($0.value) }
                    }
                    if session.deviceInfo?.hasSpeaker == true {
                        Picker("Radio Speaker", selection: integer(\.localSpeaker)) {
                        ForEach(RadioPresentation.radioSpeakerChoices(current: session.settings?.localSpeaker ?? 0)) {
                            Text($0.label).tag($0.value)
                        }
                    }
                    }
                    Picker("Alarm Volume", selection: integer(\.reservedAlarmVolume)) {
                        ForEach(0...15, id: \.self) { Text("\($0)").tag($0) }
                    }
                    Toggle("Enable Bluetooth Mic", isOn: Binding(
                        get: { session.settings?.disableBluetoothMic == false },
                        set: { enabled in Task { await session.updateSettings { $0.disableBluetoothMic = !enabled } } }
                    ))
                    if session.showsNoiseReduction {
                        Toggle("AI Noise Reduction", isOn: boolean(\.noiseSuppressionEnabled))
                    }
                    Picker("Bluetooth Mic Gain", selection: integer(\.btMicGain)) {
                        ForEach(RadioPresentation.micGainOptions) { Text($0.label).tag($0.value) }
                    }
                    .help("Adjusts a Bluetooth microphone connected to the radio.")
                }
                Section("Transmission") {
                    Picker("Transmission Hold", selection: integer(\.txHoldTime)) {
                        ForEach(RadioPresentation.txHoldOptions) { Text($0.label).tag($0.value) }
                    }
                    Picker("Time-Out Timer", selection: integer(\.txTimeLimit)) {
                        ForEach(RadioPresentation.txLimitChoices(current: session.settings?.txTimeLimit ?? 0)) { Text($0.label).tag($0.value) }
                    }
                    Toggle("Tail Eliminator", isOn: boolean(\.tailElim))
                    Toggle("PTT Follow", isOn: boolean(\.adaptiveResponse))
                    Toggle("PTT Lock", isOn: boolean(\.pttLock))
                }
                Section("Power") {
                    Toggle("Auto Power On", isOn: boolean(\.autoPowerOn))
                    Toggle("Low Power Mode", isOn: boolean(\.powerSavingMode))
                    Picker("Auto Power Off", selection: integer(\.autoPowerOff)) {
                        ForEach(RadioPresentation.autoPowerOffOptions) { Text($0.label).tag($0.value) }
                    }
                }
                Section("Display") {
                    Picker("Radio Screen Timeout", selection: integer(\.screenTimeout)) {
                        ForEach(RadioPresentation.screenTimeoutChoices(current: session.settings?.screenTimeout ?? 0)) {
                            Text($0.label).tag($0.value)
                        }
                    }
                    Toggle("Imperial Units", isOn: boolean(\.imperialUnit))
                    Picker("Radio Time Zone", selection: integer(\.timeOffset)) {
                        ForEach(RadioPresentation.timeZoneChoices(current: session.settings?.timeOffset ?? 0)) {
                            Text($0.label).tag($0.value)
                        }
                    }
                }
                Section("Packet Radio") {
                    LabeledContent("APRS & Beacon") {
                        Button("Configure…") { showBeacon = true }
                            .accessibilityLabel("Configure APRS & Beacon")
                    }
                    Toggle("Enable KISS TNC", isOn: boolean(\.kissEnabled))
                    Toggle("Upload Sent KISS Messages", isOn: boolean(\.kissUploadTxMessage))
                    kissTiming("KISS TX Delay", key: \.kissTxDelay)
                    kissTiming("KISS TX Tail", key: \.kissTxTail)
                    Toggle("GPWPL Upload", isOn: boolean(\.gpwplUploadEnabled))
                }
                positioningAndWeather
                Section("Advanced") {
                    Toggle("Radio Audio Relay", isOn: boolean(\.autoRelayEn))
                        .help("Controls audio relay on the radio.")
                    Toggle("Keep Headset Connected", isOn: boolean(\.keepAghfpLink))
                    Toggle("Disable Key and Operation Tones", isOn: boolean(\.disTone))
                    Toggle("Pairing at Power On", isOn: boolean(\.pairingAtPowerOn))
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .sheet(isPresented: $showStartupText) {
                StartupTextEditor(read: session.readStartupText, saveWithColor: session.saveStartupText)
            }
            .sheet(isPresented: $showCustomLocation) {
                if let settings = session.settings {
                    CustomRadioLocationEditor(enabled: settings.useCustomLocation,
                                              location: RadioCustomLocation(settings: settings),
                                              save: session.saveCustomLocation)
                }
            }
            .sheet(isPresented: $showBeacon) { MacBeaconSettingsView(session: session) }
            .disabled(session.performingCommand || session.audio.transmitting || session.audio.preparing)
            .overlay(alignment: .topTrailing) {
                if session.performingCommand { ProgressView().controlSize(.small).padding() }
            }
        } else {
            ContentUnavailableView {
                Label("Radio Settings", systemImage: "gearshape")
            } description: {
                Text("Connect a radio to view and change its settings.")
            } actions: {
                Button("Connect Radio", action: onConnect).buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder
    private var positioningAndWeather: some View {
        if session.deviceInfo?.firmwareVersion == 147, let settings = session.settings {
            Section("Positioning") {
                LabeledContent("GPS") {
                    Menu(settings.gpsMode.rawValue) {
                        Button("On") { Task { await session.updateSettings { $0.setGPSOn(true) } } }
                        if session.canEditCustomLocation {
                            Button("Custom Location…") { showCustomLocation = true }
                        }
                        Button("Off") { Task { await session.updateSettings { $0.setGPSOn(false) } } }
                    }
                    .fixedSize()
                }
                if settings.gpsMode == .custom {
                    Text("The radio uses custom coordinates instead of a live GPS fix.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        if session.deviceInfo?.supportsNOAA == true, let settings = session.settings {
            Section("Weather") {
                Picker("Weather Mode", selection: integer(\.wxMode)) {
                    Text("Off").tag(0)
                    Text("Monitor").tag(1)
                    Text("Alert").tag(2)
                    if !(0...2).contains(settings.wxMode) {
                        Text("Current setting (\(settings.wxMode))").tag(settings.wxMode)
                    }
                }
                Picker("NOAA Channel", selection: integer(\.noaaCh)) {
                    let frequencies = FieldHTProtocol.Settings.weatherFrequenciesKHz
                    ForEach(frequencies.indices, id: \.self) { index in
                        let kHz = frequencies[index]
                        Text("WX\(index + 1) · \(kHz / 1000).\(kHz % 1000) MHz").tag(index)
                    }
                    if !frequencies.indices.contains(settings.noaaCh) {
                        Text("Current setting (\(settings.noaaCh))").tag(settings.noaaCh)
                    }
                }
            }
        }
    }

    private func kissTiming(_ title: String, key: WritableKeyPath<FieldHTProtocol.Settings, Int>) -> some View {
        Picker(title, selection: integer(key)) {
            ForEach(RadioPresentation.kissTimingChoices(current: session.settings?[keyPath: key] ?? 0), id: \.self) {
                Text(RadioPresentation.kissTimingLabel($0)).tag($0)
            }
        }
    }

    private func integer(_ keyPath: WritableKeyPath<FieldHTProtocol.Settings, Int>) -> Binding<Int> {
        Binding(get: { session.settings?[keyPath: keyPath] ?? 0 }, set: { value in
            Task { await session.updateSettings { $0[keyPath: keyPath] = value } }
        })
    }
    private func boolean(_ keyPath: WritableKeyPath<FieldHTProtocol.Settings, Bool>) -> Binding<Bool> {
        Binding(get: { session.settings?[keyPath: keyPath] ?? false }, set: { value in
            Task { await session.updateSettings { $0[keyPath: keyPath] = value } }
        })
    }
}
