import AppKit
import XCTest
@testable import ListeningHistory

/// Optional visual verification for the scrollable overview daily bar chart.
/// Set `CHART_SCROLL_PREVIEW_DIR` to write synthetic dark dashboard PNGs.
final class ChartScrollPreviewTests: XCTestCase {
    private let sizes: [(String, NSSize)] = [
        ("1140", NSSize(width: 1140, height: 854)),
        ("900", NSSize(width: 900, height: 660)),
        ("708", NSSize(width: 708, height: 660))
    ]

    private func makeSyntheticDashboard(at url: URL, days: Int = 420) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let end = calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 12))!
        let artists: [(String, String)] = [
            ("Nova Hale", "Dream Pop"),
            ("The Paper Kites", "Indie Folk"),
            ("June & The Static", "Alt Rock"),
            ("Mira Sol", "Synthwave"),
            ("Cassette Coast", "Lo-fi"),
            ("Wren Ashby", "Chamber Pop"),
            ("Foxglove Radio", "Electronic"),
            ("Tidal Bloom", "Shoegaze"),
            ("Harbor Lights", "Jazz"),
            ("Lumen Field", "Ambient")
        ]
        var rows: [[String: Any]] = []
        var seed: UInt64 = 0x5EED_1234
        func random() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double((seed >> 33) & 0xFFFF_FFFF) / Double(0xFFFF_FFFF)
        }
        for offset in stride(from: days - 1, through: 0, by: -1) {
            let date = calendar.date(byAdding: .day, value: -offset, to: end)!
            let comps = calendar.dateComponents([.year, .month, .day], from: date)
            let iso = String(format: "%04d-%02d-%02d", comps.year!, comps.month!, comps.day!)
            let weekdayWave = 0.7 + 0.3 * sin(Double(offset) * 0.42)
            let count = 2 + Int(random() * 4.0)
            for slot in 0..<count {
                let pick = Int(random() * Double(artists.count)) % artists.count
                let artist = artists[(pick + slot) % artists.count]
                let base = 180_000.0 + random() * 1_450_000.0
                let value = Int64((base * weekdayWave).rounded())
                rows.append([
                    "date": iso,
                    "artist": artist.0,
                    "genre": artist.1,
                    "milliseconds": max(30_000, value)
                ])
            }
        }
        let payload: [String: Any] = [
            "schemaVersion": 1,
            "endDate": String(format: "2026-11-30"),
            "rows": rows
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        try data.write(to: url, options: .atomic)
    }

    @MainActor
    private func prepareWindow(
        controller: DashboardWindowController,
        size: NSSize
    ) throws -> (NSWindow, NSView) {
        let window = try XCTUnwrap(controller.window)
        window.minSize = .zero
        window.contentMinSize = .zero
        window.setContentSize(size)
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
        return (window, content)
    }

    @MainActor
    private func capture(
        _ content: NSView,
        controller: DashboardWindowController,
        to url: URL
    ) throws {
        controller.barChartView.settleTransition()
        controller.barChartView.flashScrollIndicator()
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
        try SnapshotCapture.renderView(content, controller: controller, scale: 2.0, to: url)
    }

    @MainActor
    func testCaptureSyntheticChartScrollPreviews() throws {
        guard let outputPath = ProcessInfo.processInfo.environment["CHART_SCROLL_PREVIEW_DIR"],
              !outputPath.isEmpty else {
            throw XCTSkip("Set CHART_SCROLL_PREVIEW_DIR to capture scrollable chart previews.")
        }
        _ = NSApplication.shared
        let outURL = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chart-scroll-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = dir.appendingPathComponent("dashboard.json")
        try makeSyntheticDashboard(at: fixture)
        let store = DashboardStore.load(path: fixture.path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        controller.prepareForScreenshotCapture()
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        window.appearance = NSAppearance(named: .darkAqua)

        for (tag, size) in sizes {
            let (_, content) = try prepareWindow(controller: controller, size: size)
            let chart = controller.barChartView

            controller.setRange(.days7)
            let (_, content7) = try prepareWindow(controller: controller, size: size)
            XCTAssertFalse(chart.isScrollable)
            try capture(content7, controller: controller, to: outURL.appendingPathComponent("7d-fit-\(tag).png"))

            controller.setRange(.days30)
            let (_, content30) = try prepareWindow(controller: controller, size: size)
            XCTAssertTrue(chart.isScrollable)
            // Default range change anchors to the latest dates at the trailing edge.
            try capture(content30, controller: controller, to: outURL.appendingPathComponent("30d-end-\(tag).png"))

            chart.setScrollOffset(0, redraw: false)
            chart.setHoveredIndex(nil)
            chart.setSelectedIndex(nil, notify: true)
            _ = try prepareWindow(controller: controller, size: size)
            try capture(content30, controller: controller, to: outURL.appendingPathComponent("30d-start-\(tag).png"))

            chart.setScrollOffset(chart.maxScrollOffset * 0.5, redraw: false)
            _ = try prepareWindow(controller: controller, size: size)
            let buckets30 = controller.store.snapshot.chartBuckets
            let selectedIdx = min(buckets30.count - 1, 16)
            controller.selectDay(buckets30[selectedIdx].key)
            chart.setHoveredIndex(min(buckets30.count - 1, selectedIdx + 1))
            _ = try prepareWindow(controller: controller, size: size)
            try capture(
                content,
                controller: controller,
                to: outURL.appendingPathComponent("30d-middle-selection-tooltip-\(tag).png")
            )
            chart.setHoveredIndex(nil)
            controller.clearSelectedDay()

            controller.setRange(.days90)
            let (_, content90) = try prepareWindow(controller: controller, size: size)
            chart.setScrollOffset(chart.maxScrollOffset * 0.42, redraw: false)
            let buckets90 = controller.store.snapshot.chartBuckets
            let hover90 = min(buckets90.count - 1, 34)
            chart.setHoveredIndex(hover90)
            _ = try prepareWindow(controller: controller, size: size)
            try capture(content90, controller: controller, to: outURL.appendingPathComponent("90d-middle-\(tag).png"))
            chart.setHoveredIndex(nil)

            controller.setRange(.allTime)
            let (_, contentAll) = try prepareWindow(controller: controller, size: size)
            try capture(contentAll, controller: controller, to: outURL.appendingPathComponent("all-\(tag).png"))
        }
    }
}
