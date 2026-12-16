import SwiftUI
import CoreBluetooth

struct SpeakerMicView: View {
    @EnvironmentObject var radioManager: RadioManager
    @ObservedObject var viewModel: SettingsViewModel
    @StateObject private var scanner = BLEScanner()
    @State private var connectingAccessoryName = "speaker mic"

    private var accessoryController: SpeakerMicController? {
        radioManager.speakerMicController
    }

    private var hasDirectAccessoryLink: Bool {
        accessoryController?.isConnected == true
    }

    private var connectedBS22: SpeakerMicController? {
        guard let accessoryController, accessoryController.isConnected, accessoryController.isBS22 else { return nil }
        return accessoryController
    }

    private var speakerMicName: String {
        RadioPresentation.speakerMicName(
            model: accessoryController?.productSummary,
            isBS22: accessoryController?.isBS22 == true
        )
    }

    private var isSpeakerMicAvailableThroughRadio: Bool {
        radioManager.isSpeakerMicConnected
    }

    private var savedAccessory: DiscoveredDevice? {
        guard let uuid = radioManager.lastSpeakerMicDeviceUUID else { return nil }
        return scanner.knownDevice(for: uuid)
    }

    private var nearbyAccessoryCandidates: [DiscoveredDevice] {
        scanner.discoveredDevices.filter { device in
            if device.id == radioManager.lastPairedDeviceUUID {
                return false
            }
            return true
        }
    }

    private var isScanningForAccessories: Bool {
        scanner.isScanning && accessoryController?.isConnected != true
    }

    private var isSavedAccessoryAvailable: Bool {
        radioManager.lastSpeakerMicDeviceUUID != nil
    }

    private var speakerMicBatteryPercent: Int? {
        if let accessoryController, (1...100).contains(accessoryController.batteryPercent) {
            return accessoryController.batteryPercent
        }
        if (1...100).contains(radioManager.hmBatteryLevel) {
            return radioManager.hmBatteryLevel
        }
        return nil
    }

    private var batteryCaption: String {
        if hasDirectAccessoryLink {
            return "Read directly from the speaker mic."
        }
        return "Read through the radio link."
    }

    private var hmSpeakerBinding: Binding<Int> {
        Binding(
            get: { viewModel.settings?.hmSpeaker ?? 0 },
            set: { newValue in
                guard viewModel.settings?.hmSpeaker != newValue else { return }
                viewModel.updateHmSpeaker(newValue)
            }
        )
    }

    private var btMicGainBinding: Binding<Int> {
        Binding(
            get: { viewModel.settings?.btMicGain ?? 0 },
            set: { newValue in
                guard viewModel.settings?.btMicGain != newValue else { return }
                viewModel.updateBtMicGain(newValue)
            }
        )
    }

    private var aghfpCallModeBinding: Binding<Int> {
        Binding(
            get: { viewModel.settings?.aghfpCallMode ?? 0 },
            set: { newValue in
                guard viewModel.settings?.aghfpCallMode != newValue else { return }
                viewModel.updateAghfpCallMode(newValue)
            }
        )
    }

