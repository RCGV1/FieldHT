import SwiftUI
import FieldHTProtocol
import FieldHTAPRSUI

struct MacBeaconSettingsView: View {
    let session: MacRadioSession
    @Environment(\.dismiss) private var dismiss
    @State private var draft: BeaconSettings?
    @State private var ssid = ""
    @State private var interval = ""
    @State private var baseline: BeaconSettings?
    @State private var busy = false
    @State private var feedback: String?
    @State private var failed = false

    private var firmwareVersion: Int { session.deviceInfo?.firmwareVersion ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("APRS & Beacon").font(.title2.bold()).padding([.horizontal, .top], 20)
            if let beacon = Binding($draft) {
                Form {
                    Section("Identity") {
                        Picker("Packet Format", selection: beacon.packetFormat) {
                            ForEach(PacketFormat.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        if beacon.wrappedValue.packetFormat == .aprs {
                            TextField("Callsign", text: beacon.aprsCallsign)
                            TextField("SSID (0–15)", text: $ssid)
                            APRSSymbolRow(selectedCode: beacon.aprsSymbol.wrappedValue) {
                                beacon.aprsSymbol.wrappedValue = $0.code
                            }
                            TextField("Icon Code", text: beacon.aprsSymbol)
                            if firmwareVersion >= 135 {
                                Toggle("Enable Mic-E", isOn: beacon.micEEnabled)
                                if let type = beacon.wrappedValue.micEType {
                                    Picker("Mic-E Type", selection: beacon.micEType) {
                                        ForEach(0...14, id: \.self) { Text(BeaconSettings.micETypeLabel($0, firmwareVersion: firmwareVersion)).tag(Optional($0)) }
                                        if type > 14 { Text("Current setting (\(type))").tag(Optional(type)) }
                                    }
                                }
                            }
                        }
                    }
                    Section("Beacon") {
                        TextField("Message", text: beacon.beaconMessage)
                        TextField("Interval (seconds)", text: $interval)
                        Toggle("Share Location", isOn: Binding(get: { beacon.shouldShareLocation.wrappedValue }, set: { enabled in
                            beacon.shouldShareLocation.wrappedValue = enabled
                            if !enabled {
                                beacon.smartBeaconEnabled.wrappedValue = false
                                interval = "0"
                            } else if interval == "0" {
                                interval = "300"
                            }
                        }))
                        if beacon.packetFormat.wrappedValue == .aprs, session.deviceInfo?.supportsSmartBeacon == true {
                            Toggle("Smart Beacon", isOn: Binding(get: { beacon.smartBeaconEnabled.wrappedValue }, set: { enabled in
                                beacon.smartBeaconEnabled.wrappedValue = enabled
                                if enabled {
                                    beacon.shouldShareLocation.wrappedValue = true
                                    if interval == "0" { interval = "300" }
                                }
                            }))
                            if firmwareVersion >= 146, let maximum = beacon.smartBeaconMaximumInterval.wrappedValue {
                                Picker("Maximum Interval", selection: beacon.smartBeaconMaximumInterval) {
                                    if maximum == 0 { Text("30 minutes (default)").tag(Optional(0)) }
                                    ForEach(1...30, id: \.self) { Text("\($0) min").tag(Optional($0)) }
                                    if maximum > 30 { Text("Current setting (\(maximum))").tag(Optional(maximum)) }
                                }
                            }
                        }
                        Toggle("Include Battery Voltage", isOn: beacon.sendPwrVoltage)
                        Picker("PTT Release", selection: Binding(
                            get: { beacon.wrappedValue.pttReleaseMode },
                            set: { mode in
                                guard let mode else { return }
                                beacon.wrappedValue.setPTTReleaseMode(mode)
                            }
                        )) {
                            if beacon.wrappedValue.pttReleaseMode == nil { Text("Custom").tag(nil as PTTReleaseMode?) }
                            ForEach(PTTReleaseMode.choices(firmwareVersion: firmwareVersion, current: beacon.wrappedValue.pttReleaseMode), id: \.self) { mode in
                                Text(mode.rawValue).tag(Optional(mode))
                            }
                        }
                    }
                }
                .formStyle(.grouped)
                .disabled(busy)
            } else if busy {
                ProgressView("Reading beacon settings…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
            if let feedback {
                Text(feedback)
                    .foregroundStyle(failed ? Color.red : .secondary)
                    .accessibilityIdentifier("mac-beacon-feedback")
                    .padding(.horizontal, 20)
            }
            HStack {
                Button("Reload from Radio") { Task { await load() } }.disabled(busy || !session.connected)
                Spacer()
                Button("Done") { dismiss() }.disabled(busy)
                Button("Save and Verify") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || draft == nil || !session.connected)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 540, height: 570)
        .task { await load() }
        .interactiveDismissDisabled(busy)
    }

    private func load() async {
        busy = true
        defer { busy = false }
        feedback = nil
        do {
            updateDraft(try await session.readBeaconSettings())
        } catch { showError(error) }
    }

    private func save() async {
        guard var draft, let baseline, !busy else { return }
        guard let seconds = Int(interval) else {
            showError(BeaconSaveError.invalid("Enter the beacon interval in whole seconds."))
            return
        }
        if draft.locationShareInterval != seconds && seconds == 0 {
            draft.shouldShareLocation = false
            draft.smartBeaconEnabled = false
        }
        draft.locationShareInterval = seconds
        if draft.packetFormat != .aprs, draft.packetFormat != baseline.packetFormat {
            draft.smartBeaconEnabled = false
        }
        if draft.packetFormat == .aprs {
            guard let ssid = Int(ssid), (0...15).contains(ssid) else {
                showError(BeaconSaveError.invalid("Enter an SSID from 0 to 15."))
                return
            }
            draft.aprsSSID = ssid
        }
        busy = true
        defer { busy = false }
        do {
            updateDraft(try await session.saveBeaconSettings(draft, from: baseline))
            failed = false
            feedback = "Beacon readback verified."
        } catch { showError(error) }
    }

    private func updateDraft(_ settings: BeaconSettings) {
        draft = settings
        baseline = settings
        ssid = String(settings.aprsSSID)
        interval = String(settings.locationShareInterval)
    }

    private func showError(_ error: Error) {
        failed = true
        feedback = error.localizedDescription
    }
}
