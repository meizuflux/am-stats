#if AM_STATS_BENCHMARKS
import AppKit
import XCTest
@testable import ListeningHistory

/// Opt-in synthetic performance benchmark for the dashboard interaction paths.
/// Run with `AM_STATS_PERF_BENCH=1 swift test -c release --filter PerformanceBenchmarkTests`.
/// Prints only timings and sizes; never any real listening data.
@MainActor
final class PerformanceBenchmarkTests: XCTestCase {
    private static let enabled = ProcessInfo.processInfo.environment["AM_STATS_PERF_BENCH"] == "1"

    private struct Fixture {
        let dir: URL
        let dashboard: String
        let dates: [String]
        let totalMilliseconds: Int64
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[sorted.count / 2]
    }

    @discardableResult
    private func measure(_ name: String, trials: Int = 3, _ body: () -> Void) -> Double {
        // Warm-up sizing pass is included only in the printed trial spread.
        var values: [Double] = []
        for _ in 0..<max(1, trials) {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            let end = DispatchTime.now().uptimeNanoseconds
            values.append(Double(end - start) / 1_000_000)
        }
        let med = Self.median(values)
        let detail = String(format: "%.2f", med)
        print("BENCH \(name)\t\(detail) ms\t[\(values.map { String(format: "%.2f", $0) }.joined(separator: ", "))]")
        return med
    }

    @discardableResult
    private func report(_ name: String, _ values: [Double]) -> Double {
        let med = Self.median(values)
        let detail = String(format: "%.2f", med)
        print("BENCH \(name)\t\(detail) ms\t[\(values.map { String(format: "%.2f", $0) }.joined(separator: ", "))]")
        return med
    }

    /// Times Discovery selection from Overview through mounted archive-backed
    /// readiness and one final layout/display pass. Selection return is timed
    /// separately; controller startup and close stay outside the measured span.
    private func timeDiscoverySelection(
        _ controller: DashboardWindowController,
        resetToOverview: Bool
    ) async -> (total: Double, selectReturn: Double, ready: Bool) {
        if resetToOverview {
            controller.navigation.select(.overview)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            controller.window?.displayIfNeeded()
        }
        let start = DispatchTime.now().uptimeNanoseconds
        controller.navigation.select(.discovery)
        let selectEnd = DispatchTime.now().uptimeNanoseconds
        let ready = await waitUntil { self.isMountedDiscoveryReady(controller) }
        if ready {
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            controller.window?.displayIfNeeded()
        }
        let end = DispatchTime.now().uptimeNanoseconds
        return (
            Double(end - start) / 1_000_000,
            Double(selectEnd - start) / 1_000_000,
            ready
        )
    }

    private func isMountedDiscoveryReady(_ controller: DashboardWindowController) -> Bool {
        guard let view = controller.discoveryView else { return false }
        return controller.currentSection == .discovery
            && controller.discoveryLoadState == .loaded
            && view.superview != nil
            && view.window === controller.window
            && view.archive != nil
            && view.missingStateView == nil
    }

