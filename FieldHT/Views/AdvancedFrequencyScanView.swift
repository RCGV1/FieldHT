import Combine
import Foundation
import SwiftUI

@MainActor
final class AdvancedFrequencyScanStore: ObservableObject {
    struct ScanHit: Codable, Identifiable, Equatable {
        let id: UUID
        let frequencyMHz: Double
        let detectedAt: Date

        init(
            id: UUID = UUID(),
            frequencyMHz: Double,
            detectedAt: Date = .now
        ) {
            self.id = id
            self.frequencyMHz = frequencyMHz
            self.detectedAt = detectedAt
        }
    }

    struct BandPreset: Identifiable {
        let name: String
        let startMHz: Double
        let endMHz: Double
        let defaultStepKHz: Double

        var id: String { name }
    }

    private struct StoredValues: Codable {
        var startMHz: Double
        var endMHz: Double
        var currentMHz: Double
        var scanStepKHz: Double
        var fineTuningStepKHz: Double
        var autoContinue: Bool?
        var pauseOnSignal: Bool?
        var hits: [ScanHit]?
    }

    static let scanStepOptions: [Double] = [5, 6.25, 10, 12.5, 15, 25]
    static let fineTuningStepOptions: [Double] = [0.5, 5, 6.25, 10, 12.5, 15, 25]
    static let maxRecentHits = 24
    static let bandPresets: [BandPreset] = [
        BandPreset(name: "2 m", startMHz: 144, endMHz: 148, defaultStepKHz: 12.5),
        BandPreset(name: "1.25 m", startMHz: 220, endMHz: 225, defaultStepKHz: 12.5),
        BandPreset(name: "70 cm", startMHz: 420, endMHz: 450, defaultStepKHz: 25),
        BandPreset(name: "NOAA Weather", startMHz: 162.400, endMHz: 162.550, defaultStepKHz: 25),
        BandPreset(name: "Wide VHF/UHF", startMHz: 136, endMHz: 520, defaultStepKHz: 25)
    ]

    private static let defaultsKey = "advancedFrequencyScan"

