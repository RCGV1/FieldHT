//
//  ChannelListView.swift
//  FieldHT
//
//  Created by Benjamin Faershtein on 12/14/25.
//

import SwiftUI
import UniformTypeIdentifiers

struct ChannelListView: View {
    @StateObject private var viewModel = ChannelViewModel()
    @EnvironmentObject var radioManager: RadioManager

    var radioController: RadioController?

    @State private var showRegions = false
    @State private var syncTask: Task<Void, Never>?
    @State private var syncID = UUID()
    @State private var syncError: String?
    @State private var retryAttempt = 1
    @State private var switchingGroup: Int?
    @State private var failedGroup: Int?
    @State private var showImportPicker = false
    @State private var isImporting = false
    @State private var importError: String?
    @State private var insertTarget: Channel? = nil   // pending insert-before confirmation
    @State private var showDocumentImportPicker = false
    @State private var importedDocumentChannels: [Channel] = []
    @State private var showDocumentImportPreview = false
    @State private var importStatusMessage = "Analyzing\u{2026}"
    @State private var isDocumentImporting = false
    @State private var reviewedPlan: ChannelPlanReview?

    private let maxRetries = 3
    
    private var overlayMessage: String {
        if isDocumentImporting {
            return importStatusMessage
        }
        if isImporting {
            return "Importing channels..."
        }
        return "Saving to radio…"
    }

    private var controller: RadioController? { radioController ?? radioManager.radioController }
    private var isHydrating: Bool { syncTask != nil }
    private var expectedSlots: Int { min(30, controller?.deviceInfo.channelCount ?? 0) }

    private var loadedSlots: Int {
        viewModel.channels.count { (0..<expectedSlots).contains($0.channelID) }
    }

    private var channelActionsDisabled: Bool {
        isHydrating || radioManager.switchingRegion != nil || isImporting || isDocumentImporting || viewModel.isSaving ||
            (syncError != nil && loadedSlots < expectedSlots)
    }

