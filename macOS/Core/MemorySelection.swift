import Foundation

public enum MacChannelSide: String, CaseIterable, Identifiable {
    case a = "A", b = "B"
    public var id: String { rawValue }
    public var vfoID: Int { self == .a ? 252 : 251 }
}

public struct MemorySelection {
    private var selections = [Int: [String: Int]]()
    public init() {}

    public mutating func remember(_ channel: Int, region: Int, side: MacChannelSide) {
        guard (0..<250).contains(channel) else { return }
        selections[region, default: [:]][side.rawValue] = channel
    }

    public func channel(region: Int, side: MacChannelSide) -> Int? { selections[region]?[side.rawValue] }
}
