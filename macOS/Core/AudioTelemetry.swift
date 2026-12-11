import Foundation

public struct AudioLevel: Equatable, Sendable {
    public let rms: Double
    public let peak: Double
    public let clippedSamples: Int
    public init(rms: Double = 0, peak: Double = 0, clippedSamples: Int = 0) {
        self.rms = rms.isFinite ? min(1, max(0, rms)) : 0
        self.peak = peak.isFinite ? min(1, max(0, peak)) : 0
        self.clippedSamples = max(0, clippedSamples)
    }
    public init(samples: [Int16]) {
        guard !samples.isEmpty else { self.init(); return }
        var power = 0.0, peak = 0.0
        var clipped = 0
        for sample in samples {
            let magnitude = abs(Double(sample)) / 32768
            power += magnitude * magnitude
            peak = max(peak, magnitude)
            if abs(Int(sample)) >= 32760 { clipped += 1 }
        }
        self.init(rms: sqrt(power / Double(samples.count)), peak: peak, clippedSamples: clipped)
    }
    public static func decibels(_ amplitude: Double) -> Double { amplitude > 0 ? max(-60, 20 * log10(amplitude)) : -60 }
    public var rmsDB: Double { Self.decibels(rms) }
    public var peakDB: Double { Self.decibels(peak) }
}

public struct MeterSnapshot: Sendable {
    public private(set) var level = AudioLevel()
    public private(set) var timestamp: TimeInterval?
    public private(set) var heldPeak: Double = 0
    public private(set) var peakTimestamp: TimeInterval = 0
    public private(set) var clipTimestamp: TimeInterval?
    public private(set) var history = [Double]()
    public init() {}

    public mutating func update(_ level: AudioLevel, at now: TimeInterval) {
        let previousPeak = displayPeak(at: now)
        if level.peak >= previousPeak { heldPeak = level.peak; peakTimestamp = now }
        self.level = level; timestamp = now
        if level.clippedSamples > 0 { clipTimestamp = now }
        history.append(level.rms)
        if history.count > 100 { history.removeFirst(history.count - 100) }
    }
    public func displayRMS(at now: TimeInterval) -> Double {
        guard let timestamp else { return 0 }
        return level.rms * pow(10, -max(0, now - timestamp - 0.15) * 2)
    }
    public func displayPeak(at now: TimeInterval) -> Double {
        heldPeak * pow(10, -max(0, now - peakTimestamp - 0.75))
    }
    public func isClipping(at now: TimeInterval) -> Bool { clipTimestamp.map { now - $0 < 1.5 } ?? false }
}

public struct ReceiveAudioStatistics: Sendable {
    public var frames = 0
    public var samples = 0
    public var decodeErrors = 0
    public var discardedSamples = 0
    public var bufferedSamples = 0
    public var rebufferEvents = 0
    public var lastAudioAt: TimeInterval?
    public init() {}
    public var bufferedMilliseconds: Int { bufferedSamples * 1000 / 32_000 }
}
