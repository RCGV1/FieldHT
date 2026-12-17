import SwiftUI
#if os(macOS)
import FieldHTProtocol
#endif

public struct CustomRadioLocationEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var enabled: Bool
    @State private var latitude: String
    @State private var longitude: String
    @State private var isSaving = false
    @State private var feedback: String?
    private let save: (RadioCustomLocation?) async throws -> Void

    public init(enabled: Bool, location: RadioCustomLocation?, save: @escaping (RadioCustomLocation?) async throws -> Void) {
        _enabled = State(initialValue: enabled)
        _latitude = State(initialValue: enabled ? location.map { String($0.latitude) } ?? "" : "")
        _longitude = State(initialValue: enabled ? location.map { String($0.longitude) } ?? "" : "")
        self.save = save
    }

    private var location: RadioCustomLocation? {
        let lat = Double(latitude.trimmingCharacters(in: .whitespaces))
        let lon = Double(longitude.trimmingCharacters(in: .whitespaces))
        guard let lat, let lon else { return nil }
        return RadioCustomLocation(latitude: lat, longitude: lon)
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Use Custom Location", isOn: $enabled)
                    if enabled {
                        TextField("Latitude (−90 to 90)", text: $latitude)
                        TextField("Longitude (−180 to 180)", text: $longitude)
                    }
                } footer: {
                    Text("The radio uses these coordinates in place of its live GPS position. This doesn’t enable location sharing.")
                }
                if let feedback { Text(feedback).foregroundStyle(.red) }
            }
            .disabled(isSaving)
            .navigationTitle("Custom Radio Location")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            isSaving = true
                            defer { isSaving = false }
                            do {
                                try await save(enabled ? location : nil)
                                dismiss()
                            } catch { feedback = error.localizedDescription }
                        }
                    }
                    .disabled(isSaving || (enabled && location == nil))
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 290)
        #endif
    }
}
