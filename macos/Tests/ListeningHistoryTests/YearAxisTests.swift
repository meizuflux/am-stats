import AppKit
import XCTest
@testable import ListeningHistory

@MainActor
final class YearAxisTests: XCTestCase {
    private func chart(width: CGFloat) -> MetalBarChartView {
        let chart = MetalBarChartView(frame: .zero)
        chart.setFrameSize(NSSize(width: width, height: 214))
        let years = (2017...2026).map {
            bucket(String($0), $0 == 2025 ? 5_100_000_000 : 60_000)
        }
        chart.update(
            series: years, range: .allTime, granularity: .year,
            selectedArtist: nil, dailyAverage: 0, yAxisUpperBound: 86_250
        )
        chart.layoutSubtreeIfNeeded()
        return chart
    }

    func testWideChartCentersEveryYearAndUsesRoundHours() {
        let view = chart(width: 950)
        XCTAssertEqual(view.xTickLabelTexts, (2017...2026).map { String($0) })
        for (index, label) in view.xTickLabels.enumerated() {
            XCTAssertEqual(label.frame.midX, (CGFloat(index) + 0.5) * view.contentSlotWidth, accuracy: 0.5)
        }
        XCTAssertEqual(view.yTickLabels.map(\.stringValue), ["0", "400h", "800h", "1200h"])
        XCTAssertEqual(view.yTickValues(), [0, 24_000, 48_000, 72_000])
    }

    func testNarrowChartKeepsPeakYear() {
        let view = chart(width: 470)
        XCTAssertTrue(view.xTickLabelTexts.contains("2025"))
        XCTAssertLessThan(view.xTickLabels.count, 10)
    }
}
