import AppKit
import Foundation
import XCTest
@testable import ListeningHistory

/// Synthetic regressions for the robustness audit (P0-1..P0-4, P1-6, P2-2).
final class RobustnessRegressionTests: XCTestCase {
    private func makeTempDir(_ tag: String = "robustness") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(tag)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func write(_ string: String, to url: URL) throws {
        try Data(string.utf8).write(to: url, options: .atomic)
    }

    private func writeDashboard(to dir: URL, endDate: String = "2024-03-15") throws -> String {
        let url = dir.appendingPathComponent("dashboard.json")
        try write("""
        {"schemaVersion":1,"endDate":"\(endDate)","rows":[
          {"date":"\(endDate)","artist":"Artist","genre":"Genre","milliseconds":1000}
        ]}
        """, to: url)
        return url.path
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    // MARK: - P0-1 Dashboard Int64 overflow

    func testDashboardOverflowRejectedWithCleanErrorAndSingleMaxRowLoads() throws {
        let dir = try makeTempDir("dash-overflow")
        defer { try? FileManager.default.removeItem(at: dir) }
        let overflowURL = dir.appendingPathComponent("dashboard.json")
        try write("""
        {"schemaVersion":1,"endDate":"2025-01-02","rows":[
          {"date":"2025-01-01","artist":"Secret Artist","genre":"Rock","milliseconds":9223372036854775807},
          {"date":"2025-01-02","artist":"Secret Artist","genre":"Rock","milliseconds":9223372036854775807}
        ]}
        """, to: overflowURL)

        XCTAssertThrowsError(try ListeningDataLoader.load(atPath: overflowURL.path)) { error in
            guard case let ListeningDataLoader.LoadError.invalidRow(_, index, reason) = error else {
                return XCTFail("Expected invalidRow, got \(error)")
            }
            XCTAssertEqual(index, 1)
            XCTAssertTrue(reason.contains("aggregate milliseconds"))
            let message = (error as? LocalizedError)?.errorDescription ?? ""
            XCTAssertFalse(message.contains("Secret Artist"))
        }
        let failed = DashboardStore.load(path: overflowURL.path)
        XCTAssertNotNil(failed.loadError)
        XCTAssertEqual(failed.computeTotalMilliseconds(for: .allTime), 0)

        // Direct store construction must also never trap if it bypasses loader validation.
        let direct = DashboardStore(
            rawRows: [
                DashboardRow(date: "2025-01-01", artist: "A", genre: "Rock", milliseconds: Int64.max),
                DashboardRow(date: "2025-01-02", artist: "A", genre: "Rock", milliseconds: Int64.max)
            ],
            endDate: try XCTUnwrap(CivilDate.parseISO("2025-01-02"))
        )
        XCTAssertEqual(direct.computeTotalMilliseconds(for: .allTime), Int64.max)
        _ = direct.snapshot

        // A single Int64.max row is valid and remains navigable.
        let maxURL = dir.appendingPathComponent("single-max.json")
        try write("""
        {"schemaVersion":1,"endDate":"2025-01-01","rows":[
          {"date":"2025-01-01","artist":"A","genre":"Rock","milliseconds":9223372036854775807}
        ]}
        """, to: maxURL)
        let single = DashboardStore.load(path: maxURL.path)
        XCTAssertNil(single.loadError)
        XCTAssertEqual(single.computeTotalMilliseconds(for: .allTime), Int64.max)
        single.setRange(.allTime)
        XCTAssertEqual(single.snapshot.totalMilliseconds, Int64.max)
        XCTAssertEqual(single.snapshot.dailySeries.count, 1)
    }

    // MARK: - P0-2 songs.json decoder overflow

    func testSongsOverflowDecodeReturnsNilInsteadOfTrapping() throws {
        let playOverflow = """
        {"schemaVersion":1,"through":"2025-01-31","songs":[
          {"id":"s1","title":"T","artist":null,"months":[
            {"month":"2025-01","plays":9223372036854775807,"skips":0,"milliseconds":1000},
            {"month":"2025-02","plays":9223372036854775807,"skips":0,"milliseconds":1000}
          ]}
        ]}
        """
        XCTAssertNil(SongsArchive.decode(Data(playOverflow.utf8)))

        let msOverflow = """
        {"schemaVersion":1,"through":"2025-01-31","songs":[
          {"id":"s1","title":"T","artist":null,"months":[
            {"month":"2025-01","plays":1,"skips":0,"milliseconds":9223372036854775807},
            {"month":"2025-02","plays":1,"skips":0,"milliseconds":9223372036854775807}
          ]}
        ]}
        """
        XCTAssertNil(SongsArchive.decode(Data(msOverflow.utf8)))

        // Direct construction must not trap either.
        let record = SongRecord(
            id: "s", title: "T", artist: nil,
            months: [
                SongMonth(month: "2025-01", plays: Int.max, skips: Int.max, milliseconds: Int64.max),
                SongMonth(month: "2025-02", plays: Int.max, skips: Int.max, milliseconds: Int64.max)
            ]
        )
        XCTAssertEqual(record.totalMilliseconds, Int64.max)
        XCTAssertGreaterThan(record.totalPlays, 0)

        let valid = """
        {"schemaVersion":1,"through":"2025-01-31","songs":[
          {"id":"s1","title":"T","artist":null,"months":[
            {"month":"2025-01","plays":2,"skips":1,"milliseconds":1000}
          ]}
        ]}
        """
        XCTAssertNotNil(SongsArchive.decode(Data(valid.utf8)))
    }

    // MARK: - P0-3 days.json Day Detail overflow

    func testDayDetailOverflowRejectedByArchiveAndDegradesInBuilder() throws {
        let dir = try makeTempDir("day-overflow")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json")
        try write("""
        {"schemaVersion":1,"endDate":"2025-01-01","rows":[
          {"date":"2025-01-01","artist":null,"genre":null,"milliseconds":1000}
        ]}
        """, to: dashboard)
        let daysOverflow = """
        {"schemaVersion":1,"days":{"2025-01-01":[
          {"title":"T1","album":"A","artist":null,"genre":null,"reason":null,"milliseconds":9223372036854775807},
          {"title":"T2","album":"A","artist":null,"genre":null,"reason":null,"milliseconds":9223372036854775807}
        ]}}
        """
        XCTAssertNil(DayDetailArchive.decode(Data(daysOverflow.utf8)))

        let store = DashboardStore.load(path: dashboard.path)
        XCTAssertNil(store.loadError)
        let directArchive = DayDetailArchive(days: [
            "2025-01-01": [
                DayDetailRow(title: "T1", album: nil, artist: nil, genre: nil, reason: nil, milliseconds: Int64.max),
                DayDetailRow(title: "T2", album: nil, artist: nil, genre: nil, reason: nil, milliseconds: Int64.max)
            ]
        ])
        XCTAssertNil(DayDetailBuilder.build(
            isoDay: "2025-01-01", store: store, archive: directArchive, selectedArtistIndex: nil
        ))

        // Dashboard-only fallback must also degrade cleanly when direct store rows overflow.
        let overflowingStore = DashboardStore(
            rawRows: [
                DashboardRow(date: "2025-01-01", artist: "A", genre: "G", milliseconds: Int64.max),
                DashboardRow(date: "2025-01-01", artist: "A", genre: "G", milliseconds: Int64.max)
            ],
            endDate: try XCTUnwrap(CivilDate.parseISO("2025-01-01"))
        )
        XCTAssertNil(DayDetailBuilder.build(
            isoDay: "2025-01-01", store: overflowingStore, archive: nil, selectedArtistIndex: nil
        ))
    }

    // MARK: - P0-4 Extreme date span / year bounds

    func testExtremeDateSpanRejectedCleanlyAndDirectStoreStaysBounded() throws {
        XCTAssertNil(CivilDate.parseISO("0000-01-01"))
        XCTAssertNil(CivilDate.parseISO("0000-12-31"))

        let dir = try makeTempDir("extreme-span")
        defer { try? FileManager.default.removeItem(at: dir) }
        let hostile = dir.appendingPathComponent("dashboard.json")
        try write("""
        {"schemaVersion":1,"endDate":"9999-12-31","rows":[
          {"date":"0001-01-01","artist":"A","genre":"Rock","milliseconds":1000},
          {"date":"9999-12-31","artist":"A","genre":"Rock","milliseconds":1000}
        ]}
        """, to: hostile)
        let start = CFAbsoluteTimeGetCurrent()
        XCTAssertThrowsError(try ListeningDataLoader.load(atPath: hostile.path))
        let failed = DashboardStore.load(path: hostile.path)
        XCTAssertNotNil(failed.loadError)
        XCTAssertEqual(failed.computeTotalMilliseconds(for: .allTime), 0)
        XCTAssertLessThan(CFAbsoluteTimeGetCurrent() - start, 2.0)

        // Unsupported trailing year is rejected too.
        let future = dir.appendingPathComponent("future.json")
        try write("""
        {"schemaVersion":1,"endDate":"2101-01-01","rows":[]}
        """, to: future)
        XCTAssertThrowsError(try ListeningDataLoader.load(atPath: future.path))

        // Unsupported early row against a modern endDate is an invalidRow.
        let earlyRow = dir.appendingPathComponent("early.json")
        try write("""
        {"schemaVersion":1,"endDate":"2025-01-01","rows":[
          {"date":"0001-01-01","artist":"A","genre":"Rock","milliseconds":1000}
        ]}
        """, to: earlyRow)
        XCTAssertThrowsError(try ListeningDataLoader.load(atPath: earlyRow.path)) { error in
            guard case ListeningDataLoader.LoadError.invalidRow = error else {
                return XCTFail("Expected invalidRow, got \(error)")
            }
        }

        // Direct store construction bypassing loader validation must stay bounded.
        let hugeStart = CFAbsoluteTimeGetCurrent()
        let direct = DashboardStore(
            rawRows: [
                DashboardRow(date: "0001-01-01", artist: "A", genre: "Rock", milliseconds: 1000),
                DashboardRow(date: "9999-12-31", artist: "A", genre: "Rock", milliseconds: 1000)
            ],
            endDate: try XCTUnwrap(CivilDate.parseISO("9999-12-31"))
        )
        direct.setRange(.allTime)
        XCTAssertLessThanOrEqual(direct.allTimeDayCount, CivilDate.maximumSupportedSpanDays + 1)
        XCTAssertLessThanOrEqual(direct.snapshot.dailySeries.count, CivilDate.maximumSupportedSpanDays + 1)
        XCTAssertLessThan(CFAbsoluteTimeGetCurrent() - hugeStart, 2.0)
    }

    // MARK: - P1-6 Rows after endDate

    func testFutureRowsAfterEndDateRejectedWhileSparseRowsBeforeEndDateWork() throws {
        let dir = try makeTempDir("future-rows")
        defer { try? FileManager.default.removeItem(at: dir) }
        let future = dir.appendingPathComponent("dashboard.json")
        try write("""
        {"schemaVersion":1,"endDate":"2025-01-01","rows":[
          {"date":"2025-01-01","artist":"A","genre":"Rock","milliseconds":1000},
          {"date":"2025-01-02","artist":"Secret Artist","genre":"Rock","milliseconds":5000}
        ]}
        """, to: future)
        XCTAssertThrowsError(try ListeningDataLoader.load(atPath: future.path)) { error in
            guard case let ListeningDataLoader.LoadError.invalidRow(_, index, reason) = error else {
                return XCTFail("Expected invalidRow, got \(error)")
            }
            XCTAssertEqual(index, 1)
            XCTAssertTrue(reason.contains("after endDate"))
            let message = (error as? LocalizedError)?.errorDescription ?? ""
            XCTAssertFalse(message.contains("Secret Artist"))
        }

        let allFuture = dir.appendingPathComponent("all-future.json")
        try write("""
        {"schemaVersion":1,"endDate":"2025-01-31","rows":[
          {"date":"2025-02-01","artist":"A","genre":"Rock","milliseconds":1000}
        ]}
        """, to: allFuture)
        XCTAssertThrowsError(try ListeningDataLoader.load(atPath: allFuture.path))

        let sparse = dir.appendingPathComponent("sparse.json")
        try write("""
        {"schemaVersion":1,"endDate":"2025-01-01","rows":[
          {"date":"2024-12-20","artist":"A","genre":"Rock","milliseconds":1000},
          {"date":"2025-01-01","artist":"A","genre":"Rock","milliseconds":60000}
        ]}
        """, to: sparse)
        let store = DashboardStore.load(path: sparse.path)
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.entries.count, 2)
        XCTAssertEqual(store.computeTotalMilliseconds(for: .allTime), 61000)
    }

