import AppKit
import XCTest
@testable import ListeningHistory

final class PeriodTests: XCTestCase {
    func testYearOffsetsAndArtistSelection() throws {
        let rows = [
            DashboardRow(date: "2023-01-01", artist: "A", genre: "Pop", milliseconds: 1000),
            DashboardRow(date: "2023-12-31", artist: "B", genre: "Rock", milliseconds: 3000),
            DashboardRow(date: "2025-01-01", artist: "A", genre: "Pop", milliseconds: 7000)
        ]
        let store = DashboardStore(rawRows: rows, endDate: try XCTUnwrap(CivilDate.parseISO("2025-01-01")))
        let years = ListeningPeriod.years(in: store)
        XCTAssertEqual(years.map(\.title), ["2023", "2025"])
        store.selectPeriod(years[0])
        XCTAssertEqual(store.snapshot.totalMilliseconds, 4000)
        XCTAssertEqual(store.snapshot.chartBuckets.first?.isoStart, "2023-01-01")
        XCTAssertEqual(store.snapshot.chartBuckets.last?.isoEnd, "2023-12-31")
        XCTAssertEqual(store.snapshot.dailySeries.last?.milliseconds, 3000)
        XCTAssertTrue(store.toggleArtist(named: "B"))
        XCTAssertEqual(store.snapshot.totalMilliseconds, 3000)
        store.selectPeriod(years[1])
        XCTAssertNil(store.selectedArtistIndex)
        XCTAssertEqual(store.snapshot.totalMilliseconds, 7000)
        XCTAssertTrue(store.setRange(.allTime))
        XCTAssertEqual(store.snapshot.totalMilliseconds, 11000)
        XCTAssertNil(store.period)
    }

    func testEmptyMonthPreservesArtistContextAndBackToYear() throws {
        let rows = [
            DashboardRow(date: "2024-01-10", artist: "A", genre: "Pop", milliseconds: 1000),
            DashboardRow(date: "2024-03-10", artist: "B", genre: "Rock", milliseconds: 2000)
        ]
        let store = DashboardStore(rawRows: rows, endDate: try XCTUnwrap(CivilDate.parseISO("2024-03-15")))
        let year = try XCTUnwrap(ListeningPeriod.year(2024, in: store))
        store.selectPeriod(year)
        XCTAssertTrue(store.toggleArtist(named: "A"))
        XCTAssertEqual(store.snapshot.totalMilliseconds, 1000)

        let feb = try XCTUnwrap(ListeningPeriod.month(year: 2024, month: 2, in: store))
        store.selectPeriod(feb)
        XCTAssertEqual(store.selectedArtistIndex, store.artistNames.firstIndex(of: "A"))
        XCTAssertEqual(store.snapshot.selectedArtist, "A")
        XCTAssertEqual(store.snapshot.totalMilliseconds, 0)

        store.selectPeriod(year)
        XCTAssertEqual(store.snapshot.selectedArtist, "A")
        XCTAssertEqual(store.snapshot.totalMilliseconds, 1000)
    }

}
