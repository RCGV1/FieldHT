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
    
    @State private var name: String
    @State private var rxFreq: String
    @State private var txFreq: String
    @State private var txMod: ModulationType
    @State private var bandwidth: BandwidthType
    @State private var scan: Bool
    @State private var talkAround: Bool
    @State private var txDisable: Bool
    @State private var mute: Bool
    @State private var txPower: ChannelTransmitPower?
    @State private var rxSubAudio: SubAudio?
    @State private var txSubAudio: SubAudio?
    
    @State private var hasChanges = false
    @State private var showDiscardAlert = false
    
    @StateObject private var networkMonitor = NetworkMonitor.shared
    @State private var showAutofillPrompt = false
    @State private var isAutofilling = false
    @State private var autofillError: String?
    
    @FocusState private var rxFieldFocused: Bool
    @FocusState private var txFieldFocused: Bool
    @FocusState private var nameFieldFocused: Bool
    
    private let repeaterBookService = RepeaterBookService()
    
    init(channel: Channel, viewModel: ChannelViewModel) {
        self.channel = channel
        self.viewModel = viewModel
        
        _name = State(initialValue: channel.name)
        _rxFreq = State(initialValue: String(format: "%.5f", channel.rxFreq))
        _txFreq = State(initialValue: String(format: "%.5f", channel.txFreq))
        _txMod = State(initialValue: channel.txMod)
        _bandwidth = State(initialValue: channel.bandwidth)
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
                Button("Save") {
                    saveChannel()
                    dismiss()
                }
                .fontWeight(.semibold)
                .disabled(!hasChanges || isLoadingRanges || rangeError != nil || !frequencyIssues.isEmpty)
            }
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
        .onChange(of: name) { _, _ in hasChanges = true }
        .onChange(of: rxFreq) { _, _ in hasChanges = true }
        .onChange(of: txFreq) { _, _ in hasChanges = true }
        .onChange(of: txMod) { _, _ in hasChanges = true }
        .onChange(of: bandwidth) { _, _ in hasChanges = true }
        .onChange(of: scan) { _, _ in hasChanges = true }
        .onChange(of: talkAround) { _, _ in hasChanges = true }
        .onChange(of: txDisable) { _, _ in hasChanges = true }
        .onChange(of: mute) { _, _ in hasChanges = true }
        .onChange(of: txPower) { _, _ in hasChanges = true }
        .onChange(of: rxSubAudio) { _, _ in hasChanges = true }
        .onChange(of: txSubAudio) { _, _ in hasChanges = true }
        .task { await loadFrequencyRanges() }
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
                        checkForAutofill(callsign: newValue)
                    }
                    .submitLabel(.done)
                    .onSubmit {
                        nameFieldFocused = false
                    }
            }
            
            if showAutofillPrompt && !isAutofilling {
                autofillPrompt
            }
            
            if isAutofilling {
                autofillLoading
            }
            
            if let error = autofillError {
                autofillErrorView(error)
            }
            
            HStack {
                Text("RX Frequency")
                Spacer()
                TextField("MHz", text: $rxFreq)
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
                TextField("MHz", text: $txFreq)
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
            
            Picker("TX Power", selection: $txPower) {
                if channel.transmitPower == nil { Text("Custom").tag(nil as ChannelTransmitPower?) }
                ForEach(ChannelTransmitPower.allCases, id: \.self) { power in
                    Text(power.rawValue).tag(Optional(power))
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
            Toggle("TX Disable", isOn: $txDisable)
            Toggle("Mute", isOn: $mute)
        }
    }
    
    private var autofillPrompt: some View {
        HStack {
            Image(systemName: "wand.and.stars")
                .foregroundColor(.blue)
            Text("Autofill from RepeaterBook?")
                .font(.caption)
            Spacer()
            Button("Yes") {
                autofillFromRepeaterBook()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            Button("No") {
                showAutofillPrompt = false
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
    
    private var autofillLoading: some View {
        HStack {
            ProgressView()
                .scaleEffect(0.8)
            Text("Fetching repeater details...")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
    }
    
    private func autofillErrorView(_ error: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle")
                .foregroundColor(.orange)
            Text(error)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
    }
    
    private var ctcssFrequencies: [Double] {
        [
            67.0, 69.3, 71.9, 74.4, 77.0, 79.7, 82.5, 85.4, 88.5, 91.5, 94.8, 97.4, 100.0,
            103.5, 107.2, 110.9, 114.8, 118.8, 123.0, 127.3, 131.8, 136.5, 141.3, 146.2,
            151.4, 156.7, 159.8, 162.2, 165.5, 167.9, 171.3, 173.8, 177.3, 179.9, 183.5,
            186.2, 189.9, 192.8, 196.6, 199.5, 203.5, 206.5, 210.7, 218.1, 225.7, 229.1,
            233.6, 241.8, 250.3, 254.1
        ]
    }
    
    @ViewBuilder
    private func tonePicker(label: String, selection: Binding<SubAudio?>, original: SubAudio?) -> some View {
        Picker(label, selection: selection) {
            Text("None").tag(SubAudio?.none)
            if let original {
                switch original {
                case .dcs(let code):
                    Text("DCS \(code.n)").tag(Optional(original))
                case .frequency(let freq) where !ctcssFrequencies.contains(freq):
                    Text(String(format: "%.2f Hz", freq)).tag(Optional(original))
                default:
                    EmptyView()
                }
            }
            ForEach(ctcssFrequencies, id: \.self) { freq in
                Text(String(format: "%.1f Hz", freq)).tag(SubAudio?.some(.frequency(freq)))
            }
        }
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
        var edited = channel
        edited.name = name
        edited.rxFreq = rx
        edited.txFreq = tx
        edited.txMod = txMod
        if txMod != channel.txMod { edited.rxMod = txMod }
        edited.rxSubAudio = rxSubAudio
        edited.txSubAudio = txSubAudio
        edited.bandwidth = bandwidth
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
        guard let editedChannel, frequencyIssues.isEmpty, rangeError == nil else { return }
        viewModel.updateChannel(editedChannel)
        hasChanges = false
    }
    
    private func checkForAutofill(callsign: String) {
        let isEmptyChannel = channel.rxFreq == 0.0 && channel.txFreq == 0.0
        let isValidCallsign = isValidCallsignFormat(callsign)
        let hasInternet = networkMonitor.isConnected
        
        if isEmptyChannel && isValidCallsign && hasInternet && !showAutofillPrompt {
            showAutofillPrompt = true
            autofillError = nil
        } else if !isValidCallsign || !hasInternet {
            showAutofillPrompt = false
        }
    }
    
    private func isValidCallsignFormat(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces).uppercased()
        guard trimmed.count >= 3 && trimmed.count <= 7 else { return false }
        
        let alphanumeric = CharacterSet.alphanumerics
        guard trimmed.unicodeScalars.allSatisfy({ alphanumeric.contains($0) }) else { return false }
        
        let firstChar = trimmed.first!
        return firstChar.isLetter || firstChar.isNumber
    }
    
    private func autofillFromRepeaterBook() {
        guard networkMonitor.isConnected else {
            autofillError = "No internet connection"
            showAutofillPrompt = false
            return
        }
        
        let callsign = name.trimmingCharacters(in: .whitespaces).uppercased()
        guard isValidCallsignFormat(callsign) else {
            autofillError = "Invalid callsign format"
            showAutofillPrompt = false
            return
        }
        
        isAutofilling = true
        showAutofillPrompt = false
        autofillError = nil
        
        Task {
            do {
                let results = try await repeaterBookService.searchByCallsign(callsign)
                
                await MainActor.run {
                    isAutofilling = false
                    
                    let compatibleResults = results.filter { result in
                        guard let rx = result.frequencyMHz else { return false }
                        var candidate = channel
                        candidate.rxFreq = rx
                        candidate.txFreq = result.inputFreqMHz ?? rx
                        candidate.rxMod = .fm
                        candidate.txMod = .fm
                        candidate.txDisable = txDisable
                        return ChannelFrequencyValidator.issues(for: candidate, ranges: frequencyRanges).isEmpty
                    }
                    guard let firstResult = compatibleResults.first else {
                        autofillError = results.isEmpty ? "No repeater found for \(callsign)" : "No compatible repeater frequencies found for this radio."
                        return
                    }
                    
                    if let rxFreqMHz = firstResult.frequencyMHz {
                        rxFreq = String(format: "%.5f", rxFreqMHz)
                    }
                    
                    if let txFreqMHz = firstResult.inputFreqMHz {
                        txFreq = String(format: "%.5f", txFreqMHz)
                    } else if let rxFreqMHz = firstResult.frequencyMHz {
                        txFreq = String(format: "%.5f", rxFreqMHz)
                    }
                    
                    if let subAudio = firstResult.subAudio {
                        rxSubAudio = subAudio
                        txSubAudio = subAudio
                    }
                    
                    txMod = .fm
                    bandwidth = .wide
                    txPower = .high
                    
                    if name.isEmpty || name == callsign {
                        name = callsign
                    }
                    
                    if compatibleResults.count > 1 {
                        autofillError = "Found \(compatibleResults.count) compatible repeaters, using first result"
                    }
                    hasChanges = true
                }
            } catch {
                await MainActor.run {
                    isAutofilling = false
                    autofillError = "Failed to fetch: \(error.localizedDescription)"
                }
            }
        }
    }
}
