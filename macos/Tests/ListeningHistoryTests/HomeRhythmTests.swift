import AppKit
import XCTest
@testable import ListeningHistory

final class HomeRhythmTests: XCTestCase {
    private func fixture() throws -> (URL, DashboardStore, TopographyArchive) {
        let dir = try InsightTestSupport.makeDirectory()
        var rows: [DashboardRow] = []
        for year in 2017...2026 {
            for i in 0..<24 {
                let ms: Int64 = Int64(24 - i) * (year == 2025 ? 12_000_000 : 120_000)
                let day = String(format: "%02d", i + 1)
                rows.append(DashboardRow(date: "\(year)-01-\(day)", artist: "Artist \(i + 1)", genre: "Electronic", milliseconds: ms))
            }
        }
        let path = dir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        try DuckDBTestFixture.writeDashboardDatabase(to: path, endDate: "2026-10-30", rows: rows)
        let hours = (0..<24).map { Int64($0 * 60000) }
        var months = Array(repeating: [Int64](repeating: 0, count: 24), count: 12)
        months[0] = hours
        months[1] = hours
        let archive = TopographyArchive(schemaVersion: 1, throughDate: "2026-10-30", totalRowsRead: 240,
            validRows: 240, totalMs: 1_000_000, timezoneNote: "", byHour: hours.map { $0 * 3 },
            byWeekday: Array(repeating: 0,count:7), byWeekdayHour: Array(months.prefix(7)), byMonthHour: months,
            byYear: ["2025": .init(monthHour: months, totalMs: 1_000_000)],
            streaks: .init(activeDays: 240, currentStreak: 0, longestStreak: 24, longestStreakStart: nil, longestStreakEnd: nil),
            environment: [], peaks: .init(peakHour: 23, peakWeekday: 0, peakMonth: 1, peakMonthHour: .init(month: 1,hour: 23,ms: 1)))
        return (dir, DashboardStore.load(path: path.path), archive)
    }

    func testCalendarScopesAndNoInventedHours() throws {
        let (dir, store, archive) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.setRange(.allTime)
        func rhythm() -> ListeningRhythm {
            ListeningRhythm(snapshot: store.snapshot, period: store.period, archive: archive)
        }
        XCTAssertEqual(rhythm().hours, archive.byHour)
        store.selectPeriod(try XCTUnwrap(ListeningPeriod.year(2025, in: store)))
        XCTAssertEqual(rhythm().hours[1], 120000)
        XCTAssertEqual(rhythm().weekdays.reduce(0,+), store.snapshot.totalMilliseconds)
        XCTAssertEqual(rhythm().weekdays[2], (24+17+10+3)*12_000_000)
        store.selectPeriod(try XCTUnwrap(ListeningPeriod.month(year: 2025, month: 1, in: store)))
        XCTAssertEqual(rhythm().hours[1], 60000)
        _ = store.toggleArtist(index: 0)
        XCTAssertTrue(rhythm().hours.isEmpty)
        _ = store.clearArtistFilter()
        store.setRange(.days30)
        XCTAssertTrue(rhythm().hours.isEmpty)
    }

