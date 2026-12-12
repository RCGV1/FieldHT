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
                    Picker("Radio Mic Gain", selection: integer(\.micGain)) {
                        ForEach(RadioPresentation.micGainOptions) { Text($0.label).tag($0.value) }
                    }
                    Picker("Local Speaker", selection: integer(\.localSpeaker)) {
                        Text("Internal").tag(0); Text("External").tag(1); Text("Both").tag(2)
                    }
                }
                Section("Transmission") {
                    Picker("Transmission Hold", selection: integer(\.txHoldTime)) {
                        ForEach(RadioPresentation.txHoldOptions) { Text($0.label).tag($0.value) }
                    }
                    Picker("Time-Out Timer", selection: integer(\.txTimeLimit)) {
                        ForEach(RadioPresentation.txLimitOptions) { Text($0.label).tag($0.value) }
                    }
                    Toggle("Tail Eliminator", isOn: boolean(\.tailElim))
                    Toggle("PTT Lock", isOn: boolean(\.pttLock))
                }
                Section("Power") {
                    Toggle("Auto Power On", isOn: boolean(\.autoPowerOn))
                    Toggle("Power Saving", isOn: boolean(\.powerSavingMode))
                    Picker("Auto Power Off", selection: integer(\.autoPowerOff)) {
                        Text("Off").tag(0)
                        ForEach(1...7, id: \.self) { Text("Level \($0)").tag($0) }
                    }
                }
                Section("Display") {
                    Picker("Radio Screen Timeout", selection: integer(\.screenTimeout)) {
                        ForEach(RadioPresentation.screenTimeoutOptions) { Text($0.label).tag($0.value) }
                        if let value = session.settings?.screenTimeout,
                           !RadioPresentation.screenTimeoutOptions.contains(where: { $0.value == value }) {
                            Text("Current setting (\(value))").tag(value)
                        }
                    }
                    Toggle("Imperial Units", isOn: boolean(\.imperialUnit))
                    Picker("Radio Time Zone", selection: integer(\.timeOffset)) {
                        ForEach(-12...14, id: \.self) { offset in
                            Text(offset == 0 ? "UTC" : "UTC\(offset > 0 ? "+" : "")\(offset)").tag(offset & 0x3f)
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
                StartupTextEditor(read: session.readStartupText, save: session.saveStartupText)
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
