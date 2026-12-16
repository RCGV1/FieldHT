import SwiftUI
import AppKit
import UniformTypeIdentifiers
import FieldHTProtocol
import FieldHTMacCore

enum WorkspacePage: String, CaseIterable, Identifiable {
    case radio = "Radio", channels = "Channels", connection = "Connect", settings = "Settings"
    case audio = "Audio", digital = "Digital", firmware = "Firmware", activity = "Activity"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .radio: return "radio"
        case .channels: return "list.number"
        case .audio: return "waveform"
        case .digital: return "paperplane.fill"
        case .firmware: return "cpu"
        case .connection: return "antenna.radiowaves.left.and.right"
        case .settings: return "gearshape.fill"
        case .activity: return "list.bullet.rectangle"
        }
    }
}

struct MacWorkspaceView: View {
    @Bindable var session: MacRadioSession
    @Binding var page: WorkspacePage?

    var body: some View {
        NavigationSplitView {
            List(selection: $page) {
                Section("FieldHT") {
                    ForEach([WorkspacePage.radio, .channels, .connection, .settings]) { item in
                        Label(item.rawValue, systemImage: item.symbol).tag(item)
                    }
                }
                Section("Mac Tools") {
                    ForEach([WorkspacePage.audio, .digital, .firmware, .activity]) { item in
                        Label(item.rawValue, systemImage: item.symbol).tag(item)
                    }
                }
            }
            .navigationTitle("FieldHT")
            .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 260)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(session.connected ? session.connectedName : "No radio connected",
                          systemImage: session.connected ? "circle.fill" : "circle")
                        .foregroundStyle(session.connected ? .green : .secondary)
                    Text(session.connectionMessage).font(.caption).foregroundStyle(.secondary)
                }
                .font(.callout).padding().frame(maxWidth: .infinity, alignment: .leading)
            }
        } detail: {
            Group {
                switch page ?? .connection {
                case .connection: MacConnectionView(session: session)
                case .radio:
                    MacRadioDashboard(session: session, onConnect: { page = .connection }, onChannels: { page = .channels })
                case .channels:
                    if session.connected {
                        VStack(spacing: 16) {
                            MacMemoryGroupView(session: session)
                            MacChannelTableView(session: session)
                                .background(.background, in: RoundedRectangle(cornerRadius: 16))
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                        }
                        .padding(24)
                        .background(MacTheme.pageBackground)
                    } else {
                        MacDisconnectedView(session: session, onConnect: { page = .connection })
                    }
                case .settings: MacSettingsView(session: session, onConnect: { page = .connection })
                case .audio: MacAudioConsoleView(session: session, onConnect: { page = .connection })
                case .digital: MacDigitalView(session: session)
                case .firmware:
                    if session.isOffline {
                        ContentUnavailableView("Offline Radio Fixture", systemImage: "cpu")
                    } else {
                        MacFirmwareUpdateView(session: session)
                    }
                case .activity: MacActivityView(session: session)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if page == .radio { MacRadioAudioDock(session: session, openAudio: { page = .audio }, onConnect: { page = .connection }) }
            }
            .navigationTitle(page == .radio ? "Radio Control" : (page ?? .connection).rawValue)
            .toolbar {
                ToolbarItemGroup {
                    if session.connected { MacGlobalStatus(session: session) }
                    if session.audio.transmitting {
                        Button("Stop Transmission", systemImage: "stop.fill") { session.audio.stopTransmitting() }
                            .tint(.red)
                    }
                    if session.connecting || session.connected {
                        Button(session.connecting ? "Cancel" : "Disconnect") { session.disconnect() }
                    }
                }
            }
        }
        .frame(minWidth: 850, minHeight: 600)
        .task { session.refreshDevices() }
        .alert("FieldHT", isPresented: Binding(
            get: { session.error != nil || session.audio.error != nil },
            set: { if !$0 { session.error = nil; session.audio.error = nil } }
        )) {
            Button("OK") { session.error = nil; session.audio.error = nil }
        } message: { Text(session.error ?? session.audio.error ?? "") }
    }
}

private struct MacGlobalStatus: View {
    let session: MacRadioSession
    var body: some View {
        let transmitting = session.audio.transmitting || session.status?.isInTx == true
        let receiving = session.status?.isInRx == true
        HStack(spacing: 10) {
            Circle().fill(transmitting ? Color.red : receiving ? .green : .secondary).frame(width: 7, height: 7)
            Text(transmitting ? "TX" : receiving ? "RX" : "Standby").fontWeight(.semibold)
            Divider().frame(height: 12)
            Label(session.battery, systemImage: "battery.100")
            if session.audio.enabled { Image(systemName: "waveform").foregroundStyle(.blue).accessibilityLabel("Bluetooth audio enabled") }
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 10).padding(.vertical, 6).background(.thinMaterial, in: Capsule())
    }
}

