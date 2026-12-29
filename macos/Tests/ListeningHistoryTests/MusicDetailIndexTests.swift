import Foundation
import XCTest
@testable import ListeningHistory

// Synthetic fixtures only. No private exports, local reports or real music data.

enum MusicDetailTestSupport {
    static let endDate = CivilDate(year: 2024, month: 3, day: 15)
    static let endISO = "2024-03-15"

    static func dayISO(_ daysAgo: Int) -> String {
        CivilDate.fromDayNumber(endDate.dayNumber - daysAgo).isoString
    }

    static func store(_ rows: [DashboardRow]) -> DashboardStore {
        DashboardStore(rawRows: rows, endDate: endDate)
    }

    static func row(_ daysAgo: Int, artist: String?, genre: String?, milliseconds: Int64) -> DashboardRow {
        DashboardRow(date: dayISO(daysAgo), artist: artist, genre: genre, milliseconds: milliseconds)
    }

    static func song(
        _ id: String,
        _ title: String,
        artist: String? = "Artist A",
        months: [SongMonth] = [],
        recordingKey: String? = nil,
        isrc: String? = nil,
        albumTitle: String? = nil,
        genre: String? = nil,
        durationMS: Int64? = nil,
        catalogID: String? = nil,
        identityStatus: String? = nil,
        metadataSource: String? = nil
    ) -> SongRecord {
        SongRecord(
            id: id,
            title: title,
            artist: artist,
            months: months,
            recordingKey: recordingKey,
            isrc: isrc,
            albumTitle: albumTitle,
            genre: genre,
            durationMS: durationMS,
            catalogID: catalogID,
            identityStatus: identityStatus,
            metadataSource: metadataSource
        )
    }

    static func month(_ month: String, plays: Int, skips: Int = 0, ms: Int64) -> SongMonth {
        SongMonth(month: month, plays: plays, skips: skips, milliseconds: ms)
    }

    static func songs(_ list: [SongRecord]) -> SongsArchive {
        SongsArchive(schemaVersion: 2, through: endISO, songs: list)
    }

    static func dayRow(
        title: String?,
        album: String?,
        artist: String?,
        ms: Int64,
        plays: Int? = nil,
        skips: Int? = nil,
        genre: String? = nil,
        reason: String? = nil
    ) -> DayDetailRow {
        DayDetailRow(
            title: title,
            album: album,
            artist: artist,
            genre: genre,
            reason: reason,
            milliseconds: ms,
            plays: plays,
            skips: skips
        )
    }

    static func days(_ entries: [(String, [DayDetailRow])]) -> DayDetailArchive {
        var map: [String: [DayDetailRow]] = [:]
        for (date, rows) in entries {
            map[date] = rows
        }
        return DayDetailArchive(
            days: map,
            playCoverage: DayPlayCoverage(
                available: true,
                through: endISO,
                matchedDayRows: nil,
                unmatchedDayRows: nil,
                ambiguousKeys: nil,
                unavailableReason: nil
            )
        )
    }

    static func index(
        store: DashboardStore,
        songs archive: SongsArchive? = nil,
        days archiveDays: DayDetailArchive? = nil
    ) -> MusicDetailIndex {
        MusicDetailIndex(
            store: store,
            songs: archive,
            days: archiveDays,
            songsStatus: archive == nil ? .missing : .available,
            daysStatus: archiveDays == nil ? .missing : .available
        )
    }

    static func writeSnapshot(
        directory: URL,
        rows: [DashboardRow],
        songs: SongsArchive?,
        days: DayDetailArchive?
    ) throws -> (directory: URL, dashboardPath: String) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let dbURL = directory.appendingPathComponent(ListeningDatabaseLocation.fileName)
        let document = DashboardDocument(schemaVersion: 1, endDate: endISO, rows: rows)
        try FeatureDatabaseTestSupport.makeDatabase(
            at: dbURL,
            dashboard: document,
            songs: songs,
            days: days
        )
        return (directory, dbURL.path)
    }

    static func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("music-detail-tests-\(UUID().uuidString)", isDirectory: true)
    }
}

