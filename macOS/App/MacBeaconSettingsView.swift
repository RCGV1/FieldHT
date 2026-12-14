import SwiftUI
import FieldHTProtocol
import FieldHTAPRSUI

struct MacBeaconSettingsView: View {
    let session: MacRadioSession
    @Environment(\.dismiss) private var dismiss
    @State private var draft: BeaconSettings?
    @State private var ssid = ""
    @State private var interval = ""
    @State private var busy = false
    @State private var feedback: String?
    @State private var failed = false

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
                        }
                    }
                    Section("Beacon") {
                        TextField("Message", text: beacon.beaconMessage)
                        TextField("Interval (seconds)", text: $interval)
                        Toggle("Share Location", isOn: beacon.shouldShareLocation)
                        Toggle("Include Battery Voltage", isOn: beacon.sendPwrVoltage)
                        Picker("PTT Release", selection: Binding(
                            get: { beacon.wrappedValue.pttReleaseMode },
                            set: { mode in
                                guard let mode else { return }
                                beacon.wrappedValue.setPTTReleaseMode(mode)
                            }
                        )) {
                            if beacon.wrappedValue.pttReleaseMode == nil { Text("Custom").tag(nil as PTTReleaseMode?) }
                            ForEach(PTTReleaseMode.allCases, id: \.self) { mode in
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
        guard var draft, !busy else { return }
        guard let seconds = Int(interval) else {
            showError(BeaconSaveError.invalid("Enter the beacon interval in whole seconds."))
            return
        }
        draft.locationShareInterval = seconds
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
            updateDraft(try await session.saveBeaconSettings(draft))
            failed = false
            feedback = "Beacon readback verified."
        } catch { showError(error) }
    }

    private func updateDraft(_ settings: BeaconSettings) {
        draft = settings
        ssid = String(settings.aprsSSID)
        interval = String(settings.locationShareInterval)
    }

    private func showError(_ error: Error) {
        failed = true
        feedback = error.localizedDescription
    }
}
