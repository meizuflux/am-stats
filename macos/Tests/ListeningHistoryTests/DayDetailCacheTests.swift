import AppKit
import XCTest
@testable import ListeningHistory

private final class DecodeCounter: @unchecked Sendable {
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

private enum DayDetailTestSupport {
    static let dashboardDate = "2024-03-15"

    static var fixtureDashboardURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("synthetic_snapshot.json")
    }

    /// Synthetic rows whose per-day totals match `synthetic_snapshot.json`.
    static func defaultDays() -> [String: [[String: Any]]] {
        func row(
            _ title: String?,
            album: String? = nil,
            artist: String?,
            genre: String? = nil,
            reason: String? = nil,
            ms: Int
        ) -> [String: Any] {
            var out: [String: Any] = ["milliseconds": ms]
            if let title { out["title"] = title }
            if let album { out["album"] = album }
            if let artist { out["artist"] = artist }
            if let genre { out["genre"] = genre }
            if let reason { out["reason"] = reason }
            return out
        }

        let march15: [[String: Any]] = [
            row("Song Alpha", album: "Album One", artist: "Artist 01", genre: "Genre 01", ms: 40_000),
            row("Song Beta", album: "Album Two", artist: "Artist 02", genre: "Genre 02", ms: 40_000),
            row(nil, album: nil, artist: nil, genre: "Genre 01", reason: "missing_title_or_album", ms: 1_800_000),
            row("Song Gamma", album: "Album Three", artist: "Artist 03", reason: "not_in_library", ms: 1_200_000)
        ]

        let march11Rows: [(String, String, String, Int)] = [
            ("Artist 06", "Genre 06", "Track 06", 480_000),
            ("Artist 07", "Genre 07", "Track 07", 420_000),
            ("Artist 08", "Genre 08", "Track 08", 360_000),
            ("Artist 09", "Genre 09", "Track 09", 300_000),
            ("Artist 10", "Genre 10", "Track 10", 240_000),
            ("Artist 11", "Genre 11", "Track 11", 180_000),
            ("Artist 12", "Genre 12", "Track 12", 120_000),
            ("Artist 13", "Genre 06", "Track 13", 60_000),
            ("Artist 14", "Genre 07", "Track 14", 30_000)
        ]
        let march11 = march11Rows.map { artist, genre, title, ms in
            row(title, album: "Album", artist: artist, genre: genre, ms: ms)
        }
        let march9 = [row("Track 04", album: "Album", artist: "Artist 04", genre: "Genre 04", ms: 120_000)]

        return [
            "2024-03-09": march9,
            "2024-03-11": march11,
            "2024-03-15": march15
        ]
    }

    static func daysData(_ days: [String: [[String: Any]]] = defaultDays()) throws -> Data {
        let doc: [String: Any] = ["schemaVersion": 1, "days": days]
        return try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys])
    }

    static func makeDirectory(
        includeDays: Bool = true,
        daysData: Data? = nil,
        includeDashboard: Bool = true,
        label: String = "day-detail-tests"
    ) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if includeDashboard {
            try FileManager.default.copyItem(
                at: fixtureDashboardURL,
                to: dir.appendingPathComponent("dashboard.json")
            )
        }
        if includeDays {
            let data = try daysData ?? self.daysData()
            try data.write(to: dir.appendingPathComponent("days.json"), options: .atomic)
        }
        return dir
    }

    static func remove(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    static func store(in dir: URL) -> DashboardStore {
        DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
    }

    static func artistIndex(named name: String, in store: DashboardStore) -> Int? {
        store.artistNames.enumerated().first { $0.element == name && !store.artistIsUnknown[$0.offset] }?.offset
    }
}

final class DayDetailCacheTests: XCTestCase {
    // MARK: - Cold / warm parity

