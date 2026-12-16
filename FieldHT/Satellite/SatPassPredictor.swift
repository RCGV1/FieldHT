import Foundation
import CoreLocation

#if canImport(SatelliteKit)
import SatelliteKit
#endif

struct SatPass: Equatable, Sendable {
    let startUTC: Int
    let maxEl: Double
    let maxUTC: Int
    let endUTC: Int
}

enum SatPassError: Error, LocalizedError {
    case sgp4Unavailable
    case noPassFound
    case invalidObserver

    var errorDescription: String? {
        switch self {
        case .sgp4Unavailable:
            return "Pass predictions unavailable (SatelliteKit not linked)"
        case .noPassFound:
            return "No visible pass found in the given time window"
        case .invalidObserver:
            return "Invalid observer location"
        }
    }
}

enum SatPassPredictor {
    private nonisolated static let timeStepSeconds: Int = 10

    @concurrent nonisolated static func nextPass(
        tle: TLERecord,
        observer: CLLocation,
        days: Int = 3,
        minElevation: Double = 5.0,
        start: Date = .now
    ) async throws -> SatPass? {
#if canImport(SatelliteKit)
        guard CLLocationCoordinate2DIsValid(observer.coordinate), observer.altitude.isFinite else {
            throw SatPassError.invalidObserver
        }

        let obs = LatLonAlt(
            observer.coordinate.latitude,
            observer.coordinate.longitude,
            observer.altitude / 1000.0
        )

        let elements = try Elements(tle.name, tle.line1, tle.line2)
        let sat = Satellite(withTLE: elements)

        guard days > 0 else { return nil }
        let end = start.addingTimeInterval(Double(days) * 86_400)
        let epoch = Date(ds1950: sat.t₀Days1950)
        var activePass: (start: Int, maximum: Double, peak: Int)?
        var time = start

        while time <= end {
            try Task.checkCancellation()
            let minutes = time.timeIntervalSince(epoch) / 60
            let elevation = try sat.topPosition(minsAfterEpoch: minutes, observer: obs).elev
            let unix = Int(time.timeIntervalSince1970)
            if elevation >= minElevation {
                if elevation > (activePass?.maximum ?? -.infinity) {
                    activePass = (start: activePass?.start ?? unix, maximum: elevation, peak: unix)
                }
            } else if let active = activePass {
                return SatPass(startUTC: active.start, maxEl: active.maximum, maxUTC: active.peak, endUTC: unix)
            }
            time.addTimeInterval(Double(timeStepSeconds))
        }
        return nil
#else
        throw SatPassError.sgp4Unavailable
#endif
    }

}
