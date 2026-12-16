import SwiftUI
import FieldHTProtocol
import FieldHTAPRSUI

struct MacSettingsView: View {
    @Bindable var session: MacRadioSession
    let onConnect: () -> Void
    @State private var showBeacon = false
    @State private var showStartupText = false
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
                    Picker("Radio Speaker", selection: integer(\.localSpeaker)) {
                        ForEach(RadioPresentation.radioSpeakerChoices(current: session.settings?.localSpeaker ?? 0)) {
                            Text($0.label).tag($0.value)
                        }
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
                }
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
