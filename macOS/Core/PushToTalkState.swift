import Foundation

public enum PTTMode: String, CaseIterable, Identifiable {
    case hold = "Hold to talk"
    case toggle = "Click to toggle"
    public var id: String { rawValue }
}

public enum PTTInput: Hashable { case pointer, keyboard, accessibility }

public enum PTTAction: Equatable { case none, start, stop }

/// Input intent only. Radio transmission is reported separately by the audio engine and radio status.
public struct PushToTalkState {
    public private(set) var inputs = Set<PTTInput>()
    public private(set) var latched = false
    public var requested: Bool { latched || !inputs.isEmpty }
    public init() {}

    public mutating func press(_ input: PTTInput, permitted: Bool) -> PTTAction {
        guard permitted, !inputs.contains(input) else { return .none }
        let wasRequested = requested
        inputs.insert(input)
        return wasRequested ? .none : .start
    }

    public mutating func release(_ input: PTTInput) -> PTTAction {
        let wasRequested = requested
        inputs.remove(input)
        return wasRequested && !requested ? .stop : .none
    }

    public mutating func toggle(permitted: Bool) -> PTTAction {
        if requested { cancel(); return .stop }
        guard permitted else { return .none }
        latched = true
        return .start
    }

    public mutating func cancel() { inputs.removeAll(); latched = false }
}
