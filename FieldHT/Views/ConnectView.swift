import SwiftUI
import CoreBluetooth

struct ConnectView: View {
    @EnvironmentObject var radioManager: RadioManager
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @StateObject private var scanner = BLEScanner()
    @State private var selectedDevice: DiscoveredDevice?
    @State private var scanState: ScanState = .idle
    @State private var confirmForget = false

    private enum ScanState {
        case idle, requested, stopped
    }

    private var isBusy: Bool {
        radioManager.isConnecting || radioManager.isAutoReconnecting || radioManager.isDisconnecting
    }

    private var savedDevice: DiscoveredDevice? {
        guard let uuid = radioManager.lastPairedDeviceUUID else { return nil }
        return scanner.knownDevice(for: uuid)
    }

    private var hasSavedRadio: Bool { radioManager.lastPairedDeviceUUID != nil }
    private var savedRadioName: String { savedDevice?.name ?? "Saved radio" }
    private var canScan: Bool { scanner.bluetoothState == .poweredOn }

    private var nearbyDevices: [DiscoveredDevice] {
        scanner.discoveredDevices.filter { $0.id != radioManager.lastPairedDeviceUUID }
    }

    private var shouldShowPairingInstructions: Bool {
        canScan && !isBusy && !radioManager.isConnected && nearbyDevices.isEmpty
    }

    private var connectionError: String? {
        guard canScan, !isBusy, !radioManager.isConnected,
              let error = radioManager.connectionError, !error.isEmpty else { return nil }
        return error
    }

