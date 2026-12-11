import AppKit
import SwiftUI
import UniformTypeIdentifiers
import FieldHTProtocol
import FieldHTMacCore

struct MacBulkChannelsView: View {
    let session: MacRadioSession
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var prepared: MacRadioSession.BulkPlan?
    @State private var verified = 0
    @State private var busy = false
    @State private var programming = false
    @State private var stop = false
    @State private var feedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Bulk Channels").font(.title2.bold())
            Text("Enter slot, RX MHz, TX MHz and name on each line. Blank fields keep the current value.")
                .foregroundStyle(.secondary)
            TextEditor(text: $text).font(.system(.body, design: .monospaced))
                .frame(height: 108).border(.quaternary)
                .accessibilityLabel("Channel CSV")
                .onChange(of: text) { _, _ in prepared = nil; feedback = nil }
                .disabled(busy)
            HStack {
                Button("Import CSV…", action: importCSV)
                Button("Preview Rows") { Task { await preview(fill: false) } }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Fill Missing Names") { Task { await preview(fill: true) } }
            }.disabled(busy || !session.connected)
            if let feedback { Text(feedback).accessibilityIdentifier("mac-bulk-feedback") }
            if let prepared, !prepared.channels.isEmpty {
                Table(prepared.channels) {
                    TableColumn("Slot") { Text(String($0.channelID + 1)).monospacedDigit() }.width(50)
                    TableColumn("Name", value: \.name)
                    TableColumn("Receive") { Text($0.rxFreq.formatted(.number.precision(.fractionLength(5)))) }
                    TableColumn("Transmit") { Text($0.txDisable ? "Disabled" : $0.txFreq.formatted(.number.precision(.fractionLength(5)))) }
                }.frame(minHeight: 150)
                if verified < prepared.channels.count {
                    ProgressView(value: Double(verified), total: Double(prepared.channels.count)) {
                        Text("\(verified) of \(prepared.channels.count) verified")
                    }
                }
            } else { Spacer(minLength: 0) }
            HStack {
                Spacer()
                if programming {
                    Button("Stop After Current Slot") { stop = true }
                        .disabled(stop)
                } else {
                    Button("Done") { dismiss() }.disabled(busy)
                    if let prepared, verified < prepared.channels.count {
                        Button(verified == 0 ? "Program and Verify" : "Resume Remaining Slots") {
                            Task { await program(prepared) }
                        }.disabled(busy || !session.connected)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 610, height: 510)
        .interactiveDismissDisabled(busy)
    }

    private func importCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { text = try MacChannelImport.read(at: url) }
        catch { feedback = error.localizedDescription }
    }

    private func preview(fill: Bool) async {
        busy = true
        defer { busy = false }
        prepared = nil
        verified = 0
        feedback = nil
        do {
            let rows = fill ? MacChannelImport.missingNames(in: session.memoryChannels)
                : try MacChannelImport.parse(text, slotCount: session.deviceInfo?.channelCount ?? 0)
            if rows.isEmpty { feedback = "No channels to program."; return }
            prepared = try await session.prepareBulkChannels(rows)
            if rows.contains(where: \.shortenedName) { feedback = "The preview shows names shortened to the radio's 10-byte limit." }
        } catch { feedback = error.localizedDescription }
    }

    private func program(_ plan: MacRadioSession.BulkPlan) async {
        guard !busy else { return }
        busy = true; programming = true; stop = false; feedback = nil
        defer { busy = false; programming = false }
        let first = verified
        do {
            try await session.programBulkChannels(plan, startingAt: first, shouldStop: { stop }) {
                verified += 1
            }
            feedback = verified == plan.channels.count ? "Verified \(verified) of \(plan.channels.count) channels."
                : "Stopped after \(verified) verified channels."
        } catch { feedback = error.localizedDescription }
    }
}
