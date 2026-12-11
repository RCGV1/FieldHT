import Foundation

public enum AudioConsoleReadiness: Equatable {
    case connectRadio, connecting, audioUnavailable, enableAudio, openingAudio, armPTT, ready
    case transmitUnavailable(String)

    public static func resolve(connected: Bool, connecting: Bool, supportsAudio: Bool, audioEnabled: Bool,
                               audioConnecting: Bool, armed: Bool, transmitIssue: String?) -> Self {
        guard connected else { return connecting ? .connecting : .connectRadio }
        guard supportsAudio else { return .audioUnavailable }
        if audioConnecting { return .openingAudio }
        guard audioEnabled else { return .enableAudio }
        if let transmitIssue { return .transmitUnavailable(transmitIssue) }
        return armed ? .ready : .armPTT
    }

    public var title: String {
        switch self {
        case .connectRadio: return "Connect a radio to start"
        case .connecting: return "Connecting to your radio"
        case .audioUnavailable: return "This radio has no Mac audio service"
        case .enableAudio: return "Turn on the audio link"
        case .openingAudio: return "Opening the audio link"
        case .armPTT: return "Receive monitoring is ready"
        case .ready: return "Audio and PTT are ready"
        case .transmitUnavailable: return "Receive monitoring is available"
        }
    }
    public var detail: String {
        switch self {
        case .connectRadio: return "You can still test your Mac microphone without a radio."
        case .connecting: return "You can cancel the attempt in Connect."
        case .audioUnavailable: return "Radio control remains available. Bluetooth Classic audio is required for PTT."
        case .enableAudio: return "Enable Bluetooth audio to listen or use the Mac microphone."
        case .openingAudio: return "Transmission stays disabled until the audio service is ready."
        case .armPTT: return "Check the transmit frequency, then arm PTT when you want to talk."
        case .ready: return "Hold PTT to talk. Release to listen again."
        case .transmitUnavailable(let reason): return reason
        }
    }
}
