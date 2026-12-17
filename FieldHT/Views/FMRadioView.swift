import SwiftUI

struct FMRadioView: View {
    @ObservedObject var controller: RadioController
    @AppStorage("FieldHT.fmBroadcastPresets") private var storedPresets = ""
    @State private var frequency = ""
    @State private var isWorking = false
    @State private var seeking = false
    @State private var stoppedAt: Double?
    @State private var errorMessage: String?
    @FocusState private var isEditingFrequency: Bool

    private var parsedFrequency: Double? { Double(frequency.replacingOccurrences(of: ",", with: ".")) }
    private var presets: [Double] {
        Array(Set(storedPresets.split(separator: ",").compactMap { Double($0) }.filter { $0.isFinite && (64...108).contains($0) })).sorted()
    }

    var body: some View {
        Form {
            Section {
                Toggle("FM Broadcast Receiver", isOn: Binding(
                    get: { controller.fmRadioStatus?.isOn ?? false },
                    set: { enabled in Task { await perform { try await controller.setFMRadioEnabled(enabled) } } }
                ))
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
                if seeking || (controller.fmRadioStatus?.isSeeking == true && controller.fmRadioStatus?.isOn == true && errorMessage == nil) {
                    ProgressView("Finding a station…")
                } else if let status = controller.fmRadioStatus, errorMessage == nil {
                    if !status.isOn {
                        Text("FM receiver off").foregroundStyle(.secondary)
                    } else if controller.acceptsFMFrequency(status.frequencyMHz) {
                        LabeledContent(stoppedAt == status.frequencyMHz ? "Seek stopped at" : "Tuned Frequency",
                                       value: String(format: "%.2f MHz", status.frequencyMHz))
                            .monospacedDigit()
                    }
                }
            } footer: {
                Text("Audio plays through the radio or its connected audio accessory.")
            }

            Section {
                LabeledContent("Frequency (MHz)") {
                    TextField(controller.deviceInfo.firmwareVersion == 147 ? "87–108" : "64–108", text: $frequency)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .focused($isEditingFrequency)
                        .accessibilityLabel("FM frequency in megahertz")
                }
                Button("Tune Frequency") {
                    guard let value = parsedFrequency else { return }
                    isEditingFrequency = false
                    Task { await tune(value) }
                }
                .disabled(parsedFrequency.map { !controller.acceptsFMFrequency($0) } ?? true)
                Button { Task { await seek(up: false) } } label: {
                    Label("Seek Down", systemImage: "backward.end")
                }
                .disabled(controller.fmRadioStatus?.isOn != true)
                Button { Task { await seek(up: true) } } label: {
                    Label("Seek Up", systemImage: "forward.end")
                }
                .disabled(controller.fmRadioStatus?.isOn != true)
            } header: {
                Text("Tune")
            } footer: {
                if controller.deviceInfo.firmwareVersion == 147 {
                    Text("87.0 to 108.0 MHz in 0.1 MHz steps.")
                }
            }

            Section("Saved Stations") {
                if presets.isEmpty { Text("Save a tuned station for quick access.").foregroundStyle(.secondary) }
                ForEach(presets, id: \.self) { value in
                    Button(String(format: "%.2f MHz", value)) {
                        isEditingFrequency = false
                        Task { await tune(value) }
                    }
                    .disabled(!controller.acceptsFMFrequency(value))
                    .swipeActions {
                        Button("Remove", role: .destructive) { savePresets(presets.filter { $0 != value }) }
                    }
                }
                Button("Save Current Station", systemImage: "star") {
                    guard let value = controller.fmRadioStatus?.frequencyMHz, controller.acceptsFMFrequency(value) else { return }
                    savePresets(presets + [value])
                }
                .disabled(controller.fmRadioStatus?.isOn != true || controller.fmRadioStatus?.isSeeking == true || presets.count >= 50)
            }
        }
        .disabled(isWorking || controller.isPerformingMaintenance || !controller.isConnected)
        .navigationTitle("FM Radio")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if isWorking {
                    ProgressView().accessibilityLabel("Updating FM radio")
                } else {
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        Task { await perform { try await controller.refreshFMRadioStatus() } }
                    }
                    .disabled(!controller.isConnected || controller.isPerformingMaintenance)
                }
            }
        }
        .task(id: controller.sessionID) {
            await perform { try await controller.refreshFMRadioStatus() }
        }
        .onChange(of: controller.fmRadioStatus, initial: true) { previous, status in
            if status?.isOn != true || status?.isSeeking == true || status?.frequencyMHz != stoppedAt {
                stoppedAt = nil
            }
            guard let status, status.isOn, !status.isSeeking, controller.acceptsFMFrequency(status.frequencyMHz) else { return }
            if previous?.isSeeking == true && !isWorking { stoppedAt = status.frequencyMHz }
            if !isEditingFrequency { frequency = String(format: "%.2f", status.frequencyMHz) }
        }
        .fieldHTKeyboardDismissal()
    }

    private func savePresets(_ values: [Double]) {
        storedPresets = Array(Set(values)).sorted().prefix(50).map { String(format: "%.2f", $0) }.joined(separator: ",")
    }

    private func seek(up: Bool) async {
        await perform {
            isEditingFrequency = false
            stoppedAt = nil
            seeking = true
            defer { seeking = false }
            try await controller.seekFMRadio(up: up)
            stoppedAt = controller.fmRadioStatus?.frequencyMHz
        }
    }

    private func tune(_ value: Double) async {
        await perform {
            guard controller.acceptsFMFrequency(value) else { throw RadioMaintenanceError.invalidV147Station }
            stoppedAt = nil
            let session = controller.sessionID
            if controller.fmRadioStatus?.isOn != true { try await controller.setFMRadioEnabled(true) }
            guard session == controller.sessionID else { throw BLEError.notConnected }
            try await controller.tuneFMRadio(value)
        }
    }

    private func perform(_ action: () async throws -> Void) async {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do { try await action() }
        catch { if !Task.isCancelled { errorMessage = error.localizedDescription } }
    }
}