    @MainActor
    func testArtistsPreviewIgnoresHomeFilterAndSearchReachesPastFirstPage() throws {
        let (dir, store, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = store.toggleArtist(index: 0)
        let entries = MusicArtistBrowseEntry.preview(from: store)
        XCTAssertEqual(entries.count, 24)
        let view = ArtistsBrowseView()
        view.store.setItems(entries)
        XCTAssertEqual(view.store.displayLimit, 12)
        XCTAssertEqual(view.store.visible.first?.name, "Artist 1")
        view.store.showMore()
        XCTAssertEqual(view.store.displayLimit, 24)
        let index = MusicDetailIndex(store: store)
        view.configure(index: index)
        XCTAssertEqual(view.store.displayLimit, 24)
        XCTAssertEqual(view.store.visible.first?.creditedMilliseconds, entries.first { $0.name == "Artist 1" }?.creditedMilliseconds)
        view.store.setQuery("Artist 24")
        XCTAssertEqual(view.store.visible.map(\.name), ["Artist 24"])
    }

    @MainActor
    private func hostCharts(_ charts: HomeChartsPairView, width: CGFloat) -> NSWindow {
        _ = NSApplication.shared
        let size = NSSize(width: width, height: 500)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let container = FlippedView(frame: NSRect(origin: .zero, size: size))
        charts.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(charts)
        NSLayoutConstraint.activate([
            charts.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            charts.topAnchor.constraint(equalTo: container.topAnchor),
            charts.widthAnchor.constraint(equalToConstant: width)
        ])
        window.contentView = container
        window.orderFrontRegardless()
        container.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return window
    }

    @MainActor
    func testChartsPairBreakpointLayoutReadingOrderAndTooltipBounds() throws {
        let (dir, store, archive) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.setRange(.allTime)

        let cases: [(name: String, width: CGFloat)] = [
            ("minimum supported", 684),
            ("minimum collapsed", 796),
            ("typical laptop", 1224),
            ("wide", 1704)
        ]
        for item in cases {
            let stacked = HomeChartsLayout.isStacked(width: item.width)
            XCTAssertEqual(stacked, item.width < HomeChartsLayout.stackBreakpoint, item.name)
            if item.name == "minimum supported" || item.name == "minimum collapsed" {
                XCTAssertTrue(stacked, item.name)
            } else {
                XCTAssertFalse(stacked, item.name)
            }

            let charts = HomeChartsPairView(frame: .zero)
            charts.topographyArchive = archive
            let window = hostCharts(charts, width: item.width)
            defer { window.close() }

            charts.update(snapshot: store.snapshot, period: nil, selectedDayISO: nil, database: nil, loading: false)
            charts.layoutSubtreeIfNeeded()
            window.contentView?.layoutSubtreeIfNeeded()
            charts.layoutSubtreeIfNeeded()

            let bounds = charts.bounds
            XCTAssertEqual(bounds.width, item.width, accuracy: 0.5, item.name)
            XCTAssertEqual(bounds.height, stacked ? HomeChartsPairView.stackedHeight : HomeChartsPairView.chartHeight, accuracy: 0.5, item.name)
            let activity = charts.activityChart.frame
            let heat = charts.heatmap.frame
            for (label, frame) in [("activity", activity), ("heatmap", heat)] {
                XCTAssertGreaterThanOrEqual(frame.minX, -0.5, "\(item.name) \(label) minX")
                XCTAssertGreaterThanOrEqual(frame.minY, -0.5, "\(item.name) \(label) minY")
                XCTAssertLessThanOrEqual(frame.maxX, bounds.width + 0.5, "\(item.name) \(label) maxX")
                XCTAssertLessThanOrEqual(frame.maxY, bounds.height + 0.5, "\(item.name) \(label) maxY")
                XCTAssertGreaterThan(frame.width, 0, "\(item.name) \(label) width")
                XCTAssertGreaterThan(frame.height, 0, "\(item.name) \(label) height")
            }

            if stacked {
                XCTAssertEqual(activity.minX, 0, accuracy: 0.5, item.name)
                XCTAssertEqual(heat.minX, 0, accuracy: 0.5, item.name)
                XCTAssertEqual(activity.width, bounds.width, accuracy: 0.5, item.name)
                XCTAssertEqual(heat.width, bounds.width, accuracy: 0.5, item.name)
                func verticalRange(_ frame: NSRect) -> (top: CGFloat, bottom: CGFloat) {
                    charts.isFlipped
                        ? (frame.minY, frame.maxY)
                        : (bounds.maxY - frame.maxY, bounds.maxY - frame.minY)
                }
                let activityRange = verticalRange(activity)
                let heatRange = verticalRange(heat)
                XCTAssertGreaterThanOrEqual(heatRange.top - activityRange.bottom, HomeChartsPairView.stackedGap - 0.5, item.name)
                XCTAssertEqual(activity.height, HomeChartsPairView.stackedChartHeight, accuracy: 0.5, item.name)
                XCTAssertEqual(heat.height, HomeChartsPairView.stackedChartHeight, accuracy: 0.5, item.name)
            } else {
                XCTAssertEqual(activity.minY, heat.minY, accuracy: 0.5, item.name)
                XCTAssertEqual(heat.minX - activity.maxX, HomeChartsLayout.gutter, accuracy: 0.5, item.name)
                XCTAssertEqual(activity.minX, 0, accuracy: 0.5, item.name)
                XCTAssertEqual(heat.maxX, bounds.width, accuracy: 0.5, item.name)
                let fraction = activity.width / bounds.width
                XCTAssertGreaterThanOrEqual(fraction, 0.64, item.name)
                XCTAssertLessThanOrEqual(fraction, 0.67, item.name)
                XCTAssertEqual(activity.width / (activity.width + heat.width), HomeChartsLayout.activityWidthRatio, accuracy: 0.001, item.name)
                XCTAssertGreaterThanOrEqual(heat.width, HomeChartsLayout.minimumSideBySideHeatmapWidth, item.name)
            }

            XCTAssertLessThan(
                try XCTUnwrap(charts.subviews.firstIndex(of: charts.activityChart)),
                try XCTUnwrap(charts.subviews.firstIndex(of: charts.heatmap)),
                item.name
            )
            XCTAssertEqual(charts.accessibilityLabel(), "Listening activity and rhythm charts", item.name)
            XCTAssertEqual(charts.activityChart.nextKeyView, charts.heatmap, item.name)
            XCTAssertFalse((charts.activityChart.accessibilityLabel() ?? "").isEmpty, item.name)
            XCTAssertFalse((charts.heatmap.accessibilityLabel() ?? "").isEmpty, item.name)

            XCTAssertTrue(window.makeFirstResponder(charts.activityChart), item.name)
            charts.activityChart.keyDown(with: keyEvent(124))
            charts.activityChart.layoutSubtreeIfNeeded()
            let activityTooltip = charts.activityChart.tooltipViewForTesting
            XCTAssertFalse(activityTooltip.isHidden, item.name)
            let activityBounds = charts.activityChart.bounds
            let activityTip = activityTooltip.frame
            XCTAssertGreaterThanOrEqual(activityTip.minX, activityBounds.minX - 0.5, item.name)
            XCTAssertGreaterThanOrEqual(activityTip.minY, activityBounds.minY - 0.5, item.name)
            XCTAssertLessThanOrEqual(activityTip.maxX, activityBounds.maxX + 0.5, item.name)
            XCTAssertLessThanOrEqual(activityTip.maxY, activityBounds.maxY + 0.5, item.name)

            XCTAssertTrue(window.makeFirstResponder(charts.heatmap), item.name)
            charts.heatmap.keyDown(with: keyEvent(124))
            charts.heatmap.layoutSubtreeIfNeeded()
            let heatTooltip = charts.heatmap.tooltipViewForTesting
            XCTAssertFalse(heatTooltip.isHidden, item.name)
            let heatBounds = charts.heatmap.bounds
            let heatTip = heatTooltip.frame
            XCTAssertGreaterThanOrEqual(heatTip.minX, heatBounds.minX - 0.5, item.name)
            XCTAssertGreaterThanOrEqual(heatTip.minY, heatBounds.minY - 0.5, item.name)
            XCTAssertLessThanOrEqual(heatTip.maxX, heatBounds.maxX + 0.5, item.name)
            XCTAssertLessThanOrEqual(heatTip.maxY, heatBounds.maxY + 0.5, item.name)

            charts.activityChart.clearHover()
            charts.heatmap.clearHover()
        }
    }
}
