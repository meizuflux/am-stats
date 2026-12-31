import AppKit
import DuckDB
import XCTest
@testable import ListeningHistory

final class ListeningDatabaseTests: XCTestCase {
    private func makeTempDirectory(_ label: String = "listening-db") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static let cachedDBLock = NSLock()
    private static nonisolated(unsafe) var cachedDBs: [String: URL] = [:]

    private func cachedDefaultDB(schemaVersion: Int, dailyAvailable: Bool, includeActivity: Bool, withPlaylists: Bool) throws -> URL {
        let key = "\(schemaVersion)-\(dailyAvailable)-\(includeActivity)-\(withPlaylists)"
        Self.cachedDBLock.lock()
        defer { Self.cachedDBLock.unlock() }
        if let existing = Self.cachedDBs[key], FileManager.default.fileExists(atPath: existing.path) {
            return existing
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("listening-db-shared-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("\(key).duckdb")
        try buildDatabase(to: target, schemaVersion: schemaVersion, dailyAvailable: dailyAvailable, includeActivity: includeActivity, withPlaylists: withPlaylists)
        Self.cachedDBs[key] = target
        return target
    }

    private func writeDatabase(
        to url: URL,
        schemaVersion: Int = 2,
        dailyAvailable: Bool = true,
        includeActivity: Bool = true,
        withPlaylists: Bool = false,
        extraActivity: [V2ActivityRow] = [],
        extraCounts: [V2DailyCountRow] = []
    ) throws {
        if extraActivity.isEmpty && extraCounts.isEmpty {
            let cached = try cachedDefaultDB(schemaVersion: schemaVersion, dailyAvailable: dailyAvailable, includeActivity: includeActivity, withPlaylists: withPlaylists)
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: cached, to: url)
            return
        }
        try buildDatabase(to: url, schemaVersion: schemaVersion, dailyAvailable: dailyAvailable, includeActivity: includeActivity, withPlaylists: withPlaylists, extraActivity: extraActivity, extraCounts: extraCounts)
    }

    private func buildDatabase(
        to url: URL,
        schemaVersion: Int = 2,
        dailyAvailable: Bool = true,
        includeActivity: Bool = true,
        withPlaylists: Bool = false,
        extraActivity: [V2ActivityRow] = [],
        extraCounts: [V2DailyCountRow] = []
    ) throws {
        var activity: [V2ActivityRow] = []
        if includeActivity {
            activity = [
                V2ActivityRow(date: "2024-01-31", hour: 22, artist: "Sample F", title: "Zeta", milliseconds: 10_000,
                              playlistRef: withPlaylists ? "b" : nil, playlistTitle: withPlaylists ? "Second" : nil, trackID: 6),
                V2ActivityRow(date: "2024-01-31", hour: 23, artist: "Artist A", title: "Alpha Song", milliseconds: 60_000,
                              playlistRef: withPlaylists ? "a" : nil, playlistTitle: withPlaylists ? "First" : nil, trackID: 1),
                V2ActivityRow(date: "2024-02-01", hour: 0, artist: "Artist A", title: "Alpha Song", milliseconds: 30_000,
                              playlistRef: withPlaylists ? "a" : nil, playlistTitle: withPlaylists ? "First" : nil, trackID: 1),
                V2ActivityRow(date: "2024-02-01", hour: 0, artist: "Sample B", title: "Beta Song", milliseconds: 120_000,
                              playlistRef: withPlaylists ? "b" : nil, playlistTitle: withPlaylists ? "Second" : nil, trackID: 2),
                V2ActivityRow(date: "2024-02-01", hour: 1, artist: "Sample C", title: "Gamma", milliseconds: 50_000, trackID: 3),
                V2ActivityRow(date: "2024-02-01", hour: 2, artist: "Sample D", title: "Delta", milliseconds: 40_000, trackID: 4),
                V2ActivityRow(date: "2024-02-01", hour: 3, artist: "Sample E", title: "Epsilon", milliseconds: 30_000, trackID: 5)
            ]
        }
        activity.append(contentsOf: extraActivity)

        var counts: [V2DailyCountRow] = []
        if dailyAvailable {
            counts = [
                V2DailyCountRow(sourceDay: "2024-01-31", localDay: "2024-01-31", artist: "Artist A", title: "Alpha Song", plays: 2, skips: 1, trackID: 1),
                V2DailyCountRow(sourceDay: "2024-01-31", localDay: "2024-01-31", artist: "Sample F", title: "Zeta", plays: 1, skips: 0, trackID: 6),
                V2DailyCountRow(sourceDay: "2024-02-01", localDay: "2024-02-01", artist: "Artist A", title: "Alpha Song", plays: 3, skips: 0, trackID: 1),
                V2DailyCountRow(sourceDay: "2024-02-01", localDay: "2024-02-01", artist: "Sample B", title: "Beta Song", plays: 4, skips: 0, trackID: 2),
                V2DailyCountRow(sourceDay: "2024-02-01", localDay: "2024-02-01", artist: "Sample C", title: "Gamma", plays: 6, skips: 0, trackID: 3),
                V2DailyCountRow(sourceDay: "2024-02-01", localDay: "2024-02-01", artist: "Sample D", title: "Delta", plays: 2, skips: 0, trackID: 4),
                V2DailyCountRow(sourceDay: "2024-02-01", localDay: "2024-02-01", artist: "Sample E", title: "Epsilon", plays: 7, skips: 0, trackID: 5)
            ]
        }
        counts.append(contentsOf: extraCounts)

        try DuckDBTestFixture.writeV2Database(
            to: url,
            activityRows: activity,
            countRows: counts,
            dailyAvailability: dailyAvailable ? "available" : "missing"
        )
        if schemaVersion != 2 {
            let db = try Database(store: .file(at: url))
            let con = try db.connect()
            try con.execute("UPDATE metadata SET value = '\(schemaVersion)' WHERE key = 'schema_version'")
            try con.execute("CHECKPOINT")
        }
    }

    func testInclusiveRangeAcrossMonthBoundaryCountsRankingsDailyAndHeatmap() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)

