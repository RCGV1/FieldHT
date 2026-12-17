//
//  GlobalStatusToolbar.swift
//  FieldHT
//
//  Global status toolbar showing battery and TX/RX status
//

import SwiftUI

struct GlobalStatusToolbar: View {
    @EnvironmentObject var radioManager: RadioManager
    
    var statusText: String {
        if radioManager.isTransmitting {
            return "TX"
        } else if radioManager.isReceiving {
            return "RX"
        } else {
            return "Standby"
        }
    }
    
    var statusColor: Color {
        if radioManager.isTransmitting {
            return .red
        } else if radioManager.isReceiving {
            return .green
        } else {
            return .secondary
        }
    }
    
    var body: some View {
        ViewThatFits(in: .horizontal) {
            readings(showVoltage: true)
            readings(showVoltage: false)
            readings(showVoltage: false, compact: true)
        }
        .padding(.horizontal, 6)
        .font(.caption)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private func readings(showVoltage: Bool, compact: Bool = false) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Circle().fill(statusColor).frame(width: 7, height: 7)
                if !compact || statusText != "Standby" {
                    Text(statusText).fontWeight(.semibold)
                } else {
                    Text("Idle").fontWeight(.semibold)
                }
            }
            Divider().frame(height: 12)
            if let level = radioManager.batteryLevel {
                HStack(spacing: 4) {
                    Image(systemName: batteryIcon(level))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(batteryColor(level), Color.primary)
                        .accessibilityHidden(true)
                    Text("\(level)%")
                        .monospacedDigit()
                        .accessibilityLabel("Radio battery \(level) percent")
                }
            } else if !hasValidVoltage {
                Text("—").accessibilityLabel("Radio battery unavailable")
            }
            if hasValidVoltage && (showVoltage || radioManager.batteryLevel == nil) {
                Text(String(format: "%.1f V", radioManager.batteryVoltage))
                    .monospacedDigit()
                    .foregroundStyle(.primary.opacity(0.78))
            }
            if radioManager.hmBatteryLevel > 0, radioManager.isSpeakerMicConnected {
                Image(systemName: "mic.fill")
                    .foregroundStyle(batteryColor(radioManager.hmBatteryLevel))
                    .accessibilityLabel("Speaker mic connected")
            }
            if radioManager.isBluetoothAudioConnected {
                Image(systemName: "phone.connection.fill")
                    .foregroundStyle(.blue)
                    .accessibilityLabel("Bluetooth audio connected")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var hasValidVoltage: Bool {
        radioManager.batteryVoltage > 0
    }

    private func batteryIcon(_ level: Int) -> String {
        if level > 75 { return "battery.100" }
        if level > 50 { return "battery.75" }
        if level > 25 { return "battery.50" }
        if level > 10 { return "battery.25" }
        return "battery.0"
    }

    private func batteryColor(_ level: Int) -> Color {
        if level > 25 { return .green }
        if level > 10 { return .orange }
        return .red
    }
}
