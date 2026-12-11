import SwiftUI
import AppKit
import FieldHTMacCore

/// A local first-responder control, not a global keyboard hook. Text fields keep their Space key.
final class PTTControlView: NSView {
    var enabled = false {
        didSet { if oldValue && !enabled { pointerDown = false; keyDown = false } }
    }
    var onDown: ((PTTInput) -> Void)?
    var onUp: ((PTTInput, Bool) -> Void)?
    var onCancel: (() -> Void)?
    var onActivate: (() -> Void)?
    var onFocus: ((Bool) -> Void)?
    private var pointerDown = false
    private var keyDown = false
    private var observers = [NSObjectProtocol]()

    override var acceptsFirstResponder: Bool { enabled }
    override var canBecomeKeyView: Bool { enabled }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    override func becomeFirstResponder() -> Bool { onFocus?(true); return true }
    override func resignFirstResponder() -> Bool { onFocus?(false); cancelInputs(); return true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        guard let window else { cancelInputs(); return }
        for (name, object) in [(NSWindow.didResignKeyNotification, window as AnyObject),
                               (NSApplication.didResignActiveNotification, NSApp as AnyObject)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancelInputs() }
            })
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard enabled, window?.isKeyWindow == true, NSApp.isActive, !pointerDown else { return }
        window?.makeFirstResponder(self)
        pointerDown = true
        onDown?(.pointer)
    }
    override func mouseUp(with event: NSEvent) {
        guard pointerDown else { return }
        pointerDown = false
        onUp?(.pointer, bounds.contains(convert(event.locationInWindow, from: nil)))
    }
    override func mouseDragged(with event: NSEvent) {
        if pointerDown, !bounds.contains(convert(event.locationInWindow, from: nil)) { cancelInputs() }
    }
    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 49 else {
            if event.keyCode == 53 { cancelInputs(); return }
            super.keyDown(with: event); return
        }
        guard enabled, !event.isARepeat, !keyDown,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return }
        keyDown = true; onDown?(.keyboard)
    }
    override func keyUp(with event: NSEvent) {
        guard event.keyCode == 49, keyDown else { super.keyUp(with: event); return }
        keyDown = false; onUp?(.keyboard, true)
    }
    override func cancelOperation(_ sender: Any?) { cancelInputs() }
    override func accessibilityPerformPress() -> Bool {
        guard enabled else { return false }
        onActivate?(); return true
    }
    override func isAccessibilityEnabled() -> Bool { enabled }

    func cancelInputs() {
        pointerDown = false; keyDown = false
        onCancel?()
    }
    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }
}

private struct PTTInputSurface: NSViewRepresentable {
    let audio: MacAudioEngine
    let label: String
    let onFocus: (Bool) -> Void

    func makeNSView(context: Context) -> PTTControlView {
        let view = PTTControlView()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityIdentifier("audio.pushToTalk")
        return view
    }
    func updateNSView(_ view: PTTControlView, context: Context) {
        view.onDown = { audio.pttPressed($0) }
        view.onUp = { audio.pttReleased($0, commit: $1) }
        view.onCancel = { audio.cancelPTTInteraction() }
        view.onActivate = { audio.pttAccessibleActivate() }
        view.onFocus = onFocus
        view.enabled = audio.canUsePTT
        view.setAccessibilityLabel(label)
        let instructions = audio.pttMode == .hold
            ? "Hold the mouse or focus this control and hold Space to talk. Release to stop."
            : "Click or press Space to start; repeat to stop."
        view.setAccessibilityHelp(instructions + " Escape cancels. VoiceOver activation toggles transmission; activate again to stop.")
    }
    static func dismantleNSView(_ view: PTTControlView, coordinator: ()) { view.cancelInputs() }
}

struct PushToTalkButton: View {
    let session: MacRadioSession
    var compact = false
    @State private var focused = false
    private var audio: MacAudioEngine { session.audio }
    private var tint: Color {
        if audio.stopping { return .orange }
        if audio.transmitting { return .red }
        return audio.canUsePTT ? .blue : .secondary
    }
    private var title: String {
        if audio.stopping { return "Releasing PTT" }
        if audio.transmitting { return audio.transmitKind == .microphone ? "Transmitting" : "Sending audio" }
        if audio.preparing, audio.transmitKind == .microphone { return "Preparing microphone" }
        return "Push to Talk"
    }
    private var detail: String {
        if audio.stopping { return "Waiting for the stop marker to finish" }
        if audio.transmitting {
            if audio.transmitKind != .microphone { return "Use Stop Transmission to cancel this audio" }
            return audio.ptt.latched ? "Click again or press Escape to stop" : "Release to stop"
        }
        if !session.connected { return "Connect a radio first" }
        if !audio.enabled { return "Enable Bluetooth audio first" }
        if !session.transmitArmed { return "Arm transmission to use PTT" }
        if let reason = session.pttUnavailableReason { return reason }
        if audio.preparing { return "Wait for the audio operation to finish" }
        if audio.microphoneTestPreparing { return "Finish microphone setup first" }
        return audio.pttMode == .hold ? "Hold mouse or focused Space key" : "Click to start; click again to stop"
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: compact ? 14 : 20)
                .fill(tint.opacity(audio.transmitting ? 0.16 : 0.08))
            HStack(spacing: compact ? 12 : 18) {
                Image(systemName: audio.stopping ? "stop.circle" : audio.transmitting ? "waveform" : "mic.fill")
                    .font(.system(size: compact ? 24 : 38, weight: .semibold)).foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(compact ? .headline : .title2.bold())
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !compact { Spacer(minLength: 0) }
            }.padding(compact ? 14 : 24)
                .allowsHitTesting(false).accessibilityHidden(true)
            RoundedRectangle(cornerRadius: compact ? 14 : 20)
                .stroke(focused && audio.canUsePTT ? Color.accentColor : tint.opacity(audio.transmitting ? 0.9 : 0.35), lineWidth: (focused && audio.canUsePTT) || audio.transmitting ? 2 : 1)
                .allowsHitTesting(false)
            PTTInputSurface(audio: audio, label: "\(title). \(detail)", onFocus: { focused = $0 })
        }
        .frame(maxWidth: .infinity).frame(height: compact ? 72 : 112)
        .help(detail)
        .onDisappear { audio.cancelPTTInteraction() }
    }
}