    @Published private(set) var startMHz: Double
    @Published private(set) var endMHz: Double
    @Published private(set) var currentMHz: Double
    @Published var scanStepKHz: Double { didSet { persist() } }
    @Published var fineTuningStepKHz: Double { didSet { persist() } }
    @Published var autoContinue: Bool { didSet { persist() } }
    @Published private(set) var hits: [ScanHit]

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(StoredValues.self, from: data),
           saved.startMHz > 0,
           saved.endMHz > saved.startMHz {
            startMHz = saved.startMHz
            endMHz = saved.endMHz
            currentMHz = min(max(saved.currentMHz, saved.startMHz), saved.endMHz)
            scanStepKHz = Self.scanStepOptions.contains(saved.scanStepKHz) ? saved.scanStepKHz : 12.5
            fineTuningStepKHz = Self.fineTuningStepOptions.contains(saved.fineTuningStepKHz) ? saved.fineTuningStepKHz : 0.5
            autoContinue = saved.autoContinue ?? saved.pauseOnSignal ?? false
            hits = Array((saved.hits ?? []).prefix(Self.maxRecentHits))
        } else {
            startMHz = 144
            endMHz = 148
            currentMHz = 146.520
            scanStepKHz = 12.5
            fineTuningStepKHz = 0.5
            autoContinue = false
            hits = []
        }
    }

    func setStartMHz(_ value: Double) {
        guard value > 0, value < endMHz else { return }
        startMHz = value
        currentMHz = min(max(currentMHz, startMHz), endMHz)
        persist()
    }

    func setEndMHz(_ value: Double) {
        guard value > startMHz else { return }
        endMHz = value
        currentMHz = min(max(currentMHz, startMHz), endMHz)
        persist()
    }

    @discardableResult
    func move(direction: Int, usingFineTuning: Bool) -> Bool {
        let stepMHz = (usingFineTuning ? fineTuningStepKHz : scanStepKHz) / 1_000
        let candidate = currentMHz + (Double(direction) * stepMHz)
        let boundedCandidate = min(max(candidate, startMHz), endMHz)
        let moved = abs(boundedCandidate - currentMHz) > 0.000_001
        currentMHz = boundedCandidate
        persist()
        return moved
    }

    func setCurrentMHz(_ value: Double) {
        setMonitoringMHz(min(max(value, startMHz), endMHz))
    }

    func setMonitoringMHz(_ value: Double) {
        guard value != currentMHz else { return }
        currentMHz = value
        persist()
    }

    func prepareForScan(direction: Int) {
        let start = Self.scanOrigin(currentMHz, lower: startMHz, upper: endMHz, direction: direction)
        guard start != currentMHz else { return }
        currentMHz = start
        persist()
    }

    static func scanOrigin(_ current: Double, lower: Double, upper: Double, direction: Int) -> Double {
        if current < lower || current > upper { return direction > 0 ? lower : upper }
        if direction > 0, current >= upper { return lower }
        if direction < 0, current <= lower { return upper }
        return current
    }

    static func canContinueSweep(
        from frequency: Double, lower: Double, upper: Double, direction: Int, stepKHz: Double
    ) -> Bool {
        let nextHz = (frequency * 1_000_000).rounded() + Double(direction) * stepKHz * 1_000
        let firstHz = (lower * 1_000_000).rounded()
        let finalHz = (upper * 1_000_000).rounded()
        return (firstHz...finalHz).contains(nextHz)
    }

    func applyPreset(_ preset: BandPreset) {
        startMHz = preset.startMHz
        endMHz = preset.endMHz
        currentMHz = preset.startMHz
        scanStepKHz = preset.defaultStepKHz
        persist()
    }

    func applySupportedRange(_ range: FrequencyRange) {
        startMHz = range.lowerMHz
        endMHz = range.upperMHz
        currentMHz = min(max(currentMHz, startMHz), endMHz)
        persist()
    }

    static func supportsSweep(from lower: Double, to upper: Double, in ranges: [FrequencyRange]) -> Bool {
        lower.isFinite && upper.isFinite && lower > 0 && upper > lower && upper < 1073.741824 &&
            (ranges.isEmpty || ranges.contains { $0.contains(lower) && $0.contains(upper) })
    }

    func recordHit(frequencyMHz: Double) {
        hits.removeAll { abs($0.frequencyMHz - frequencyMHz) < 0.000_001 }
        hits.insert(
            ScanHit(
                id: UUID(),
                frequencyMHz: frequencyMHz,
                detectedAt: .now
            ),
            at: 0
        )
        hits = Array(hits.prefix(Self.maxRecentHits))
        persist()
    }

    func deleteHits(at offsets: IndexSet) {
        hits.remove(atOffsets: offsets)
        persist()
    }

    func clearHits() {
        hits = []
        persist()
    }

    private func persist() {
        let values = StoredValues(
            startMHz: startMHz,
            endMHz: endMHz,
            currentMHz: currentMHz,
            scanStepKHz: scanStepKHz,
            fineTuningStepKHz: fineTuningStepKHz,
            autoContinue: autoContinue,
            pauseOnSignal: nil,
            hits: hits
        )
        guard let data = try? JSONEncoder().encode(values) else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }
}
private enum ScanOperationState: Equatable {
    case idle
    case scanning(direction: Int)
    case held(direction: Int)
    case unconfirmed(direction: Int)
    case stopping(direction: Int)

    var direction: Int {
        switch self {
        case .idle: 1
        case .scanning(let direction), .held(let direction),
             .unconfirmed(let direction), .stopping(let direction): direction
        }
    }

    var statusText: String {
        switch self {
        case .idle: "Ready"
        case .scanning(let direction): direction > 0 ? "Scanning up" : "Scanning down"
        case .held: "Held on signal"
        case .unconfirmed: "Scan status unavailable"
        case .stopping: "Stopping"
        }
    }
}

struct ScanSignalGate {
    private var lastHit: Double?
    private var waitingForClear: Bool

    init(resumingFrom hit: Double? = nil) {
        lastHit = hit
        waitingForClear = hit != nil
    }

    mutating func accept(frequency: Double, tuned: Bool, direction: Int, stepKHz: Double) -> Bool {
        // Stock v147 can keep reporting a tuned signal after advancing to a new frequency.
        let advanced = lastHit.map { (frequency - $0) * Double(direction) >= stepKHz / 2_000 } ?? true
        if !tuned {
            if advanced { waitingForClear = false }
            return false
        }
        guard advanced, !waitingForClear else { return false }
        lastHit = frequency
        waitingForClear = true
        return true
    }
}

struct NativeScanStart {
    enum Observation: Equatable {
        case awaitingConfirmation
        case active
        case ended
        case unconfirmed
    }

    private let mode: FrequencyMode
    private let deadline: ContinuousClock.Instant
    private var confirmed = false

    init(mode: FrequencyMode, sentAt: ContinuousClock.Instant) {
        self.mode = mode
        deadline = sentAt + .seconds(1)
    }

