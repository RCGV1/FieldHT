import SwiftUI
import CoreBluetooth

/// A display identifier derived from the iPhone's CoreBluetooth peer ID.
struct LocalRadioID {
    let code: String
    let tint: Color

    init(_ id: UUID, among peers: [UUID]) {
        let digits = id.uuidString.filter { $0 != "-" }
        let others = peers.filter { $0 != id }.map { $0.uuidString.filter { $0 != "-" } }
        var length = 6
        while length < digits.count && others.contains(where: { $0.prefix(length) == digits.prefix(length) }) {
            length += 2
        }
        code = String(digits.prefix(length))
        let colors: [Color] = [.indigo, .teal, .blue, .pink, .purple, .orange]
        // Fold all bytes deterministically. Color may repeat, so always show the code.
        let index = withUnsafeBytes(of: id.uuid) { $0.reduce(UInt8(0), ^) }
        tint = colors[Int(index) % colors.count]
    }

    var label: some View {
        Text("Local ID \(code)")
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(Color.primary)
            .accessibilityLabel("Local ID \(code.map(String.init).joined(separator: " "))")
    }
}

struct ConnectView: View {
    @EnvironmentObject var radioManager: RadioManager
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title3) private var radioIconSize: CGFloat = 28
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

    private var radioIDs: [UUID] {
        nearbyDevices.map(\.id) + [radioManager.lastPairedDeviceUUID].compactMap { $0 }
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
        let id = selectedRadio?.id ?? radioManager.lastPairedDeviceUUID
        let identity = id.map { LocalRadioID($0, among: radioIDs) }
        return VStack(alignment: .leading, spacing: 16) {
            radioFaceplate(identity: identity)
            if !isBusy, !radioManager.isConnected, canScan {
                Button("Reconnect", action: reconnectSavedRadio)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 12)
    }

    private func radioFaceplate(identity: LocalRadioID?) -> some View {
        let tint = identity?.tint ?? Color.accentColor
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 16))
        return layout {
            Image("UVProOutline")
                .resizable()
                .scaledToFit()
                .frame(width: 48, height: 48)
                .foregroundStyle(tint)
                .frame(width: 68, height: 72)
                .background(tint.opacity(0.12).gradient, in: RoundedRectangle(cornerRadius: 15))
                .overlay {
                    RoundedRectangle(cornerRadius: 15)
                        .strokeBorder(tint.opacity(0.22), lineWidth: 1)
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(selectedRadio?.name ?? (hasSavedRadio ? savedRadioName : "Radio"))
                    .font(.title3.weight(.semibold))
                identity?.label
                HStack(spacing: 6) {
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityHidden(true)
                    } else if radioManager.isConnected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .accessibilityHidden(true)
                    }
                    Text(connectionStatus)
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
            }
            .accessibilityElement(children: .combine)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var selectedRadio: DiscoveredDevice? {
        if let selectedDevice,
           selectedDevice.id == radioManager.lastPairedDeviceUUID ||
           (radioManager.isConnecting && !radioManager.isAutoReconnecting) {
            return selectedDevice
        }
        return nil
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
            let ids = radioIDs
            ForEach(nearbyDevices) { device in
                let identity = ids.count > 1 ? LocalRadioID(device.id, among: ids) : nil
                Button {
                    connectToDevice(device)
                } label: {
                    HStack(spacing: 12) {
                        radioIcon(tint: identity?.tint ?? Color.accentColor)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(device.name)
                                .font(.headline)
                                .foregroundStyle(Color.primary)
                            identity?.label
                            Text(signalLabel(for: device.rssi))
                                .font(.subheadline)
                                .foregroundStyle(Color.secondary)
                            if dynamicTypeSize.isAccessibilitySize { Text("Connect") }
                        }
                        Spacer(minLength: 0)
                        if !dynamicTypeSize.isAccessibilitySize { Text("Connect") }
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

    private func radioIcon(tint: Color) -> some View {
        Image("UVProOutline")
            .resizable()
            .scaledToFit()
            .frame(width: min(radioIconSize, 38), height: min(radioIconSize, 38))
            .foregroundStyle(tint)
            .accessibilityHidden(true)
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