    // MARK: - P2-2 Sibling validation

    func testStatisticsThroughCompatibilityAndCachePrepared() async throws {
        let dir = try makeTempDir("stats-through")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = try writeDashboard(to: dir)
        let statsURL = dir.appendingPathComponent("statistics.json")

        let matching = StatisticsTestSupport.archive()
        try encode(matching).write(to: statsURL, options: .atomic)
        XCTAssertNotNil(StatisticsArchive.load(beside: dashboard))

        // Earlier sibling cutoff (2024-03-14) is valid when its periods end there.
        let earlierPeriods = matching.periods.map { period in
            StatisticsPeriod(
                key: period.key, firstDay: period.firstDay, lastDay: "2024-03-14",
                plays: period.plays, skips: period.skips, milliseconds: period.milliseconds,
                activeDays: period.activeDays, artists: period.artists, songs: period.songs
            )
        }
        let earlier = StatisticsArchive(schemaVersion: 1, through: "2024-03-14", periods: earlierPeriods)
        try encode(earlier).write(to: statsURL, options: .atomic)
        XCTAssertNotNil(StatisticsArchive.load(beside: dashboard))
        await StatisticsLoadCache.shared.clear()
        let preparedEarlier = await StatisticsArchive.loadPrepared(beside: dashboard)
        XCTAssertEqual(preparedEarlier?.through, "2024-03-14")
        await StatisticsLoadCache.shared.clear()

        // Future, malformed, or bad-schema siblings remain rejected.
        let future = StatisticsArchive(schemaVersion: 1, through: "2024-03-16", periods: matching.periods)
        try encode(future).write(to: statsURL, options: .atomic)
        XCTAssertNil(StatisticsArchive.load(beside: dashboard))
        await StatisticsLoadCache.shared.clear()
        let prepared = await StatisticsArchive.loadPrepared(beside: dashboard)
        XCTAssertNil(prepared)
        await StatisticsLoadCache.shared.clear()

        let malformed = StatisticsArchive(schemaVersion: 1, through: "not-a-date", periods: earlierPeriods)
        try encode(malformed).write(to: statsURL, options: .atomic)
        XCTAssertNil(StatisticsArchive.load(beside: dashboard))
        let wrongSchema = StatisticsArchive(schemaVersion: 2, through: "2024-03-14", periods: earlierPeriods)
        try encode(wrongSchema).write(to: statsURL, options: .atomic)
        XCTAssertNil(StatisticsArchive.load(beside: dashboard))
    }