    func testLazyAsyncLoadMatchesColdFullLoadAndReusesSnapshot() async throws {
        let dir = try DayDetailTestSupport.makeDirectory()
        defer { DayDetailTestSupport.remove(dir) }
        let dashboardPath = dir.appendingPathComponent("dashboard.json").path
        let store = DayDetailTestSupport.store(in: dir)

        let cache = DayDetailLoadCache(maxSnapshots: 2)
        let before = await cache.decodeStartCount()
        XCTAssertEqual(before, 0, "Parsing must stay lazy until a day is requested")

        let coldArchive = try XCTUnwrap(DayDetailArchive.load(beside: dashboardPath))
        let first = await cache.load(beside: dashboardPath)
        guard case let .loaded(cachedArchive, identity) = first else {
            return XCTFail("Expected loaded archive, got \(first)")
        }
        XCTAssertEqual(cachedArchive, coldArchive)
        XCTAssertEqual(identity.path, dir.appendingPathComponent("days.json").path)
        let afterFirst = await cache.decodeStartCount()
        XCTAssertEqual(afterFirst, 1)

        let second = await cache.load(beside: dashboardPath)
        guard case let .loaded(again, _) = second else {
            return XCTFail("Expected warm archive, got \(second)")
        }
        XCTAssertEqual(again, coldArchive)
        let afterSecond = await cache.decodeStartCount()
        XCTAssertEqual(afterSecond, 1, "Repeated drill-downs must reuse the decoded snapshot")

        for isoDay in ["2024-03-09", "2024-03-11", "2024-03-15"] {
            let direct = DayDetailBuilder.build(
                isoDay: isoDay, store: store, archive: coldArchive, selectedArtistIndex: nil
            )
            let cached = DayDetailBuilder.build(
                isoDay: isoDay, store: store, archive: cachedArchive, selectedArtistIndex: nil
            )
            XCTAssertNotNil(direct)
            XCTAssertEqual(cached, direct, "Cold and warm summaries must match for \(isoDay)")
            XCTAssertEqual(cached?.source, .daysFile)
            XCTAssertEqual(cached?.totalsMatchDashboard, true)
        }
    }

    func testArtistFilterUnassignedAttributionAndDailyTotalParity() throws {
        let dir = try DayDetailTestSupport.makeDirectory()
        defer { DayDetailTestSupport.remove(dir) }
        let store = DayDetailTestSupport.store(in: dir)
        let archive = try XCTUnwrap(
            DayDetailArchive.load(beside: dir.appendingPathComponent("dashboard.json").path)
        )

        let day = "2024-03-15"
        let unfiltered = try XCTUnwrap(
            DayDetailBuilder.build(isoDay: day, store: store, archive: archive, selectedArtistIndex: nil)
        )
        XCTAssertEqual(unfiltered.totalMilliseconds, 3_080_000)
        XCTAssertEqual(unfiltered.dayTotalMilliseconds, 3_080_000)
        XCTAssertTrue(unfiltered.totalsMatchDashboard)
        XCTAssertEqual(unfiltered.missingTitleRowCount, 1)
        XCTAssertEqual(unfiltered.unassignedTotalMilliseconds, 1_800_000)
        XCTAssertEqual(unfiltered.unassignedReasons.first?.code, "missing_title_or_album")
        XCTAssertEqual(unfiltered.unassignedReasons.first?.milliseconds, 1_800_000)
        XCTAssertEqual(unfiltered.songs.map(\.milliseconds), [1_800_000, 1_200_000, 40_000, 40_000])
        XCTAssertNil(unfiltered.songs.first?.title)
        XCTAssertTrue(unfiltered.songs.first?.isUnassignedArtist == true)

        // Filter to a named artist: songs, totals, and attribution stay scoped.
        let artist02 = try XCTUnwrap(DayDetailTestSupport.artistIndex(named: "Artist 02", in: store))
        let filtered = try XCTUnwrap(
            DayDetailBuilder.build(isoDay: day, store: store, archive: archive, selectedArtistIndex: artist02)
        )
        XCTAssertEqual(filtered.filteredArtistName, "Artist 02")
        XCTAssertFalse(filtered.filteredArtistIsUnassigned)
        XCTAssertEqual(filtered.totalMilliseconds, 40_000)
        XCTAssertEqual(filtered.dayTotalMilliseconds, 3_080_000)
        XCTAssertEqual(filtered.songs.map(\.title), ["Song Beta"])
        XCTAssertEqual(filtered.artists.map(\.name), ["Artist 02"])
        XCTAssertEqual(filtered.unassignedTotalMilliseconds, 0)
        XCTAssertTrue(filtered.totalsMatchDashboard)

        // Filter to the unassigned bucket.
        let unassignedIndex = try XCTUnwrap(store.artistIsUnknown.firstIndex(of: true))
        let unassigned = try XCTUnwrap(
            DayDetailBuilder.build(
                isoDay: day, store: store, archive: archive, selectedArtistIndex: unassignedIndex
            )
        )
        XCTAssertTrue(unassigned.filteredArtistIsUnassigned)
        XCTAssertEqual(unassigned.totalMilliseconds, 1_800_000)
        XCTAssertEqual(unassigned.songs.count, 1)
        XCTAssertNil(unassigned.songs[0].title)
        XCTAssertEqual(unassigned.unassignedTotalMilliseconds, 1_800_000)
        XCTAssertEqual(unassigned.attributedArtistCount, 0)
        XCTAssertEqual(unassigned.artists.map(\.isUnassigned), [true])
        XCTAssertTrue(unassigned.totalsMatchDashboard)

        // Day with no archive rows keeps dashboard totals and flags the mismatch.
        let empty = try XCTUnwrap(
            DayDetailBuilder.build(isoDay: "2024-02-14", store: store, archive: archive, selectedArtistIndex: nil)
        )
        XCTAssertEqual(empty.source, .daysFile)
        XCTAssertEqual(empty.totalMilliseconds, 0)
        XCTAssertEqual(empty.dayTotalMilliseconds, 0)
        XCTAssertFalse(empty.totalsMatchDashboard)
        XCTAssertNotNil(empty.emptyMessage)
    }

