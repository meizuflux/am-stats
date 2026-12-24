import AppKit
import XCTest
@testable import ListeningHistory

/// Focused regression checks for review fixes covering cache cancellation,
/// async view teardown, layout states, accessibility/contrast tokens, chart
/// callbacks, and CLI option parsing. Synthetic fixtures only.
final class ReviewRegressionTests: XCTestCase {
    private func tempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("review-regression-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeStore(in dir: URL) throws -> DashboardStore {
        let url = dir.appendingPathComponent("dashboard.json")
        try FileManager.default.copyItem(at: InsightTestSupport.dashboardFixtureURL, to: url)
        return DashboardStore.load(path: url.path)
    }

    private func writeDays(_ days: [String: [[String: Any]]], to dir: URL) throws {
        let doc: [String: Any] = ["schemaVersion": 1, "days": days]
        let data = try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys])
        try data.write(to: dir.appendingPathComponent("days.json"), options: .atomic)
    }

    @MainActor
    private func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }

    private func contrastRatio(_ a: NSColor, _ b: NSColor) -> CGFloat {
        func luminance(_ color: NSColor) -> CGFloat {
            // Resolve fixed dark theme colors against the dark appearance.
            var rgb: NSColor?
            NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
                rgb = color.usingColorSpace(.sRGB)
            }
            guard let rgb = rgb ?? color.usingColorSpace(.sRGB) else { return 0 }
            func linear(_ c: CGFloat) -> CGFloat {
                c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb.redComponent)
                + 0.7152 * linear(rgb.greenComponent)
                + 0.0722 * linear(rgb.blueComponent)
        }
        let l1 = luminance(a)
        let l2 = luminance(b)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private func bucket(_ key: String, _ milliseconds: Int64) -> ChartBucket {
        ChartBucket(
            key: key,
            isoStart: key,
            isoEnd: key,
            shortLabel: key,
            weekdayLabel: key,
            tooltipLabel: "Synthetic \(key)",
            milliseconds: milliseconds,
            minutes: Int(milliseconds / 60_000),
            topArtist: "Synthetic",
            topArtistMilliseconds: milliseconds,
            topArtistMinutes: Int(milliseconds / 60_000),
            artistCount: milliseconds > 0 ? 1 : 0,
            hasUnknownArtist: false
        )
    }

    private func genre(_ key: String, _ name: String, _ milliseconds: Int64) -> GenreStat {
        GenreStat(
            index: 0,
            key: key,
            name: name,
            milliseconds: milliseconds,
            minutes: Int(milliseconds / 60_000),
            share: 0.5,
            windowMilliseconds: milliseconds,
            windowMinutes: Int(milliseconds / 60_000),
            shareOfWindowGenre: 0.5,
            isOther: false,
            isUnknown: false,
            memberCount: 1
        )
    }

    // MARK: - DayDetail cache/view

    func testCacheClearAndCancellationDoNotLetInFlightDecodeRepopulateCache() async throws {
        let dir = try tempDir("cache-clear")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("days.json")
        try writeDays([
            "2024-03-10": [["title": "Track", "album": "Album", "artist": "Artist", "genre": "Pop", "reason": "", "milliseconds": 1_000]]
        ], to: dir)

        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        final class Once: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            func take() -> Bool {
                lock.lock(); defer { lock.unlock() }
                if done { return false }
                done = true
                return true
            }
        }
        let once = Once()
        let cache = DayDetailLoadCache(maxSnapshots: 2) { data in
            if once.take() {
                started.continuation.yield()
                started.continuation.finish()
                let sem = DispatchSemaphore(value: 0)
                Task {
                    for await _ in release.stream { break }
                    sem.signal()
                }
                sem.wait()
            }
            return DayDetailArchive.decode(data)
        }

        let task = Task { await cache.load(fileURL: url) }
        for await _ in started.stream { break }
        await cache.clear()
        release.continuation.yield()
        release.continuation.finish()
        let result = await task.value
        XCTAssertEqual(result, .cancelled, "Cleared in-flight load must not surface or repopulate cache")
        let count = await cache.cachedSnapshotCount()
        XCTAssertEqual(count, 0)

        // A fresh load after clear still works normally.
        let fresh = await cache.load(fileURL: url)
        guard case .loaded = fresh else {
            return XCTFail("Expected fresh load after clear, got \(fresh)")
        }
    }

    @MainActor
    func testDayDetailLoadingAndFallbackLayoutUsesFullWidthAndExpansionKeepsStyle() throws {
        _ = NSApplication.shared
        let dir = try tempDir("day-layout")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try makeStore(in: dir)
        let entry = try XCTUnwrap(store.entries.first)
        let iso = CivilDate.fromDayNumber(store.endDayNumber - entry.daysAgo).isoString
        let dayTotal = store.entries
            .filter { $0.daysAgo == entry.daysAgo }
            .reduce(Int64(0)) { $0 + $1.milliseconds }

        var rows = (0..<20).map { idx in
            [
                "title": "Track \(idx)",
                "album": "Album",
                "artist": store.artistNames[entry.artistIndex],
                "genre": "Pop",
                "milliseconds": Int64(1_000 + idx)
            ] as [String: Any]
        }
        rows.append([
            "title": "Balance",
            "album": "Album",
            "artist": store.artistNames[entry.artistIndex],
            "genre": "Pop",
            "milliseconds": max(1, dayTotal - rows.reduce(Int64(0)) { $0 + ($1["milliseconds"] as? Int64 ?? 0) })
        ])
        try writeDays([iso: rows], to: dir)

        let view = DayDetailView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let loading = try XCTUnwrap(DayDetailBuilder.build(
            isoDay: iso,
            store: store,
            archive: nil,
            isArchiveLoading: true,
            selectedArtistIndex: nil
        ))
        view.configure(summary: loading, canStepPrevious: false, canStepNext: false)
        view.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        let fallbackRow = try XCTUnwrap(allSubviews(of: view).first {
            $0.accessibilityRole() == .button && ($0.accessibilityLabel() ?? "").contains(",")
        })
        XCTAssertGreaterThan(
            fallbackRow.bounds.width,
            500,
            "Loading/legacy states without songs should let the side column span the panel"
        )

        // Loaded archive: show-all expansion updates button title and preserves styled appearance.
        let archive = DayDetailArchive(days: [
            iso: rows.map { row in
                DayDetailRow(
                    title: row["title"] as? String,
                    album: row["album"] as? String,
                    artist: row["artist"] as? String,
                    genre: row["genre"] as? String,
                    reason: nil,
                    milliseconds: row["milliseconds"] as? Int64 ?? 1
                )
            }
        ])
        let full = try XCTUnwrap(DayDetailBuilder.build(
            isoDay: iso,
            store: store,
            archive: archive,
            selectedArtistIndex: nil
        ))
        view.configure(summary: full, canStepPrevious: false, canStepNext: false, resetExpansion: true)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.displayedSongRows.count, DayDetailView.initialSongLimit)
        XCTAssertTrue(view.showAllSongsButton.title.contains("21"))
        XCTAssertEqual(
            view.showAllSongsButton.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
            Theme.raspberryDeep,
            "Updating button title must keep AccentButton active styling"
        )
        view.showAllSongsButton.performClick(nil)
        XCTAssertTrue(view.showAllSongs)
        XCTAssertEqual(view.displayedSongRows.count, 21)

        // Empty state hides content and exposes an accessible empty message.
        let empty = try XCTUnwrap(DayDetailBuilder.build(
            isoDay: iso,
            store: store,
            archive: DayDetailArchive(days: [:]),
            selectedArtistIndex: nil
        ))
        view.configure(summary: empty, canStepPrevious: false, canStepNext: false)
        XCTAssertTrue(view.subviews.contains { $0.isHidden == false && !($0 is NSStackView) } || view.accessibilityLabel()?.contains(empty.emptyMessage ?? "") == true)
        XCTAssertTrue(view.accessibilityLabel()?.contains("No recorded listening") == true)
    }

    @MainActor
    func testDayDetailEmptyStateAccessibilityAndNoRowRetention() throws {
        _ = NSApplication.shared
        let dir = try tempDir("day-empty")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try makeStore(in: dir)
        let entry = try XCTUnwrap(store.entries.first)
        let iso = CivilDate.fromDayNumber(store.endDayNumber - entry.daysAgo).isoString
        let view = DayDetailView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let empty = try XCTUnwrap(DayDetailBuilder.build(
            isoDay: iso, store: store, archive: DayDetailArchive(days: [:]), selectedArtistIndex: nil
        ))
        view.configure(summary: empty, canStepPrevious: false, canStepNext: false)
        XCTAssertTrue(view.displayedSongRows.isEmpty)
        XCTAssertTrue(view.displayedArtistRows.isEmpty)
        XCTAssertTrue(view.accessibilityLabel()?.contains("No recorded listening") == true)
    }

    // MARK: - SongExplorer async teardown

    @MainActor
    func testSongExplorerCancellationClearsLoadingAndMissingSiblingClearsStaleArchive() async throws {
        _ = NSApplication.shared
        let dir = try tempDir("songs-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }
        try SongTestSupport.write(SongTestSupport.archive(count: 150), to: dir)
        let dashboard = dir.appendingPathComponent("dashboard.json").path

        let view = SongExplorerView(prepared: nil, sourcePath: dashboard, loadAsync: true)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        view.cancelLoading()
        XCTAssertFalse(view.isLoading)
        XCTAssertNil(
            allSubviews(of: view).first { $0 is NSProgressIndicator },
            "Cancelling must remove the loading state instead of leaving a stopped spinner overlay"
        )

        // A fresh start recovers and loads normally.
        view.startAsyncLoad()
        let deadline = Date().addingTimeInterval(3)
        while (view.isLoading || view.displayedSongs.isEmpty) && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(view.isLoading)
        XCTAssertEqual(view.displayedSongs.count, 150)
        XCTAssertNotNil(view.archive)

        // If the sibling file disappears before a reload, stale archive/data must be cleared.
        try FileManager.default.removeItem(at: dir.appendingPathComponent("songs.json"))
        view.startAsyncLoad()
        XCTAssertFalse(view.isLoading)
        XCTAssertNil(view.archive)
        XCTAssertNil(view.index)
        XCTAssertTrue(view.displayedSongs.isEmpty)
        XCTAssertEqual(view.emptyStateTitleLabel.stringValue, "Song history not found")
    }

    // MARK: - Statistics layout and cancellation

    @MainActor
    func testStatisticsAndExplorerLayoutAtAllBreakpointsAndTeardownCancellation() throws {
        _ = NSApplication.shared
        let songs = SongTestSupport.archive(count: 150)
        for width in [708.0, 900.0, 1140.0] {
            let stats = StatisticsView(
                archive: StatisticsTestSupport.archive(),
                sourcePath: "/tmp/dashboard.json"
            )
            let (window, _) = InsightTestSupport.host(stats, size: NSSize(width: width, height: 854))
            defer { window.close() }
            stats.layoutSubtreeIfNeeded()
            XCTAssertFalse(stats.hasAmbiguousLayout, "Statistics ambiguous at width \(width)")
            XCTAssertGreaterThan(stats.summaryCard.frame.width, width - 120)
            XCTAssertLessThanOrEqual(stats.cardsRow.frame.maxX, stats.document.frame.width + 0.5)
            XCTAssertGreaterThan(stats.artistsCard.frame.width, 200)

            let songsView = SongsView(archive: songs, sourcePath: "/tmp/dashboard.json")
            let (songsWindow, _) = InsightTestSupport.host(songsView, size: NSSize(width: width, height: 854))
            defer { songsWindow.close() }
            songsView.layoutSubtreeIfNeeded()
            songsView.document.layoutSubtreeIfNeeded()
            XCTAssertFalse(songsView.hasAmbiguousLayout, "Songs destination ambiguous at width \(width)")
            XCTAssertFalse(songsView.explorer.hasAmbiguousLayout, "Song explorer ambiguous at width \(width)")
            XCTAssertLessThanOrEqual(songsView.explorer.frame.maxX, songsView.document.frame.width + 0.5)
            XCTAssertGreaterThan(songsView.explorer.bodyView.bounds.height, 200)
        }

        let asyncSongs = SongsView(prepared: nil, sourcePath: "/tmp/dashboard.json", loadAsync: true)
        asyncSongs.cancelPendingLoads()
        XCTAssertFalse(asyncSongs.explorer.isLoading)
        XCTAssertNil(allSubviews(of: asyncSongs.explorer).first { $0 is NSProgressIndicator })
    }

    // MARK: - Contrast tokens

    func testThemeAndInsightTextTokensMeetWCAGContrast() {
        let darkBackgrounds = [
            Theme.canvas, Theme.sidebar, Theme.surface, Theme.surfaceSubtle,
            Theme.surfaceHover, Theme.raspberryTint, InsightPalette.ivory,
            InsightPalette.surface, InsightPalette.surfaceMuted,
            InsightPalette.surfaceHover, InsightPalette.violetSoft
        ]
        for foreground in [Theme.textPrimary, Theme.textSecondary, Theme.textTertiary,
                           Theme.raspberryDeep] {
            for background in darkBackgrounds {
                XCTAssertGreaterThanOrEqual(
                    contrastRatio(foreground, background), 4.5,
                    "Dark-surface text token \(foreground) on \(background) is below 4.5:1"
                )
            }
        }
        for foreground in [InsightPalette.graphite, InsightPalette.secondary, InsightPalette.tertiary,
                           InsightPalette.violetDeep] {
            for background in [InsightPalette.ivory, InsightPalette.surface,
                               InsightPalette.surfaceMuted, InsightPalette.surfaceHover,
                               InsightPalette.violetSoft] {
                XCTAssertGreaterThanOrEqual(
                    contrastRatio(foreground, background), 4.5,
                    "Insight text token \(foreground) on \(background) is below 4.5:1"
                )
            }
        }
        for foreground in [InsightPalette.inkText, InsightPalette.inkSecondary, InsightPalette.inkTertiary] {
            for background in [InsightPalette.ink, InsightPalette.inkSurface] {
                XCTAssertGreaterThanOrEqual(
                    contrastRatio(foreground, background), 4.5,
                    "Ink text token \(foreground) on \(background) is below 4.5:1"
                )
            }
        }
        // Accent fills used behind white glyphs.
        XCTAssertGreaterThanOrEqual(contrastRatio(NSColor.white, Theme.raspberry), 4.5)
        XCTAssertGreaterThanOrEqual(contrastRatio(NSColor.white, InsightPalette.violet), 4.5)
    }

    // MARK: - Charts, transitions, launch options

    @MainActor
    func testChartHoverCallbacksAndDonutAccessibility() {
        _ = NSApplication.shared
        let bar = MetalBarChartView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        bar.animationsEnabledForTesting = false
        var barHoverEvents: [Int?] = []
        bar.onHoverChanged = { barHoverEvents.append($0) }
        let first = [bucket("a", 60_000), bucket("b", 120_000)]
        bar.update(series: first, range: .days30, granularity: .day, selectedArtist: nil, dailyAverage: 2, yAxisUpperBound: 100)
        bar.setHoveredIndex(1)
        bar.update(series: [bucket("a", 300_000), bucket("b", 0)], range: .days30, granularity: .day, selectedArtist: nil, dailyAverage: 2, yAxisUpperBound: 100)
        XCTAssertEqual(bar.hoveredIndex, nil)
        XCTAssertEqual(barHoverEvents, [1, nil])

        let donut = MetalDonutChartView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        donut.animationsEnabledForTesting = false
        XCTAssertFalse((donut.accessibilityLabel() ?? "").isEmpty)
        XCTAssertFalse((donut.accessibilityValue() as? String ?? "").isEmpty)
        var donutHoverEvents: [String?] = []
        donut.onHoverGenreChanged = { donutHoverEvents.append($0) }
        let genres = [genre("metal", "Metal", 60_000), genre("rock", "Rock", 120_000)]
        donut.update(genres: genres, totalMilliseconds: 180_000)
        donut.setHoveredGenre("unknown", notify: true)
        XCTAssertNil(donut.hoveredGenreKey, "Unknown hover keys must be ignored")
        donut.setHoveredGenre("rock", notify: true)
        XCTAssertEqual(donut.hoveredGenreKey, "rock")
        XCTAssertTrue((donut.accessibilityValue() as? String ?? "").contains("Rock"))
        donut.update(genres: [genre("metal", "Metal", 60_000)], totalMilliseconds: 60_000)
        XCTAssertNil(donut.hoveredGenreKey)
        XCTAssertEqual(donutHoverEvents, ["rock", nil])
    }

    @MainActor
    func testIdenticalChartUpdatesDoNotRestartActiveTransitions() {
        _ = NSApplication.shared
        let bar = MetalBarChartView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        bar.animationsEnabledForTesting = true
        let a = [bucket("a", 60_000), bucket("b", 120_000)]
        let b = [bucket("a", 300_000), bucket("b", 0)]
        bar.update(series: a, range: .days30, granularity: .day, selectedArtist: nil, dailyAverage: 2, yAxisUpperBound: 100)
        bar.update(series: b, range: .days30, granularity: .day, selectedArtist: nil, dailyAverage: 2, yAxisUpperBound: 100)
        let barStart = try! XCTUnwrap(bar.activeTransition).startTime
        bar.update(series: b, range: .days30, granularity: .day, selectedArtist: nil, dailyAverage: 2, yAxisUpperBound: 100)
        XCTAssertEqual(try! XCTUnwrap(bar.activeTransition).startTime, barStart, accuracy: 0.0001)

        let donut = MetalDonutChartView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        donut.animationsEnabledForTesting = true
        let g1 = [genre("metal", "Metal", 60_000), genre("rock", "Rock", 120_000)]
        let g2 = [genre("metal", "Metal", 240_000), genre("rock", "Rock", 30_000)]
        donut.update(genres: g1, totalMilliseconds: 180_000)
        donut.update(genres: g2, totalMilliseconds: 270_000)
        let donutStart = try! XCTUnwrap(donut.activeTransition).startTime
        donut.update(genres: g2, totalMilliseconds: 270_000)
        XCTAssertEqual(try! XCTUnwrap(donut.activeTransition).startTime, donutStart, accuracy: 0.0001)
    }

    func testLaunchOptionsDoNotConsumeFollowingFlagsAsValues() {
        let trailingFlag = LaunchOptions(args: ["app", "--snapshot", "--verify"])
        XCTAssertNil(trailingFlag.snapshotPath)
        XCTAssertTrue(trailingFlag.verify)

        let inline = LaunchOptions(args: ["app", "--snapshot=/tmp/synthetic-dashboard.json", "--capture-dir=/tmp/synthetic-out"])
        XCTAssertEqual(inline.snapshotPath, "/tmp/synthetic-dashboard.json")
        XCTAssertEqual(inline.captureDir, "/tmp/synthetic-out")

        let positional = LaunchOptions(args: ["app", "/tmp/synthetic-dashboard.json", "--capture-dir", "/tmp/out"])
        XCTAssertEqual(positional.snapshotPath, "/tmp/synthetic-dashboard.json")
        XCTAssertEqual(positional.captureDir, "/tmp/out")
    }
}
