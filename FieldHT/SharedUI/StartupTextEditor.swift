import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif
#if SWIFT_PACKAGE
import FieldHTProtocol
#endif

public struct StartupTextEditor: View {
    private let read: @MainActor () async throws -> StartupText
    private let save: @MainActor (String, UInt32?, StartupText) async throws -> StartupText
    #if os(macOS)
    @Environment(\.dismiss) private var dismiss
    #endif
    @State private var original: StartupText?
    @State private var draft = ""
    @State private var busy = false
    @State private var feedback: String?
    @State private var useDefaultColor = true
    @State private var customRGB: UInt32 = 0xFFFFFF
    @State private var selectedBlack = false

    public init(read: @MainActor @escaping () async throws -> StartupText,
                saveWithColor: @MainActor @escaping (String, UInt32?, StartupText) async throws -> StartupText) {
        self.read = read
        self.save = saveWithColor
    }

    public var body: some View {
        #if os(macOS)
        macEditor
            .interactiveDismissDisabled(busy)
            .task { await load() }
        #else
        Form {
            if let original {
                Section {
                    LabeledContent("On the Radio", value: displayText(original))
                }
                Section {
                    messageEditor
                } header: {
                    Text("Startup Message")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        byteCount
                        guidance
                    }
                }
                Section("Startup Color") { colorControls }
            }
            Section {
                status
                reloadButton
            }
        }
        .disabled(busy)
        .navigationTitle("Startup Text")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { saveButton }
        }
        .task { await load() }
        #endif
    }

    private var colorControls: some View {
        Group {
            Toggle("Use Default Color", isOn: $useDefaultColor)
                .disabled(draft.isEmpty)
                .onChange(of: useDefaultColor) { _, _ in selectedBlack = false }
            if !useDefaultColor {
                ColorPicker("Text Color", selection: Binding(
                    get: { color(for: customRGB) },
                    set: selectColor
                ), supportsOpacity: false)
                .disabled(draft.isEmpty)
            }
            if selectedBlack, !draft.isEmpty {
                Text("Choose a color other than pure black, which the radio reserves for its default.")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Approximate Preview")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                preview
            }
        }
    }

    private var preview: some View {
        let message = draft.isEmpty ? "Radio name" : draft
        let rows = message.components(separatedBy: "\n").prefix(StartupText.maxLines)
        // Center each row independently, including trailing spaces that multiline Text drops.
        return VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { index in
                Text(verbatim: rows[index].isEmpty ? " " : rows[index])
                    .lineLimit(1)
            }
        }
        .font(.system(.body, design: .monospaced, weight: .semibold))
        .foregroundStyle(useDefaultColor || draft.isEmpty ? Color.white : color(for: customRGB))
        .frame(maxWidth: .infinity, minHeight: 56)
        .padding(.horizontal, 8)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Startup preview")
        .accessibilityValue(message)
    }

    private func color(for rgb: UInt32) -> Color {
        Color(.sRGB, red: Double((rgb >> 16) & 0xFF) / 255,
              green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }

    private func selectColor(_ color: Color) {
        #if os(macOS)
        guard let resolved = NSColor(color).usingColorSpace(.sRGB) else { return }
        let components = [resolved.redComponent, resolved.greenComponent, resolved.blueComponent]
        #else
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let components = UIColor(color).cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components,
              components.count >= 3 else { return }
        #endif
        func byte(_ component: CGFloat) -> UInt32 {
            UInt32((min(max(component, 0), 1) * 255).rounded())
        }
        let rgb = byte(components[0]) << 16 | byte(components[1]) << 8 | byte(components[2])
        selectedBlack = rgb == 0
        if !selectedBlack { customRGB = rgb }
    }

    private func editedColor(replacing original: StartupText) -> UInt32? {
        guard !draft.isEmpty else { return nil }
        let word = useDefaultColor
            ? StartupTextColor.defaultWord(preserving: original.color)
            : StartupTextColor.encode(rgb: customRGB, preserving: original.color)
        return word == original.color ? nil : word
    }

    private var canSave: Bool {
        guard !busy, let original else { return false }
        guard !selectedBlack || draft.isEmpty else { return false }
        return editedColor(replacing: original) != nil || !original.text.utf8.elementsEqual(draft.utf8)
    }

    private func updateDraft(from record: StartupText) {
        original = record
        draft = record.text
        let rgb = StartupTextColor.rgb(record.color)
        useDefaultColor = rgb == nil
        customRGB = rgb ?? 0xFFFFFF
        selectedBlack = false
    }

    #if os(macOS)
    private var macEditor: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Startup Text")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)

            if let original {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("On the Radio", value: displayText(original))
                        .lineLimit(2)
                    messageEditor
                        .padding(4)
                        .overlay {
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(.quaternary)
                                .allowsHitTesting(false)
                        }
                        .disabled(busy)
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        guidance
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        byteCount
                            .fixedSize()
                    }
                    .font(.callout)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Startup Color").font(.headline)
                    colorControls
                }
                .disabled(busy)
            }
            status

            Divider()
            HStack {
                reloadButton
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(busy)
                saveButton
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
    #endif

    private var messageEditor: some View {
        TextEditor(text: Binding(
            get: { draft },
            set: { draft = StartupText.normalizedLineEndings($0) }
        ))
            .font(.system(.body, design: .monospaced))
            .autocorrectionDisabled()
            .frame(height: StartupText.lineCount(in: draft) > 4 ? 150 : 96)
            .accessibilityLabel("Startup message")
    }

    private var guidance: some View {
        Text("Press Return for a new line. Leave blank to show the radio name at startup.")
            .foregroundStyle(.secondary)
    }

    private var byteCount: some View {
        let lines = StartupText.lineCount(in: draft)
        let bytes = draft.utf8.count
        return Text("\(lines)/\(StartupText.maxLines) lines · \(bytes)/\(StartupText.maxTextBytes) bytes")
            .monospacedDigit()
            .foregroundStyle(lines > StartupText.maxLines || bytes > StartupText.maxTextBytes ? Color.red : Color.secondary)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var status: some View {
        if busy {
            ProgressView(original == nil ? "Reading from radio…" : "Saving and verifying…")
                .controlSize(.small)
        } else if let feedback {
            Text(feedback)
        }
    }

    private var reloadButton: some View {
        Button("Reload from Radio") { Task { await load() } }
            .disabled(busy)
    }

    private var saveButton: some View {
        Button("Save and Verify") { Task { await persist() } }
            .disabled(!canSave)
    }

    private func displayText(_ record: StartupText) -> String {
        if record.text.isEmpty { return "Radio name at startup" }
        let lines = StartupText.lineCount(in: record.text)
        return lines > 1 ? "\(lines) lines" : record.text
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        feedback = nil
        original = nil
        do {
            let state = try await read()
            updateDraft(from: state)
        } catch { feedback = error.localizedDescription }
    }

    private func persist() async {
        guard canSave, let original else { return }
        busy = true
        defer { busy = false }
        feedback = nil
        do {
            let confirmed = try await save(draft, editedColor(replacing: original), original)
            updateDraft(from: confirmed)
            feedback = "Startup text verified."
        } catch { feedback = error.localizedDescription }
    }
}
