import AppKit
import XCTest
@testable import ListeningHistory

/// Synthetic-only cache parity, invalidation, corruption, cancellation and
/// bounded-memory coverage for Statistics and SongExplorer.
final class StatisticsSongCacheTests: XCTestCase {
    private func makeDir(_ tag: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(tag)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }


    private func syntheticSongs(count: Int) -> SongsArchive {
        var songs: [SongRecord] = []
        for i in 0..<count {
            let id = String(format: "s-%05d", i)
            let title: String
            if i % 17 == 0 { title = "Café \(id)" }
            else if i % 13 == 0 { title = "The Same Title" }
            else { title = "Track \(id)" }
            let artist: String? = i % 3 == 0 ? nil : "Artist \(String(format: "%03d", i % 41))"
            let monthCount = 1 + (i % 5)
            var months: [SongMonth] = []
            for m in 0..<monthCount {
                months.append(SongMonth(
                    month: String(format: "2024-%02d", m + 1),
                    plays: (i * 7 + m * 3) % 23,
                    skips: (i + m) % 5,
                    milliseconds: Int64(((i * 13 + m * 101) % 97) * 1_000)
                ))
            }
            songs.append(SongRecord(id: id, title: title, artist: artist, months: months))
        }
        return SongsArchive(schemaVersion: 2, through: "2024-12-31", songs: songs)
    }

    private func naiveSongResults(_ songs: [SongRecord], query: String, sort: SongSort) -> [SongRecord] {
        let tokens = SongsPresentation.tokens(for: query)
        let matches: [SongRecord]
        if tokens.isEmpty {
            matches = songs
        } else {
            matches = songs.filter { song in
                let title = SongsPresentation.fold(song.title)
                let artist = song.displayArtist.map(SongsPresentation.fold) ?? ""
                return tokens.allSatisfy { title.contains($0) || artist.contains($0) }
            }
        }
        return SongsPresentation.sort(matches, by: sort)
    }

    func testSongPreparedResultsMatchNaiveReferenceAcrossQueryAndSortInteractions() throws {
        let archive = syntheticSongs(count: 300)
        let raw = try XCTUnwrap(SongsArchive.normalized(archive))
        let prepared = try XCTUnwrap(SongExplorerPreparedData.build(from: archive))
        let queries = ["", "   ", "cafe", "CAFÉ", "artist 007", "track s-000", "the same", "zzzz", "  artist   00 "]

        for sort in SongSort.allCases {
            for query in queries {
                let expected = naiveSongResults(raw.songs, query: query, sort: sort)
                let actual = prepared.results(query: query, sort: sort)
                XCTAssertEqual(actual.map(\.id), expected.map(\.id), "query=\(query) sort=\(sort)")
                XCTAssertEqual(actual, expected)
            }
        }

        // Index used by the synchronous initializer shares the same parity contract.
        let index = SongExplorerIndex(raw.songs)
        for sort in SongSort.allCases {
            XCTAssertEqual(
                index.results(query: "artist 003", sort: sort).map(\.id),
                naiveSongResults(raw.songs, query: "artist 003", sort: sort).map(\.id)
            )
        }

        // Reusing prepared rows across repeated interactions stays stable.
        let first = prepared.results(query: "track", sort: .plays).map(\.id)
        _ = prepared.results(query: "cafe", sort: .time)
        _ = prepared.results(query: "", sort: .skips)
        let repeated = prepared.results(query: "track", sort: .plays).map(\.id)
        XCTAssertEqual(first, repeated)
    }