    // MARK: - Invalidation

    func testAtomicFileReplacementInvalidatesCachedSnapshot() async throws {
        let dir = try DayDetailTestSupport.makeDirectory()
        defer { DayDetailTestSupport.remove(dir) }
        let dashboardPath = dir.appendingPathComponent("dashboard.json").path
        let daysURL = dir.appendingPathComponent("days.json")
        let cache = DayDetailLoadCache(maxSnapshots: 2)

        let first = await cache.load(beside: dashboardPath)
        guard case let .loaded(archiveV1, identityV1) = first else {
            return XCTFail("Expected v1 archive, got \(first)")
        }
        XCTAssertEqual(archiveV1.rows(for: "2024-03-15")?.count, 4)

        // Same byte length, different title, written atomically (rename).
        var days = DayDetailTestSupport.defaultDays()
        var rows = try XCTUnwrap(days["2024-03-15"])
        rows[0]["title"] = "Song Omega" // same length as "Song Alpha"
        days["2024-03-15"] = rows
        let newData = try DayDetailTestSupport.daysData(days)
        try newData.write(to: daysURL, options: .atomic)

        let second = await cache.load(beside: dashboardPath)
        guard case let .loaded(archiveV2, identityV2) = second else {
            return XCTFail("Expected v2 archive, got \(second)")
        }
        XCTAssertNotEqual(identityV1, identityV2)
        XCTAssertEqual(archiveV2.rows(for: "2024-03-15")?.first?.title, "Song Omega")
        XCTAssertEqual(archiveV2.rows(for: "2024-03-15")?.count, 4)
        let decodeStarts = await cache.decodeStartCount()
        XCTAssertEqual(decodeStarts, 2)
        let cachedIdentity = await cache.cachedIdentity(forPath: daysURL.path)
        XCTAssertEqual(cachedIdentity, identityV2)
        let cachedCount = await cache.cachedSnapshotCount()
        XCTAssertEqual(cachedCount, 1)
    }