    private func makeFixture() throws -> Fixture {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("perf-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let endDate = CivilDate(year: 2025, month: 12, day: 31)
        let endDay = endDate.dayNumber
        let dayCount = 1500
        let startDay = endDay - dayCount + 1
        let dates: [String] = (0..<dayCount).map {
            CivilDate.fromDayNumber(startDay + $0).isoString
        }

        var rows: [DashboardRow] = []
        rows.reserveCapacity(dayCount * 90)
        var total: Int64 = 0
        var dayRows: [String: [DayDetailRow]] = [:]
        dayRows.reserveCapacity(dayCount)
        for (dayIndex, date) in dates.enumerated() {
            var detail: [DayDetailRow] = []
            detail.reserveCapacity(8)
            for row in 0..<90 {
                let artist: String? = (dayIndex * 31 + row * 7) % 97 == 0
                    ? nil
                    : "Artist \(String(format: "%03d", (dayIndex * 7 + row * 13) % 320))"
                let genre: String? = "Genre \(String(format: "%02d", (row * 5 + dayIndex) % 24))"
                let ms = Int64(60_000 + ((dayIndex * 137 + row * 911) % 1_800_000))
                rows.append(DashboardRow(date: date, artist: artist, genre: genre, milliseconds: ms))
                total += ms
                if row < 8 {
                    detail.append(DayDetailRow(
                        title: "Track \(String(format: "%04d", (dayIndex * 3 + row) % 5000))",
                        album: "Album \(String(format: "%03d", (dayIndex + row) % 600))",
                        artist: artist,
                        genre: genre,
                        reason: row == 7 ? "missing_title_or_album" : nil,
                        milliseconds: ms
                    ))
                }
            }
            dayRows[date] = detail
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let dashboardDocument = DashboardDocument(schemaVersion: 1, endDate: endDate.isoString, rows: rows)
        try encoder.encode(dashboardDocument).write(to: dir.appendingPathComponent("dashboard.json"))
        try encoder.encode(DayDetailDocument(schemaVersion: 1, days: dayRows))
            .write(to: dir.appendingPathComponent("days.json"))

        // Statistics archive: 3 years + 24 months with top-100 ranks.
        var periods: [StatisticsPeriod] = []
        func rankSet(_ seed: Int, playScale: Int) -> [StatisticsRank] {
            (0..<100).map { i in
                StatisticsRank(
                    name: "Ranked \(seed % 7) \(String(format: "%03d", i))",
                    plays: max(1, playScale - i),
                    skips: i % 5,
                    milliseconds: Int64(max(1, playScale - i)) * 180_000
                )
            }
        }
        let allPeriod = StatisticsPeriod(
            key: "all", firstDay: dates.first!, lastDay: dates.last!,
            plays: 500_000, skips: 20_000, milliseconds: total, activeDays: dayCount,
            artists: rankSet(1, playScale: 5000), songs: rankSet(2, playScale: 4000)
        )
        periods.append(allPeriod)
        for year in [2023, 2024, 2025] {
            let first = max("\(year)-01-01", dates.first!)
            let last = min("\(year)-12-31", dates.last!)
            let period = StatisticsPeriod(
                key: "\(year)", firstDay: first, lastDay: last,
                plays: 150_000, skips: 6_000, milliseconds: total / 3, activeDays: 360,
                artists: rankSet(year, playScale: 2500), songs: rankSet(year + 10, playScale: 2200)
            )
            periods.append(period)
            for month in 1...12 {
                let key = String(format: "%04d-%02d", year, month)
                let firstDay = "\(key)-01"
                guard firstDay >= dates.first!, firstDay <= dates.last! else { continue }
                let lastDay = min("\(key)-28", dates.last!)
                periods.append(StatisticsPeriod(
                    key: key, firstDay: firstDay, lastDay: lastDay,
                    plays: 12_000, skips: 300, milliseconds: total / 36, activeDays: 28,
                    artists: rankSet(month + year, playScale: 1200), songs: rankSet(month * 3 + year, playScale: 1000)
                ))
            }
        }
        let statisticsArchive = StatisticsArchive(schemaVersion: 1, through: endDate.isoString, periods: periods)
        try encoder.encode(statisticsArchive).write(to: dir.appendingPathComponent("statistics.json"))

        // Songs archive: 8,000 songs x 8 months.
        var songs: [SongRecord] = []
        songs.reserveCapacity(8000)
        let months = ["2025-01", "2025-02", "2025-03", "2025-04", "2025-05", "2025-06", "2025-07", "2025-08"]
        for i in 0..<8000 {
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
                title: "Catalog Track \(String(format: "%05d", i))",
                artist: i % 4 == 0 ? nil : "Catalog Artist \(String(format: "%04d", i % 1400))",
                months: monthEntries
            ))
        }
        let songsArchive = SongsArchive(schemaVersion: 1, through: endDate.isoString, songs: songs)
        try encoder.encode(songsArchive).write(to: dir.appendingPathComponent("songs.json"))

        // Replay archive: 3 years + 24 months, 100 ranks each, daily points.
        func dailySeries(_ prefix: String, milliseconds totalMilliseconds: Int64, plays totalPlays: Int) -> [ReplayDay] {
            let count = 28
            let msVariation = (0..<count).map { Int64($0) * 30_000 }
            let msRemaining = totalMilliseconds - msVariation.reduce(0, +)
            let msBase = msRemaining / Int64(count)
            let msRemainder = msRemaining % Int64(count)
            let playVariation = (0..<count).reduce(0, +)
            let playRemaining = totalPlays - playVariation
            let playBase = playRemaining / count
            let playRemainder = playRemaining % count
            return (0..<count).map { d in
                ReplayDay(
                    date: String(format: "%@-%02d", prefix, d + 1),
                    milliseconds: msBase + msVariation[d] + (d == count - 1 ? msRemainder : 0),
                    plays: playBase + d + (d == count - 1 ? playRemainder : 0)
                )
            }
        }
        var replayPeriods: [ReplayPeriod] = []
        for year in [2023, 2024, 2025] {
            func ranks(_ base: String, _ count: Int) -> [ReplayRank] {
                (0..<count).map { i in
                    ReplayRank(name: "\(base) \(String(format: "%03d", i))", milliseconds: Int64((count - i) * 120_000), plays: count - i)
                }
            }
            let yearDaily = dailySeries("\(year)-01", milliseconds: 300_000_000, plays: 50_000)
            let yearPeriod = ReplayPeriod(
                key: "\(year)", firstDay: "\(year)-01-01", lastDay: min("\(year)-12-31", dates.last!), partial: false,
                milliseconds: yearDaily.reduce(0) { $0 + $1.milliseconds }, plays: yearDaily.reduce(0) { $0 + $1.plays }, skips: 2000, activeDays: yearDaily.count,
                artistCount: 300, songCount: 2500, streakDays: 30, streakStart: nil, streakEnd: nil,
                artists: ranks("Artist", 100), songs: ranks("Song", 100), albums: ranks("Album", 100), genres: ranks("Genre", 40),
                daily: yearDaily, genreMilliseconds: 200_000_000
            )
            replayPeriods.append(yearPeriod)
            for month in 1...12 {
                let key = String(format: "%04d-%02d", year, month)
                let firstDay = "\(key)-01"
                guard firstDay >= dates.first!, firstDay <= dates.last! else { continue }
                let monthDaily = dailySeries(key, milliseconds: 20_000_000, plays: 4000)
                replayPeriods.append(ReplayPeriod(
                    key: key, firstDay: firstDay, lastDay: min("\(key)-28", dates.last!), partial: false,
                    milliseconds: monthDaily.reduce(0) { $0 + $1.milliseconds }, plays: monthDaily.reduce(0) { $0 + $1.plays }, skips: 150, activeDays: monthDaily.count,
                    artistCount: 120, songCount: 800, streakDays: 12, streakStart: nil, streakEnd: nil,
                    artists: ranks("Artist", 100), songs: ranks("Song", 100), albums: ranks("Album", 100), genres: ranks("Genre", 40),
                    daily: monthDaily, genreMilliseconds: 13_000_000
                ))
            }
        }
        let replayArchive = ReplayArchive(schemaVersion: 1, through: endDate.isoString, periods: replayPeriods)
        let replayPath = dir.appendingPathComponent("replay.json")
        try encoder.encode(replayArchive).write(to: replayPath)
        let dashboardPath = dir.appendingPathComponent("dashboard.json").path
        let loadedReplay = try XCTUnwrap(ReplayArchive.load(beside: dashboardPath), "Replay benchmark fixture failed ReplayArchive validation")

        // Insights: 40 per recent period.
        var insights: [ListeningInsight] = []
        for period in replayPeriods where ["2025", "2025-08", "2025-07", "2025-06", "2025-05"].contains(period.key) {
            for i in 0..<40 {
                insights.append(ListeningInsight(
                    id: "\(period.key)-\(i)",
                    kind: ["daily_rhythm", "artist_momentum", "genre_shift", "streak", "year_overview"][i % 5],
                    period: period.key,
                    title: "Signal \(i) for \(period.key)",
                    detail: "Synthetic detail text for benchmark insight \(i) in \(period.key).",
                    evidence: "Synthetic evidence \(i) covering a representative slice of listening time.",
                    score: Double(400 - i) / 400.0,
                    comparison: i % 2 == 0 ? "Up from the prior window" : nil
                ))
            }
        }
        try encoder.encode(InsightArchive(schemaVersion: 1, through: endDate.isoString, insights: insights))
            .write(to: dir.appendingPathComponent("insights.json"))
        let loadedInsights = loadedReplay.loadInsights(beside: dashboardPath)
        XCTAssertTrue(loadedInsights.isReadable, "Insights benchmark fixture failed production decode")
        XCTAssertEqual(loadedInsights.insights.count, insights.count, "Insights benchmark fixture decoded unexpected insights")

        // Discovery: 6,000 tracks x 16 neighbors.
        var tracks: [DiscoveryTrack] = []
        tracks.reserveCapacity(6000)
        for i in 0..<6000 {
            let neighbors = (0..<16).map { k in
                DiscoveryNeighbor(id: "discovery-\(String(format: "%05d", (i + k * 37 + 11) % 6000))", score: Double(100 - k * 5) / 100.0)
            }
            tracks.append(DiscoveryTrack(
                id: "discovery-\(String(format: "%05d", i))",
                title: i % 9 == 0 ? "Echo \(String(format: "%05d", i))" : "Signal Track \(String(format: "%05d", i))",
                artist: i % 5 == 0 ? nil : "Discovery Artist \(String(format: "%04d", i % 900))",
                album: "Discovery Album \(String(format: "%04d", i % 1200))",
                neighbors: neighbors
            ))
        }
        let discoveryArchive = DiscoveryArchive(schemaVersion: 1, tracks: tracks)
        try encoder.encode(discoveryArchive).write(to: dir.appendingPathComponent("discovery.json"))

        // Eras: 20 detailed eras matching the dashboard total.
        var eras: [[String: Any]] = []
        var cursor = startDay
        for i in 0..<20 {
            let lo = cursor
            let hi = min(endDay, cursor + 64)
            let start = CivilDate.fromDayNumber(lo).isoString
            let end = CivilDate.fromDayNumber(hi).isoString
            var era: [String: Any] = [
                "start_monday": start,
                "end_sunday": end,
                "supported_weeks": 9,
                "plays": 400 + i * 10,
                "duration_ms": 1_000_000 + i * 100_000,
                "confidence": ["high", "medium", "low"][i % 3],
                "confidence_reasons": ["support=yes", "boundary_stability=yes"],
                "artist_concentration": [
                    "unknown_share": 0.05, "hhi_known": 0.18, "effective_known": 5.5,
                    "top1_known_share": 0.42, "top_known_artist": "Era Artist \(i % 8)",
                    "top_known_artist_share": 0.42
                ],
                "genre_concentration": [
                    "unknown_share": 0.02, "hhi_known": 0.25,
                    "top_known_genre": "Era Genre \(i % 6)", "top_known_genre_share": 0.50
                ],
                "uncertainty": ["metrics": [
                    "effective_artists": ["low": 4.2, "high": 6.8],
                    "top1_artist_share": ["low": 0.31, "high": 0.52],
                    "artist_hhi_known": ["low": 0.12, "high": 0.24]
                ]],
                "evidence": [
                    "hellinger_artist_vs_prior": 0.25, "hellinger_genre_vs_prior": 0.31,
                    "prior_boundary": ["start_monday": start, "recovery_exact": 0.75, "recovery_near": 0.9]
                ],
                "artist_drivers": [
                    "candidates_tested": 20, "significant_q_0_1": 2, "min_abs_delta_pp": 2.0,
                    "unknown_share_delta_pp": 0.3,
                    "rising": [["name": "Driver A \(i)", "delta_pp": 8.2, "ci_low_pp": 3.1, "ci_high_pp": 13.3, "q_value": 0.031, "prev_plays": 10, "cur_plays": 20, "chronological_sign_consistent": true]],
                    "falling": [["name": "Driver B \(i)", "delta_pp": -6.5, "ci_low_pp": -10.0, "ci_high_pp": -3.0, "q_value": 0.04, "prev_plays": 18, "cur_plays": 11, "chronological_sign_consistent": false]]
                ],
                "genre_drivers": [
                    "candidates_tested": 12, "significant_q_0_1": 1, "min_abs_delta_pp": 2.0,
                    "rising": [["name": "Era Genre \(i % 6)", "delta_pp": 4.2, "ci_low_pp": 1.0, "ci_high_pp": 7.4, "q_value": 0.05]],
                    "falling": []
                ],
                "representative_tracks": [
                    ["track_ref": "Era Track \(i)-1", "linked_artist": "Era Artist 1", "plays": 20, "duration_ms": 3_600_000],
                    ["track_ref": "Era Track \(i)-2", "linked_artist": "Era Artist 2", "plays": 15, "duration_ms": 2_800_000],
                    ["track_ref": "Era Track \(i)-3", "linked_artist": "Era Artist 3", "plays": 9, "duration_ms": 1_800_000]
                ]
            ]
            if i == 0 { era["block_start_monday"] = start }
            eras.append(era)
            cursor = hi + 1
        }
        let erasReport: [String: Any] = [
            "schema_version": 1,
            "validation": ["actual_recorded_ms": NSNumber(value: total)],
            "primary": [
                "eras_compact": eras,
                "coverage": [
                    "observed_weeks": 220, "supported_weeks": 200, "unsupported_weeks": 20,
                    "suppressed_blocks": [[
                        "start_monday": "2022-01-03", "end_sunday": "2022-01-16",
                        "supported_weeks": 2, "plays": 12, "duration_ms": 600_000
                    ]]
                ]
            ]
        ]
        try JSONSerialization.data(withJSONObject: erasReport, options: [.sortedKeys])
            .write(to: dir.appendingPathComponent("eras.json"))

        return Fixture(dir: dir, dashboard: dir.appendingPathComponent("dashboard.json").path, dates: dates, totalMilliseconds: total)
    }

