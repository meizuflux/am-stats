import DuckDB
import Foundation
import XCTest
@testable import ListeningHistory

/// Synthetic regressions for database launch, store bootstrap boundaries,
/// settings/artwork path guards and startup preload behavior.
final class StartupDatabaseTests: XCTestCase {
    private func tempDirectory(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("startup-db-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testLocationAcceptsDirectDatabaseOnly() throws {
        let dir = try tempDirectory("location")
        let database = dir.appendingPathComponent("listening.duckdb")
        try Data("placeholder".utf8).write(to: database)
        XCTAssertEqual(
            ListeningDatabaseLocation.url(beside: database.path)?.standardizedFileURL.path,
            database.standardizedFileURL.path
        )
        XCTAssertNil(ListeningDatabaseLocation.url(
            beside: dir.appendingPathComponent("other.json").path))
        XCTAssertNil(ListeningDatabaseLocation.url(
            beside: dir.appendingPathComponent("missing.duckdb").path))
        XCTAssertTrue(ListeningDatabaseLocation.acceptsSourcePath(database.path))
        XCTAssertFalse(ListeningDatabaseLocation.acceptsSourcePath(
            dir.appendingPathComponent("other.json").path))
    }

    func testDashboardStoreLoadsDatabaseWithArchiveBoundariesFiltersAndCacheReuse() throws {
        let dir = try tempDirectory("store")
        let database = dir.appendingPathComponent("listening.duckdb")
        try DuckDBTestFixture.writeV2Database(
            to: database,
            activityRows: [
                V2ActivityRow(date: "2024-01-01", artist: "Artist A", genre: "Genre X", milliseconds: 1_000),
                V2ActivityRow(date: "2024-03-14", artist: "Artist A", genre: nil, milliseconds: 500),
                V2ActivityRow(date: "2024-03-15", artist: "Artist A", genre: "Genre X", milliseconds: 2_000),
                V2ActivityRow(date: "2024-03-15", artist: "Artist B", genre: "Genre Y", milliseconds: 3_000)
            ],
            dailyAvailability: "missing"
        )
        ListeningDatabase.invalidateReadOnlyCache()
        let baselineOpens = ListeningDatabase.readOnlyCacheOpenCount()

        let store = DashboardStore.load(path: database.path)
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.sourcePath, database.path)
        XCTAssertEqual(store.endDate.isoString, "2024-03-15")
        XCTAssertEqual(
            store.allTimeStartDayNumber,
            try XCTUnwrap(CivilDate.parseISO("2024-01-01")).dayNumber
        )
        XCTAssertEqual(store.allTimeDayCount, 75)
        XCTAssertEqual(store.entries.count, 4)
        XCTAssertEqual(store.computeTotalMilliseconds(for: .allTime), 6_500)
        XCTAssertEqual(store.snapshot.totalMilliseconds, 5_500)

        store.setRange(.allTime)
        let allTime = store.snapshot
        XCTAssertEqual(allTime.dayCount, 75)
        XCTAssertEqual(allTime.dailySeries.count, 75)
        XCTAssertEqual(allTime.dailySeries.first?.isoDay, "2024-01-01")
        XCTAssertEqual(allTime.dailySeries.last?.isoDay, "2024-03-15")
        XCTAssertEqual(allTime.totalMilliseconds, 6_500)

        XCTAssertTrue(store.toggleArtist(named: "Artist A"))
        XCTAssertEqual(store.snapshot.totalMilliseconds, 3_500)
        XCTAssertTrue(store.clearArtistFilter())
        XCTAssertEqual(store.snapshot.totalMilliseconds, 6_500)

        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 1)
        let summary = try ListeningDatabase.load(
            at: database,
            query: ListeningQuery(startDate: "2024-03-14", endDate: "2024-03-15")
        )
        XCTAssertEqual(summary.durationMilliseconds, 5_500)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 1)
    }

    func testDashboardStoreDatabaseLoadToleratesNullGenreAndSparseDays() throws {
        let dir = try tempDirectory("sparse")
        let database = dir.appendingPathComponent("listening.duckdb")
        try DuckDBTestFixture.writeV2Database(
            to: database,
            activityRows: [
                V2ActivityRow(date: "2024-01-01", artist: "Artist A", genre: nil, milliseconds: 1_000),
                V2ActivityRow(date: "2024-03-15", artist: "Artist A", genre: nil, milliseconds: 119_000)
            ],
            dailyAvailability: "missing"
        )
        let store = DashboardStore.load(path: database.path)
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.sourcePath, database.path)
        XCTAssertEqual(store.endDate.isoString, "2024-03-15")
        XCTAssertEqual(store.allTimeStartDayNumber,
                       try XCTUnwrap(CivilDate.parseISO("2024-01-01")).dayNumber)
        XCTAssertEqual(store.allTimeDayCount, 75)
        XCTAssertEqual(store.entries.count, 2)
        XCTAssertEqual(store.computeTotalMilliseconds(for: .allTime), 120_000)
    }

    func testSettingsInspectorAcceptsDatabaseSourcePath() throws {
        let dir = try tempDirectory("settings")
        let database = dir.appendingPathComponent("listening.duckdb")
        try Data("placeholder".utf8).write(to: database)

        XCTAssertEqual(
            SettingsDataInspector.snapshotURL(for: database.path)?.standardizedFileURL.path,
            database.standardizedFileURL.path
        )
        XCTAssertEqual(
            SettingsDataInspector.dataDirectoryURL(for: database.path)?.standardizedFileURL.path,
            dir.standardizedFileURL.path
        )
        XCTAssertTrue(SettingsDataInspector.snapshotExists(for: database.path))
        let statuses = SettingsDataInspector.siblingStatuses(for: database.path)
        XCTAssertEqual(statuses.first?.fileName, "listening.duckdb")
        XCTAssertEqual(statuses.first?.isAvailable, true)
    }

    func testArtworkCatalogIndexLoadsCatalogIDsFromV2DatabaseDirectPath() async throws {
        let dir = try tempDirectory("artwork")
        let database = dir.appendingPathComponent("listening.duckdb")
        try DuckDBTestFixture.writeV2Database(
            to: database,
            songs: (
                through: "2024-03-15",
                records: [
                    SongRecord(id: "track:1", title: "Song One", artist: "Artist A", months: [
                        SongMonth(month: "2024-03", plays: 5, skips: 0, milliseconds: 300_000)
                    ], catalogID: "cat-1"),
                    SongRecord(id: "track:2", title: "Song Two", artist: "Artist A", months: [
                        SongMonth(month: "2024-03", plays: 2, skips: 0, milliseconds: 100_000)
                    ], catalogID: "cat-2")
                ]
            )
        )
        let loaded = await ArtworkCatalogIndex.load(beside: database.path)
        let index = try XCTUnwrap(loaded)
        XCTAssertEqual(index.resolveCatalogID(title: "Song One", artist: "Artist A"), "cat-1")
        XCTAssertEqual(index.resolveCatalogID(title: "Song Two", artist: "Artist A"), "cat-2")
        XCTAssertEqual(index.resolveCatalogID(title: nil, artist: "Artist A"), "cat-1")
    }
}
