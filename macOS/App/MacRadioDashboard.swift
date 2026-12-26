import SwiftUI
import FieldHTAPRSUI
import FieldHTProtocol
import FieldHTMacCore

enum MacTheme {
    static let orange = Color(red: 0.96, green: 0.48, blue: 0.19)
    static var pageBackground: LinearGradient {
        LinearGradient(colors: [Color(nsColor: .windowBackgroundColor), Color(nsColor: .controlBackgroundColor).opacity(0.6)],
                       startPoint: .top, endPoint: .bottom)
    }
}

struct MacPanel<Content: View>: View {
    let content: Content
    var spacing: CGFloat
    var inset: CGFloat
    init(spacing: CGFloat = 16, inset: CGFloat = 20, @ViewBuilder content: () -> Content) {
        self.spacing = spacing; self.inset = inset; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(inset).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(.primary.opacity(0.05), lineWidth: 1))
    }
}

struct MacRadioDashboard: View {
    @Bindable var session: MacRadioSession
    let onConnect: () -> Void
    let onChannels: () -> Void
    @State private var localSquelch = 0.0
    private var scanning: Bool { session.settings?.scan == true || session.status?.isScan == true }
    private var busy: Bool { session.performingCommand || session.audio.transmitting || session.audio.preparing }

    var body: some View {
        if session.connected {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    MacMemoryGroupView(session: session)
                    HStack {
                        Button {
                            Task { await session.updateSettings { $0.doubleChannel = session.dualWatch ? 0 : 1 } }
                        } label: {
                            Label(session.modeLabel, systemImage: scanning ? "dot.radiowaves.left.and.right" : session.dualWatch ? "rectangle.split.2x1" : "rectangle")
                                .font(.headline).padding(.vertical, 6)
                        }
                        .tint(scanning ? .orange : session.dualWatch ? .green : .secondary)
                        .disabled(scanning || busy)
                        Spacer()
                        Text(session.connectedName).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 16) {
                        MacChannelCard(session: session, side: .a)
                        if session.dualWatch { MacChannelCard(session: session, side: .b) }
                    }
                    HStack(alignment: .top, spacing: 16) {
                        MacPanel {
                            Text("Quick Actions").font(.headline)
                            Toggle(isOn: Binding(get: { scanning }, set: { value in Task { await session.setScanning(value) } })) {
                                Label("Scan", systemImage: "dot.radiowaves.left.and.right")
                            }.disabled(busy)
                            HStack {
                                Button("Previous", systemImage: "chevron.left") { step(-1) }
                                Button("Next", systemImage: "chevron.right") { step(1) }
                            }.disabled(session.memoryChannels.isEmpty || busy)
                            Text("Channel Navigation").font(.caption).foregroundStyle(.secondary)
                        }
                        MacPanel {
                            HStack { Text("Squelch Level").font(.headline); Spacer(); Text("\(Int(localSquelch))").font(.title3.bold()) }
                            Slider(value: $localSquelch, in: 0...9, step: 1) { editing in
                                if !editing { let value = Int(localSquelch); Task { await session.updateSettings { $0.squelchLevel = value } } }
                            }.disabled(busy).accessibilityLabel("Squelch Level")
                            HStack {
                                Text("Signal Strength").font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Text(RadioPresentation.sMeterLabel(forPercent: Int(session.status?.rssi ?? 0))).font(.caption.monospaced().bold())
                            }
                            ProgressView(value: max(0, min(100, session.status?.rssi ?? 0)), total: 100).tint(.green)
                                .accessibilityLabel("Radio signal strength")
                        }
                    }
                    Button("Manage Channels", systemImage: "list.number", action: onChannels)
                }
                .padding(24).frame(maxWidth: 1400).frame(maxWidth: .infinity)
            }
            .background(MacTheme.pageBackground)
            .onAppear { localSquelch = Double(session.settings?.squelchLevel ?? 0) }
            .onChange(of: session.settings?.squelchLevel) { _, value in localSquelch = Double(value ?? 0) }
        } else {
            MacDisconnectedView(session: session, onConnect: onConnect)
        }
    }

    private func step(_ direction: Int) {
        let memories = session.memoryChannels
        guard !memories.isEmpty else { return }
        let side: MacChannelSide = session.isActive(.b) ? .b : .a
        let position = memories.firstIndex { $0.channelID == session.channel(for: side)?.channelID } ?? 0
        let target = (position + direction + memories.count) % memories.count
        Task { await session.selectChannel(memories[target].channelID, side: side) }
    }
}