    func testSongCacheColdWarmAtomicInvalidationCorruptMissingAndBounded() async throws {
        let dir = try makeDir("song-cache")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        let dashboard = dbURL.path
        let firstArchive = syntheticSongs(count: 120)
        let firstThrough = try XCTUnwrap(firstArchive.through)
        try DuckDBTestFixture.writeDashboardDatabase(to: dbURL, endDate: firstThrough, rows: [], songs: (through: firstThrough, records: firstArchive.songs))

        await SongExplorerLoadCache.shared.clear()
        let coldStart = CFAbsoluteTimeGetCurrent()
        let cold = await SongsArchive.loadPrepared(beside: dashboard)
        let coldMs = (CFAbsoluteTimeGetCurrent() - coldStart) * 1000
        guard case let .loaded(coldData) = cold else { return XCTFail("cold load failed") }
        XCTAssertEqual(coldData.archive.songs.count, 120)
        let cachedCount = await SongExplorerLoadCache.shared.cachedEntryCount
        XCTAssertEqual(cachedCount, 1)

        let warmStart = CFAbsoluteTimeGetCurrent()
        let warm = await SongsArchive.loadPrepared(beside: dashboard)
        let warmMs = (CFAbsoluteTimeGetCurrent() - warmStart) * 1000
        guard case let .loaded(warmData) = warm else { return XCTFail("warm load failed") }
        XCTAssertEqual(warmData.results(query: "cafe", sort: .time).map(\.id),
                       coldData.results(query: "cafe", sort: .time).map(\.id))
        XCTAssertLessThan(warmMs, max(20, coldMs), "warm cache should avoid reload \(warmMs)ms vs \(coldMs)ms")
        print(String(format: "SongExplorer synthetic 120 songs: cold=%.2fms warm=%.4fms", coldMs, warmMs))

        var changed = firstArchive
        changed = SongsArchive(schemaVersion: 2, through: changed.through, songs: changed.songs.enumerated().map { index, song in
            if index == 0 {
                let months = song.months.map { month in
                    SongMonth(month: month.month, plays: month.plays + 1, skips: month.skips, milliseconds: month.milliseconds)
                }
                return SongRecord(id: song.id, title: song.title, artist: song.artist, months: months)
            }
            return song
        })
        let changedThrough = try XCTUnwrap(changed.through)
        try DuckDBTestFixture.writeDashboardDatabase(to: dbURL, endDate: changedThrough, rows: [], songs: (through: changedThrough, records: changed.songs))

        let replaced = await SongsArchive.loadPrepared(beside: dashboard)
        guard case let .loaded(replacedData) = replaced else { return XCTFail("replacement load failed") }
        let originalFirst = try XCTUnwrap(firstArchive.songs.first)
        let changedFirst = try XCTUnwrap(changed.songs.first)
        let replacedSong = try XCTUnwrap(replacedData.archive.songs.first { $0.title == originalFirst.title })
        XCTAssertEqual(replacedSong.months[0].plays, changedFirst.months[0].plays)
        XCTAssertEqual(replacedSong.months[0].plays, originalFirst.months[0].plays + 1)

        // Missing file returns missing and clears cache.
        try FileManager.default.removeItem(at: dbURL)
        let missing = await SongsArchive.loadPrepared(beside: dashboard)
        if case .missing = missing {} else { XCTFail("expected missing") }
        let afterMissing = await SongExplorerLoadCache.shared.cachedEntryCount
        XCTAssertEqual(afterMissing, 0)

        // Recovery loads fresh data after missing state.
        try DuckDBTestFixture.writeDashboardDatabase(to: dbURL, endDate: changedThrough, rows: [], songs: (through: changedThrough, records: changed.songs))
        let recovered = await SongsArchive.loadPrepared(beside: dashboard)
        guard case let .loaded(recoveredData) = recovered else { return XCTFail("recovery load failed") }
        XCTAssertEqual(recoveredData.archive.songs.count, 120)

        // Single-entry cache remains bounded when alternating between files.
        let otherDir = try makeDir("song-cache-other")
        defer { try? FileManager.default.removeItem(at: otherDir) }
        let otherDB = otherDir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        let otherSongs = syntheticSongs(count: 30)
        let otherThrough = try XCTUnwrap(otherSongs.through)
        try DuckDBTestFixture.writeDashboardDatabase(to: otherDB, endDate: otherThrough, rows: [], songs: (through: otherThrough, records: otherSongs.songs))
        _ = await SongsArchive.loadPrepared(beside: otherDB.path)
        let bounded = await SongExplorerLoadCache.shared.cachedEntryCount
        XCTAssertEqual(bounded, 1)
        let back = await SongsArchive.loadPrepared(beside: dashboard)
        guard case let .loaded(backData) = back else { return XCTFail("alternating load failed") }
        XCTAssertEqual(backData.archive.songs.count, 120)
    }

