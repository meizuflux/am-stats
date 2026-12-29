import Foundation
import XCTest
@testable import ListeningHistory

// Synthetic fixtures only. No private exports, local reports or real music data.
final class MusicDetailPerformanceRegressionTests: XCTestCase {
    private func makeAlbumFixture() -> (songs: SongsArchive, days: DayDetailArchive) {
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song(
                "top-track", "Top Track", artist: "Artist A",
                months: [MusicDetailTestSupport.month("2024-03", plays: 3, ms: 2_500)]
            ),
            MusicDetailTestSupport.song(
                "known-track", "Known Track", artist: "Artist A",
                months: [MusicDetailTestSupport.month("2024-03", plays: 2, ms: 1_200)]
            ),
            MusicDetailTestSupport.song(
                "unique-long", "Long Track", artist: "Artist A",
                months: [MusicDetailTestSupport.month("2024-03", plays: 4, ms: 1_800)]
            ),
            MusicDetailTestSupport.song(
                "unique-short", "Short Track", artist: "Artist A",
                months: [MusicDetailTestSupport.month("2024-03", plays: 1, ms: 300)]
            ),
            MusicDetailTestSupport.song(
                "twin-low", "Twin Song", artist: "Artist A",
                months: [MusicDetailTestSupport.month("2024-03", plays: 9, ms: 400)]
            ),
            MusicDetailTestSupport.song(
                "twin-high", "Twin Song", artist: "Artist A",
                months: [MusicDetailTestSupport.month("2024-03", plays: 9, ms: 900)]
            ),
            MusicDetailTestSupport.song(
                "orphan-credited", "Orphan Song", artist: "Artist A",
                months: [MusicDetailTestSupport.month("2024-03", plays: 50, ms: 99_000)]
            ),
            MusicDetailTestSupport.song(
                "orphan-uncredited", "Orphan Song", artist: nil,
                months: [MusicDetailTestSupport.month("2024-03", plays: 1, ms: 100)]
            )
        ])
        let days = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(1), [
                MusicDetailTestSupport.dayRow(title: "Top Track", album: "Top Album", artist: "Artist A", ms: 2_000),
                MusicDetailTestSupport.dayRow(title: "Long Track", album: "Unique Album", artist: "Artist A", ms: 900),
                MusicDetailTestSupport.dayRow(title: "Short Track", album: "Unique Album", artist: "Artist A", ms: 300)
            ]),
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Top Track", album: "Top Album", artist: "Artist A", ms: 1_000),
                MusicDetailTestSupport.dayRow(title: "Unknown Track", album: "Alpha Album", artist: "Artist A", ms: 1_200),
                MusicDetailTestSupport.dayRow(title: "Known Track", album: "Alpha Album", artist: "Artist A", ms: 400),
                MusicDetailTestSupport.dayRow(title: "Twin Song", album: "Ambiguous Album", artist: "Artist A", ms: 1_000),
                MusicDetailTestSupport.dayRow(title: "Shared Track", album: "Shared Title", artist: nil, ms: 1_000),
                MusicDetailTestSupport.dayRow(title: "Shared Track", album: "Shared Title", artist: "Artist A", ms: 1_000),
                MusicDetailTestSupport.dayRow(title: "Shared Track", album: "Shared Title", artist: "Artist B", ms: 1_000),
                MusicDetailTestSupport.dayRow(title: "Orphan Song", album: "Orphan Album", artist: nil, ms: 800),
                MusicDetailTestSupport.dayRow(title: "Ghost Track", album: "Ghost Album", artist: "Artist A", ms: 500)
            ])
        ])
        return (songs, days)
    }

    func testArtistBrowseEntriesOrderFieldsAndRepeatedSpellings() {
        let store = MusicDetailTestSupport.store([
            MusicDetailTestSupport.row(2, artist: "Alpha", genre: "Rock", milliseconds: 1_000),
            MusicDetailTestSupport.row(1, artist: "ALPHA", genre: "Pop", milliseconds: 2_000),
            MusicDetailTestSupport.row(0, artist: "Beta", genre: "Rock", milliseconds: 500),
            MusicDetailTestSupport.row(0, artist: "   ", genre: "Rock", milliseconds: 900),
            MusicDetailTestSupport.row(0, artist: nil, genre: "Rock", milliseconds: 900)
        ])
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song(
                "s1", "Song One", artist: "Alpha",
                months: [MusicDetailTestSupport.month("2024-03", plays: 2, ms: 1_000)]
            ),
            MusicDetailTestSupport.song(
                "s2", "Song Two", artist: "alpha",
                months: [MusicDetailTestSupport.month("2024-03", plays: 3, ms: 1_500)]
            ),
            MusicDetailTestSupport.song(
                "s3", "Song Three", artist: "Delta",
                months: [MusicDetailTestSupport.month("2024-03", plays: 4, ms: 800)]
            )
        ])
        let days = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Song One", album: "Alpha Album", artist: "Alpha", ms: 400),
                MusicDetailTestSupport.dayRow(title: "Song One", album: "Alpha Album", artist: "ALPHA", ms: 100),
                MusicDetailTestSupport.dayRow(title: "Other", album: "Beta Album", artist: "Beta", ms: 300),
                MusicDetailTestSupport.dayRow(title: "Orphan", album: "Uncredited Album", artist: nil, ms: 200)
            ])
        ])
        let index = MusicDetailTestSupport.index(store: store, songs: songs, days: days)

        let entries = index.artistBrowseEntries
        XCTAssertEqual(entries.map(\.name), ["Alpha", "Beta", "Delta"])
        XCTAssertEqual(entries.map(\.searchKey), ["alpha", "beta", "delta"])
        XCTAssertEqual(entries.map(\.creditedMilliseconds), [3_000, 500, 0])
        XCTAssertEqual(entries.map { $0.playCount ?? -1 }, [5, 0, 4])
        XCTAssertEqual(entries.map { $0.songCount ?? -1 }, [2, 0, 1])
        XCTAssertEqual(entries.map { $0.albumCount ?? -1 }, [1, 1, 0])

        let dashboardOnly = MusicDetailTestSupport.index(store: store)
        let dashboardEntries = dashboardOnly.artistBrowseEntries
        XCTAssertEqual(dashboardEntries.map(\.name), ["Alpha", "Beta"])
        XCTAssertEqual(dashboardEntries.map(\.creditedMilliseconds), [3_000, 500])
        XCTAssertTrue(dashboardEntries.allSatisfy {
            $0.playCount == nil && $0.songCount == nil && $0.albumCount == nil
        })
    }

    func testAlbumBrowseEntriesOrderingAndRepresentativeSongSelection() {
        let fixture = makeAlbumFixture()
        let index = MusicDetailTestSupport.index(
            store: MusicDetailTestSupport.store([]),
            songs: fixture.songs,
            days: fixture.days
        )

        let entries = index.albumBrowseEntries
        let expectedTitles = [
            "Top Album", "Alpha Album", "Unique Album", "Ambiguous Album",
            "Shared Title", "Shared Title", "Shared Title", "Orphan Album", "Ghost Album"
        ]
        let expectedArtists: [String?] = [
            "Artist A", "Artist A", "Artist A", "Artist A",
            nil, "Artist A", "Artist B", nil, "Artist A"
        ]
        let expectedRepresentativeIDs: [String?] = [
            "top-track", "known-track", "unique-long", "twin-high",
            nil, nil, nil, "orphan-uncredited", nil
        ]
        let expectedRepresentativeTitles: [String?] = [
            "Top Track", "Known Track", "Long Track", "Twin Song",
            nil, nil, nil, "Orphan Song", nil
        ]

        XCTAssertEqual(entries.map(\.title), expectedTitles)
        XCTAssertEqual(entries.map(\.artist), expectedArtists)
        XCTAssertEqual(entries.map(\.observedMilliseconds), [3_000, 1_600, 1_200, 1_000, 1_000, 1_000, 1_000, 800, 500])
        XCTAssertEqual(entries.map(\.trackCount), [1, 2, 2, 1, 1, 1, 1, 1, 1])
        XCTAssertEqual(entries.map { $0.observedDayCount ?? -1 }, [2, 1, 1, 1, 1, 1, 1, 1, 1])
        XCTAssertEqual(entries.map(\.representativeSongID), expectedRepresentativeIDs)
        XCTAssertEqual(entries.map(\.representativeSongTitle), expectedRepresentativeTitles)
    }

    func testAlbumBrowseRepresentativesClearWhenSongsUnavailable() {
        let fixture = makeAlbumFixture()
        let index = MusicDetailTestSupport.index(
            store: MusicDetailTestSupport.store([]),
            songs: nil,
            days: fixture.days
        )
        XCTAssertEqual(index.songsStatus, .missing)

        let entries = index.albumBrowseEntries
        XCTAssertEqual(entries.map(\.title), [
            "Top Album", "Alpha Album", "Unique Album", "Ambiguous Album",
            "Shared Title", "Shared Title", "Shared Title", "Orphan Album", "Ghost Album"
        ])
        XCTAssertTrue(entries.allSatisfy {
            $0.representativeSongID == nil && $0.representativeSongTitle == nil
        })

        guard case .artist(let page) = index.page(for: .artist(id: nil, name: "Artist A")) else {
            return XCTFail("Expected an artist page from day detail")
        }
        XCTAssertEqual(page.albums.map(\.title), [
            "Top Album", "Alpha Album", "Unique Album", "Ambiguous Album", "Shared Title", "Ghost Album"
        ])
        XCTAssertTrue(page.albums.allSatisfy {
            $0.representativeSongID == nil && $0.representativeSongTitle == nil
        })
    }

    func testArtistPageAlbumLinksReuseAlbumBrowseRepresentatives() {
        let fixture = makeAlbumFixture()
        let index = MusicDetailTestSupport.index(
            store: MusicDetailTestSupport.store([]),
            songs: fixture.songs,
            days: fixture.days
        )
        let browse = index.albumBrowseEntries

        guard case .artist(let page) = index.page(for: .artist(id: nil, name: "artist a")) else {
            return XCTFail("Expected an artist page")
        }
        XCTAssertEqual(page.name, "Artist A")
        XCTAssertEqual(page.albums.map(\.title), [
            "Top Album", "Alpha Album", "Unique Album", "Ambiguous Album", "Shared Title", "Ghost Album"
        ])
        for link in page.albums {
            guard let entry = browse.first(where: { $0.title == link.title && $0.artist == link.artist }) else {
                XCTFail("Missing browse entry for \(link.title)")
                continue
            }
            XCTAssertEqual(link.representativeSongID, entry.representativeSongID, link.title)
            XCTAssertEqual(link.representativeSongTitle, entry.representativeSongTitle, link.title)
            XCTAssertEqual(link.observedMilliseconds, entry.observedMilliseconds, link.title)
            XCTAssertEqual(link.observedDayCount, entry.observedDayCount ?? -1, link.title)
            XCTAssertEqual(link.trackCount, entry.trackCount, link.title)
            XCTAssertEqual(link.route, .album(id: nil, title: link.title, artist: link.artist, artistIsKnown: true))
        }

        XCTAssertEqual(page.albums.first { $0.title == "Alpha Album" }?.representativeSongID, "known-track")
        XCTAssertEqual(page.albums.first { $0.title == "Ambiguous Album" }?.representativeSongID, "twin-high")
        XCTAssertNil(page.albums.first { $0.title == "Ghost Album" }?.representativeSongID)
        XCTAssertEqual(
            browse.first { $0.title == "Orphan Album" }?.representativeSongID,
            "orphan-uncredited"
        )
    }

    func testActivityGenreAndDayDetailAggregationWithRepeatedSpellings() {
        let store = MusicDetailTestSupport.store([
            MusicDetailTestSupport.row(2, artist: "The Band", genre: "Rock", milliseconds: 3_000),
            MusicDetailTestSupport.row(1, artist: "the band", genre: "Rock", milliseconds: 2_000),
            MusicDetailTestSupport.row(0, artist: "THE  BAND", genre: "Jazz", milliseconds: 1_000),
            MusicDetailTestSupport.row(0, artist: "The Band", genre: nil, milliseconds: 500),
            MusicDetailTestSupport.row(0, artist: "Other Artist", genre: "Rock", milliseconds: 7_000)
        ])
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song(
                "track-one", "Track One", artist: "The Band",
                months: [MusicDetailTestSupport.month("2024-03", plays: 5, ms: 2_200)]
            )
        ])
        let days = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(1), [
                MusicDetailTestSupport.dayRow(
                    title: "  Track One  ", album: "  Great Album  ", artist: "The Band",
                    ms: 1_000, plays: 2, skips: 1
                ),
                MusicDetailTestSupport.dayRow(
                    title: "Track One", album: "great album", artist: "the band", ms: 500
                ),
                MusicDetailTestSupport.dayRow(
                    title: nil, album: "great album", artist: "THE  BAND", ms: 100
                )
            ]),
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(
                    title: "Track One", album: "GREAT ALBUM", artist: "THE BAND",
                    ms: 700, plays: 3, skips: 0
                ),
                MusicDetailTestSupport.dayRow(
                    title: "Other Track", album: "great album", artist: "The Band", ms: 200
                ),
                MusicDetailTestSupport.dayRow(
                    title: "Orphan", album: nil, artist: "The Band", ms: 50
                )
            ])
        ])
        let index = MusicDetailTestSupport.index(store: store, songs: songs, days: days)

        guard case .artist(let artistPage) = index.page(for: .artist(id: nil, name: "the  band")) else {
            return XCTFail("Expected an artist page")
        }
        XCTAssertEqual(artistPage.name, "The Band")
        XCTAssertEqual(artistPage.route, .artist(id: nil, name: "The Band"))
        XCTAssertTrue(artistPage.notes.contains(
            "Matched multiple Play Activity spellings: The Band, the band, THE  BAND."
        ))
        let activity = artistPage.playActivity
        XCTAssertEqual(activity?.creditedMilliseconds, 6_500)
        XCTAssertEqual(activity?.activeDayCount, 3)
        XCTAssertEqual(activity?.firstDayISO, MusicDetailTestSupport.dayISO(2))
        XCTAssertEqual(activity?.lastDayISO, MusicDetailTestSupport.dayISO(0))
        XCTAssertEqual(activity?.topGenres.map(\.name), ["Rock", "Jazz"])
        XCTAssertEqual(activity?.topGenres.map(\.milliseconds), [5_000, 1_000])
        XCTAssertEqual(activity?.topGenres.first?.share ?? 0, 5_000.0 / 6_500.0, accuracy: 0.0001)
        XCTAssertEqual(activity?.topGenres.last?.share ?? 0, 1_000.0 / 6_500.0, accuracy: 0.0001)
        XCTAssertEqual(activity?.hasUnknownGenreTime, true)
        XCTAssertEqual(artistPage.albums.count, 1)
        XCTAssertEqual(artistPage.albums.first?.representativeSongID, "track-one")

        guard case .album(let albumPage) = index.page(for: .album(
            id: nil, title: "great album", artist: "the band", artistIsKnown: true
        )) else {
            return XCTFail("Expected an album page")
        }
        XCTAssertEqual(albumPage.title, "Great Album")
        XCTAssertEqual(albumPage.artist, "The Band")
        XCTAssertEqual(albumPage.observedMilliseconds, 2_500)
        XCTAssertEqual(albumPage.observedDayCount, 2)
        XCTAssertEqual(albumPage.firstObservedDate, MusicDetailTestSupport.dayISO(1))
        XCTAssertEqual(albumPage.lastObservedDate, MusicDetailTestSupport.dayISO(0))
        XCTAssertEqual(albumPage.rowCount, 5)
        XCTAssertEqual(albumPage.untitledRowCount, 1)
        XCTAssertEqual(albumPage.untitledMilliseconds, 100)
        XCTAssertEqual(albumPage.plays, MusicCounterCoverage(value: 5, matchedRows: 2, totalRows: 5))
        XCTAssertEqual(albumPage.skips, MusicCounterCoverage(value: 1, matchedRows: 2, totalRows: 5))
        XCTAssertEqual(albumPage.tracks.map(\.title), ["Track One", "Other Track"])
        XCTAssertEqual(albumPage.tracks.map(\.observedMilliseconds), [2_200, 200])
        XCTAssertEqual(albumPage.tracks.first?.observedDayCount, 2)
        XCTAssertEqual(albumPage.tracks.first?.plays, MusicCounterCoverage(value: 5, matchedRows: 2, totalRows: 3))
        XCTAssertEqual(albumPage.tracks.first?.skips, MusicCounterCoverage(value: 1, matchedRows: 2, totalRows: 3))
        XCTAssertEqual(albumPage.tracks.first?.songResolution, .resolved(
            id: "track-one",
            title: "Track One",
            artist: "The Band",
            route: .song(recordingID: nil, trackID: nil, id: "track-one", title: "Track One", artist: "The Band")
        ))
        XCTAssertEqual(albumPage.tracks.last?.songResolution, .notInSongs)
        XCTAssertEqual(index.missingAlbumMilliseconds, 50)

        guard case .song(let songPage) = index.page(for: .song(recordingID: nil, trackID: nil, id: "track-one", title: nil, artist: nil)),
              let observed = songPage.observed else {
            return XCTFail("Expected an observed song page")
        }
        XCTAssertEqual(observed.observedMilliseconds, 2_200)
        XCTAssertEqual(observed.observedDayCount, 2)
        XCTAssertEqual(observed.firstObservationDate, MusicDetailTestSupport.dayISO(1))
        XCTAssertEqual(observed.lastObservationDate, MusicDetailTestSupport.dayISO(0))
        XCTAssertEqual(observed.dailyTime, [
            MusicDetailTestSupport.dayISO(1): 1_500,
            MusicDetailTestSupport.dayISO(0): 700
        ])
        XCTAssertEqual(observed.plays, MusicCounterCoverage(value: 5, matchedRows: 2, totalRows: 3))
        XCTAssertEqual(observed.skips, MusicCounterCoverage(value: 1, matchedRows: 2, totalRows: 3))
        XCTAssertEqual(observed.rowsWithMissingAlbum, 0)
        XCTAssertEqual(observed.missingAlbumMilliseconds, 0)
        XCTAssertEqual(observed.albums.map(\.title), ["Great Album"])
        XCTAssertEqual(observed.albums.first?.artist, "The Band")
        XCTAssertEqual(observed.albums.first?.observedMilliseconds, 2_200)
        XCTAssertEqual(observed.albums.first?.observedDayCount, 2)
        XCTAssertEqual(observed.albums.first?.trackCount, 1)
    }
}