    func testInFlightDecodeOfReplacedSnapshotIsDiscardedAsStale() async throws {
        let dir = try DayDetailTestSupport.makeDirectory()
        defer { DayDetailTestSupport.remove(dir) }
        let dashboardPath = dir.appendingPathComponent("dashboard.json").path
        let daysURL = dir.appendingPathComponent("days.json")
        let counter = DecodeCounter()

        let cache = DayDetailLoadCache(maxSnapshots: 2) { data in
            let call = counter.increment()
            if call == 1 {
                Thread.sleep(forTimeInterval: 0.08)
            }
            return DayDetailArchive.decode(data)
        }

        let oldLoad = Task { await cache.load(beside: dashboardPath) }
        // Let the first detached decode enter its sleep.
        try await Task.sleep(nanoseconds: 15_000_000)

        var days = DayDetailTestSupport.defaultDays()
        var rows = try XCTUnwrap(days["2024-03-15"])
        rows[0]["title"] = "Song Omega"
        days["2024-03-15"] = rows
        try DayDetailTestSupport.daysData(days).write(to: daysURL, options: .atomic)

        let newLoad = await cache.load(beside: dashboardPath)
        guard case let .loaded(fresh, _) = newLoad else {
            return XCTFail("Expected replacement snapshot to load, got \(newLoad)")
        }
        XCTAssertEqual(fresh.rows(for: "2024-03-15")?.first?.title, "Song Omega")

        let stale = await oldLoad.value
        XCTAssertEqual(stale, .stale, "Old in-flight snapshot must not surface as current")
        let cached = await cache.cachedIdentity(forPath: daysURL.path)
        XCTAssertEqual(cached, DayDetailSnapshotIdentity(fileURL: daysURL))
        let cachedArchive = await cache.load(beside: dashboardPath)
        guard case let .loaded(cachedLoaded, _) = cachedArchive else {
            return XCTFail("Expected cached replacement archive")
        }
        XCTAssertEqual(cachedLoaded.rows(for: "2024-03-15")?.first?.title, "Song Omega")
        XCTAssertEqual(counter.value, 2)
    }

    // MARK: - Missing / corrupt files

    func testMissingAndCorruptFilesDoNotPoisonCache() async throws {
        let emptyDir = try DayDetailTestSupport.makeDirectory(includeDays: false)
        defer { DayDetailTestSupport.remove(emptyDir) }
        let missingPath = emptyDir.appendingPathComponent("dashboard.json").path
        let cache = DayDetailLoadCache(maxSnapshots: 2)

        let missing = await cache.load(beside: missingPath)
        XCTAssertEqual(missing, .missing)
        let missingDecodes = await cache.decodeStartCount()
        XCTAssertEqual(missingDecodes, 0)
        let nonDashboard = await cache.load(beside: "/tmp/not-dashboard.json")
        XCTAssertEqual(nonDashboard, .missing)
        let nilPath = await cache.load(beside: nil)
        XCTAssertEqual(nilPath, .missing)

        let dir = try DayDetailTestSupport.makeDirectory(includeDays: false)
        defer { DayDetailTestSupport.remove(dir) }
        let dashboardPath = dir.appendingPathComponent("dashboard.json").path
        let daysURL = dir.appendingPathComponent("days.json")

        try Data("{not json".utf8).write(to: daysURL)
        let corrupt = await cache.load(beside: dashboardPath)
        XCTAssertEqual(corrupt, .invalid)
        let countAfterCorrupt = await cache.cachedSnapshotCount()
        XCTAssertEqual(countAfterCorrupt, 0)

        // Valid v2 schema is rejected.
        let badSchema = Data("{\"schemaVersion\":2,\"days\":{}}".utf8)
        try badSchema.write(to: daysURL, options: .atomic)
        let invalidSchema = await cache.load(beside: dashboardPath)
        XCTAssertEqual(invalidSchema, .invalid)

        // Recover once a valid sibling is atomically written.
        try DayDetailTestSupport.daysData().write(to: daysURL, options: .atomic)
        let recovered = await cache.load(beside: dashboardPath)
        guard case .loaded = recovered else {
            return XCTFail("Expected recovered archive, got \(recovered)")
        }
        let countAfterValid = await cache.cachedSnapshotCount()
        XCTAssertEqual(countAfterValid, 1)

        // Replacing a valid snapshot with corrupt data invalidates the old entry.
        try Data("[]".utf8).write(to: daysURL, options: .atomic)
        let corruptAgain = await cache.load(beside: dashboardPath)
        XCTAssertEqual(corruptAgain, .invalid)
        let countAfterInvalidation = await cache.cachedSnapshotCount()
        XCTAssertEqual(countAfterInvalidation, 0)
        let decodes = await cache.decodeStartCount()
        XCTAssertEqual(decodes, 4)
    }

