//
//  ChannelDetailView.swift
//  FieldHT
//
//  Improved with save-on-dismiss and better SwiftUI styling
//

import SwiftUI

struct ChannelDetailView: View {
    let channel: Channel
    @ObservedObject var viewModel: ChannelViewModel
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var radioManager: RadioManager
    @State private var frequencyRanges: DeviceFrequencyRanges?
    @State private var isLoadingRanges = false
    @State private var rangeError: String?
    @State private var editError: String?
    @State private var editorController: RadioController?
    @State private var originalChannel: Channel
    @State private var originalRegion: Int
    
    @State private var name: String
    @State private var rxFreq: String
    @State private var txFreq: String
    @State private var txMod: ModulationType
    @State private var bandwidth: BandwidthType
    @State private var lockout: Bool
    @State private var emphasis: Bool
    @State private var scan: Bool
    @State private var talkAround: Bool
    @State private var txDisable: Bool
    @State private var mute: Bool
    @State private var txPower: ChannelTransmitPower
    @State private var rxSubAudio: SubAudio?
    @State private var txSubAudio: SubAudio?
    
    @State private var hasChanges = false
    @State private var showDiscardAlert = false
    
    @State private var lookupTask: Task<Void, Never>?
    @State private var repeaterMatches: RepeaterMatches?
    @State private var selectedRepeater: RepeaterResult?
    @State private var hasToken = false
    @State private var needsTokenReview = false
    @State private var showTokenSetup = false
    @State private var lookupError: String?
    @FocusState private var rxFieldFocused: Bool
    @FocusState private var txFieldFocused: Bool
    @FocusState private var nameFieldFocused: Bool

    private struct RepeaterMatches: Identifiable {
        let id = UUID()
        let callsign: String
        let results: [RepeaterResult]
    }

    private var lookupCallsign: String? {
        RepeaterBookService.callsign(inChannelName: name)
    }

    init(channel: Channel, viewModel: ChannelViewModel) {
        self.channel = channel
        self.viewModel = viewModel
        _originalChannel = State(initialValue: channel)
        _originalRegion = State(initialValue: viewModel.activeRegionIndex)
        
        _name = State(initialValue: channel.name)
        _rxFreq = State(initialValue: String(format: "%.5f", channel.rxFreq))
        _txFreq = State(initialValue: String(format: "%.5f", channel.txFreq))
        _txMod = State(initialValue: channel.txMod)
        _bandwidth = State(initialValue: channel.bandwidth)
        _lockout = State(initialValue: channel.busyChannelLockout == true)
        _emphasis = State(initialValue: !channel.preDeEmphBypass)
        _scan = State(initialValue: channel.scan)
        _talkAround = State(initialValue: channel.talkAround)
        _txDisable = State(initialValue: channel.txDisable)
        _mute = State(initialValue: channel.mute)
        _txPower = State(initialValue: channel.transmitPower)
        _rxSubAudio = State(initialValue: channel.rxSubAudio)
        _txSubAudio = State(initialValue: channel.txSubAudio)
    }
    