    func testSongsThroughCompatibilityAcceptsEarlierCutoffAndRejectsFutureMalformed() throws {
        let dir = try makeTempDir("songs-through")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = try writeDashboard(to: dir, endDate: "2025-01-31")
        let songsURL = dir.appendingPathComponent("songs.json")
        func payload(through: String, schema: Int = 1) -> Data {
            Data("""
            {"schemaVersion":\(schema),"through":"\(through)","songs":[
              {"id":"s1","title":"T","artist":null,"months":[
                {"month":"2025-01","plays":2,"skips":1,"milliseconds":1000}
              ]}
            ]}
            """.utf8)
        }
        try payload(through: "2025-01-31").write(to: songsURL, options: .atomic)
        XCTAssertNotNil(SongsArchive.load(beside: dashboard))
        try payload(through: "2025-01-25").write(to: songsURL, options: .atomic)
        XCTAssertNotNil(SongsArchive.load(beside: dashboard))
        try payload(through: "2025-02-01").write(to: songsURL, options: .atomic)
        XCTAssertNil(SongsArchive.load(beside: dashboard))
        try payload(through: "2025-02-30").write(to: songsURL, options: .atomic)
        XCTAssertNil(SongsArchive.load(beside: dashboard))
        try payload(through: "2025-01-25", schema: 2).write(to: songsURL, options: .atomic)
        XCTAssertNil(SongsArchive.load(beside: dashboard))
    }

