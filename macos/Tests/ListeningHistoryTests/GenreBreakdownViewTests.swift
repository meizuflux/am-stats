import XCTest
@testable import ListeningHistory

final class GenreBreakdownViewTests: XCTestCase {
    @MainActor
    func testUpdateShowsReconciledSubtitleRowsAndArtistNote() throws {
        let endDate = try XCTUnwrap(CivilDate.parseISO("2024-03-15"))
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2024-03-15", artist: "A", genre: "Rock", milliseconds: 120_000),
            DashboardRow(date: "2024-03-15", artist: "B", genre: "Pop", milliseconds: 60_000)
        ], endDate: endDate)

        func stat(index: Int, key: String, name: String, milliseconds: Int64) -> GenreStat {
            GenreStat(
                index: index, key: key, name: name, milliseconds: milliseconds,
                minutes: 0, share: 0, windowMilliseconds: 240_000, windowMinutes: 4,
                shareOfWindowGenre: 0.5, isOther: false, isUnknown: false, memberCount: 1
            )
        }
        let rock = stat(index: 0, key: "rock", name: "Rock", milliseconds: 120_000)
        let pop = stat(index: 1, key: "pop", name: "Pop", milliseconds: 60_000)

        let view = GenreBreakdownView()
        view.update(
            snapshot: store.snapshot,
            genres: HomeGenreBreakdown(items: [rock, pop], totalMilliseconds: 180_000, otherMemberCount: 3),
            partial: true
        )
        XCTAssertEqual(view.subtitleTextForTesting, "Top 2 of 5 · 3 in Other")
        XCTAssertEqual(view.subtitleToolTipForTesting, "Partial Play Activity coverage in this selection.")
        XCTAssertEqual(
            view.genreRowViewsForTesting.compactMap { $0.accessibilityLabel() },
            ["Rock, 2m, 66.7%", "Pop, 1m, 33.3%"]
        )
        XCTAssertFalse(view.isGenreNoteVisibleForTesting)

        // Shrinking the breakdown reuses the row pool and hides the extra row.
        view.update(
            snapshot: store.snapshot,
            genres: HomeGenreBreakdown(items: [rock], totalMilliseconds: 120_000, otherMemberCount: 0),
            partial: false
        )
        XCTAssertEqual(view.subtitleTextForTesting, "Share of recorded time")
        XCTAssertNil(view.subtitleToolTipForTesting)
        XCTAssertEqual(view.genreRowViewsForTesting.count, 2)
        XCTAssertEqual(view.genreRowViewsForTesting.filter { !$0.isHidden }.count, 1)
        XCTAssertTrue(view.genreRowViewsForTesting[1].isHidden)

        // Filtering to an artist switches the subtitle and shows the note box.
        XCTAssertTrue(store.toggleArtist(named: "A"))
        view.update(
            snapshot: store.snapshot,
            genres: HomeGenreBreakdown(items: [rock], totalMilliseconds: 120_000, otherMemberCount: 2),
            partial: false
        )
        XCTAssertEqual(view.subtitleTextForTesting, "Filtered to A · 2 in Other")
        XCTAssertTrue(view.isGenreNoteVisibleForTesting)
        XCTAssertEqual(
            view.genreNoteTextForTesting,
            "A accounts for 50.0% of Rock time (2 minutes of 4 minutes) in this window."
        )
    }

    @MainActor
    func testGenresUnavailableShowsSnapshotFallbackHelp() throws {
        let endDate = try XCTUnwrap(CivilDate.parseISO("2024-03-15"))
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2024-03-15", artist: "A", genre: "Rock", milliseconds: 120_000),
            DashboardRow(date: "2024-03-15", artist: "B", genre: "Pop", milliseconds: 60_000)
        ], endDate: endDate)
        let view = GenreBreakdownView()

        // Failure path: tooltip/a11y name the snapshot fallback, even when
        // the selection is also partial; rows still come from the snapshot.
        view.update(snapshot: store.snapshot, genres: nil, partial: true, genresUnavailable: true)
        XCTAssertEqual(view.subtitleToolTipForTesting,
                       "Genre breakdown unavailable — showing snapshot totals.")
        XCTAssertEqual(view.subtitleAccessibilityHelpForTesting,
                       "Genre breakdown unavailable — showing snapshot totals.")
        XCTAssertEqual(view.subtitleTextForTesting, "Share of recorded time")
        XCTAssertEqual(
            view.genreRowViewsForTesting.compactMap { $0.accessibilityLabel() },
            ["Rock, 2m, 66.7%", "Pop, 1m, 33.3%"]
        )

        // Non-failure path is unchanged: partial help only when partial.
        view.update(snapshot: store.snapshot, genres: nil, partial: true, genresUnavailable: false)
        XCTAssertEqual(view.subtitleToolTipForTesting, "Partial Play Activity coverage in this selection.")
        view.update(snapshot: store.snapshot, genres: nil, partial: false, genresUnavailable: false)
        XCTAssertNil(view.subtitleToolTipForTesting)
    }
}