    @ViewBuilder
    private var syncStatus: some View {
        if isHydrating || syncError != nil {
            VStack(alignment: .leading, spacing: 8) {
                if isHydrating {
                    if expectedSlots > 0 {
                        let count = switchingGroup.map { $0 == viewModel.activeRegionIndex ? loadedSlots : 0 } ?? loadedSlots
                        let title = switchingGroup.map { "Reading Group \($0 + 1)" } ?? "Syncing with Radio"
                        let progress = "\(count) of \(expectedSlots)"
                        ProgressView(value: Double(count), total: Double(expectedSlots)) {
                            ViewThatFits(in: .horizontal) {
                                HStack {
                                    Text(title).fixedSize()
                                    Spacer()
                                    Text(progress).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                                }
                                VStack(alignment: .leading) {
                                    Text(title)
                                    Text(progress).monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                            .font(.subheadline)
                        }
                        .progressViewStyle(.linear)
                        .accessibilityLabel(title)
                        .accessibilityValue("\(progress) slots read")
                        if retryAttempt > 1 {
                            Text("Retry \(retryAttempt - 1) of \(maxRetries - 1)")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } else {
                        ProgressView("Syncing with Radio…")
                    }
                } else if let syncError {
                    Label(syncError, systemImage: "exclamationmark.circle")
                        .font(.subheadline)
                    Button(failedGroup == nil ? "Retry Sync" : "Retry Group Switch") {
                        startSync(switchingTo: failedGroup)
                    }
                        .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .accessibilityIdentifier("channelSyncStatus")
        }
    }

    var body: some View {
        ZStack {
            List {
                if viewModel.regions.isEmpty { syncStatus }
                if !viewModel.regions.isEmpty {
                    Section(header: Text("Current Memory Group")) {
                        Picker("Active Group", selection: Binding(
                            get: { viewModel.activeRegionIndex },
                            set: { startSync(switchingTo: $0) }
                        )) {
                            ForEach(Array(viewModel.regions.enumerated()), id: \.offset) { index, region in
                                Text("\(index+1).  \(region)").tag(index)
                            }
                        }
                        .disabled(isHydrating || radioManager.switchingRegion != nil || isImporting || isDocumentImporting)

                        syncStatus

                        Button(action: { showRegions = true }) {
                            Label("Manage Group Names", systemImage: "pencil")
                        }
                        .disabled(channelActionsDisabled)
                        
                        Button(action: { showImportPicker = true }) {
                            Label("Import from CSV", systemImage: "square.and.arrow.down")
                        }
                        .disabled(channelActionsDisabled)

                        Button(action: { showDocumentImportPicker = true }) {
                            Label("Import from Document", systemImage: "doc.text.magnifyingglass")
                        }
                        .disabled(channelActionsDisabled)

                        if let error = importError {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                    .padding(.top, 2)

                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if viewModel.isLoading, !isHydrating {
                    ProgressView("Loading channels...")
                } else if viewModel.channels.isEmpty, !isHydrating {
                    ContentUnavailableView(
                        "No Channels Yet",
                        systemImage: "waveform.badge.magnifyingglass",
                        description: Text("Import channel data from CSV, PDF, or text files, or connect to hydrate channels from the radio.")
                    )
                } else {
                    ForEach(viewModel.regularChannels, id: \.channelID) { channel in
                        NavigationLink(destination: ChannelDetailView(channel: channel, viewModel: viewModel)) {
                            ChannelRowView(channel: channel)
                        }
                        .disabled(channelActionsDisabled)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                viewModel.deleteChannel(channel)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .disabled(channelActionsDisabled)
                        }
                        .swipeActions(edge: .leading) {
                            Button {
                                if viewModel.insertWouldOverwrite(before: channel.channelID) {
                                    insertTarget = channel
                                } else {
                                    viewModel.insertEmptyChannel(before: channel.channelID)
                                }
                            } label: {
                                Label("Insert Before", systemImage: "plus.rectangle.on.rectangle")
                            }
                            .tint(.blue)
                            .disabled(channelActionsDisabled)
                        }
                        .moveDisabled(channelActionsDisabled)
                    }
                    .onMove { source, destination in
                        viewModel.moveChannels(fromOffsets: source, toOffset: destination)
                    }

                    if !viewModel.vfoChannels.isEmpty {
                        Section(header: Text("VFO")) {
                            ForEach(viewModel.vfoChannels, id: \.channelID) { channel in
                                NavigationLink(destination: ChannelDetailView(channel: channel, viewModel: viewModel)) {
                                    ChannelRowView(channel: channel, isVFO: true)
                                }
                                .disabled(channelActionsDisabled)
                            }
                        }
                    }
                }
            }
            .blur(radius: isImporting || isDocumentImporting || viewModel.isSaving ? 3 : 0)

            // Keep destructive actions blocked during import and save.
            if isImporting || isDocumentImporting || viewModel.isSaving {
                ZStack {
                    Color.black.opacity(0.3)
                        .ignoresSafeArea()

                    VStack(spacing: 16) {
                        ProgressView()
                            .scaleEffect(1.5)
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))

                        Text(overlayMessage)
                            .font(.headline)
                            .foregroundColor(.white)
                    }
                    .padding(32)
                    .background(
                        RoundedRectangle(cornerRadius: 16)
                            .fill(Color(.systemBackground))
                            .shadow(radius: 20)
                    )
                }
            }
        }
        .navigationTitle("Channels")
        .alert("Last Channel Will Be Overwritten", isPresented: Binding(
            get: { insertTarget != nil },
            set: { if !$0 { insertTarget = nil } }
        )) {
            Button("Insert Anyway", role: .destructive) {
                if let target = insertTarget {
                    viewModel.insertEmptyChannel(before: target.channelID)
                }
                insertTarget = nil
            }
            Button("Cancel", role: .cancel) { insertTarget = nil }
        } message: {
            Text("Inserting here will shift all channels down by one slot. The channel currently at slot 30 will be lost. Continue?")
        }
        .onAppear { bindController() }
        .onChange(of: radioManager.activeRegionIndex) {
            guard switchingGroup == nil, syncTask == nil else { return }
            viewModel.loadChannels()
            if loadedSlots < expectedSlots { startSync() }
        }
        .onChange(of: radioManager.isConnected) { bindController() }
        .sheet(isPresented: $showRegions) {
            RegionManagementView(viewModel: viewModel)
        }
        .fileImporter(
            isPresented: $showImportPicker,
            allowedContentTypes: [.commaSeparatedText, UTType(filenameExtension: "csv") ?? .commaSeparatedText],
            allowsMultipleSelection: false
        ) { result in
            Task {
                await handleImport(result: result)
            }
        }
        .fileImporter(
            isPresented: $showDocumentImportPicker,
            allowedContentTypes: [.data, .pdf, .commaSeparatedText, .text, .plainText],
            allowsMultipleSelection: false
        ) { result in
            Task { await handleDocumentImport(result: result) }
        }
        .sheet(item: $reviewedPlan) { review in
            NavigationStack {
                ReviewedChannelPlanView(review: review) { writes in
                    reviewedPlan = nil
                    Task { await commitReviewedChannels(writes, review: review) }
                }
            }
        }
        .sheet(isPresented: $showDocumentImportPreview) {
            AIImportPreviewSheet(channels: importedDocumentChannels, onImport: { channels in
                Task { await commitChannels(channels) }
            }, frequencyRanges: (radioController ?? radioManager.radioController)?.frequencyRanges)
        }
    }

    private func bindController() {
        guard let controller, radioManager.isConnected, controller.isConnected else {
            syncID = UUID()
            syncTask?.cancel()
            syncTask = nil
            switchingGroup = nil
            failedGroup = nil
            syncError = nil
            viewModel.setRadioController(nil)
            return
        }

        viewModel.setRadioController(controller)
        if loadedSlots < expectedSlots { startSync() }
    }

    private func startSync(switchingTo group: Int? = nil) {
        guard let controller, controller.isConnected, syncTask == nil else { return }
        let id = UUID()
        syncID = id
        syncError = nil
        failedGroup = nil
        retryAttempt = 1
        switchingGroup = group
        syncTask = Task { @MainActor in
            defer {
                if syncID == id {
                    syncTask = nil
                    switchingGroup = nil
                }
            }
            do {
                if let group {
                    try await controller.setRegion(group)
                } else {
                    try await syncMissingChannels(from: controller)
                }
                guard !Task.isCancelled, syncID == id, controller.isConnected else { return }
                viewModel.loadChannels()
                if loadedSlots < expectedSlots {
                    syncError = "Read \(loadedSlots) of \(expectedSlots) slots. Some channels are missing."
                }
            } catch {
                guard !Task.isCancelled, syncID == id, controller.isConnected else { return }
                viewModel.loadChannels()
                failedGroup = group
                syncError = group == nil ? "Couldn’t sync channels. Try again." : "Couldn’t switch memory groups."
            }
        }
    }

    private func syncMissingChannels(from controller: RadioController) async throws {
        for attempt in 1...maxRetries {
            retryAttempt = attempt
            do {
                try await controller.hydrateChannels(refreshRegionNames: false, missingOnly: true)
                return
            } catch {
                try Task.checkCancellation()
                guard controller.isConnected, attempt < maxRetries else { throw error }
                try await Task.sleep(for: .seconds(attempt))
            }
        }
    }

    // MARK: - CSV Import

    private func handleImport(result: Result<[URL], Error>) async {
        await MainActor.run {
            isImporting = true
            importError = nil
        }

        do {
            guard let fileURL = try result.get().first else {
                await MainActor.run {
                    isImporting = false
                    importError = "No file selected"
                }
                return
            }

            guard fileURL.startAccessingSecurityScopedResource() else {
                await MainActor.run {
                    isImporting = false
                    importError = "Unable to access file"
                }
                return
            }
            defer { fileURL.stopAccessingSecurityScopedResource() }

            let csvString = try String(contentsOf: fileURL, encoding: .utf8)
            if let plan = try ChirpChannelImporter.parse(csvString) {
                reviewedPlan = try await prepareChannelPlanReview(plan)
                isImporting = false
                return
            }
            if let controller, try SlotChannelCSV.hasSlotHeader(csvString) {
                let slotCount = min(30, controller.deviceInfo.channelCount)
                let rows = try SlotChannelCSV.parse(csvString, slotCount: slotCount)
                let initial = try await prepareChannelPlanReview(ChannelPlan(channels: [], notes: []))
                let updates = try rows.map { row in
                    guard let previous = initial.slots.first(where: { $0.channelID == row.id }) else {
                        throw ChannelPlanError.invalid("Slot \(row.id + 1) could not be read. Retry the group sync first.")
                    }
                    return try row.applying(to: previous)
                }
                reviewedPlan = ChannelPlanReview(plan: ChannelPlan(channels: updates, notes: [], preservesSlots: true),
                                                 controller: initial.controller, region: initial.region, groupName: initial.groupName,
                                                 slots: initial.slots, ranges: initial.ranges)
                isImporting = false
                return
            }
            let channels = try parseCSV(csvString)
            reviewedPlan = try await prepareChannelPlanReview(ChannelPlan(channels: channels, notes: []))
            isImporting = false

        } catch {
            print("ChannelListView: Import error: \(error)")
            await MainActor.run {
                isImporting = false
                importError = "Import failed: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Document Import

    private func handleDocumentImport(result: Result<[URL], Error>) async {
        await MainActor.run {
            isDocumentImporting = true
            importStatusMessage = "Reading file\u{2026}"
            importError = nil
        }
        do {
            guard let fileURL = try result.get().first else {
                await MainActor.run { isDocumentImporting = false; importError = "No file selected" }
                return
            }
            guard fileURL.startAccessingSecurityScopedResource() else {
                await MainActor.run { isDocumentImporting = false; importError = "Unable to access file" }
                return
            }
            defer { fileURL.stopAccessingSecurityScopedResource() }
            if fileURL.pathExtension.lowercased() == "csv",
               let csv = try? String(contentsOf: fileURL, encoding: .utf8),
               let plan = try ChirpChannelImporter.parse(csv) {
                reviewedPlan = try await prepareChannelPlanReview(plan)
                isDocumentImporting = false
                return
            }
            let channels = try await AIChannelImporter.parse(url: fileURL) { msg in
                Task { @MainActor in importStatusMessage = msg }
            }
            if let controller = radioManager.radioController, controller.deviceInfo.frequencyRangeCount > 0 {
                _ = try await controller.getFrequencyRanges()
            }
            await MainActor.run {
                importedDocumentChannels = channels
                isDocumentImporting = false
                showDocumentImportPreview = true
            }
        } catch {
            await MainActor.run {
                isDocumentImporting = false
                importError = "Document import failed: \(error.localizedDescription)"
            }
        }
    }

    private func prepareChannelPlanReview(_ plan: ChannelPlan) async throws -> ChannelPlanReview {
        guard let controller = radioManager.radioController, controller.isConnected else {
            throw ChannelPlanError.invalid("Connect to your radio to review the target memory group.")
        }
        let region = controller.status.currRegion
        let slotCount = min(30, controller.deviceInfo.channelCount)
        var slots = controller.channels(forRegion: region).filter { (0..<slotCount).contains($0.channelID) }
        if slots.count < slotCount {
            _ = try await controller.hydrateChannels(refreshRegionNames: false)
            slots = controller.channels(forRegion: region).filter { (0..<slotCount).contains($0.channelID) }
        }
        if controller.frequencyRanges == nil, controller.deviceInfo.frequencyRangeCount > 0 {
            _ = try await controller.getFrequencyRanges()
        }
        guard radioManager.radioController === controller, controller.isConnected, controller.status.currRegion == region else {
            throw ChannelPlanError.radioChanged
        }
        let groupName = controller.regionNames.indices.contains(region) ? controller.regionNames[region] : "Group \(region + 1)"
        return ChannelPlanReview(plan: plan, controller: controller, region: region, groupName: groupName,
                                 slots: slots, ranges: controller.frequencyRanges)
    }

    private func commitReviewedChannels(_ writes: [ReviewedChannelWrite], review: ChannelPlanReview) async {
        guard !isImporting, !viewModel.isSaving else { return }
        guard radioManager.radioController === review.controller else {
            importError = ChannelPlanError.radioChanged.localizedDescription
            return
        }

        isImporting = true
        importError = nil
        defer {
            viewModel.loadChannels()
            isImporting = false
        }

        do {
            try await review.controller.writeReviewedChannels(writes, inRegion: review.region)
        } catch {
            importError = error.localizedDescription
            if review.controller.isConnected {
                _ = try? await review.controller.hydrateChannels(refreshRegionNames: false)
            }
        }
    }

    // MARK: - Commit Channels to Radio

    private func commitChannels(_ channelsToImport: [Channel], overflowCount: Int? = nil) async {
        await MainActor.run {
            isImporting = true
            importError = nil
        }

        print("ChannelListView: Importing \(channelsToImport.count) channels to region \(viewModel.activeRegionIndex)")

        if radioManager.isConnected, let controller = radioManager.radioController {
            await MainActor.run {
                viewModel.isSaving = true
            }

            do {
                // Check the complete batch before the first write so an invalid
                // frequency cannot leave a half-imported group.
                do {
                    for channel in channelsToImport { try await controller.validateChannelForWrite(channel) }
                } catch {
                    viewModel.isSaving = false
                    isImporting = false
                    importError = "Import blocked: \(error.localizedDescription)"
                    return
                }
                let existingChannels = controller.channels(forRegion: viewModel.activeRegionIndex)

                var importedCount = 0
                for (idx, csvChannel) in channelsToImport.enumerated() {
                    if idx < existingChannels.count {
                        var updatedChannel = csvChannel
                        updatedChannel.channelID = existingChannels[idx].channelID
                        try await controller.setChannel(updatedChannel)
                        importedCount += 1
                    } else {
                        break
                    }
                }

                if importedCount < channelsToImport.count {
                    let emptySlots = existingChannels.filter { $0.rxFreq == 0 && $0.txFreq == 0 }
                    var slotIndex = 0

                    for idx in importedCount..<channelsToImport.count {
                        if slotIndex < emptySlots.count {
                            var updatedChannel = channelsToImport[idx]
                            updatedChannel.channelID = emptySlots[slotIndex].channelID
                            try await controller.setChannel(updatedChannel)
                            slotIndex += 1
                        } else {
                            break
                        }
                    }
                }

                try await controller.hydrateChannels(refreshRegionNames: false)

                await MainActor.run {
                    viewModel.isSaving = false
                    viewModel.loadChannels()
                    isImporting = false
                    if let total = overflowCount {
                        importError = "Imported first 30 of \(total) channels"
                    }
                }
            } catch {
                await MainActor.run {
                    viewModel.isSaving = false
                    importError = "Radio write failed, storing locally: \(error.localizedDescription)"
                }
                viewModel.addChannelsLocally(channelsToImport)
                await MainActor.run {
                    isImporting = false
                }
            }
        } else {
            viewModel.addChannelsLocally(channelsToImport)
            await MainActor.run {
                isImporting = false
                if let total = overflowCount {
                    importError = "Saved \(channelsToImport.count) of \(total) channels locally (not connected to radio)"
                }
            }
        }
    }
    
    private func parseCSV(_ csvString: String) throws -> [Channel] {
        var channels: [Channel] = []
        let lines = try SlotChannelCSV.records(csvString)
        
        guard lines.count > 1 else {
            throw CSVImportError.invalidFormat("File is empty or has no data rows")
        }
        
        // Parse header
        let header = lines[0].map { $0.trimmingCharacters(in: .whitespaces) }
        
        // Find column indices
        guard let titleIdx = header.firstIndex(of: "title"),
              let txFreqIdx = header.firstIndex(of: "tx_freq"),
              let rxFreqIdx = header.firstIndex(of: "rx_freq") else {
            throw CSVImportError.invalidFormat("Missing required columns: title, tx_freq, rx_freq")
        }
        
        let txSubAudioIdx = header.firstIndex(of: "tx_sub_audio")
        let rxSubAudioIdx = header.firstIndex(of: "rx_sub_audio")
        let txPowerIdx = header.firstIndex(of: "tx_power")
        let bandwidthIdx = header.firstIndex(of: "bandwidth")
        let scanIdx = header.firstIndex(of: "scan")
        let talkAroundIdx = header.firstIndex(of: "talk_around")
        let preDeEmphIdx = header.firstIndex(of: "pre_de_emph_bypass")
        let signIdx = header.firstIndex(of: "sign")
        let txDisIdx = header.firstIndex(of: "tx_dis")
        let muteIdx = header.firstIndex(of: "mute")
        let rxModIdx = header.firstIndex(of: "rx_modulation")
        let txModIdx = header.firstIndex(of: "tx_modulation")
        
        // Parse data rows
        for (index, line) in lines.dropFirst().enumerated() {
            let values = line.map { $0.trimmingCharacters(in: .whitespaces) }
            
            guard values.count >= header.count else {
                print("Warning: Skipping row \(index + 2) - not enough columns")
                continue
            }
            
            // Parse required fields
            let name = values[titleIdx]
            guard let txFreqInt = Int(values[txFreqIdx]),
                  let rxFreqInt = Int(values[rxFreqIdx]) else {
                print("Warning: Skipping row \(index + 2) - invalid frequency")
                continue
            }
            
            let txFreq = Double(txFreqInt) / 100000.0
            let rxFreq = Double(rxFreqInt) / 100000.0
            
            // Parse optional fields
            let txSubAudio = txSubAudioIdx.flatMap { parseSubAudio(values[$0]) }
            let rxSubAudio = rxSubAudioIdx.flatMap { parseSubAudio(values[$0]) }
            let txPower = txPowerIdx.map { values[$0] } ?? "HIGH"
            let bandwidth = bandwidthIdx.flatMap { Int(values[$0]) } ?? 1
            let scan = scanIdx.flatMap { Int(values[$0]) } ?? 1
            let talkAround = talkAroundIdx.flatMap { Int(values[$0]) } ?? 0
            let preDeEmph = preDeEmphIdx.flatMap { Int(values[$0]) } ?? 0
            let sign = signIdx.flatMap { Int(values[$0]) } ?? 0
            let txDis = txDisIdx.flatMap { Int(values[$0]) } ?? 0
            let mute = muteIdx.flatMap { Int(values[$0]) } ?? 0
            let rxMod = rxModIdx.flatMap { Int(values[$0]) } ?? 0
            let txMod = txModIdx.flatMap { Int(values[$0]) } ?? 0
            
            let channel = Channel(
                channelID: index, // Will be overwritten when saved to correct slot
                txMod: ModulationType(rawValue: txMod == 1 ? "AM" : "FM") ?? .fm,
                txFreq: txFreq,
                rxMod: ModulationType(rawValue: rxMod == 1 ? "AM" : "FM") ?? .fm,
                rxFreq: rxFreq,
                txSubAudio: txSubAudio,
                rxSubAudio: rxSubAudio,
                scan: scan == 1,
                txAtMaxPower: txPower == "HIGH",
                talkAround: talkAround == 1,
                bandwidth: BandwidthType(rawValue: bandwidth == 1 ? "WIDE" : "NARROW") ?? .wide,
                preDeEmphBypass: preDeEmph == 1,
                sign: sign == 1,
                txAtMedPower: txPower == "MED",
                txDisable: txDis == 1,
                fixedFreq: false,
                fixedBandwidth: false,
                fixedTxPower: false,
                mute: mute == 1,
                name: ProtocolEncoder.channelNameForWire(name)
            )
            
            channels.append(channel)
        }
        
        guard !channels.isEmpty else {
            throw CSVImportError.invalidFormat("No valid channels found in file")
        }
        
        return channels
    }
    
    private func parseSubAudio(_ value: String) -> SubAudio? {
        guard let freq = Double(value), freq > 0 else {
            return nil
        }
        return .frequency(freq)
    }
}

private struct ChannelRowView: View {
    let channel: Channel
    var isVFO: Bool = false

    private var title: String {
        if !channel.name.isEmpty {
            return channel.name
        }
        if isVFO {
            return channel.channelID == 252 ? "VFO A" : "VFO B"
        }
        return "Channel \(channel.channelID + 1)"
    }

    private var frequencyText: String {
        String(format: "%.5f MHz", channel.rxFreq)
    }

    private var badgeText: String {
        isVFO ? "VFO" : String(format: "%03d", channel.channelID + 1)
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(badgeText)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(isVFO ? Color.blue.opacity(0.15) : Color.gray.opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                Text(frequencyText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if channel.txDisable {
                Image(systemName: "antenna.radiowaves.left.and.right.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

enum CSVImportError: LocalizedError {
    case invalidFormat(String)
    
    var errorDescription: String? {
        switch self {
        case .invalidFormat(let message):
            return message
        }
    }
}
