import AppKit
import XCTest
@testable import ListeningHistory

final class DayDetailShowAllTests: XCTestCase {
    private func syntheticSummary(
        count: Int,
        artistCount: Int = 1,
        isoDay: String = "2024-03-15"
    ) -> DayDetailSummary {
        let songs = (0..<count).map { index in
            DayDetailSummary.SongItem(
                title: "Synthetic Song \(index)",
                album: "Album \(index % 7)",
                artist: "Artist \(index % 13)",
                genre: "Synthetic Genre",
                reason: nil,
                milliseconds: Int64(60_000 + (index % 30) * 1_000),
                shareOfTotal: 0.001,
                plays: (index % 20) + 1,
                skips: index % 3
            )
        }
        let total = songs.reduce(Int64(0)) { $0 + $1.milliseconds }
        let resolvedArtistCount = max(1, artistCount)
        let artists = (0..<resolvedArtistCount).map { index in
            DayDetailSummary.ArtistItem(
                name: "Artist \(index)",
                artistIndex: index,
                genre: "Synthetic Genre",
                milliseconds: index == 0
                    ? total - Int64(resolvedArtistCount - 1) * 1_000
                    : 1_000,
                shareOfTotal: index == 0
                    ? Double(total - Int64(resolvedArtistCount - 1) * 1_000) / Double(max(total, 1))
                    : Double(1_000) / Double(max(total, 1)),
                isUnassigned: false
            )
        }
        let reason = DayDetailSummary.ReasonItem(
            code: "missing_title",
            label: "Missing title",
            milliseconds: 100,
            rowCount: 1,
            shareOfDay: 0.001
        )
        return DayDetailSummary(
            isoDay: isoDay,
            displayDate: "March 15, 2024",
            source: .daysFile,
            filteredArtistName: nil,
            filteredArtistIsUnassigned: false,
            totalMilliseconds: total,
            dayTotalMilliseconds: total,
            songs: songs,
            artists: artists,
            attributedArtistCount: resolvedArtistCount,
            unassignedTotalMilliseconds: 0,
            unassignedReasons: [reason],
            missingTitleRowCount: 0,
            totalsMatchDashboard: true,
            emptyMessage: nil,
            playCountsAvailable: true,
            playCoverageThrough: isoDay
        )
    }