    // MARK: - Coalescing and bounds

    func testDuplicateConcurrentLoadsShareOneDecode() async throws {
        let dir = try DayDetailTestSupport.makeDirectory()
        defer { DayDetailTestSupport.remove(dir) }
        let dashboardPath = dir.appendingPathComponent("dashboard.json").path
        let counter = DecodeCounter()
        let cache = DayDetailLoadCache(maxSnapshots: 2) { data in
            _ = counter.increment()
            Thread.sleep(forTimeInterval: 0.08)
            return DayDetailArchive.decode(data)
        }

        let results = await withTaskGroup(of: DayDetailLoadResult.self) { group in
            for _ in 0..<8 {
                group.addTask { await cache.load(beside: dashboardPath) }
            }
            var out: [DayDetailLoadResult] = []
            for await result in group { out.append(result) }
            return out
        }
        XCTAssertEqual(results.count, 8)
        for result in results {
            guard case .loaded = result else {
                return XCTFail("Expected loaded result, got \(result)")
            }
        }
        XCTAssertEqual(counter.value, 1, "Concurrent duplicate loads must coalesce")
        let starts = await cache.decodeStartCount()
        XCTAssertEqual(starts, 1)
        let cachedCount = await cache.cachedSnapshotCount()
        XCTAssertEqual(cachedCount, 1)
    }

    func testBoundedSnapshotCacheEvictsLeastRecentlyUsed() async throws {
        let dirA = try DayDetailTestSupport.makeDirectory(label: "day-detail-lru-a")
        let dirB = try DayDetailTestSupport.makeDirectory(label: "day-detail-lru-b")
        let dirC = try DayDetailTestSupport.makeDirectory(label: "day-detail-lru-c")
        defer {
            DayDetailTestSupport.remove(dirA)
            DayDetailTestSupport.remove(dirB)
            DayDetailTestSupport.remove(dirC)
        }
        let pathA = dirA.appendingPathComponent("dashboard.json").path
        let pathB = dirB.appendingPathComponent("dashboard.json").path
        let pathC = dirC.appendingPathComponent("dashboard.json").path
        let cache = DayDetailLoadCache(maxSnapshots: 2)

        _ = await cache.load(beside: pathA)
        _ = await cache.load(beside: pathB)
        let countAB = await cache.cachedSnapshotCount()
        XCTAssertEqual(countAB, 2)

        // Touch A so B becomes least recently used.
        _ = await cache.load(beside: pathA)
        _ = await cache.load(beside: pathC)
        let countC = await cache.cachedSnapshotCount()
        XCTAssertEqual(countC, 2)
        let identityA = await cache.cachedIdentity(forPath: dirA.appendingPathComponent("days.json").path)
        let identityB = await cache.cachedIdentity(forPath: dirB.appendingPathComponent("days.json").path)
        let identityC = await cache.cachedIdentity(forPath: dirC.appendingPathComponent("days.json").path)
        XCTAssertNotNil(identityA)
        XCTAssertNil(identityB)
        XCTAssertNotNil(identityC)

        // A is still warm; reloading B decodes again.
        let decodeStartsBefore = await cache.decodeStartCount()
        _ = await cache.load(beside: pathA)
        let decodeStartsWarmA = await cache.decodeStartCount()
        XCTAssertEqual(decodeStartsWarmA, decodeStartsBefore)
        _ = await cache.load(beside: pathB)
        let decodeStartsReloadB = await cache.decodeStartCount()
        XCTAssertEqual(decodeStartsReloadB, decodeStartsBefore + 1)
        let finalCount = await cache.cachedSnapshotCount()
        XCTAssertEqual(finalCount, 2)
    }

    // MARK: - View integration and stale results

