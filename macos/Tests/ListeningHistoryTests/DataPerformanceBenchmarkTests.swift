#if AM_STATS_BENCHMARKS
import Darwin
import Foundation
import XCTest
@testable import ListeningHistory

/// Opt-in synthetic data-layer performance and retention benchmark.
/// Run with `AM_STATS_DATA_PERF=1 swift test -Xswiftc -DAM_STATS_BENCHMARKS --filter DataPerformanceBenchmarkTests`.
/// Compiled only when AM_STATS_BENCHMARKS is defined, matching PerformanceBenchmarkTests;
/// uses only generated synthetic fixtures and prints aggregate timings and memory.
final class DataPerformanceBenchmarkTests: XCTestCase {
    private static let enabled = ProcessInfo.processInfo.environment["AM_STATS_DATA_PERF"] == "1"

    private struct Fixture {
        let dir: URL
        let dirAlt: URL
        let dashboardPath: String
        let rows: [DashboardRow]
        let songs: SongsArchive
        let days: DayDetailArchive
        let totalMilliseconds: Int64

        var sizes: String {
            let names = ["dashboard.json", "songs.json", "days.json"]
            return names.map { name -> String in
                let url = dir.appendingPathComponent(name)
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return "\(name)=\(size / 1024)KB"
            }.joined(separator: " ")
        }
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[sorted.count / 2]
    }

    private func report(_ name: String, _ values: [Double]) -> Double {
        let med = Self.median(values)
        let detail = String(format: "%.2f", med)
        let spread = values.map { String(format: "%.2f", $0) }.joined(separator: ", ")
        print("BENCH \(name)\t\(detail) ms\t[\(spread)]")
        return med
    }

    private func measure(_ name: String, trials: Int = 5, _ body: () -> Int) -> Int {
        var values: [Double] = []
        var checksum = 0
        for _ in 0..<max(1, trials) {
            let start = DispatchTime.now().uptimeNanoseconds
            checksum &+= body()
            let end = DispatchTime.now().uptimeNanoseconds
            values.append(Double(end - start) / 1_000_000)
        }
        _ = report(name, values)
        return checksum
    }

    private func measureAsync(_ name: String, trials: Int = 5, _ body: () async -> Int) async -> Int {
        var values: [Double] = []
        var checksum = 0
        for _ in 0..<max(1, trials) {
            let start = DispatchTime.now().uptimeNanoseconds
            checksum &+= await body()
            let end = DispatchTime.now().uptimeNanoseconds
            values.append(Double(end - start) / 1_000_000)
        }
        _ = report(name, values)
        return checksum
    }