    @MainActor
    func testShowAllLargeDayIsIncrementalAndPreservesRowsAndAccessibility() async throws {
        _ = NSApplication.shared
        let view = DayDetailView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 700))
        defer { window.close() }
        view.configure(summary: syntheticSummary(count: 1_000), canStepPrevious: true, canStepNext: false, resetExpansion: true)
        view.layoutSubtreeIfNeeded()

        let initialRows = view.realizedSongRows
        XCTAssertEqual(initialRows.count, DayDetailView.initialSongLimit)
        XCTAssertEqual(view.displayedSongRows.count, DayDetailView.initialSongLimit)
        XCTAssertFalse(view.hasAmbiguousLayout)

        let clickStart = CFAbsoluteTimeGetCurrent()
        view.showAllSongsButton.performClick(nil)
        let clickMilliseconds = (CFAbsoluteTimeGetCurrent() - clickStart) * 1000
        XCTAssertTrue(view.showAllSongs)
        XCTAssertEqual(view.displayedSongRows.count, 1_000)
        XCTAssertTrue(view.showAllSongsButton.title.contains("Show top"))
        XCTAssertLessThan(view.realizedSongRows.count, 1_000, "Show All should not synchronously realize 1,000 rows")
        XCTAssertEqual(
            Array(view.realizedSongRows.prefix(DayDetailView.initialSongLimit)).map(ObjectIdentifier.init),
            initialRows.map(ObjectIdentifier.init),
            "Existing top rows should be reused instead of rebuilt"
        )
        XCTAssertLessThan(clickMilliseconds, 250, "Show All click blocked the main thread for \(clickMilliseconds)ms")

        let expandStart = CFAbsoluteTimeGetCurrent()
        let deadline = Date().addingTimeInterval(5)
        while view.realizedSongRows.count < 1_000 && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let expandMilliseconds = (CFAbsoluteTimeGetCurrent() - expandStart) * 1000
        XCTAssertEqual(view.realizedSongRows.count, 1_000)
        XCTAssertEqual(
            Array(view.realizedSongRows.prefix(DayDetailView.initialSongLimit)).map(ObjectIdentifier.init),
            initialRows.map(ObjectIdentifier.init)
        )
        view.layoutSubtreeIfNeeded()
        let labels = InsightTestSupport.allViews(view).compactMap { $0.accessibilityLabel() }
        XCTAssertTrue(labels.contains { $0.contains("Synthetic Song 999") && $0.contains("plays") })
        XCTAssertTrue(labels.contains { $0.contains("Synthetic Song 500") && $0.contains("Artist 6") })

        let collapseStart = CFAbsoluteTimeGetCurrent()
        view.showAllSongsButton.performClick(nil)
        let collapseMilliseconds = (CFAbsoluteTimeGetCurrent() - collapseStart) * 1000
        XCTAssertFalse(view.showAllSongs)
        XCTAssertEqual(view.displayedSongRows.count, DayDetailView.initialSongLimit)
        XCTAssertEqual(view.realizedSongRows.count, DayDetailView.initialSongLimit)
        XCTAssertEqual(
            view.realizedSongRows.map(ObjectIdentifier.init),
            initialRows.map(ObjectIdentifier.init)
        )
        XCTAssertFalse(view.hasAmbiguousLayout)
        print(String(
            format: "DAY_SHOW_ALL_BENCH rows=1000 click=%.2fms fullExpand=%.2fms collapse=%.2fms",
            clickMilliseconds, expandMilliseconds, collapseMilliseconds
        ))
    }

    @MainActor
    func testNoCoversNoDeadGapAndNoPlaysLabelWidthAndCancellation() async throws {
        _ = NSApplication.shared
        let view = DayDetailView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 700))
        defer { window.close() }

        let base = syntheticSummary(count: 2)
        let noPlays = DayDetailSummary(
            isoDay: base.isoDay,
            displayDate: base.displayDate,
            source: base.source,
            filteredArtistName: nil,
            filteredArtistIsUnassigned: false,
            totalMilliseconds: base.totalMilliseconds,
            dayTotalMilliseconds: base.dayTotalMilliseconds,
            songs: base.songs,
            artists: base.artists,
            attributedArtistCount: base.attributedArtistCount,
            unassignedTotalMilliseconds: 0,
            unassignedReasons: base.unassignedReasons,
            missingTitleRowCount: 0,
            totalsMatchDashboard: true,
            emptyMessage: nil,
            playCountsAvailable: false,
            playCoverageThrough: nil
        )
        view.configure(summary: noPlays, canStepPrevious: false, canStepNext: false, resetExpansion: true)
        view.layoutSubtreeIfNeeded()
        let firstRow = try XCTUnwrap(view.realizedSongRows.first)
        let titleLabel = try XCTUnwrap(firstRow.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(titleLabel.frame.minX, 32, accuracy: 0.5, "Rows without artwork must not leave a 40pt empty cover gap")
        // With no play-count detail text, the title area uses the full width up to the short duration label + 10pt gap.
        let durationWidth = ceil((FormatSupport.formatDuration(milliseconds: base.songs[0].milliseconds) as NSString)
            .size(withAttributes: [.font: FontSupport.monospacedDigit(size: 12, weight: .semibold)]).width)
        let expectedMaxX = firstRow.bounds.width - 2 - durationWidth - 10
        XCTAssertEqual(titleLabel.frame.maxX, expectedMaxX, accuracy: 1.0)
        XCTAssertFalse(firstRow.accessibilityLabel()?.contains("plays not covered") ?? true)

        // Switching to an empty-day summary mid-expansion must cancel async row creation and clear rows.
        view.configure(summary: syntheticSummary(count: 400), canStepPrevious: false, canStepNext: false, resetExpansion: true)
        view.showAllSongsButton.performClick(nil)
        XCTAssertLessThan(view.realizedSongRows.count, 400)
        let empty = DayDetailSummary(
            isoDay: "2024-03-16",
            displayDate: "March 16, 2024",
            source: .daysFile,
            filteredArtistName: nil,
            filteredArtistIsUnassigned: false,
            totalMilliseconds: 0,
            dayTotalMilliseconds: 0,
            songs: [],
            artists: [],
            attributedArtistCount: 0,
            unassignedTotalMilliseconds: 0,
            unassignedReasons: [],
            missingTitleRowCount: 0,
            totalsMatchDashboard: true,
            emptyMessage: "No listening recorded.",
            playCountsAvailable: true,
            playCoverageThrough: "2024-03-16"
        )
        view.configure(summary: empty, canStepPrevious: false, canStepNext: false, resetExpansion: true)
        XCTAssertEqual(view.realizedSongRows.count, 0)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(view.realizedSongRows.count, 0)

        // Hiding the view mid-expansion must stop further async row creation.
        view.configure(summary: syntheticSummary(count: 400), canStepPrevious: false, canStepNext: false, resetExpansion: true)
        view.showAllSongsButton.performClick(nil)
        view.isHidden = true
        let frozenCount = view.realizedSongRows.count
        XCTAssertLessThan(frozenCount, 400)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(view.realizedSongRows.count, frozenCount)
    }

    @MainActor
    func testSameDayArtistToggleWithShowAllSongsKeepsAsyncBatching() async throws {
        _ = NSApplication.shared
        let view = DayDetailView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 700))
        defer { window.close() }

        let summary = syntheticSummary(count: 1_000, artistCount: 12)
        view.configure(
            summary: summary,
            canStepPrevious: true,
            canStepNext: false,
            resetExpansion: true
        )
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(view.showAllArtistsButton.isHidden)

        view.showAllSongsButton.performClick(nil)
        XCTAssertTrue(view.showAllSongs)
        XCTAssertLessThan(view.realizedSongRows.count, 1_000)
        let deadline = Date().addingTimeInterval(5)
        while view.realizedSongRows.count < 1_000 && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(view.realizedSongRows.count, 1_000)

        // Toggling artists reconfigured the same day. It must retain showAllSongs
        // without synchronously rebuilding all 1,000 song rows.
        view.showAllArtistsButton.performClick(nil)
        XCTAssertTrue(view.showAllArtists)
        XCTAssertTrue(view.showAllSongs)
        XCTAssertEqual(view.displayedSongRows.count, 1_000)
        XCTAssertLessThan(
            view.realizedSongRows.count,
            1_000,
            "Same-day reconfigure must batch expanded song rows asynchronously"
        )
        XCTAssertGreaterThan(view.realizedSongRows.count, 0)

        let expandDeadline = Date().addingTimeInterval(5)
        while view.realizedSongRows.count < 1_000 && Date() < expandDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(view.realizedSongRows.count, 1_000)
    }
}