    @MainActor
    func testViewLoadsAsyncSummaryAndFallsBackForMissingDaysFile() async throws {
        let dir = try DayDetailTestSupport.makeDirectory()
        defer { DayDetailTestSupport.remove(dir) }
        let dashboardPath = dir.appendingPathComponent("dashboard.json").path
        let store = DayDetailTestSupport.store(in: dir)

        let view = DayDetailView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        view.loadCache = DayDetailLoadCache(maxSnapshots: 2)

        let task = view.load(
            isoDay: "2024-03-15",
            store: store,
            dashboardPath: dashboardPath,
            selectedArtistIndex: nil,
            canStepPrevious: true,
            canStepNext: false
        )
        XCTAssertEqual(view.summary?.source, .loadingDaysFile)
        XCTAssertEqual(view.summary?.totalMilliseconds, 3_080_000)
        await task?.value

        let expected = DayDetailBuilder.build(
            isoDay: "2024-03-15",
            store: store,
            archive: try XCTUnwrap(DayDetailArchive.load(beside: dashboardPath)),
            selectedArtistIndex: nil
        )
        XCTAssertEqual(view.summary, expected)
        XCTAssertEqual(view.summary?.source, .daysFile)
        XCTAssertEqual(view.displayedSongRows.count, 4)
        XCTAssertEqual(view.displayedArtistRows.count, 4)

        // Missing days.json falls back to dashboard aggregates with matching total.
        let noDaysDir = try DayDetailTestSupport.makeDirectory(includeDays: false)
        defer { DayDetailTestSupport.remove(noDaysDir) }
        let noDaysPath = noDaysDir.appendingPathComponent("dashboard.json").path
        let fallbackTask = view.load(
            isoDay: "2024-03-15",
            store: store,
            dashboardPath: noDaysPath,
            selectedArtistIndex: nil,
            canStepPrevious: false,
            canStepNext: true
        )
        await fallbackTask?.value
        XCTAssertEqual(view.summary?.source, .legacyFallback)
        XCTAssertEqual(view.summary?.dayTotalMilliseconds, 3_080_000)
        XCTAssertEqual(view.summary?.totalMilliseconds, 3_080_000)
        XCTAssertTrue(view.summary?.totalsMatchDashboard == true)
    }

    @MainActor
    func testRapidDayClicksDiscardStaleCompletion() async throws {
        let slowDir = try DayDetailTestSupport.makeDirectory(label: "day-detail-slow")
        let fastDir = try DayDetailTestSupport.makeDirectory(label: "day-detail-fast")
        defer {
            DayDetailTestSupport.remove(slowDir)
            DayDetailTestSupport.remove(fastDir)
        }

        var slowDays = DayDetailTestSupport.defaultDays()
        var slowRows = try XCTUnwrap(slowDays["2024-03-15"])
        slowRows[0]["title"] = "SlowMarker Title"
        slowDays["2024-03-15"] = slowRows
        try DayDetailTestSupport.daysData(slowDays).write(
            to: slowDir.appendingPathComponent("days.json"), options: .atomic
        )

        var fastDays = DayDetailTestSupport.defaultDays()
        var fastRows = try XCTUnwrap(fastDays["2024-03-15"])
        fastRows[0]["title"] = "FastMarker Title"
        fastDays["2024-03-15"] = fastRows
        try DayDetailTestSupport.daysData(fastDays).write(
            to: fastDir.appendingPathComponent("days.json"), options: .atomic
        )

        let marker = Data("SlowMarker".utf8)
        let cache = DayDetailLoadCache(maxSnapshots: 2) { data in
            if data.range(of: marker) != nil {
                Thread.sleep(forTimeInterval: 0.08)
            }
            return DayDetailArchive.decode(data)
        }
        let store = DayDetailTestSupport.store(in: slowDir)
        let view = DayDetailView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        view.loadCache = cache

        let slowTask = view.load(
            isoDay: "2024-03-15",
            store: store,
            dashboardPath: slowDir.appendingPathComponent("dashboard.json").path,
            selectedArtistIndex: nil,
            canStepPrevious: true,
            canStepNext: false
        )
        try await Task.sleep(nanoseconds: 15_000_000)

        let fastTask = view.load(
            isoDay: "2024-03-11",
            store: store,
            dashboardPath: fastDir.appendingPathComponent("dashboard.json").path,
            selectedArtistIndex: nil,
            canStepPrevious: true,
            canStepNext: true
        )
        await fastTask?.value
        XCTAssertEqual(view.summary?.isoDay, "2024-03-11")
        XCTAssertEqual(view.summary?.source, .daysFile)
        XCTAssertEqual(view.summary?.totalMilliseconds, 2_190_000)

        // Let the slower earlier request finish; it must not overwrite the newer click.
        await slowTask?.value
        XCTAssertEqual(view.summary?.isoDay, "2024-03-11")
        XCTAssertEqual(view.summary?.totalMilliseconds, 2_190_000)
        XCTAssertFalse(view.displayedSongRows.contains { $0.title == "SlowMarker Title" })
    }

