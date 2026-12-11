import SwiftUI
import AppKit
import UniformTypeIdentifiers
import FieldHTMacCore

struct AudioLevelMeter: View {
    let title: String
    let meter: MeterSnapshot
    var compact = false
    var idleLabel = "Not active"

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.1, paused: meter.timestamp == nil)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let rms = AudioLevel.decibels(meter.displayRMS(at: now))
            let peak = AudioLevel.decibels(meter.displayPeak(at: now))
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(title).font(.caption.weight(.semibold))
                    Spacer()
                    if meter.isClipping(at: now) { Text("CLIP").font(.caption2.bold()).foregroundStyle(.red) }
                    Text(meter.timestamp == nil ? idleLabel : rms <= -60 ? "Silent" : String(format: "%.0f dBFS", rms))
                        .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).monospacedDigit()
                }
                Canvas { context, size in
                    let count = 36
                    let width = size.width / Double(count)
                    for index in 0..<count {
                        let db = -60 + Double(index + 1) * 60 / Double(count)
                        let color: Color = db > -3 ? .red : db > -12 ? .orange : .green
                        let rect = CGRect(x: Double(index) * width, y: 0, width: max(1, width - 2), height: size.height)
                        context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(color.opacity(db <= rms ? 0.95 : 0.12)))
                    }
                    if peak > -60 {
                        let x = max(0, min(size.width - 2, (peak + 60) / 60 * size.width))
                        context.fill(Path(CGRect(x: x, y: 0, width: 2, height: size.height)), with: .color(.primary.opacity(0.8)))
                    }
                }.frame(height: compact ? 12 : 20).accessibilityHidden(true)
                if !compact {
                    HStack {
                        ForEach([-60, -36, -18, -6, 0], id: \.self) { value in
                            Text("\(value)").font(.system(.caption2, design: .monospaced)).foregroundStyle(.tertiary)
                            if value != 0 { Spacer() }
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title), \(rms <= -60 ? "silent" : String(format: "%.0f decibels below full scale", rms))\(meter.isClipping(at: now) ? ", clipping" : "")")
        }
    }
}

struct MacAudioConsoleView: View {
    @Bindable var session: MacRadioSession
    let onConnect: () -> Void
    @State private var importingAudio = false
    private var audio: MacAudioEngine { session.audio }

