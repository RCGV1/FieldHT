import AVFoundation

@MainActor
final class MicrophoneAuthorization {
    enum Status { case authorized, notDetermined, denied, restricted }
    static let shared = MicrophoneAuthorization(status: {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .authorized
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .restricted
        }
    }, request: { await AVCaptureDevice.requestAccess(for: .audio) })

    private let status: () -> Status
    private let request: () async -> Bool
    private var pending: Task<Bool, Never>?

    init(status: @escaping () -> Status, request: @escaping () async -> Bool) {
        self.status = status; self.request = request
    }

    func authorize() async -> Bool {
        switch status() {
        case .authorized: return true
        case .denied, .restricted: return false
        case .notDetermined:
            if let pending { return await pending.value }
            let task = Task { await request() }
            pending = task
            let result = await task.value
            pending = nil
            return result
        }
    }
}