    private func waitUntil(
        timeoutNanoseconds: UInt64 = 5_000_000_000,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds
        while !condition() {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline, !Task.isCancelled else { break }
            try? await Task.sleep(nanoseconds: min(1_000_000, deadline - now))
        }
        return condition()
    }

    private func show(_ controller: DashboardWindowController) {
        controller.showWindow(nil)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        controller.window?.displayIfNeeded()
    }

    private struct SectionSwitchTiming {
        let ack: Double
        let ready: Double
    }

    private func timeSectionSwitch(
        _ name: String, section: HistorySection, in controller: DashboardWindowController
    ) async -> SectionSwitchTiming {
        let origin = DispatchTime.now().uptimeNanoseconds
        controller.navigation.select(section)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        controller.window?.displayIfNeeded()
        let ack = Double(DispatchTime.now().uptimeNanoseconds - origin) / 1_000_000
        let ready = await waitUntil {
            InsightTestSupport.isSectionReady(section, in: controller)
        }
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        controller.window?.displayIfNeeded()
        let total = Double(DispatchTime.now().uptimeNanoseconds - origin) / 1_000_000
        XCTAssertTrue(ready, "\(name) did not become content-ready before benchmark timeout")
        XCTAssertGreaterThanOrEqual(total, ack, "\(name) content-ready total preceded select ack")
        return SectionSwitchTiming(ack: ack, ready: total)
    }