    @MainActor
    func testRapidArtistFilterChangesDiscardStaleCompletion() async throws {
        let dir = try DayDetailTestSupport.makeDirectory(label: "day-detail-filter-race")
        defer { DayDetailTestSupport.remove(dir) }
        let dashboardPath = dir.appendingPathComponent("dashboard.json").path
        let store = DayDetailTestSupport.store(in: dir)

        let marker = Data("SlowMarker".utf8)
        var delayedDays = DayDetailTestSupport.defaultDays()
        var rows = try XCTUnwrap(delayedDays["2024-03-15"])
        rows[0]["title"] = "SlowMarker Title"
        delayedDays["2024-03-15"] = rows
        try DayDetailTestSupport.daysData(delayedDays).write(
            to: dir.appendingPathComponent("days.json"), options: .atomic
        )

        let cache = DayDetailLoadCache(maxSnapshots: 2) { data in
            if data.range(of: marker) != nil {
                Thread.sleep(forTimeInterval: 0.08)
            }
            return DayDetailArchive.decode(data)
        }
        let view = DayDetailView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        view.loadCache = cache

        let unfilteredTask = view.load(
            isoDay: "2024-03-15",
            store: store,
            dashboardPath: dashboardPath,
            selectedArtistIndex: nil,
            canStepPrevious: false,
            canStepNext: false
        )
        try await Task.sleep(nanoseconds: 15_000_000)

        // Switch to the named artist filter before the slow unfiltered load completes.
        let artistIndex = try XCTUnwrap(DayDetailTestSupport.artistIndex(named: "Artist 02", in: store))
        let filteredTask = view.load(
            isoDay: "2024-03-15",
            store: store,
            dashboardPath: dashboardPath,
            selectedArtistIndex: artistIndex,
            canStepPrevious: false,
            canStepNext: false
        )
        await filteredTask?.value
        await unfilteredTask?.value

        XCTAssertEqual(view.summary?.filteredArtistName, "Artist 02")
        XCTAssertEqual(view.summary?.totalMilliseconds, 40_000)
        XCTAssertEqual(view.displayedSongRows.map(\.title), ["Song Beta"])
    }

    func testStaleOrFailedOldDecodeDoesNotEvictNewerCachedSnapshot() async throws {
        let dir = try DayDetailTestSupport.makeDirectory(includeDashboard: false)
        defer { DayDetailTestSupport.remove(dir) }
        let fileURL = dir.appendingPathComponent("days.json")

        let v1Data = try DayDetailTestSupport.daysData([
            "2024-03-10": [["title": "V1 Track", "album": "Alb", "artist": "Art", "genre": "Pop", "reason": "", "milliseconds": 1_000]]
        ])
        let v2Data = try DayDetailTestSupport.daysData([
            "2024-03-10": [["title": "V2 Track", "album": "Alb", "artist": "Art", "genre": "Pop", "reason": "", "milliseconds": 2_000]]
        ])
        try v1Data.write(to: fileURL, options: .atomic)

        let startedV1 = AsyncStream<Void>.makeStream()
        let releaseV1 = AsyncStream<Void>.makeStream()

        final class Gate: @unchecked Sendable {
            private let lock = NSLock()
            private var first = true
            func takeFirst() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                let value = first
                first = false
                return value
            }
        }
        let gate = Gate()

        let cache = DayDetailLoadCache(maxSnapshots: 2) { data in
            if gate.takeFirst() {
                startedV1.continuation.yield()
                startedV1.continuation.finish()
                // Wait synchronously on the detached decode thread until V2 is cached.
                let sem = DispatchSemaphore(value: 0)
                Task {
                    for await _ in releaseV1.stream { break }
                    sem.signal()
                }
                sem.wait()
                return nil // Simulate a failed/invalid old decode completing late.
            }
            return DayDetailArchive.decode(data)
        }

