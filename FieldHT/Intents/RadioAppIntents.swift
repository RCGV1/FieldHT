//
//  RadioAppIntents.swift
//  FieldHT
//
//  Siri / Shortcuts App Intents for radio control.
//  Every intent throws RadioNotConnectedError when no radio is connected via BLE.
//

import AppIntents
import Foundation

private extension RadioManager {
    func writeIntentSetting(_ change: @escaping (inout Settings) -> Void) async throws {
        guard isConnected, let controller = radioController else { throw RadioNotConnectedError() }
        guard !isBusy, switchingRegion == nil else { throw RadioMaintenanceError.operationInProgress }
        let session = controller.sessionID
        try await controller.updateSettings(change)
        guard isConnected, radioController === controller, controller.sessionID == session else {
            throw RadioNotConnectedError()
        }
    }
}

// MARK: - Switch Zone

struct SwitchZoneIntent: AppIntent {
    static var title: LocalizedStringResource = "Switch Zone"
    static var description = IntentDescription(
        "Switch the radio to a different memory zone (group of channels)."
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Zone")
    var zone: ZoneEntity

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let manager = try RadioIntentBridge.shared.requireConnected()
        guard let index = Int(zone.id), manager.regionNames.indices.contains(index),
              manager.regionNames[index] == zone.name else { throw RadioError.invalidChannelID }
        try await manager.setRegionAndVerify(index)
        return .result(dialog: "Switched to \(zone.name).")
    }
}

// MARK: - Switch Channel

struct SwitchChannelIntent: AppIntent {
    static var title: LocalizedStringResource = "Switch Channel"
    static var description = IntentDescription(
        "Set channel A or B to a specific memory channel."
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Channel")
    var channel: ChannelEntity

    @Parameter(title: "Slot", default: .a)
    var slot: VFOSlot

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let manager = try RadioIntentBridge.shared.requireConnected()
        guard let index = Int(channel.id), (0..<min(30, manager.memoryChannelCount)).contains(index),
              let current = manager.radioController?.channel(channelID: index),
              current.rxFreq > 0, current.rxFreq == channel.frequency, current.name == channel.name else {
            throw RadioError.invalidChannelID
        }
        let selected = slot
        try await manager.writeIntentSetting {
            if selected == .a { $0.channelA = index } else { $0.channelB = index }
        }
        let slotLabel = slot == .a ? "A" : "B"
        let chName = channel.name.isEmpty ? "channel \(channel.id)" : channel.name
        return .result(dialog: "Channel \(slotLabel) set to \(chName).")
    }
}

// MARK: - Enter VFO Mode

struct EnterVFOModeIntent: AppIntent {
    static var title: LocalizedStringResource = "Enter VFO Mode"
    static var description = IntentDescription(
        "Put channel A or B into free-tune VFO mode. VFO A uses channel ID 252, VFO B uses 251."
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Slot", default: .a)
    var slot: VFOSlot

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let manager = try RadioIntentBridge.shared.requireConnected()
        let selected = slot
        try await manager.writeIntentSetting {
            if selected == .a { $0.channelA = 252 } else { $0.channelB = 251 }
        }
        let label = slot == .a ? "A" : "B"
        return .result(dialog: "Channel \(label) is now in VFO mode.")
    }
}

// MARK: - Set Squelch

struct SetSquelchIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Squelch"
    static var description = IntentDescription(
        "Set the radio squelch level from 0 (open) to 9 (tightest)."
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Level", default: 2)
    var level: Int

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let manager = try RadioIntentBridge.shared.requireConnected()
        let clamped = min(9, max(0, level))
        try await manager.writeIntentSetting { $0.squelchLevel = clamped }
        return .result(dialog: "Squelch set to \(clamped).")
    }
}

// MARK: - Toggle Scan

struct ToggleScanIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle Scan"
    static var description = IntentDescription(
        "Enable or disable channel scanning on the radio."
    )
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let manager = try RadioIntentBridge.shared.requireConnected()
        let isScanning = try await manager.setScanningAndVerify(nil)
        return .result(dialog: isScanning ? "Scan enabled." : "Scan disabled.")
    }
}

