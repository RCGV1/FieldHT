import SwiftUI
#if SWIFT_PACKAGE
import FieldHTProtocol
#endif

public struct StartupTextEditor: View {
    private let read: @MainActor () async throws -> StartupText
    private let save: @MainActor (String, StartupText) async throws -> StartupText
    #if os(macOS)
    @Environment(\.dismiss) private var dismiss
    #endif
    @State private var original: StartupText?
    @State private var draft = ""
    @State private var busy = false
    @State private var feedback: String?

    public init(read: @MainActor @escaping () async throws -> StartupText,
                save: @MainActor @escaping (String, StartupText) async throws -> StartupText) {
        self.read = read
        self.save = save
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
            }
            Section {
                status
                reloadButton
            }
        }
        .disabled(busy)
        .navigationTitle("Startup Text")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { saveButton }
        }
        .task { await load() }
        #endif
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
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
    #endif

    private var messageEditor: some View {
        TextEditor(text: $draft)
            .font(.body)
            .frame(height: 96)
            .accessibilityLabel("Startup message")
    }

    private var guidance: some View {
        Text("Leave blank to use the radio name. Changes appear at the next startup.")
            .foregroundStyle(.secondary)
    }

    private var byteCount: some View {
        Text("\(draft.utf8.count) of \(StartupText.maxTextBytes) bytes")
            .monospacedDigit()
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
            .disabled(busy || original == nil || original?.text.utf8.elementsEqual(draft.utf8) == true)
    }

    private func displayText(_ record: StartupText) -> String {
        record.text.isEmpty ? "Radio name at startup" : record.text
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        feedback = nil
        original = nil
        do {
            let state = try await read()
            original = state
            draft = state.text
        } catch { feedback = error.localizedDescription }
    }

    private func persist() async {
        guard !busy, let original else { return }
        busy = true
        defer { busy = false }
        feedback = nil
        do {
            let confirmed = try await save(draft, original)
            self.original = confirmed
            draft = confirmed.text
            feedback = "Startup text verified."
        } catch { feedback = error.localizedDescription }
    }
}
