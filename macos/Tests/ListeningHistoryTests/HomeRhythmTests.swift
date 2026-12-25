import AppKit
import XCTest
@testable import ListeningHistory

final class HomeRhythmTests: XCTestCase {
    private func fixture() throws -> (URL, DashboardStore, TopographyArchive) {
        let dir = try InsightTestSupport.makeDirectory(replay: false, insights: false)
        var rows: [[String:Any]] = []
        for year in 2017...2026 {
            for i in 0..<24 {
                rows.append(["date":"\(year)-01-\(String(format: "%02d", i+1))","artist":"Artist \(i+1)",
                             "genre":"Electronic", "milliseconds":(24-i) * (year == 2025 ? 12_000_000 : 120_000)])
            }
        }
        let path = dir.appendingPathComponent("dashboard.json")
        try JSONSerialization.data(withJSONObject: ["schemaVersion":1, "endDate":"2026-10-30", "rows":rows]).write(to:path)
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
        // January 1, 8, 15 and 22 of 2025 were Wednesdays.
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
    func testListeningCalendarUsesOnlyMatchedDaysAndSkipsEmptyMonths() throws {
        _ = NSApplication.shared
        let calendar = SongListeningCalendar(dailyTime: ["2024-02-29": 180_000, "2025-10-01": 120_000])
        let (window, _) = InsightTestSupport.host(calendar, size: NSSize(width: 620, height: 380))
        defer { window.close() }
        XCTAssertEqual(calendar.visibleMonth?.isoString, "2025-10-01")
        calendar.disclosure.performClick(nil)
        calendar.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(calendar.intrinsicContentSize.height, 200)
        calendar.selectDay("2025-10-02")
        XCTAssertNil(calendar.selectedKey)
        calendar.selectDay("2025-10-01")
        XCTAssertEqual(calendar.selectedKey, "2025-10-01")
        calendar.stepMonth(-1)
        XCTAssertEqual(calendar.visibleMonth?.isoString, "2024-02-01")
        XCTAssertNil(calendar.selectedKey)
        calendar.selectDay("2024-02-29")
        XCTAssertEqual(calendar.selectedKey, "2024-02-29")
        calendar.stepMonth(1)
        XCTAssertEqual(calendar.visibleMonth?.isoString, "2025-10-01")
        calendar.disclosure.performClick(nil)
        XCTAssertLessThan(calendar.intrinsicContentSize.height, 50)
    }
}