    private func printSectionTimings(_ name: String, _ timings: [SectionSwitchTiming]) {
        let acks = timings.map(\.ack)
        let readies = timings.map(\.ready)
        let ackDetail = String(format: "%.2f", Self.median(acks))
        let readyDetail = String(format: "%.2f", Self.median(readies))
        let ackSpread = acks.map { String(format: "%.2f", $0) }.joined(separator: ", ")
        let readySpread = readies.map { String(format: "%.2f", $0) }.joined(separator: ", ")
        print("BENCH \(name)\t\(ackDetail) ms\t[\(ackSpread)]")
        print("BENCH \(name)_content_ready\t\(readyDetail) ms\t[\(readySpread)]")
    }

    @MainActor
    func testSyntheticInteractionBenchmarks() async throws {
        try XCTSkipUnless(Self.enabled, "Set AM_STATS_PERF_BENCH=1 to run the synthetic performance benchmark")
        _ = NSApplication.shared
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.dir) }
        let dashboardPath = fixture.dashboard
        let sizes = ["dashboard.json", "statistics.json", "songs.json", "replay.json", "insights.json", "discovery.json", "eras.json", "days.json"].map { name -> String in
            let values = try? fixture.dir.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey])
            let kb = Double(values?.fileSize ?? 0) / 1024.0
            return "\(name)=\(String(format: "%.0f", kb))KB"
        }
        print("BENCH fixture\t\(fixture.dates.count) days\t\(sizes.joined(separator: " "))")

        // Cold load/store init.
        let stores = (0..<3).map { _ in DashboardStore.load(path: dashboardPath) }
        XCTAssertNil(stores[0].loadError)
        measure("cold_store_load", trials: 3) {
            let store = DashboardStore.load(path: dashboardPath)
            XCTAssertNil(store.loadError)
        }
        let loadedStore = stores[0]

        // Store snapshot recomputation paths.
        let cycleStore = DashboardStore.load(path: dashboardPath)
        measure("store_setRange_cycle", trials: 5) {
            cycleStore.setRange(.days7)
            cycleStore.setRange(.days90)
            cycleStore.setRange(.allTime)
            cycleStore.setRange(.days30)
        }
        if let firstArtist = loadedStore.snapshot.visibleArtists.first?.index {
            let store = stores[1]
            store.setRange(.days7)
            measure("store_toggleArtist", trials: 5) {
                _ = store.toggleArtist(index: firstArtist)
                _ = store.toggleArtist(index: firstArtist)
            }
        }

        // Cold controller creation + first render + initial layout.
        var keepAlive: [DashboardWindowController] = []
        measure("cold_controller_init_render", trials: 3) {
            let store = DashboardStore.load(path: dashboardPath)
            let controller = DashboardWindowController(store: store)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            keepAlive.append(controller)
        }
        for controller in keepAlive { controller.window?.close() }
        keepAlive.removeAll()

        func makeController() -> DashboardWindowController {
            let store = DashboardStore.load(path: dashboardPath)
            let controller = DashboardWindowController(store: store)
            show(controller)
            return controller
        }

        // Section switches: cold first visit on a fresh controller.
        let sections: [(String, HistorySection)] = [
            ("overview", .overview), ("years", .years), ("eras", .eras), ("insights", .insights),
            ("replay", .replay), ("statistics", .statistics), ("discovery", .discovery)
        ]
        for (name, section) in sections where section != .overview && section != .discovery {
            var timings: [SectionSwitchTiming] = []
            for _ in 0..<3 {
                let controller = makeController()
                let timing = await timeSectionSwitch("cold_section_\(name)", section: section, in: controller)
                timings.append(timing)
                controller.window?.close()
            }
            printSectionTimings("cold_section_\(name)", timings)
        }
        var coldDiscovery: [Double] = []
        var coldDiscoverySelect: [Double] = []
        for trial in 0...5 {
            let controller = makeController()
            let timing = await timeDiscoverySelection(controller, resetToOverview: false)
            controller.window?.close()
            XCTAssertTrue(timing.ready, "cold_section_discovery did not become ready before benchmark timeout")
            if trial > 0 {
                coldDiscovery.append(timing.total)
                coldDiscoverySelect.append(timing.selectReturn)
            }
        }
        report("cold_section_discovery", coldDiscovery)
        report("cold_section_discovery_select_return", coldDiscoverySelect)

        // Warm section switches on one controller (after first visits).
        let controller = makeController()
        defer { controller.window?.close() }
        for (name, section) in sections {
            controller.navigation.select(section)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            controller.window?.displayIfNeeded()
            if section != .discovery {
                let ready = await waitUntil {
                    InsightTestSupport.isSectionReady(section, in: controller)
                }
                XCTAssertTrue(ready, "\(name) did not become ready during warmup")
            }
        }
        let discoveryWarmed = await waitUntil { self.isMountedDiscoveryReady(controller) }
        XCTAssertTrue(discoveryWarmed, "Discovery did not become ready during first visit")
        if discoveryWarmed {
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            controller.window?.displayIfNeeded()
        }
        for (name, section) in sections where section != .overview && section != .discovery {
            var timings: [SectionSwitchTiming] = []
            for _ in 0..<3 {
                controller.navigation.select(.overview)
                controller.window?.contentView?.layoutSubtreeIfNeeded()
                controller.window?.displayIfNeeded()
                let timing = await timeSectionSwitch("warm_section_\(name)", section: section, in: controller)
                timings.append(timing)
            }
            printSectionTimings("warm_section_\(name)", timings)
        }
        var warmDiscovery: [Double] = []
        var warmDiscoverySelect: [Double] = []
        for trial in 0...5 {
            let timing = await timeDiscoverySelection(controller, resetToOverview: true)
            XCTAssertTrue(timing.ready, "warm_section_discovery did not become ready before benchmark timeout")
            if trial > 0 {
                warmDiscovery.append(timing.total)
                warmDiscoverySelect.append(timing.selectReturn)
            }
        }
        report("warm_section_discovery", warmDiscovery)
        report("warm_section_discovery_select_return", warmDiscoverySelect)

        // Overview range switches and filters.
        controller.navigation.select(.overview)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        measure("overview_range_cycle", trials: 3) {
            for range in [TimeRange.days7, .days30, .days90, .allTime, .days30] {
                controller.setRange(range)
                controller.window?.contentView?.layoutSubtreeIfNeeded()
            }
        }
        if let firstArtist = controller.store.snapshot.visibleArtists.first?.index {
            measure("overview_artist_toggle", trials: 5) {
                controller.toggleArtist(index: firstArtist)
                controller.window?.contentView?.layoutSubtreeIfNeeded()
                _ = controller.clearArtistFilter()
                controller.window?.contentView?.layoutSubtreeIfNeeded()
            }
        }
        if let unknown = controller.store.snapshot.unassignedArtist?.index {
            measure("overview_unassigned_toggle", trials: 5) {
                controller.toggleArtist(index: unknown)
                controller.window?.contentView?.layoutSubtreeIfNeeded()
                controller.clearArtistFilter()
                controller.window?.contentView?.layoutSubtreeIfNeeded()
            }
        }
        let snapshot = controller.store.snapshot
        if let bucket = snapshot.chartBuckets.dropFirst(snapshot.chartBuckets.count / 2).first {
            measure("overview_day_click_cold_then_warm", trials: 3) {
                _ = controller.selectDay(bucket.key)
                controller.window?.contentView?.layoutSubtreeIfNeeded()
                _ = controller.clearSelectedDay()
                controller.window?.contentView?.layoutSubtreeIfNeeded()
            }
        }
        measure("overview_resize_cycle", trials: 5) {
            for size in [NSSize(width: 900, height: 660), NSSize(width: 708, height: 660), NSSize(width: 1140, height: 854)] {
                controller.window?.setContentSize(size)
                controller.window?.contentView?.layoutSubtreeIfNeeded()
            }
        }
        measure("sidebar_collapse_toggle", trials: 5) {
            controller.toggleSidebar(animated: false)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            controller.toggleSidebar(animated: false)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
        }
        measure("rapid_interaction_burst", trials: 3) {
            for range in [TimeRange.days7, .days30, .days90, .allTime] {
                controller.setRange(range)
                if let artist = controller.store.snapshot.visibleArtists.first?.index {
                    controller.toggleArtist(index: artist)
                    controller.clearArtistFilter()
                }
                controller.window?.contentView?.layoutSubtreeIfNeeded()
            }
        }

        // Statistics interactions.
        controller.navigation.select(.statistics)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let stats = try XCTUnwrap(controller.statisticsView)
        controller.navigation.select(.songs)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let songsView = try XCTUnwrap(controller.songsView)
        _ = await waitUntil(timeoutNanoseconds: 10_000_000_000) { songsView.explorer.archive != nil }
        XCTAssertNotNil(songsView.explorer.archive)
        let periodKeys = stats.periodKeys
        if periodKeys.count > 4 {
            let a = periodKeys[periodKeys.count - 2]
            let b = periodKeys[periodKeys.count - 4]
            measure("stats_period_switch", trials: 5) {
                stats.selectPeriod(key: a)
                stats.selectPeriod(key: b)
            }
        }
        measure("stats_sort_cycle", trials: 3) {
            for sort in StatisticsSort.allCases { stats.setSort(sort) }
            stats.setSort(.plays)
        }
        measure("stats_search_keystrokes", trials: 5) {
            for query in ["r", "ra", "ran", "rank", "ranke", "ranked 0"] {
                stats.setSearchQuery(query)
            }
            stats.setSearchQuery("")
        }
        measure("songs_destination_switch", trials: 5) {
            controller.navigation.select(.songs)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            controller.navigation.select(.statistics)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
        }
        let explorer = songsView.explorer
        explorer.setSearchQuery("")
        measure("explorer_search_keystrokes", trials: 5) {
            for query in ["c", "ca", "cat", "cata", "catal", "catalo", "catalog 0"] {
                explorer.setSearchQuery(query)
            }
            explorer.setSearchQuery("")
        }
        measure("explorer_sort_cycle", trials: 3) {
            for sort in SongSort.allCases { explorer.setSort(sort) }
            explorer.setSort(.plays)
        }
        measure("explorer_row_select", trials: 5) {
            let row = 3
            explorer.listTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            explorer.listTable.scrollRowToVisible(row)
        }

        // Replay interactions.
        controller.navigation.select(.replay)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let replayReady = await waitUntil { controller.replayView != nil }
        XCTAssertTrue(replayReady, "Replay did not become ready before benchmark timeout")
        let replay = try XCTUnwrap(controller.replayView as? ReplayView)
        replay.reduceMotionOverride = true
        let replayKeys = replay.periodIndex.periodKeys
        measure("replay_chapter_next", trials: 5) {
            replay.jumpToChapter(0)
            replay.finishAnimations()
            replay.nextChapter()
            replay.finishAnimations()
            replay.nextChapter()
            replay.finishAnimations()
        }
        if replayKeys.count > 6 {
            let k1 = replayKeys[replayKeys.count - 2]
            let k2 = replayKeys[replayKeys.count - 5]
            measure("replay_period_switch", trials: 3) {
                replay.selectPeriod(k1, animated: false)
                replay.finishAnimations()
                replay.selectPeriod(k2, animated: false)
                replay.finishAnimations()
            }
        }

        // Insights interactions.
        controller.navigation.select(.insights)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let insightsReady = await waitUntil {
            InsightTestSupport.isSectionReady(.insights, in: controller)
        }
        XCTAssertTrue(insightsReady, "Insights did not become ready before benchmark timeout")
        let insights = try XCTUnwrap(controller.insightsView)
        let keys = insights.periodKeys
        if keys.count > 3 {
            measure("insights_period_nav", trials: 5) {
                insights.selectPeriod(key: keys[keys.count - 2])
                controller.window?.contentView?.layoutSubtreeIfNeeded()
                insights.selectPeriod(key: keys[0])
                controller.window?.contentView?.layoutSubtreeIfNeeded()
            }
        }

        // Discovery interactions.
        controller.navigation.select(.discovery)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let discoveryReady = await waitUntil { self.isMountedDiscoveryReady(controller) }
        XCTAssertTrue(discoveryReady, "Discovery did not become ready before benchmark timeout")
        let discovery = try XCTUnwrap(controller.discoveryView)
        measure("discovery_search_keystrokes", trials: 5) {
            for query in ["s", "si", "sig", "sign", "signal", "signal t"] {
                discovery.setSearchQuery(query)
            }
            discovery.setSearchQuery("")
        }
        measure("discovery_search_common", trials: 3) {
            discovery.setSearchQuery("common")
            discovery.setSearchQuery("")
        }
        if let seedID = discovery.archive?.tracks.dropFirst(10).first?.id {
            measure("discovery_seed_select", trials: 5) {
                discovery.selectSeed(id: seedID)
                discovery.selectSeed(id: "discovery-00000")
            }
        }

        // Eras interaction.
        controller.navigation.select(.eras)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let erasReady = await waitUntil { controller.erasView != nil }
        XCTAssertTrue(erasReady, "Eras did not become ready before benchmark timeout")
        let eras = try XCTUnwrap(controller.erasView)
        measure("eras_select_cycle", trials: 5) {
            eras.selectEra(at: 1, animated: false)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            eras.selectEra(at: 5, animated: false)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
        }

        // Repeat section switch latency after everything is cached.
        measure("warm_section_switch_rapid_cycle", trials: 3) {
            for section in [HistorySection.statistics, .eras, .insights, .replay, .discovery, .overview] {
                controller.navigation.select(section)
                controller.window?.contentView?.layoutSubtreeIfNeeded()
            }
        }
    }
}
#endif
