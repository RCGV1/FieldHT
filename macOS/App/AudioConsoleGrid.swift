import SwiftUI
import FieldHTMacCore

struct AudioConsoleGrid: Layout {
    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        let metrics = ConsoleGridMetrics(width: width)
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: metrics.columnWidth, height: nil)).height }
        return metrics.frames(heights: heights)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = ConsoleGridMetrics(width: proposal.width ?? 720).width
        return CGSize(width: width, height: frames(width: width, subviews: subviews).last?.maxY ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}