    var body: some View {
        Form {
            basicInfoSection
            configurationSection
            tonesSection
            flagsSection
            if let editError { Section { Label(editError, systemImage: "exclamationmark.circle") } }
            if isLoadingRanges { Section { ProgressView("Checking radio frequency support...") } }
            if let rangeError {
                Section {
                    Text(rangeError).foregroundStyle(.red)
                    Button("Retry Frequency Check") { Task { await loadFrequencyRanges() } }
                }
            }
            if !frequencyIssues.isEmpty {
                Section("Frequency Check") {
                    ForEach(frequencyIssues, id: \.self) { Text($0).foregroundStyle(.red) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Channel \(channel.channelID + 1)")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    if hasChanges { showDiscardAlert = true } else { dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { saveChannel() }
                .fontWeight(.semibold)
                .disabled(!hasChanges || viewModel.isSaving || isLoadingRanges || rangeError != nil || !frequencyIssues.isEmpty)
            }
        }
        .disabled(viewModel.isSaving)
        .onAppear {
            hasToken = RepeaterBookService.shared.canLookup
            if editorController == nil { editorController = radioManager.radioController }
        }
        .scrollDismissesKeyboard(.interactively)
        .fieldHTKeyboardDismissal()
        .interactiveDismissDisabled(hasChanges)
        .alert("Discard Changes?", isPresented: $showDiscardAlert) {
            Button("Discard", role: .destructive) {
                dismiss()
            }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("You have unsaved changes.")
        }
        .onChange(of: name) { _, _ in
            hasChanges = true
            lookupTask?.cancel()
            lookupTask = nil
            lookupError = nil
            needsTokenReview = false
        }
        .onChange(of: rxFreq) { _, _ in hasChanges = true }
        .onChange(of: txFreq) { _, _ in hasChanges = true }
        .onChange(of: txMod) { _, _ in hasChanges = true }
        .onChange(of: bandwidth) { _, _ in hasChanges = true }
        .onChange(of: scan) { _, _ in hasChanges = true }
        .onChange(of: talkAround) { _, _ in hasChanges = true }
        .onChange(of: txDisable) { _, _ in hasChanges = true }
        .onChange(of: lockout) { _, _ in hasChanges = true }
        .onChange(of: emphasis) { _, _ in hasChanges = true }
        .onChange(of: mute) { _, _ in hasChanges = true }
        .onChange(of: txPower) { _, _ in hasChanges = true }
        .onChange(of: rxSubAudio) { _, _ in hasChanges = true }
        .onChange(of: txSubAudio) { _, _ in hasChanges = true }
        .task { await loadFrequencyRanges() }
        .onDisappear {
            lookupTask?.cancel()
            lookupTask = nil
        }
        .sheet(isPresented: $showTokenSetup, onDismiss: {
            lookupError = nil
            needsTokenReview = false
        }) {
            NavigationStack {
                RepeaterBookSettingsView(hasToken: $hasToken)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showTokenSetup = false }
                        }
                    }
            }
        }
        .sheet(item: $repeaterMatches) { matches in
            RepeaterMatchPicker(callsign: matches.callsign, results: matches.results) { result in
                applyRepeater(result)
                repeaterMatches = nil
            }
        }
    }
    
    private var basicInfoSection: some View {
        Section("Basic Info") {
            HStack {
                Text("Name")
                Spacer()
                TextField("Name", text: $name)
                    .multilineTextAlignment(.trailing)
                    .focused($nameFieldFocused)
                    .onChange(of: name) { _, newValue in
                        if newValue.count > 10 {
                            name = String(newValue.prefix(10))
                        }
                    }
                    .submitLabel(.done)
                    .onSubmit {
                        nameFieldFocused = false
                    }
            }
            
            if lookupTask != nil {
                ProgressView("Looking up repeater…")
            } else if let callsign = lookupCallsign, hasToken {
                Button("Look Up \(callsign) on RepeaterBook", systemImage: "magnifyingglass") {
                    lookupRepeaters(callsign)
                }
            }
            if let lookupError {
                Label(lookupError, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if lookupCallsign != nil && (!hasToken || needsTokenReview) {
                Button(hasToken ? "Manage RepeaterBook Token" : "Set Up RepeaterBook", systemImage: "key") {
                    nameFieldFocused = false
                    showTokenSetup = true
                }
            }
            if let selectedRepeater {
                Link("Data courtesy of RepeaterBook.com.", destination: selectedRepeater.attributionURL)
                    .font(.footnote)
            }

            HStack {
                Text("RX Frequency")
                Spacer()
                TextField("MHz", text: $rxFreq).disabled(originalChannel.fixedFreq)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .focused($rxFieldFocused)
                    .onChange(of: rxFieldFocused) { _, isFocused in
                        if !isFocused {
                            if !isTXManuallyEdited {
                                txFreq = rxFreq
                            }
                        }
                    }
            }
            
            HStack {
                Text("TX Frequency")
                Spacer()
                TextField("MHz", text: $txFreq).disabled(originalChannel.fixedFreq)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .focused($txFieldFocused)
                    .onChange(of: txFieldFocused) { _, isFocused in
                        if !isFocused {
                            if !isRXManuallyEdited {
                                rxFreq = txFreq
                            }
                        }
                    }
            }
        }
    }
    
    private var configurationSection: some View {
        Section("Configuration") {
            Picker("TX Modulation", selection: $txMod) {
                ForEach(viewModel.supportsDMR ? ModulationType.allCases : [.fm, .am], id: \.self) { type in
                    Text(type.rawValue).tag(type)
                }
            }
            
            Picker("Bandwidth", selection: $bandwidth) {
                ForEach(BandwidthType.allCases, id: \.self) { type in
                    Text(type.rawValue).tag(type)
                }
            }
            
            .disabled(originalChannel.fixedBandwidth)
            Picker("TX Power", selection: $txPower) {
                ForEach(ChannelTransmitPower.choices(supportsMedium: radioManager.radioController?.deviceInfo.supportsMediumPower != false, current: originalChannel.transmitPower), id: \.self) { power in
                    Text(power.rawValue).tag(power)
                }
            }
        }
    }
    
    private var tonesSection: some View {
        Section("Tones (Sub-Audio)") {
            tonePicker(label: "RX Tone", selection: $rxSubAudio, original: channel.rxSubAudio)
            tonePicker(label: "TX Tone", selection: $txSubAudio, original: channel.txSubAudio)
        }
    }
    
    private var flagsSection: some View {
        Section("Flags") {
            Toggle("Scan", isOn: $scan)
            Toggle("Talk Around", isOn: $talkAround)
            if radioManager.radioController?.deviceInfo.firmwareVersion == 147 {
                Toggle("Busy Channel Lockout", isOn: $lockout)
                Toggle("Pre/De-emphasis", isOn: $emphasis)
            }
            if radioManager.radioController?.deviceInfo.firmwareVersion == 147, originalChannel.reverseFrequency == true {
                LabeledContent("Reverse Frequency", value: "On")
            }
            Toggle("TX Disable", isOn: $txDisable)
            Toggle("Mute", isOn: $mute)
        }
    }
    
    @ViewBuilder
    private func tonePicker(label: String, selection: Binding<SubAudio?>, original: SubAudio?) -> some View {
        Picker(label, selection: selection) {
            Text("None").tag(SubAudio?.none)
            if let original {
                switch original {
                case .dcs(let code) where DCS.inverseCodes[code.n] == nil:
                    Text(code.label).tag(Optional(original))
                case .frequency(let freq) where !ChannelTone.ctcssFrequencies.contains(freq):
                    Text(String(format: "%.2f Hz", freq)).tag(Optional(original))
                default:
                    EmptyView()
                }
            }
            Section("CTCSS") {
                ForEach(ChannelTone.ctcssFrequencies, id: \.self) { freq in
                    Text(String(format: "%.1f Hz", freq)).tag(SubAudio?.some(.frequency(freq)))
                }
            }
            Section("DCS") {
                ForEach(DCS.selectableCodes, id: \.self) { raw in
                    let code = DCS(n: raw)
                    Text(code.label).tag(SubAudio?.some(.dcs(code)))
                }
            }
        }
        .pickerStyle(.navigationLink)
    }
    
    private var isRXManuallyEdited: Bool {
        guard let rx = Double(rxFreq) else { return false }
        return rx != channel.rxFreq
    }
     
    private var isTXManuallyEdited: Bool {
        guard let tx = Double(txFreq) else { return false }
        return tx != channel.txFreq
    }
    
    private var editedChannel: Channel? {
        guard let rx = Double(rxFreq), let tx = Double(txFreq) else { return nil }
        var edited = originalChannel
        edited.name = name
        if !originalChannel.fixedFreq {
            edited.rxFreq = rx
            edited.txFreq = tx
        }
        if radioManager.radioController?.deviceInfo.firmwareVersion == 147 {
            edited.busyChannelLockout = lockout
            edited.preDeEmphBypass = !emphasis
        }
        edited.txMod = txMod
        if txMod != channel.txMod || selectedRepeater != nil { edited.rxMod = txMod }
        edited.rxSubAudio = rxSubAudio
        edited.txSubAudio = txSubAudio
        if !originalChannel.fixedBandwidth { edited.bandwidth = bandwidth }
        edited.scan = scan
        edited.talkAround = talkAround
        edited.txDisable = txDisable
        edited.mute = mute
        edited.transmitPower = txPower
        return edited
    }

    private var frequencyIssues: [String] {
        guard let editedChannel else { return ["Enter valid RX and TX frequencies in MHz."] }
        return ChannelFrequencyValidator.issues(for: editedChannel, ranges: frequencyRanges)
    }

    private func loadFrequencyRanges() async {
        guard let controller = radioManager.radioController, controller.isConnected, controller.deviceInfo.frequencyRangeCount > 0 else { return }
        isLoadingRanges = true
        rangeError = nil
        defer { isLoadingRanges = false }
        do { frequencyRanges = try await controller.getFrequencyRanges() }
        catch { if !Task.isCancelled { rangeError = "Unable to check this radio's supported frequencies: \(error.localizedDescription)" } }
    }

    private func saveChannel() {
        guard let editedChannel, frequencyIssues.isEmpty, rangeError == nil, let editorController else { return }
        editError = nil
        Task {
            do {
                try await viewModel.saveChannelEdit(editedChannel, replacing: originalChannel, inRegion: originalRegion, on: editorController)
                hasChanges = false
                dismiss()
            } catch {
                editError = error.localizedDescription
            }
        }
    }
    
    private nonisolated static func frequencyText(_ value: Double) -> String {
        String(format: "%.6f", value)
    }

    private func lookupRepeaters(_ callsign: String) {
        nameFieldFocused = false
        lookupError = nil
        needsTokenReview = false
        lookupTask = Task {
            defer { if !Task.isCancelled { lookupTask = nil } }
            do {
                let results = try await RepeaterBookService.shared.searchByCallsign(callsign)
                guard !Task.isCancelled, lookupCallsign == callsign else { return }
                let compatible = results.filter { repeaterDraft($0) != nil }
                guard !compatible.isEmpty else {
                    lookupError = results.isEmpty
                        ? "No analog repeater found for \(callsign)."
                        : "No matches use frequencies supported by this radio."
                    return
                }
                repeaterMatches = RepeaterMatches(callsign: callsign, results: compatible)
            } catch {
                guard !Task.isCancelled, lookupCallsign == callsign else { return }
                needsTokenReview = (error as? RepeaterBookError)?.needsTokenReview == true
                lookupError = error.localizedDescription
            }
        }
    }

    private func repeaterDraft(_ result: RepeaterResult) -> Channel? {
        guard !originalChannel.fixedFreq, let receive = result.frequencyMHz else { return nil }
        var draft = channel
        draft.rxFreq = receive
        draft.txFreq = result.inputFreqMHz ?? receive
        draft.rxMod = .fm
        draft.txMod = .fm
        draft.txDisable = txDisable || result.inputFreqMHz == nil
        draft.rxSubAudio = result.receiveTone
        draft.txSubAudio = result.subAudio
        return ChannelFrequencyValidator.issues(for: draft, ranges: frequencyRanges).isEmpty ? draft : nil
    }

    private func applyRepeater(_ result: RepeaterResult) {
        guard let draft = repeaterDraft(result) else {
            lookupError = "This repeater uses frequencies outside the radio’s supported range."
            return
        }
        rxFreq = Self.frequencyText(draft.rxFreq)
        txFreq = Self.frequencyText(draft.txFreq)
        txMod = draft.txMod
        txDisable = draft.txDisable
        rxSubAudio = draft.rxSubAudio
        txSubAudio = draft.txSubAudio
        selectedRepeater = result
        hasChanges = true
    }
}

private struct RepeaterMatchPicker: View {
    let callsign: String
    let results: [RepeaterResult]
    let select: (RepeaterResult) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(results.indices, id: \.self) { index in
                        let result = results[index]
                        Button {
                            select(result)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(result.location.isEmpty ? "Location unavailable" : result.location)
                                    .font(.headline)
                                if let siteName = result.siteName {
                                    Text(siteName).foregroundStyle(.secondary)
                                }
                                if let receive = result.frequencyMHz {
                                    Text("RX \(receive, format: .number.precision(.fractionLength(4...6))) MHz · \(ChannelTone.label(result.receiveTone))")
                                        .font(.subheadline.monospacedDigit())
                                }
                                if let transmit = result.inputFreqMHz {
                                    Text("TX \(transmit, format: .number.precision(.fractionLength(4...6))) MHz · \(ChannelTone.label(result.subAudio))")
                                        .font(.subheadline.monospacedDigit())
                                } else {
                                    Text("Receive only").font(.subheadline)
                                }
                            }
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .accessibilityElement(children: .combine)
                    }
                } footer: {
                    Link("Data courtesy of RepeaterBook.com.", destination: ChirpChannelImporter.repeaterBookURL)
                }
            }
            .navigationTitle(callsign)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