struct MacMemoryGroupView: View {
    @Bindable var session: MacRadioSession
    private var busy: Bool { session.performingCommand || session.audio.transmitting || session.audio.preparing }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Memory Group").font(.headline)
            MacPanel {
                HStack(spacing: 12) {
                    Text("\(session.activeRegion + 1).")
                        .font(.system(.subheadline, design: .monospaced)).padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.quaternary, in: Capsule())
                    Picker("Memory Group", selection: Binding(get: { session.activeRegion }, set: { region in Task { await session.setRegion(region) } })) {
                        ForEach(session.regionNames.indices, id: \.self) { index in Text(session.regionNames[index]).tag(index) }
                    }.labelsHidden().frame(maxWidth: 400)
                        .disabled(session.loadingChannels || busy || session.audio.enabled)
                    Spacer()
                    if session.loadingChannels { ProgressView().controlSize(.small) }
                }
            }
        }
    }
}

private struct VFOEditorRequest: Identifiable {
    let channel: Channel
    var id: Int { channel.channelID }
}

private struct MacChannelCard: View {
    @Bindable var session: MacRadioSession
    let side: MacChannelSide
    @State private var editor: VFOEditorRequest?
    private var channel: Channel? { session.channel(for: side) }
    private var vfo: Bool { channel?.channelID == side.vfoID }
    private var active: Bool { session.isActive(side) }
    private var busy: Bool { session.performingCommand || session.audio.transmitting || session.audio.preparing }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button {
                    if session.dualWatch { Task { await session.updateSettings { $0.doubleChannel = side == .a ? 1 : 2 } } }
                } label: {
                    HStack {
                        Text("Channel \(side.rawValue)").font(.headline)
                        if active, session.status?.isInRx == true { Image(systemName: "speaker.wave.2.fill") }
                        if active, session.audio.transmitting || session.status?.isInTx == true { Image(systemName: "mic.fill").foregroundStyle(.red) }
                    }.foregroundStyle(active ? .green : .blue)
                }.buttonStyle(.plain).disabled(busy)
                Spacer()
                Button { Task { await session.toggleVFO(side) } } label: {
                    Label(vfo ? "VFO" : "MEM", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 4)
                        .background((vfo ? MacTheme.orange : Color.blue).opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain).disabled(busy || !session.canTryVFO)
                .accessibilityLabel(vfo ? "Switch Channel \(side.rawValue) to memory mode" : "Switch Channel \(side.rawValue) to VFO mode")
            }
            VStack(alignment: .leading, spacing: 6) {
                if let channel {
                    Text(vfo ? "VFO Mode" : channel.name.isEmpty ? "Channel \(channel.channelID + 1)" : channel.name)
                        .font(vfo ? .caption : .title2.bold()).foregroundStyle(vfo ? MacTheme.orange : .primary)
                    Text(String(format: "%.5f MHz", channel.rxFreq))
                        .font(.system(size: vfo ? 27 : 22, weight: vfo ? .bold : .medium, design: .monospaced))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                    Text(channel.txDisable ? "Receive only" : String(format: "TX %.5f MHz", channel.txFreq))
                        .font(.caption).foregroundStyle(.secondary)
                    if session.deviceInfo?.firmwareVersion == 147, channel.reverseFrequency == true {
                        Label("Reverse Frequency", systemImage: "arrow.left.arrow.right")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    ProgressView("Loading channel...").controlSize(.small)
                }
            }.frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
            if vfo {
                Button("Change") { if let channel { editor = VFOEditorRequest(channel: channel) } }
                    .buttonStyle(.borderedProminent).tint(MacTheme.orange).disabled(busy || channel == nil)
            } else {
                Menu {
                    ForEach(session.memoryChannels) { memory in
                        Button(RadioPresentation.channelMenuLabel(channelID: memory.channelID, name: memory.name)) {
                            Task { await session.selectChannel(memory.channelID, side: side) }
                        }
                    }
                } label: { Text("Change").frame(maxWidth: .infinity) }
                .menuStyle(.borderlessButton).padding(8).background(.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                .disabled(busy || session.memoryChannels.isEmpty)
            }
        }
        .padding(20).frame(maxWidth: .infinity, minHeight: 210, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(active ? Color.green : .secondary.opacity(0.12), lineWidth: active ? 2 : 1))
        .sheet(item: $editor) { request in MacVFOEditor(session: session, channel: request.channel) }
    }
}

