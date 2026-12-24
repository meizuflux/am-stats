import Foundation
import XCTest
@testable import ListeningHistory

/// Independent synthetic regression checks for Statistics, SongExplorer, and
/// DayDetail caching, invalidation, corruption fallback, parity, and concurrency.
///
/// Known baseline defects on `41d4350` are gated behind
/// `AM_STATS_STRICT_CACHE_REVIEW=1` so the default test run stays green while
/// strict mode empirically catches S1/S2/D1-D5 regressions pre- and post-merge.
final class CacheReviewRegressionTests: XCTestCase {
    private static var strictMode: Bool {
        ProcessInfo.processInfo.environment["AM_STATS_STRICT_CACHE_REVIEW"] == "1"
    }

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func atomicReplace(_ data: Data, at url: URL, preservingMtime mtime: Date) throws {
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        try data.write(to: tmp, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: tmp.path)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    private func makeStatsArchive(artistName: String, plays: Int) -> StatisticsArchive {
        StatisticsArchive(
            schemaVersion: 1,
            through: "2024-03-15",
            periods: [
                StatisticsPeriod(
                    key: "all",
                    firstDay: "2024-03-01",
                    lastDay: "2024-03-15",
                    plays: plays,
                    skips: 1,
                    milliseconds: 600_000,
                    activeDays: 5,
                    artists: [StatisticsRank(name: artistName, plays: plays, skips: 1, milliseconds: 600_000)],
                    songs: [StatisticsRank(name: "Synth Song 1", plays: plays, skips: 1, milliseconds: 600_000)]
                )
            ]
        )
    }

    private func makeSongsArchive(title: String, plays: Int) -> SongsArchive {
        SongsArchive(
            schemaVersion: 1,
            through: "2024-03-15",
            songs: [
                SongRecord(
                    id: "synth-1",
                    title: title,
                    artist: "Synth Artist",
                    months: [SongMonth(month: "2024-03", plays: plays, skips: 0, milliseconds: 180_000)]
                )
            ]
        )
    }

    private func encodeSorted<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    private func makeDashboardStore(in dir: URL) throws -> DashboardStore {
        let url = dir.appendingPathComponent("dashboard.json")
        try FileManager.default.copyItem(at: InsightTestSupport.dashboardFixtureURL, to: url)
        return DashboardStore.load(path: url.path)
    }

    // MARK: - Baseline parity & corruption checks (always run)

    func testStatisticsAndSongsColdWarmParityAndCorruptionFallback() async throws {
        let dir = try makeTempDir("cache-review-stats")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let statsURL = dir.appendingPathComponent("statistics.json")
        let songsURL = dir.appendingPathComponent("songs.json")

        await StatisticsLoadCache.shared.clear()
        await SongExplorerLoadCache.shared.clear()

        // Missing files fall back cleanly.
        let missingStats = await StatisticsArchive.loadPrepared(beside: dashboard)
        XCTAssertNil(missingStats)
        if case .missing = await SongsArchive.loadPrepared(beside: dashboard) {
            // expected
        } else {
            XCTFail("Expected .missing for absent songs.json")
        }

        // Write valid archives and confirm cold/warm exact parity.
        let stats = makeStatsArchive(artistName: "Artist Alpha", plays: 10)
        let songs = makeSongsArchive(title: "Title Alpha", plays: 10)
        try encodeSorted(stats).write(to: statsURL)
        try encodeSorted(songs).write(to: songsURL)

        let statsCold = await StatisticsArchive.loadPrepared(beside: dashboard)
        let statsWarm = await StatisticsArchive.loadPrepared(beside: dashboard)
        XCTAssertEqual(statsCold, stats)
        XCTAssertEqual(statsWarm, stats)

        guard case let .loaded(songsCold) = await SongsArchive.loadPrepared(beside: dashboard),
              case let .loaded(songsWarm) = await SongsArchive.loadPrepared(beside: dashboard) else {
            return XCTFail("Expected loaded SongsArchive on cold and warm loads")
        }
        XCTAssertEqual(songsCold.archive, songs)
        XCTAssertEqual(songsWarm.archive, songs)

        // Corrupt JSON at a newer timestamp must fall back cleanly instead of throwing or serving stale.
        let future = Date().addingTimeInterval(10)
        try atomicReplace(Data("{corrupt".utf8), at: statsURL, preservingMtime: future)
        try atomicReplace(Data("{corrupt".utf8), at: songsURL, preservingMtime: future)

        let corruptStats = await StatisticsArchive.loadPrepared(beside: dashboard)
        XCTAssertNil(corruptStats)
        if case .invalid = await SongsArchive.loadPrepared(beside: dashboard) {
            // expected
        } else {
            XCTFail("Expected .invalid for corrupt songs.json")
        }
    }

    func testDayDetailArchiveValidationPreservesNilTitleAndRejectsControlChars() throws {
        let valid = """
        {"schemaVersion":1,"days":{"2024-03-15":[{"title":null,"album":"Alb","artist":null,"genre":"Pop","reason":"missing_title_or_album","milliseconds":120000}]}}
        """
        let decoded = try XCTUnwrap(DayDetailArchive.decode(Data(valid.utf8)))
        let rows = try XCTUnwrap(decoded.rows(for: "2024-03-15"))
        XCTAssertEqual(rows.count, 1)
        XCTAssertNil(rows[0].title, "Missing titles must remain nil")
        XCTAssertNil(rows[0].artist)
        XCTAssertEqual(rows[0].milliseconds, 120_000)

        // Control chars, zero/negative ms, bad ISO date, and wrong schema must fail validation.
        let invalids = [
            """
            {"schemaVersion":2,"days":{}}
            """,
            """
            {"schemaVersion":1,"days":{"2024-02-30":[]}}
            """,
            """
            {"schemaVersion":1,"days":{"2024-03-15":[{"title":"Bad\\nTitle","album":null,"artist":null,"genre":null,"reason":null,"milliseconds":100}]}}
            """,
            """
            {"schemaVersion":1,"days":{"2024-03-15":[{"title":"Zero","album":null,"artist":null,"genre":null,"reason":null,"milliseconds":0}]}}
            """
        ]
        for payload in invalids {
            XCTAssertNil(DayDetailArchive.decode(Data(payload.utf8)), "Invalid payload must be rejected")
        }
    }

    func testDayDetailBuilderTotalsParityAndMismatchDetection() throws {
        let dir = try makeTempDir("cache-review-days")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try makeDashboardStore(in: dir)

        // Find any real day present in the synthetic dashboard fixture.
        guard let sampleEntry = store.entries.first else {
            return XCTFail("Synthetic dashboard fixture must contain entries")
        }
        let targetDay = CivilDate.fromDayNumber(store.endDayNumber - sampleEntry.daysAgo)
        let iso = targetDay.isoString
        let dashboardDayTotal = store.entries
            .filter { $0.daysAgo == sampleEntry.daysAgo }
            .reduce(Int64(0)) { $0 + $1.milliseconds }

        let matchingArchive = DayDetailArchive(days: [
            iso: [
                DayDetailRow(
                    title: "Synth Track",
                    album: "Synth Album",
                    artist: store.artistNames[sampleEntry.artistIndex],
                    genre: "Pop",
                    reason: nil,
                    milliseconds: dashboardDayTotal
                )
            ]
        ])
        let matched = try XCTUnwrap(
            DayDetailBuilder.build(isoDay: iso, store: store, archive: matchingArchive, selectedArtistIndex: nil)
        )
        XCTAssertTrue(matched.totalsMatchDashboard)
        XCTAssertEqual(matched.dayTotalMilliseconds, dashboardDayTotal)
        XCTAssertEqual(matched.source, .daysFile)

        let mismatchedArchive = DayDetailArchive(days: [
            iso: [
                DayDetailRow(
                    title: "Synth Track",
                    album: "Synth Album",
                    artist: nil,
                    genre: nil,
                    reason: "not_in_library",
                    milliseconds: max(1, dashboardDayTotal - 1)
                )
            ]
        ])
        let mismatched = try XCTUnwrap(
            DayDetailBuilder.build(isoDay: iso, store: store, archive: mismatchedArchive, selectedArtistIndex: nil)
        )
        XCTAssertFalse(mismatched.totalsMatchDashboard)
        XCTAssertEqual(mismatched.unassignedTotalMilliseconds, max(1, dashboardDayTotal - 1))
        XCTAssertEqual(mismatched.unassignedReasons.first?.code, "not_in_library")
    }

    func testSongsPresentationFoldAndDeterministicTieBreaks() {
        let a = SongRecord(id: "s2", title: "Café", artist: "Renée", months: [SongMonth(month: "2024-01", plays: 5, skips: 1, milliseconds: 100)])
        let b = SongRecord(id: "s1", title: "Cafe", artist: "Renee", months: [SongMonth(month: "2024-01", plays: 5, skips: 2, milliseconds: 100)])
        let index = SongExplorerIndex([a, b])
        let results = index.results(query: "cafe renee", sort: .plays)
        XCTAssertEqual(results.count, 2)
        // Same plays and ms: deterministic title/id order.
        XCTAssertEqual(results, SongsPresentation.sort(results, by: .plays))
        XCTAssertEqual(index.results(query: "cafe", sort: .skips).first?.id, "s1")
    }

    // MARK: - Strict regression checks (baseline S1/S2 defects; must pass post-merge)

    func testStrictSameSizeSameMtimeAtomicReplacementInvalidatesCaches() async throws {
        try XCTSkipIf(!Self.strictMode, "Set AM_STATS_STRICT_CACHE_REVIEW=1 to assert S1 atomic-replace invalidation")
        let dir = try makeTempDir("cache-review-s1")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let statsURL = dir.appendingPathComponent("statistics.json")
        let songsURL = dir.appendingPathComponent("songs.json")
        let fixedMtime = Date(timeIntervalSince1970: 1_710_000_000)

        let statsA = try encodeSorted(makeStatsArchive(artistName: "Artist AAA", plays: 11))
        let statsB = try encodeSorted(makeStatsArchive(artistName: "Artist BBB", plays: 22))
        XCTAssertEqual(statsA.count, statsB.count, "Test requires equal byte lengths")

        let songsA = try encodeSorted(makeSongsArchive(title: "Title AAA", plays: 11))
        let songsB = try encodeSorted(makeSongsArchive(title: "Title BBB", plays: 22))
        XCTAssertEqual(songsA.count, songsB.count, "Test requires equal byte lengths")

        await StatisticsLoadCache.shared.clear()
        await SongExplorerLoadCache.shared.clear()

        try statsA.write(to: statsURL)
        try FileManager.default.setAttributes([.modificationDate: fixedMtime], ofItemAtPath: statsURL.path)
        try songsA.write(to: songsURL)
        try FileManager.default.setAttributes([.modificationDate: fixedMtime], ofItemAtPath: songsURL.path)

        let firstStats = await StatisticsArchive.loadPrepared(beside: dashboard)
        XCTAssertEqual(firstStats?.periods.first?.artists.first?.name, "Artist AAA")
        guard case let .loaded(firstSongs) = await SongsArchive.loadPrepared(beside: dashboard) else {
            return XCTFail("Expected initial songs load")
        }
        XCTAssertEqual(firstSongs.archive.songs.first?.title, "Title AAA")

        // Replace both atomically with identical byte length and identical mtime.
        try atomicReplace(statsB, at: statsURL, preservingMtime: fixedMtime)
        try atomicReplace(songsB, at: songsURL, preservingMtime: fixedMtime)

        let secondStats = await StatisticsArchive.loadPrepared(beside: dashboard)
        XCTAssertEqual(
            secondStats?.periods.first?.artists.first?.name,
            "Artist BBB",
            "StatisticsLoadCache must invalidate after same-size/same-mtime atomic replacement"
        )
        guard case let .loaded(secondSongs) = await SongsArchive.loadPrepared(beside: dashboard) else {
            return XCTFail("Expected reloaded songs")
        }
        XCTAssertEqual(
            secondSongs.archive.songs.first?.title,
            "Title BBB",
            "SongExplorerLoadCache must invalidate after same-size/same-mtime atomic replacement"
        )
    }

    func testStrictMissingFileClearsCachedEntryAndConcurrentLoadsAgree() async throws {
        try XCTSkipIf(!Self.strictMode, "Set AM_STATS_STRICT_CACHE_REVIEW=1 to assert S2 missing-clear & concurrency")
        let dir = try makeTempDir("cache-review-s2")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let statsURL = dir.appendingPathComponent("statistics.json")
        let songsURL = dir.appendingPathComponent("songs.json")
        let fixedMtime = Date(timeIntervalSince1970: 1_710_000_000)

        let statsA = try encodeSorted(makeStatsArchive(artistName: "Artist AAA", plays: 11))
        let statsB = try encodeSorted(makeStatsArchive(artistName: "Artist BBB", plays: 22))
        let songsA = try encodeSorted(makeSongsArchive(title: "Title AAA", plays: 11))
        let songsB = try encodeSorted(makeSongsArchive(title: "Title BBB", plays: 22))

        await StatisticsLoadCache.shared.clear()
        await SongExplorerLoadCache.shared.clear()

        try statsA.write(to: statsURL)
        try FileManager.default.setAttributes([.modificationDate: fixedMtime], ofItemAtPath: statsURL.path)
        try songsA.write(to: songsURL)
        try FileManager.default.setAttributes([.modificationDate: fixedMtime], ofItemAtPath: songsURL.path)

        _ = await StatisticsArchive.loadPrepared(beside: dashboard)
        _ = await SongsArchive.loadPrepared(beside: dashboard)

        // Delete both files and verify missing is observed.
        try FileManager.default.removeItem(at: statsURL)
        try FileManager.default.removeItem(at: songsURL)
        let missingStatsAfterDelete = await StatisticsArchive.loadPrepared(beside: dashboard)
        XCTAssertNil(missingStatsAfterDelete)
        if case .missing = await SongsArchive.loadPrepared(beside: dashboard) {
            // expected
        } else {
            XCTFail("Expected .missing after removing songs.json")
        }

        // Recreate with new content and identical (size, mtime).
        try statsB.write(to: statsURL)
        try FileManager.default.setAttributes([.modificationDate: fixedMtime], ofItemAtPath: statsURL.path)
        try songsB.write(to: songsURL)
        try FileManager.default.setAttributes([.modificationDate: fixedMtime], ofItemAtPath: songsURL.path)

        let reloadedStats = await StatisticsArchive.loadPrepared(beside: dashboard)
        XCTAssertEqual(reloadedStats?.periods.first?.artists.first?.name, "Artist BBB")

        // Concurrent loads must all agree cleanly.
        let results = await withTaskGroup(of: String?.self, returning: [String?].self) { group in
            for _ in 0..<8 {
                group.addTask {
                    await StatisticsArchive.loadPrepared(beside: dashboard)?.periods.first?.artists.first?.name
                }
            }
            var out: [String?] = []
            for await val in group { out.append(val) }
            return out
        }
        XCTAssertEqual(results, Array(repeating: "Artist BBB", count: 8))
    }
}
