#if DEBUG && (os(macOS) || targetEnvironment(simulator))
import SwiftUI
#if os(macOS)
import FieldHTMacCore
#endif
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct LocalSimulatorView: View {
    private struct Snapshot: Decodable, Equatable {
        struct Service: Decodable, Equatable, Identifiable {
            let uuid: String
            let startHandle: Int
            let endHandle: Int
            var id: Int { startHandle }
        }

        struct VirtualRF: Decodable, Equatable {
            let handset: String
            let peer: String
            let channelHz: Int?
        }

        let status: String
        let png: Data?
        let phase: String?
        let guestMilliseconds: Int?
        let services: [Service]?
        let keys: [String]?
        let rawKeys: [String]?
        let busy: Bool?
        let revision: Int?
        let canInspectGatt: Bool?
        let virtualRF: VirtualRF?

        func permits(_ command: String) -> Bool {
            if command.hasPrefix("raw-") { return rawKeys?.contains(String(command.dropFirst(4))) == true }
            return keys?.contains(command) == true
        }
    }

    @State private var snapshot: Snapshot?
    @State private var message = "Looking for the local simulator…"
    @State private var pendingRevision: Int?
    @State private var pendingAccepted = false
    #if os(macOS)
    @State private var radioFoundryState: RadioFoundryATTState?
    @State private var kissTestPacket: String?
    @State private var radioFoundryError: String?
    @State private var readingRadioFoundry = false
    #endif
    private var endpoint: URL {
        let setting = ProcessInfo.processInfo.environment["FIELDHT_LOCAL_SIMULATOR_PORT"]
        let port = setting.flatMap(UInt16.init).flatMap { $0 >= 1024 ? $0 : nil } ?? 8770
        return URL(string: "http://127.0.0.1:\(port)/v1/panel")!
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Label(message, systemImage: "laptopcomputer")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("local-simulator-status")
                    if let snapshot {
                        if let png = snapshot.png, let panel = panelImage(png) {
                            panel
                                .resizable()
                                .interpolation(.none)
                                .scaledToFit()
                                .frame(maxWidth: .infinity)
                                .clipShape(.rect(cornerRadius: 10))
                                .accessibilityLabel("Live UV-Pro firmware panel")
                        }
                        if let phase = snapshot.phase, let ms = snapshot.guestMilliseconds {
                            LabeledContent(phase.capitalized, value: "\(ms) ms")
                        }
                        keypad(snapshot)
                        if let rf = snapshot.virtualRF, let channel = rf.channelHz {
                            LabeledContent("Virtual RF \(rf.handset.uppercased())") {
                                Text("\(Double(channel) / 1_000_000, specifier: "%.5f") MHz")
                            }
                                .accessibilityIdentifier("local-simulator-rf-state")
                            HStack {
                                Button(rf.handset == "tx" ? "Stop TX" : "Virtual PTT") {
                                    send(rf.handset == "tx" ? "rf-ptt-off" : "rf-ptt-on",
                                         title: "Updating virtual PTT…", frame: snapshot)
                                }
                                Spacer()
                                Button(rf.peer == "tx" ? "Stop test carrier" : "Send test carrier") {
                                    send(rf.peer == "tx" ? "rf-peer-off" : "rf-peer-on",
                                         title: "Updating the test carrier…", frame: snapshot)
                                }
                            }
                            .disabled(!acceptsInput(snapshot))
                        }
                        if snapshot.canInspectGatt == true {
                            Button("Inspect Firmware GATT", systemImage: "list.bullet.rectangle") {
                                send("inspect-gatt", title: "Reading firmware GATT…", frame: snapshot)
                            }
                            .disabled(!acceptsInput(snapshot))
                        }
                        if let services = snapshot.services, !services.isEmpty {
                            Text("Firmware GATT").font(.headline)
                            ForEach(services) { service in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(service.uuid).font(.caption.monospaced()).textSelection(.enabled)
                                    Text("Handles \(service.startHandle)–\(service.endHandle)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    #if os(macOS)
                    radioFoundryControls
                    #endif
                    Text("Simulator keypad and firmware display")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .navigationTitle("Local Simulator")
        }
        .task { await followSimulator() }
    }

    #if os(macOS)
    private var radioFoundryControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("RadioFoundry · Firmware ATT").font(.headline)
            Button("Read live radio state", systemImage: "antenna.radiowaves.left.and.right") {
                Task { await readRadioFoundry() }
            }
            .disabled(readingRadioFoundry)
            Button("Read KISS test packet", systemImage: "waveform") {
                Task { await readRadioFoundryKISS() }
            }
            .disabled(readingRadioFoundry)
            if let packet = kissTestPacket {
                Text(packet).font(.caption.monospaced())
            }
            if let state = radioFoundryState {
                let mode = state.transmitting ? "TX" : state.receiving ? "RX" : "Idle"
                LabeledContent(mode) {
                    Text("\(Double(state.frequencyHz) / 1_000_000, specifier: "%.5f") MHz · RSSI \(state.rssi)")
                }
                .accessibilityIdentifier("radiofoundry-firmware-att-state")
            }
            if let error = radioFoundryError {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func readRadioFoundryKISS() async {
        readingRadioFoundry = true
        radioFoundryError = nil
        defer { readingRadioFoundry = false }
        do {
            let frame = try await RadioFoundryATTClient().readKISSTestPacket()
            kissTestPacket = "\(frame.source.displayValue)>\(frame.destination.displayValue):\(frame.information)"
        } catch {
            kissTestPacket = nil
            radioFoundryError = error.localizedDescription
        }
    }

    private func readRadioFoundry() async {
        readingRadioFoundry = true
        radioFoundryError = nil
        defer { readingRadioFoundry = false }
        do {
            let client = RadioFoundryATTClient()
            try await client.connect()
            radioFoundryState = try await client.readState()
        } catch {
            radioFoundryState = nil
            radioFoundryError = error.localizedDescription
        }
    }
    #endif

    private func panelImage(_ png: Data) -> Image? {
        #if os(macOS)
        NSImage(data: png).map(Image.init(nsImage:))
        #else
        UIImage(data: png).map(Image.init(uiImage:))
        #endif
    }

    private func keypad(_ frame: Snapshot) -> some View {
        VStack(spacing: 6) {
            key("arrow.up", "Up", ["raw-up", "up"], frame)
            HStack {
                key("list.bullet", "Menu / OK", ["raw-menu", "select", "menu"], frame)
                key("arrow.left", "Left", ["raw-left", "previous", "left"], frame)
                key("arrow.right", "Right", ["raw-right", "next", "right"], frame)
                key("arrow.uturn.backward", "Back", ["raw-back", "back", "return"], frame)
            }
            key("arrow.down", "Down", ["raw-down", "down"], frame)
            if let raw = frame.rawKeys {
                HStack {
                    ForEach(["ptt", "p1", "p2"].filter(raw.contains), id: \.self) { contact in
                        rawButton(contact == "ptt" ? "Stock PTT" : contact.uppercased(), contact, frame)
                    }
                }
                if raw.contains(where: { $0.hasPrefix("digit") }) {
                    Grid(horizontalSpacing: 12, verticalSpacing: 7) {
                        ForEach([["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["*", "0", "#"]],
                                id: \.self) { row in
                            GridRow {
                                ForEach(row, id: \.self) { digit in
                                    rawButton(digit, digit == "*" ? "star" : digit == "#" ? "hash" : "digit" + digit, frame)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func rawButton(_ title: String, _ contact: String, _ frame: Snapshot) -> some View {
        let command = "raw-" + contact
        return Button {
            send(command, title: "Pressing \(title)…", frame: frame)
        } label: {
            Text(title).frame(minWidth: 32, minHeight: 29)
        }
        .buttonStyle(.bordered)
        .disabled(!frame.permits(command) || !acceptsInput(frame))
        .accessibilityIdentifier("local-simulator-key-\(contact)")
    }

    private func key(_ icon: String, _ title: String, _ choices: [String], _ frame: Snapshot) -> some View {
        let command = choices.first { frame.permits($0) }
        return Button {
            if let command { send(command, title: "Pressing \(title)…", frame: frame) }
        } label: {
            Image(systemName: icon).frame(minWidth: 25, minHeight: 30)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityLabel(title)
        .accessibilityIdentifier("local-simulator-key-\(choices[0])")
        .disabled(command == nil || !acceptsInput(frame))
    }

    private func acceptsInput(_ frame: Snapshot) -> Bool {
        frame.busy == false && frame.revision != nil && pendingRevision == nil
    }

    private func send(_ command: String, title: String, frame: Snapshot) {
        guard acceptsInput(frame), let revision = frame.revision else { return }
        pendingRevision = revision
        pendingAccepted = false
        message = title
        Task { await press(command, revision: revision) }
    }

    private func press(_ key: String, revision: Int) async {
        do {
            let url = endpoint.deletingLastPathComponent().appendingPathComponent("key")
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 3
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            struct Keypress: Encodable { let key: String; let revision: Int }
            request.httpBody = try JSONEncoder().encode(Keypress(key: key, revision: revision))
            let (_, response) = try await URLSession.shared.data(for: request)
            guard pendingRevision == revision else { return }
            guard (response as? HTTPURLResponse)?.statusCode == 202 else {
                pendingRevision = nil
                pendingAccepted = false
                message = "Key unavailable. Wait for the next screen."
                return
            }
            pendingAccepted = true
        } catch {
            guard pendingRevision == revision else { return }
            pendingRevision = nil
            pendingAccepted = false
            message = "Could not send keypad input"
        }
    }

    private func followSimulator() async {
        while !Task.isCancelled {
            do {
                let acceptedRevisionAtPoll = pendingAccepted ? pendingRevision : nil
                var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
                request.timeoutInterval = 3
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 256 * 1024 else {
                    throw URLError(.badServerResponse)
                }
                let next = try JSONDecoder().decode(Snapshot.self, from: data)
                if next != snapshot {
                    snapshot = next
                    message = next.status
                }
                if let pendingRevision, next.revision != pendingRevision
                    || (acceptedRevisionAtPoll == pendingRevision && next.busy == false) {
                    self.pendingRevision = nil
                    pendingAccepted = false
                }
            } catch {
                if Task.isCancelled { return }
                snapshot = nil
                pendingRevision = nil
                pendingAccepted = false
                message = "Waiting for the local simulator…"
            }
            try? await Task.sleep(for: .milliseconds(pendingRevision == nil ? 650 : 250))
        }
    }
}
#endif