    func testMissingAndCorruptSiblingsFallBackCleanly() throws {
        let dir = try makeTempDir("siblings-fallback")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = try writeDashboard(to: dir)
        let store = DashboardStore.load(path: dashboard)
        XCTAssertNil(store.loadError)

        XCTAssertNil(StatisticsArchive.load(beside: dashboard))
        XCTAssertNil(SongsArchive.load(beside: dashboard))
        XCTAssertNil(DayDetailArchive.load(beside: dashboard))

        for name in ["statistics.json", "songs.json", "days.json"] {
            try write("{not json", to: dir.appendingPathComponent(name))
        }
        XCTAssertNil(StatisticsArchive.load(beside: dashboard))
        XCTAssertNil(SongsArchive.load(beside: dashboard))
        XCTAssertNil(DayDetailArchive.load(beside: dashboard))
    }

    @MainActor
    func testCorruptSiblingFilesUseUnreadableWordingInsteadOfNotFound() async throws {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json")
        for name in ["library_insights.json", "songs.json"] {
            try Data("{not valid json".utf8).write(to: dir.appendingPathComponent(name))
        }
        let dashboardPath = dashboard.path

        let library = LibraryInsightsView(snapshotPath: dashboardPath)
        XCTAssertEqual(try XCTUnwrap(library.missingStateView).titleText, "Library insights unavailable")
        XCTAssertTrue(try XCTUnwrap(library.missingStateView).messageText.contains("could not be read"))

        let explorer = SongExplorerView(archive: nil, sourcePath: dashboardPath)
        XCTAssertEqual(explorer.emptyStateTitleLabel.stringValue, "Song history unavailable")
        XCTAssertTrue(explorer.emptyStateMessageLabel.stringValue.contains("could not be read"))
    }
}