// MARK: - Set Dual Watch

struct SetDualWatchIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Dual Watch"
    static var description = IntentDescription(
        "Enable or disable dual-watch so the radio monitors both channel A and B simultaneously."
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Enabled")
    var enabled: Bool

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let manager = try RadioIntentBridge.shared.requireConnected()
        let mode = (enabled ? ChannelType.a : .off).toProtocolValue()
        try await manager.writeIntentSetting { $0.doubleChannel = mode }
        return .result(dialog: enabled ? "Dual watch enabled." : "Dual watch disabled.")
    }
}

// MARK: - Set Power Saving Mode

struct SetPowerSavingIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Power Saving Mode"
    static var description = IntentDescription(
        "Enable or disable the radio's power saving mode to extend battery life."
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Enabled")
    var enabled: Bool

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let manager = try RadioIntentBridge.shared.requireConnected()
        let saving = enabled
        try await manager.writeIntentSetting { $0.powerSavingMode = saving }
        return .result(dialog: enabled ? "Power saving mode enabled." : "Power saving mode disabled.")
    }
}

// MARK: - Set Volume

struct SetVolumeIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Volume"
    static var description = IntentDescription(
        "Set the radio speaker volume from 0 (mute) to 100 (maximum)."
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Volume", default: 50)
    var volume: Int

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let manager = try RadioIntentBridge.shared.requireConnected()
        let clamped = min(100, max(0, volume))
        guard let radio = manager.radioController else { throw BLEError.notConnected }
        let confirmed = try await radio.setVolume(clamped)
        return .result(dialog: "Volume set to \(confirmed) percent.")
    }
}

// MARK: - App Shortcuts (Siri phrases)

struct FieldHTShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SwitchZoneIntent(),
            phrases: [
                "Switch \(.applicationName) zone",
                "Change \(.applicationName) zone to \(\.$zone)",
                "Switch \(.applicationName) to zone \(\.$zone)",
            ],
            shortTitle: "Switch Zone",
            systemImageName: "map"
        )
        AppShortcut(
            intent: SwitchChannelIntent(),
            phrases: [
                "Switch \(.applicationName) channel",
                "Tune \(.applicationName) to \(\.$channel)",
                "Set \(.applicationName) to \(\.$channel)",
            ],
            shortTitle: "Switch Channel",
            systemImageName: "antenna.radiowaves.left.and.right"
        )
        AppShortcut(
            intent: EnterVFOModeIntent(),
            phrases: [
                "Enter \(.applicationName) VFO mode",
                "Switch \(.applicationName) to VFO mode",
            ],
            shortTitle: "VFO Mode",
            systemImageName: "waveform"
        )
        AppShortcut(
            intent: SetSquelchIntent(),
            phrases: [
                "Set \(.applicationName) squelch",
            ],
            shortTitle: "Set Squelch",
            systemImageName: "speaker.wave.2"
        )
        AppShortcut(
            intent: ToggleScanIntent(),
            phrases: [
                "Toggle \(.applicationName) scan",
                "Start \(.applicationName) scan",
                "Stop \(.applicationName) scan",
            ],
            shortTitle: "Toggle Scan",
            systemImageName: "arrow.triangle.2.circlepath"
        )
        AppShortcut(
            intent: SetDualWatchIntent(),
            phrases: [
                "Toggle \(.applicationName) dual watch",
                "Enable \(.applicationName) dual watch",
            ],
            shortTitle: "Dual Watch",
            systemImageName: "dot.radiowaves.left.and.right"
        )
        AppShortcut(
            intent: SetPowerSavingIntent(),
            phrases: [
                "Toggle \(.applicationName) power saving",
                "Enable \(.applicationName) power saving",
            ],
            shortTitle: "Power Saving",
            systemImageName: "battery.50"
        )
        AppShortcut(
            intent: SetVolumeIntent(),
            phrases: [
                "Set \(.applicationName) volume",
            ],
            shortTitle: "Set Volume",
            systemImageName: "speaker.3"
        )
    }
}
