import SwiftUI
import CoreBluetooth

struct ConnectView: View {
    @EnvironmentObject var radioManager: RadioManager
    @Environment(\.openURL) private var openURL
    @StateObject private var scanner = BLEScanner()
    @State private var selectedDevice: DiscoveredDevice?
    @State private var hasStartedInitialScan = false
    @State private var confirmForget = false

    private var isBusy: Bool {
        radioManager.isConnecting || radioManager.isAutoReconnecting || radioManager.isDisconnecting
    }

    private var savedDevice: DiscoveredDevice? {
        guard let uuid = radioManager.lastPairedDeviceUUID else { return nil }
        return scanner.knownDevice(for: uuid)
    }

    private var hasSavedRadio: Bool {
        radioManager.lastPairedDeviceUUID != nil
    }

    private var savedRadioName: String {
        savedDevice?.name ?? "Saved radio"
    }

    private var connectedDeviceName: String {
        if let selectedDevice {
            return selectedDevice.name
        }
        if let savedDevice {
            return savedDevice.name
        }
        return hasSavedRadio ? savedRadioName : "Radio"
    }

    private var nearbyDevices: [DiscoveredDevice] {
        scanner.discoveredDevices
    }

    private var canScan: Bool { scanner.bluetoothState == .poweredOn }

    var body: some View {
        Form {
            if radioManager.isConnected || isBusy || hasSavedRadio {
                radioSection
            }

            if !radioManager.isConnected, !isBusy,
               let error = radioManager.connectionError, !error.isEmpty {
                Section {
                    Label(error, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                }
            }

            if !radioManager.isConnected {
                nearbySection
            }

            if hasSavedRadio {
                optionsSection
            }
        }
        .navigationTitle("Connect")
        .refreshable {
            if !isBusy { rescan() }
        }
        .task { updateScanningState() }
        .onChange(of: scanner.bluetoothState) { updateScanningState() }
        .onChange(of: radioManager.isConnected) {
            if radioManager.isConnected, selectedDevice == nil {
                selectedDevice = savedDevice
            }
            updateScanningState()
        }
        .onChange(of: radioManager.isConnecting) { updateScanningState() }
        .onChange(of: radioManager.isAutoReconnecting) {
            if radioManager.isAutoReconnecting { selectedDevice = savedDevice }
        }
        .onDisappear { scanner.stopScanning() }
        .confirmationDialog("Forget Saved Radio?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget Radio", role: .destructive, action: forgetSavedRadio)
        } message: {
            Text("FieldHT will remove \(savedRadioName) from its saved connection.")
        }
    }