        let oldTask = Task { await cache.load(fileURL: fileURL) }
        for await _ in startedV1.stream { break }

        // Atomically replace with V2 and populate cache with V2 while V1 is still decoding.
        let tmp = dir.appendingPathComponent("days.v2.tmp")
        try v2Data.write(to: tmp, options: .atomic)
        _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tmp)

        let v2Result = await cache.load(fileURL: fileURL)
        guard case let .loaded(v2Archive, v2Identity) = v2Result else {
            releaseV1.continuation.finish()
            return XCTFail("Expected V2 loaded, got \(v2Result)")
        }
        XCTAssertEqual(v2Archive.rows(for: "2024-03-10")?.first?.milliseconds, 2_000)

        // Release the late-failing V1 decode; it must NOT evict V2 from the cache.
        releaseV1.continuation.yield()
        releaseV1.continuation.finish()
        let oldResult = await oldTask.value
        XCTAssertEqual(oldResult, .invalid)

        let cachedAfter = await cache.cachedIdentity(forPath: fileURL.path)
        XCTAssertEqual(cachedAfter, v2Identity, "Late V1 failure must not evict newer cached V2 snapshot")
        let countAfter = await cache.cachedSnapshotCount()
        XCTAssertEqual(countAfter, 1)
    }

    func testStaleCompletionAfterClearDoesNotDropNewerInFlightTask() async throws {
        let dir = try DayDetailTestSupport.makeDirectory(includeDashboard: false)
        defer { DayDetailTestSupport.remove(dir) }
        let fileURL = dir.appendingPathComponent("days.json")
        try DayDetailTestSupport.daysData().write(to: fileURL, options: .atomic)

        let decodedCalls = DecodeCounter()
        let oldDecodeStarted = AsyncStream<Void>.makeStream()
        let releaseOldDecode = DispatchSemaphore(value: 0)
        let releaseNewDecodes = DispatchSemaphore(value: 0)

        let cache = DayDetailLoadCache(maxSnapshots: 2) { data in
            let call = decodedCalls.increment()
            if call == 1 {
                oldDecodeStarted.continuation.yield()
                oldDecodeStarted.continuation.finish()
                releaseOldDecode.wait()
            } else {
                releaseNewDecodes.wait()
            }
            return DayDetailArchive.decode(data)
        }

        let oldLoad = Task { await cache.load(fileURL: fileURL) }
        for await _ in oldDecodeStarted.stream { break }

        await cache.clear()
        let newLoad = Task { await cache.load(fileURL: fileURL) }

        let deadline = Date().addingTimeInterval(2)
        while decodedCalls.value < 2 && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(decodedCalls.value, 2)

        releaseOldDecode.signal()
        let oldResult = await oldLoad.value
        XCTAssertEqual(oldResult, .cancelled)

        // A third load must coalesce with the newer in-flight decode; if the
        // stale completion removed the newer task entry, it would start a third.
        let coalescedLoad = Task { await cache.load(fileURL: fileURL) }
        try await Task.sleep(nanoseconds: 15_000_000)
        let startsAfterStaleCompletion = await cache.decodeStartCount()
        XCTAssertEqual(startsAfterStaleCompletion, 2, "Stale completion must not remove newer in-flight task")

        releaseNewDecodes.signal()
        releaseNewDecodes.signal()
        releaseNewDecodes.signal()
        let newResult = await newLoad.value
        let coalescedResult = await coalescedLoad.value
        guard case .loaded = newResult else {
            return XCTFail("Expected new load to succeed, got \(newResult)")
        }
        guard case .loaded = coalescedResult else {
            return XCTFail("Expected coalesced load to succeed, got \(coalescedResult)")
        }
        let finalStarts = await cache.decodeStartCount()
        XCTAssertEqual(finalStarts, 2)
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
        let dir = try DayDetailTestSupport.makeDirectory(includeDays: false)
        defer { DayDetailTestSupport.remove(dir) }
        let store = DayDetailTestSupport.store(in: dir)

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
}
