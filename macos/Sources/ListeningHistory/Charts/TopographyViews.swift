import AppKit

// MARK: - Listening Topography plot

func topographyCellCenter(month: Int, hour: Int, in plot: CGRect) -> CGPoint {
    CGPoint(x: plot.minX + (CGFloat(hour) + 0.5) * plot.width / 24,
            y: plot.minY + (CGFloat(month) + 0.5) * plot.height / 12)
}