    var body: some View {
        @Bindable var audio = session.audio
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Audio Console").font(.title2.bold())
                        Text("Listen, check your microphone, and hold PTT to talk.").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if audio.connecting { ProgressView().controlSize(.small) }
                    if audio.receiveRequested, session.connected || session.connecting {
                        Button("Disable Audio", systemImage: "waveform") { audio.disable() }
                    }
                }
                setupBanner
                AudioConsoleGrid {
                    receivePanel
                    transmitPanel
                    microphonePanel
                    recordingPanel
                }
                streamPanel
            }.padding(24).frame(maxWidth: 1300).frame(maxWidth: .infinity)
        }
        .background(MacTheme.pageBackground)
        .onDisappear { audio.stopMicrophoneTest() }
        .fileImporter(isPresented: $importingAudio, allowedContentTypes: [.audio]) { result in
            guard case .success(let url) = result else { return }
            Task {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                guard session.canTransmit else { return }
                await audio.transmitFile(url)
            }
        }
    }

    @ViewBuilder private var setupBanner: some View {
        if session.audioReadiness != .ready {
            HStack(spacing: 14) {
                Image(systemName: "info.circle").font(.title3).foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.audioReadiness.title).font(.callout.weight(.semibold))
                    Text(session.audioReadiness.detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                switch session.audioReadiness {
                case .connectRadio, .audioUnavailable:
                    Button("Connect Radio", action: onConnect).buttonStyle(.borderedProminent)
                case .connecting:
                    Button("View Connection", action: onConnect)
                case .enableAudio:
                    Button("Enable Audio") { Task { await audio.enable() } }.buttonStyle(.borderedProminent)
                case .openingAudio: ProgressView().controlSize(.small)
                case .armPTT:
                    Button("Arm PTT") { session.transmitArmed = true }.buttonStyle(.bordered)
                case .ready, .transmitUnavailable: EmptyView()
                }
            }
            .padding(14).background(.blue.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var receivePanel: some View {
        @Bindable var audio = session.audio
        return MacPanel(spacing: 12, inset: 16) {
            HStack {
                Label("Receive Monitor", systemImage: "speaker.wave.2").font(.headline)
                Spacer()
                Text(!audio.enabled ? "OFF" : audio.transmitting ? "PAUSED FOR TX" : audio.monitor ? "MONITORING" : "MUTED")
                    .font(.caption2.bold()).foregroundStyle(audio.enabled && audio.monitor ? .green : .secondary)
            }
            AudioLevelMeter(title: "RX audio", meter: audio.receiveMeter, idleLabel: audio.enabled ? "No audio yet" : "Audio off")
            HStack {
                Text("Speaker monitor").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(audio.monitor ? "Mute" : "Unmute", systemImage: audio.monitor ? "speaker.slash" : "speaker.wave.2") { audio.monitor.toggle() }
            }.disabled(!audio.enabled)
            HStack {
                Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                Slider(value: $audio.volume, in: 0...1).accessibilityLabel("Receive monitor volume")
                Text("\(Int(audio.volume * 100))%").font(.system(.caption, design: .monospaced)).frame(width: 40)
            }.disabled(!audio.enabled)
            Divider()
            LabeledContent("Channel", value: session.activeChannel.map { $0.name.isEmpty ? "Channel \($0.channelID + 1)" : $0.name } ?? "No radio")
            LabeledContent("Receive", value: session.activeChannel.map { String(format: "%.5f MHz", $0.rxFreq) } ?? "--")
            LabeledContent("Radio signal", value: session.status.map { String(format: "%.0f%% RSSI", $0.rssi) } ?? "--")
            if let routing = audio.outputRouting {
                Picker("Receive Output", selection: Binding(get: { routing.selectedUID }, set: routing.select)) {
                    Text("System Default").tag(nil as String?)
                    ForEach(routing.devices) { device in Text(device.name).tag(Optional(device.id)) }
                    if let selected = routing.selectedUID, !routing.devices.contains(where: { $0.id == selected }) {
                        Text("Saved Output (Disconnected)").tag(Optional(selected))
                    }
                }
                LabeledContent("Current Output", value: routing.current?.name ?? "Unavailable")
            }
            Text("Levels are before speaker volume. Mute does not stop recording.")
                .font(.caption).foregroundStyle(.secondary)
        }.labeledContentStyle(AudioDetailStyle())
    }

    private var transmitPanel: some View {
        @Bindable var audio = session.audio
        return MacPanel(spacing: 12, inset: 16) {
            Label("Push to Talk", systemImage: "mic.fill").font(.headline)
            Toggle("Arm PTT", isOn: $session.transmitArmed)
                .disabled(!session.transmitArmed && (!session.connected || !audio.enabled || session.pttUnavailableReason != nil))
                .onChange(of: session.transmitArmed) { _, armed in if !armed { audio.stopTransmitting() } }
            Picker("PTT mode", selection: $audio.pttMode) { ForEach(PTTMode.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().disabled(audio.transmitting || audio.preparing)
            PushToTalkButton(session: session)
            TimelineView(.animation(minimumInterval: 0.1, paused: !audio.transmitting)) { _ in
                let elapsed = audio.transmitStartedAt.map { max(0, ProcessInfo.processInfo.systemUptime - $0) } ?? 0
                HStack {
                    Text(session.status?.isInTx == true ? "Radio confirms TX" : audio.transmitting ? "Streaming audio; RF not confirmed" : audio.canUsePTT ? "Ready for a deliberate PTT press" : "PTT is disarmed or unavailable")
                        .foregroundStyle(session.status?.isInTx == true ? .red : .secondary)
                    Spacer()
                    Text(audio.transmitting ? String(format: "%02d:%02d / 01:00", Int(elapsed) / 60, Int(elapsed) % 60) : "60 s limit")
                        .monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }.font(.caption)
            }
            if audio.transmitting || audio.preparing {
                Button("Stop Transmission", systemImage: "stop.fill", role: .destructive) { audio.stopTransmitting() }
            }
            if let channel = session.activeChannel {
                LabeledContent("Transmit", value: channel.txDisable ? "Receive only" : String(format: "%.5f MHz", channel.txFreq))
            }
            Text("Release to listen. Escape or Command-period stops TX. Transmit only where authorized.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var microphonePanel: some View {
        MacPanel(spacing: 12, inset: 16) {
            HStack {
                Label("Microphone", systemImage: "mic").font(.headline)
                Spacer()
                if audio.microphoneTesting { Text("TEST ONLY / NO RF").font(.caption2.bold()).foregroundStyle(.blue) }
            }
            AudioLevelMeter(title: "Mic input", meter: audio.inputMeter)
            Text("System default microphone").font(.caption).foregroundStyle(.secondary)
            if audio.microphoneTesting {
                Button(audio.microphoneTestPreparing ? "Cancel Microphone Setup" : "Stop Mic Test", systemImage: "stop.circle") { audio.stopMicrophoneTest() }
            } else {
                Button("Test Microphone", systemImage: "mic.badge.plus") { Task { await audio.startMicrophoneTest() } }
                    .disabled(audio.transmitting || audio.preparing)
            }
            Text("Check your input without transmitting. The test stops after 60 seconds.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Sound Settings...", systemImage: "slider.horizontal.3") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
            }.buttonStyle(.link)
        }
    }

    private var recordingPanel: some View {
        MacPanel(spacing: 12, inset: 16) {
            Label("Recording & Files", systemImage: "waveform.path").font(.headline)
            if audio.recordingPreparing || audio.recordingURL != nil {
                Label(audio.recordingPreparing ? "Opening recording..." : "Recording RX", systemImage: "record.circle.fill").foregroundStyle(.red)
                if let url = audio.recordingURL { Text(url.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                Button(audio.recordingPreparing ? "Cancel Recording" : "Stop Recording", systemImage: "stop.circle") { audio.stopRecording() }
            } else {
                Button("Record Receive Audio...", systemImage: "record.circle") {
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [.wav]; panel.nameFieldStringValue = "FieldHT-recording.wav"
                    if panel.runModal() == .OK, let url = panel.url { Task { await audio.record(to: url) } }
                }.disabled(!audio.enabled)
            }
            Divider()
            Button("Transmit Audio File...", systemImage: "doc.waveform") { importingAudio = true }
                .disabled(!audio.enabled || !session.canTransmit || audio.transmitting || audio.preparing)
            Text("Records RX to WAV, even while muted. Audio files are limited to 60 seconds.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var streamPanel: some View {
        MacPanel(spacing: 12, inset: 16) {
            DisclosureGroup {
              TimelineView(.periodic(from: .now, by: 1)) { _ in
                let stats = audio.receiveStatistics
                let age = stats.lastAudioAt.map { max(0, ProcessInfo.processInfo.systemUptime - $0) }
                let buffered = max(0, stats.bufferedMilliseconds - Int((age ?? 0) * 1000))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), alignment: .leading)], alignment: .leading, spacing: 12) {
                    metric("Transport", audio.enabled ? "Classic / SBC" : "Disabled")
                    metric("RX packets", "\(stats.frames)")
                    metric("Playout", "\(buffered) ms")
                    metric("Decode errors", "\(stats.decodeErrors)")
                    metric("Rebuffers", "\(stats.rebufferEvents)")
                    metric("Catch-up drops", "\(stats.discardedSamples / 32) ms")
                }
                Text(age.map { "Last RX audio \(Int($0)) s ago. Quiet periods are normal, not evidence of packet loss." } ?? "No receive audio yet. Statistics use incoming audio, not extra radio polling.")
                    .font(.caption).foregroundStyle(.secondary)
              }
            } label: {
                Label("Audio Link Details", systemImage: "dot.radiowaves.left.and.right").font(.callout.weight(.semibold))
            }
        }
    }
    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.body, design: .monospaced)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AudioDetailStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label.foregroundStyle(.secondary)
            Spacer(minLength: 12)
            configuration.content.monospacedDigit()
        }
    }
}

struct MacRadioAudioDock: View {
    @Bindable var session: MacRadioSession
    let openAudio: () -> Void
    let onConnect: () -> Void
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                AudioLevelMeter(title: "RX Monitor", meter: session.audio.receiveMeter, compact: true)
                HStack {
                    Button("Audio Console", systemImage: "waveform", action: openAudio).buttonStyle(.link)
                    Spacer()
                    if session.audio.enabled {
                        Button { session.audio.monitor.toggle() } label: {
                            Image(systemName: session.audio.monitor ? "speaker.wave.2" : "speaker.slash")
                        }.help(session.audio.monitor ? "Mute receive monitor" : "Unmute receive monitor")
                    }
                }.font(.caption)
            }.frame(maxWidth: 230)
            PushToTalkButton(session: session, compact: true).frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Arm PTT", isOn: $session.transmitArmed).toggleStyle(.switch).controlSize(.small)
                    .disabled(!session.transmitArmed && (!session.connected || !session.audio.enabled || session.pttUnavailableReason != nil))
                    .onChange(of: session.transmitArmed) { _, armed in if !armed { session.audio.stopTransmitting() } }
                if !session.connected {
                    Button(session.connecting ? "Connection..." : "Connect Radio", action: onConnect)
                } else if !session.audio.enabled {
                    Button("Enable Audio") { Task { await session.audio.enable() } }
                        .disabled(!session.supportsAudio || session.audio.connecting)
                } else { Text("\(session.audio.pttMode.rawValue)").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar).overlay(alignment: .top) { Divider() }
    }
}