private struct MacVFOEditor: View {
    let session: MacRadioSession
    let channel: Channel
    @Environment(\.dismiss) private var dismiss
    @State private var lockout: Bool
    @State private var emphasis: Bool
    @State private var rx: String
    @State private var tx: String
    init(session: MacRadioSession, channel: Channel) {
        self.session = session; self.channel = channel
        _lockout = State(initialValue: channel.busyChannelLockout == true)
        _emphasis = State(initialValue: !channel.preDeEmphBypass)
        _rx = State(initialValue: String(format: "%.5f", channel.rxFreq))
        _tx = State(initialValue: String(format: "%.5f", channel.txFreq))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("VFO Free Tune").font(.title2.bold())
            Form {
                TextField("Receive (MHz)", text: $rx).disabled(channel.fixedFreq)
                TextField("Transmit (MHz)", text: $tx).disabled(channel.fixedFreq)
                if session.deviceInfo?.firmwareVersion == 147 {
                    Toggle("Busy Channel Lockout", isOn: $lockout)
                    Toggle("Pre/De-emphasis", isOn: $emphasis)
                }
                LabeledContent("TX Power", value: channel.transmitPower.rawValue)
            }
            Text("Existing tones, bandwidth and transmit power are preserved. Frequencies are checked against the radio's advertised ranges.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Tune") {
                    guard let rx = Double(rx), let tx = Double(tx), rx.isFinite, tx.isFinite else { return }
                    var edited = channel
                    if !channel.fixedFreq {
                        edited.rxFreq = rx
                        edited.txFreq = tx
                    }
                    if session.deviceInfo?.firmwareVersion == 147 {
                        edited.busyChannelLockout = lockout
                        edited.preDeEmphBypass = !emphasis
                    }
                    Task {
                        await session.updateVFO(edited, replacing: channel)
                        if session.error == nil { dismiss() }
                    }
                }.keyboardShortcut(.defaultAction)
                    .disabled(Double(rx)?.isFinite != true || Double(tx)?.isFinite != true || session.performingCommand)
            }
            if let error = session.error { Text(error).foregroundStyle(.red).font(.caption) }
        }.padding(24).frame(width: 460)
    }
}

struct MacDisconnectedView: View {
    let session: MacRadioSession
    let onConnect: () -> Void
    private let features: [(String, String, String, Color)] = [
        ("list.bullet.rectangle.portrait", "Zones & Channels", "Named memory groups, Channel A/B and a desktop channel table.", .blue),
        ("waveform.path.badge.plus", "VFO Free Tune", "Switch between memory and VFO without losing your selection.", .orange),
        ("waveform", "Mac Audio", "Monitor radio audio, transmit your microphone and record to WAV.", .green),
        ("paperplane.fill", "Digital Packets", "Hardware AX.25/APRS and experimental audio AFSK 1200.", .cyan)
    ]
    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                RadioArtwork.handheld.resizable().scaledToFit().frame(width: 48, height: 48).foregroundStyle(.secondary)
                    .frame(width: 96, height: 96).background(Color(nsColor: .controlBackgroundColor), in: Circle())
                VStack(spacing: 6) {
                    Text("FieldHT").font(.largeTitle.bold())
                    Text("Full radio control over Bluetooth.\nThe familiar iPhone controls, with room for more on Mac.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                }
                if session.connecting {
                    ProgressView(session.connectionMessage)
                    Button("Cancel Connection", role: .cancel) { session.disconnect() }
                }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                    ForEach(features.indices, id: \.self) { index in
                        let feature = features[index]
                        MacPanel {
                            Image(systemName: feature.0).font(.title3.weight(.semibold)).foregroundStyle(.white)
                                .frame(width: 38, height: 38).background(feature.3, in: RoundedRectangle(cornerRadius: 9))
                            Text(feature.1).font(.headline)
                            Text(feature.2).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }.frame(maxHeight: .infinity, alignment: .top)
                    }
                }
                Button("Connect Your Radio", systemImage: "antenna.radiowaves.left.and.right", action: onConnect)
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }.padding(32).frame(maxWidth: 850).frame(maxWidth: .infinity)
        }.background(MacTheme.pageBackground)
    }
}