private struct MacConnectionView: View {
    @Bindable var session: MacRadioSession
    @State private var showAllDevices = false
    private var visibleRadios: [PairedRadio] { session.radios.filter { session.isOffline || showAllDevices || $0.isLikelyRadio } }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                MacPanel {
                    HStack(alignment: .top, spacing: 16) {
                        Image(systemName: session.connected ? "checkmark.circle.fill" : "antenna.radiowaves.left.and.right")
                            .font(.title2).foregroundStyle(session.connected ? .green : MacTheme.orange)
                            .frame(width: 52, height: 52)
                            .background((session.connected ? Color.green : MacTheme.orange).opacity(0.13), in: Circle())
                        VStack(alignment: .leading, spacing: 6) {
                            Text(session.connected ? "CONNECTED RADIO" : "RADIO").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(session.connected ? session.connectedName : "Connect your radio").font(.title2.bold())
                            Text(session.connecting ? session.connectionMessage : session.connected
                                 ? "Ready to control your radio. Disconnect here to switch devices."
                                 : "Pair your radio with this Mac, then select it below. Audio uses a separate Bluetooth Classic link.")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    if session.connecting {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(session.connectionMessage).foregroundStyle(.secondary)
                            Spacer()
                            Button("Cancel Connection", role: .cancel) { session.disconnect() }
                        }
                    } else if session.connected {
                        HStack {
                            Button("Disconnect", systemImage: "xmark.circle", role: .destructive) { session.disconnect() }
                            #if DEBUG
                            if session.isOffline {
                                Button("Interrupt Fixture Link") { session.interruptOfflineLink() }
                            }
                            #endif
                        }
                    }
                    Toggle("Reconnect Automatically", isOn: $session.autoReconnect)
                    Text(session.isOffline
                         ? "This in-process peer lets you test settings and channel programming."
                         : "Automatic attempts stop after three failures. Cancel stops this session without forgetting your Mac's Bluetooth pairing.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(session.isOffline ? "Offline Radio Fixture" : "Paired Radios").font(.headline)
                MacPanel {
                    HStack {
                        if !session.isOffline {
                            Button("Bluetooth Settings...", systemImage: "gearshape") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!)
                            }
                        }
                        Button("Refresh", systemImage: "arrow.clockwise") { session.refreshDevices() }
                        Spacer()
                        Toggle("Show all devices", isOn: $showAllDevices).toggleStyle(.checkbox)
                    }
                    if visibleRadios.isEmpty {
                        ContentUnavailableView("No paired radios", systemImage: "antenna.radiowaves.left.and.right",
                                               description: Text("Pair your radio in Bluetooth Settings, then refresh. For a custom name, turn on Show all devices."))
                    }
                    ForEach(visibleRadios) { radio in
                        Divider()
                        HStack(spacing: 14) {
                            Image(systemName: "radio").font(.title2).foregroundStyle(.blue)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(radio.name).font(.headline)
                                Text("\(radio.id)  \(radio.hasAudioService ? "Radio audio available" : "Compatibility checked on connection")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Connect") { session.connect(to: radio) }.buttonStyle(.borderedProminent)
                                .disabled(session.connecting)
                        }.padding(.vertical, 6)
                    }
                }
                if let info = session.deviceInfo {
                    Text("Connected Radio").font(.headline)
                    MacPanel {
                        LabeledContent("Product", value: String(info.productID))
                        LabeledContent("Firmware", value: String(info.firmwareVersion))
                        LabeledContent("Hardware", value: String(info.hardwareVersion))
                        LabeledContent("Audio", value: session.supportsAudio ? "BS AOC available" : "Not advertised by this radio")
                    }
                }
            }
            .padding(24).frame(maxWidth: 1000)
            .frame(maxWidth: .infinity)
        }.background(MacTheme.pageBackground)
    }
}

struct MacChannelTableView: View {
    @Bindable var session: MacRadioSession
    @State private var selected: Int?
    @State private var search = ""
    @State private var showBulk = false
    private var rows: [Channel] {
        session.memoryChannels.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || String($0.channelID + 1).contains(search) }
    }
    var body: some View {
        if session.connected {
            VStack(spacing: 0) {
                HStack {
                    TextField("Find a channel", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                    Spacer()
                    if session.loadingChannels { ProgressView().controlSize(.small) }
                    Button("Bulk Channels…", systemImage: "square.stack") { showBulk = true }
                        .disabled(session.loadingChannels || session.performingCommand || session.audio.enabled || session.audio.preparing)
                    Button("Refresh Channels", systemImage: "arrow.clockwise") { session.refreshChannels(refreshGroupNames: true) }
                        .disabled(session.loadingChannels || session.audio.enabled)
                    Button(session.settings?.scan == true ? "Stop Scan" : "Start Scan") {
                        Task { await session.setScanning(session.settings?.scan != true) }
                    }.disabled(session.performingCommand || session.audio.transmitting)
                }.padding()
                Table(rows, selection: $selected) {
                    TableColumn("Channel") { Text(String($0.channelID + 1)).monospacedDigit() }.width(65)
                    TableColumn("Name", value: \.name)
                    TableColumn("Receive") { Text(String(format: "%.5f", $0.rxFreq)).monospacedDigit() }
                    TableColumn("Transmit") { Text($0.txDisable ? "Disabled" : String(format: "%.5f", $0.txFreq)).monospacedDigit() }
                    TableColumn("Mode") { Text($0.rxMod.rawValue) }.width(60)
                    TableColumn("TX Power") { Text($0.transmitPower.rawValue) }.width(75)
                }
                HStack {
                    Text(session.channelLoadMessage).foregroundStyle(.secondary).font(.caption)
                    Spacer()
                    Button("Tune Selected Channel") { if let selected { Task { await session.selectChannel(selected) } } }
                        .disabled(selected == nil || session.performingCommand || session.audio.transmitting)
                }.padding()
                if session.audio.enabled {
                    Text("Full channel refresh is paused while audio is enabled to keep Bluetooth traffic low.")
                        .font(.caption).foregroundStyle(.secondary).padding(.bottom)
                }
            }
            .sheet(isPresented: $showBulk) { MacBulkChannelsView(session: session) }
        } else {
            ContentUnavailableView("Connect a radio", systemImage: "radio", description: Text("Choose a paired radio in Connection to load its channels."))
        }
    }
}

