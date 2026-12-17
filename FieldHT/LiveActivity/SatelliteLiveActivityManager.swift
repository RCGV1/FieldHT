import Foundation

#if os(iOS) && !targetEnvironment(macCatalyst) && canImport(ActivityKit)
@preconcurrency import ActivityKit
#endif

@MainActor
final class SatelliteLiveActivityManager {
    static let shared = SatelliteLiveActivityManager()
    private static let staleInterval: TimeInterval = 30

    #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(ActivityKit)
    private var activity: Activity<SatelliteTrackingAttributes>?
    private var lastUpdateAt: Date?
    #endif

    private init() {}

    var isSupported: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(ActivityKit)
        if #available(iOS 16.1, *) {
            return ActivityAuthorizationInfo().areActivitiesEnabled
        }
        return false
        #else
        return false
        #endif
    }

    @discardableResult
    func start(satId: Int, initialState: SatelliteActivityState) -> Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(ActivityKit)
        guard #available(iOS 16.1, *) else { return false }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return false }

        end()

        let attrs = SatelliteTrackingAttributes(satId: satId)
        do {
            let state = SatelliteTrackingAttributes.ContentState(from: initialState)
            if #available(iOS 16.2, *) {
                activity = try Activity.request(
                    attributes: attrs,
                    content: .init(state: state, staleDate: Date().addingTimeInterval(Self.staleInterval)),
                    pushType: nil
                )
            } else {
                activity = try Activity.request(attributes: attrs, contentState: state, pushType: nil)
            }
            lastUpdateAt = Date()
            return activity != nil
        } catch {
            // Best-effort.
            #if DEBUG
            print("SatelliteLiveActivityManager.start failed: \(error)")
            #endif
            return false
        }
        #else
        _ = satId
        _ = initialState
        return false
        #endif
    }

    func update(state: SatelliteActivityState, minIntervalSeconds: Double = 2.0) {
        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(ActivityKit)
        guard #available(iOS 16.1, *) else { return }
        guard let activity = resolveCurrentActivity() else { return }
        let contentState = SatelliteTrackingAttributes.ContentState(from: state)

        if let lastUpdateAt, Date().timeIntervalSince(lastUpdateAt) < minIntervalSeconds {
            return
        }

        lastUpdateAt = Date()
        Task {
            await activity.update(.init(state: contentState, staleDate: Date().addingTimeInterval(Self.staleInterval)))
        }
        #else
        _ = state
        _ = minIntervalSeconds
        #endif
    }

    /// Snapshot before yielding. A new pass can start on this same main-actor turn.
    @discardableResult
    func end() -> Task<Void, Never>? {
        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(ActivityKit)
        var old = Activity<SatelliteTrackingAttributes>.activities
        if let activity, !old.contains(where: { $0.id == activity.id }) { old.append(activity) }
        activity = nil
        lastUpdateAt = nil
        guard !old.isEmpty else { return nil }
        return Task {
            for previous in old {
                await previous.end(nil, dismissalPolicy: .immediate)
            }
        }
        #else
        return nil
        #endif
    }

    #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(ActivityKit)
    @available(iOS 16.1, *)
    private func resolveCurrentActivity() -> Activity<SatelliteTrackingAttributes>? {
        if let activity { return activity }
        if let existing = Activity<SatelliteTrackingAttributes>.activities.first {
            activity = existing
            return existing
        }
        return nil
    }
    #endif
}
