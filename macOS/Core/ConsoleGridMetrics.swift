import Foundation
import CoreGraphics

/// A stable one/two-column layout. Control identity does not change when the window is resized.
public struct ConsoleGridMetrics {
    public let width: CGFloat
    public let spacing: CGFloat
    public let columns: Int
    public var columnWidth: CGFloat { max(0, (width - CGFloat(columns - 1) * spacing) / CGFloat(columns)) }

    public init(width: CGFloat, minimumColumnWidth: CGFloat = 320, spacing: CGFloat = 16) {
        self.width = width.isFinite ? max(0, width) : 720
        self.spacing = max(0, spacing)
        self.columns = self.width >= minimumColumnWidth * 2 + self.spacing ? 2 : 1
    }

    public func frames(heights: [CGFloat]) -> [CGRect] {
        var result = [CGRect]()
        var y: CGFloat = 0
        for start in stride(from: 0, to: heights.count, by: columns) {
            let end = min(start + columns, heights.count)
            let rowHeight = heights[start..<end].map { $0.isFinite ? max(0, $0) : 0 }.max() ?? 0
            for index in start..<end {
                result.append(CGRect(x: CGFloat(index - start) * (columnWidth + spacing), y: y,
                                     width: columnWidth, height: rowHeight))
            }
            y += rowHeight + spacing
        }
        return result
    }
}
