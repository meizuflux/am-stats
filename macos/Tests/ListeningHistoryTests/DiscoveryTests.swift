import AppKit
import XCTest
@testable import ListeningHistory

enum DiscoveryTestSupport {
    static func archive() -> DiscoveryArchive {
        DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "a", title: "Neon Harbor", artist: "Aurora Lane", neighbors: [
                DiscoveryNeighbor(id: "b", score: 0.72, sharedSessions: 0),
                DiscoveryNeighbor(id: "c", score: 0.91, sharedSessions: 3),
                DiscoveryNeighbor(id: "d", score: 0.45)
            ]),
            DiscoveryTrack(id: "b", title: "Paper Moons", artist: nil, neighbors: [
                DiscoveryNeighbor(id: "a", score: 0.72),
                DiscoveryNeighbor(id: "c", score: 0.30)
            ]),
            DiscoveryTrack(id: "c", title: "Velvet Static", artist: "Aurora Lane", neighbors: [
                DiscoveryNeighbor(id: "a", score: 0.91),
                DiscoveryNeighbor(id: "b", score: 0.30)
            ]),
            DiscoveryTrack(id: "d", title: "Quiet Tides", artist: "Moss & Co", neighbors: [])
        ])
    }

    static func makeDirectory(archive: DiscoveryArchive? = DiscoveryTestSupport.archive(),
                              rawDiscovery: Data? = nil) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("discovery-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: InsightTestSupport.dashboardFixtureURL,
            to: dir.appendingPathComponent("dashboard.json")
        )
        if let rawDiscovery {
            try rawDiscovery.write(to: dir.appendingPathComponent("discovery.json"))
        } else if let archive {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(archive).write(to: dir.appendingPathComponent("discovery.json"))
        }
        return dir
    }

    static func writeRaw(_ string: String, to dir: URL) throws {
        try Data(string.utf8).write(to: dir.appendingPathComponent("discovery.json"))
    }

    static func writeSongs(_ archive: SongsArchive, to dir: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(archive).write(to: dir.appendingPathComponent("songs.json"))
    }
}

