import AppKit
import XCTest
@testable import ListeningHistory

final class AuditRegressionTests: XCTestCase {
    func testLiquidGlassPolicyReturnsGlassOrSolidFallbackOnly() {
        XCTAssertEqual(
            LiquidGlassPolicy.surfaceKind(reduceTransparency: false, increaseContrast: false, forceFallback: false),
            .glass
        )
        XCTAssertEqual(
            LiquidGlassPolicy.surfaceKind(reduceTransparency: true, increaseContrast: false, forceFallback: false),
            .solidFallback
        )
        XCTAssertEqual(
            LiquidGlassPolicy.surfaceKind(reduceTransparency: false, increaseContrast: true, forceFallback: false),
            .solidFallback
        )
        XCTAssertEqual(
            LiquidGlassPolicy.surfaceKind(reduceTransparency: false, increaseContrast: false, forceFallback: true),
            .solidFallback
        )
    }

    func testCalendarDayTimelinePlayStatsUsesSQLKeysForUnicodeCasefold() {
        let track = CalendarHourTrack(
            hour: 10,
            title: "Straße",
            artist: "Künstler",
            milliseconds: 180_000,
            artistKey: "künstler",
            songKey: "strasse"
        )
        let statsKey = "künstler\u{1F}strasse"
        let timeline = CalendarDayTimeline.build(
            isoDay: "2024-03-10",
            hourlyTracks: [track],
            plays: 3,
            skips: 1,
            trackPlayStats: [statsKey: CalendarTrackPlayStats(plays: 3, skips: 1)]
        )

        XCTAssertEqual(timeline.playStats(for: track), CalendarTrackPlayStats(plays: 3, skips: 1))
    }

    @MainActor
    func testCalendarDayTimelineClustersMergeTracksBySQLKeys() {
        let tracks = [
            CalendarHourTrack(hour: 10, title: "Straße", artist: "Artist", milliseconds: 100_000, artistKey: "artist", songKey: "strasse"),
            CalendarHourTrack(hour: 11, title: "STRASSE", artist: "Artist", milliseconds: 250_000, artistKey: "artist", songKey: "strasse")
        ]
        let timeline = CalendarDayTimeline.build(
            isoDay: "2024-03-10",
            hourlyTracks: tracks,
            plays: nil,
            skips: nil,
            trackPlayStats: [:]
        )

        XCTAssertEqual(timeline.clusters.count, 1)
        XCTAssertEqual(timeline.clusters[0].tracks.count, 1)
        XCTAssertEqual(timeline.clusters[0].tracks[0].milliseconds, 350_000)
        XCTAssertEqual(timeline.clusters[0].tracks[0].hour, 11)
    }

    @MainActor
    func testGenreRowViewDisablesPointerHoverWithoutHandler() {
        let row = GenreRowView()
        let genre = GenreStat(
            index: 0,
            key: "rock",
            name: "Rock",
            milliseconds: 60_000,
            minutes: 1,
            share: 0.5,
            windowMilliseconds: 120_000,
            windowMinutes: 2,
            shareOfWindowGenre: 0.5,
            isOther: false,
            isUnknown: false,
            memberCount: 1
        )
        row.configure(genre: genre)
        let dummyEvent = NSEvent.enterExitEvent(
            with: .mouseEntered,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            trackingNumber: 0,
            userData: nil
        )!
        row.mouseEntered(with: dummyEvent)
        XCTAssertFalse(row.isRowHoverActiveForTesting)

        row.onSelectGenre = { _ in }
        row.mouseEntered(with: dummyEvent)
        XCTAssertTrue(row.isRowHoverActiveForTesting)
    }

    func testHomeArtworkSpecAlbumDistinctFromSong() {
        let album = HomeArtworkSpec.album(title: "Sample Album", artist: "Sample Artist", circular: false)
        let song = HomeArtworkSpec.song(id: nil, title: "Sample Album", artist: "Sample Artist", circular: false)
        XCTAssertNotEqual(album, song)
    }

    func testEraPeriodReaderDoesNotFallBackToLegacyErasJSON() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("era-no-fallback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let legacyEras = """
        {"validation":{"actual_recorded_ms":1000},"primary":{"eras_compact":[{"block_start_monday":"2024-01-01","start_monday":"2024-01-01","end_sunday":"2024-01-07","supported_weeks":1,"confidence":"high"}]}}
        """
        try Data(legacyEras.utf8).write(to: dir.appendingPathComponent("eras.json"))
        let dashboardURL = dir.appendingPathComponent("dashboard.json")
        XCTAssertThrowsError(try EraPeriodReader.load(beside: dashboardURL))
    }

    @MainActor
    func testCalendarJournalViewFilterChipAndEmptyDataState() {
        let view = CalendarJournalView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        view.configure(
            years: [],
            activeYear: nil,
            dailyTotals: [:],
            validRange: 0...0,
            selectedDayISO: nil,
            artistName: "Filter Artist",
            descendingMonths: true
        )
        XCTAssertTrue(view.isFilterChipVisible)

        view.configure(
            years: [],
            activeYear: nil,
            dailyTotals: [:],
            validRange: 0...0,
            selectedDayISO: nil,
            artistName: nil,
            descendingMonths: true
        )
        XCTAssertFalse(view.isFilterChipVisible)
    }
}