    mutating func observe(_ status: FrequencyModeStatus, at time: ContinuousClock.Instant) -> Observation {
        if status.mode == mode {
            confirmed = true
            return .active
        }
        if confirmed { return .ended }
        return time < deadline ? .awaitingConfirmation : .unconfirmed
    }
}

struct AdvancedFrequencyScanView: View {
    @EnvironmentObject private var radioManager: RadioManager
    @StateObject private var scanStore = AdvancedFrequencyScanStore()
    @State private var operation: ScanOperationState = .idle
    @State private var scanMonitoringTask: Task<Void, Never>?
    @State private var heldMonitoringTask: Task<Void, Never>?
    @State private var scanError: String?
    @State private var scanNotice: String?
    @State private var currentReceiveTone: SubAudio?
    @State private var currentTransmitTone: SubAudio?
    @State private var isShowingSetup = false
    @State private var hitToSave: AdvancedFrequencyScanStore.ScanHit?
    @State private var supportedReceiveRanges: [FrequencyRange] = []
    @State private var lastFrequencyScanNotificationAt: Date?

    private var isScanning: Bool {
        if case .scanning = operation { return true }
        return false
    }

    private var isHeld: Bool {
        if case .held = operation { return true }
        return false
    }

    private var isStopping: Bool {
        if case .stopping = operation { return true }
        return false
    }

    private var isNotificationSupported: Bool {
        radioManager.radioController?.supportsFrequencyScanStatusNotifications == true
    }

