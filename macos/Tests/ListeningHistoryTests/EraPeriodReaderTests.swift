import DuckDB
import XCTest
@testable import ListeningHistory

final class EraPeriodReaderTests: XCTestCase {
    private func fixture() throws -> (DashboardStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        let rows = ["2024-01-02", "2024-01-13"].map {
            DashboardRow(date: $0, artist: nil, genre: nil, milliseconds: 500)
        }
        let store = DashboardStore(rawRows: rows, endDate: CivilDate(year: 2024, month: 1, day: 13),
                                   sourcePath: dir.appendingPathComponent(ListeningDatabaseLocation.fileName).path)
        return (store, dir)
    }

    private func database(_ dir: URL, extra: String = "") throws {
        let db = try Database(store: .file(at: dir.appendingPathComponent("listening.duckdb")))
        let con = try db.connect()
        try con.execute("""
            CREATE TABLE eras_report AS SELECT 1 AS report_id, 1::BIGINT AS schema_version;
            CREATE TABLE eras_validation AS SELECT 1 AS validation_id, 1000::BIGINT AS actual_recorded_ms;
            CREATE TABLE eras_primary AS SELECT 1 AS primary_id, 2::BIGINT AS era_count;
            CREATE TABLE eras_primary_compact(compact_index INTEGER, block_start_monday DATE,
                start_monday DATE, end_sunday DATE, supported_weeks BIGINT, confidence VARCHAR);
            INSERT INTO eras_primary_compact VALUES
                (1, '2024-01-01', '2024-01-08', '2024-01-14', 1, NULL),
                (0, '2024-01-01', '2024-01-01', '2024-01-07', 1, 'high');
            \(extra)
            """)
    }

    func testOrderedSQLPeriodsWithoutJSON() throws {
        let (store, dir) = try fixture()
        try database(dir)
        let sql = ListeningPeriod.eras(in: store)
        XCTAssertEqual(sql.map(\.note), ["First period · 1 weeks of data · high confidence",
                                        "Possible shift · 1 weeks of data"])
        XCTAssertEqual(sql.first?.days.lowerBound, store.allTimeStartDayNumber)
        XCTAssertEqual(sql.last?.days.upperBound, store.endDayNumber)
    }

    func testMismatchedTotalAndMissingPositionAreRejected() throws {
        for mutation in ["UPDATE eras_validation SET actual_recorded_ms = 999",
                         "UPDATE eras_primary_compact SET compact_index = 2 WHERE compact_index = 1"] {
            let (store, dir) = try fixture()
            try database(dir, extra: mutation)
            XCTAssertTrue(ListeningPeriod.eras(in: store).isEmpty)
        }
    }
}
