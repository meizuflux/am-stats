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

    private func atomicReplace(_ data: Data, at url: URL, preserveModificationDate: Date? = nil) throws {
        try data.write(to: url, options: .atomic)
        if let preserveModificationDate {
            try FileManager.default.setAttributes([.modificationDate: preserveModificationDate], ofItemAtPath: url.path)
        }
    }

    // MARK: - Song explorer cache and model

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
        return SongsArchive(schemaVersion: 1, through: "2024-12-31", songs: songs)
    }

    /// Reference implementation of the previous fold/filter/sort behaviour.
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
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        try Data("{}".utf8).write(to: dir.appendingPathComponent("dashboard.json"))
        let songsURL = dir.appendingPathComponent("songs.json")
        let firstArchive = syntheticSongs(count: 120)
        try SongTestSupport.write(firstArchive, to: dir)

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

        // Atomic replacement with identical byte size and restored mtime must still invalidate (inode changes).
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var changed = firstArchive
        changed = SongsArchive(schemaVersion: 1, through: changed.through, songs: changed.songs.enumerated().map { index, song in
            if index == 0 {
                let months = song.months.map { month in
                    SongMonth(month: month.month, plays: month.plays + 1, skips: month.skips, milliseconds: month.milliseconds)
                }
                return SongRecord(id: song.id, title: song.title, artist: song.artist, months: months)
            }
            return song
        })
        let oldData = try encoder.encode(firstArchive)
        let newData = try encoder.encode(changed)
        XCTAssertEqual(oldData.count, newData.count, "test requires identical replacement byte size")
        let oldDate = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: songsURL.path)[.modificationDate] as? Date)
        try atomicReplace(newData, at: songsURL, preserveModificationDate: oldDate)

        let replaced = await SongsArchive.loadPrepared(beside: dashboard)
        guard case let .loaded(replacedData) = replaced else { return XCTFail("replacement load failed") }
        XCTAssertEqual(replacedData.archive.songs[0].months[0].plays, changed.songs[0].months[0].plays)
        XCTAssertEqual(replacedData.archive.songs[0].months[0].plays, firstArchive.songs[0].months[0].plays + 1)

        // Corrupt file returns invalid and clears the retained entry.
        try Data("{not json".utf8).write(to: songsURL, options: .atomic)
        let corrupt = await SongsArchive.loadPrepared(beside: dashboard)
        if case .invalid = corrupt {} else { XCTFail("expected invalid") }
        let afterCorrupt = await SongExplorerLoadCache.shared.cachedEntryCount
        XCTAssertEqual(afterCorrupt, 0)

        // Missing file returns missing and clears cache.
        try FileManager.default.removeItem(at: songsURL)
        let missing = await SongsArchive.loadPrepared(beside: dashboard)
        if case .missing = missing {} else { XCTFail("expected missing") }
        let afterMissing = await SongExplorerLoadCache.shared.cachedEntryCount
        XCTAssertEqual(afterMissing, 0)

        // Recovery loads fresh data after missing/corrupt states.
        try SongTestSupport.write(changed, to: dir)
        let recovered = await SongsArchive.loadPrepared(beside: dashboard)
        guard case let .loaded(recoveredData) = recovered else { return XCTFail("recovery load failed") }
        XCTAssertEqual(recoveredData.archive.songs.count, 120)

        // Single-entry cache remains bounded when alternating between files.
        let otherDir = try makeDir("song-cache-other")
        defer { try? FileManager.default.removeItem(at: otherDir) }
        try Data("{}".utf8).write(to: otherDir.appendingPathComponent("dashboard.json"))
        try SongTestSupport.write(syntheticSongs(count: 30), to: otherDir)
        _ = await SongsArchive.loadPrepared(beside: otherDir.appendingPathComponent("dashboard.json").path)
        let bounded = await SongExplorerLoadCache.shared.cachedEntryCount
        XCTAssertEqual(bounded, 1)
        let back = await SongsArchive.loadPrepared(beside: dashboard)
        guard case let .loaded(backData) = back else { return XCTFail("alternating load failed") }
        XCTAssertEqual(backData.archive.songs.count, 120)
    }

    func testSongCancellationDoesNotPoisonCacheAndStaleEntryIsReplaced() async throws {
        let dir = try makeDir("song-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        try Data("{}".utf8).write(to: dir.appendingPathComponent("dashboard.json"))
        try SongTestSupport.write(syntheticSongs(count: 1_500), to: dir)

        await SongExplorerLoadCache.shared.clear()
        let cancelledTask = Task { () -> SongExplorerLoadResult in
            await SongsArchive.loadPrepared(beside: dashboard)
        }
        cancelledTask.cancel()
        let cancelled = await cancelledTask.value
        if case .cancelled = cancelled {
            let count = await SongExplorerLoadCache.shared.cachedEntryCount
            XCTAssertEqual(count, 0, "cancelled load must not populate the cache")
        }

        let loaded = await SongsArchive.loadPrepared(beside: dashboard)
        guard case let .loaded(first) = loaded else { return XCTFail("load after cancel failed") }

        // Replace while cache is warm, then verify the new value is served (no stale hit).
        let base = syntheticSongs(count: 20)
        let changed = SongsArchive(schemaVersion: 1, through: base.through, songs: base.songs.enumerated().map { index, song in
            index == 0 ? SongRecord(id: song.id, title: "Changed Title", artist: song.artist, months: song.months) : song
        })
        try SongTestSupport.write(changed, to: dir)
        let second = await SongsArchive.loadPrepared(beside: dashboard)
        guard case let .loaded(secondData) = second else { return XCTFail("second load failed") }
        XCTAssertEqual(secondData.archive.songs.count, 20)
        XCTAssertEqual(secondData.archive.songs.first?.title, "Changed Title")
        XCTAssertNotEqual(secondData.archive.songs.first?.title, first.archive.songs.first?.title)
    }

    // MARK: - Statistics cache and views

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

    @MainActor
    func testStatisticsViewReusesSortedRankingsAndRowViewsAcrossInteractions() throws {
        let archive = syntheticStatistics(periods: 5, ranks: 100)
        let view = StatisticsView(archive: archive, sourcePath: "/tmp/dashboard.json")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()

        // Progressive disclosure starts collapsed at top 20 per card; expanding shows all 100.
        XCTAssertEqual(view.artistsCard.rows.count, 20)
        XCTAssertEqual(view.songsCard.rows.count, 20)
        view.setArtistsExpanded(true)
        view.setSongsExpanded(true)
        XCTAssertEqual(view.artistsCard.rows.count, 100)
        XCTAssertEqual(view.songsCard.rows.count, 100)
        XCTAssertLessThanOrEqual(view.artistsCard.rowViewCreationCount, 100)
        let firstArtistRow = view.artistsCard.rows[0]
        let firstSongRow = view.songsCard.rows[0]
        var seenRows = Set<ObjectIdentifier>()

        for periodKey in view.periodKeys {
            view.selectPeriod(key: periodKey)
            view.setArtistsExpanded(true)
            view.setSongsExpanded(true)
            for sort in StatisticsSort.allCases {
                view.setSort(sort)
                for query in ["", "same", "song 0", "café", "artist 1"] {
                    view.setSearchQuery(query)
                    let period = try XCTUnwrap(view.periods.first { $0.key == periodKey })
                    let expectedArtists = StatisticsPresentation.sort(period.artists, by: sort)
                        .filter { query.isEmpty || $0.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil }
                    let expectedSongs = StatisticsPresentation.sort(period.songs, by: sort)
                        .filter { query.isEmpty || $0.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil }
                    XCTAssertEqual(view.displayedArtists.map(\.name), expectedArtists.map(\.name), "period=\(periodKey) sort=\(sort) query=\(query)")
                    XCTAssertEqual(view.displayedSongs.map(\.name), expectedSongs.map(\.name), "period=\(periodKey) sort=\(sort) query=\(query)")
                    XCTAssertEqual(view.artistsCard.rows.count, expectedArtists.count)
                    XCTAssertEqual(view.songsCard.rows.count, expectedSongs.count)
                    for row in view.artistsCard.rows { seenRows.insert(ObjectIdentifier(row)) }
                    for row in view.songsCard.rows { seenRows.insert(ObjectIdentifier(row)) }
                    XCTAssertLessThanOrEqual(view.artistsCard.rows.count + view.artistsCard.pooledRowCount, 100)
                    XCTAssertLessThanOrEqual(view.songsCard.rows.count + view.songsCard.pooledRowCount, 100)
                    XCTAssertLessThanOrEqual(view.artistsCard.rowViewCreationCount, 100)
                    XCTAssertLessThanOrEqual(view.songsCard.rowViewCreationCount, 100)
                }
            }
        }
        view.clearSearch()
        view.setSort(.plays)
        view.selectPeriod(key: "all")
        view.setArtistsExpanded(true)
        view.setSongsExpanded(true)
        XCTAssertTrue(view.artistsCard.rows.contains { $0 === firstArtistRow }, "existing row views should be reused in place")
        XCTAssertTrue(view.songsCard.rows.contains { $0 === firstSongRow }, "existing row views should be reused in place")
        XCTAssertLessThanOrEqual(seenRows.count, 200, "at most 100 row views per card")
        XCTAssertGreaterThan(view.cachedRankingPeriodCount, 0)
        XCTAssertLessThanOrEqual(view.cachedRankingPeriodCount, view.periods.count)
        XCTAssertEqual(view.artistsCard.rowViewCreationCount, 100)
        XCTAssertEqual(view.songsCard.rowViewCreationCount, 100)
    }

    func testStatisticsCacheColdWarmParityAtomicInvalidationCorruptMissingAndBounded() async throws {
        let dir = try makeDir("stats-cache")
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("{}".utf8).write(to: dir.appendingPathComponent("dashboard.json"))
        let dashboard = dir.appendingPathComponent("dashboard.json").path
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

        // Atomic replacement with identical byte size and restored mtime invalidates via inode.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let changedPeriods = firstArchive.periods.enumerated().map { index, period in
            StatisticsPeriod(key: period.key, firstDay: period.firstDay, lastDay: period.lastDay,
                             plays: period.plays + (index == 0 ? 1 : 0), skips: period.skips,
                             milliseconds: period.milliseconds, activeDays: period.activeDays,
                             artists: period.artists, songs: period.songs)
        }
        let changed = StatisticsArchive(schemaVersion: 1, through: firstArchive.through, periods: changedPeriods)
        let oldData = try encoder.encode(firstArchive)
        let newData = try encoder.encode(changed)
        XCTAssertEqual(oldData.count, newData.count, "test requires identical replacement byte size")
        let oldDate = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: statsURL.path)[.modificationDate] as? Date)
        try atomicReplace(newData, at: statsURL, preserveModificationDate: oldDate)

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
        try Data("{}".utf8).write(to: dir.appendingPathComponent("dashboard.json"))
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let firstArchive = syntheticStatistics(periods: 12, ranks: 100)
        try StatisticsTestSupport.write(firstArchive, to: dir)

        await StatisticsLoadCache.shared.clear()
        let cancelledTask = Task { () -> StatisticsArchive? in
            await StatisticsArchive.loadPrepared(beside: dashboard)
        }
        cancelledTask.cancel()
        let cancelled = await cancelledTask.value
        if cancelled == nil {
            let count = await StatisticsLoadCache.shared.cachedEntryCount
            XCTAssertEqual(count, 0, "cancelled load must not populate the cache")
        }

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

    private static var strictMode: Bool {
        ProcessInfo.processInfo.environment["AM_STATS_STRICT_CACHE_REVIEW"] == "1"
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


    func testStatisticsAndSongsColdWarmParityAndCorruptionFallback() async throws {
        let dir = try makeDir("cache-review-stats")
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


    func testStrictSameSizeSameMtimeAtomicReplacementInvalidatesCaches() async throws {
        try XCTSkipIf(!Self.strictMode, "Set AM_STATS_STRICT_CACHE_REVIEW=1 to assert S1 atomic-replace invalidation")
        let dir = try makeDir("cache-review-s1")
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
        let dir = try makeDir("cache-review-s2")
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