final class DiscoveryModelTests: XCTestCase {
    func testLoadsSiblingV1SortsNeighborsAndKeepsNullableArtist() throws {
        let dir = try DiscoveryTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path

        let archive = try XCTUnwrap(DiscoveryArchive.load(beside: dashboard))
        XCTAssertEqual(archive.schemaVersion, 1)
        XCTAssertEqual(archive.tracks.map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(archive.tracks[0].neighbors.map(\.id), ["c", "b", "d"])
        XCTAssertEqual(archive.tracks[0].neighbors.map(\.score), [0.91, 0.72, 0.45])
        XCTAssertNil(archive.tracks[1].artist)
        XCTAssertEqual(archive.tracks[2].artist, "Aurora Lane")
        XCTAssertTrue(archive.tracks[3].neighbors.isEmpty)

        XCTAssertNil(DiscoveryArchive.load(beside: nil))
        XCTAssertNil(DiscoveryArchive.load(beside: ""))
        XCTAssertNil(DiscoveryArchive.load(beside: dir.appendingPathComponent("other.json").path))
    }

    func testRejectsInvalidContractsAndDanglingNeighborReferences() throws {
        let base = DiscoveryTestSupport.archive()

        XCTAssertNil(DiscoveryArchive.normalized(DiscoveryArchive(schemaVersion: 2, tracks: base.tracks)))
        XCTAssertNil(DiscoveryArchive.normalized(DiscoveryArchive(schemaVersion: 1, tracks: [])))

        func single(_ track: DiscoveryTrack) -> DiscoveryArchive {
            DiscoveryArchive(schemaVersion: 1, tracks: [track])
        }
        let valid = DiscoveryTrack(id: "x", title: "Song", artist: nil, neighbors: [])
        XCTAssertNil(DiscoveryArchive.normalized(single(DiscoveryTrack(id: " ", title: "Song", artist: nil, neighbors: []))))
        XCTAssertNil(DiscoveryArchive.normalized(single(DiscoveryTrack(id: "x", title: "  ", artist: nil, neighbors: []))))
        XCTAssertNil(DiscoveryArchive.normalized(single(DiscoveryTrack(
            id: "x", title: "Song", artist: nil,
            neighbors: [DiscoveryNeighbor(id: "missing", score: 0.5)]
        ))))
        XCTAssertNil(DiscoveryArchive.normalized(single(DiscoveryTrack(
            id: "x", title: "Song", artist: nil,
            neighbors: [DiscoveryNeighbor(id: "x", score: 0.5)]
        ))))
        XCTAssertNil(DiscoveryArchive.normalized(single(DiscoveryTrack(
            id: "x", title: "Song", artist: nil,
            neighbors: [DiscoveryNeighbor(id: "x", score: 0.5), DiscoveryNeighbor(id: "x", score: 0.2)]
        ))))
        XCTAssertNil(DiscoveryArchive.normalized(DiscoveryArchive(schemaVersion: 1, tracks: [
            valid, DiscoveryTrack(id: "x", title: "Duplicate", artist: nil, neighbors: [])
        ])))

        let archiveWithScores = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "x", title: "Song", artist: "Artist", neighbors: [
                DiscoveryNeighbor(id: "y", score: 1.2)
            ]),
            DiscoveryTrack(id: "y", title: "Other", artist: nil, neighbors: [])
        ])
        XCTAssertNil(DiscoveryArchive.normalized(archiveWithScores))
        let negativeOutOfRange = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "x", title: "Song", artist: "Artist", neighbors: [
                DiscoveryNeighbor(id: "y", score: -1.01)
            ]),
            DiscoveryTrack(id: "y", title: "Other", artist: nil, neighbors: [])
        ])
        XCTAssertNil(DiscoveryArchive.normalized(negativeOutOfRange))
        let duplicateNeighbors = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "x", title: "Song", artist: "Artist", neighbors: [
                DiscoveryNeighbor(id: "y", score: 0.8),
                DiscoveryNeighbor(id: "y", score: 0.4)
            ]),
            DiscoveryTrack(id: "y", title: "Other", artist: nil, neighbors: [])
        ])
        XCTAssertNil(DiscoveryArchive.normalized(duplicateNeighbors))

        let dir = try DiscoveryTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        try DiscoveryTestSupport.writeRaw("{not json", to: dir)
        XCTAssertNil(DiscoveryArchive.load(beside: dashboard))
        try DiscoveryTestSupport.writeRaw(#"{"schemaVersion":2,"tracks":[]}"#, to: dir)
        XCTAssertNil(DiscoveryArchive.load(beside: dashboard))
        try DiscoveryTestSupport.writeRaw(#"{"schemaVersion":1,"tracks":[{"id":"x","title":"Song","artist":null,"neighbors":[{"id":"ghost","score":0.5}]}]}"#, to: dir)
        XCTAssertNil(DiscoveryArchive.load(beside: dashboard))
    }

    func testNormalizationTrimsTextSortsTiesAndLeavesOpaqueIDsAlone() {
        let archive = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "Track A", title: "  Alpha  ", artist: "  Artist  ", neighbors: [
                DiscoveryNeighbor(id: "Track C", score: 0.5),
                DiscoveryNeighbor(id: "Track B", score: 0.5)
            ]),
            DiscoveryTrack(id: "Track B", title: "Beta", artist: "   ", neighbors: []),
            DiscoveryTrack(id: "Track C", title: "Gamma", artist: nil, neighbors: [
                DiscoveryNeighbor(id: "Track A", score: -1)
            ])
        ])
        let normalized = DiscoveryArchive.normalized(archive)
        XCTAssertNotNil(normalized)
        XCTAssertEqual(normalized?.tracks[0].id, "Track A")
        XCTAssertEqual(normalized?.tracks[0].title, "Alpha")
        XCTAssertEqual(normalized?.tracks[0].artist, "Artist")
        XCTAssertNil(normalized?.tracks[1].artist)
        // Equal scores sort by title, so Beta precedes Gamma.
        XCTAssertEqual(normalized?.tracks[0].neighbors.map(\.id), ["Track B", "Track C"])
        XCTAssertEqual(normalized?.tracks[2].neighbors.first?.score, -1)
    }

    func testPresentationSearchAndRankingHelpers() {
        let archive = try! XCTUnwrap(DiscoveryArchive.normalized(DiscoveryTestSupport.archive()))
        let seed = archive.tracks[0]
        let results = DiscoveryPresentation.rankedNeighbors(for: seed, in: archive)
        XCTAssertEqual(results.map(\.track.id), ["c", "b", "d"])
        XCTAssertEqual(results.map(\.score), [0.91, 0.72, 0.45])
        XCTAssertEqual(results.map(\.sharedSessions), [3, 0, nil])
        XCTAssertEqual(DiscoveryResolvedNeighbor(track: seed, score: 0.6, sharedSessions: 1).explanation,
                       "Played together in 1 session")
        XCTAssertEqual(DiscoveryPresentation.artistText(nil), "Unknown artist")
        XCTAssertEqual(DiscoveryPresentation.artistText("Aurora Lane"), "Aurora Lane")
        XCTAssertEqual(DiscoveryPresentation.scoreText(0.82), "0.82")
        XCTAssertEqual(DiscoveryPresentation.scoreText(1), "1.00")
        XCTAssertTrue(DiscoveryPresentation.matches(seed, query: "AURORA"))
        XCTAssertTrue(DiscoveryPresentation.matches(seed, query: "harbor"))
        XCTAssertFalse(DiscoveryPresentation.matches(seed, query: "   "))
        XCTAssertEqual(DiscoveryPresentation.searchResults(archive.tracks, query: "aurora").map(\.id), ["a", "c"])
        XCTAssertEqual(DiscoveryPresentation.searchResults(archive.tracks, query: "paper").map(\.id), ["b"])
        XCTAssertTrue(DiscoveryPresentation.searchResults(archive.tracks, query: "absent").isEmpty)
        XCTAssertTrue(DiscoveryPresentation.similarityExplanation.localizedCaseInsensitiveContains("cosine"))
        XCTAssertTrue(DiscoveryPresentation.similarityExplanation.localizedCaseInsensitiveContains("not audio"))
        XCTAssertEqual(DiscoveryPresentation.missingCommand, "just discovery")
        XCTAssertTrue(DiscoveryPresentation.sourceSummary(trackCount: 4, neighborCount: 7).contains("discovery.json"))
        XCTAssertTrue(DiscoveryPresentation.sourceSummary(trackCount: 1, neighborCount: 1).contains("1 song"))
        XCTAssertTrue(DiscoveryPresentation.sourceSummary(trackCount: 1, neighborCount: 1).contains("1 ranked link"))
    }

    func testAlbumDisambiguationAndExactVersionGroupingNeverCollapsesUnknownCredits() throws {
        let json = """
        {"schemaVersion":1,"tracks":[
          {"id":"h1","title":"Hold Me","artist":"Aurora Lane","album":"Single Edit","neighbors":[{"id":"h2","score":0.8}]},
          {"id":"h2","title":"  hold  me ","artist":"aurorá   lane","album":"Deluxe LP","neighbors":[{"id":"h1","score":0.8},{"id":"u1","score":0.5}]},
          {"id":"h3","title":"Hold Me","artist":"Aurora Lane","album":"   ","neighbors":[]},
          {"id":"u1","title":"Hold Me","artist":null,"album":"Tape A","neighbors":[]},
          {"id":"u2","title":"hold me","artist":null,"album":"Tape B","neighbors":[]},
          {"id":"u3","title":"Hold Me","artist":null,"neighbors":[]}
        ]}
        """
        let decoded = try XCTUnwrap(DiscoveryArchive.normalized(JSONDecoder().decode(DiscoveryArchive.self, from: Data(json.utf8))))
        XCTAssertEqual(decoded.tracks.first(where: { $0.id == "h1" })?.album, "Single Edit")
        XCTAssertNil(decoded.tracks.first(where: { $0.id == "h3" })?.album)
        XCTAssertNil(decoded.tracks.first(where: { $0.id == "u3" })?.album)

        // Exact normalized known artist+title collapse into one expandable group preserving all 3 recordings.
        // Unknown artist credits NEVER collapse even with identical titles.
        let groups = DiscoveryPresentation.searchGroups(decoded.tracks, query: "hold me")
        XCTAssertEqual(groups.count, 4) // 1 grouped Aurora Lane + 3 separate unknown-artist entries
        let knownGroup = try XCTUnwrap(groups.first { $0.tracks.count == 3 })
        XCTAssertTrue(knownGroup.isGrouped)
        XCTAssertEqual(knownGroup.tracks.map(\.id), ["h2", "h1", "h3"]) // Deluxe LP, Single Edit, nil album
        XCTAssertEqual(DiscoveryPresentation.versionLabel(for: knownGroup.tracks[0], index: 0), "Deluxe LP · 2 links")
        XCTAssertEqual(DiscoveryPresentation.versionLabel(for: knownGroup.tracks[2], index: 2), "Version 3 · 0 links")
        XCTAssertEqual(DiscoveryPresentation.artistAlbumText(artist: "Aurora Lane", album: "Deluxe LP"), "Aurora Lane · Deluxe LP")
        XCTAssertEqual(DiscoveryPresentation.artistAlbumText(artist: nil, album: "Tape A"), "Unknown artist · Tape A")
        XCTAssertEqual(DiscoveryPresentation.artistAlbumText(artist: nil, album: nil), "Unknown artist")
        // Unknown tracks remain distinct singleton groups.
        let unknownGroups = groups.filter { $0.representative.artist == nil }
        XCTAssertEqual(unknownGroups.count, 3)
        XCTAssertTrue(unknownGroups.allSatisfy { !$0.isGrouped })
    }

    func testForgottenFavoritesSelectsInactiveWellPlayedLinkedSongs() {
        let archive = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "t1", title: "Old Favorite", artist: "Artist One", neighbors: [
                DiscoveryNeighbor(id: "n1", score: 0.8)
            ]),
            DiscoveryTrack(id: "t2", title: "Five Months", artist: "Artist Two", neighbors: [
                DiscoveryNeighbor(id: "n1", score: 0.8)
            ]),
            DiscoveryTrack(id: "t3", title: "Six Months", artist: "Artist Three", neighbors: [
                DiscoveryNeighbor(id: "n1", score: 0.8)
            ]),
            DiscoveryTrack(id: "t4", title: "Unknown Credit", artist: nil, neighbors: [
                DiscoveryNeighbor(id: "n1", score: 0.8)
            ]),
            DiscoveryTrack(id: "t5", title: "No Links", artist: "Artist Five", neighbors: []),
            DiscoveryTrack(id: "t6", title: "Split Plays", artist: "Artist Six", neighbors: [
                DiscoveryNeighbor(id: "n1", score: 0.8)
            ]),
            DiscoveryTrack(id: "n1", title: "Bridge", artist: "Artist One", neighbors: [])
        ])
        let songs = SongsArchive(schemaVersion: 1, through: "2024-03-15", songs: [
            SongRecord(id: "s1", title: "Old Favorite", artist: "Artist One", months: [
                SongMonth(month: "2023-08", plays: 10, skips: 0, milliseconds: 1_000)
            ]),
            SongRecord(id: "s2", title: "Five Months", artist: "Artist Two", months: [
                SongMonth(month: "2023-10", plays: 20, skips: 0, milliseconds: 2_000)
            ]),
            SongRecord(id: "s3", title: "Six Months", artist: "Artist Three", months: [
                SongMonth(month: "2023-09", plays: 15, skips: 0, milliseconds: 1_500)
            ]),
            SongRecord(id: "s4", title: "Unknown Credit", artist: nil, months: [
                SongMonth(month: "2022-01", plays: 50, skips: 0, milliseconds: 5_000)
            ]),
            SongRecord(id: "s5", title: "No Links", artist: "Artist Five", months: [
                SongMonth(month: "2022-01", plays: 50, skips: 0, milliseconds: 5_000)
            ]),
            SongRecord(id: "s6", title: "Split Plays", artist: "Artist Six", months: [
                SongMonth(month: "2023-05", plays: 2, skips: 0, milliseconds: 500),
                SongMonth(month: "2023-06", plays: 3, skips: 0, milliseconds: 500)
            ]),
            SongRecord(id: "s7", title: "Old Favorite", artist: "Artist One", months: [
                SongMonth(month: "2023-01", plays: 4, skips: 0, milliseconds: 400)
            ])
        ])

        let selected = DiscoveryRevisit.forgottenFavorites(from: songs, in: archive)
        XCTAssertEqual(selected.map(\.track.id), ["t3", "t1", "t6"])
        XCTAssertEqual(selected.map(\.totalPlays), [15, 10, 5])
        XCTAssertEqual(selected.map(\.lastPlayedMonth), ["2023-09", "2023-08", "2023-06"])
        XCTAssertEqual(selected.map(\.monthsSinceLastPlayed), [6, 7, 9])
        // Duplicate normalized key maps to one track and respects the limit.
        XCTAssertEqual(DiscoveryRevisit.forgottenFavorites(from: songs, in: archive, limit: 2).map(\.track.id), ["t3", "t1"])
        XCTAssertEqual(DiscoveryRevisit.forgottenFavorites(from: songs, in: archive, limit: 0).count, 0)
        // Relaxing the inactive window includes the five-month song.
        XCTAssertEqual(
            DiscoveryRevisit.forgottenFavorites(from: songs, in: archive, minimumInactiveMonths: 5).map(\.track.id),
            ["t2", "t3", "t1", "t6"]
        )
        XCTAssertNil(DiscoveryRevisit.monthIndex("2024-13"))
        XCTAssertNil(DiscoveryRevisit.monthIndex("24-03"))

        // A recently played duplicate row (even below minimumPlays) must disqualify the track.
        let withRecentDuplicate = SongsArchive(schemaVersion: 1, through: "2024-03-15", songs: songs.songs + [
            SongRecord(id: "s8", title: "Old Favorite", artist: "Artist One", months: [
                SongMonth(month: "2024-02", plays: 1, skips: 0, milliseconds: 500)
            ])
        ])
        XCTAssertEqual(
            DiscoveryRevisit.forgottenFavorites(from: withRecentDuplicate, in: archive).map(\.track.id),
            ["t3", "t6"]
        )
    }

    func testForgottenFavoritesMonthBucketsCrossIDDuplicateMissingArtistAndLagCopy() {
        let archive = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "bucket", title: "Bucket Song", artist: "Artist Bucket", neighbors: [
                DiscoveryNeighbor(id: "bridge", score: 0.8)
            ]),
            DiscoveryTrack(id: "stale-id", title: "Old Favorite", artist: "Artist One", neighbors: [
                DiscoveryNeighbor(id: "bridge", score: 0.8)
            ]),
            DiscoveryTrack(id: "recent-id", title: "old favorite", artist: "artist one", neighbors: [
                DiscoveryNeighbor(id: "bridge", score: 0.7)
            ]),
            DiscoveryTrack(id: "missing-credit", title: "Missing Credit", artist: "Artist Known", neighbors: [
                DiscoveryNeighbor(id: "bridge", score: 0.6)
            ]),
            DiscoveryTrack(id: "bridge", title: "Bridge", artist: "Artist One", neighbors: [])
        ])
        let bucket = SongRecord(id: "bucket", title: "Bucket Song", artist: "Artist Bucket", months: [
            SongMonth(month: "2024-06", plays: 6, skips: 0, milliseconds: 1_000),
            SongMonth(month: "2024-11", plays: 0, skips: 4, milliseconds: 0)
        ])
        let stale = SongRecord(id: "stale-id", title: "Old Favorite", artist: "Artist One", months: [
            SongMonth(month: "2023-08", plays: 10, skips: 0, milliseconds: 1_000)
        ])
        let lowPlayDuplicate = SongRecord(id: "recent-id", title: "Old Favorite", artist: "Artist One", months: [
            SongMonth(month: "2024-02", plays: 1, skips: 0, milliseconds: 500)
        ])
        let missingArtist = SongRecord(id: "missing", title: "Missing Credit", artist: nil, months: [
            SongMonth(month: "2022-01", plays: 50, skips: 0, milliseconds: 5_000)
        ])

        func selected(through: String, songs: [SongRecord]) -> [String] {
            DiscoveryRevisit.forgottenFavorites(
                from: SongsArchive(schemaVersion: 1, through: through, songs: songs),
                in: archive
            ).map(\.track.id)
        }

        // June bucket to Dec 1 is six buckets; Nov 30 is five; Nov skip-only is not listening.
        XCTAssertEqual(selected(through: "2024-12-01", songs: [bucket]), ["bucket"])
        XCTAssertTrue(selected(through: "2024-11-30", songs: [bucket]).isEmpty)
        // Recent low-play duplicate under another track ID disqualifies the stale same-key candidate.
        XCTAssertTrue(selected(through: "2024-03-15", songs: [stale, lowPlayDuplicate]).isEmpty)
        // Missing song artist is never matched by title alone, even with many old plays.
        XCTAssertTrue(selected(through: "2024-03-15", songs: [missingArtist]).isEmpty)
        XCTAssertEqual(selected(through: "2024-12-01", songs: [bucket, missingArtist]), ["bucket"])

        let lagged = DiscoveryPresentation.forgottenFavoritesSubtitle(
            through: "2024-03-15",
            dashboardEndDate: "2024-05-20"
        )
        XCTAssertTrue(lagged.contains("monthly buckets"))
        XCTAssertTrue(lagged.contains("Mar 15, 2024"))
        XCTAssertTrue(lagged.contains("May 20, 2024"))
        XCTAssertTrue(lagged.localizedCaseInsensitiveContains("not in songs.json"))
        XCTAssertFalse(lagged.localizedCaseInsensitiveContains("haven't heard"))
        XCTAssertFalse(lagged.localizedCaseInsensitiveContains("full months"))
        let noLag = DiscoveryPresentation.forgottenFavoritesSubtitle(through: "2024-03-15", dashboardEndDate: "2024-03-15")
        XCTAssertTrue(noLag.contains("Mar 15, 2024"))
        XCTAssertFalse(noLag.contains("May 20, 2024"))
    }

    func testForgottenFavoritePresentationSummaries() {
        let favorite = DiscoveryForgottenFavorite(
            track: DiscoveryTrack(id: "a", title: "Neon Harbor", artist: "Aurora Lane", neighbors: []),
            totalPlays: 12,
            totalMilliseconds: 1_000,
            lastPlayedMonth: "2023-08",
            monthsSinceLastPlayed: 7
        )
        XCTAssertEqual(DiscoveryPresentation.monthLabel("2023-08"), "Aug 2023")
        XCTAssertEqual(DiscoveryPresentation.monthLabel("bad"), "bad")
        XCTAssertEqual(DiscoveryPresentation.forgottenFavoriteSummary(plays: 12, lastPlayedMonth: "2023-08"),
                       "12 plays · last played Aug 2023")
        XCTAssertEqual(DiscoveryPresentation.forgottenFavoriteSummary(plays: 1, lastPlayedMonth: "2023-08"),
                       "1 play · last played Aug 2023")
        let label = DiscoveryPresentation.forgottenFavoriteAccessibilityLabel(favorite)
        XCTAssertTrue(label.contains("Neon Harbor"))
        XCTAssertTrue(label.contains("Aurora Lane"))
        XCTAssertTrue(label.contains("12 plays"))
        XCTAssertTrue(label.contains("Aug 2023"))
        let blankArtist = DiscoveryForgottenFavorite(
            track: DiscoveryTrack(id: "b", title: "Untitled", artist: "   ", neighbors: []),
            totalPlays: 6,
            totalMilliseconds: 1_000,
            lastPlayedMonth: "2023-06",
            monthsSinceLastPlayed: 9
        )
        XCTAssertTrue(DiscoveryPresentation.forgottenFavoriteAccessibilityLabel(blankArtist).contains("Unknown artist"))
        XCTAssertEqual(DiscoveryPresentation.artistText("   "), "Unknown artist")
    }

    func testDiscoverySearchMatchesAllFieldsAndRejectsEmptyQuery() {
        let track = DiscoveryTrack(
            id: "t1",
            title: "Hold Me  Now",
            artist: "The   Band",
            album: "Wide  Album",
            neighbors: []
        )
        XCTAssertTrue(DiscoveryPresentation.matches(track, query: "hold me now"))
        XCTAssertTrue(DiscoveryPresentation.matches(track, query: "the band"))
        XCTAssertTrue(DiscoveryPresentation.matches(track, query: "wide album"))
        XCTAssertFalse(DiscoveryPresentation.matches(track, query: "   "))
        XCTAssertTrue(DiscoveryPresentation.searchResults([track], query: " ").isEmpty)

        let unknown = DiscoveryTrack(id: "t2", title: "No Artist", artist: nil, album: nil, neighbors: [])
        XCTAssertTrue(DiscoveryPresentation.matches(unknown, query: "no artist"))
        XCTAssertFalse(DiscoveryPresentation.matches(unknown, query: "unknown"))
        XCTAssertEqual(DiscoveryPresentation.searchResults([track, unknown], query: "hold").map(\.id), ["t1"])
    }


    @MainActor
    func testDiscoveryCacheRetainsLRUCapAndResets() async {
        let cap = DashboardSectionLoader.maxDiscoveryCacheEntries
        XCTAssertEqual(cap, 4)
        let loader = DashboardSectionLoader()
        let loads = RetentionCounter()
        loader.discoveryLoader = { path in
            await loads.increment()
            return discoveryArchive(path)
        }
        let sources = (0..<(cap + 3)).map { "s\($0)" }
        for source in sources {
            let archive = await loader.loadDiscoveryArchive(sourcePath: source)
            XCTAssertEqual(archive?.tracks.map(\.id), [source])
            XCTAssertLessThanOrEqual(entryCount(loader, "discoveryCache"), cap)
        }
        XCTAssertEqual(entryCount(loader, "discoveryCache"), cap)

        let newest = sources[cap + 2]
        let beforeHit = await loads.count
        let cachedNewest = await loader.loadDiscoveryArchive(sourcePath: newest)
        XCTAssertEqual(cachedNewest?.tracks.map(\.id), [newest])
        let afterHit = await loads.count
        XCTAssertEqual(afterHit, beforeHit)

        let reloadedOldest = await loader.loadDiscoveryArchive(sourcePath: sources[0])
        XCTAssertEqual(reloadedOldest?.tracks.map(\.id), [sources[0]])
        let afterReload = await loads.count
        XCTAssertEqual(afterReload, afterHit + 1)
        XCTAssertEqual(entryCount(loader, "discoveryCache"), cap)

        let retained = sources[cap]
        let cachedRetained = await loader.loadDiscoveryArchive(sourcePath: retained)
        XCTAssertEqual(cachedRetained?.tracks.map(\.id), [retained])
        let afterRetained = await loads.count
        XCTAssertEqual(afterRetained, afterReload)

        loader.resetDiscovery(sourcePath: retained)
        XCTAssertEqual(entryCount(loader, "discoveryCache"), cap - 1)
        XCTAssertEqual(entryCount(loader, "discoveryCacheOrder"), cap - 1)
        XCTAssertFalse(loader.hasLoadedDiscovery(sourcePath: retained))
        XCTAssertTrue(loader.hasLoadedDiscovery(sourcePath: sources[cap + 1]))

        loader.resetDiscovery()
        XCTAssertEqual(entryCount(loader, "discoveryCache"), 0)
        XCTAssertEqual(entryCount(loader, "discoveryCacheOrder"), 0)
        let nilLoads = RetentionCounter()
        loader.discoveryLoader = { _ in
            await nilLoads.increment()
            return nil
        }
        _ = await loader.loadDiscoveryArchive(sourcePath: "missing")
        _ = await loader.loadDiscoveryArchive(sourcePath: "missing")
        let missingLoads = await nilLoads.count
        XCTAssertEqual(missingLoads, 1)
        XCTAssertTrue(loader.hasLoadedDiscovery(sourcePath: "missing"))
        XCTAssertNil(loader.cachedDiscoveryArchive(sourcePath: "missing"))
        XCTAssertEqual(entryCount(loader, "discoveryCache"), 1)
    }
}