    var body: some View {
        Group {
            if !hasSavedRadio, !isBusy, !radioManager.isConnected,
               !canScan || nearbyDevices.isEmpty {
                discovery
                    .controlSize(.large)
            } else {
                radioList
            }
        }
        .navigationTitle("Connect")
        .task { updateScanningState() }
        .onChange(of: scanner.bluetoothState) { updateScanningState() }
        .onChange(of: radioManager.isConnected) { updateScanningState() }
        .onChange(of: radioManager.isConnecting) { updateScanningState() }
        .onChange(of: radioManager.isAutoReconnecting) { updateScanningState() }
        .onChange(of: radioManager.isDisconnecting) { updateScanningState() }
        .onDisappear { stopScan() }
        .confirmationDialog("Forget Saved Radio?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget Radio", role: .destructive, action: forgetSavedRadio)
        } message: {
            Text("FieldHT will remove \(savedRadioName) from its saved connection.")
        }
    }

    // MARK: - First connection

    @ViewBuilder
    private var discovery: some View {
        if !canScan {
            let message = bluetoothMessage
            ContentUnavailableView {
                Label(message.title, systemImage: message.symbol)
            } description: {
                Text(message.detail)
            } actions: {
                bluetoothAction
            }
        } else if let connectionError {
            ContentUnavailableView {
                Label("Couldn’t Connect", systemImage: "exclamationmark.circle")
            } description: {
                Text(connectionError)
            } actions: {
                Button("Scan Again", action: rescan)
                    .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView {
                Label {
                    Text(discoveryTitle)
                } icon: {
                    if scanner.isScanning {
                        ProgressView().controlSize(.large)
                    } else {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                    }
                }
            } description: {
                if shouldShowPairingInstructions { pairingInstructions }
            } actions: {
                if scanner.isScanning {
                    Button("Stop Scan", action: stopScan)
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("radio.stopScan")
                } else {
                    Button(scanActionTitle, action: rescan)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private var pairingInstructions: some View {
        Text("On your radio, open **Main Menu** and turn on **Pairing**. Keep the radio nearby.")
    }

    private var discoveryTitle: String {
        if scanner.isScanning { return "Looking for Radios" }
        if scanState == .requested { return hasSavedRadio ? "No Other Radios Found" : "No Radios Found" }
        return "Pair a Radio"
    }

    private var scanActionTitle: String {
        scanState == .idle ? "Scan for Radios" : "Scan Again"
    }

    @ViewBuilder
    private var bluetoothAction: some View {
        switch scanner.bluetoothState {
        case .unauthorized:
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .buttonStyle(.borderedProminent)
        case .unknown, .resetting:
            if !isBusy { ProgressView() }
        default:
            EmptyView()
        }
    }

    private var bluetoothMessage: (title: String, detail: String, symbol: String) {
        switch scanner.bluetoothState {
        case .poweredOff:
            return ("Bluetooth Is Off", "Turn on Bluetooth in Settings to connect to your radio.", "antenna.radiowaves.left.and.right.slash")
        case .unauthorized:
            return ("Allow Bluetooth Access", "FieldHT uses Bluetooth to find and connect to your radio. Allow access in Settings.", "lock.circle")
        case .unsupported:
            return ("Bluetooth Unavailable", "Connecting to a radio requires a device that supports Bluetooth Low Energy.", "antenna.radiowaves.left.and.right.slash")
        case .resetting, .unknown, .poweredOn:
            return ("Preparing Bluetooth", "This usually takes a moment.", "antenna.radiowaves.left.and.right")
        @unknown default:
            return ("Bluetooth Unavailable", "Try again when Bluetooth is ready.", "antenna.radiowaves.left.and.right.slash")
        }
    }

    // MARK: - Saved and nearby radios

    private var canChooseAnotherRadio: Bool {
        canScan && !radioManager.isConnected && !radioManager.isDisconnecting &&
        (isBusy || (hasSavedRadio && scanState != .requested && !scanner.isScanning))
    }

    private var radioList: some View {
        List {
            if hasSavedRadio || isBusy || radioManager.isConnected {
                Section {
                    radioSummary
                    if isBusy, !radioManager.isDisconnecting {
                        Button("Cancel Connection", role: .cancel, action: cancelConnection)
                            .accessibilityIdentifier("radio.cancelConnection")
                    } else if radioManager.isConnected, !isBusy {
                        Button("Disconnect", role: .destructive) {
                            radioManager.disconnect()
                            selectedDevice = nil
                        }
                    }
                    if canChooseAnotherRadio {
                        Button("Choose Another Radio", action: rescan)
                    }
                } footer: {
                    if let connectionError { Text(connectionError) }
                }
            }

            if !radioManager.isConnected, !radioManager.isDisconnecting {
                if !canScan {
                    Section {
                        let message = bluetoothMessage
                        VStack(alignment: .leading, spacing: 4) {
                            Label(message.title, systemImage: message.symbol)
                                .font(.headline)
                            Text(message.detail)
                                .font(.subheadline)
                                .foregroundStyle(Color.secondary)
                        }
                        .accessibilityElement(children: .combine)
                        bluetoothAction
                    }
                } else if !canChooseAnotherRadio {
                    nearbySection
                }
            }

            Section {
                if hasSavedRadio {
                    Toggle("Reconnect Automatically", isOn: $radioManager.autoReconnectEnabled)
                        .disabled(radioManager.isDisconnecting)
                    if !radioManager.isConnected, !isBusy {
                        Button("Forget Saved Radio", role: .destructive) { confirmForget = true }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            if !isBusy { rescan() }
        }
    }

    private var radioSummary: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            radioIdentity
            if isBusy {
                ProgressView()
                    .accessibilityHidden(true)
            } else if !radioManager.isConnected, canScan {
                Button("Reconnect", action: reconnectSavedRadio)
                    .buttonStyle(.borderedProminent)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
    }

    private var radioIdentity: some View {
        HStack(spacing: 12) {
            Image(systemName: radioManager.isConnected && !isBusy ? "checkmark.circle.fill" : "radio")
                .font(.title2)
                .foregroundStyle(radioManager.isConnected && !isBusy ? Color.green : Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(radioName)
                    .font(.headline)
                Text(connectionStatus)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var radioName: String {
        if let selectedDevice,
           selectedDevice.id == radioManager.lastPairedDeviceUUID ||
           (radioManager.isConnecting && !radioManager.isAutoReconnecting) {
            return selectedDevice.name
        }
        return hasSavedRadio ? savedRadioName : "Radio"
    }

    private var connectionStatus: String {
        if radioManager.isDisconnecting { return "Disconnecting…" }
        if radioManager.isAutoReconnecting {
            return "Reconnecting · \(radioManager.reconnectAttempt + 1) of \(ConnectionUXPolicy.maximumAutomaticRadioAttempts)"
        }
        if radioManager.isConnecting { return "Connecting…" }
        if radioManager.isConnected { return "Connected" }
        if connectionError != nil { return "Couldn’t connect" }
        if radioManager.isRadioReconnectPaused && radioManager.autoReconnectEnabled { return "Reconnect paused" }
        return "Not connected"
    }

    private var nearbySection: some View {
        Section {
            if let connectionError, !hasSavedRadio {
                Text(connectionError).foregroundStyle(.secondary)
            }
            ForEach(nearbyDevices) { device in
                Button {
                    connectToDevice(device)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "radio")
                            .font(.title3)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(device.name)
                                .font(.headline)
                                .foregroundStyle(Color.primary)
                            Text(signalLabel(for: device.rssi))
                                .font(.subheadline)
                                .foregroundStyle(Color.secondary)
                        }
                        Spacer(minLength: 0)
                        Text("Connect")
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityHint("Connects to this radio")
            }
            if scanner.isScanning {
                HStack {
                    ProgressView()
                    Text("Looking for radios…").foregroundStyle(.secondary)
                    Spacer()
                    Button("Stop", action: stopScan)
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Stop Scan")
                        .accessibilityIdentifier("radio.stopScan")
                }
            } else {
                if scanState == .requested, nearbyDevices.isEmpty {
                    Text(discoveryTitle).foregroundStyle(.secondary)
                }
                Button(scanActionTitle, systemImage: "magnifyingglass", action: rescan)
            }
        } header: {
            Text("Nearby Radios")
        } footer: {
            if shouldShowPairingInstructions { pairingInstructions }
        }
    }

    private func signalLabel(for rssi: Int) -> String {
        if rssi >= -65 { return "Strong signal" }
        if rssi >= -78 { return "Fair signal" }
        return "Weak signal"
    }

    // MARK: - Actions

    private func rescan() {
        guard canScan, !radioManager.isConnected, !radioManager.isDisconnecting else { return }
        radioManager.cancelRadioConnection()
        scanner.stopScanning()
        scanState = .requested
        scanner.startScanning()
    }

    private func stopScan() {
        guard scanner.isScanning else { return }
        scanState = .stopped
        scanner.stopScanning()
    }

    private func updateScanningState() {
        if radioManager.isConnected || isBusy || !canScan {
            if scanner.isScanning { scanner.stopScanning() }
            scanState = .idle
        } else if !hasSavedRadio, scanState == .idle,
                  !radioManager.isRadioReconnectPaused, !scanner.isScanning {
            scanState = .requested
            scanner.startScanning()
        }
    }

    private func cancelConnection() {
        stopScan()
        radioManager.cancelRadioConnection()
    }

    private func connectToDevice(_ device: DiscoveredDevice) {
        stopScan()
        radioManager.cancelRadioConnection()
        selectedDevice = device
        radioManager.connect(to: device.id)
    }

    private func reconnectSavedRadio() {
        guard let savedUUID = radioManager.lastPairedDeviceUUID else { return }
        stopScan()
        selectedDevice = savedDevice
        radioManager.connect(to: savedUUID)
    }

    private func forgetSavedRadio() {
        stopScan()
        radioManager.forgetLastPairedRadio()
        scanner.clearLastPairedDevice()
        selectedDevice = nil
        scanState = .idle
    }
}

#Preview {
    NavigationStack {
        ConnectView()
            .environmentObject(RadioManager(restoreSavedRadio: false))
    }
}