    var body: some View {
        Group {
            if !radioManager.isConnected {
                NotConnectedView()
            } else if viewModel.isLoading {
                ProgressView("Loading accessory settings...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewModel.settings != nil {
                Form {
                    Section {
                        statusSummary

                        if let battery = speakerMicBatteryPercent {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text("Battery")
                                    Spacer()
                                    Text("\(battery)%")
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                                ProgressView(value: Double(battery), total: 100)
                                    .tint(batteryTint(for: battery))
                                Text(batteryCaption)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                        }

                        if let accessoryController, accessoryController.isConnected {
                            LabeledContent("Accessory Model") {
                                Text(accessoryController.productSummary)
                                    .foregroundStyle(.secondary)
                            }

                            if let firmware = accessoryController.firmwareVersionText {
                                LabeledContent("Accessory Firmware") {
                                    Text(firmware)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Button("Disconnect Setup Link", role: .destructive) {
                                radioManager.disconnectSpeakerMic()
                            }
                        }

                        if let error = radioManager.speakerMicConnectionError, !error.isEmpty {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                    } header: {
                        Text("Speaker Mic")
                    }

                    if accessoryController?.isConnected != true {
                        Section {
                            directConnectAction

                            if scanner.bluetoothState != .poweredOn {
                                hintRow(title: "Bluetooth is not ready", detail: "Enable Bluetooth and allow FieldHT access in Settings to discover the speaker mic.")
                            } else if nearbyAccessoryCandidates.isEmpty {
                                hintRow(
                                    title: isScanningForAccessories ? "Looking for speaker mics..." : "No speaker mic found",
                                    detail: isSavedAccessoryAvailable
                                        ? "Connect the saved speaker mic when it is nearby, or scan to choose another. No connection starts automatically."
                                        : "The radio can still use the speaker mic on its own. Connect directly only when you want battery, firmware, or button setup."
                                )
                            } else {
                                ForEach(nearbyAccessoryCandidates) { device in
                                    Button {
                                        connectAccessory(device)
                                    } label: {
                                        HStack(spacing: 12) {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(device.name)
                                                    .foregroundStyle(.primary)
                                                Text(signalLabel(for: device.rssi))
                                                    .font(.footnote)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Image(systemName: "link")
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        } header: {
                            Text("Direct Speaker Mic Connection")
                        } footer: {
                            Text("This optional BLE link is for BS-22 button setup, firmware information, and battery readings. Audio stays paired to the radio. Scans stop after 15 seconds; opening this screen does not reconnect anything.")
                        }
                    }

                    if let accessoryController = connectedBS22 {
                        Section {
                            NavigationLink {
                                SpeakerMicPFSettingsView(controller: accessoryController)
                            } label: {
                                Label("Configure BS-22 Buttons", systemImage: "button.programmable")
                            }
                        } header: {
                            Text("Button Setup")
                        } footer: {
                            Text("Button mappings come from the BS-22 speaker mic itself, not the radio.")
                        }
                    }

                    Section {
                        Picker(selection: hmSpeakerBinding) {
                            ForEach(RadioPresentation.speakerMicAudioOptions) { option in
                                Text(option.label).tag(option.value)
                            }
                        } label: {
                            Label("Speaker-Mic Audio", systemImage: "speaker.wave.3")
                        }

                        if radioManager.isBluetoothAudioConnected {
                            Picker(selection: btMicGainBinding) {
                                ForEach(RadioPresentation.micGainOptions) { option in
                                    Text(option.label).tag(option.value)
                                }
                            } label: {
                                Label("Bluetooth Mic Gain", systemImage: "mic.and.signal.meter")
                            }

                            Picker(selection: aghfpCallModeBinding) {
                                Text("Voice").tag(0)
                                Text("Phone").tag(1)
                            } label: {
                                Label("Headset Mode", systemImage: "phone")
                            }
                        }
                    } header: {
                        Text("Audio Routing")
                    } footer: {
                        Text("Automatic follows the radio’s routing. Bluetooth Mic Gain adjusts the connected microphone.")
                        if radioManager.isBluetoothAudioConnected {
                            Text("Headset Mode controls how the radio presents Bluetooth audio to a headset or car kit.")
                        }
                    }

                }
            } else if let error = viewModel.errorMessage {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 52))
                        .foregroundColor(.red)
                    Text("Accessory Settings Unavailable")
                        .font(.title3.weight(.semibold))
                    Text(error)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("No Accessory Data", systemImage: "mic.slash")
                } description: {
                    Text("Connect to the radio to see speaker-mic and Bluetooth audio controls.")
                }
            }
        }
        .navigationTitle("Speaker Mic")
        .onChange(of: radioManager.speakerMicController?.isConnected == true) {
            updateScanningState()
        }
        .onChange(of: radioManager.isSpeakerMicConnecting) { updateScanningState() }
        .onChange(of: scanner.bluetoothState) {
            updateScanningState()
        }
        .onDisappear {
            scanner.stopScanning()
            radioManager.cancelSpeakerMicConnection()
        }
    }

    private func connectAccessory(_ device: DiscoveredDevice) {
        scanner.stopScanning()
        connectingAccessoryName = device.name
        radioManager.connectSpeakerMic(to: device.id)
    }

    private func scanForAccessories() {
        radioManager.cancelSpeakerMicConnection()
        scanner.stopScanning()
        scanner.startScanning(mode: .allDevices)
    }

    private func updateScanningState() {
        if (accessoryController?.isConnected == true || radioManager.isSpeakerMicConnecting), scanner.isScanning {
            scanner.stopScanning()
        }
    }

    private var statusText: String {
        if hasDirectAccessoryLink {
            return "\(speakerMicName) connected"
        }
        if isSpeakerMicAvailableThroughRadio {
            return "Detected through radio"
        }
        return "Not detected"
    }

    @ViewBuilder
    private var statusSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: hasDirectAccessoryLink ? "checkmark.circle.fill" : "mic")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(hasDirectAccessoryLink ? .green : .blue)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(statusText)
                        .font(.headline)
                    Text(hasDirectAccessoryLink ? "Direct link active for battery, firmware, and button setup." : "The radio can still use the mic even without the direct setup link.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var directConnectAction: some View {
        if radioManager.isSpeakerMicConnecting {
            ProgressView("Connecting to \(connectingAccessoryName)...")
            Button("Cancel Connection", role: .cancel) { radioManager.cancelSpeakerMicConnection() }
                .accessibilityIdentifier("speakerMic.cancelConnection")
            Button("Choose Another Speaker Mic", systemImage: "magnifyingglass", action: scanForAccessories)
                .disabled(scanner.bluetoothState != .poweredOn)
        } else {
            if let savedUUID = radioManager.lastSpeakerMicDeviceUUID {
                Button {
                    scanner.stopScanning()
                    connectingAccessoryName = savedAccessory?.name ?? "saved speaker mic"
                    radioManager.connectSpeakerMic(to: savedUUID)
                } label: {
                    Label("Connect Last Speaker Mic", systemImage: "link.badge.plus")
                }
                .disabled(scanner.bluetoothState != .poweredOn)
            }
            Button {
                if scanner.isScanning {
                    scanner.stopScanning()
                } else {
                    scanForAccessories()
                }
            } label: {
                Label(
                    isScanningForAccessories ? "Stop Scan" : "Find Speaker Mic",
                    systemImage: isScanningForAccessories ? "stop.circle" : "dot.radiowaves.left.and.right"
                )
            }
            .disabled(scanner.bluetoothState != .poweredOn)
            if isSavedAccessoryAvailable {
                Button("Forget Saved Speaker Mic", role: .destructive) {
                    scanner.stopScanning()
                    radioManager.forgetLastSpeakerMic()
                }
            }
        }
    }

    @ViewBuilder
    private func hintRow(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func signalLabel(for rssi: Int) -> String {
        if rssi >= -65 { return "Strong signal" }
        if rssi >= -78 { return "Nearby" }
        return "Weak signal"
    }

    private func batteryTint(for percent: Int) -> Color {
        switch percent {
        case 0..<20: return .red
        case 20..<45: return .orange
        default: return .green
        }
    }
}