    var body: some View {
        List {
            liveFrequency

            Section("Scan") {
                scanControls
                if operation != .idle {
                    Button("Stop Scan", systemImage: "stop.fill", action: stopRapidScan)
                        .disabled(!radioManager.isConnected || isStopping)
                }
            }

            if case .held = operation {
                Section("Fine Tune") {
                    fineTuneControls
                }
            }

            recentHits

            if let scanNotice {
                Section {
                    Label(scanNotice, systemImage: "stop.circle")
                        .foregroundStyle(.secondary)
                }
            }

            if let scanError {
                Section {
                    Label(scanError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Advanced Scan")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isShowingSetup = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .accessibilityLabel("Scan setup")
                .disabled(isScanning)
            }
        }
        .sheet(isPresented: $isShowingSetup) {
            AdvancedScanSetupView(
                store: scanStore,
                supportedReceiveRanges: supportedReceiveRanges
            )
        }
        .sheet(item: $hitToSave) { hit in
            ScanHitSaveSheet(hit: hit)
                .environmentObject(radioManager)
        }
        .task(id: radioManager.isConnected) { await loadSupportedRanges() }
        .onChange(of: radioManager.isConnected) { _, isConnected in
            if !isConnected {
                supportedReceiveRanges = []
                if operation != .idle {
                    let direction = operation.direction
                    cancelMonitoring()
                    operation = .unconfirmed(direction: direction)
                }
            }
        }
        .onDisappear(perform: stopScan)
    }

    private var liveFrequency: some View {
        Section {
            VStack(spacing: 12) {
                Label(operation.statusText, systemImage: statusSymbol)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(statusColor)

                Text(String(format: "%.4f MHz", scanStore.currentMHz))
                    .font(.system(size: 34, weight: .semibold, design: .monospaced))
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)

                LabeledContent("Range") {
                    Text(String(format: "%.3f - %.3f MHz", scanStore.startMHz, scanStore.endMHz))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Scan Step") {
                    Text(stepLabel(scanStore.scanStepKHz))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if isScanning || isHeld {
                    LabeledContent("RX Tone") {
                        Text(currentReceiveTone?.scanToneLabel ?? "None")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    LabeledContent("TX Tone") {
                        Text(currentTransmitTone?.scanToneLabel ?? "None")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private var scanControls: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 12) {
                scanControlButtons
            }
        } else {
            scanControlButtons
        }
    }

    private var scanControlButtons: some View {
        HStack(spacing: 12) {
            scanActionButton(
                title: "Down",
                systemImage: "backward.fill",
                action: { startRapidScan(direction: -1) }
            )

            switch operation {
            case .scanning:
                scanActionButton(
                    title: "Hold",
                    systemImage: "pause.fill",
                    action: holdScan
                )
            case .held:
                scanActionButton(
                    title: "Resume",
                    systemImage: "play.fill",
                    action: resumeScan
                )
            case .idle, .unconfirmed, .stopping:
                scanActionButton(
                    title: "Hold",
                    systemImage: "pause.fill",
                    action: {},
                    isEnabled: false
                )
            }

            scanActionButton(
                title: "Up",
                systemImage: "forward.fill",
                action: { startRapidScan(direction: 1) }
            )
        }
    }

    private var fineTuneControls: some View {
        HStack {
            fineTuneButton(title: "Fine tune down", systemImage: "minus", direction: -1)

            VStack(spacing: 2) {
                Text("Fine Tune")
                    .font(.subheadline.weight(.medium))
                Text(stepLabel(scanStore.fineTuningStepKHz))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)

            fineTuneButton(title: "Fine tune up", systemImage: "plus", direction: 1)
        }
    }

    @ViewBuilder
    private var recentHits: some View {
        Section {
            if scanStore.hits.isEmpty {
                ContentUnavailableView(
                    "No hits yet",
                    systemImage: "dot.radiowaves.left.and.right",
                    description: Text("Detected frequencies appear here while scanning.")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            } else {
                ForEach(scanStore.hits) { hit in
                    hitRow(hit)
                }
                .onDelete(perform: scanStore.deleteHits)
            }
        } header: {
            HStack {
                Text("Recent Hits")
                Spacer()
                if !scanStore.hits.isEmpty {
                    Button("Clear", role: .destructive) {
                        scanStore.clearHits()
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    private func hitRow(_ hit: AdvancedFrequencyScanStore.ScanHit) -> some View {
        HStack {
            Button {
                tuneAndMonitor(hit)
            } label: {
                HStack {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: "%.4f MHz", hit.frequencyMHz))
                            .font(.body.monospacedDigit())
                        Text(hit.detectedAt, style: .time)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
            .buttonStyle(.plain)

            Button {
                hitToSave = hit
            } label: {
                Image(systemName: "tray.and.arrow.down")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Save hit to memory")
        }
        .accessibilityElement(children: .contain)
        .accessibilityHint("Swipe to delete this hit.")
    }

    @ViewBuilder
    private func scanActionButton(
        title: String,
        systemImage: String,
        action: @escaping () -> Void,
        isEnabled: Bool = true
    ) -> some View {
        if #available(iOS 26.0, *) {
            Button(action: action) {
                scanActionLabel(title: title, systemImage: systemImage)
            }
            .buttonStyle(.glass)
            .disabled(!isEnabled || !radioManager.isConnected || radioManager.isBusy || isStopping)
        } else {
            Button(action: action) {
                scanActionLabel(title: title, systemImage: systemImage)
            }
            .buttonStyle(.bordered)
            .disabled(!isEnabled || !radioManager.isConnected || radioManager.isBusy || isStopping)
        }
    }

    private func scanActionLabel(title: String, systemImage: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.headline)
            Text(title)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 48)
    }

    private func fineTuneButton(title: String, systemImage: String, direction: Int) -> some View {
        Button {
            fineTune(direction: direction)
        } label: {
            Image(systemName: systemImage)
                .frame(width: 36, height: 36)
        }
        .buttonStyle(.bordered)
        .disabled(!radioManager.isConnected || radioManager.isBusy)
        .accessibilityLabel(title)
    }

    private var statusSymbol: String {
        switch operation {
        case .idle: "dot.radiowaves.left.and.right"
        case .scanning: "wave.3.right"
        case .held: "antenna.radiowaves.left.and.right"
        case .unconfirmed: "questionmark.circle"
        case .stopping: "stop.circle"
        }
    }

    private var statusColor: Color {
        switch operation {
        case .scanning: .accentColor
        case .idle, .held, .stopping: .secondary
        case .unconfirmed: .orange
        }
    }

    private func startRapidScan(direction: Int) {
        guard radioManager.isConnected, !radioManager.isBusy, !isStopping else { return }
        guard AdvancedFrequencyScanStore.supportsSweep(
            from: scanStore.startMHz, to: scanStore.endMHz, in: supportedReceiveRanges
        ) else {
            scanError = "Choose a receive range supported by this radio before scanning."
            isShowingSetup = true
            return
        }

        guard AdvancedFrequencyScanStore.canContinueSweep(
            from: scanStore.startMHz, lower: scanStore.startMHz, upper: scanStore.endMHz,
            direction: 1, stepKHz: scanStore.scanStepKHz
        ) else {
            scanError = "Choose a smaller scan step or a wider range."
            isShowingSetup = true
            return
        }

        scanError = nil
        scanNotice = nil
        let heldFrequency = isHeld ? scanStore.currentMHz : nil
        scanStore.prepareForScan(direction: direction)
        if !AdvancedFrequencyScanStore.canContinueSweep(
            from: scanStore.currentMHz, lower: scanStore.startMHz, upper: scanStore.endMHz,
            direction: direction, stepKHz: scanStore.scanStepKHz
        ) {
            scanStore.setCurrentMHz(direction > 0 ? scanStore.startMHz : scanStore.endMHz)
        }
        let resumingFrom = heldFrequency == scanStore.currentMHz ? heldFrequency : nil
        cancelMonitoring()
        operation = .scanning(direction: direction)
        let mode: FrequencyMode = direction > 0 ? .scanUp : .scanDown

        scanMonitoringTask = Task { @MainActor in
            do {
                let initialStatus = try await radioManager.getFrequencyScanStatus()
                currentReceiveTone = initialStatus.rxSubAudio
                currentTransmitTone = initialStatus.txSubAudio
                try Task.checkCancellation()
                let sentAt = ContinuousClock.now
                lastFrequencyScanNotificationAt = .now
                try await sendFrequencyMode(mode)
                try await monitorNativeScan(direction: direction, mode: mode, sentAt: sentAt, resumingFrom: resumingFrom)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled {
                    operation = .unconfirmed(direction: direction)
                    scanMonitoringTask = nil
                    scanError = "Unable to confirm scan status: \(error.localizedDescription)"
                }
            }
        }
    }

    private func holdScan() {
        guard isScanning else { return }
        let direction = operation.direction
        holdFrequency(direction: direction, tuneExactly: true)
    }

    private func resumeScan() {
        guard case .held(let direction) = operation else { return }
        startRapidScan(direction: direction)
    }

    private func stopRapidScan() {
        stopScan()
    }

    private func cancelMonitoring() {
        scanMonitoringTask?.cancel()
        scanMonitoringTask = nil
        heldMonitoringTask?.cancel()
        heldMonitoringTask = nil
        lastFrequencyScanNotificationAt = nil
    }

    private func stopScan() {
        guard operation != .idle, !isStopping else { return }
        let direction = operation.direction
        cancelMonitoring()
        guard radioManager.isConnected else { return }
        operation = .stopping(direction: direction)
        scanError = nil
        scanMonitoringTask = Task { @MainActor in
            do {
                try await stopAndVerify()
                try Task.checkCancellation()
                operation = .idle
                scanMonitoringTask = nil
            } catch {
                guard !Task.isCancelled else { return }
                operation = .unconfirmed(direction: direction)
                scanMonitoringTask = nil
                scanError = "Unable to verify that the radio stopped: \(error.localizedDescription)"
            }
        }
    }

    private func fineTune(direction: Int) {
        _ = scanStore.move(direction: direction, usingFineTuning: true)
        holdFrequency(direction: operation.direction, tuneExactly: true)
    }

    private func tuneAndMonitor(_ hit: AdvancedFrequencyScanStore.ScanHit) {
        guard !isStopping else { return }
        scanNotice = nil
        scanStore.setMonitoringMHz(hit.frequencyMHz)
        holdFrequency(direction: operation.direction, tuneExactly: true)
    }

    private func holdFrequency(direction: Int, tuneExactly: Bool) {
        cancelMonitoring()
        scanError = nil
        operation = .held(direction: direction)
        startHeldMonitoring(direction: direction, tuneExactly: tuneExactly)
    }

    private func stopAndVerify() async throws {
        try await sendFrequencyMode(.off)
        let deadline = ContinuousClock.now + .seconds(1)
        repeat {
            try Task.checkCancellation()
            let status = try await radioManager.getFrequencyScanStatus()
            try Task.checkCancellation()
            if status.mode == .off { return }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw ProtocolError.timeout
    }

    private func sendFrequencyMode(_ mode: FrequencyMode) async throws {
        try await radioManager.setFrequencyScan(
            frequencyMHz: scanStore.currentMHz,
            mode: mode,
            stepKHz: scanStore.scanStepKHz,
            rxSubAudio: currentReceiveTone,
            txSubAudio: currentTransmitTone
        )
    }

    private func monitorNativeScan(
        direction: Int, mode: FrequencyMode, sentAt: ContinuousClock.Instant, resumingFrom: Double?
    ) async throws {
        var start = NativeScanStart(mode: mode, sentAt: sentAt)
        var signal = ScanSignalGate(resumingFrom: resumingFrom)
        while !Task.isCancelled && isScanning {
            try await Task.sleep(nanoseconds: 100_000_000)
            guard let status = try await nextFrequencyScanStatus() else { continue }
            try Task.checkCancellation()

            switch start.observe(status, at: .now) {
            case .awaitingConfirmation:
                continue
            case .unconfirmed:
                operation = .unconfirmed(direction: direction)
                scanMonitoringTask = nil
                scanError = "The radio did not confirm that scanning started."
                return
            case .ended:
                // An indication from the previous tuning operation can arrive out of order.
                let confirmedStatus = try await radioManager.getFrequencyScanStatus()
                try Task.checkCancellation()
                if confirmedStatus.mode == mode {
                    continue
                }
                updateLiveStatus(confirmedStatus)
                if confirmedStatus.isTuned {
                    operation = .held(direction: direction)
                    startHeldMonitoring(direction: direction)
                } else {
                    operation = .idle
                }
                scanMonitoringTask = nil
                return
            case .active:
                break
            }

            let isInRange = (scanStore.startMHz...scanStore.endMHz).contains(status.rxMHz)
            let isNewHit = isInRange && signal.accept(frequency: status.rxMHz, tuned: status.isTuned,
                                                       direction: direction, stepKHz: scanStore.scanStepKHz)
            if hasReachedScanBoundary(status, direction: direction) {
                updateLiveStatus(status)
                if isNewHit {
                    scanStore.recordHit(frequencyMHz: status.rxMHz)
                }
                try await stopAtScanBoundary(direction: direction)
                continue
            }

            updateLiveStatus(status)

            guard isNewHit else { continue }
            scanStore.recordHit(frequencyMHz: status.rxMHz)

            if scanStore.autoContinue {
                guard AdvancedFrequencyScanStore.canContinueSweep(
                    from: status.rxMHz, lower: scanStore.startMHz, upper: scanStore.endMHz,
                    direction: direction, stepKHz: scanStore.scanStepKHz
                ) else {
                    try await stopAtScanBoundary(direction: direction)
                    return
                }
                // The radio advances from the supplied frequency when starting a sweep.
                let sentAt = ContinuousClock.now
                lastFrequencyScanNotificationAt = .now
                try await sendFrequencyMode(mode)
                start = NativeScanStart(mode: mode, sentAt: sentAt)
            } else {
                holdFrequency(direction: direction, tuneExactly: true)
                return
            }
        }
    }

    private func startHeldMonitoring(direction: Int, tuneExactly: Bool = false) {
        heldMonitoringTask?.cancel()
        heldMonitoringTask = Task { @MainActor in
            do {
                if tuneExactly {
                    lastFrequencyScanNotificationAt = .now
                    try await sendFrequencyMode(.exact)
                }
                try await monitorHeldFrequency(direction: direction, tuneExactly: tuneExactly)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled {
                    heldMonitoringTask = nil
                    operation = .unconfirmed(direction: direction)
                    scanError = "Unable to monitor held frequency: \(error.localizedDescription)"
                }
            }
        }
    }

    private func monitorHeldFrequency(direction: Int, tuneExactly: Bool) async throws {
        var tune = tuneExactly ? NativeScanStart(mode: .exact, sentAt: .now) : nil
        while !Task.isCancelled && isHeld {
            try await Task.sleep(nanoseconds: 500_000_000)
            guard let status = try await nextFrequencyScanStatus() else { continue }
            try Task.checkCancellation()
            if let observation = tune?.observe(status, at: .now) {
                if observation == .awaitingConfirmation { continue }
                if observation == .unconfirmed {
                    operation = .unconfirmed(direction: direction)
                    heldMonitoringTask = nil
                    scanError = "The radio did not confirm the held frequency."
                    return
                }
            }
            updateLiveStatus(status)

            if status.mode == .off {
                operation = .idle
                heldMonitoringTask = nil
                return
            }
        }
    }

    private func updateLiveStatus(_ status: FrequencyModeStatus) {
        if isScanning {
            scanStore.setCurrentMHz(status.rxMHz)
        } else {
            scanStore.setMonitoringMHz(status.rxMHz)
        }
        currentReceiveTone = status.rxSubAudio
        currentTransmitTone = status.txSubAudio
    }

    private func hasReachedScanBoundary(
        _ status: FrequencyModeStatus,
        direction: Int
    ) -> Bool {
        direction > 0
            ? status.rxMHz >= scanStore.endMHz
            : status.rxMHz <= scanStore.startMHz
    }

    private func stopAtScanBoundary(direction: Int) async throws {
        scanStore.setCurrentMHz(direction > 0 ? scanStore.endMHz : scanStore.startMHz)
        operation = .stopping(direction: direction)
        scanNotice = "Reached scan boundary."
        try await stopAndVerify()
        try Task.checkCancellation()
        operation = .idle
        scanMonitoringTask = nil
    }

    private func loadSupportedRanges() async {
        guard radioManager.isConnected else { return }
        do {
            let ranges = try await radioManager.getFrequencyRanges().receiveFMRanges
            if !Task.isCancelled { supportedReceiveRanges = ranges }
        } catch {
            // Older firmware can omit command 39; manual band-plan entry remains available.
            if !Task.isCancelled { supportedReceiveRanges = [] }
        }
    }

    /// Prefer status-change events when firmware advertises capability 143. If that
    /// stream is quiet, use the stock app's command-36 polling fallback.
    private func nextFrequencyScanStatus() async throws -> FrequencyModeStatus? {
        if isNotificationSupported,
           let controller = radioManager.radioController,
           let updatedAt = controller.frequencyScanStatusUpdatedAt,
           let notificationStatus = controller.frequencyScanStatus {
            if lastFrequencyScanNotificationAt.map({ updatedAt > $0 }) ?? true {
                lastFrequencyScanNotificationAt = updatedAt
                return notificationStatus
            }

            if updatedAt == lastFrequencyScanNotificationAt, Date.now.timeIntervalSince(updatedAt) < 0.75 {
                return nil
            }
        }

        return try await radioManager.getFrequencyScanStatus()
    }

    private func stepLabel(_ value: Double) -> String {
        value.rounded() == value ? "\(Int(value)) kHz" : "\(value) kHz"
    }
}

private struct AdvancedScanSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: AdvancedFrequencyScanStore
    let supportedReceiveRanges: [FrequencyRange]

    var body: some View {
        NavigationStack {
            Form {
                Section("Frequency Range") {
                    TextField(
                        "Start MHz",
                        value: Binding(
                            get: { store.startMHz },
                            set: { store.setStartMHz($0) }
                        ),
                        format: .number.precision(.fractionLength(3))
                    )
                    .keyboardType(.decimalPad)

                    TextField(
                        "End MHz",
                        value: Binding(
                            get: { store.endMHz },
                            set: { store.setEndMHz($0) }
                        ),
                        format: .number.precision(.fractionLength(3))
                    )
                    .keyboardType(.decimalPad)
                }

                if !supportedReceiveRanges.isEmpty {
                    Section {
                        ForEach(supportedReceiveRanges) { range in
                            Button {
                                store.applySupportedRange(range)
                            } label: {
                                HStack {
                                    Text(range.displayName)
                                    Spacer()
                                    if range.contains(store.startMHz) && range.contains(store.endMHz) {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("Radio Ranges")
                    } footer: {
                        Text("Receive ranges reported by the connected radio.")
                    }
                }

                Section {
                    ForEach(AdvancedFrequencyScanStore.bandPresets) { preset in
                        Button {
                            store.applyPreset(preset)
                        } label: {
                            HStack {
                                Text(preset.name)
                                Spacer()
                                Text(
                                    String(
                                        format: "%.3f - %.3f MHz",
                                        preset.startMHz,
                                        preset.endMHz
                                    )
                                )
                                .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(!AdvancedFrequencyScanStore.supportsSweep(
                            from: preset.startMHz, to: preset.endMHz, in: supportedReceiveRanges
                        ))
                    }
                } header: {
                    Text("Band Presets")
                } footer: {
                    Text("Presets outside a continuous receive range reported by the radio are disabled.")
                }

                Section("Steps") {
                    Picker("Scan Step", selection: $store.scanStepKHz) {
                        ForEach(AdvancedFrequencyScanStore.scanStepOptions, id: \.self) { step in
                            Text(stepLabel(step)).tag(step)
                        }
                    }

                    Picker("Fine Tune Step", selection: $store.fineTuningStepKHz) {
                        ForEach(AdvancedFrequencyScanStore.fineTuningStepOptions, id: \.self) { step in
                            Text(stepLabel(step)).tag(step)
                        }
                    }
                }

                Section {
                    Toggle("Continue after a signal", isOn: $store.autoContinue)
                } footer: {
                    Text("When off, the radio holds on a detected signal until you choose Resume.")
                }
            }
            .navigationTitle("Scan Setup")
            .scrollDismissesKeyboard(.interactively)
            .fieldHTKeyboardDismissal()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }

    private func stepLabel(_ value: Double) -> String {
        value.rounded() == value ? "\(Int(value)) kHz" : "\(value) kHz"
    }
}

private struct ScanHitSaveSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var radioManager: RadioManager

    let hit: AdvancedFrequencyScanStore.ScanHit

    @State private var groupIndex = 0
    @State private var slot = 0
    @State private var reviewedSlot: ReviewedSlot?
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var isShowingOverwriteConfirmation = false

    private struct ReviewedSlot {
        let controller: RadioController
        let group: Int
        let groupName: String
        let channel: Channel
    }

    private var maximumSlot: Int {
        max(radioManager.memoryChannelCount - 1, 0)
    }

    private var hasMemoryGroups: Bool {
        !radioManager.regionNames.isEmpty && radioManager.memoryChannelCount > 0
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Detected") {
                    LabeledContent("Frequency") {
                        Text(String(format: "%.4f MHz", hit.frequencyMHz))
                            .monospacedDigit()
                    }
                }

                Section("Save To") {
                    Picker("Memory Group", selection: $groupIndex) {
                        ForEach(Array(radioManager.regionNames.enumerated()), id: \.offset) { index, name in
                            Text(name).tag(index)
                        }
                    }

                    Stepper(value: $slot, in: 0...maximumSlot) {
                        LabeledContent("Channel") {
                            Text(String(format: "%03d", slot + 1))
                                .monospacedDigit()
                        }
                    }
                }
                .disabled(isWorking || isShowingOverwriteConfirmation)

                if let existingChannel = reviewedSlot?.channel, !existingChannel.isEmptyMemorySlot {
                    Section {
                        LabeledContent("Existing Frequency") {
                            Text(String(format: "%.4f MHz", existingChannel.rxFreq))
                                .monospacedDigit()
                        }
                        if !existingChannel.name.isEmpty {
                            LabeledContent("Existing Name", value: existingChannel.name)
                        }
                    } header: {
                        Text("Existing Channel")
                    } footer: {
                        Text("Saving will replace this channel after confirmation.")
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Save Scan Hit")
            .scrollDismissesKeyboard(.interactively)
            .fieldHTKeyboardDismissal()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                    .disabled(isWorking)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        checkTargetSlot()
                    } label: {
                        if isWorking {
                            ProgressView()
                        } else {
                            Text("Save")
                        }
                    }
                    .disabled(!hasMemoryGroups || isWorking || !radioManager.isConnected)
                }
            }
            .onAppear {
                groupIndex = min(radioManager.activeRegionIndex, max(radioManager.regionNames.count - 1, 0))
            }
            .onChange(of: groupIndex) {
                reviewedSlot = nil
            }
            .onChange(of: slot) {
                reviewedSlot = nil
            }
            .onChange(of: radioManager.isConnected) {
                reviewedSlot = nil
                isShowingOverwriteConfirmation = false
            }
            .confirmationDialog(
                "Replace Existing Channel?",
                isPresented: $isShowingOverwriteConfirmation,
                titleVisibility: .visible
            ) {
                Button("Replace", role: .destructive) {
                    if let reviewedSlot { saveHit(replacing: reviewedSlot) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let reviewedSlot {
                    Text("Channel \(reviewedSlot.channel.channelID + 1) in \(reviewedSlot.groupName) will be replaced.")
                }
            }
        }
    }

    private func checkTargetSlot() {
        guard let controller = radioManager.radioController else { return }
        let group = groupIndex
        let target = slot
        let groupName = radioManager.regionNames[safe: group] ?? "this group"
        errorMessage = nil
        reviewedSlot = nil
        isWorking = true

        Task {
            do {
                let channel = try await radioManager.memoryChannel(inRegion: group, slot: target)
                guard radioManager.isConnected, radioManager.radioController === controller,
                      groupIndex == group, slot == target else { throw ChannelPlanError.radioChanged }
                let review = ReviewedSlot(controller: controller, group: group, groupName: groupName, channel: channel)
                reviewedSlot = review
                isWorking = false

                if channel.isEmptyMemorySlot {
                    saveHit(replacing: review)
                } else {
                    isShowingOverwriteConfirmation = true
                }
            } catch {
                isWorking = false
                errorMessage = "Unable to inspect this channel: \(error.localizedDescription)"
            }
        }
    }

    private func saveHit(replacing review: ReviewedSlot) {
        errorMessage = nil
        isWorking = true

        Task {
            do {
                try await radioManager.saveScanHit(
                    frequencyMHz: hit.frequencyMHz,
                    rxSubAudio: nil,
                    inRegion: review.group,
                    replacing: review.channel,
                    on: review.controller
                )
                dismiss()
            } catch {
                isWorking = false
                reviewedSlot = nil
                errorMessage = "Unable to save this channel: \(error.localizedDescription)"
            }
        }
    }
}

private extension Channel {
    var isEmptyMemorySlot: Bool {
        rxFreq <= 0 && txFreq <= 0 && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

private extension SubAudio {
    var scanToneLabel: String {
        switch self {
        case .frequency(let hertz):
            return String(format: "PL %.1f Hz", hertz)
        case .dcs(let dcs):
            return String(format: "DCS %03d", dcs.n)
        }
    }
}

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
