import AppKit
import SwiftUI

@MainActor @Observable
final class MacFirmwareSelection {
    static let shared = MacFirmwareSelection()

    var prepared: PreparedMacFirmware?
    var officialRadioAddress: String?
    var savedRadioAddress: String?
    var selectedRadioAddress = ""
}

struct MacFirmwareUpdateView: View {
    @Bindable var session: MacRadioSession
    @State private var source = MacFirmwareImageSource()
    @State private var selection = MacFirmwareSelection.shared
    @State private var loading = false
    @State private var localError: String?
    @State private var confirmingStage = false
    @State private var confirmingActivation = false
    @State private var confirmingFinalization = false
    @State private var operation: Task<Void, Never>?

    private var selectedRadio: PairedRadio? {
        if let paired = session.radios.first(where: { $0.id == selection.selectedRadioAddress }) {
            return paired
        }
        guard selection.selectedRadioAddress == selection.savedRadioAddress,
              !selection.selectedRadioAddress.isEmpty else { return nil }
        return PairedRadio(id: selection.selectedRadioAddress, name: "Saved UV-Pro", hasAudioService: false)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                MacPanel {
                    Label("Firmware updater", systemImage: "cpu").font(.title2.bold())
                    Text("Use the official release for the connected product, or inspect a custom Benshi .bin image. Transfer runs over the Mac's Bluetooth Classic control link.")
                        .foregroundStyle(.secondary)
                    Text("Keep the radio powered, nearby, and connected to stable power. FieldHT saves the staged image and radio so trial recovery remains possible after an app restart.")
                        .font(.callout).foregroundStyle(.orange)
                }

                MacPanel {
                    Text("1. Select an image").font(.headline)
                    if let info = session.deviceInfo {
                        LabeledContent("Connected product ID", value: String(info.productID))
                        LabeledContent("Installed version", value: String(info.firmwareVersion))
                        Button(loading ? "Downloading and assembling..." : "Get Latest Official Firmware") {
                            operation = Task { await fetchOfficial(productID: info.productID) }
                        }
                        .disabled(loading || isActive)
                    } else {
                        Text("Connect the radio in FieldHT first to obtain its product ID for the official release.")
                            .foregroundStyle(.secondary)
                    }
                    Button("Choose Custom .bin File", systemImage: "doc.badge.plus") { chooseCustomImage() }
                        .disabled(loading || isActive)
                    if let prepared = selection.prepared {
                        Divider()
                        Text(prepared.description).font(.headline)
                        LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: Int64(prepared.image.data.count), countStyle: .file))
                        LabeledContent("MD5", value: prepared.image.md5Hex).textSelection(.enabled)
                        LabeledContent("SHA-256", value: prepared.sha256).textSelection(.enabled)
                        if case .custom = prepared.origin {
                            Text("A custom image's hardware compatibility and signature cannot be proven from its container header. Verify its source before transfer.")
                                .font(.caption).foregroundStyle(.orange)
                        } else if selection.selectedRadioAddress != selection.officialRadioAddress {
                            Text("Select the radio used to fetch this official image, or fetch again for the selected radio.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                }

                MacPanel {
                    Text("2. Choose the radio").font(.headline)
                    HStack {
                        Picker("Paired radio", selection: $selection.selectedRadioAddress) {
                            Text("Choose a radio").tag("")
                            ForEach(session.radios.filter(\.isLikelyRadio)) { radio in
                                Text("\(radio.name) (\(radio.id))").tag(radio.id)
                            }
                            if let saved = selection.savedRadioAddress,
                               !session.radios.contains(where: { $0.id == saved }) {
                                Text("Saved radio (\(saved))").tag(saved)
                            }
                        }
                        Button("Refresh") { session.refreshDevices() }
                        Button("Test Update Link") {
                            guard let selectedRadio else { return }
                            operation = Task {
                                await run {
                                    await session.releaseForFirmwareUpdate()
                                    try await session.firmware.probeLink(on: selectedRadio)
                                }
                            }
                        }
                        .disabled(selectedRadio == nil || isActive)
                    }
                    Text("FieldHT will release its normal radio connection before opening the exclusive update session.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                MacPanel {
                    Text("3. Transfer and confirm").font(.headline)
                    Text(session.firmware.message).foregroundStyle(.secondary)
                    if session.firmware.phase == .transferring && session.firmware.imageBytes > 0 {
                        ProgressView(value: min(1, Double(session.firmware.bytesSent) / Double(session.firmware.imageBytes)))
                    }
                    HStack {
                        if [.idle, .completed, .failed].contains(session.firmware.phase) {
                            Button("Stage Image on Radio") { confirmingStage = true }
                                .buttonStyle(.borderedProminent)
                                .disabled(selection.prepared == nil || selectedRadio == nil || loading ||
                                          (selection.officialRadioAddress != nil && selection.selectedRadioAddress != selection.officialRadioAddress))
                            Button("Recover Trial Update") {
                                guard let prepared = selection.prepared, let selectedRadio else { return }
                                operation = Task {
                                    await run {
                                        await session.releaseForFirmwareUpdate()
                                        try await session.firmware.resumeTrial(prepared, on: selectedRadio)
                                    }
                                }
                            }
                            .disabled(selection.prepared == nil || selectedRadio == nil || loading ||
                                      (selection.officialRadioAddress != nil && selection.selectedRadioAddress != selection.officialRadioAddress))
                        }
                        if session.firmware.phase == .awaitingActivation {
                            Button("Activate Trial Firmware") { confirmingActivation = true }
                                .buttonStyle(.borderedProminent)
                        }
                        if session.firmware.phase == .awaitingReconnect {
                            Button("Reconnect After Reboot") {
                                operation = Task {
                                    await run {
                                        await session.releaseForFirmwareUpdate()
                                        try await session.firmware.reconnectTrial()
                                    }
                                }
                            }
                                .buttonStyle(.borderedProminent)
                        }
                        if session.firmware.phase == .awaitingFinalization {
                            Button("Finalize Update") { confirmingFinalization = true }
                                .buttonStyle(.borderedProminent)
                        }
                        if session.firmware.phase == .completionUnconfirmed {
                            Button("End Session") { Task { await session.firmware.abort() } }
                        }
                        if isActive && session.firmware.phase != .completionUnconfirmed {
                            Button("Abort Session", role: .destructive) {
                                operation?.cancel()
                                Task { await session.firmware.abort() }
                            }
                        }
                    }
                    Text("The radio validates the image before trial activation. After the reboot, FieldHT requires update state 3 and a separate final confirmation.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("If FieldHT was closed after the trial reboot, use Recover Trial Update with the saved image and radio. Recovery never retransfers the image.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                if let problem = localError ?? session.firmware.error {
                    Text(problem).foregroundStyle(.red).textSelection(.enabled)
                }
            }
            .padding(24).frame(maxWidth: 850)
            .frame(maxWidth: .infinity)
        }
        .background(MacTheme.pageBackground)
        .task {
            session.refreshDevices()
            if selection.prepared == nil {
                do {
                    if let saved = try MacFirmwareRecoveryStore().load() {
                        selection.prepared = saved.prepared
                        selection.selectedRadioAddress = saved.radioAddress
                        selection.savedRadioAddress = saved.radioAddress
                        if case .official = saved.prepared.origin {
                            selection.officialRadioAddress = saved.radioAddress
                        }
                    }
                } catch { localError = error.localizedDescription }
            }
            if selection.selectedRadioAddress.isEmpty {
                selection.selectedRadioAddress = session.connectedRadioAddress ?? session.radios.first(where: \.isLikelyRadio)?.id ?? ""
            }
        }
        .confirmationDialog("Stage firmware image?", isPresented: $confirmingStage) {
            Button("Begin Transfer", role: .destructive) {
                guard let prepared = selection.prepared, let selectedRadio else { return }
                operation = Task {
                    await run {
                        try MacFirmwareRecoveryStore().save(prepared, radioAddress: selectedRadio.id)
                        selection.savedRadioAddress = selectedRadio.id
                        await session.releaseForFirmwareUpdate()
                        try await session.firmware.stage(prepared, on: selectedRadio)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This writes the selected image to the radio's inactive update bank. It does not activate it until you confirm separately.")
        }
        .confirmationDialog("Boot the staged image?", isPresented: $confirmingActivation) {
            Button("Activate Trial Firmware", role: .destructive) {
                operation = Task { await run { try await session.firmware.activateTrial() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The radio will reboot into this image. Keep FieldHT open, then reconnect here to verify it.")
        }
        .confirmationDialog("Make trial firmware permanent?", isPresented: $confirmingFinalization) {
            Button("Finalize Firmware", role: .destructive) {
                operation = Task {
                    await run {
                        try await session.firmware.finalize()
                        try MacFirmwareRecoveryStore().clear()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The radio reported trial state 3 for this image. Finalize only after confirming it booted correctly.")
        }
    }

    private var isActive: Bool {
        ![.idle, .completed, .failed].contains(session.firmware.phase)
    }

    private func chooseCustomImage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a Benshi .bin firmware image. FieldHT checks its size and container before use."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        operation = Task {
            do {
                selection.prepared = try await source.importImage(at: url)
                selection.officialRadioAddress = nil
                localError = nil
            } catch { localError = error.localizedDescription }
        }
    }

    private func fetchOfficial(productID: Int) async {
        guard let radioAddress = session.connectedRadioAddress else {
            localError = "Connect the radio before downloading its official firmware."
            return
        }
        loading = true
        localError = nil
        defer { loading = false }
        do {
            selection.prepared = try await source.fetchOfficial(productID: productID)
            selection.officialRadioAddress = radioAddress
            selection.selectedRadioAddress = radioAddress
        }
        catch { localError = error.localizedDescription }
    }

    private func run(_ operation: () async throws -> Void) async {
        localError = nil
        do { try await operation() }
        catch { localError = error.localizedDescription }
    }
}