    private func physFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Double(info.phys_footprint) / 1_048_576.0
    }

    private func logMemory(_ label: String) {
        print(String(format: "MEM %@\tphys=%.2f MB\trss=%.2f MB", label, physFootprintMB(), Double(currentRSSBytes()) / 1_048_576.0))
    }

    private func currentRSSBytes() -> UInt64 {
        var info = mach_task_basic_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), rebound, &count)
            }
        }
        return result == KERN_SUCCESS ? info.resident_size : 0
    }

    private func makeFixture() throws -> Fixture {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("data-perf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let endDate = CivilDate(year: 2025, month: 12, day: 31)
        let endDay = endDate.dayNumber
        let dayCount = 1500
        let artistCount = 320
        let albumCount = 600
        let songCount = 8_000
        let genreCount = 24
        let startDay = endDay - dayCount + 1
        let dates = (0..<dayCount).map { CivilDate.fromDayNumber(startDay + $0).isoString }
        func artistName(_ idx: Int) -> String { "Artist \(String(format: "%03d", idx % artistCount))" }
        func albumArtistIndex(_ albumIdx: Int) -> Int { (albumIdx * 7) % artistCount }
        func albumName(_ albumIdx: Int) -> String { "Album \(String(format: "%03d", albumIdx % albumCount))" }
        func songTitle(_ idx: Int) -> String { "Track \(String(format: "%05d", idx))" }
        func songArtistIndex(_ idx: Int) -> Int { albumArtistIndex(idx % albumCount) }

        var rows: [DashboardRow] = []
        rows.reserveCapacity(dayCount * 90)
        var total: Int64 = 0
        for (dayIndex, date) in dates.enumerated() {
            for row in 0..<90 {
                let artist: String? = (dayIndex * 31 + row * 7) % 97 == 0
                    ? nil
                    : artistName((dayIndex * 7 + row * 13) % artistCount)
                let genre = "Genre \(String(format: "%02d", (row * 5 + dayIndex) % genreCount))"
                let ms = Int64(60_000 + ((dayIndex * 137 + row * 911) % 1_800_000))
                rows.append(DashboardRow(date: date, artist: artist, genre: genre, milliseconds: ms))
                total += ms
            }
        }

        let months = ["2025-01", "2025-02", "2025-03", "2025-04", "2025-05", "2025-06", "2025-07", "2025-08"]
        var songs: [SongRecord] = []
        songs.reserveCapacity(songCount)
        for i in 0..<songCount {
            let monthEntries = months.enumerated().map { idx, month in
                SongMonth(
                    month: month,
                    plays: (i * (idx + 3)) % 120,
                    skips: (i + idx) % 7,
                    milliseconds: Int64((i % 40 + idx + 1) * 30_000)
                )
            }
            songs.append(SongRecord(
                id: "song-\(String(format: "%05d", i))",
                title: songTitle(i),
                artist: i % 43 == 0 ? nil : artistName(songArtistIndex(i)),
                months: monthEntries
            ))
        }
        let songsArchive = SongsArchive(schemaVersion: 1, through: endDate.isoString, songs: songs)

        var dayRows: [String: [DayDetailRow]] = [:]
        dayRows.reserveCapacity(dayCount)
        for (dayIndex, date) in dates.enumerated() {
            var detail: [DayDetailRow] = []
            detail.reserveCapacity(8)
            for row in 0..<8 {
                let songIdx = (dayIndex * 37 + row * 211) % songCount
                let albumIdx = songIdx % albumCount
                let artistIdx = albumArtistIndex(albumIdx)
                let missingAlbum = (dayIndex + row) % 29 == 0
                detail.append(DayDetailRow(
                    title: songTitle(songIdx),
                    album: missingAlbum ? nil : albumName(albumIdx),
                    artist: artistName(artistIdx),
                    genre: "Genre \(String(format: "%02d", artistIdx % genreCount))",
                    reason: missingAlbum ? "missing_title_or_album" : nil,
                    milliseconds: Int64(30_000 + ((dayIndex * 53 + row * 97) % 240_000)),
                    plays: (dayIndex + row) % 5,
                    skips: row % 2
                ))
            }
            dayRows[date] = detail
        }
        let daysArchive = DayDetailArchive(
            days: dayRows,
            playCoverage: DayPlayCoverage(
                available: true,
                through: endDate.isoString,
                matchedDayRows: dayCount * 8,
                unmatchedDayRows: 0,
                ambiguousKeys: 0,
                unavailableReason: nil
            )
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(DashboardDocument(schemaVersion: 1, endDate: endDate.isoString, rows: rows))
            .write(to: dir.appendingPathComponent("dashboard.json"))
        try encoder.encode(songsArchive).write(to: dir.appendingPathComponent("songs.json"))
        try encoder.encode(DayDetailDocument(schemaVersion: 1, days: dayRows, playCoverage: daysArchive.playCoverage))
            .write(to: dir.appendingPathComponent("days.json"))

        let dirAlt = FileManager.default.temporaryDirectory
            .appendingPathComponent("data-perf-alt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dirAlt, withIntermediateDirectories: true)
        for name in ["dashboard.json", "songs.json", "days.json"] {
            try FileManager.default.copyItem(
                at: dir.appendingPathComponent(name),
                to: dirAlt.appendingPathComponent(name)
            )
        }

        return Fixture(
            dir: dir,
            dirAlt: dirAlt,
            dashboardPath: dir.appendingPathComponent("dashboard.json").path,
            rows: rows,
            songs: songsArchive,
            days: daysArchive,
            totalMilliseconds: total
        )
    }

    private func pageChecksum(_ page: MusicDetailPage) -> Int {
        switch page {
        case .artist(let artist):
            return artist.songs.count + artist.albums.count
        case .album(let album):
            return album.tracks.count + album.rowCount
        case .song(let song):
            return (song.observed?.observationDates.count ?? 0) + (song.observed?.rowsWithMissingAlbum ?? 0)
        case .songChoices(_, _, let candidates):
            return candidates.count
        case .albumChoices(_, let candidates):
            return candidates.count
        case .unavailable:
            return -1
        }
    }

    private func loadOnce(path: String, cache: MusicDetailIndexCache) async -> Bool {
        await SongExplorerLoadCache.shared.clear()
        let songs = await SongsArchive.loadPrepared(beside: path)
        guard case .loaded = songs else { return false }
        weak var weakStore: DashboardStore?
        var loaded = false
        do {
            let store = DashboardStore.load(path: path)
            weakStore = store
            let result = await cache.load(store: store, beside: path)
            if case .loaded = result { loaded = true }
        }
        await Task.yield()
        return loaded && weakStore == nil
    }

    @MainActor
    func testSyntheticDataCacheRetentionBounds() async throws {
        try XCTSkipUnless(Self.enabled, "Set AM_STATS_DATA_PERF=1 to run the data-layer performance benchmark")
        logMemory("retention_start")

        // Discovery archive cache: load many distinct snapshot sources through one loader.
        let loader = DashboardSectionLoader()
        loader.discoveryLoader = { source in
            let seed = source?.hashValue ?? 0
            let tracks = (0..<600).map { i in
                DiscoveryTrack(
                    id: "track-\(i)",
                    title: "Synthetic Track \(i)",
                    artist: "Synthetic Artist \((i + seed) % 120)",
                    album: "Synthetic Album \(i % 80)",
                    neighbors: (0..<6).map { k in
                        DiscoveryNeighbor(id: "track-\(i + k)", score: 1.0 - Double(k) * 0.1)
                    }
                )
            }
            return DiscoveryArchive(schemaVersion: 1, tracks: tracks)
        }
        var discoveryCounts: [Int] = []
        for index in 0..<24 {
            let source = "/tmp/synthetic-retention-\(index)/dashboard.json"
            _ = await loader.loadDiscoveryArchive(sourcePath: source)
            let mirror = Mirror(reflecting: loader)
            let count = mirror.children.first { $0.label == "discoveryCache" }
                .map { Mirror(reflecting: $0.value).children.count } ?? -1
            discoveryCounts.append(count)
            if index == 0 || index == 7 || index == 23 {
                logMemory("discovery_distinct_\(index + 1)")
            }
        }
        print("MEM discovery_cache_entries first=\(discoveryCounts.first ?? -1) last=\(discoveryCounts.last ?? -1) max=\(discoveryCounts.max() ?? -1)")

        // Eras/Replay cache: load many distinct snapshot sources through one cache.
        let cache = ErasReplayCache()
        cache.erasLoader = { _, expected in
            ListeningErasReport(eras: [], gaps: [], suppressedBlocks: [], observedWeeks: Int(expected ?? 0),
                                supportedWeeks: nil, unsupportedWeeks: nil)
        }
        cache.replayLoader = { path in
            ErasReplayCache.ReplayLoad(
                archive: ReplayArchive(schemaVersion: 1, through: "2024-03-15", periods: []),
                insights: [],
                insightsReadable: true
            )
        }
        var erasCounts: [Int] = []
        var replayCounts: [Int] = []
        for index in 0..<24 {
            let source = "/tmp/synthetic-retention-\(index)/dashboard.json"
            _ = await cache.loadErasReport(sourcePath: source, expectedRecordedMilliseconds: Int64(index))
            _ = await cache.loadReplayLoad(sourcePath: source)
            let mirror = Mirror(reflecting: cache)
            let erasCount = mirror.children.first { $0.label == "erasByKey" }
                .map { Mirror(reflecting: $0.value).children.count } ?? -1
            let replayCount = mirror.children.first { $0.label == "replayBySourcePath" }
                .map { Mirror(reflecting: $0.value).children.count } ?? -1
            erasCounts.append(erasCount)
            replayCounts.append(replayCount)
        }
        print("MEM eras_cache_entries first=\(erasCounts.first ?? -1) last=\(erasCounts.last ?? -1) max=\(erasCounts.max() ?? -1)")
        print("MEM replay_cache_entries first=\(replayCounts.first ?? -1) last=\(replayCounts.last ?? -1) max=\(replayCounts.max() ?? -1)")
        logMemory("retention_end")
    }

    func testSyntheticDataLayerPerformanceAndRetention() async throws {
        try XCTSkipUnless(Self.enabled, "Set AM_STATS_DATA_PERF=1 to run the data-layer performance benchmark")
        let fixture = try makeFixture()
        defer {
            try? FileManager.default.removeItem(at: fixture.dir)
            try? FileManager.default.removeItem(at: fixture.dirAlt)
        }
        print("BENCH fixture\t\(fixture.rows.count) rows, \(fixture.songs.songs.count) songs, \(fixture.days.days.count) days\t\(fixture.sizes)")
        print(String(format: "BENCH fixture_total_ms\t%lld", fixture.totalMilliseconds))

        // Cold dashboard store load.
        _ = measure("store_load_cold", trials: 3) {
            let store = DashboardStore.load(path: fixture.dashboardPath)
            XCTAssertNil(store.loadError)
            return store.entries.count
        }
        let loadedStore = DashboardStore.load(path: fixture.dashboardPath)
        XCTAssertNil(loadedStore.loadError)

        // Decode-only snapshots for isolating in-memory index construction.
        let songsData = try Data(contentsOf: fixture.dir.appendingPathComponent("songs.json"))
        let daysData = try Data(contentsOf: fixture.dir.appendingPathComponent("days.json"))
        let rawSongs = try JSONDecoder().decode(SongsArchive.self, from: songsData)
        let decodedDays = try XCTUnwrap(DayDetailArchive.decode(daysData))
        let normalizedSongs = try XCTUnwrap(SongsArchive.normalized(rawSongs))

        _ = measure("songs_decode_only", trials: 3) {
            return (try? JSONDecoder().decode(SongsArchive.self, from: songsData)) != nil ? 1 : 0
        }
        _ = measure("songs_normalize_only", trials: 3) {
            return SongsArchive.normalized(rawSongs) != nil ? 1 : 0
        }
        _ = measure("songs_prepared_build_only", trials: 3) {
            return SongExplorerPreparedData.build(from: rawSongs) != nil ? 1 : 0
        }
        _ = measure("songs_index_build_only", trials: 3) {
            return SongExplorerIndex.build(normalizedSongs.songs) != nil ? 1 : 0
        }
        let songIndexForEmpty = SongExplorerIndex(normalizedSongs.songs)
        _ = measure("songs_index_empty_plays", trials: 5) {
            return songIndexForEmpty.results(query: "", sort: .plays).count
        }
        _ = measure("detail_index_build_only", trials: 3) {
            let index = MusicDetailIndex(
                store: loadedStore,
                songs: normalizedSongs,
                days: decodedDays,
                songsStatus: .available,
                daysStatus: .available
            )
            return index.artistBrowseEntries.count + index.albumBrowseEntries.count
        }

        // Cold/warm song browsing (prepared file cache).
        await SongExplorerLoadCache.shared.clear()
        let songCache = SongExplorerLoadCache.shared
        var coldSongsData: SongExplorerPreparedData?
        var coldSongValues: [Double] = []
        for _ in 0..<3 {
            await songCache.clear()
            let start = DispatchTime.now().uptimeNanoseconds
            let outcome = await SongsArchive.loadPrepared(beside: fixture.dashboardPath)
            let end = DispatchTime.now().uptimeNanoseconds
            guard case .loaded(let prepared) = outcome else {
                return XCTFail("Expected prepared songs fixture to load")
            }
            coldSongsData = prepared
            coldSongValues.append(Double(end - start) / 1_000_000)
        }
        _ = report("songs_load_cold", coldSongValues)
        let prepared = try XCTUnwrap(coldSongsData)
        let warmSongChecksum = await measureAsync("songs_load_warm", trials: 5) {
            let outcome = await songCache.load(fileURL: fixture.dir.appendingPathComponent("songs.json"))
            guard case .loaded(let data) = outcome else { return 0 }
            return data.archive.songs.count
        }
        XCTAssertGreaterThan(warmSongChecksum, 0)

        _ = measure("songs_results_empty_plays", trials: 5) {
            prepared.results(query: "", sort: .plays).count
        }
        _ = measure("songs_results_empty_time", trials: 5) {
            prepared.results(query: "", sort: .time).count
        }
        _ = measure("songs_results_empty_skips", trials: 5) {
            prepared.results(query: "", sort: .skips).count
        }
        _ = measure("songs_search_keystrokes", trials: 5) {
            var checksum = 0
            for query in ["t", "tr", "tra", "trac", "track", "track 01", "track 000"] {
                checksum &+= prepared.results(query: query, sort: .plays).count
            }
            return checksum
        }
        _ = measure("songs_search_broad", trials: 5) {
            prepared.results(query: "track 0", sort: .time).count
        }

        // Cold/warm artist, album and song detail index browsing.
        let detailCache = MusicDetailIndexCache()
        var coldDetailIndex: MusicDetailIndex?
        var coldDetailValues: [Double] = []
        for _ in 0..<3 {
            await detailCache.clear()
            let start = DispatchTime.now().uptimeNanoseconds
            let result = await detailCache.load(store: loadedStore, beside: fixture.dashboardPath)
            let end = DispatchTime.now().uptimeNanoseconds
            guard case .loaded(let index) = result else {
                return XCTFail("Expected detail index fixture to load")
            }
            coldDetailIndex = index
            coldDetailValues.append(Double(end - start) / 1_000_000)
        }
        _ = report("detail_index_load_cold", coldDetailValues)
        let detailIndex = try XCTUnwrap(coldDetailIndex)
        _ = await measureAsync("detail_index_load_warm", trials: 5) {
            let result = await detailCache.load(store: loadedStore, beside: fixture.dashboardPath)
            guard case .loaded(let index) = result else { return 0 }
            return index.dashboardStatus == .available ? 1 : 0
        }

        let artistEntries = detailIndex.artistBrowseEntries
        let albumEntries = detailIndex.albumBrowseEntries
        print("BENCH detail_counts\tartists=\(artistEntries.count) albums=\(albumEntries.count) songs=\(normalizedSongs.songs.count)")
        XCTAssertGreaterThan(artistEntries.count, 0)
        XCTAssertGreaterThan(albumEntries.count, 0)

        _ = measure("artist_browse_entries", trials: 5) {
            detailIndex.artistBrowseEntries.count
        }
        _ = measure("album_browse_entries", trials: 5) {
            detailIndex.albumBrowseEntries.reduce(0) { $0 &+ $1.trackCount }
        }

        let artistNames = stride(from: 0, to: artistEntries.count, by: max(1, artistEntries.count / 100))
            .prefix(100).map { artistEntries[$0].name }
        _ = measure("artist_pages_100", trials: 5) {
            var checksum = 0
            for name in artistNames {
                checksum &+= pageChecksum(detailIndex.page(for: .artist(name: name)))
            }
            return checksum
        }

        let albumRoutes = stride(from: 0, to: albumEntries.count, by: max(1, albumEntries.count / 100))
            .prefix(100).compactMap { idx -> MusicRoute? in
                detailIndex.route(forAlbumTitle: albumEntries[idx].title, artist: albumEntries[idx].artist)
            }
        _ = measure("album_pages_100", trials: 5) {
            var checksum = 0
            for route in albumRoutes {
                checksum &+= pageChecksum(detailIndex.page(for: route))
            }
            return checksum
        }

        let songRoutes = stride(from: 0, to: normalizedSongs.songs.count, by: max(1, normalizedSongs.songs.count / 100))
            .prefix(100).map { detailIndex.route(forSong: normalizedSongs.songs[$0]) }
        _ = measure("song_pages_100", trials: 5) {
            var checksum = 0
            for route in songRoutes {
                checksum &+= pageChecksum(detailIndex.page(for: route))
            }
            return checksum
        }

        // Combined cold/warm browsing cycles mirroring view entry.
        var coldArtistValues: [Double] = []
        var warmArtistValues: [Double] = []
        for trial in 0..<5 {
            if trial < 3 {
                await detailCache.clear()
                let start = DispatchTime.now().uptimeNanoseconds
                let result = await detailCache.load(store: loadedStore, beside: fixture.dashboardPath)
                guard case .loaded(let index) = result else { return XCTFail("cold artist cycle failed") }
                var checksum = index.artistBrowseEntries.count
                for name in artistNames.prefix(12) {
                    checksum &+= pageChecksum(index.page(for: .artist(name: name)))
                }
                let end = DispatchTime.now().uptimeNanoseconds
                coldArtistValues.append(Double(end - start) / 1_000_000)
                XCTAssertGreaterThan(checksum, 0)
            } else {
                let start = DispatchTime.now().uptimeNanoseconds
                let result = await detailCache.load(store: loadedStore, beside: fixture.dashboardPath)
                guard case .loaded(let index) = result else { return XCTFail("warm artist cycle failed") }
                var checksum = index.artistBrowseEntries.count
                for name in artistNames.prefix(12) {
                    checksum &+= pageChecksum(index.page(for: .artist(name: name)))
                }
                let end = DispatchTime.now().uptimeNanoseconds
                warmArtistValues.append(Double(end - start) / 1_000_000)
                XCTAssertGreaterThan(checksum, 0)
            }
        }
        _ = report("artist_browse_cycle_cold", coldArtistValues)
        _ = report("artist_browse_cycle_warm", warmArtistValues)

        var coldSongBrowseValues: [Double] = []
        var warmSongBrowseValues: [Double] = []
        for trial in 0..<5 {
            if trial < 3 {
                await songCache.clear()
                let start = DispatchTime.now().uptimeNanoseconds
                let outcome = await SongsArchive.loadPrepared(beside: fixture.dashboardPath)
                guard case .loaded(let data) = outcome else { return XCTFail("cold song cycle failed") }
                var checksum = data.results(query: "", sort: .plays).count
                checksum &+= data.results(query: "track 00", sort: .time).count
                let end = DispatchTime.now().uptimeNanoseconds
                coldSongBrowseValues.append(Double(end - start) / 1_000_000)
                XCTAssertGreaterThan(checksum, 0)
            } else {
                let start = DispatchTime.now().uptimeNanoseconds
                let outcome = await SongsArchive.loadPrepared(beside: fixture.dashboardPath)
                guard case .loaded(let data) = outcome else { return XCTFail("warm song cycle failed") }
                var checksum = data.results(query: "", sort: .plays).count
                checksum &+= data.results(query: "track 00", sort: .time).count
                let end = DispatchTime.now().uptimeNanoseconds
                warmSongBrowseValues.append(Double(end - start) / 1_000_000)
                XCTAssertGreaterThan(checksum, 0)
            }
        }
        _ = report("song_browse_cycle_cold", coldSongBrowseValues)
        _ = report("song_browse_cycle_warm", warmSongBrowseValues)

        // Retention: repeated loads of alternating snapshots through one cache.
        logMemory("start")
        await SongExplorerLoadCache.shared.clear()
        let sharedDetailCache = MusicDetailIndexCache()
        let altPath = fixture.dirAlt.appendingPathComponent("dashboard.json").path
        var releasedFlags: [Bool] = []
        for cycle in 1...8 {
            let path = cycle.isMultiple(of: 2) ? altPath : fixture.dashboardPath
            let released = await loadOnce(path: path, cache: sharedDetailCache)
            releasedFlags.append(released)
            let cachedSongs = await SongExplorerLoadCache.shared.cachedEntryCount
            let cachedDetail = await sharedDetailCache.cachedEntryCount()
            XCTAssertEqual(cachedSongs, 1)
            XCTAssertEqual(cachedDetail, 1)
            logMemory("cycle\(cycle)")
        }
        let allReleased = releasedFlags.allSatisfy { $0 }
        print("MEM weak_store_released=\(allReleased)")
        await SongExplorerLoadCache.shared.clear()
        await sharedDetailCache.clear()
        logMemory("after_clear")
        let clearedSongs = await SongExplorerLoadCache.shared.cachedEntryCount
        let clearedDetail = await sharedDetailCache.cachedEntryCount()
        XCTAssertEqual(clearedSongs, 0)
        XCTAssertEqual(clearedDetail, 0)
    }
}
#endif