private actor MusicDetailDecodeGate {
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func pauseDecode() async {
        started = true
        for waiter in startWaiters { waiter.resume() }
        startWaiters.removeAll()
        if !released {
            await withCheckedContinuation { releaseWaiters.append($0) }
        }
    }

    func waitForDecodeStart() async {
        if started { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func release() {
        released = true
        for waiter in releaseWaiters { waiter.resume() }
        releaseWaiters.removeAll()
    }
}

final class MusicDetailIndexTests: XCTestCase {

    func testConfirmedRecordingGroupsResolveAnyMemberIDWithMergedMonthsAndMetadata() throws {
        let store = MusicDetailTestSupport.store([
            .init(date: MusicDetailTestSupport.dayISO(0), artist: "Artist A", genre: "Pop", milliseconds: 9_000)
        ])
        let rawSongs = [
            MusicDetailTestSupport.song(
                "track-b", "Grouped Song", artist: "Artist A",
                months: [
                    MusicDetailTestSupport.month("2024-03", plays: 3, skips: 1, ms: 300),
                    MusicDetailTestSupport.month("2024-02", plays: 1, ms: 100)
                ],
                recordingKey: "isrc:us-s1z-24-00001", isrc: "US-S1Z-24-00001",
                albumTitle: "Grouped Album", genre: "Pop", durationMS: 180_000,
                catalogID: "123456", identityStatus: "confirmed", metadataSource: "metadata"
            ),
            MusicDetailTestSupport.song(
                "track-a", "Grouped Song", artist: "Artist A",
                months: [MusicDetailTestSupport.month("2024-03", plays: 2, ms: 200)],
                recordingKey: "isrc:us-s1z-24-00001", isrc: "US-S1Z-24-00001",
                albumTitle: "Grouped Album", genre: "Pop", durationMS: 180_000,
                catalogID: "123456", identityStatus: "confirmed", metadataSource: "metadata"
            )
        ]
        let archive = MusicDetailTestSupport.songs(rawSongs)
        let grouped = SongRecord.groupedByRecording(archive.songs)
        XCTAssertEqual(archive.songs.count, 2, "Raw archive rows stay distinct")
        XCTAssertEqual(grouped.count, 1)
        let representative = try XCTUnwrap(grouped.first)
        XCTAssertEqual(representative.memberIDs, ["track-a", "track-b"])
        XCTAssertEqual(representative.totalPlays, 6)
        XCTAssertEqual(representative.totalMilliseconds, 600)

        let index = MusicDetailTestSupport.index(store: store, songs: archive)

        // Any original member ID resolves to the same confirmed group.
        for memberID in ["track-a", "track-b"] {
            guard case .song(let page) = index.page(for: .song(recordingID: nil, trackID: nil, id: memberID, title: nil, artist: nil)) else {
                return XCTFail("Expected grouped song page for original ID \(memberID)")
            }
            let record = try XCTUnwrap(page.record)
            XCTAssertEqual(record.id, representative.id)
            XCTAssertEqual(record.memberIDs, ["track-a", "track-b"])
            XCTAssertEqual(record.totalPlays, 6)
            XCTAssertEqual(record.totalSkips, 1)
            XCTAssertEqual(record.totalMilliseconds, 600)
            XCTAssertEqual(record.albumTitle, "Grouped Album")
            XCTAssertEqual(record.durationMS, 180_000)
            XCTAssertEqual(record.catalogID, "123456")
            XCTAssertEqual(page.route, .songLink(representative))
        }

        // Overview title-only navigation resolves the unique confirmed group.
        guard case .song(let titlePage) = index.page(for: .song(recordingID: nil, trackID: nil, id: nil, title: "grouped song", artist: "Artist A")) else {
            return XCTFail("Expected title-only navigation to resolve the confirmed group")
        }
        XCTAssertEqual(titlePage.record?.id, representative.id)
        XCTAssertEqual(titlePage.record?.memberIDs, ["track-a", "track-b"])
        XCTAssertEqual(titlePage.record?.totalPlays, 6)
        XCTAssertEqual(titlePage.route, .songLink(representative))

        // Artist lists and browse counters include the group once, with summed months.
        guard case .artist(let artistPage) = index.page(for: .artist(id: nil, name: "Artist A")) else {
            return XCTFail("Expected artist page")
        }
        XCTAssertEqual(artistPage.songs.map(\.id), [representative.id])
        XCTAssertEqual(artistPage.songs.first?.totalPlays, 6)
        let entry = try XCTUnwrap(index.artistBrowseEntries.first { $0.name == "Artist A" })
        XCTAssertEqual(entry.songCount, 1)
        XCTAssertEqual(entry.playCount, 6)

        // Scoped records filter grouped months without losing metadata or member identities.
        let feb = MusicDetailScope(kind: .month(2024, 2), label: "Feb 2024")
        guard case .song(let scopedPage) = index.page(
            for: .song(recordingID: nil, trackID: nil, id: "track-a", title: nil, artist: nil),
            scope: feb,
            store: store
        ) else {
            return XCTFail("Expected scoped grouped song page")
        }
        let scoped = try XCTUnwrap(scopedPage.record)
        XCTAssertEqual(scoped.id, representative.id)
        XCTAssertEqual(scoped.memberIDs, ["track-a", "track-b"])
        XCTAssertEqual(scoped.totalPlays, 1)
        XCTAssertEqual(scoped.totalMilliseconds, 100)
        XCTAssertEqual(scoped.months.map(\.month), ["2024-02"])
        XCTAssertEqual(scoped.recordingKey, "isrc:us-s1z-24-00001")
        XCTAssertEqual(scoped.isrc, "US-S1Z-24-00001")
        XCTAssertEqual(scoped.albumTitle, "Grouped Album")
        XCTAssertEqual(scoped.genre, "Pop")
        XCTAssertEqual(scoped.durationMS, 180_000)
        XCTAssertEqual(scoped.catalogID, "123456")
        XCTAssertEqual(scoped.identityStatus, "confirmed")
        XCTAssertEqual(scoped.metadataSource, "metadata")

        guard case .artist(let scopedArtist) = index.page(for: .artist(id: nil, name: "Artist A"), scope: feb, store: store) else {
            return XCTFail("Expected scoped artist page")
        }
        XCTAssertEqual(scopedArtist.songs.map(\.id), [representative.id])
        XCTAssertEqual(scopedArtist.songs.first?.totalPlays ?? -1, 1)
    }

    func testDistinctConflictsStayIndependentAndAmbiguousObservedTotalsAreNotAttributed() throws {
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song(
                "conflict-a", "Shared Conflict", artist: "Artist A",
                months: [MusicDetailTestSupport.month("2024-03", plays: 4, ms: 400)],
                recordingKey: "isrc:conflict-one", isrc: "US-S1Z-24-00001",
                albumTitle: "Album One", genre: "Pop", durationMS: 180_000,
                catalogID: "111111", identityStatus: "confirmed", metadataSource: "metadata"
            ),
            MusicDetailTestSupport.song(
                "conflict-b", "Shared Conflict", artist: "Artist A",
                months: [MusicDetailTestSupport.month("2024-03", plays: 5, ms: 500)],
                recordingKey: "isrc:conflict-two", isrc: "US-S1Z-24-00002",
                albumTitle: "Album Two", genre: "Pop", durationMS: 210_000,
                catalogID: "222222", identityStatus: "confirmed", metadataSource: "metadata"
            )
        ])
        XCTAssertEqual(SongRecord.groupedByRecording(songs.songs).count, 2)
        let days = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(
                    title: "Shared Conflict", album: "Day Album", artist: "Artist A",
                    ms: 900, plays: 9, skips: 2
                )
            ])
        ])
        let index = MusicDetailTestSupport.index(store: MusicDetailTestSupport.store([]), songs: songs, days: days)

        guard case .songChoices(let title, let artist, let candidates) = index.page(
            for: .song(recordingID: nil, trackID: nil, id: nil, title: "Shared Conflict", artist: "Artist A")
        ) else {
            return XCTFail("Expected independent choices for conflicting recordings")
        }
        XCTAssertEqual(title, "Shared Conflict")
        XCTAssertEqual(artist, "Artist A")
        XCTAssertEqual(Set(candidates.map(\.id)), ["conflict-a", "conflict-b"])
        let first = try XCTUnwrap(candidates.first { $0.id == "conflict-a" })
        XCTAssertEqual(first.albumTitle, "Album One")
        XCTAssertEqual(first.durationMS, 180_000)
        XCTAssertEqual(first.catalogID, "111111")
        XCTAssertEqual(first.memberIDs, ["conflict-a"])
        let second = try XCTUnwrap(candidates.first { $0.id == "conflict-b" })
        XCTAssertEqual(second.albumTitle, "Album Two")
        XCTAssertEqual(second.durationMS, 210_000)
        XCTAssertEqual(second.catalogID, "222222")
        XCTAssertEqual(second.memberIDs, ["conflict-b"])

        // Exact member routes resolve their own independent group, but ambiguous day
        // totals are never attributed to one arbitrary candidate.
        for id in ["conflict-a", "conflict-b"] {
            guard case .song(let page) = index.page(for: .song(recordingID: nil, trackID: nil, id: id, title: nil, artist: nil)) else {
                return XCTFail("Expected independent song page for \(id)")
            }
            XCTAssertEqual(page.record?.id, id)
            XCTAssertNil(page.observed)
            XCTAssertTrue(page.notes.joined(separator: " ").contains("not attributed"))
        }

        guard case .album(let album) = index.page(
            for: .album(id: nil, title: "Day Album", artist: "Artist A", artistIsKnown: true)
        ) else {
            return XCTFail("Expected album page")
        }
        let track = try XCTUnwrap(album.tracks.first)
        XCTAssertEqual(track.songResolution, .ambiguous(
            route: .song(recordingID: nil, trackID: nil, id: nil, title: "Shared Conflict", artist: "Artist A"),
            candidateCount: 2
        ))
        XCTAssertEqual(track.observedMilliseconds, 900)
        XCTAssertEqual(track.plays.value, 9)
    }


    func testArtistPageUsesCreditedPlayActivityGenresAndExactArtistMatching() {
        let store = MusicDetailTestSupport.store([
            .init(date: MusicDetailTestSupport.dayISO(0), artist: "The Band", genre: "Rock", milliseconds: 9_000),
            .init(date: MusicDetailTestSupport.dayISO(1), artist: "The Band", genre: "Rock", milliseconds: 5_000),
            .init(date: MusicDetailTestSupport.dayISO(1), artist: "The Band", genre: "Jazz", milliseconds: 2_000),
            .init(date: MusicDetailTestSupport.dayISO(0), artist: "The Bandmate", genre: "Rock", milliseconds: 7_000),
            .init(date: MusicDetailTestSupport.dayISO(0), artist: nil, genre: "Rock", milliseconds: 4_000)
        ])
        let archive = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song(
                "s1", "First Song", artist: "The Band",
                months: [
                    MusicDetailTestSupport.month("2024-03", plays: 4, skips: 1, ms: 12_000),
                    MusicDetailTestSupport.month("2024-02", plays: 2, ms: 4_000)
                ]
            ),
            MusicDetailTestSupport.song(
                "s2", "Other Song", artist: "The Bandmate",
                months: [MusicDetailTestSupport.month("2024-03", plays: 9, ms: 15_000)]
            )
        ])
        let days = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "First Song", album: "First Album", artist: "The Band", ms: 6_000, plays: 4, skips: 1),
                MusicDetailTestSupport.dayRow(title: "Other Song", album: "Other Album", artist: "The Bandmate", ms: 7_000, plays: 5, skips: 0)
            ]),
            (MusicDetailTestSupport.dayISO(1), [
                MusicDetailTestSupport.dayRow(title: "Second Song", album: "Second Album", artist: "The Band", ms: 3_000, plays: 2, skips: 0)
            ])
        ])
        let index = MusicDetailTestSupport.index(store: store, songs: archive, days: days)

        guard case .artist(let page) = index.page(for: .artist(id: nil, name: "the band")) else {
            return XCTFail("Expected an artist page")
        }
        XCTAssertEqual(page.name, "The Band")
        XCTAssertEqual(page.route, .artist(id: nil, name: "The Band"))
        XCTAssertEqual(page.songs.map(\.id), ["s1"])
        XCTAssertEqual(page.songs.first?.title, "First Song")
        XCTAssertEqual(Set(page.albums.map(\.title)), ["First Album", "Second Album"])
        XCTAssertFalse(page.albums.contains { $0.title == "Other Album" })

        let activity = try? XCTUnwrap(page.playActivity)
        XCTAssertEqual(activity?.creditedMilliseconds, 16_000)
        XCTAssertEqual(activity?.activeDayCount, 2)
        XCTAssertEqual(activity?.firstDayISO, MusicDetailTestSupport.dayISO(1))
        XCTAssertEqual(activity?.lastDayISO, MusicDetailTestSupport.dayISO(0))
        XCTAssertEqual(activity?.topGenres.map(\.name), ["Rock", "Jazz"])
        XCTAssertEqual(activity?.topGenres.first?.milliseconds, 14_000)
        XCTAssertEqual(activity?.topGenres.first?.share ?? 0, 14_000.0 / 16_000.0, accuracy: 0.0001)
        XCTAssertEqual(activity?.hasUnknownGenreTime, false)
        XCTAssertEqual(page.dashboardStatus, .available)
        XCTAssertEqual(page.songsStatus, .available)
        XCTAssertEqual(page.daysStatus, .available)
    }


    func testPlayActivityDailyTracksAndDayDetailAreNeverAddedTogether() {
        let store = MusicDetailTestSupport.store([
            .init(date: MusicDetailTestSupport.dayISO(0), artist: "Artist A", genre: "Pop", milliseconds: 9_000)
        ])
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song(
                "s1", "Observed Song", artist: "Artist A",
                months: [MusicDetailTestSupport.month("2024-03", plays: 10, skips: 1, ms: 1_200)]
            )
        ])
        let days = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Observed Song", album: "Observed Album", artist: "Artist A", ms: 700, plays: 4, skips: 1)
            ]),
            (MusicDetailTestSupport.dayISO(1), [
                MusicDetailTestSupport.dayRow(title: "Observed Song", album: "Observed Album", artist: "Artist A", ms: 300)
            ])
        ])
        let index = MusicDetailTestSupport.index(store: store, songs: songs, days: days)

        guard case .artist(let artist) = index.page(for: .artist(id: nil, name: "Artist A")),
              case .song(let song) = index.page(for: .song(recordingID: nil, trackID: nil, id: "s1", title: nil, artist: nil)),
              case .album(let album) = index.page(for: .album(id: nil, title: "Observed Album", artist: "Artist A", artistIsKnown: true)) else {
            return XCTFail("Expected artist, song and album pages")
        }

        XCTAssertEqual(artist.playActivity?.creditedMilliseconds, 9_000)
        XCTAssertEqual(song.record?.totalMilliseconds, 1_200)
        XCTAssertEqual(song.record?.totalPlays, 10)
        XCTAssertEqual(song.observed?.observedMilliseconds, 1_000)
        XCTAssertEqual(song.observed?.plays.value, 4)
        XCTAssertEqual(song.observed?.plays.state, .partial)
        XCTAssertEqual(song.observed?.plays.matchedRows, 1)
        XCTAssertEqual(song.observed?.plays.totalRows, 2)
        XCTAssertEqual(album.observedMilliseconds, 1_000)
        XCTAssertEqual(album.plays.state, .partial)
        XCTAssertEqual(album.tracks.first?.observedMilliseconds, 1_000)

        XCTAssertNotEqual(song.record?.totalMilliseconds, 9_000 + 1_200 + 1_000)
        XCTAssertTrue(MusicDetailIndex.scopeNote.contains("never added together"))
        XCTAssertTrue(song.notes.joined(separator: " ").contains("not added to Daily Tracks totals"))
        XCTAssertTrue(artist.notes.joined(separator: " ").contains("not added together"))
    }


    func testSongResolutionPrefersIDThenUniqueTitleArtistThenUniqueTitle() {
        let store = MusicDetailTestSupport.store([])
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song("opaque-a", "Same Title", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 10, ms: 1_000)]),
            MusicDetailTestSupport.song("opaque-b", "Same Title", artist: "Artist B", months: [MusicDetailTestSupport.month("2024-03", plays: 5, ms: 900)]),
            MusicDetailTestSupport.song("opaque-c", "One of One", artist: nil, months: [MusicDetailTestSupport.month("2024-03", plays: 2, ms: 300)]),
            MusicDetailTestSupport.song("dup-1", "Duplicate Pair", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 4, ms: 400)]),
            MusicDetailTestSupport.song("dup-2", "Duplicate Pair", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 6, ms: 600)])
        ])
        let index = MusicDetailTestSupport.index(store: store, songs: songs)

        func resolvedID(_ route: MusicRoute) -> String? {
            if case .song(let page) = index.page(for: route) { return page.record?.id }
            return nil
        }

        // Exact ID wins even when title/artist disagree.
        XCTAssertEqual(resolvedID(.song(recordingID: nil, trackID: nil, id: "opaque-a", title: "Wrong", artist: "Wrong")), "opaque-a")
        XCTAssertEqual(resolvedID(.song(recordingID: nil, trackID: nil, id: nil, title: "same title", artist: "artist a")), "opaque-a")
        XCTAssertEqual(resolvedID(.song(recordingID: nil, trackID: nil, id: nil, title: "Same Title", artist: "Artist B")), "opaque-b")
        // Unique title when artist is absent.
        XCTAssertEqual(resolvedID(.song(recordingID: nil, trackID: nil, id: nil, title: "One of One", artist: nil)), "opaque-c")
        // Missing ID falls back to unique title + artist, with an honest note.
        if case .song(let page) = index.page(for: .song(recordingID: nil, trackID: nil, id: "missing-id", title: "Same Title", artist: "Artist A")) {
            XCTAssertEqual(page.record?.id, "opaque-a")
            XCTAssertTrue(page.notes.joined(separator: " ").contains("missing-id"))
        } else {
            XCTFail("Expected ID-miss fallback to resolve by title and artist")
        }

        // Same title without an artist is ambiguous, never merged.
        guard case .songChoices(let title, let artist, let candidates) = index.page(for: .song(recordingID: nil, trackID: nil, id: nil, title: "Same Title", artist: nil)) else {
            return XCTFail("Expected song choices for ambiguous title-only route")
        }
        XCTAssertEqual(title, "Same Title")
        XCTAssertNil(artist)
        XCTAssertEqual(candidates.map(\.id), ["opaque-a", "opaque-b"])

        // Duplicate title + artist IDs are also ambiguous.
        guard case .songChoices(_, _, let duplicates) = index.page(for: .song(recordingID: nil, trackID: nil, id: nil, title: "Duplicate Pair", artist: "Artist A")) else {
            return XCTFail("Expected song choices for duplicate title+artist")
        }
        XCTAssertEqual(Set(duplicates.map(\.id)), ["dup-1", "dup-2"])

        // Unknown song and invalid references are distinct unavailable states.
        guard case .unavailable(let missing) = index.page(for: .song(recordingID: nil, trackID: nil, id: "missing-id", title: "Nowhere", artist: nil)) else {
            return XCTFail("Expected unavailable page")
        }
        XCTAssertEqual(missing.reason, .notFound)
        XCTAssertTrue(missing.message.contains("missing-id"))

        guard case .unavailable(let invalid) = index.page(for: .song(recordingID: nil, trackID: nil, id: nil, title: nil, artist: nil)) else {
            return XCTFail("Expected invalid reference page")
        }
        XCTAssertEqual(invalid.reason, .invalidReference)
        XCTAssertNil(MusicRoute.songLink(id: nil, title: nil, artist: "Artist A"))
    }


    func testAlbumIdentityKeepsCreditedArtistsDistinctAndMergesSameArtistEditions() throws {
        let store = MusicDetailTestSupport.store([])
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song("t1", "Track 1", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 5, ms: 2_500)]),
            MusicDetailTestSupport.song("t2", "Track 2", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 2, ms: 2_000)]),
            MusicDetailTestSupport.song("o1", "Other Track", artist: "Artist B", months: [MusicDetailTestSupport.month("2024-03", plays: 1, ms: 4_000)]),
            MusicDetailTestSupport.song("u1", "Uncredited Track", artist: nil, months: [MusicDetailTestSupport.month("2024-03", plays: 1, ms: 800)]),
            MusicDetailTestSupport.song("amb-1", "Ambiguous", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 1, ms: 100)]),
            MusicDetailTestSupport.song("amb-2", "Ambiguous", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 1, ms: 100)])
        ])
        let days = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(1), [
                MusicDetailTestSupport.dayRow(title: "Track 1", album: "Greatest Hits", artist: "Artist A", ms: 1_000, plays: 2, skips: 0),
                MusicDetailTestSupport.dayRow(title: "Track 2", album: "Greatest Hits", artist: "Artist A", ms: 2_000)
            ]),
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Track 1", album: "Greatest Hits", artist: "Artist A", ms: 1_500, plays: 3, skips: 1),
                MusicDetailTestSupport.dayRow(title: nil, album: "Greatest Hits", artist: "Artist A", ms: 500),
                MusicDetailTestSupport.dayRow(title: "Ambiguous", album: "Greatest Hits", artist: "Artist A", ms: 100, plays: 1, skips: 0),
                MusicDetailTestSupport.dayRow(title: "Missing Song", album: "Greatest Hits", artist: "Artist A", ms: 200),
                MusicDetailTestSupport.dayRow(title: "Other Track", album: "Greatest Hits", artist: "Artist B", ms: 4_000, plays: 1, skips: 0),
                MusicDetailTestSupport.dayRow(title: "Uncredited Track", album: "Greatest Hits", artist: nil, ms: 800)
            ])
        ])
        let index = MusicDetailTestSupport.index(store: store, songs: songs, days: days)

        // Same title + credited artist across dates/editions merges into one observed album.
        guard case .album(let albumA) = index.page(for: .album(id: nil, title: "Greatest Hits", artist: "artist a", artistIsKnown: true)) else {
            return XCTFail("Expected album A")
        }
        XCTAssertEqual(albumA.artist, "Artist A")
        XCTAssertEqual(albumA.artistRoute, .artist(id: nil, name: "Artist A"))
        XCTAssertEqual(albumA.observedMilliseconds, 5_300)
        XCTAssertEqual(albumA.observedDayCount, 2)
        XCTAssertEqual(albumA.rowCount, 6)
        XCTAssertEqual(albumA.untitledRowCount, 1)
        XCTAssertEqual(albumA.firstObservedDate, MusicDetailTestSupport.dayISO(1))
        XCTAssertEqual(albumA.lastObservedDate, MusicDetailTestSupport.dayISO(0))
        XCTAssertEqual(albumA.plays.value, 6)
        XCTAssertEqual(albumA.plays.matchedRows, 3)
        XCTAssertEqual(albumA.plays.totalRows, 6)
        XCTAssertEqual(albumA.plays.state, .partial)
        XCTAssertEqual(albumA.skips.value, 1)
        XCTAssertEqual(albumA.skips.matchedRows, 3)
        XCTAssertEqual(albumA.skips.state, .partial)
        XCTAssertEqual(Set(albumA.tracks.map(\.title)), ["Track 1", "Track 2", "Ambiguous", "Missing Song"])
        XCTAssertFalse(albumA.tracks.contains { $0.title == "Other Track" })
        XCTAssertFalse(albumA.tracks.contains { $0.title == "Uncredited Track" })

        let track1 = try XCTUnwrap(albumA.tracks.first { $0.title == "Track 1" })
        XCTAssertEqual(track1.observedMilliseconds, 2_500)
        XCTAssertEqual(track1.observedDayCount, 2)
        XCTAssertEqual(track1.plays.value, 5)
        XCTAssertEqual(track1.plays.state, .complete)
        XCTAssertEqual(track1.skips.value, 1)
        XCTAssertEqual(track1.skips.state, .complete)
        XCTAssertEqual(track1.songResolution, .resolved(id: "t1", title: "Track 1", artist: "Artist A", route: .song(recordingID: nil, trackID: nil, id: "t1", title: "Track 1", artist: "Artist A")))

        let track2 = try XCTUnwrap(albumA.tracks.first { $0.title == "Track 2" })
        XCTAssertEqual(track2.plays.state, .unavailable)
        XCTAssertNil(track2.plays.value)
        XCTAssertEqual(track2.plays.matchedRows, 0)
        XCTAssertEqual(track2.skips.state, .unavailable)

        let ambiguous = try XCTUnwrap(albumA.tracks.first { $0.title == "Ambiguous" })
        XCTAssertEqual(ambiguous.songResolution, .ambiguous(route: .song(recordingID: nil, trackID: nil, id: nil, title: "Ambiguous", artist: "Artist A"), candidateCount: 2))
        let missing = try XCTUnwrap(albumA.tracks.first { $0.title == "Missing Song" })
        XCTAssertEqual(missing.songResolution, .notInSongs)

        // Same album title with another credited artist stays separate.
        guard case .album(let albumB) = index.page(for: .album(id: nil, title: "Greatest Hits", artist: "Artist B", artistIsKnown: true)) else {
            return XCTFail("Expected album B")
        }
        XCTAssertEqual(albumB.artist, "Artist B")
        XCTAssertEqual(albumB.observedMilliseconds, 4_000)
        XCTAssertEqual(albumB.tracks.map(\.title), ["Other Track"])
        XCTAssertEqual(albumB.plays.state, .complete)
        XCTAssertEqual(albumB.plays.value, 1)

        // Unknown credited artist is its own album entity.
        guard case .album(let albumUnknown) = index.page(for: .album(id: nil, title: "Greatest Hits", artist: nil, artistIsKnown: true)) else {
            return XCTFail("Expected uncredited album")
        }
        XCTAssertNil(albumUnknown.artist)
        XCTAssertNil(albumUnknown.artistRoute)
        XCTAssertEqual(albumUnknown.observedMilliseconds, 800)
        XCTAssertEqual(albumUnknown.tracks.map(\.title), ["Uncredited Track"])

        // Title-only route with colliding credits offers a picker, never merges.
        guard case .albumChoices(let choiceTitle, let candidates) = index.page(for: .album(id: nil, title: "Greatest Hits", artist: nil, artistIsKnown: false)) else {
            return XCTFail("Expected album choices")
        }
        XCTAssertEqual(choiceTitle, "Greatest Hits")
        XCTAssertEqual(candidates.map(\.artist), ["Artist A", "Artist B", nil])
        XCTAssertEqual(candidates.map(\.observedMilliseconds), [5_300, 4_000, 800])
        XCTAssertEqual(candidates[0].route, .album(id: nil, title: "Greatest Hits", artist: "Artist A", artistIsKnown: true))

        // Title-only route resolves uniquely when there is only one observed album.
        guard case .album(let unique) = index.page(for: .album(id: nil, title: "greatest hits", artist: nil, artistIsKnown: true)) else {
            return XCTFail("Expected unique uncredited album")
        }
        XCTAssertNil(unique.artist)

        guard case .unavailable(let missingAlbum) = index.page(for: .album(id: nil, title: "Not Recorded", artist: nil, artistIsKnown: false)) else {
            return XCTFail("Expected missing album")
        }
        XCTAssertEqual(missingAlbum.reason, .notFound)

        XCTAssertNil(MusicRoute.creditedAlbum(title: "  ", artist: "Artist A"))
        XCTAssertNil(MusicRoute.titleOnlyAlbum(nil))
    }


    func testSongObservedContextAndPartialSongWhenSongsFileIsMissing() throws {
        let store = MusicDetailTestSupport.store([
            .init(date: MusicDetailTestSupport.dayISO(0), artist: "Artist A", genre: "Pop", milliseconds: 500)
        ])
        let days = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(1), [
                MusicDetailTestSupport.dayRow(title: "Track 1", album: "Greatest Hits", artist: "Artist A", ms: 1_000, plays: 2, skips: 0),
                MusicDetailTestSupport.dayRow(title: "Only In Days", album: "Basement Tapes", artist: "Artist A", ms: 700)
            ]),
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Track 1", album: "Greatest Hits", artist: "Artist A", ms: 1_500, plays: 3, skips: 1),
                MusicDetailTestSupport.dayRow(title: "Only In Days", album: nil, artist: "Artist A", ms: 100)
            ])
        ])
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song(
                "t1", "Track 1", artist: "Artist A",
                months: [MusicDetailTestSupport.month("2024-03", plays: 9, skips: 2, ms: 3_000)]
            )
        ])
        let fullIndex = MusicDetailTestSupport.index(store: store, songs: songs, days: days)

        guard case .song(let fullSong) = fullIndex.page(for: .song(recordingID: nil, trackID: nil, id: "t1", title: nil, artist: nil)) else {
            return XCTFail("Expected resolved song page")
        }
        XCTAssertFalse(fullSong.isPartial)
        XCTAssertEqual(fullSong.route, .song(recordingID: nil, trackID: nil, id: "t1", title: "Track 1", artist: "Artist A"))
        XCTAssertEqual(fullSong.artistRoute, .artist(id: nil, name: "Artist A"))
        let observed = try XCTUnwrap(fullSong.observed)
        XCTAssertEqual(observed.observedMilliseconds, 2_500)
        XCTAssertEqual(observed.observedDayCount, 2)
        XCTAssertEqual(observed.observationDates, [MusicDetailTestSupport.dayISO(0), MusicDetailTestSupport.dayISO(1)])
        XCTAssertEqual(observed.dailyTime, [MusicDetailTestSupport.dayISO(0): 1500, MusicDetailTestSupport.dayISO(1): 1000])
        XCTAssertEqual(observed.plays.value, 5)
        XCTAssertEqual(observed.plays.state, .complete)
        XCTAssertEqual(observed.albums.map(\.title), ["Greatest Hits"])
        XCTAssertEqual(observed.albums.first?.route, .album(id: nil, title: "Greatest Hits", artist: "Artist A", artistIsKnown: true))

        // Observed-only song (not in listening.duckdb songs) remains usable with honest notes.
        guard case .song(let partialSong) = fullIndex.page(for: .song(recordingID: nil, trackID: nil, id: nil, title: "Only In Days", artist: "Artist A")) else {
            return XCTFail("Expected partial observed song page")
        }
        XCTAssertTrue(partialSong.isPartial)
        XCTAssertNil(partialSong.record)
        XCTAssertEqual(partialSong.title, "Only In Days")
        XCTAssertEqual(partialSong.artist, "Artist A")
        XCTAssertEqual(partialSong.observed?.observedMilliseconds, 800)
        XCTAssertEqual(partialSong.observed?.observedDayCount, 2)
        XCTAssertEqual(partialSong.observed?.rowsWithMissingAlbum, 1)
        XCTAssertEqual(partialSong.observed?.albums.map(\.title), ["Basement Tapes"])
        XCTAssertTrue(partialSong.notes.joined(separator: " ").contains("not in listening.duckdb songs"))

        // Missing songs data still offers partial day-detail pages and an explicit missing state.
        let missingSongsIndex = MusicDetailTestSupport.index(store: store, songs: nil, days: days)
        XCTAssertEqual(missingSongsIndex.songsStatus, .missing)
        guard case .song(let partialMissing) = missingSongsIndex.page(for: .song(recordingID: nil, trackID: nil, id: nil, title: "Only In Days", artist: "Artist A")) else {
            return XCTFail("Expected partial page when songs data is missing")
        }
        XCTAssertTrue(partialMissing.isPartial)
        XCTAssertTrue(partialMissing.notes.joined(separator: " ").contains("Songs data is missing from listening.duckdb"))
        guard case .unavailable(let unavailableSong) = missingSongsIndex.page(for: .song(recordingID: nil, trackID: nil, id: nil, title: "Not Anywhere", artist: "Artist A")) else {
            return XCTFail("Expected unavailable page")
        }
        XCTAssertEqual(unavailableSong.reason, .sourcesUnavailable)
        XCTAssertTrue(unavailableSong.message.contains("Songs data is missing from listening.duckdb"))

        // Invalid songs archive is rejected as a whole and reported as invalid, not empty.
        let invalidSongs = SongsArchive(schemaVersion: 2, through: MusicDetailTestSupport.endISO, songs: [
            MusicDetailTestSupport.song("dup", "One"),
            MusicDetailTestSupport.song("dup", "Two")
        ])
        let invalidIndex = MusicDetailTestSupport.index(store: store, songs: invalidSongs, days: nil)
        XCTAssertEqual(invalidIndex.songsStatus, .invalid)
        guard case .artist(let artistPage) = invalidIndex.page(for: .artist(id: nil, name: "Artist A")) else {
            return XCTFail("Expected artist page from dashboard")
        }
        XCTAssertEqual(artistPage.songsStatus, .invalid)
        XCTAssertTrue(artistPage.songs.isEmpty)
        XCTAssertTrue(artistPage.notes.joined(separator: " ").contains("could not be read"))
    }


    func testEmptyAndUnavailableStatesRemainDistinct() {
        let store = MusicDetailTestSupport.store([
            .init(date: MusicDetailTestSupport.dayISO(0), artist: "Dashboard Only", genre: "Ambient", milliseconds: 3_000)
        ])
        let emptySourcesIndex = MusicDetailTestSupport.index(
            store: store,
            songs: MusicDetailTestSupport.songs([]),
            days: DayDetailArchive(days: [:])
        )
        guard case .artist(let page) = emptySourcesIndex.page(for: .artist(id: nil, name: "Dashboard Only")) else {
            return XCTFail("Expected artist page")
        }
        XCTAssertNotNil(page.playActivity)
        XCTAssertEqual(page.songsStatus, .available)
        XCTAssertTrue(page.songs.isEmpty)
        XCTAssertEqual(page.daysStatus, .available)
        XCTAssertTrue(page.albums.isEmpty)
        XCTAssertFalse(page.notes.joined(separator: " ").contains("Unavailable"))

        guard case .unavailable(let missingAlbum) = emptySourcesIndex.page(for: .album(id: nil, title: "No Album", artist: "Dashboard Only", artistIsKnown: true)) else {
            return XCTFail("Expected missing album")
        }
        XCTAssertEqual(missingAlbum.reason, .notFound)

        // Day detail missing: album detail reports the source gap, not "empty album".
        let noDaysIndex = MusicDetailTestSupport.index(store: store, songs: MusicDetailTestSupport.songs([]), days: nil)
        guard case .unavailable(let unavailableAlbum) = noDaysIndex.page(for: .album(id: nil, title: "No Album", artist: "Dashboard Only", artistIsKnown: true)) else {
            return XCTFail("Expected unavailable album")
        }
        XCTAssertEqual(unavailableAlbum.reason, .sourcesUnavailable)
        XCTAssertTrue(unavailableAlbum.message.contains("Day detail is missing from listening.duckdb"))
        XCTAssertEqual(noDaysIndex.daysStatus, .missing)

        // Artist missing from every readable source is not found; all-unreadable is unavailable.
        guard case .unavailable(let ghost) = emptySourcesIndex.page(for: .artist(id: nil, name: "Ghost")) else {
            return XCTFail("Expected missing artist")
        }
        XCTAssertEqual(ghost.reason, .notFound)

        let failedStore = DashboardStore.failed(loadError: "synthetic failure", sourcePath: nil)
        let failedIndex = MusicDetailIndex(store: failedStore, songs: nil, days: nil, songsStatus: .missing, daysStatus: .missing)
        guard case .unavailable(let allUnavailable) = failedIndex.page(for: .artist(id: nil, name: "Ghost")) else {
            return XCTFail("Expected unavailable artist")
        }
        XCTAssertEqual(allUnavailable.reason, .sourcesUnavailable)
        XCTAssertEqual(failedIndex.dashboardStatus, .invalid)

        // Credited day rows still establish the artist even when album/title labels are missing.
        let dayOnly = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: nil, album: nil, artist: "Day Only", ms: 100)
            ])
        ])
        let dayOnlyIndex = MusicDetailTestSupport.index(store: MusicDetailTestSupport.store([]), songs: MusicDetailTestSupport.songs([]), days: dayOnly)
        guard case .artist(let dayOnlyPage) = dayOnlyIndex.page(for: .artist(id: nil, name: "Day Only")) else {
            return XCTFail("Expected artist credited only in day detail")
        }
        XCTAssertTrue(dayOnlyPage.songs.isEmpty)
        XCTAssertTrue(dayOnlyPage.albums.isEmpty)
        XCTAssertEqual(dayOnlyPage.daysStatus, .available)
        XCTAssertNil(dayOnlyPage.playActivity)

        XCTAssertNil(MusicRoute.artistLink(nil))
        XCTAssertNil(MusicRoute.artistLink("   "))
        XCTAssertNotNil(MusicRoute.artistLink("  Artist  "))
        XCTAssertNil(MusicRoute.creditedAlbum(title: "", artist: "Artist"))
        XCTAssertNotNil(MusicRoute.songLink(id: "id", title: nil, artist: nil))
        XCTAssertNil(MusicRoute.songLink(id: nil, title: " ", artist: nil))
    }


    func testLoaderBuildsOncePerSnapshotAndInvalidatesOnFileReplacement() async throws {
        let dir = MusicDetailTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let rows = [
            MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 4_000)
        ]
        let firstSongs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song("s1", "First Version", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 1, ms: 100)])
        ])
        let firstDays = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "First Version", album: "First Album", artist: "Artist A", ms: 100)
            ])
        ])
        let snapshot = try MusicDetailTestSupport.writeSnapshot(directory: dir, rows: rows, songs: firstSongs, days: firstDays)
        let store = DashboardStore.load(path: snapshot.dashboardPath)
        XCTAssertNil(store.loadError)

        let cache = MusicDetailIndexCache()
        let first = await cache.load(store: store, beside: snapshot.dashboardPath)
        guard case .loaded(let firstIndex) = first else {
            return XCTFail("Expected loaded index")
        }
        XCTAssertEqual(firstIndex.songsStatus, .available)
        XCTAssertEqual(firstIndex.daysStatus, .available)
        guard case .artist(let artistPage) = firstIndex.page(for: .artist(id: nil, name: "Artist A")) else {
            return XCTFail("Expected artist page")
        }
        XCTAssertEqual(artistPage.songs.map(\.title), ["First Version"])
        XCTAssertEqual(artistPage.albums.map(\.title), ["First Album"])
        let decodesAfterFirst = await cache.decodeStartCount()
        let cachedAfterFirst = await cache.cachedEntryCount()
        XCTAssertEqual(decodesAfterFirst, 1)
        XCTAssertEqual(cachedAfterFirst, 1)

        let second = await cache.load(store: store, beside: snapshot.dashboardPath)
        guard case .loaded(let secondIndex) = second else {
            return XCTFail("Expected cached index")
        }
        XCTAssertEqual(secondIndex.songsStatus, .available)
        let decodesAfterSecond = await cache.decodeStartCount()
        XCTAssertEqual(decodesAfterSecond, 1)

        // Replace listening.duckdb atomically: snapshot key changes and the old data is gone.
        let replacedSongs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song("s2", "Second Version", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 2, ms: 200)])
        ])
        let dbURL = URL(fileURLWithPath: snapshot.dashboardPath)
        let tmpDB1 = dir.appendingPathComponent("replace1.duckdb")
        let baseRows = [MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 9_000)]
        let baseDays = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "First Version", album: "First Album", artist: "Artist A", ms: 9_000, plays: 1, skips: 0)
            ])
        ])
        try FeatureDatabaseTestSupport.makeDatabase(
            at: tmpDB1,
            dashboard: DashboardDocument(schemaVersion: 1, endDate: MusicDetailTestSupport.endISO, rows: baseRows),
            songs: replacedSongs,
            days: baseDays
        )
        _ = try FileManager.default.replaceItemAt(dbURL, withItemAt: tmpDB1)

        let third = await cache.load(store: store, beside: snapshot.dashboardPath)
        guard case .loaded(let thirdIndex) = third else {
            return XCTFail("Expected refreshed index")
        }
        guard case .artist(let refreshedArtist) = thirdIndex.page(for: .artist(id: nil, name: "Artist A")) else {
            return XCTFail("Expected refreshed artist page")
        }
        XCTAssertEqual(refreshedArtist.songs.map(\.title), ["Second Version"])
        let decodesAfterReplacement = await cache.decodeStartCount()
        XCTAssertEqual(decodesAfterReplacement, 2)

        let replacedDays = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Second Version", album: "Replacement Album", artist: "Artist A", ms: 200, plays: 1, skips: 0)
            ])
        ])
        let tmpDB2 = dir.appendingPathComponent("replace2.duckdb")
        try FeatureDatabaseTestSupport.makeDatabase(
            at: tmpDB2,
            dashboard: DashboardDocument(schemaVersion: 1, endDate: MusicDetailTestSupport.endISO, rows: baseRows),
            songs: replacedSongs,
            days: replacedDays
        )
        _ = try FileManager.default.replaceItemAt(dbURL, withItemAt: tmpDB2)
        let fourth = await cache.load(store: store, beside: snapshot.dashboardPath)
        guard case .loaded(let fourthIndex) = fourth,
              case .artist(let albumArtist) = fourthIndex.page(for: .artist(id: nil, name: "Artist A")) else {
            return XCTFail("Expected refreshed days index")
        }
        XCTAssertEqual(albumArtist.albums.map(\.title), ["Replacement Album"])
        let decodesAfterDaysReplacement = await cache.decodeStartCount()
        XCTAssertEqual(decodesAfterDaysReplacement, 3)
    }

    func testLoaderCoalescesConcurrentLoadsAndHonorsCancellation() async throws {
        let dir = MusicDetailTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshot = try MusicDetailTestSupport.writeSnapshot(
            directory: dir,
            rows: [MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 1_000)],
            songs: MusicDetailTestSupport.songs([]),
            days: MusicDetailTestSupport.days([])
        )
        let store = DashboardStore.load(path: snapshot.dashboardPath)

        let cache = MusicDetailIndexCache()
        async let first = cache.load(store: store, beside: snapshot.dashboardPath)
        async let second = cache.load(store: store, beside: snapshot.dashboardPath)
        let (a, b) = await (first, second)
        if case .loaded = a {} else { XCTFail("Expected first load to succeed") }
        if case .loaded = b {} else { XCTFail("Expected second load to succeed") }
        let decodeCount = await cache.decodeStartCount()
        XCTAssertEqual(decodeCount, 1)

        let cancelledCache = MusicDetailIndexCache()
        let task = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            return await cancelledCache.load(store: store, beside: snapshot.dashboardPath)
        }
        task.cancel()
        let cancelledResult = await task.value
        if case .cancelled = cancelledResult {} else {
            XCTFail("Expected cancelled load result")
        }
        let cancelledDecodes = await cancelledCache.decodeStartCount()
        XCTAssertEqual(cancelledDecodes, 0)
        let cancelledCacheEntries = await cancelledCache.cachedEntryCount()
        XCTAssertEqual(cancelledCacheEntries, 0)
    }


    func testObservedSongDurationConservationIncludesMissingAlbumMilliseconds() {
        let days = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(1), [
                MusicDetailTestSupport.dayRow(title: "Shared Track", album: "Album A", artist: "Artist A", ms: 1_000, plays: 2, skips: 0)
            ]),
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Shared Track", album: "Album A", artist: "Artist A", ms: 500),
                MusicDetailTestSupport.dayRow(title: "Shared Track", album: "Album B", artist: "Artist A", ms: 700),
                MusicDetailTestSupport.dayRow(title: "Shared Track", album: nil, artist: "Artist A", ms: 300, plays: 1),
                MusicDetailTestSupport.dayRow(title: "Shared Track", album: "  ", artist: "Artist A", ms: 500)
            ])
        ])
        let index = MusicDetailTestSupport.index(store: MusicDetailTestSupport.store([]), days: days)

        guard case .song(let song) = index.page(for: .song(recordingID: nil, trackID: nil, id: nil, title: "Shared Track", artist: "Artist A")),
              let observed = song.observed else {
            return XCTFail("Expected observed song page")
        }
        let albumTotal = observed.albums.reduce(Int64(0)) { $0 + $1.observedMilliseconds }
        XCTAssertEqual(observed.observedMilliseconds, 3_000)
        XCTAssertEqual(observed.albums.map(\.title), ["Album A", "Album B"])
        XCTAssertEqual(observed.albums.map(\.observedMilliseconds), [1_500, 700])
        XCTAssertEqual(albumTotal, 2_200)
        XCTAssertEqual(observed.missingAlbumMilliseconds, 800)
        XCTAssertEqual(observed.rowsWithMissingAlbum, 2)
        XCTAssertEqual(albumTotal + observed.missingAlbumMilliseconds, observed.observedMilliseconds)
        XCTAssertEqual(index.missingAlbumMilliseconds, 800)
    }

    func testObservedAlbumAndIndexDurationConservationIncludeUntitledAndMissingBothRows() {
        let dayOne = [
            MusicDetailTestSupport.dayRow(title: "Track 1", album: "Album A", artist: "Artist A", ms: 1_000, plays: 2, skips: 0),
            MusicDetailTestSupport.dayRow(title: nil, album: "Album A", artist: "Artist A", ms: 400, plays: 1, skips: 1),
            MusicDetailTestSupport.dayRow(title: nil, album: "Album B", artist: "Artist A", ms: 250)
        ]
        let dayZero = [
            MusicDetailTestSupport.dayRow(title: "Track 1", album: nil, artist: "Artist A", ms: 300, plays: 1, skips: 0),
            MusicDetailTestSupport.dayRow(title: nil, album: nil, artist: "Artist A", ms: 150),
            MusicDetailTestSupport.dayRow(title: nil, album: nil, artist: "Artist B", ms: 50)
        ]
        let inputTotal = (dayOne + dayZero).reduce(Int64(0)) { $0 + $1.milliseconds }
        let store = MusicDetailTestSupport.store([
            MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 9_999)
        ])
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song("s1", "Track 1", artist: "Artist A", months: [
                MusicDetailTestSupport.month("2024-03", plays: 9, ms: 5_000)
            ])
        ])
        let days = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(1), dayOne),
            (MusicDetailTestSupport.dayISO(0), dayZero)
        ])
        let index = MusicDetailTestSupport.index(store: store, songs: songs, days: days)

        guard case .album(let albumA) = index.page(for: .album(id: nil, title: "Album A", artist: "Artist A", artistIsKnown: true)),
              case .album(let albumB) = index.page(for: .album(id: nil, title: "Album B", artist: "Artist A", artistIsKnown: true)),
              case .song(let song) = index.page(for: .song(recordingID: nil, trackID: nil, id: "s1", title: nil, artist: nil)),
              let observed = song.observed else {
            return XCTFail("Expected album and observed song pages")
        }
        let albumATrackTotal = albumA.tracks.reduce(Int64(0)) { $0 + $1.observedMilliseconds }
        XCTAssertEqual(albumA.observedMilliseconds, 1_400)
        XCTAssertEqual(albumATrackTotal, 1_000)
        XCTAssertEqual(albumA.untitledMilliseconds, 400)
        XCTAssertEqual(albumATrackTotal + albumA.untitledMilliseconds, albumA.observedMilliseconds)
        XCTAssertEqual(albumA.rowCount, 2)
        XCTAssertEqual(albumA.untitledRowCount, 1)
        XCTAssertEqual(albumA.tracks.count, 1)
        XCTAssertEqual(albumA.plays.value, 3)
        XCTAssertEqual(albumA.skips.value, 1)
        XCTAssertEqual(albumB.observedMilliseconds, 250)
        XCTAssertEqual(albumB.untitledMilliseconds, 250)
        XCTAssertEqual(albumB.rowCount, 1)
        XCTAssertEqual(albumB.untitledRowCount, 1)
        XCTAssertTrue(albumB.tracks.isEmpty)

        // Missing-album time is split by song, while index level also keeps rows with neither label.
        XCTAssertEqual(observed.observedMilliseconds, 1_300)
        XCTAssertEqual(observed.albums.map(\.title), ["Album A"])
        XCTAssertEqual(observed.albums.first?.observedMilliseconds, 1_000)
        XCTAssertEqual(observed.missingAlbumMilliseconds, 300)
        XCTAssertEqual(observed.rowsWithMissingAlbum, 1)
        XCTAssertEqual((observed.albums.first?.observedMilliseconds ?? 0) + observed.missingAlbumMilliseconds, observed.observedMilliseconds)
        XCTAssertEqual(index.missingAlbumMilliseconds, 500)
        XCTAssertEqual(albumA.observedMilliseconds + albumB.observedMilliseconds + index.missingAlbumMilliseconds, inputTotal)

        // Other sources stay separate from observed day-detail conservation.
        XCTAssertEqual(song.record?.totalMilliseconds, 5_000)
        XCTAssertEqual(song.record?.totalPlays, 9)
        XCTAssertEqual(albumA.plays.state, .complete)
        XCTAssertEqual(albumA.skips.state, .complete)
    }


    func testUncreditedAlbumTracksResolveOnlyUncreditedSongs() throws {
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song("credited-shared", "Shared Track", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 9, ms: 900)]),
            MusicDetailTestSupport.song("uncredited-shared", "Shared Track", artist: nil, months: [MusicDetailTestSupport.month("2024-03", plays: 1, ms: 100)]),
            MusicDetailTestSupport.song("credited-only", "Credited Only", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 2, ms: 200)]),
            MusicDetailTestSupport.song("twin-u1", "Uncredited Twin", artist: nil, months: [MusicDetailTestSupport.month("2024-03", plays: 1, ms: 50)]),
            MusicDetailTestSupport.song("twin-u2", "Uncredited Twin", artist: "  ", months: [MusicDetailTestSupport.month("2024-03", plays: 1, ms: 60)])
        ])
        let days = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Shared Track", album: "Orphan Album", artist: nil, ms: 100, plays: 1, skips: 0),
                MusicDetailTestSupport.dayRow(title: "Credited Only", album: "Orphan Album", artist: nil, ms: 200),
                MusicDetailTestSupport.dayRow(title: "Uncredited Twin", album: "Orphan Album", artist: nil, ms: 300),
                MusicDetailTestSupport.dayRow(title: "Shared Track", album: "Credited Album", artist: "Artist A", ms: 400, plays: 1, skips: 0)
            ])
        ])
        let index = MusicDetailTestSupport.index(store: MusicDetailTestSupport.store([]), songs: songs, days: days)

        guard case .album(let orphan) = index.page(for: .album(id: nil, title: "Orphan Album", artist: nil, artistIsKnown: true)) else {
            return XCTFail("Expected uncredited album")
        }
        let shared = try XCTUnwrap(orphan.tracks.first { $0.title == "Shared Track" })
        XCTAssertEqual(shared.songResolution, .resolved(
            id: "uncredited-shared",
            title: "Shared Track",
            artist: nil,
            route: .song(recordingID: nil, trackID: nil, id: "uncredited-shared", title: "Shared Track", artist: nil)
        ))
        let creditedOnly = try XCTUnwrap(orphan.tracks.first { $0.title == "Credited Only" })
        XCTAssertEqual(creditedOnly.songResolution, .notInSongs)
        let twin = try XCTUnwrap(orphan.tracks.first { $0.title == "Uncredited Twin" })
        XCTAssertEqual(twin.songResolution, .ambiguous(
            route: .song(recordingID: nil, trackID: nil, id: nil, title: "Uncredited Twin", artist: nil),
            candidateCount: 2
        ))

        guard case .album(let credited) = index.page(for: .album(id: nil, title: "Credited Album", artist: "Artist A", artistIsKnown: true)) else {
            return XCTFail("Expected credited album")
        }
        let creditedShared = try XCTUnwrap(credited.tracks.first { $0.title == "Shared Track" })
        XCTAssertEqual(creditedShared.songResolution, .resolved(
            id: "credited-shared",
            title: "Shared Track",
            artist: "Artist A",
            route: .song(recordingID: nil, trackID: nil, id: "credited-shared", title: "Shared Track", artist: "Artist A")
        ))
    }

    func testIncompatibleDaysThroughDatesAreRejectedByIndexAndLoader() async throws {
        let store = MusicDetailTestSupport.store([
            MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 1_000)
        ])
        let futureDay = "2024-04-01"
        let validDay = MusicDetailTestSupport.endISO
        let earlierCutoff = "2024-03-01"
        let laterCutoff = "2024-04-01"
        let albumRoute = MusicRoute.album(id: nil, title: "Album", artist: "Artist A", artistIsKnown: true)

        func coverage(_ through: String?) -> DayPlayCoverage {
            DayPlayCoverage(
                available: true,
                through: through,
                matchedDayRows: nil,
                unmatchedDayRows: nil,
                ambiguousKeys: nil,
                unavailableReason: nil
            )
        }
        func archive(days: [String], coverage: DayPlayCoverage?) -> DayDetailArchive {
            var map: [String: [DayDetailRow]] = [:]
            for day in days {
                map[day] = [
                    MusicDetailTestSupport.dayRow(title: "Track", album: "Album", artist: "Artist A", ms: 500)
                ]
            }
            return DayDetailArchive(days: map, playCoverage: coverage)
        }
        func loadedIndex(for archive: DayDetailArchive) async throws -> MusicDetailIndex? {
            let dir = MusicDetailTestSupport.temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let snapshot = try MusicDetailTestSupport.writeSnapshot(
                directory: dir,
                rows: [MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 1_000)],
                songs: MusicDetailTestSupport.songs([]),
                days: archive
            )
            let loadedStore = DashboardStore.load(path: snapshot.dashboardPath)
            XCTAssertNil(loadedStore.loadError)
            let result = await MusicDetailIndexCache().load(store: loadedStore, beside: snapshot.dashboardPath)
            guard case .loaded(let index) = result else {
                XCTFail("Expected index with days classified from day keys")
                return nil
            }
            return index
        }

        let cutoffs: [(String, DayPlayCoverage?)] = [
            ("earlier cutoff", coverage(earlierCutoff)),
            ("empty cutoff", coverage("")),
            ("absent cutoff", nil),
            ("later cutoff", coverage(laterCutoff))
        ]

        // Future day keys are invalid even when an earlier, empty or absent cutoff would mask them.
        let rejected = [
            ("future cutoff", archive(days: [futureDay], coverage: coverage(futureDay))),
            ("earlier cutoff", archive(days: [futureDay], coverage: coverage(earlierCutoff))),
            ("empty cutoff", archive(days: [futureDay], coverage: coverage(""))),
            ("absent cutoff", archive(days: [futureDay], coverage: nil))
        ]
        for (name, incompatibleDays) in rejected {
            let directIndex = MusicDetailTestSupport.index(
                store: store,
                songs: MusicDetailTestSupport.songs([]),
                days: incompatibleDays
            )
            XCTAssertEqual(directIndex.daysStatus, .invalid, name)
            XCTAssertNil(directIndex.daysThroughISO, name)
            XCTAssertTrue(directIndex.scopeLabel.contains("Day detail invalid"), name)
            guard case .unavailable(let unavailableAlbum) = directIndex.page(for: albumRoute) else {
                return XCTFail("Expected unavailable album for invalid days source (\(name))")
            }
            XCTAssertEqual(unavailableAlbum.reason, .sourcesUnavailable, name)

            // A days file whose day coverage extends past the dashboard end date is invalid, not loaded partially.
            let loadedIndex = try await loadedIndex(for: incompatibleDays)
            XCTAssertEqual(loadedIndex?.songsStatus, .available, name)
            XCTAssertEqual(loadedIndex?.daysStatus, .invalid, name)
            XCTAssertNil(loadedIndex?.daysThroughISO, name)
            guard case .unavailable(let loaderAlbum) = loadedIndex?.page(for: albumRoute) else {
                return XCTFail("Expected album unavailable after invalid days rejection (\(name))")
            }
            XCTAssertTrue(loaderAlbum.message.contains("could not be read as schema version 1"), name)
        }

        // The independent Daily Tracks cutoff is metadata only; day keys decide coverage and label.
        for (name, cutoff) in cutoffs {
            let compatibleDays = archive(days: [validDay], coverage: cutoff)
            let directIndex = MusicDetailTestSupport.index(
                store: store,
                songs: MusicDetailTestSupport.songs([]),
                days: compatibleDays
            )
            XCTAssertEqual(directIndex.daysStatus, .available, name)
            XCTAssertEqual(directIndex.daysThroughISO, validDay, name)
            XCTAssertTrue(directIndex.scopeLabel.contains("Day detail through \(validDay)"), name)
            XCTAssertFalse(directIndex.scopeLabel.contains(laterCutoff), name)
            guard case .album = directIndex.page(for: albumRoute) else {
                return XCTFail("Expected available album for valid day keys (\(name))")
            }
            let loadedIndex = try await loadedIndex(for: compatibleDays)
            XCTAssertEqual(loadedIndex?.daysStatus, .available, name)
            XCTAssertEqual(loadedIndex?.daysThroughISO, validDay, name)
            XCTAssertTrue(loadedIndex?.scopeLabel.contains("Day detail through \(validDay)") == true, name)

            let emptyDays = archive(days: [], coverage: cutoff)
            let emptyIndex = MusicDetailTestSupport.index(
                store: store,
                songs: MusicDetailTestSupport.songs([]),
                days: emptyDays
            )
            XCTAssertEqual(emptyIndex.daysStatus, .available, name)
            XCTAssertNil(emptyIndex.daysThroughISO, name)
            XCTAssertTrue(emptyIndex.scopeLabel.contains("Day detail available"), name)
            XCTAssertFalse(emptyIndex.scopeLabel.contains("Day detail through"), name)
        }
        let emptyLoaded = try await loadedIndex(for: archive(days: [], coverage: coverage(laterCutoff)))
        XCTAssertEqual(emptyLoaded?.daysStatus, .available)
        XCTAssertNil(emptyLoaded?.daysThroughISO)
        XCTAssertTrue(emptyLoaded?.scopeLabel.contains("Day detail available") == true)

        // Decoder validation of a malformed cutoff is preserved even though the cutoff is metadata.
        let malformed = Data(#"{"schemaVersion":1,"days":{},"playCoverage":{"through":"not-a-date"}}"#.utf8)
        XCTAssertNil(DayDetailArchive.decode(malformed))
    }

    func testCancellingOneSharedLoadWaiterDoesNotAbortOtherWaiters() async throws {
        let dir = MusicDetailTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let manySongs = (0..<200).map { index in
            MusicDetailTestSupport.song(
                "song-\(index)",
                "Synthetic Song \(index)",
                artist: "Synthetic Artist \(index % 40)",
                months: [
                    MusicDetailTestSupport.month("2024-03", plays: 1, ms: 1_000),
                    MusicDetailTestSupport.month("2024-02", plays: 1, ms: 500)
                ]
            )
        }
        let snapshot = try MusicDetailTestSupport.writeSnapshot(
            directory: dir,
            rows: [MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 1_000)],
            songs: MusicDetailTestSupport.songs(manySongs),
            days: MusicDetailTestSupport.days([
                (MusicDetailTestSupport.dayISO(0), [
                    MusicDetailTestSupport.dayRow(title: "Synthetic Song 0", album: "Album", artist: "Synthetic Artist 0", ms: 1_000)
                ])
            ])
        )
        let store = DashboardStore.load(path: snapshot.dashboardPath)
        let cache = MusicDetailIndexCache()
        let gate = MusicDetailDecodeGate()
        await cache.setDecodeStartHookForTesting { await gate.pauseDecode() }

        let first = Task { await cache.load(store: store, beside: snapshot.dashboardPath) }
        await gate.waitForDecodeStart()
        let decodes = await cache.decodeStartCount()
        XCTAssertEqual(decodes, 1)
        let second = Task { await cache.load(store: store, beside: snapshot.dashboardPath) }
        var spins = 0
        while await cache.activeWaiterCount() < 2 && spins < 10_000 {
            await Task.yield()
            spins += 1
        }
        let activeWaiters = await cache.activeWaiterCount()
        XCTAssertEqual(activeWaiters, 2)
        first.cancel()
        await gate.release()

        let firstResult = await first.value
        let secondResult = await second.value
        if case .cancelled = firstResult {} else {
            XCTFail("Expected cancelled first waiter, got \(firstResult)")
        }
        guard case .loaded(let index) = secondResult else {
            return XCTFail("Expected second waiter to receive the shared build")
        }
        XCTAssertEqual(index.songsStatus, .available)
        XCTAssertEqual(index.daysStatus, .available)
        let finalDecodes = await cache.decodeStartCount()
        let cachedEntries = await cache.cachedEntryCount()
        XCTAssertEqual(finalDecodes, 1)
        XCTAssertEqual(cachedEntries, 1)

        // A later waiter reuses the completed result instead of rebuilding.
        let thirdResult = await cache.load(store: store, beside: snapshot.dashboardPath)
        if case .loaded = thirdResult {} else {
            XCTFail("Expected cached result after shared build")
        }
        let decodesAfterCacheHit = await cache.decodeStartCount()
        XCTAssertEqual(decodesAfterCacheHit, 1)
    }

    func testCacheClearPreventsInFlightBuildFromRepopulatingCache() async throws {
        let dir = MusicDetailTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let manySongs = (0..<200).map { index in
            MusicDetailTestSupport.song(
                "clear-song-\(index)",
                "Synthetic Song \(index)",
                artist: "Synthetic Artist \(index % 40)",
                months: [MusicDetailTestSupport.month("2024-03", plays: 1, ms: 1_000)]
            )
        }
        let snapshot = try MusicDetailTestSupport.writeSnapshot(
            directory: dir,
            rows: [MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 1_000)],
            songs: MusicDetailTestSupport.songs(manySongs),
            days: nil
        )
        let store = DashboardStore.load(path: snapshot.dashboardPath)
        let cache = MusicDetailIndexCache()
        let gate = MusicDetailDecodeGate()
        await cache.setDecodeStartHookForTesting { await gate.pauseDecode() }

        let inFlightLoad = Task { await cache.load(store: store, beside: snapshot.dashboardPath) }
        await gate.waitForDecodeStart()
        let decodes = await cache.decodeStartCount()
        XCTAssertEqual(decodes, 1)
        await cache.clear()
        await gate.release()
        let result = await inFlightLoad.value
        if case .loaded = result {
            XCTFail("Expected clear() to prevent stale in-flight build from returning .loaded")
        }
        let cachedCount = await cache.cachedEntryCount()
        XCTAssertEqual(cachedCount, 0)
    }

}