final class DiscoveryViewTests: XCTestCase {
    @MainActor
    func testMissingAndInvalidDiscoveryShowJustDiscoveryState() throws {
        let missing = DiscoveryView(snapshotPath: "/tmp/discovery-none-\(UUID().uuidString)/dashboard.json")
        let (w1, _) = InsightTestSupport.host(missing, size: NSSize(width: 900, height: 660))
        defer { w1.close() }
        let state = try XCTUnwrap(missing.missingStateView)
        XCTAssertEqual(state.commandLabel.stringValue, "just discovery")
        XCTAssertEqual(DiscoveryMissingStateView.discoveryCommand, "just discovery")
        XCTAssertTrue(state.commandLabel.isSelectable)
        XCTAssertTrue(state.titleText.contains("Discovery"))
        XCTAssertTrue(state.messageText.contains("discovery.json"))
        XCTAssertTrue(state.messageText.contains("included track IDs"))
        XCTAssertTrue(missing.scrollView.superview == nil)

        let dir = try DiscoveryTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try DiscoveryTestSupport.writeRaw(#"{"schemaVersion":1,"tracks":[{"id":"a","title":"Song","artist":null,"neighbors":[{"id":"missing","score":0.5}]}]}"#, to: dir)
        let invalid = DiscoveryView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        let (w2, _) = InsightTestSupport.host(invalid, size: NSSize(width: 900, height: 660))
        defer { w2.close() }
        XCTAssertNotNil(invalid.missingStateView)
        XCTAssertNil(invalid.archive)
    }

    @MainActor
    func testSeedSearchRanksNeighborsWithArtistAndHonestExplanation() throws {
        let dir = try DiscoveryTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let view = DiscoveryView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertNil(view.missingStateView)
        XCTAssertNotNil(view.archive)
        XCTAssertNil(view.selectedSeed)
        XCTAssertTrue(view.seedResultsStack.isHidden)
        XCTAssertTrue(view.seedResultsLabel.isHidden)
        XCTAssertEqual(view.seedResultsLabel.stringValue, "")
        XCTAssertTrue(view.seedCard.isHidden)
        XCTAssertTrue(view.seedTitleLabel.stringValue.isEmpty)
        XCTAssertTrue(view.seedArtistLabel.stringValue.isEmpty)
        XCTAssertTrue(view.seedSummaryLabel.stringValue.isEmpty)
        XCTAssertTrue(view.neighborsStack.isHidden)
        XCTAssertFalse(view.neighborsEmptyLabel.isHidden)
        XCTAssertEqual(view.neighborsEmptyLabel.stringValue, "Search for a song above to see similar songs.")
        XCTAssertTrue(view.neighborsCountLabel.isHidden)
        XCTAssertEqual(view.neighborsCountLabel.stringValue, "")
        XCTAssertTrue(view.seedBadge.isHidden)
        XCTAssertEqual(view.explanationLabel.stringValue, "Similarity reflects shared listening patterns in your history, not audio or musical resemblance.")
        XCTAssertTrue(view.explanationLabel.stringValue.contains("shared listening patterns"))
        XCTAssertTrue(view.explanationLabel.stringValue.contains("not audio"))
        XCTAssertFalse(view.explanationLabel.stringValue.localizedCaseInsensitiveContains("cosine"))
        XCTAssertFalse(view.explanationLabel.stringValue.localizedCaseInsensitiveContains("embedding"))

        view.setSearchQuery("aurora")
        XCTAssertEqual(view.searchQuery, "aurora")
        XCTAssertEqual(view.searchField.stringValue, "aurora")
        XCTAssertEqual(view.seedResults.map(\.id), ["a", "c"])
        XCTAssertEqual(view.seedMatchCount, 2)
        XCTAssertFalse(view.seedResultsStack.isHidden)
        XCTAssertEqual(view.seedButtons.count, 2)
        XCTAssertEqual(view.seedButtons[0].track.id, "a")
        XCTAssertTrue(view.seedResultsLabel.stringValue.contains("2 matches"))
        XCTAssertFalse(view.seedResultsLabel.stringValue.localizedCaseInsensitiveContains("seed"))
        XCTAssertTrue(view.seedButtons[0].accessibilityLabel()?.contains("Neon Harbor") ?? false)
        XCTAssertTrue(view.seedButtons[0].accessibilityLabel()?.contains("Aurora Lane") ?? false)

        // Search field action path selects the first result.
        view.seedButtons[0].performClick(nil)
        XCTAssertEqual(view.selectedSeedID, "a")
        XCTAssertEqual(view.selectedSeed?.title, "Neon Harbor")
        XCTAssertFalse(view.seedCard.isHidden)
        XCTAssertEqual(view.seedTitleLabel.stringValue, "Neon Harbor")
        XCTAssertEqual(view.seedArtistLabel.stringValue, "Aurora Lane")
        XCTAssertFalse(view.seedBadge.isHidden)
        XCTAssertTrue(view.seedBadge.text == "SEED")
        XCTAssertEqual(view.neighbors.map(\.track.id), ["c", "b", "d"])
        XCTAssertEqual(view.neighbors.map(\.score), [0.91, 0.72, 0.45])
        XCTAssertEqual(view.neighborRows.map(\.rankLabel.stringValue), ["1", "2", "3"])
        XCTAssertEqual(view.neighborRows.map(\.titleLabel.stringValue), ["Velvet Static", "Paper Moons", "Quiet Tides"])
        XCTAssertEqual(view.neighborRows.map(\.artistLabel.stringValue), ["Aurora Lane", "Unknown artist", "Moss & Co"])
        XCTAssertEqual(view.neighborRows.map(\.scoreLabel.stringValue), ["Played together", "Indirect match", "Similar listening"])
        XCTAssertEqual(view.neighborRows.map(\.similarityLabel.stringValue), ["in 3 sessions", "No shared sessions", "patterns"])
        XCTAssertFalse(view.neighborsStack.isHidden)
        XCTAssertTrue(view.neighborsEmptyLabel.isHidden)
        XCTAssertEqual(view.neighborsCountLabel.stringValue, "3 neighbors")
        XCTAssertTrue(view.neighborRows[1].accessibilityLabel()?.contains("Unknown artist") ?? false)
        XCTAssertTrue(view.neighborRows[0].accessibilityLabel()?.contains("Played together in 3 sessions") ?? false)
        XCTAssertTrue(view.neighborRows[0].scoreLabel.toolTip?.contains("Cosine similarity 0.91") ?? false)
        XCTAssertEqual(view.seedSummaryLabel.stringValue, "3 ranked neighbors")

        // Native search-clearing and action wiring.
        view.searchField.stringValue = "paper"
        view.searchField.sendAction(view.searchField.action, to: view.searchField.target)
        XCTAssertEqual(view.searchQuery, "paper")
        XCTAssertEqual(view.seedResults.map(\.id), ["b"])
        view.seedButtons[0].performClick(nil)
        XCTAssertEqual(view.selectedSeedID, "b")
        XCTAssertEqual(view.seedArtistLabel.stringValue, "Unknown artist")
        XCTAssertEqual(view.neighbors.map(\.track.id), ["a", "c"])
        XCTAssertEqual(view.neighborRows[1].artistLabel.stringValue, "Aurora Lane")
        XCTAssertTrue(view.neighborRows.allSatisfy { $0.artistLabel.stringValue.isEmpty == false })

        // A seed with no neighbors explains that state and keeps the seed visible.
        view.setSearchQuery("quiet")
        XCTAssertEqual(view.seedResults.map(\.id), ["d"])
        view.seedButtons[0].performClick(nil)
        XCTAssertEqual(view.selectedSeedID, "d")
        XCTAssertTrue(view.neighbors.isEmpty)
        XCTAssertTrue(view.neighborRows.isEmpty)
        XCTAssertTrue(view.neighborsStack.isHidden)
        XCTAssertFalse(view.neighborsEmptyLabel.isHidden)
        XCTAssertTrue(view.neighborsEmptyLabel.stringValue.contains("Quiet Tides"))
        XCTAssertEqual(view.neighborsCountLabel.stringValue, "0 neighbors")
        XCTAssertEqual(view.seedSummaryLabel.stringValue, "0 ranked neighbors")

        // Clearing the query collapses results without losing the active seed.
        view.setSearchQuery("  ")
        XCTAssertEqual(view.searchQuery, "")
        XCTAssertTrue(view.seedResults.isEmpty)
        XCTAssertTrue(view.seedResultsStack.isHidden)
        XCTAssertTrue(view.seedResultsLabel.isHidden)
        XCTAssertEqual(view.seedResultsLabel.stringValue, "")
        XCTAssertEqual(view.selectedSeedID, "d")

        // No match state is distinct from no selection and avoids internal filenames.
        view.setSearchQuery("zzzz")
        XCTAssertTrue(view.seedResults.isEmpty)
        XCTAssertTrue(view.seedResultsStack.isHidden)
        XCTAssertFalse(view.seedResultsLabel.isHidden)
        XCTAssertTrue(view.seedResultsLabel.stringValue.contains("No songs match"))
        XCTAssertFalse(view.seedResultsLabel.stringValue.contains("discovery.json"))
        XCTAssertFalse(view.seedResultsLabel.stringValue.localizedCaseInsensitiveContains("seed"))
        view.selectSeed(id: "not-a-track")
        XCTAssertEqual(view.selectedSeedID, "d")
    }

    @MainActor
    func testInitialEmptyStateHidesSelectedCardAndUsesPlainInstructions() throws {
        let dir = try DiscoveryTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let view = DiscoveryView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertTrue(view.seedCard.isHidden)
        XCTAssertTrue(view.seedTitleLabel.stringValue.isEmpty)
        XCTAssertTrue(view.seedArtistLabel.stringValue.isEmpty)
        XCTAssertTrue(view.seedSummaryLabel.stringValue.isEmpty)
        XCTAssertTrue(view.seedBadge.isHidden)
        XCTAssertTrue(view.neighborsStack.isHidden)
        XCTAssertFalse(view.neighborsEmptyLabel.isHidden)
        XCTAssertEqual(view.neighborsEmptyLabel.stringValue, "Search for a song above to see similar songs.")
        XCTAssertTrue(view.neighborsCountLabel.isHidden)
        XCTAssertEqual(view.neighborsCountLabel.stringValue, "")
        XCTAssertTrue(view.seedResultsStack.isHidden)
        XCTAssertTrue(view.seedResultsLabel.isHidden)
        XCTAssertEqual(view.seedResultsLabel.stringValue, "")
        XCTAssertEqual(view.searchField.placeholderString, "Search songs or artists")
        XCTAssertEqual(view.searchField.accessibilityLabel(), "Search songs or artists")
        XCTAssertEqual(view.sourceLabel.stringValue, "4 songs · 7 ranked links")
        XCTAssertFalse(view.sourceLabel.stringValue.contains("discovery.json"))
        XCTAssertTrue(view.sourceLabel.toolTip?.contains("discovery.json") == true)
        XCTAssertTrue((view.sourceLabel.accessibilityLabel() ?? "").contains("discovery.json"))
        XCTAssertEqual(view.explanationLabel.stringValue, "Similarity reflects shared listening patterns in your history, not audio or musical resemblance.")
        XCTAssertFalse(view.explanationLabel.stringValue.localizedCaseInsensitiveContains("cosine"))
        XCTAssertFalse(view.explanationLabel.stringValue.localizedCaseInsensitiveContains("embedding"))

        let normalCopy = [
            view.neighborsEmptyLabel.stringValue,
            view.explanationLabel.stringValue,
            view.searchField.placeholderString ?? "",
            view.searchField.toolTip ?? ""
        ]
        for text in normalCopy {
            XCTAssertFalse(text.localizedCaseInsensitiveContains("seed"))
            XCTAssertFalse(text.localizedCaseInsensitiveContains("neighbor"))
            XCTAssertFalse(text.localizedCaseInsensitiveContains("discovery.json"))
        }

        view.selectSeed(id: "a")
        XCTAssertFalse(view.seedCard.isHidden)
        XCTAssertEqual(view.seedTitleLabel.stringValue, "Neon Harbor")
        XCTAssertFalse(view.neighborsCountLabel.isHidden)
        XCTAssertEqual(view.neighborsCountLabel.stringValue, "3 neighbors")

        view.resetForReentry()
        XCTAssertNil(view.selectedSeed)
        XCTAssertTrue(view.seedCard.isHidden)
        XCTAssertEqual(view.seedTitleLabel.stringValue, "")
        XCTAssertTrue(view.neighborsCountLabel.isHidden)
        XCTAssertEqual(view.neighborsEmptyLabel.stringValue, "Search for a song above to see similar songs.")
    }

    @MainActor
    func testSeedSearchCapsLargeResultSetsWhileReportingTotal() throws {
        var tracks: [DiscoveryTrack] = []
        for index in 0..<20 {
            tracks.append(DiscoveryTrack(id: "t\(index)", title: "Common Song \(index)", artist: "Artist", neighbors: []))
        }
        let archive = DiscoveryArchive(schemaVersion: 1, tracks: tracks)
        let dir = try DiscoveryTestSupport.makeDirectory(archive: archive)
        defer { try? FileManager.default.removeItem(at: dir) }
        let view = DiscoveryView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        view.setSearchQuery("common")
        XCTAssertEqual(view.seedMatchCount, 20)
        XCTAssertEqual(view.seedResults.count, DiscoveryPresentation.maxSeedResults)
        XCTAssertEqual(view.seedButtons.count, DiscoveryPresentation.maxSeedResults)
        XCTAssertTrue(view.seedResultsLabel.stringValue.contains("Showing 12 of 20 matches"))
    }

    @MainActor
    func testAdaptiveLayoutAtDefaultAndCompactSizes() throws {
        let dir = try DiscoveryTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let view = DiscoveryView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        view.setSearchQuery("aurora")
        view.selectSeed(id: "a")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }

        for size in [NSSize(width: 1140, height: 854), NSSize(width: 900, height: 660), NSSize(width: 640, height: 600)] {
            window.setContentSize(size)
            window.contentView?.layoutSubtreeIfNeeded()
            view.layoutSubtreeIfNeeded()
            view.document.layoutSubtreeIfNeeded()

            XCTAssertGreaterThan(view.searchField.frame.width, 200)
            XCTAssertGreaterThan(view.searchField.frame.height, 0)
            XCTAssertGreaterThan(view.seedButtons.count, 0)
            XCTAssertGreaterThan(view.neighborRows.count, 0)
            XCTAssertGreaterThan(view.neighborsCard.frame.width, 0)
            XCTAssertGreaterThan(view.explanationLabel.frame.height, 0)
            XCTAssertLessThan(view.neighborsCard.frame.maxY, view.seedCard.frame.minY + 0.5)
            XCTAssertLessThanOrEqual(view.neighborsCard.frame.maxX, view.document.bounds.maxX + 0.5)
            XCTAssertLessThanOrEqual(view.seedCard.frame.maxX, view.document.bounds.maxX + 0.5)
            for row in view.neighborRows {
                XCTAssertGreaterThan(row.frame.width, 0)
                XCTAssertLessThanOrEqual(row.frame.maxX, view.neighborsStack.bounds.maxX + 0.5)
                XCTAssertLessThanOrEqual(row.titleLabel.frame.maxX, row.bounds.maxX + 0.5)
                XCTAssertLessThanOrEqual(row.artistLabel.frame.maxX, row.bounds.maxX + 0.5)
                XCTAssertGreaterThanOrEqual(row.titleLabel.frame.minX, row.rankLabel.frame.maxX)
            }
            XCTAssertGreaterThanOrEqual(view.explanationLabel.frame.minX, view.neighborsCard.bounds.minX)
            XCTAssertLessThanOrEqual(view.explanationLabel.frame.maxX, view.neighborsCard.bounds.maxX + 0.5)
            XCTAssertEqual(view.accessibilityLabel(), "Similar songs")
            XCTAssertEqual(view.searchField.accessibilityLabel(), "Search songs or artists")
        }

        // Second neighbor seed has a nullable artist; ensure its row still displays a fallback.
        view.selectSeed(id: "b")
        window.setContentSize(NSSize(width: 640, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.neighborRows[1].artistLabel.stringValue, "Aurora Lane")
        XCTAssertGreaterThan(view.neighborRows[1].artistLabel.frame.width, 0)
    }

    @MainActor
    func testNeighborTitlesNeverTruncateToTinyWidthsAndGroupedVersionsExpand() throws {
        let archive = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "m1", title: "Hold Me Through Midnight", artist: "Aurora Lane", album: "Standard", neighbors: [
                DiscoveryNeighbor(id: "n1", score: 0.92),
                DiscoveryNeighbor(id: "n2", score: 0.75)
            ]),
            DiscoveryTrack(id: "m2", title: "hold me through midnight", artist: "aurorá lane", album: "Deluxe", neighbors: [
                DiscoveryNeighbor(id: "n3", score: 0.88)
            ]),
            DiscoveryTrack(id: "u1", title: "Hold Me Through Midnight", artist: nil, album: "Demo Tape", neighbors: []),
            DiscoveryTrack(id: "n1", title: "A Long Song Title For Width Verification", artist: "Glass Harbor", album: "Night Drive", neighbors: [
                DiscoveryNeighbor(id: "m1", score: 0.92)
            ]),
            DiscoveryTrack(id: "n2", title: "Amber Signal", artist: "Moss & Co", album: nil, neighbors: [
                DiscoveryNeighbor(id: "m1", score: 0.75)
            ]),
            DiscoveryTrack(id: "n3", title: "Midnight Echo", artist: "Velvet Echo", album: "Deluxe Bonus", neighbors: [
                DiscoveryNeighbor(id: "m2", score: 0.88)
            ])
        ])
        let dir = try DiscoveryTestSupport.makeDirectory(archive: archive)
        defer { try? FileManager.default.removeItem(at: dir) }

        let view = DiscoveryView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }

        view.setSearchQuery("hold me")
        XCTAssertEqual(view.seedGroups.count, 2) // 1 grouped Aurora Lane + 1 ungrouped unknown artist
        XCTAssertEqual(view.seedGroupButtons.count, 1)
        XCTAssertEqual(view.seedButtons.count, 1) // unknown artist stays standalone
        XCTAssertTrue(view.seedGroupButtons[0].attributedTitle.string.contains("2 versions"))

        // Expand grouped versions and verify Standard and Deluxe remain separately selectable with distinct neighbor lists.
        view.seedGroupButtons[0].performClick(nil)
        XCTAssertEqual(view.seedButtons.count, 3) // 1 unknown + 2 expanded versions

        let standardBtn = try XCTUnwrap(view.seedButtons.first { $0.track.id == "m1" })
        standardBtn.performClick(nil)
        XCTAssertEqual(view.selectedSeedID, "m1")
        XCTAssertTrue(view.seedArtistLabel.stringValue.contains("Standard"))
        XCTAssertEqual(view.neighbors.map(\.track.id), ["n1", "n2"])

        let deluxeBtn = try XCTUnwrap(view.seedButtons.first { $0.track.id == "m2" })
        deluxeBtn.performClick(nil)
        XCTAssertEqual(view.selectedSeedID, "m2")
        XCTAssertTrue(view.seedArtistLabel.stringValue.contains("Deluxe"))
        XCTAssertEqual(view.neighbors.map(\.track.id), ["n3"])

        // Check neighbor title width on first load and across sidebar-adjusted resizes.
        view.selectSeed(id: "m1")
        for size in [NSSize(width: 708, height: 660), NSSize(width: 900, height: 660), NSSize(width: 948, height: 854), NSSize(width: 1140, height: 854)] {
            window.setContentSize(size)
            window.contentView?.layoutSubtreeIfNeeded()
            view.layoutSubtreeIfNeeded()
            view.document.layoutSubtreeIfNeeded()
            let row = try XCTUnwrap(view.neighborRows.first)
            XCTAssertGreaterThan(row.titleLabel.frame.width, 320, "Neighbor title unexpectedly narrow at \(size)")
            XCTAssertGreaterThan(row.artistLabel.frame.width, 320, "Neighbor artist unexpectedly narrow at \(size)")
            XCTAssertTrue(row.artistLabel.stringValue.contains("Night Drive"))
        }
    }

    @MainActor
    func testSelectedVersionGroupHeaderPreservesSelectedHighlightThroughHover() throws {
        _ = NSApplication.shared
        let trackA = DiscoveryTrack(id: "g1", title: "Hold Me", artist: "Aurora Lane", album: "Standard", neighbors: [])
        let trackB = DiscoveryTrack(id: "g2", title: "Hold Me", artist: "Aurora Lane", album: "Deluxe", neighbors: [])
        let group = DiscoverySearchGroup(key: "aurora|hold me", tracks: [trackA, trackB])
        let selected = DiscoverySeedGroupButton(group: group, isExpanded: false, containsSelectedSeed: true)
        selected.frame = NSRect(x: 0, y: 0, width: 320, height: 36)
        let unselected = DiscoverySeedGroupButton(group: group, isExpanded: false, containsSelectedSeed: false)
        unselected.frame = NSRect(x: 0, y: 0, width: 320, height: 36)

        let selectedColor = selected.resolvedCGColor(InsightPalette.violetSoft.withAlphaComponent(0.7))
        let rowColor = unselected.resolvedCGColor(InsightPalette.surfaceMuted.withAlphaComponent(0.85))
        let hoverColor = unselected.resolvedCGColor(InsightPalette.surfaceHover)
        XCTAssertEqual(selected.layer?.backgroundColor, selectedColor)
        XCTAssertEqual(unselected.layer?.backgroundColor, rowColor)

        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .mouseMoved,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 0,
            pressure: 0
        ))
        selected.mouseEntered(with: event)
        XCTAssertEqual(selected.layer?.backgroundColor, selectedColor)
        XCTAssertNotEqual(selected.layer?.backgroundColor, hoverColor)
        selected.mouseExited(with: event)
        XCTAssertEqual(selected.layer?.backgroundColor, selectedColor)

        unselected.mouseEntered(with: event)
        XCTAssertEqual(unselected.layer?.backgroundColor, hoverColor)
        unselected.mouseExited(with: event)
        XCTAssertEqual(unselected.layer?.backgroundColor, rowColor)
    }

    @MainActor
    func testLongSeedResultTitleTruncatesInsideButtonBoundsWithFullTooltip() throws {
        let longTitle = String(repeating: "An Extraordinarily Long Song Title That Keeps Going ", count: 6)
        let longArtist = String(repeating: "A Very Long Artist Collective Name ", count: 5)
        let archive = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "long", title: longTitle, artist: longArtist, album: "Extended Deluxe Edition", neighbors: [])
        ])
        let dir = try DiscoveryTestSupport.makeDirectory(archive: archive)
        defer { try? FileManager.default.removeItem(at: dir) }
        let view = DiscoveryView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        view.setSearchQuery("extraordinarily")

        for size in [NSSize(width: 1140, height: 854), NSSize(width: 948, height: 800), NSSize(width: 900, height: 660), NSSize(width: 1140, height: 854)] {
            window.setContentSize(size)
            window.contentView?.layoutSubtreeIfNeeded()
            view.layoutSubtreeIfNeeded()
            view.document.layoutSubtreeIfNeeded()
            let button = try XCTUnwrap(view.seedButtons.first)
            let titleRect = try XCTUnwrap(button.cell?.titleRect(forBounds: button.bounds))
            let attributed = button.attributedTitle
            let attributedSize = attributed.size()

            XCTAssertEqual(button.cell?.lineBreakMode, .byTruncatingTail)
            XCTAssertEqual(button.cell?.wraps, false)
            XCTAssertGreaterThanOrEqual(titleRect.minX, button.bounds.minX - 0.5)
            XCTAssertLessThanOrEqual(titleRect.maxX, button.bounds.maxX + 0.5)
            XCTAssertGreaterThan(titleRect.width, 100)
            XCTAssertLessThanOrEqual(attributedSize.width, titleRect.width + 0.5, "Attributed title must fit inside title rect at \(size)")
            XCTAssertLessThanOrEqual(attributedSize.width, button.bounds.width + 0.5)
            let paragraph = attributed.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            XCTAssertEqual(paragraph?.lineBreakMode, .byTruncatingTail)
            XCTAssertTrue(attributed.string.hasSuffix("…"), "Expected tail ellipsis for overflowing seed title")
            let constrained = attributed.boundingRect(
                with: CGSize(width: titleRect.width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            XCTAssertLessThanOrEqual(ceil(constrained.width), titleRect.width + 1)

            // Full title + artist remain available via tooltip and accessibility.
            let expectedTitle = longTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let expectedArtist = longArtist.trimmingCharacters(in: .whitespacesAndNewlines)
            let tooltip = try XCTUnwrap(button.toolTip)
            XCTAssertTrue(tooltip.contains(expectedTitle))
            XCTAssertTrue(tooltip.contains(expectedArtist))
            let axLabel = try XCTUnwrap(button.accessibilityLabel())
            XCTAssertTrue(axLabel.contains(expectedTitle))
            XCTAssertTrue(axLabel.contains(expectedArtist))
        }
    }

    @MainActor
    func testForgottenFavoritesLoadFromSongsAndSeedDiscovery() async throws {
        let dir = try DiscoveryTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let songs = SongsArchive(schemaVersion: 1, through: "2024-03-15", songs: [
            SongRecord(id: "s1", title: "Neon Harbor", artist: "Aurora Lane", months: [
                SongMonth(month: "2023-08", plays: 12, skips: 1, milliseconds: 60_000)
            ]),
            SongRecord(id: "s2", title: "Velvet Static", artist: "Aurora Lane", months: [
                SongMonth(month: "2024-01", plays: 8, skips: 0, milliseconds: 40_000)
            ]),
            SongRecord(id: "s3", title: "Paper Moons", artist: nil, months: [
                SongMonth(month: "2022-01", plays: 50, skips: 0, milliseconds: 90_000)
            ])
        ])
        try DiscoveryTestSupport.writeSongs(songs, to: dir)

        let view = DiscoveryView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        XCTAssertTrue(view.forgottenCard.isHidden)

        await view.loadForgottenFavorites()
        window.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        view.document.layoutSubtreeIfNeeded()

        XCTAssertFalse(view.forgottenCard.isHidden)
        XCTAssertEqual(view.forgottenFavorites.map(\.track.id), ["a"])
        XCTAssertEqual(view.forgottenButtons.count, 1)
        let button = try XCTUnwrap(view.forgottenButtons.first)
        XCTAssertEqual(button.favorite.totalPlays, 12)
        XCTAssertTrue(button.labelView.attributedStringValue.string.contains("Neon Harbor"))
        XCTAssertTrue(button.labelView.attributedStringValue.string.contains("Aurora Lane"))
        XCTAssertTrue(button.summaryLabel.stringValue.contains("12 plays"))
        XCTAssertTrue(button.summaryLabel.stringValue.contains("Aug 2023"))
        XCTAssertEqual(view.forgottenCard.accessibilityRole(), .group)
        XCTAssertEqual(view.forgottenCard.accessibilityLabel(), DiscoveryPresentation.forgottenFavoritesTitle)
        XCTAssertTrue(button.toolTip?.contains("12 plays") ?? false)
        XCTAssertTrue(button.accessibilityLabel()?.contains("12 plays") ?? false)
        XCTAssertGreaterThan(view.forgottenCard.frame.height, 0)
        XCTAssertLessThanOrEqual(view.forgottenCard.frame.maxX, view.document.bounds.maxX + 0.5)

        button.performClick(nil)
        XCTAssertEqual(view.selectedSeedID, "a")
        XCTAssertFalse(view.seedCard.isHidden)
        XCTAssertTrue(view.forgottenCard.isHidden)

        view.resetForReentry()
        view.layoutSubtreeIfNeeded()
        XCTAssertNil(view.selectedSeed)
        XCTAssertFalse(view.forgottenCard.isHidden)

        view.setSearchQuery("aurora")
        XCTAssertTrue(view.forgottenCard.isHidden)
        view.setSearchQuery("")
        XCTAssertFalse(view.forgottenCard.isHidden)
    }

    @MainActor
    func testInjectedDashboardEndDateAnchorsCutoffAndNotesLagWithoutDisk() throws {
        let archive = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "a", title: "Neon Harbor", artist: "Aurora Lane", neighbors: [
                DiscoveryNeighbor(id: "b", score: 0.8)
            ]),
            DiscoveryTrack(id: "b", title: "Paper Moons", artist: "Aurora Lane", neighbors: [])
        ])
        let songs = SongsArchive(schemaVersion: 1, through: "2024-03-15", songs: [
            SongRecord(id: "a", title: "Neon Harbor", artist: "Aurora Lane", months: [
                SongMonth(month: "2023-08", plays: 12, skips: 0, milliseconds: 60_000)
            ])
        ])
        // No snapshot path: the lag note can only come from the injected store cutoff.
        let view = DiscoveryView(
            snapshotPath: nil,
            dashboardEndDate: "2024-05-20",
            preloadedArchive: archive,
            hasPreloadedArchive: true,
            preloadedSongs: songs,
            hasPreloadedSongs: true
        )
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        XCTAssertTrue(view.forgottenSubtitleLabel.stringValue.contains("Mar 15, 2024"))
        XCTAssertTrue(view.forgottenSubtitleLabel.stringValue.contains("May 20, 2024"))
        XCTAssertTrue(view.forgottenSubtitleLabel.stringValue.localizedCaseInsensitiveContains("songs.json"))
        XCTAssertEqual(view.forgottenButtons.count, 1)

        let fallback = DiscoveryView(
            snapshotPath: nil,
            preloadedArchive: archive,
            hasPreloadedArchive: true,
            preloadedSongs: songs,
            hasPreloadedSongs: true
        )
        XCTAssertTrue(fallback.forgottenSubtitleLabel.stringValue.contains("Mar 15, 2024"))
        XCTAssertFalse(fallback.forgottenSubtitleLabel.stringValue.contains("May 20, 2024"))
        XCTAssertTrue(fallback.forgottenSubtitleLabel.stringValue.localizedCaseInsensitiveContains("songs.json cutoff"))
    }

    @MainActor
    func testForgottenFavoriteKeepsSummaryUntruncatedAtCompactWidth() throws {
        let longTitle = "A Very Long Forgotten Song Title That Should Truncate Gracefully Without Hiding The Play Summary"
        let longArtist = "An Equally Long Collaborating Artist Name"
        let archive = DiscoveryArchive(schemaVersion: 1, tracks: [
            DiscoveryTrack(id: "a", title: longTitle, artist: longArtist, neighbors: [
                DiscoveryNeighbor(id: "b", score: 0.9)
            ]),
            DiscoveryTrack(id: "b", title: "Companion", artist: "Artist", neighbors: [])
        ])
        let songs = SongsArchive(schemaVersion: 1, through: "2024-03-15", songs: [
            SongRecord(id: "a", title: longTitle, artist: longArtist, months: [
                SongMonth(month: "2023-08", plays: 123, skips: 0, milliseconds: 120_000)
            ])
        ])
        let view = DiscoveryView(
            snapshotPath: nil,
            preloadedArchive: archive,
            hasPreloadedArchive: true,
            preloadedSongs: songs,
            hasPreloadedSongs: true
        )
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 708, height: 660))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        view.document.layoutSubtreeIfNeeded()

        XCTAssertFalse(view.forgottenCard.isHidden)
        let button = try XCTUnwrap(view.forgottenButtons.first)
        let neededSummaryWidth = ceil(button.summaryLabel.attributedStringValue.size().width)
        XCTAssertGreaterThanOrEqual(button.summaryLabel.frame.width + 0.5, neededSummaryWidth)
        XCTAssertLessThanOrEqual(button.labelView.frame.maxX, button.summaryLabel.frame.minX)
        XCTAssertLessThanOrEqual(button.summaryLabel.frame.maxX, button.bounds.maxX + 0.5)
    }
}

private actor RetentionCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}

private func entryCount(_ object: Any, _ label: String) -> Int {
    Mirror(reflecting: object).children.first { $0.label == label }
        .map { Mirror(reflecting: $0.value).children.count } ?? -1
}

private func discoveryArchive(_ path: String?) -> DiscoveryArchive {
    DiscoveryArchive(schemaVersion: 1, tracks: [
        DiscoveryTrack(id: path ?? "nil", title: "Track", artist: "Artist", neighbors: [])
    ])
}
