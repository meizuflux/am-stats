import Dispatch
import Foundation
import XCTest
@testable import ListeningHistory

private final class DayQueryCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

final class DayDetailCacheTests: XCTestCase {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("day-detail-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func dayArchive() -> DayDetailArchive {
        DayDetailArchive(
            days: [
                "2024-03-15": [
                    DayDetailRow(title: "Song Alpha", album: "Album One", artist: "Artist 01", genre: "Genre 01", reason: nil, milliseconds: 40_000, plays: 2, skips: 0, playSource: "daily_tracks_exact"),
                    DayDetailRow(title: nil, album: nil, artist: nil, genre: "Genre 01", reason: "missing_title_or_album", milliseconds: 1_800_000),
                    DayDetailRow(title: "Song Gamma", album: "Album Three", artist: "Artist 03", genre: nil, reason: "not_in_library", milliseconds: 1_200_000, plays: 0, skips: 0, playSource: "daily_tracks_exact")
                ],
                "2024-03-11": [
                    DayDetailRow(title: "Track 06", album: "Album", artist: "Artist 06", genre: "Genre 06", reason: nil, milliseconds: 480_000)
                ]
            ],
            playCoverage: DayPlayCoverage(
                available: true,
                through: "2024-03-15",
                matchedDayRows: 2,
                unmatchedDayRows: 1,
                ambiguousKeys: 0,
                unavailableReason: nil
            )
        )
    }

    private func store() -> DashboardStore {
        DashboardStore(
            rawRows: [
                DashboardRow(date: "2024-03-15", artist: "Artist 01", genre: "Genre 01", milliseconds: 40_000),
                DashboardRow(date: "2024-03-15", artist: nil, genre: "Genre 01", milliseconds: 1_800_000),
                DashboardRow(date: "2024-03-15", artist: "Artist 03", genre: nil, milliseconds: 1_200_000),
                DashboardRow(date: "2024-03-11", artist: "Artist 06", genre: "Genre 06", milliseconds: 480_000),
                DashboardRow(date: "2024-02-14", artist: "Artist 01", genre: "Genre 01", milliseconds: 100_000)
            ],
            endDate: CivilDate(year: 2024, month: 3, day: 15)
        )
    }

    func testOnDemandDatabaseDayLoadPreservesCoverageAndMissingPlays() async throws {
        let dir = try tempDir()
        let dbURL = dir.appendingPathComponent("listening.duckdb")
        try FeatureDatabaseTestSupport.makeDatabase(
            at: dbURL,
            dashboard: DashboardDocument(schemaVersion: 1, endDate: "2024-03-15", rows: []),
            days: dayArchive()
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("days.json").path))

        let cache = DayDetailLoadCache(maxSnapshots: 2)
        let first = await cache.load(isoDay: "2024-03-15", beside: dbURL.path)
        guard case let .loaded(day, identity) = first else {
            return XCTFail("Expected loaded day rows, got \(first)")
        }
        XCTAssertEqual(identity.path, dbURL.path)
        XCTAssertEqual(day.rows.count, 3)
        XCTAssertNil(day.rows[1].title)
        XCTAssertEqual(day.rows[1].reason, "missing_title_or_album")
        XCTAssertNil(day.rows[1].plays)
        XCTAssertEqual(day.rows[2].plays, 0)
        XCTAssertEqual(day.rows[2].skips, 0)
        XCTAssertEqual(day.rows[0].playSource, "daily_tracks_exact")
        XCTAssertEqual(day.coverage?.through, "2024-03-15")
        XCTAssertEqual(day.coverage?.matchedDayRows, 2)
        XCTAssertEqual(day.coverage?.unmatchedDayRows, 1)

        let queriesAfterFirst = await cache.decodeStartCount()
        XCTAssertEqual(queriesAfterFirst, 1)

        let warm = await cache.load(isoDay: "2024-03-15", beside: dbURL.path)
        guard case let .loaded(warmDay, _) = warm else {
            return XCTFail("Expected warm cached day rows")
        }
        XCTAssertEqual(warmDay, day)
        let queriesAfterWarm = await cache.decodeStartCount()
        XCTAssertEqual(queriesAfterWarm, 1, "Warm revisit must not query DuckDB again")

