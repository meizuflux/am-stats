import DuckDB
import XCTest
@testable import ListeningHistory

final class HomeDashboardReaderTests: XCTestCase {
    private func fixture(
        nullGenre: Bool = false,
        withPlaylist: Bool = false
    ) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listening.duckdb")
        let genre: String? = nullGenre ? nil : "Pop"
        try DuckDBTestFixture.writeV2Database(
            to: url,
            activityRows: [
                V2ActivityRow(date: "2024-02-01", hour: 1, artist: "A B", title: "One", genre: genre, milliseconds: 1_000,
                              playlistRef: withPlaylist ? "pl-1" : nil, playlistTitle: withPlaylist ? "Synthetic Mix" : nil),
                V2ActivityRow(date: "2024-02-01", hour: 2, artist: "A B", title: "Two", genre: genre, milliseconds: 2_000),
                V2ActivityRow(date: "2024-02-01", hour: 3, artist: "A   b", title: "One", genre: genre, milliseconds: 4_000),
                V2ActivityRow(date: "2024-02-01", hour: 4, artist: "A-B", title: "One", genre: genre, milliseconds: 5_000),
                V2ActivityRow(date: "2024-02-01", hour: 5, artist: nil, title: nil, genre: nil, milliseconds: 6_000),
                V2ActivityRow(date: "2024-02-02", hour: 6, artist: nil, title: nil, genre: nil, milliseconds: 7_000)
            ],
            dailyAvailability: "missing"
        )
        return url
    }

    private func request(_ artist: String? = nil) -> HomeDatabaseRequest {
        HomeDatabaseRequest(sourcePath: "dashboard.json", startDate: "2024-01-31", endDate: "2024-02-01",
                            priorStartDate: nil, priorEndDate: nil, priorLabel: nil, priorSuffix: nil,
                            artist: artist)
    }

    func testProjectionMatchesDashboardAndPreservesUnassignedTime() async throws {
        let url = try fixture()
        let day = "2024-02-01"
        let endDate = try XCTUnwrap(CivilDate.parseISO(day))
        var rows: [DashboardRow] = []
        try ListeningDatabase.withReadOnlySession(at: url) { session in
            let fetched = try XCTUnwrap(session.dashboardRows(startDate: day, endDate: day))
            rows = fetched
            XCTAssertEqual(fetched.reduce(Int64(0)) { $0 + $1.milliseconds }, 18_000)
            let scoped = DashboardStore(rawRows: fetched, endDate: endDate)
            XCTAssertEqual(scoped.snapshot.unassignedArtist?.milliseconds, 6_000)
            XCTAssertThrowsError(try session.dashboardRows(startDate: "2024-02-02", endDate: day))
            XCTAssertThrowsError(try session.dashboardRows(startDate: "1900-01-01", endDate: day))
        }
        let state = await HomeDatabaseLoader.load(beside: url.path, request: request())
        XCTAssertEqual(state?.current.activityCoverage, .partial)
        let genres = try XCTUnwrap(state?.genres)
        XCTAssertEqual(genres.items, DashboardStore(rawRows: rows, endDate: endDate).snapshot.genreBreakdown)
        XCTAssertEqual(genres.totalMilliseconds, 18_000)
    }

    func testCanonicalArtistWindowSharesUnknownGenreAndUnknownArtist() async throws {
        let url = try fixture()
        let state = await HomeDatabaseLoader.load(url: url, request: request("a   B"))
        let item = try XCTUnwrap(state?.genres?.items.first)
        XCTAssertEqual(item.milliseconds, 7_000)
        XCTAssertEqual(item.windowMilliseconds, 12_000)
        XCTAssertEqual(item.shareOfWindowGenre, 7.0 / 12, accuracy: 0.00001)

        // Unknown artist scope works directly in DuckDB instead of returning nil.
        let unknownArtistReq = HomeDatabaseRequest(
            sourcePath: "dashboard.json",
            startDate: "2024-02-01",
            endDate: "2024-02-01",
            priorStartDate: nil,
            priorEndDate: nil,
            priorLabel: nil,
            priorSuffix: nil,
            artist: nil,
            artistIsUnknown: true
        )
        let unknownState = await HomeDatabaseLoader.load(url: url, request: unknownArtistReq)
        XCTAssertEqual(unknownState?.current.durationMilliseconds, 6_000)
        XCTAssertEqual(unknownState?.current.distinctArtists, 0)
        XCTAssertEqual(unknownState?.genres?.totalMilliseconds, 6_000)

        let unknown = try fixture(nullGenre: true)
        let all = await HomeDatabaseLoader.load(url: unknown, request: request())
        XCTAssertEqual(all?.genres?.items.count, 1)
        XCTAssertEqual(all?.genres?.items.first?.isUnknown, true)
        XCTAssertEqual(all?.genres?.items.first?.milliseconds, 18_000)
    }

    func testProgressiveLoaderPublishesCurrentBeforeDeferredStages() async throws {
        let url = try fixture(withPlaylist: true)
        final class StageRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var stages: [HomeDatabaseLoadStage] = []
            func append(_ stage: HomeDatabaseLoadStage) { lock.withLock { stages.append(stage) } }
            func snapshot() -> [HomeDatabaseLoadStage] { lock.withLock { stages } }
        }
        let genreGate = DispatchSemaphore(value: 0)
        let recorder = StageRecorder()
        HomeDatabaseLoader.setStageHook { stage in
            recorder.append(stage)
            if stage == .genres {
                genreGate.wait()
            }
        }
        defer {
            genreGate.signal()
            HomeDatabaseLoader.setStageHook(nil)
        }

        let req = HomeDatabaseRequest(
            sourcePath: "dashboard.json",
            startDate: "2024-02-01",
            endDate: "2024-02-01",
            priorStartDate: nil,
            priorEndDate: nil,
            priorLabel: nil,
            priorSuffix: nil,
            artist: nil
        )
        let progress = HomeDatabaseLoader.loadProgressively(url: url, request: req)
        var updates: [HomeDatabaseState] = []
        for await update in progress.updates {
            updates.append(update)
            if updates.count == 1 {
                XCTAssertEqual(update.current.durationMilliseconds, 18_000)
                XCTAssertEqual(update.current.heatmap.coverage, .full)
                XCTAssertTrue(update.isPending(.genres))
                XCTAssertTrue(update.isPending(.playlists))
                XCTAssertFalse(update.isComplete)
                genreGate.signal()
            }
        }
        let completed = await progress.completion.value
        let finalState = try XCTUnwrap(completed)
        XCTAssertTrue(finalState.isComplete)
        XCTAssertEqual(finalState.current.durationMilliseconds, 18_000)
        XCTAssertEqual(finalState.genres?.totalMilliseconds, 18_000)
        XCTAssertEqual(finalState.playlists?.map(\.title), ["Synthetic Mix"])
        XCTAssertGreaterThanOrEqual(updates.count, 2)
        XCTAssertEqual(recorder.snapshot(), [.genres, .playlists])
    }

    @MainActor
    func testAllTimeDistinctSongsAndPreloadEmitSidebarCount() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("listening.duckdb")
        try DuckDBTestFixture.writeV2Database(
            to: dbURL,
            activityRows: [
                V2ActivityRow(date: "2024-01-01", hour: 10, artist: "Alpha", title: "Song One", milliseconds: 60_000, trackID: 1),
                V2ActivityRow(date: "2024-01-02", hour: 11, artist: "Beta", title: "Song Two", milliseconds: 60_000, trackID: 2)
            ],
            dailyAvailability: "missing"
        )

        XCTAssertEqual(try ListeningDatabase.allTimeDistinctSongs(at: dbURL), 2)

        let coordinator = DashboardPreloadCoordinator()
        let gotCount = expectation(description: "preload emits archiveSongCount")
        var observed: Int?
        coordinator.start(beside: dbURL.path) { update in
            if case .archiveSongCount(let count) = update {
                observed = count
                gotCount.fulfill()
            }
        }
        await fulfillment(of: [gotCount], timeout: 5.0)
        XCTAssertEqual(observed, 2)
    }

    func testMultiIDCanonicalArtistDoesNotDoubleCountHeatmapOrGenres() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("listening.duckdb")
        try DuckDBTestFixture.writeV2Database(
            to: dbURL,
            activityRows: [
                V2ActivityRow(
                    date: "2024-02-01",
                    hour: 10,
                    artist: "A B",
                    title: "Shared Credit Song",
                    genre: "Pop",
                    milliseconds: 10_000,
                    trackID: 1
                )
            ],
            dailyAvailability: "missing"
        )
        // Add a second artist row with the same canonical key and credit both IDs on track 1.
        do {
            let db = try Database(store: .file(at: dbURL))
            let con = try db.connect()
            try con.execute("""
                INSERT INTO source_rows VALUES (9001, 3, 9001, 0, 'included', NULL);
                INSERT INTO observations (row_id, artist, artist_key) VALUES (9001, 'A   b', 'a b');
                INSERT INTO artists VALUES (99, 9001, 'cat-99', 'A   b', 'a b');
                INSERT INTO track_artists VALUES (1, 2, 99, 'A   b', 'featured');
                CHECKPOINT;
                """)
        }
        ListeningDatabase.invalidateReadOnlyCache()

        let req = HomeDatabaseRequest(
            sourcePath: dbURL.path,
            startDate: "2024-02-01",
            endDate: "2024-02-01",
            priorStartDate: nil,
            priorEndDate: nil,
            priorLabel: nil,
            priorSuffix: nil,
            artist: "A B"
        )
        let loaded = await HomeDatabaseLoader.load(url: dbURL, request: req)
        let state = try XCTUnwrap(loaded)
        XCTAssertEqual(state.current.durationMilliseconds, 10_000)
        // 2024-02-01 is Thursday -> weekday index 3.
        XCTAssertEqual(state.current.heatmap.values[3][10], 10_000)
        XCTAssertEqual(state.genres?.totalMilliseconds, 10_000)
        XCTAssertEqual(state.genres?.items.first?.milliseconds, 10_000)
    }

    func testGenresStageFailureIsRecordedWithoutFailingOtherStages() async throws {
        let url = try fixture(withPlaylist: true)
        // Genres query reads v_fact_genres; the current summary and playlists
        // queries do not, so dropping it isolates the genres stage.
        try DuckDBTestFixture.executeSQL("DROP VIEW v_fact_genres", on: url)
        ListeningDatabase.invalidateReadOnlyCache()

        let loaded = await HomeDatabaseLoader.load(url: url, request: request())
        let state = try XCTUnwrap(loaded)
        XCTAssertEqual(state.failedStages, [.genres])
        XCTAssertNil(state.genres)
        XCTAssertEqual(state.current.durationMilliseconds, 18_000)
        XCTAssertEqual(state.playlists?.map(\.title), ["Synthetic Mix"])
        XCTAssertTrue(state.isComplete)
    }

    func testPlaylistsStageFailureIsRecordedWithoutFailingOtherStages() async throws {
        let url = try fixture(withPlaylist: true)
        // Playlists query reads playlist_items; genres and the current
        // summary do not, so renaming it isolates the playlists stage.
        try DuckDBTestFixture.executeSQL(
            "ALTER TABLE playlist_items RENAME TO playlist_items_broken", on: url)
        ListeningDatabase.invalidateReadOnlyCache()

        let loaded = await HomeDatabaseLoader.load(url: url, request: request())
        let state = try XCTUnwrap(loaded)
        XCTAssertEqual(state.failedStages, [.playlists])
        XCTAssertNil(state.playlists)
        XCTAssertEqual(state.current.durationMilliseconds, 18_000)
        XCTAssertEqual(state.genres?.totalMilliseconds, 18_000)
        XCTAssertTrue(state.isComplete)
    }
}