        let summary = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01")
        )
        XCTAssertEqual(summary.activityCoverage, .full)
        XCTAssertEqual(summary.dailyTracksCoverage, .full)
        XCTAssertEqual(summary.durationMilliseconds, 340_000)
        XCTAssertEqual(summary.plays, 25)
        XCTAssertEqual(summary.distinctArtists, 6)
        XCTAssertEqual(summary.distinctSongs, 6)

        // v2 keeps source_day (plays) and local_day (duration) separate inside ListeningRankItem.
        XCTAssertEqual(summary.topSongs.map(\.title), ["Epsilon", "Gamma", "Alpha Song", "Beta Song", "Delta"])
        XCTAssertEqual(summary.topSongs.map(\.plays), [7, 6, 5, 4, 2])
        XCTAssertEqual(summary.topSongs.map(\.milliseconds), [nil, nil, nil, nil, nil])
        XCTAssertEqual(summary.topArtists.map(\.title), ["Sample B", "Artist A", "Sample C", "Sample D", "Sample E"])
        XCTAssertEqual(summary.topArtists.map(\.milliseconds), [120_000, 90_000, 50_000, 40_000, 30_000])
        XCTAssertEqual(summary.topArtists.map(\.plays), [nil, nil, nil, nil, nil])

        XCTAssertEqual(summary.dailyActivity, [
            ListeningDayActivity(date: "2024-01-31", milliseconds: 70_000, plays: 3),
            ListeningDayActivity(date: "2024-02-01", milliseconds: 270_000, plays: 22)
        ])

        XCTAssertEqual(summary.heatmap.coverage, .full)
        XCTAssertEqual(summary.heatmap.values.count, 7)
        XCTAssertTrue(summary.heatmap.values.allSatisfy { $0.count == 24 })
        XCTAssertEqual(summary.heatmap.values[2][23], 60_000)
        XCTAssertEqual(summary.heatmap.values[2][22], 10_000)
        XCTAssertEqual(summary.heatmap.values[3][0], 120_000 + 30_000)
        XCTAssertEqual(summary.heatmap.values[3][1], 50_000)
        XCTAssertEqual(summary.heatmap.values[3][2], 40_000)
        XCTAssertEqual(summary.heatmap.values[3][3], 30_000)
        XCTAssertEqual(summary.heatmap.values[0][0], 0)
    }

    func testArtistFilterAndSingleDayInclusiveBounds() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)
        let summary = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01", artist: "Artist A")
        )
        XCTAssertEqual(summary.durationMilliseconds, 90_000)
        XCTAssertEqual(summary.plays, 5)
        XCTAssertEqual(summary.distinctArtists, 1)
        XCTAssertEqual(summary.distinctSongs, 1)
        XCTAssertEqual(summary.topSongs.count, 1)
        XCTAssertEqual(summary.topSongs.first?.title, "Alpha Song")
        XCTAssertEqual(summary.topArtists.map(\.title), ["Artist A"])
        XCTAssertEqual(summary.dailyActivity.map(\.milliseconds), [60_000, 30_000])
        XCTAssertEqual(summary.dailyActivity.map(\.plays), [2, 3])
        XCTAssertEqual(summary.heatmap.values[2][23], 60_000)
        XCTAssertEqual(summary.heatmap.values[3][0], 30_000)
        XCTAssertEqual(summary.heatmap.values[3][1], 0)

        let oneDay = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-02-01", endDate: "2024-02-01")
        )
        XCTAssertEqual(oneDay.durationMilliseconds, 270_000)
        XCTAssertEqual(oneDay.plays, 22)
        XCTAssertEqual(oneDay.dailyActivity.count, 1)
    }

    func testPartialAndMissingCoverageAreDistinctFromZero() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)

        let partial = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-01-30", endDate: "2024-01-31")
        )
        XCTAssertEqual(partial.activityCoverage, .partial)
        XCTAssertEqual(partial.dailyTracksCoverage, .partial)
        XCTAssertEqual(partial.durationMilliseconds, 70_000)
        XCTAssertEqual(partial.plays, 3)
        XCTAssertEqual(partial.dailyActivity, [
            ListeningDayActivity(date: "2024-01-30", milliseconds: nil, plays: nil),
            ListeningDayActivity(date: "2024-01-31", milliseconds: 70_000, plays: 3)
        ])

        let missing = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-02-02", endDate: "2024-02-03")
        )
        XCTAssertEqual(missing.activityCoverage, .none)
        XCTAssertEqual(missing.dailyTracksCoverage, .none)
        XCTAssertNil(missing.durationMilliseconds)
        XCTAssertNil(missing.plays)
        XCTAssertNil(missing.distinctArtists)
        XCTAssertNil(missing.distinctSongs)
        XCTAssertTrue(missing.topSongs.isEmpty)
        XCTAssertTrue(missing.topArtists.isEmpty)
        XCTAssertEqual(missing.heatmap.coverage, .none)
        XCTAssertTrue(missing.heatmap.values.flatMap { $0 }.allSatisfy { $0 == nil })
        XCTAssertEqual(missing.dailyActivity.map(\.milliseconds), [nil, nil])
        XCTAssertEqual(missing.dailyActivity.map(\.plays), [nil, nil])

        let coveredZero = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-02-01", endDate: "2024-02-01", artist: "Nobody")
        )
        XCTAssertEqual(coveredZero.activityCoverage, .full)
        XCTAssertEqual(coveredZero.durationMilliseconds, 0)
        XCTAssertEqual(coveredZero.plays, 0)
        XCTAssertEqual(coveredZero.topSongs, [])
        XCTAssertEqual(coveredZero.dailyActivity.first?.milliseconds, 0)
        XCTAssertEqual(coveredZero.dailyActivity.first?.plays, 0)
        XCTAssertEqual(coveredZero.heatmap.coverage, .full)
        XCTAssertEqual(coveredZero.heatmap.values[0][0], 0)
    }

    func testDailyTracksUnavailableNeverInfersPlaysFromDurationEvents() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url, dailyAvailable: false)

        let summary = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01")
        )
        XCTAssertEqual(summary.activityCoverage, .full)
        XCTAssertEqual(summary.dailyTracksCoverage, .none)
        XCTAssertEqual(summary.durationMilliseconds, 340_000)
        XCTAssertNil(summary.plays)
        XCTAssertTrue(summary.dailyActivity.allSatisfy { $0.plays == nil })
        XCTAssertTrue(summary.topSongs.allSatisfy { $0.plays == nil })
        XCTAssertTrue(summary.topArtists.allSatisfy { $0.plays == nil })
        XCTAssertFalse(summary.topSongs.isEmpty)
    }

    func testSchemaRangeAndMissingErrors() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let missing = dir.appendingPathComponent("missing.duckdb")
        XCTAssertThrowsError(try ListeningDatabase.load(
            at: missing,
            query: ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01")
        )) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, .missingDatabase)
        }

        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url, schemaVersion: 1)
        XCTAssertThrowsError(try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01")
        )) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, .unsupportedSchema(1))
        }

        let valid = dir.appendingPathComponent("valid.duckdb")
        try writeDatabase(to: valid)
        XCTAssertThrowsError(try ListeningDatabase.load(
            at: valid,
            query: ListeningQuery(startDate: "2024-02-02", endDate: "2024-02-01")
        )) { error in
            XCTAssertEqual(error as? ListeningDatabaseError, .invalidRange)
        }
    }

    func testHomeRequestBuildsCurrentAndPriorRangesForRollingAndCalendarScopes() throws {
        let store = DashboardStore.load(path: InsightTestSupport.dashboardFixtureURL.path)
        let source = InsightTestSupport.dashboardFixtureURL.path

        let rolling30 = try XCTUnwrap(HomeDatabaseRequest.make(
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: nil,
            sourcePath: source
        ))
        XCTAssertEqual(rolling30.startDate, "2024-02-15")
        XCTAssertEqual(rolling30.endDate, "2024-03-15")
        XCTAssertEqual(rolling30.priorStartDate, "2024-01-16")
        XCTAssertEqual(rolling30.priorEndDate, "2024-02-14")
        XCTAssertEqual(rolling30.priorSuffix, "vs prior 30d")
        XCTAssertNil(rolling30.artist)

        store.setRange(.days7)
        let rolling7 = try XCTUnwrap(HomeDatabaseRequest.make(
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: nil,
            sourcePath: source
        ))
        XCTAssertEqual(rolling7.startDate, "2024-03-09")
        XCTAssertEqual(rolling7.priorStartDate, "2024-03-02")
        XCTAssertEqual(rolling7.priorEndDate, "2024-03-08")

        let month = try XCTUnwrap(ListeningPeriod.month(year: 2024, month: 3, in: store))
        store.selectPeriod(month)
        let monthRequest = try XCTUnwrap(HomeDatabaseRequest.make(
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: store.period,
            sourcePath: source
        ))
        XCTAssertEqual(monthRequest.startDate, "2024-03-01")
        XCTAssertEqual(monthRequest.endDate, "2024-03-15")
        XCTAssertEqual(monthRequest.priorStartDate, "2024-02-01")
        XCTAssertEqual(monthRequest.priorEndDate, "2024-02-15")
        XCTAssertEqual(monthRequest.priorLabel, "Feb 1–15, 2024")
        XCTAssertEqual(monthRequest.priorSuffix, "vs Feb 1–15")

        XCTAssertTrue(store.toggleArtist(named: "Artist 04"))
        let filtered = try XCTUnwrap(HomeDatabaseRequest.make(
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: store.period,
            sourcePath: source
        ))
        XCTAssertEqual(filtered.artist, "Artist 04")
        XCTAssertEqual(filtered.currentQuery.artist, "Artist 04")
        XCTAssertEqual(filtered.priorQuery?.artist, "Artist 04")

        _ = store.clearArtistFilter()
        store.setRange(.allTime)
        let allTime = try XCTUnwrap(HomeDatabaseRequest.make(
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: nil,
            sourcePath: source
        ))
        XCTAssertNil(allTime.priorStartDate)
        XCTAssertNil(allTime.priorQuery)
        XCTAssertNil(allTime.priorSuffix)
    }

    @MainActor
    func testHomeMetricsAndChartsUseDatabaseCurrentAndPriorWithCoverage() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(
            to: url,
            extraActivity: [
                V2ActivityRow(date: "2024-01-29", hour: 12, artist: "A", title: "S", milliseconds: 60_000, trackID: 10),
                V2ActivityRow(date: "2024-01-30", hour: 12, artist: "A", title: "S", milliseconds: 1_000, trackID: 10)
            ],
            extraCounts: [
                V2DailyCountRow(sourceDay: "2024-01-29", localDay: "2024-01-29", artist: "A", title: "S", plays: 3, skips: 0, trackID: 10),
                V2DailyCountRow(sourceDay: "2024-01-30", localDay: "2024-01-30", artist: "A", title: "S", plays: 1, skips: 0, trackID: 10)
            ]
        )
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2024-01-29", artist: "A", genre: nil, milliseconds: 60_000),
            DashboardRow(date: "2024-01-30", artist: "A", genre: nil, milliseconds: 1_000),
            DashboardRow(date: "2024-01-31", artist: "A", genre: nil, milliseconds: 70_000),
            DashboardRow(date: "2024-02-01", artist: "A", genre: nil, milliseconds: 270_000)
        ], endDate: try XCTUnwrap(CivilDate.parseISO("2024-02-01")))
        store.setCustomRange(days: 2)
        let request = try XCTUnwrap(HomeDatabaseRequest.make(
            store: store, snapshot: store.snapshot, effectivePeriod: nil,
            sourcePath: dir.appendingPathComponent("dashboard.json").path))
        XCTAssertEqual(request.currentQuery, ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01"))
        XCTAssertEqual(request.priorQuery, ListeningQuery(startDate: "2024-01-29", endDate: "2024-01-30"))
        let current = try ListeningDatabase.load(at: url, query: request.currentQuery)
        let prior = try ListeningDatabase.load(at: url, query: XCTUnwrap(request.priorQuery))
        let state = HomeDatabaseState(request: request, current: current, prior: prior)

        let data = HomeMetricsBuilder.build(
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: nil,
            scope: .all,
            songsArchive: nil,
            database: state
        )
        XCTAssertEqual(data.listeningTime, "6m")
        XCTAssertEqual(data.totalPlays, "25")
        XCTAssertEqual(data.uniqueArtists, "6")
        XCTAssertEqual(data.uniqueSongs, "6")
        XCTAssertEqual(data.listeningDelta?.direction, .up)
        XCTAssertNotNil(data.playsDelta)
        XCTAssertNotNil(data.artistsDelta)
        XCTAssertNotNil(data.songsDelta)
        XCTAssertTrue(data.playsAvailable)
        XCTAssertTrue(data.songsAvailable)
        XCTAssertTrue(data.listeningHelp.contains("Compared to prior 2d"))

        let overlap = HomeDatabaseRequest(
            sourcePath: request.sourcePath, startDate: request.startDate, endDate: request.endDate,
            priorStartDate: "2024-01-30", priorEndDate: "2024-01-31",
            priorLabel: "Jan 30–31", priorSuffix: "vs Jan 30–31", artist: nil)
        let overlappingPrior = try ListeningDatabase.load(at: url, query: XCTUnwrap(overlap.priorQuery))
        let rejected = HomeMetricsBuilder.build(
            store: store, snapshot: store.snapshot, effectivePeriod: nil, scope: .all,
            songsArchive: nil,
            database: HomeDatabaseState(request: overlap, current: current, prior: overlappingPrior))
        XCTAssertEqual(rejected.totalPlays, "25")
        XCTAssertNil(rejected.listeningDelta)
        XCTAssertNil(rejected.playsDelta)
        XCTAssertNil(rejected.artistsDelta)
        XCTAssertNil(rejected.songsDelta)
        XCTAssertFalse(rejected.listeningHelp.contains("Compared to"))

        let missing = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-02-02", endDate: "2024-02-03")
        )
        let missingRequest = HomeDatabaseRequest(
            sourcePath: "/tmp/dashboard.json",
            startDate: "2024-02-02",
            endDate: "2024-02-03",
            priorStartDate: nil,
            priorEndDate: nil,
            priorLabel: nil,
            priorSuffix: nil,
            artist: nil
        )
        let missingData = HomeMetricsBuilder.build(
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: nil,
            scope: .all,
            songsArchive: nil,
            database: HomeDatabaseState(request: missingRequest, current: missing, prior: nil)
        )
        XCTAssertEqual(missingData.listeningTime, "—")
        XCTAssertEqual(missingData.totalPlays, "—")
        XCTAssertEqual(missingData.uniqueArtists, "—")
        XCTAssertEqual(missingData.uniqueSongs, "—")
        XCTAssertFalse(missingData.playsAvailable)
        XCTAssertFalse(missingData.songsAvailable)

        let twoDayStore = DashboardStore(
            rawRows: [
                DashboardRow(date: "2024-01-31", artist: "Artist A", genre: "Rock", milliseconds: 70_000),
                DashboardRow(date: "2024-02-01", artist: "Artist A", genre: "Rock", milliseconds: 270_000)
            ],
            endDate: try XCTUnwrap(CivilDate.parseISO("2024-02-01"))
        )
        twoDayStore.setCustomRange(days: 2)
        let series = HomeActivitySeriesBuilder.build(
            snapshot: twoDayStore.snapshot,
            period: nil,
            dailyActivity: current.dailyActivity
        )
        XCTAssertEqual(series.buckets.map(\.milliseconds), [70_000, 270_000])
        XCTAssertEqual(series.buckets.map(\.isoStart), ["2024-01-31", "2024-02-01"])

        _ = NSApplication.shared
        let rankings = HomeRankings(frame: .zero)
        rankings.configure(
            scope: .all,
            snapshot: store.snapshot,
            catalog: nil,
            covers: nil,
            alwaysShow: true
        )
        rankings.applyDatabase(state)
        let stacks = rankings.arrangedSubviews.compactMap { $0 as? NSStackView }
        let columns = try XCTUnwrap(stacks.first { $0.arrangedSubviews.first is HomeRankingColumn })
        let songs = try XCTUnwrap(columns.arrangedSubviews.first as? HomeRankingColumn)
        let artists = try XCTUnwrap(columns.arrangedSubviews.last as? HomeRankingColumn)
        let songLabels = songs.accessibilityLabelsForTesting
        let artistLabels = artists.accessibilityLabelsForTesting
        XCTAssertTrue(songLabels.first?.contains("Epsilon") == true)
        XCTAssertTrue(songLabels.first?.contains("7 plays") == true)
        XCTAssertTrue(songLabels.last?.contains("Delta") == true)
        XCTAssertTrue(artistLabels.first?.contains("Sample B") == true)
    }

    @MainActor
    func testHomePlaylistRangeChange() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(
            to: url,
            withPlaylists: true,
            extraActivity: [
                V2ActivityRow(date: "2024-03-15", hour: 12, artist: "Sample C", title: "March", milliseconds: 1_000, trackID: 99)
            ]
        )
        try ListeningDatabase.withReadOnlySession(at: url) { session in
            let jan = try XCTUnwrap(session.playlists(query: ListeningQuery(startDate: "2024-01-01", endDate: "2024-01-31")))
            XCTAssertEqual(jan.map(\.title), ["First", "Second"])
            XCTAssertEqual(jan.map(\.listenedMs), [60_000, 10_000])
            let feb = try XCTUnwrap(session.playlists(query: ListeningQuery(startDate: "2024-02-01", endDate: "2024-02-29")))
            XCTAssertEqual(feb.map(\.title), ["Second", "First"])
            XCTAssertEqual(feb.map(\.listenedMs), [120_000, 30_000])
            let mar = try XCTUnwrap(session.playlists(query: ListeningQuery(startDate: "2024-03-01", endDate: "2024-03-31")))
            XCTAssertEqual(mar, [])
            let filtered = ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01", artist: "Artist A")
            let filteredPlaylists = try XCTUnwrap(session.playlists(query: filtered))
            XCTAssertEqual(filteredPlaylists.map(\.title), ["First"])
            XCTAssertEqual(filteredPlaylists.map(\.listenedMs), [90_000])
            XCTAssertNotNil(filteredPlaylists.first?.key, "rows carry a stable playlist identity")
            let empty = ListeningQuery(startDate: "2024-02-01", endDate: "2024-02-01", artist: "Sample C")
            XCTAssertEqual(try session.playlists(query: empty), [])
        }
    }

    @MainActor
    func testHomeDatabaseCoordinatorLoadsOffMainAndCaches() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)
        let store = DashboardStore.load(path: url.path)
        let coordinator = HomeDatabaseCoordinator()
        let loadedExpectation = expectation(description: "Home database loaded off main")
        var loaded: HomeDatabaseState?
        let immediate = coordinator.resolve(
            sourcePath: url.path,
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: nil,
            onChange: { state in
                loaded = state
                loadedExpectation.fulfill()
            }
        )
        XCTAssertNil(immediate)
        await fulfillment(of: [loadedExpectation], timeout: 3)
        let state = try XCTUnwrap(loaded)
        XCTAssertEqual(state.request, coordinator.request)
        XCTAssertEqual(state.playlists, [])
        let cached = coordinator.resolve(
            sourcePath: url.path,
            store: store,
            snapshot: store.snapshot,
            effectivePeriod: nil,
            onChange: { _ in }
        )
        XCTAssertEqual(cached, state)
    }

    func testPartialPeriodMatchedDayPlaysAndSongsDeltas() async throws {
        let dir = try makeTempDirectory("matched-deltas")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try DuckDBTestFixture.writeV2Database(
            to: url,
            activityRows: [
                V2ActivityRow(date: "2026-09-01", hour: 12, artist: "A", title: "S1", milliseconds: 100_000, trackID: 1),
                V2ActivityRow(date: "2026-09-02", hour: 12, artist: "A", title: "S2", milliseconds: 100_000, trackID: 2),
                V2ActivityRow(date: "2026-09-03", hour: 12, artist: "A", title: "S3", milliseconds: 100_000, trackID: 3),
                V2ActivityRow(date: "2026-09-03", hour: 13, artist: "A", title: "S4", milliseconds: 100_000, trackID: 4),
                V2ActivityRow(date: "2026-10-01", hour: 12, artist: "A", title: "S1", milliseconds: 100_000, trackID: 1),
                V2ActivityRow(date: "2026-10-02", hour: 12, artist: "A", title: "S2", milliseconds: 100_000, trackID: 2),
                V2ActivityRow(date: "2026-10-02", hour: 13, artist: "A", title: "S5", milliseconds: 100_000, trackID: 5)
            ],
            countRows: [
                V2DailyCountRow(sourceDay: "2026-09-01", localDay: "2026-09-01", artist: "A", title: "S1", plays: 4, skips: 0, trackID: 1),
                V2DailyCountRow(sourceDay: "2026-09-02", localDay: "2026-09-02", artist: "A", title: "S2", plays: 6, skips: 0, trackID: 2),
                V2DailyCountRow(sourceDay: "2026-09-03", localDay: "2026-09-03", artist: "A", title: "S3", plays: 50, skips: 0, trackID: 3),
                V2DailyCountRow(sourceDay: "2026-10-01", localDay: "2026-10-01", artist: "A", title: "S1", plays: 5, skips: 0, trackID: 1),
                V2DailyCountRow(sourceDay: "2026-10-02", localDay: "2026-10-02", artist: "A", title: "S2", plays: 10, skips: 0, trackID: 2)
            ]
        )

        let request = HomeDatabaseRequest(
            sourcePath: url.path,
            startDate: "2026-10-01",
            endDate: "2026-10-03",
            priorStartDate: "2026-09-01",
            priorEndDate: "2026-09-03",
            priorLabel: "Sep 1–3, 2026",
            priorSuffix: "vs Sep 1–3",
            artist: nil
        )
        let loaded = await HomeDatabaseLoader.load(url: url, request: request)
        let state = try XCTUnwrap(loaded)
        XCTAssertEqual(state.current.dailyTracksCoverage, .partial)
        XCTAssertEqual(state.current.activityCoverage, .partial)

        let plays = try XCTUnwrap(state.playsDelta())
        XCTAssertEqual(plays.priorValue, 10)
        XCTAssertEqual(plays.delta.text, "+50% vs Sep 1–2")
        XCTAssertEqual(plays.delta.direction, .up)

        let songs = try XCTUnwrap(state.songsDelta())
        XCTAssertEqual(songs.priorValue, 2)
        XCTAssertEqual(songs.delta.text, "+50% vs Sep 1–2")
        XCTAssertEqual(songs.delta.direction, .up)
    }

    func testMonthSummariesTrackCoverageCountsPeakAndDailyCounters() throws {
        let dir = try makeTempDirectory("calendar-months")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)

        let months = try ListeningDatabase.monthSummaries(at: url, yearRange: 2024...2024)
        XCTAssertEqual(months.count, 12)
        let january = months[0]
        XCTAssertEqual(january.totalMilliseconds, 70_000)
        XCTAssertEqual(january.plays, 3)
        XCTAssertEqual(january.skips, 1)
        XCTAssertEqual(january.peakDayISO, "2024-01-31")
        XCTAssertEqual(january.activityCoverage, .partial)
        XCTAssertEqual(january.dailyTracksCoverage, .partial)

        let february = months[1]
        XCTAssertEqual(february.dayCount, 29)
        XCTAssertEqual(february.totalMilliseconds, 270_000)
        XCTAssertEqual(february.plays, 22)
        XCTAssertEqual(february.skips, 0)

        let march = months[2]
        XCTAssertNil(march.totalMilliseconds)
        XCTAssertNil(march.plays)
        XCTAssertNil(march.skips)
        XCTAssertEqual(march.activityCoverage, .none)
        XCTAssertEqual(march.dailyTracksCoverage, .none)
    }

    func testDayRangeSummariesKeepMissingCoverageDistinctAndRankEachDay() throws {
        let dir = try makeTempDirectory("calendar-days")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)

        let days = try ListeningDatabase.dayRangeSummaries(at: url, startISO: "2024-01-30", endISO: "2024-02-02")
        XCTAssertEqual(days.map(\.iso), ["2024-01-30", "2024-01-31", "2024-02-01", "2024-02-02"])
        XCTAssertNil(days[0].milliseconds)
        XCTAssertNil(days[0].plays)

        let firstDay = days[1]
        XCTAssertEqual(firstDay.milliseconds, 70_000)
        XCTAssertEqual(firstDay.plays, 3)
        XCTAssertEqual(firstDay.skips, 1)
        XCTAssertEqual(firstDay.distinctArtists, 2)
        XCTAssertEqual(firstDay.distinctSongs, 2)
        XCTAssertEqual(firstDay.topTrack?.title, "Alpha Song")
        XCTAssertEqual(firstDay.topTrack?.plays, 2)
        XCTAssertNil(firstDay.topTrack?.milliseconds)
        XCTAssertEqual(firstDay.topArtist?.title, "Artist A")
        XCTAssertEqual(firstDay.topArtist?.milliseconds, 60_000)
        XCTAssertNil(firstDay.topArtist?.plays)

        let secondDay = days[2]
        XCTAssertEqual(secondDay.milliseconds, 270_000)
        XCTAssertEqual(secondDay.plays, 22)
        XCTAssertEqual(secondDay.topTrack?.title, "Epsilon")
        XCTAssertNil(secondDay.topTrack?.milliseconds)
        XCTAssertEqual(secondDay.topArtist?.title, "Sample B")
        XCTAssertEqual(secondDay.topArtist?.milliseconds, 120_000)
        XCTAssertNil(days[3].milliseconds)
    }

    func testDayDetailProvidesTopTracksArtistsSkipsAndHonestCoverage() throws {
        let dir = try makeTempDirectory("calendar-detail")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)

        let january = try ListeningDatabase.dayDetail(at: url, iso: "2024-01-31")
        XCTAssertEqual(january.totalMilliseconds, 70_000)
        XCTAssertEqual(january.plays, 3)
        XCTAssertEqual(january.skips, 1)
        XCTAssertEqual(january.topTracks.map(\.title), ["Alpha Song", "Zeta"])
        XCTAssertEqual(january.topTracks.map(\.plays), [2, 1])
        XCTAssertEqual(january.topTracks.map(\.skips), [1, 0])
        XCTAssertEqual(january.topTracks.map(\.milliseconds), [nil, nil])
        XCTAssertEqual(january.topArtists.map(\.title), ["Artist A", "Sample F"])
        XCTAssertEqual(january.topArtists.map(\.milliseconds), [60_000, 10_000])
        XCTAssertEqual(january.topArtists.map(\.plays), [nil, nil])

        let missing = try ListeningDatabase.dayDetail(at: url, iso: "2024-02-02")
        XCTAssertNil(missing.totalMilliseconds)
        XCTAssertNil(missing.plays)
        XCTAssertNil(missing.skips)
        XCTAssertTrue(missing.topTracks.isEmpty)
    }

    func testCalendarQueriesNeverInferPlaysFromDurationWithoutDailyTracks() throws {
        let dir = try makeTempDirectory("calendar-no-daily")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url, dailyAvailable: false)

        let months = try ListeningDatabase.monthSummaries(at: url, yearRange: 2024...2024)
        XCTAssertEqual(months[0].totalMilliseconds, 70_000)
        XCTAssertNil(months[0].plays)
        XCTAssertNil(months[0].skips)
        let days = try ListeningDatabase.dayRangeSummaries(at: url, startISO: "2024-01-31", endISO: "2024-02-01")
        XCTAssertTrue(days.allSatisfy { $0.plays == nil && $0.skips == nil })
        let detail = try ListeningDatabase.dayDetail(at: url, iso: "2024-02-01")
        XCTAssertEqual(detail.totalMilliseconds, 270_000)
        XCTAssertNil(detail.plays)
        XCTAssertEqual(detail.topTracks.first?.title, "Beta Song")
        XCTAssertTrue(detail.topTracks.allSatisfy { $0.plays == nil && $0.milliseconds != nil })
    }

    func testReadOnlyCacheReusesHandleAndInvalidatesOnAtomicReplacement() throws {
        let dir = try makeTempDirectory("cache-replacement")
        defer {
            ListeningDatabase.invalidateReadOnlyCache()
            try? FileManager.default.removeItem(at: dir)
        }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)
        ListeningDatabase.invalidateReadOnlyCache()
        let baselineOpens = ListeningDatabase.readOnlyCacheOpenCount()
        let query = ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01")

        let first = try ListeningDatabase.load(at: url, query: query)
        let second = try ListeningDatabase.load(at: url, query: query)
        XCTAssertEqual(first.durationMilliseconds, 340_000)
        XCTAssertEqual(second.durationMilliseconds, 340_000)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 1)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheEntryCount(), 1)

        let detail = try ListeningDatabase.dayDetail(at: url, iso: "2024-01-31")
        XCTAssertEqual(detail.totalMilliseconds, 70_000)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 1)

        weak let oldDatabase = ListeningDatabase.readOnlyCachedDatabase(at: url)
        XCTAssertNotNil(oldDatabase)

        let replacement = dir.appendingPathComponent("replacement.duckdb")
        try writeDatabase(
            to: replacement,
            extraActivity: [
                V2ActivityRow(date: "2024-02-02", hour: 4, artist: "Sample Z", title: "Omega", milliseconds: 5_000, trackID: 7)
            ]
        )
        _ = try FileManager.default.replaceItemAt(url, withItemAt: replacement)

        let updated = try ListeningDatabase.load(
            at: url,
            query: ListeningQuery(startDate: "2024-02-02", endDate: "2024-02-02")
        )
        XCTAssertEqual(updated.activityCoverage, .full)
        XCTAssertEqual(updated.durationMilliseconds, 5_000)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 2)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheEntryCount(), 1)
        XCTAssertNil(oldDatabase)
        XCTAssertNotNil(ListeningDatabase.readOnlyCachedDatabase(at: url))
    }

    func testReadOnlyCacheClosesPreviousSnapshotOnSwitchAndInvalidation() throws {
        let root = try makeTempDirectory("cache-switch")
        defer {
            ListeningDatabase.invalidateReadOnlyCache()
            try? FileManager.default.removeItem(at: root)
        }
        let dirA = root.appendingPathComponent("snapshots/A", isDirectory: true)
        let dirB = root.appendingPathComponent("snapshots/B", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let urlA = dirA.appendingPathComponent("listening.duckdb")
        let urlB = dirB.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: urlA)
        try writeDatabase(to: urlB)
        ListeningDatabase.invalidateReadOnlyCache()
        let baselineOpens = ListeningDatabase.readOnlyCacheOpenCount()
        let query = ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01")

        _ = try ListeningDatabase.load(at: urlA, query: query)
        weak let handleA = ListeningDatabase.readOnlyCachedDatabase(at: urlA)
        XCTAssertNotNil(handleA)
        _ = try ListeningDatabase.dayRangeSummaries(at: urlA, startISO: "2024-01-31", endISO: "2024-02-01")
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 1)

        _ = try ListeningDatabase.load(at: urlB, query: query)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 2)
        XCTAssertNil(handleA)
        weak let handleB = ListeningDatabase.readOnlyCachedDatabase(at: urlB)
        XCTAssertNotNil(handleB)

        ListeningDatabase.invalidateReadOnlyCache()
        XCTAssertEqual(ListeningDatabase.readOnlyCacheEntryCount(), 0)
        XCTAssertNil(handleB)
    }

    func testSiblingReadersReuseSingleCachedReadOnlyDatabaseOpen() throws {
        let dir = try makeTempDirectory("cache-sibling-readers")
        defer {
            ListeningDatabase.invalidateReadOnlyCache()
            try? FileManager.default.removeItem(at: dir)
        }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)
        ListeningDatabase.invalidateReadOnlyCache()
        let baselineOpens = ListeningDatabase.readOnlyCacheOpenCount()
        let query = ListeningQuery(startDate: "2024-01-31", endDate: "2024-02-01")

        let summary = try ListeningDatabase.load(at: url, query: query)
        XCTAssertEqual(summary.durationMilliseconds, 340_000)
        weak let cached = ListeningDatabase.readOnlyCachedDatabase(at: url)
        XCTAssertNotNil(cached)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 1)

        let archive = try XCTUnwrap(SongsDatabaseReader.read(url))
        XCTAssertTrue(archive.songs.contains { $0.id == "track:1" })
        _ = CalendarDayTimelineCache.querySync(at: url, isoDay: "2024-02-01", artistFilter: .all)
        XCTAssertTrue(ListeningDatabase.readOnlyCachedDatabase(at: url) === cached)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheOpenCount(), baselineOpens + 1)
        XCTAssertEqual(ListeningDatabase.readOnlyCacheEntryCount(), 1)

        ListeningDatabase.invalidateReadOnlyCache()
        XCTAssertEqual(ListeningDatabase.readOnlyCacheEntryCount(), 0)
        XCTAssertNil(ListeningDatabase.readOnlyCachedDatabase(at: url))
        XCTAssertNil(cached)
    }

    func testCalendarQueryValidationMissingAndUnsupportedSchemaErrors() throws {
        let dir = try makeTempDirectory("calendar-errors")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try writeDatabase(to: url)

        XCTAssertThrowsError(try ListeningDatabase.dayRangeSummaries(at: url, startISO: "2024-02-02", endISO: "2024-02-01")) {
            XCTAssertEqual($0 as? ListeningDatabaseError, .invalidRange)
        }
        XCTAssertThrowsError(try ListeningDatabase.dayRangeSummaries(at: url, startISO: "2024-02-30", endISO: "2024-03-01")) {
            XCTAssertEqual($0 as? ListeningDatabaseError, .invalidRange)
        }
        XCTAssertThrowsError(try ListeningDatabase.dayDetail(at: url, iso: "not-a-day")) {
            XCTAssertEqual($0 as? ListeningDatabaseError, .invalidRange)
        }
        XCTAssertThrowsError(try ListeningDatabase.monthSummaries(at: url, yearRange: 1800...1801)) {
            XCTAssertEqual($0 as? ListeningDatabaseError, .invalidRange)
        }
        XCTAssertThrowsError(try ListeningDatabase.monthSummaries(at: url, yearRange: 1900...2100)) {
            XCTAssertEqual($0 as? ListeningDatabaseError, .invalidRange)
        }

        let missing = dir.appendingPathComponent("missing.duckdb")
        XCTAssertThrowsError(try ListeningDatabase.monthSummaries(at: missing, yearRange: 2024...2024)) {
            XCTAssertEqual($0 as? ListeningDatabaseError, .missingDatabase)
        }
        let unsupported = dir.appendingPathComponent("unsupported.duckdb")
        try writeDatabase(to: unsupported, schemaVersion: 1)
        XCTAssertThrowsError(try ListeningDatabase.dayDetail(at: unsupported, iso: "2024-01-31")) {
            XCTAssertEqual($0 as? ListeningDatabaseError, .unsupportedSchema(1))
        }
    }

    func testCalendarTotalsDoNotMultiplyDurationOnMultiArtistTracks() throws {
        let dir = try makeTempDirectory("calendar-multi-artist")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        try DuckDBTestFixture.writeV2Database(
            to: url,
            activityRows: [
                V2ActivityRow(
                    date: "2024-02-01",
                    hour: 14,
                    artist: "Artist Alpha",
                    title: "Collab Track",
                    genre: "Pop",
                    milliseconds: 120_000,
                    extraArtists: ["Artist Beta", "Artist Gamma"]
                )
            ],
            dailyAvailability: "missing"
        )

        let detail = try ListeningDatabase.dayDetail(at: url, iso: "2024-02-01")
        XCTAssertEqual(detail.totalMilliseconds, 120_000)
        XCTAssertEqual(detail.distinctArtists, 3)
        XCTAssertEqual(detail.distinctSongs, 1)

        let range = try ListeningDatabase.dayRangeSummaries(at: url, startISO: "2024-02-01", endISO: "2024-02-01")
        let daySummary = try XCTUnwrap(range.first)
        XCTAssertEqual(daySummary.milliseconds, 120_000)
        XCTAssertEqual(daySummary.distinctArtists, 3)
        XCTAssertEqual(daySummary.distinctSongs, 1)

        let months = try ListeningDatabase.monthSummaries(at: url, yearRange: 2024...2024)
        let feb = try XCTUnwrap(months.first { $0.month == 2 })
        XCTAssertEqual(feb.totalMilliseconds, 120_000)
        XCTAssertEqual(feb.peakMilliseconds, 120_000)
    }
}