        // Different selected day queries only that day's rows on demand.
        let other = await cache.load(isoDay: "2024-03-11", beside: dbURL.path)
        guard case let .loaded(otherDay, _) = other else {
            return XCTFail("Expected other day rows")
        }
        XCTAssertEqual(otherDay.rows.map(\.title), ["Track 06"])
        let queriesAfterOther = await cache.decodeStartCount()
        XCTAssertEqual(queriesAfterOther, 2)
    }

    func testBuilderPreservesArtistFilterAttributionAndPlayOrdering() throws {
        let store = store()
        let day = DayDetailDatabaseDay(
            rows: dayArchive().days["2024-03-15"] ?? [],
            coverage: dayArchive().playCoverage
        )
        let unfiltered = try XCTUnwrap(
            DayDetailBuilder.build(isoDay: "2024-03-15", store: store, day: day, selectedArtistIndex: nil)
        )
        XCTAssertEqual(unfiltered.totalMilliseconds, 3_040_000)
        XCTAssertEqual(unfiltered.dayTotalMilliseconds, 3_040_000)
        XCTAssertTrue(unfiltered.totalsMatchDashboard)
        XCTAssertEqual(unfiltered.missingTitleRowCount, 1)
        XCTAssertEqual(unfiltered.unassignedTotalMilliseconds, 1_800_000)
        XCTAssertEqual(unfiltered.unassignedReasons.first?.code, "missing_title_or_album")
        XCTAssertEqual(unfiltered.songs.map(\.title), ["Song Alpha", "Song Gamma", nil])
        XCTAssertEqual(unfiltered.songs.map(\.plays), [2, 0, nil])
        XCTAssertEqual(unfiltered.playCoverageThrough, "2024-03-15")

        let artistIndex = try XCTUnwrap(
            store.artistNames.enumerated().first { $0.element == "Artist 03" && !store.artistIsUnknown[$0.offset] }?.offset
        )
        let filtered = try XCTUnwrap(
            DayDetailBuilder.build(isoDay: "2024-03-15", store: store, day: day, selectedArtistIndex: artistIndex)
        )
        XCTAssertEqual(filtered.totalMilliseconds, 1_200_000)
        XCTAssertEqual(filtered.songs.map(\.title), ["Song Gamma"])
        XCTAssertEqual(filtered.artists.map(\.name), ["Artist 03"])
        XCTAssertEqual(filtered.unassignedTotalMilliseconds, 0)
        XCTAssertTrue(filtered.totalsMatchDashboard)

        let unassignedIndex = try XCTUnwrap(store.artistIsUnknown.firstIndex(of: true))
        let unassigned = try XCTUnwrap(
            DayDetailBuilder.build(isoDay: "2024-03-15", store: store, day: day, selectedArtistIndex: unassignedIndex)
        )
        XCTAssertTrue(unassigned.filteredArtistIsUnassigned)
        XCTAssertEqual(unassigned.totalMilliseconds, 1_800_000)
        XCTAssertEqual(unassigned.songs.count, 1)
        XCTAssertNil(unassigned.songs[0].title)
        XCTAssertEqual(unassigned.artists.map(\.isUnassigned), [true])

        // A covered empty day stays distinct from a dashboard mismatch.
        let empty = try XCTUnwrap(
            DayDetailBuilder.build(
                isoDay: "2024-02-14",
                store: store,
                day: DayDetailDatabaseDay(rows: [], coverage: dayArchive().playCoverage),
                selectedArtistIndex: nil
            )
        )
        XCTAssertEqual(empty.source, .daysFile)
        XCTAssertEqual(empty.totalMilliseconds, 0)
        XCTAssertEqual(empty.dayTotalMilliseconds, 0)
        XCTAssertFalse(empty.totalsMatchDashboard)
        XCTAssertNotNil(empty.emptyMessage)
    }

    func testConcurrentSameDayLoadsCoalesceAndReplacementInvalidates() async throws {
        let dir = try tempDir()
        let dbURL = dir.appendingPathComponent("listening.duckdb")
        try FeatureDatabaseTestSupport.makeDatabase(
            at: dbURL,
            dashboard: DashboardDocument(schemaVersion: 1, endDate: "2024-03-15", rows: []),
            days: dayArchive()
        )
        let counter = DayQueryCounter()
        let readerStarted = expectation(description: "reader started")
        let tasksStarted = expectation(description: "tasks started")
        tasksStarted.expectedFulfillmentCount = 6
        let releaseReader = DispatchSemaphore(value: 0)
        let cache = DayDetailLoadCache(maxSnapshots: 2) { url, day in
            let isFirst = counter.increment() == 1
            if isFirst {
                readerStarted.fulfill()
                _ = releaseReader.wait(timeout: .now() + 5)
            }
            return try DayDetailDatabaseReader.readDay(at: url, isoDay: day)
        }
        let groupTask = Task {
            await withTaskGroup(of: DayDetailLoadResult.self) { group in
                for _ in 0..<6 {
                    group.addTask {
                        tasksStarted.fulfill()
                        return await cache.load(isoDay: "2024-03-15", at: dbURL)
                    }
                }
                var out: [DayDetailLoadResult] = []
                for await result in group { out.append(result) }
                return out
            }
        }
        await fulfillment(of: [readerStarted, tasksStarted], timeout: 5)
        var spins = 0
        while await cache.activeWaiterCount() < 6 && spins < 10_000 {
            await Task.yield()
            spins += 1
        }
        let activeWaiters = await cache.activeWaiterCount()
        XCTAssertEqual(activeWaiters, 6)
        releaseReader.signal()
        let results = await groupTask.value
        XCTAssertEqual(counter.value, 1, "Concurrent loads of the same day must coalesce")
        for result in results {
            guard case .loaded(let day, _) = result else {
                return XCTFail("Expected loaded result, got \(result)")
            }
            XCTAssertEqual(day.rows.count, 3)
        }
        let queries = await cache.decodeStartCount()
        XCTAssertEqual(queries, 1)

        // Replace the database atomically with same-size changed title.
        let replacementURL = dir.appendingPathComponent("replacement.duckdb")
        var archive = dayArchive()
        var rows = try XCTUnwrap(archive.days["2024-03-15"])
        rows[0] = DayDetailRow(title: "Song Omega", album: "Album One", artist: "Artist 01", genre: "Genre 01", reason: nil, milliseconds: 40_000, plays: 2, skips: 0, playSource: "daily_tracks_exact")
        archive = DayDetailArchive(days: ["2024-03-15": rows], playCoverage: archive.playCoverage)
        try FeatureDatabaseTestSupport.makeDatabase(at: replacementURL, days: archive)
        _ = try FileManager.default.replaceItemAt(dbURL, withItemAt: replacementURL)

        let refreshed = await cache.load(isoDay: "2024-03-15", at: dbURL)
        guard case let .loaded(newDay, _) = refreshed else {
            return XCTFail("Expected refreshed day rows")
        }
        XCTAssertEqual(newDay.rows.first?.title, "Song Omega")
        let queriesAfterReplace = await cache.decodeStartCount()
        XCTAssertEqual(queriesAfterReplace, 2)
    }

    func testMissingAndInvalidDatabaseStatesStayDistinct() async throws {
        let dir = try tempDir()
        let missingCache = DayDetailLoadCache(maxSnapshots: 2)
        let missing = await missingCache.load(isoDay: "2024-03-15", beside: dir.appendingPathComponent("listening.duckdb").path)
        XCTAssertEqual(missing, .missing)

        let dbURL = dir.appendingPathComponent("listening.duckdb")
        try FeatureDatabaseTestSupport.makeDatabase(
            at: dbURL,
            includeDayTables: false,
            includeSongsTables: false
        )
        let noTable = await missingCache.load(isoDay: "2024-03-15", at: dbURL)
        XCTAssertEqual(noTable, .missing, "A database without day_detail is missing, not empty")

        let corruptURL = dir.appendingPathComponent("corrupt.duckdb")
        try Data("not a duckdb file".utf8).write(to: corruptURL)
        let corrupt = await missingCache.load(isoDay: "2024-03-15", at: corruptURL)
        XCTAssertEqual(corrupt, .invalid)
        let countAfterCorrupt = await missingCache.cachedSnapshotCount()
        XCTAssertEqual(countAfterCorrupt, 0)
    }

    func testBuilderTotalsParityAndOverflowDegradeSafely() throws {
        let store = store()
        let day = DayDetailDatabaseDay(
            rows: [
                DayDetailRow(title: "Synth Track", album: "Synth Album", artist: "Artist 01", genre: "Genre 01", reason: nil, milliseconds: 3_040_000)
            ],
            coverage: nil
        )
        let matched = try XCTUnwrap(
            DayDetailBuilder.build(isoDay: "2024-03-15", store: store, day: day, selectedArtistIndex: nil)
        )
        XCTAssertTrue(matched.totalsMatchDashboard)
        XCTAssertEqual(matched.dayTotalMilliseconds, 3_040_000)

        let overflow = DayDetailDatabaseDay(
            rows: [
                DayDetailRow(title: "T1", album: nil, artist: nil, genre: nil, reason: nil, milliseconds: Int64.max),
                DayDetailRow(title: "T2", album: nil, artist: nil, genre: nil, reason: nil, milliseconds: Int64.max)
            ],
            coverage: nil
        )
        XCTAssertNil(
            DayDetailBuilder.build(isoDay: "2024-03-15", store: store, day: overflow, selectedArtistIndex: nil)
        )
    }
}