    func testSongCancellationDoesNotPoisonCacheAndStaleEntryIsReplaced() async throws {
        let dir = try makeDir("song-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        let dashboard = dbURL.path
        let initial = syntheticSongs(count: 1_500)
        let initialThrough = try XCTUnwrap(initial.through)
        try DuckDBTestFixture.writeDashboardDatabase(to: dbURL, endDate: initialThrough, rows: [], songs: (through: initialThrough, records: initial.songs))

        await SongExplorerLoadCache.shared.clear()
        let gate = AsyncTestGate()
        gate.arm()
        let cancelledTask = Task { () -> SongExplorerLoadResult in
            await gate.wait()
            return await SongsArchive.loadPrepared(beside: dashboard)
        }
        cancelledTask.cancel()
        gate.release()
        let cancelled = await cancelledTask.value
        guard case .cancelled = cancelled else {
            return XCTFail("cancelled load should report cancellation")
        }
        let count = await SongExplorerLoadCache.shared.cachedEntryCount
        XCTAssertEqual(count, 0, "cancelled load must not populate the cache")

        let loaded = await SongsArchive.loadPrepared(beside: dashboard)
        guard case let .loaded(first) = loaded else { return XCTFail("load after cancel failed") }

        // Replace while cache is warm, then verify the new value is served (no stale hit).
        let base = syntheticSongs(count: 20)
        let changed = SongsArchive(schemaVersion: 2, through: base.through, songs: base.songs.enumerated().map { index, song in
            index == 0 ? SongRecord(id: song.id, title: "Changed Title", artist: song.artist, months: song.months) : song
        })
        let changedThrough = try XCTUnwrap(changed.through)
        try DuckDBTestFixture.writeDashboardDatabase(to: dbURL, endDate: changedThrough, rows: [], songs: (through: changedThrough, records: changed.songs))
        let second = await SongsArchive.loadPrepared(beside: dashboard)
        guard case let .loaded(secondData) = second else { return XCTFail("second load failed") }
        XCTAssertEqual(secondData.archive.songs.count, 20)
        let updatedSong = try XCTUnwrap(secondData.archive.songs.first { $0.title == "Changed Title" })
        XCTAssertEqual(updatedSong.id, "track:1")
        XCTAssertFalse(secondData.archive.songs.contains { $0.title == base.songs[0].title })
        XCTAssertNotEqual(updatedSong.title, first.archive.songs.first { $0.id == "track:1" }?.title)
    }


    private func syntheticStatistics(periods: Int = 6, ranks: Int = 100) -> StatisticsArchive {
        let periodCount = min(12, max(1, periods))
        var periodList: [StatisticsPeriod] = []
        var artists: [StatisticsRank] = []
        var songs: [StatisticsRank] = []
        for i in 0..<ranks {
            let suffix = String(format: "%03d", i)
            let title = i % 11 == 0 ? "Café \(suffix)" : (i % 7 == 0 ? "Same Name" : "Song \(suffix)")
            artists.append(StatisticsRank(name: "Artist \(suffix)", plays: (i * 37) % 101, skips: (i * 11) % 17,
                                          milliseconds: Int64((i * 97) % 1_000) * 1_000))
            songs.append(StatisticsRank(name: title, plays: (i * 29) % 89, skips: (i * 5) % 13,
                                        milliseconds: Int64((i * 71) % 900) * 1_000))
        }
        for p in 0..<periodCount {
            let key = p == 0 ? "all" : String(format: "2024-%02d", min(12, p))
            let first = p == 0 ? "2023-01-01" : String(format: "2024-%02d-01", min(12, p))
            let last = p == 0 ? "2024-12-31" : String(format: "2024-%02d-28", min(12, p))
            periodList.append(StatisticsPeriod(
                key: key, firstDay: first, lastDay: last,
                plays: 1_000 + p, skips: 10 + p, milliseconds: Int64(1_000_000 + p * 1_000), activeDays: 10 + p,
                artists: Array(artists.prefix(max(1, ranks - p))), songs: Array(songs.prefix(max(1, ranks - p)))
            ))
        }
        return StatisticsArchive(schemaVersion: 1, through: "2024-12-31", periods: periodList)
    }

    func testStatisticsCacheColdWarmParityAtomicInvalidationCorruptMissingAndBounded() async throws {
        let dir = try makeDir("stats-cache")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent(ListeningDatabaseLocation.fileName).path
        let statsURL = dir.appendingPathComponent("statistics.json")
        let firstArchive = syntheticStatistics(periods: 4, ranks: 30)
        try StatisticsTestSupport.write(firstArchive, to: dir)

        await StatisticsLoadCache.shared.clear()
        let coldStart = CFAbsoluteTimeGetCurrent()
        let cold = await StatisticsArchive.loadPrepared(beside: dashboard)
        let coldMs = (CFAbsoluteTimeGetCurrent() - coldStart) * 1000
        let coldArchive = try XCTUnwrap(cold)
        XCTAssertEqual(coldArchive.periods.map(\.key), ["all", "2024-01", "2024-02", "2024-03"])
        let countOne = await StatisticsLoadCache.shared.cachedEntryCount
        XCTAssertEqual(countOne, 1)

        let warmStart = CFAbsoluteTimeGetCurrent()
        let warm = await StatisticsArchive.loadPrepared(beside: dashboard)
        let warmMs = (CFAbsoluteTimeGetCurrent() - warmStart) * 1000
        XCTAssertEqual(try XCTUnwrap(warm), coldArchive)
        XCTAssertLessThan(warmMs, max(20, coldMs), "warm cache should be fast \(warmMs)ms vs \(coldMs)ms")

        let changedPeriods = firstArchive.periods.enumerated().map { index, period in
            StatisticsPeriod(key: period.key, firstDay: period.firstDay, lastDay: period.lastDay,
                             plays: period.plays + (index == 0 ? 1 : 0), skips: period.skips,
                             milliseconds: period.milliseconds, activeDays: period.activeDays,
                             artists: period.artists, songs: period.songs)
        }
        let changed = StatisticsArchive(schemaVersion: 1, through: firstArchive.through, periods: changedPeriods)
        try StatisticsTestSupport.write(changed, to: dir)

        let replacedValue = await StatisticsArchive.loadPrepared(beside: dashboard)
        let replaced = try XCTUnwrap(replacedValue)
        XCTAssertEqual(replaced.periods[0].plays, firstArchive.periods[0].plays + 1)

        try Data("[]".utf8).write(to: statsURL, options: .atomic)
        let corrupt = await StatisticsArchive.loadPrepared(beside: dashboard)
        XCTAssertNil(corrupt)
        let afterCorrupt = await StatisticsLoadCache.shared.cachedEntryCount
        XCTAssertEqual(afterCorrupt, 0)

        try FileManager.default.removeItem(at: statsURL)
        let missing = await StatisticsArchive.loadPrepared(beside: dashboard)
        XCTAssertNil(missing)
        let afterMissing = await StatisticsLoadCache.shared.cachedEntryCount
        XCTAssertEqual(afterMissing, 0)

        try StatisticsTestSupport.write(changed, to: dir)
        let recoveredValue = await StatisticsArchive.loadPrepared(beside: dashboard)
        let recovered = try XCTUnwrap(recoveredValue)
        XCTAssertEqual(recovered.periods[0].plays, changed.periods[0].plays)
        let bounded = await StatisticsLoadCache.shared.cachedEntryCount
        XCTAssertEqual(bounded, 1)
    }

    func testStatisticsRejectsMalformedSignedPeriodKeys() {
        func normalized(key: String, first: String, last: String) -> StatisticsArchive? {
            let period = StatisticsPeriod(
                key: key, firstDay: first, lastDay: last,
                plays: 1, skips: 0, milliseconds: 1_000, activeDays: 1,
                artists: [], songs: []
            )
            return StatisticsArchive.normalized(StatisticsArchive(
                schemaVersion: 1, through: "2024-03-15", periods: [period]
            ))
        }
        XCTAssertNotNil(normalized(key: "2024-03", first: "2024-03-01", last: "2024-03-15"))
        XCTAssertNotNil(normalized(key: "2024", first: "2024-01-01", last: "2024-03-15"))
        XCTAssertNil(normalized(key: "2024-+3", first: "2024-03-01", last: "2024-03-15"))
        XCTAssertNil(normalized(key: "2024- 3", first: "2024-03-01", last: "2024-03-15"))
        XCTAssertNil(normalized(key: "2024-3", first: "2024-03-01", last: "2024-03-15"))
        XCTAssertNil(normalized(key: "+024", first: "2024-01-01", last: "2024-03-15"))
        XCTAssertNil(normalized(key: "2024", first: "2023-01-01", last: "2023-12-31"))
    }

    func testStatisticsCancellationAndStaleCacheInvalidation() async throws {
        let dir = try makeDir("stats-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent(ListeningDatabaseLocation.fileName).path
        let firstArchive = syntheticStatistics(periods: 12, ranks: 100)
        try StatisticsTestSupport.write(firstArchive, to: dir)

        await StatisticsLoadCache.shared.clear()
        let gate = AsyncTestGate()
        gate.arm()
        let cancelledTask = Task { () -> StatisticsArchive? in
            await gate.wait()
            return await StatisticsArchive.loadPrepared(beside: dashboard)
        }
        cancelledTask.cancel()
        gate.release()
        let cancelled = await cancelledTask.value
        XCTAssertNil(cancelled)
        let count = await StatisticsLoadCache.shared.cachedEntryCount
        XCTAssertEqual(count, 0, "cancelled load must not populate the cache")

        let firstValue = await StatisticsArchive.loadPrepared(beside: dashboard)
        let first = try XCTUnwrap(firstValue)
        XCTAssertEqual(first.periods[0].plays, firstArchive.periods[0].plays)
        let changed = syntheticStatistics(periods: 2, ranks: 5)
        try StatisticsTestSupport.write(changed, to: dir)
        let secondValue = await StatisticsArchive.loadPrepared(beside: dashboard)
        let second = try XCTUnwrap(secondValue)
        XCTAssertEqual(second.periods.count, 2)
        XCTAssertNotEqual(second, first)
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
            schemaVersion: 2,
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


    func testStatisticsAndSongsColdWarmParityAndCorruptionFallback() async throws {
        let dir = try makeDir("cache-review-stats")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        let dashboard = dbURL.path
        let statsURL = dir.appendingPathComponent("statistics.json")

        await StatisticsLoadCache.shared.clear()
        await SongExplorerLoadCache.shared.clear()

        // Missing files fall back cleanly.
        let missingStats = await StatisticsArchive.loadPrepared(beside: dashboard)
        XCTAssertNil(missingStats)
        if case .missing = await SongsArchive.loadPrepared(beside: dashboard) {
        } else {
            XCTFail("Expected .missing for absent listening.duckdb")
        }

        // Write valid archives and confirm cold/warm exact parity.
        let stats = makeStatsArchive(artistName: "Artist Alpha", plays: 10)
        let songs = makeSongsArchive(title: "Title Alpha", plays: 10)
        let songsThrough = try XCTUnwrap(songs.through)
        try encodeSorted(stats).write(to: statsURL)
        try DuckDBTestFixture.writeV2Database(
            to: dbURL,
            activityRows: [
                V2ActivityRow(date: songsThrough, artist: "Synth Artist", title: "Title Alpha", milliseconds: 180_000, trackID: 1)
            ],
            countRows: [
                V2DailyCountRow(sourceDay: songsThrough, localDay: songsThrough, artist: "Synth Artist", title: "Title Alpha", plays: 10, skips: 0, trackID: 1)
            ]
        )

        let statsCold = await StatisticsArchive.loadPrepared(beside: dashboard)
        let statsWarm = await StatisticsArchive.loadPrepared(beside: dashboard)
        XCTAssertEqual(statsCold, stats)
        XCTAssertEqual(statsWarm, stats)

        guard case let .loaded(songsCold) = await SongsArchive.loadPrepared(beside: dashboard),
              case let .loaded(songsWarm) = await SongsArchive.loadPrepared(beside: dashboard) else {
            return XCTFail("Expected loaded SongsArchive on cold and warm loads")
        }
        let expectedSongs = SongsArchive(
            schemaVersion: 2,
            through: songsThrough,
            songs: [
                SongRecord(
                    id: "track:1",
                    title: "Title Alpha",
                    artist: "Synth Artist",
                    months: [SongMonth(month: "2024-03", plays: 10, skips: 0, milliseconds: 180_000)],
                    identityStatus: "standalone",
                    metadataSource: "v2",
                    standaloneTrackID: 1
                )
            ]
        )
        XCTAssertEqual(songsCold.archive, expectedSongs)
        XCTAssertEqual(songsWarm.archive, expectedSongs)

        // Corrupt JSON at a newer timestamp must fall back cleanly instead of throwing or serving stale.
        let future = Date().addingTimeInterval(10)
        try atomicReplace(Data("{corrupt".utf8), at: statsURL, preservingMtime: future)
        let corruptStats = await StatisticsArchive.loadPrepared(beside: dashboard)
        XCTAssertNil(corruptStats)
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


}
