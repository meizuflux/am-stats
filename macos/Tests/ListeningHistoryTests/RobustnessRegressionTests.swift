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

    @MainActor
    private func allSubviews(_ root: NSView) -> [NSView] {
        root.subviews + root.subviews.flatMap { allSubviews($0) }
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

    private func validReplayPeriod(
        milliseconds: Int64 = 1000,
        plays: Int = 1,
        skips: Int = 0,
        activeDays: Int = 1,
        artistCount: Int = 1,
        songCount: Int = 1,
        streakDays: Int = 1,
        artistMilliseconds: Int64 = 500,
        artistPlays: Int? = 1,
        dailyMilliseconds: Int64 = 1000,
        dailyPlays: Int = 1,
        genreMilliseconds: Int64 = 200,
        lastDay: String = "2024-03-15"
    ) -> ReplayPeriod {
        ReplayPeriod(
            key: "2024-03",
            firstDay: "2024-03-01",
            lastDay: lastDay,
            partial: true,
            milliseconds: milliseconds,
            plays: plays,
            skips: skips,
            activeDays: activeDays,
            artistCount: artistCount,
            songCount: songCount,
            streakDays: streakDays,
            streakStart: lastDay,
            streakEnd: lastDay,
            artists: [ReplayRank(name: "Artist", milliseconds: artistMilliseconds, plays: artistPlays)],
            songs: [ReplayRank(name: "Song", milliseconds: 500, plays: 1)],
            albums: [ReplayRank(name: "Album", milliseconds: 500, plays: nil)],
            genres: [ReplayRank(name: "Genre", milliseconds: 200, plays: nil)],
            daily: [ReplayDay(date: lastDay, milliseconds: dailyMilliseconds, plays: dailyPlays)],
            genreMilliseconds: genreMilliseconds
        )
    }

    func testReplayThroughCompatibilityAndNegativeCountersRejected() throws {
        let dir = try makeTempDir("replay-validation")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = try writeDashboard(to: dir)
        let replayURL = dir.appendingPathComponent("replay.json")

        func writeReplay(_ archive: ReplayArchive) throws {
            try encode(archive).write(to: replayURL, options: .atomic)
        }

        let valid = ReplayArchive(schemaVersion: 1, through: "2024-03-15", periods: [validReplayPeriod()])
        try writeReplay(valid)
        XCTAssertNotNil(ReplayArchive.load(beside: dashboard))

        // Daily Tracks may end before the dashboard's Play Activity endDate.
        let earlier = ReplayArchive(
            schemaVersion: 1,
            through: "2024-03-14",
            periods: [validReplayPeriod(lastDay: "2024-03-14")]
        )
        try writeReplay(earlier)
        XCTAssertNotNil(ReplayArchive.load(beside: dashboard))

        // Future or malformed through dates remain incompatible.
        try writeReplay(ReplayArchive(schemaVersion: 1, through: "2024-03-16", periods: [validReplayPeriod()]))
        XCTAssertNil(ReplayArchive.load(beside: dashboard))
        try writeReplay(ReplayArchive(schemaVersion: 1, through: "2024-02-30", periods: [validReplayPeriod()]))
        XCTAssertNil(ReplayArchive.load(beside: dashboard))
        try writeReplay(ReplayArchive(schemaVersion: 2, through: "2024-03-15", periods: [validReplayPeriod()]))
        XCTAssertNil(ReplayArchive.load(beside: dashboard))

        let invalidPeriods: [ReplayPeriod] = [
            validReplayPeriod(milliseconds: -1),
            validReplayPeriod(plays: -1),
            validReplayPeriod(skips: -1),
            validReplayPeriod(activeDays: -1),
            validReplayPeriod(artistCount: -1),
            validReplayPeriod(songCount: -1),
            validReplayPeriod(streakDays: -1),
            validReplayPeriod(artistMilliseconds: -1),
            validReplayPeriod(artistPlays: -1),
            validReplayPeriod(dailyMilliseconds: -1),
            validReplayPeriod(dailyPlays: -1),
            validReplayPeriod(genreMilliseconds: -1)
        ]
        for period in invalidPeriods {
            try writeReplay(ReplayArchive(schemaVersion: 1, through: "2024-03-15", periods: [period]))
            XCTAssertNil(ReplayArchive.load(beside: dashboard))
        }

        // Valid archive must still reject mismatched insights and accept matching ones.
        try writeReplay(valid)
        let insightsURL = dir.appendingPathComponent("insights.json")
        let insight = ListeningInsight(
            id: "i1", kind: "kind", period: "2024-03", title: "Title", detail: "Detail",
            evidence: "Evidence", score: 0.5, comparison: nil
        )
        let matchingInsights = InsightArchive(schemaVersion: 1, through: "2024-03-15", insights: [insight])
        try encode(matchingInsights).write(to: insightsURL, options: .atomic)
        let loaded = try XCTUnwrap(ReplayArchive.load(beside: dashboard))
        XCTAssertEqual(loaded.insights(beside: dashboard).map(\.id), ["i1"])

        let mismatchedInsights = InsightArchive(schemaVersion: 1, through: "2024-03-14", insights: [insight])
        try encode(mismatchedInsights).write(to: insightsURL, options: .atomic)
        XCTAssertTrue(loaded.insights(beside: dashboard).isEmpty)

        // Insights may share an earlier replay cutoff, but must stay aligned with replay.
        try writeReplay(earlier)
        let earlierInsights = InsightArchive(schemaVersion: 1, through: "2024-03-14", insights: [insight])
        try encode(earlierInsights).write(to: insightsURL, options: .atomic)
        let earlierLoaded = try XCTUnwrap(ReplayArchive.load(beside: dashboard))
        XCTAssertEqual(earlierLoaded.insights(beside: dashboard).map(\.id), ["i1"])
    }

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

    func testDiscoveryControlCharactersAndErasNegativeOrInvalidNumbersRejected() throws {
        func discovery(_ archive: DiscoveryArchive) -> DiscoveryArchive? {
            DiscoveryArchive.normalized(archive)
        }
        let cleanNeighbor = DiscoveryNeighbor(id: "y", score: 0.5)
        let trackWithNULID = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "x\u{0}", title: "Song", artist: nil, neighbors: []),
            DiscoveryTrack(id: "y", title: "Other", artist: nil, neighbors: [])
        ])
        XCTAssertNil(discovery(trackWithNULID))

        for (id, title, artist, album, neighborID) in [
            ("x", "Song\u{0}", nil as String?, nil as String?, "y"),
            ("x", "Song", "Artist\u{0}", nil, "y"),
            ("x", "Song", "Artist", "Album\nName", "y"),
            ("x", "Song", "Artist", nil, "y\u{0}")
        ] {
            let archive = DiscoveryArchive(schemaVersion: 1, tracks: [
                DiscoveryTrack(id: id, title: title, artist: artist, album: album, neighbors: [
                    DiscoveryNeighbor(id: neighborID, score: 0.5)
                ]),
                DiscoveryTrack(id: "y", title: "Other", artist: nil, neighbors: [])
            ])
            XCTAssertNil(discovery(archive))
        }
        let valid = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "x", title: "Song", artist: "Artist", neighbors: [cleanNeighbor]),
            DiscoveryTrack(id: "y", title: "Other", artist: nil, neighbors: [])
        ])
        XCTAssertNotNil(discovery(valid))

        let validEras = """
        {"validation":{"actual_recorded_ms":1000},"primary":{"eras_compact":[
          {"block_start_monday":"2024-03-01","start_monday":"2024-03-01","end_sunday":"2024-03-15",
           "confidence":"high","supported_weeks":2,"plays":1,"duration_ms":1000}
        ]}}
        """
        XCTAssertNotNil(ListeningErasReport.decode(Data(validEras.utf8)))

        let invalidEras: [String] = [
            validEras.replacingOccurrences(of: "\"supported_weeks\":2", with: "\"supported_weeks\":-1"),
            validEras.replacingOccurrences(of: "\"plays\":1", with: "\"plays\":-1"),
            validEras.replacingOccurrences(of: "\"duration_ms\":1000", with: "\"duration_ms\":-1"),
            validEras.replacingOccurrences(of: "\"actual_recorded_ms\":1000", with: "\"actual_recorded_ms\":-1"),
            validEras.replacingOccurrences(
                of: "\"confidence\":\"high\"",
                with: "\"confidence\":\"high\",\"uncertainty\":{\"metrics\":{\"effective_artists\":{\"low\":5.0,\"high\":1.0}}}"
            ),
            validEras.replacingOccurrences(
                of: "\"confidence\":\"high\"",
                with: "\"confidence\":\"high\",\"artist_concentration\":{\"top1_known_share\":-0.2}"
            )
        ]
        for payload in invalidEras {
            XCTAssertNil(ListeningErasReport.decode(Data(payload.utf8)), "Expected rejection for \(payload)")
        }
    }

    func testMissingAndCorruptSiblingsFallBackCleanly() throws {
        let dir = try makeTempDir("siblings-fallback")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = try writeDashboard(to: dir)
        let store = DashboardStore.load(path: dashboard)
        XCTAssertNil(store.loadError)

        XCTAssertNil(ReplayArchive.load(beside: dashboard))
        XCTAssertNil(StatisticsArchive.load(beside: dashboard))
        XCTAssertNil(SongsArchive.load(beside: dashboard))
        XCTAssertNil(DayDetailArchive.load(beside: dashboard))
        XCTAssertNil(DiscoveryArchive.load(beside: dashboard))

        for name in ["replay.json", "statistics.json", "songs.json", "days.json", "discovery.json"] {
            try write("{not json", to: dir.appendingPathComponent(name))
        }
        XCTAssertNil(ReplayArchive.load(beside: dashboard))
        XCTAssertNil(StatisticsArchive.load(beside: dashboard))
        XCTAssertNil(SongsArchive.load(beside: dashboard))
        XCTAssertNil(DayDetailArchive.load(beside: dashboard))
        XCTAssertNil(DiscoveryArchive.load(beside: dashboard))
    }
    @MainActor
    func testCorruptSiblingFilesUseUnreadableWordingInsteadOfNotFound() async throws {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json")
        for name in ["statistics.json", "discovery.json", "replay.json", "insights.json",
                     "library_insights.json", "eras.json", "songs.json"] {
            try Data("{not valid json".utf8).write(to: dir.appendingPathComponent(name))
        }
        let dashboardPath = dashboard.path

        let statistics = StatisticsView(archive: nil, sourcePath: dashboardPath)
        XCTAssertEqual(statistics.missingStateView?.titleText, "Statistics unavailable")
        XCTAssertTrue(try XCTUnwrap(statistics.missingStateView).messageText.contains("could not be read"))

        let discovery = DiscoveryView(snapshotPath: dashboardPath)
        XCTAssertEqual(try XCTUnwrap(discovery.missingStateView).titleText, "Discovery unavailable")
        XCTAssertTrue(try XCTUnwrap(discovery.missingStateView).messageText.contains("could not be read"))

        let insights = InsightsView(archive: nil, insights: [], sourcePath: dashboardPath)
        XCTAssertEqual(try XCTUnwrap(insights.missingStateView).titleText, "Replay archive could not be read")
        XCTAssertTrue(try XCTUnwrap(insights.missingStateView).messageText.contains("could not be read"))

        let library = LibraryInsightsView(snapshotPath: dashboardPath)
        XCTAssertEqual(try XCTUnwrap(library.missingStateView).titleText, "Library insights unavailable")
        XCTAssertTrue(try XCTUnwrap(library.missingStateView).messageText.contains("could not be read"))

        let eras = ListeningErasView(
            report: ListeningErasReport(eras: [], gaps: [], suppressedBlocks: [],
                                        observedWeeks: nil, supportedWeeks: nil, unsupportedWeeks: nil),
            siblingUnreadable: true
        )
        XCTAssertTrue(eras.siblingUnreadable)
        XCTAssertNotNil(eras.emptyStateCard.superview)
        XCTAssertGreaterThan(eras.emptyStateCard.fittingSize.height, 40)

        let explorer = SongExplorerView(archive: nil, sourcePath: dashboardPath)
        XCTAssertEqual(explorer.emptyStateTitleLabel.stringValue, "Song history unavailable")
        XCTAssertTrue(explorer.emptyStateMessageLabel.stringValue.contains("could not be read"))

        // Controller replay section picks up the corrupt replay.json wording.
        let store = DashboardStore.load(path: dashboardPath)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        controller.navigation.select(.replay)
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let replaySettled = await InsightTestSupport.waitUntil { !controller.loadingSections.contains(.replay) }
        XCTAssertTrue(replaySettled, "Replay missing state did not become ready before timeout")
        content.layoutSubtreeIfNeeded()
        let replayMissing = try XCTUnwrap(allSubviews(content).compactMap { $0 as? InsightMissingStateView }.first)
        XCTAssertEqual(replayMissing.titleText, "Replay archive could not be read")
        XCTAssertTrue(replayMissing.messageText.contains("could not be read"))
    }
}