extension Channel: Identifiable {
    public var id: Int { channelID }
}

private struct TransmitPermissionView: View {
    @Bindable var session: MacRadioSession
    var body: some View {
        Toggle("Enable transmission", isOn: $session.transmitArmed)
            .onChange(of: session.transmitArmed) { _, armed in if !armed { session.audio.stopTransmitting() } }
        Text("Transmit only where you are authorized. Check the radio's selected channel and transmit frequency. Switching away from FieldHT stops audio transmission and disarms it.")
            .font(.caption).foregroundStyle(.secondary)
        if let channel = session.activeChannel {
            LabeledContent("Transmit frequency", value: channel.txDisable ? "Disabled" : String(format: "%.5f MHz", channel.txFreq))
        }
    }
}

private struct MacDigitalView: View {
    @Bindable var session: MacRadioSession
    @AppStorage("FieldHT.mac.sourceCallsign") private var source = ""
    @AppStorage("FieldHT.mac.packetDestination") private var destination = "APFHT1"
    @AppStorage("FieldHT.mac.packetPath") private var path = ""
    @State private var information = ""
    @State private var mode = DigitalTransmitMode.radioTNC
    private var byteCount: Int? { (try? DigitalPacket.build(source: source, destination: destination, path: path, information: information))?.count }
    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("AX.25 / APRS Packet") {
                    Picker("Transmit path", selection: $mode) { ForEach(DigitalTransmitMode.allCases) { Text($0.rawValue).tag($0) } }
                    TextField("Your callsign / SSID", text: $source)
                    TextField("Destination", text: $destination)
                    TextField("Digipeater path (optional)", text: $path)
                    TextField("Information (printable ASCII)", text: $information, axis: .vertical).lineLimit(3...6)
                    LabeledContent("AX.25 frame", value: byteCount.map { "\($0) / 330 bytes" } ?? "Check callsigns, path and message")
                    Text(mode == .radioTNC ? "Uses the radio's hardware TNC. Accepted packets are shown as Queued until the radio reports transmission."
                         : "Experimental Bell 202 software modem: HDLC, CRC-16, bit stuffing and NRZI at 1200 baud, carried over SBC audio. On-air interoperability still needs hardware validation.")
                        .font(.caption).foregroundStyle(.secondary)
                    TransmitPermissionView(session: session)
                    HStack {
                        Button("Send Packet", systemImage: "paperplane.fill") {
                            Task { await session.sendPacket(source: source, destination: destination, path: path, information: information, mode: mode) }
                        }.disabled(!session.canTransmit || byteCount == nil || session.audio.transmitting || session.audio.preparing || (mode == .audioAFSK && !session.audio.enabled))
                        if session.audio.transmitting { Button("Stop", role: .destructive) { session.audio.stopTransmitting() } }
                    }
                }
            }.formStyle(.grouped)
            Divider()
            PacketHistoryView(packets: session.packets).frame(minHeight: 160, maxHeight: .infinity)
        }
    }
}

private struct PacketHistoryView: View {
    let packets: [PacketEntry]
    var body: some View {
        if packets.isEmpty {
            ContentUnavailableView("No packets yet", systemImage: "tray", description: Text("Received AX.25 packets and hardware TNC transmit confirmations appear here."))
        } else {
            List(packets) { packet in
                HStack(alignment: .top, spacing: 12) {
                    Text(packet.direction.rawValue).font(.caption.bold()).frame(width: 45)
                        .foregroundStyle(packet.direction == .received ? .green : .secondary)
                    Text(packet.description).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    Spacer()
                    Text(packet.date, style: .time).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct MacActivityView: View {
    let session: MacRadioSession
    var body: some View {
        List(session.log) { entry in
            HStack(alignment: .top) {
                Text(entry.date, style: .time).monospacedDigit().foregroundStyle(.secondary)
                Text(entry.message).textSelection(.enabled)
            }
        }.overlay {
            if session.log.isEmpty { ContentUnavailableView("No activity", systemImage: "list.bullet.rectangle", description: Text("Connection and protocol diagnostics appear here.")) }
        }
    }
}