    private var radioSection: some View {
        Section(radioManager.isConnected || isBusy ? "Radio" : "Saved Radio") {
            if isBusy {
                ProgressView(connectionProgress)
                if !radioManager.isDisconnecting {
                    Button("Cancel Connection", role: .cancel) {
                        hasStartedInitialScan = true
                        scanner.stopScanning()
                        radioManager.cancelRadioConnection()
                    }
                    .accessibilityIdentifier("radio.cancelConnection")
                }
            } else if radioManager.isConnected {
                LabeledContent {
                    Label("Connected", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } label: {
                    Label(connectedDeviceName, systemImage: "radio")
                }

                Button("Disconnect", systemImage: "xmark.circle", role: .destructive) {
                    radioManager.disconnect()
                    selectedDevice = nil
                }
            } else {
                LabeledContent {
                    Text(radioManager.isRadioReconnectPaused ? "Reconnect Paused" : "Disconnected")
                } label: {
                    Label(savedRadioName, systemImage: "radio")
                }
                Button("Reconnect", systemImage: "arrow.clockwise", action: reconnectSavedRadio)
                    .disabled(!canScan)
            }
        }
    }

    private var connectionProgress: String {
        if radioManager.isDisconnecting { return "Disconnecting…" }
        if radioManager.isAutoReconnecting {
            let attempt = radioManager.reconnectAttempt + 1
            return "Reconnecting to \(connectedDeviceName) (\(attempt) of \(ConnectionUXPolicy.maximumAutomaticRadioAttempts))"
        }
        return "Connecting to \(connectedDeviceName)…"
    }

    private var nearbySection: some View {
        Section {
            if canScan {
                if scanner.isScanning {
                    ProgressView("Looking for radios…")
                } else if nearbyDevices.isEmpty {
                    Label("No radios found", systemImage: "antenna.radiowaves.left.and.right")
                        .foregroundStyle(.secondary)
                }

                ForEach(nearbyDevices) { device in
                    nearbyRadioRow(device)
                }

                if scanner.isScanning {
                    Button("Stop Scan") { scanner.stopScanning() }
                        .accessibilityIdentifier("radio.stopScan")
                } else {
                    Button(scanActionTitle, systemImage: "magnifyingglass", action: rescan)
                        .disabled(radioManager.isDisconnecting)
                }
            } else {
                bluetoothStateRow
                if scanner.bluetoothState == .unauthorized {
                    Button("Open Settings", systemImage: "gear") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            }
        } header: {
            Text("Nearby Radios")
        } footer: {
            if canScan, nearbyDevices.isEmpty, !isBusy {
                Text("Open Main Menu on the radio, then turn on Pairing.")
            }
        }
    }

    private var scanActionTitle: String {
        if isBusy { return "Find Another Radio" }
        return hasStartedInitialScan ? "Scan Again" : "Scan for Radios"
    }

    private var bluetoothStateRow: some View {
        let message = bluetoothMessage
        return VStack(alignment: .leading, spacing: 4) {
            Label(message.title, systemImage: message.symbol)
                .font(.body.weight(.medium))
            Text(message.detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var bluetoothMessage: (title: String, detail: String, symbol: String) {
        switch scanner.bluetoothState {
        case .poweredOff:
            return ("Bluetooth is off", "Turn on Bluetooth to find or reconnect to a radio.", "antenna.radiowaves.left.and.right.slash")
        case .unauthorized:
            return ("Bluetooth permission needed", "Allow Bluetooth access for FieldHT in Settings.", "lock.circle")
        case .unsupported:
            return ("Bluetooth is unavailable", "This device cannot scan for nearby radios.", "antenna.radiowaves.left.and.right.slash")
        case .resetting, .unknown, .poweredOn:
            return ("Preparing Bluetooth", "This usually takes a moment.", "dot.radiowaves.left.and.right")
        @unknown default:
            return ("Bluetooth is unavailable", "Try again when Bluetooth is ready.", "antenna.radiowaves.left.and.right.slash")
        }
    }

    private var optionsSection: some View {
        Section("Connection Settings") {
            Toggle("Reconnect Automatically", isOn: $radioManager.autoReconnectEnabled)
                .disabled(radioManager.isDisconnecting)
            if !radioManager.isConnected {
                Button("Forget Saved Radio", systemImage: "trash", role: .destructive) {
                    confirmForget = true
                }
                .disabled(radioManager.isDisconnecting)
            }
        }
    }

    private func nearbyRadioRow(_ device: DiscoveredDevice) -> some View {
        Button {
            connectToDevice(device)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "radio")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(device.name)
                        .foregroundStyle(.primary)
                    Text(device.isPaired ? "Saved radio · \(signalLabel(for: device.rssi))" : signalLabel(for: device.rssi))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if selectedDevice?.id == device.id && isBusy {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(radioManager.isDisconnecting || (selectedDevice?.id == device.id && isBusy))
        .accessibilityHint("Connects to this radio")
    }

    private func signalLabel(for rssi: Int) -> String {
        if rssi >= -65 { return "Strong signal" }
        if rssi >= -78 { return "Nearby" }
        return "Farther away"
    }

    private func rescan() {
        guard canScan, !radioManager.isConnected, !radioManager.isDisconnecting else { return }
        hasStartedInitialScan = true
        radioManager.cancelRadioConnection()
        scanner.stopScanning()
        scanner.startScanning()
    }

    private func updateScanningState() {
        if !radioManager.isConnected,
           !radioManager.isConnecting,
           !hasSavedRadio,
           !hasStartedInitialScan,
           !radioManager.isRadioReconnectPaused,
           canScan,
           !scanner.isScanning {
            hasStartedInitialScan = true
            scanner.startScanning()
        }

        if (radioManager.isConnected || radioManager.isConnecting), scanner.isScanning {
            scanner.stopScanning()
        }
    }

    private func connectToDevice(_ device: DiscoveredDevice) {
        hasStartedInitialScan = true
        scanner.stopScanning()
        radioManager.cancelRadioConnection()
        selectedDevice = device
        radioManager.connect(to: device.id)
    }

    private func reconnectSavedRadio() {
        guard let savedUUID = radioManager.lastPairedDeviceUUID else { return }
        hasStartedInitialScan = true
        scanner.stopScanning()
        selectedDevice = savedDevice
        radioManager.connect(to: savedUUID)
    }

    private func forgetSavedRadio() {
        let savedUUID = radioManager.lastPairedDeviceUUID
        hasStartedInitialScan = true
        scanner.stopScanning()
        radioManager.forgetLastPairedRadio()
        scanner.clearLastPairedDevice()

        if selectedDevice?.id == savedUUID {
            selectedDevice = nil
        }
    }
}

#Preview {
    NavigationStack {
        ConnectView()
            .environmentObject(RadioManager(restoreSavedRadio: false))
    }
}
