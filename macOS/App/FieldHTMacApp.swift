import SwiftUI
import AppKit

@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    var session: MacRadioSession?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let session else { return .terminateNow }
        session.audio.stopTransmitting()
        Task { @MainActor in
            // Give the release marker time to leave before closing the RFCOMM link.
            for _ in 0..<60 where session.audio.transmitting {
                try? await Task.sleep(for: .milliseconds(100))
            }
            await session.audio.finishRecording()
            session.disconnect()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct FieldHTMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate
    @State private var session = MacRadioSession()
    @State private var page: WorkspacePage? = .radio

    var body: some Scene {
        Window("FieldHT", id: "radio") {
            #if DEBUG
            if ProcessInfo.processInfo.environment["FIELDHT_LOCAL_SIMULATOR"] == "1" {
                LocalSimulatorView()
            } else {
                radioWorkspace
            }
            #else
            radioWorkspace
            #endif
        }
        .defaultSize(width: 1120, height: 760)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings...") { page = .settings }.keyboardShortcut(",")
            }
            CommandMenu("Navigate") {
                Button("Radio") { page = .radio }.keyboardShortcut("1")
                Button("Connect") { page = .connection }.keyboardShortcut("2")
                Button("Settings") { page = .settings }.keyboardShortcut("3")
                Divider()
                Button("Audio") { page = .audio }.keyboardShortcut("4")
                Button("Digital") { page = .digital }.keyboardShortcut("5")
                Button("Channels") { page = .channels }.keyboardShortcut("6")
            }
            CommandMenu("Radio") {
                Button("Refresh Paired Radios") { session.refreshDevices() }.keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Disconnect / Cancel") { session.disconnect() }.keyboardShortcut("d", modifiers: [.command, .shift])
                Divider()
                Button("Stop Transmission") { session.audio.stopTransmitting(); session.transmitArmed = false }
                    .keyboardShortcut(".", modifiers: .command)
            }
        }
    }
    private var radioWorkspace: some View {
        MacWorkspaceView(session: session, page: $page)
            .onAppear { delegate.session = session }
            .onDisappear { session.audio.stopTransmitting(); session.transmitArmed = false }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                session.audio.stopTransmitting()
                session.transmitArmed = false
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { _ in
                session.audio.stopTransmitting(); session.transmitArmed = false
            }
    }

}
