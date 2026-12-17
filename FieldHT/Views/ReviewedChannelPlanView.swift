import SwiftUI

struct ChannelPlanReview: Identifiable {
    let id = UUID()
    let plan: ChannelPlan
    let controller: RadioController
    let region: Int
    let groupName: String
    let slots: [Channel]
    let ranges: DeviceFrequencyRanges?
}

struct ReviewedChannelPlanView: View {
    let review: ChannelPlanReview
    let onWrite: ([ReviewedChannelWrite]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var allowReplacement = false
    @State private var deselected = Set<Int>()

    var body: some View {
        let candidates = review.plan.channels.enumerated().map { index, channel in
            (index: index, channel: channel, issues: ChannelFrequencyValidator.issues(for: channel, ranges: review.ranges))
        }
        let compatible = candidates.filter { $0.issues.isEmpty }
        let selected = compatible.filter { !deselected.contains($0.index) }.map(\.channel)
        let writes = review.plan.preservesSlots
            ? ReviewedChannelWrite.assignExact(selected, to: review.slots, allowingReplacement: allowReplacement)
            : ReviewedChannelWrite.allocate(selected, to: review.slots, allowingReplacement: allowReplacement)
        Form {
            Section("Destination") {
                LabeledContent("Memory Group", value: review.groupName)
                Toggle("Allow Replacing Occupied Slots", isOn: $allowReplacement)
                if selected.count > writes.count {
                    Text(review.plan.preservesSlots
                         ? "Some requested slots are occupied, locked, or unchanged."
                         : "\(selected.count - writes.count) selected channels won’t fit in the destination group.")
                        .foregroundStyle(.secondary)
                }
            }

            if !compatible.isEmpty {
                Section {
                    DisclosureGroup("Choose Channels (\(selected.count) selected)") {
                        ForEach(compatible, id: \.index) { item in
                            Toggle(isOn: Binding(
                                get: { !deselected.contains(item.index) },
                                set: { enabled in
                                    if enabled { deselected.remove(item.index) }
                                    else { deselected.insert(item.index) }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(title(item.channel))
                                    Text(String(format: "%.6f MHz", item.channel.rxFreq))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            if !writes.isEmpty {
                Section("Changes") {
                    ForEach(writes) { write in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Slot \(write.id + 1) · \(title(write.channel))")
                                .font(.headline)
                            ChannelPlanRadioDetails(channel: write.channel)
                            if write.replacesChannel {
                                Text("Replaces \(title(write.previous))")
                                    .font(.subheadline)
                                    .foregroundStyle(.orange)
                                ChannelPlanRadioDetails(channel: write.previous)
                            }
                        }
                    }
                }
            } else {
                Section {
                    Text("There are no channels ready to write.")
                        .foregroundStyle(.secondary)
                }
            }

            let excluded = candidates.filter { !$0.issues.isEmpty }
            if !excluded.isEmpty {
                Section("Unsupported by This Radio") {
                    ForEach(excluded, id: \.index) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title(item.channel)).font(.headline)
                            ForEach(item.issues, id: \.self) { issue in
                                Text(issue).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if !review.plan.notes.isEmpty {
                Section("Import Notes") {
                    ForEach(Array(review.plan.notes.enumerated()), id: \.offset) { _, note in
                        Text(note)
                    }
                }
            }
        }
        .navigationTitle("Review Import")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Write \(writes.count) to Radio") { onWrite(writes) }
                    .disabled(writes.isEmpty)
            }
        }
    }

    private func title(_ channel: Channel) -> String {
        channel.name.isEmpty ? String(format: "%.6f MHz", channel.rxFreq) : channel.name
    }
}

struct ChannelPlanRadioDetails: View {
    let channel: Channel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("RX \(frequency(channel.rxFreq)) MHz · \(ChannelTone.label(channel.rxSubAudio))")
            if channel.txDisable {
                Text("TX Disabled")
            } else {
                Text("TX \(frequency(channel.txFreq)) MHz · \(ChannelTone.label(channel.txSubAudio))")
            }
            let mode = channel.txMod == .fm && channel.bandwidth == .narrow ? "NFM" : channel.txMod.rawValue
            Text(channel.scan ? "\(mode) · Scan on" : "\(mode) · Scan off")
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }

    private func frequency(_ value: Double) -> String {
        String(format: "%.6f", value)
    }
}
