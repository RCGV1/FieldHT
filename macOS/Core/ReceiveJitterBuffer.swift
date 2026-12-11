import Foundation

public struct ReceiveJitterBuffer {
    private var pending = [[Int16]]()
    public private(set) var sampleCount = 0
    public private(set) var discardedSamples = 0
    public private(set) var primed = false
    private let prerollSamples: Int
    private let maximumSamples: Int

    public init(prerollSamples: Int = 1920, maximumSamples: Int = 8000) {
        self.prerollSamples = max(1, prerollSamples)
        self.maximumSamples = max(self.prerollSamples, maximumSamples)
    }
    public mutating func append(_ samples: [Int16]) {
        guard !samples.isEmpty else { return }
        pending.append(samples); sampleCount += samples.count
        while sampleCount > maximumSamples, pending.count > 1 {
            let dropped = pending.removeFirst().count
            sampleCount -= dropped; discardedSamples += dropped
        }
        if sampleCount > maximumSamples, let last = pending.first {
            discardedSamples += last.count - maximumSamples
            pending = [Array(last.suffix(maximumSamples))]; sampleCount = maximumSamples
        }
    }
    public mutating func drain(force: Bool = false) -> [[Int16]] {
        guard !pending.isEmpty, primed || force || sampleCount >= prerollSamples else { return [] }
        let output = pending
        pending.removeAll(keepingCapacity: true); sampleCount = 0; primed = true
        return output
    }
    @discardableResult public mutating func reprime() -> Bool {
        let wasPrimed = primed; primed = false; return wasPrimed
    }
    public mutating func reset() { pending.removeAll(); sampleCount = 0; primed = false; discardedSamples = 0 }
}
