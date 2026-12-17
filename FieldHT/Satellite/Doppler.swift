import Foundation

enum Doppler {
    static let speedOfLightMetersPerSecond = 299_792_458.0

    struct Correction {
        let rangeRateMetersPerSecond: Double
        let rxCorrectedHz: Double
        let txCorrectedHz: Double
    }

    // Returns Doppler-corrected frequencies based on line-of-sight range rate.
    // Convention: range rate > 0 means satellite is receding (range increasing).
    // Observed receive frequency decreases when receding: f_obs = f * (1 - v/c)
    // For uplink, pre-compensate so satellite receives nominal: f_tx = f * (1 + v/c)
    static func correction(nominalRxHz: Double, nominalTxHz: Double, rangeRateMetersPerSecond: Double) -> Correction {
        let vOverC = rangeRateMetersPerSecond / speedOfLightMetersPerSecond
        let rx = nominalRxHz * (1.0 - vOverC)
        let tx = nominalTxHz * (1.0 + vOverC)
        return Correction(rangeRateMetersPerSecond: rangeRateMetersPerSecond, rxCorrectedHz: rx, txCorrectedHz: tx)
    }

    // With three consecutive samples, the centered difference estimates the
    // rate at the second sample, the one displayed by live tracking.
    static func estimateRangeRateMetersPerSecond(
        positions: [OfflineSatPosition]
    ) -> Double? {
        guard let first = positions.first, positions.count >= 2 else { return nil }
        let last = positions[min(2, positions.count - 1)]
        let elapsed = Double(last.timestamp - first.timestamp)
        guard elapsed > 0, first.slantRangeKm.isFinite, last.slantRangeKm.isFinite else { return nil }
        return (last.slantRangeKm - first.slantRangeKm) * 1_000 / elapsed
    }
}
