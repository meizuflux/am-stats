import AppKit
import DuckDB
import XCTest
@testable import ListeningHistory

enum SongTestSupport {
    static func song(_ id: String, _ title: String, artist: String? = "Artist",
                     months: [SongMonth] = [],
                     recordingKey: String? = nil,
                     isrc: String? = nil,
                     albumTitle: String? = nil,
                     genre: String? = nil,
                     durationMS: Int64? = nil,
                     catalogID: String? = nil,
                     identityStatus: String? = nil,
                     metadataSource: String? = nil,
                     memberIDs: [String]? = nil) -> SongRecord {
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
            metadataSource: metadataSource,
            memberIDs: memberIDs
        )
    }

    static func month(_ month: String, plays: Int, skips: Int = 0, ms: Int64) -> SongMonth {
        SongMonth(month: month, plays: plays, skips: skips, milliseconds: ms)
    }

    static func archive(count: Int = 150) -> SongsArchive {
        var songs: [SongRecord] = []
        for i in 0..<count {
            let number = String(format: "%03d", i)
            let artist: String? = i % 3 == 0 ? nil : "Artist \(number)"
            let months: [SongMonth]
            if i == count - 1 {
                months = [
                    month("2024-03", plays: 200, skips: 1, ms: 620_000),
                    month("2023-12", plays: 9, skips: 0, ms: 1_800_000)
                ]
            } else {
                months = [month("2024-02", plays: count - i, skips: i % 2, ms: Int64((count - i) * 1_000))]
            }
            songs.append(song("song-\(number)", "Track \(number)", artist: artist, months: months))
        }
        if count > 145 {
            songs[145] = song(
                "song-145", "Café Beyond", artist: "Hidden Ensemble",
                months: [month("2024-01", plays: 7, skips: 2, ms: 1_234_000)]
            )
        }
        return SongsArchive(schemaVersion: 2, through: "2024-03-15", songs: songs)
    }
}

final class SongsModelTests: XCTestCase {
    func testRowComparisonUsesSelectedMetricAndHandlesZero() {
        let a = SongTestSupport.song("a", "A", months: [SongTestSupport.month("2024-01", plays: 3, skips: 0, ms: 200)])
        let b = SongTestSupport.song("b", "B", months: [SongTestSupport.month("2024-02", plays: 6, skips: 0, ms: 800)])
        XCTAssertEqual(SongSort.plays.relativeValue(a, leader: b), 0.5)
        XCTAssertEqual(SongSort.time.relativeValue(a, leader: b), 0.25)
        XCTAssertEqual(SongSort.skips.relativeValue(a, leader: b), 0)
    }

    func testLoadsSongsFromDatabase() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("songs-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        let records = [SongTestSupport.song("s", "Sibling", months: [SongTestSupport.month("2024-03", plays: 1, ms: 100)])]
        try DuckDBTestFixture.writeDashboardDatabase(to: dbURL, endDate: "2024-03-15", rows: [], songs: (through: "2024-03-15", records: records))
        let loaded = try XCTUnwrap(SongsArchive.load(beside: dbURL.path))
        XCTAssertEqual(loaded.songs.map(\.title), ["Sibling"])
        XCTAssertNil(SongsArchive.load(beside: nil))
        XCTAssertNil(SongsArchive.load(beside: dir.appendingPathComponent("other.json").path))
    }

    func testRejectsInvalidSongContracts() {
        let valid = SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-03", plays: 1, ms: 1)])
        func norm(_ songs: [SongRecord], schema: Int = 2, through: String = "2024-03-15") -> SongsArchive? {
            SongsArchive.normalized(SongsArchive(schemaVersion: schema, through: through, songs: songs))
        }
        XCTAssertNil(norm([valid], schema: 1))
        XCTAssertNil(norm([valid], through: "2024-02-30"))
        XCTAssertNil(norm([SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-13", plays: 1, ms: 1)])]))
        XCTAssertNil(norm([SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-04", plays: 1, ms: 1)])]))
        XCTAssertNil(norm([SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-03", plays: -1, ms: 1)])]))
        XCTAssertNil(norm([SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-03", plays: 1, skips: -1, ms: 1)])]))
        XCTAssertNil(norm([SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-03", plays: 1, ms: -1)])]))
        XCTAssertNil(norm([SongTestSupport.song(" ", "Valid")]))
        XCTAssertNil(norm([SongTestSupport.song("a", "  ")]))
        // Control characters are rejected in ids, titles, and artists.
        XCTAssertNil(norm([SongTestSupport.song("a\u{0}", "Valid")]))
        XCTAssertNil(norm([SongTestSupport.song("a\n", "Valid")]))
        XCTAssertNil(norm([SongTestSupport.song("a", "Bad\u{1}Title")]))
        XCTAssertNil(norm([SongTestSupport.song("a", "Bad\u{7F}Title")]))
        XCTAssertNil(norm([SongTestSupport.song("a", "Valid", artist: "Bad\u{7}Artist")]))
        XCTAssertNotNil(norm([SongTestSupport.song("a", "Valid", artist: "Good Artist")]))
        XCTAssertNil(norm([
            SongTestSupport.song("a", "One"),
            SongTestSupport.song("a", "Two")
        ]))
        XCTAssertNil(norm([SongTestSupport.song("a", "Dup", months: [
            SongTestSupport.month("2024-03", plays: 1, ms: 1),
            SongTestSupport.month("2024-03", plays: 2, ms: 2)
        ])]))
        // Empty song lists are valid and carry no rows.
        XCTAssertEqual(norm([])?.songs.count, 0)
        // Nullable through is allowed for activity-only v2 archives.
        let activityOnly = SongsArchive(
            schemaVersion: 2,
            through: nil,
            songs: [SongTestSupport.song("track:1", "Activity Only", months: [SongTestSupport.month("2024-03", plays: 0, ms: 1200)])]
        )
        XCTAssertNotNil(SongsArchive.normalized(activityOnly))
    }

    func testHandoffContractFailsClosedWhenDatabaseUnreadableOrInvalid() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("handoff-closed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            ListeningDatabase.invalidateReadOnlyCache()
            try? FileManager.default.removeItem(at: dir)
        }
        let sibling = dir.appendingPathComponent("statistics.json")
        // Absent database beside standalone file does not contradict it.
        XCTAssertTrue(HandoffContract.throughCompatibleWithDashboard("2024-03-15", inDirectoryOf: sibling))
        // Corrupt/unreadable listening.duckdb must fail closed.
        let dbURL = dir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        try Data("not a duckdb file".utf8).write(to: dbURL)
        ListeningDatabase.invalidateReadOnlyCache()
        XCTAssertFalse(HandoffContract.throughCompatibleWithDashboard("2024-03-15", inDirectoryOf: sibling))
        // Valid v2 database enforces end-date bound.
        try DuckDBTestFixture.writeDashboardDatabase(
            to: dbURL,
            endDate: "2024-03-10",
            rows: [DashboardRow(date: "2024-03-10", artist: "Artist", genre: "Pop", milliseconds: 1_000)]
        )
        ListeningDatabase.invalidateReadOnlyCache()
        XCTAssertTrue(HandoffContract.throughCompatibleWithDashboard("2024-03-10", inDirectoryOf: sibling))
        XCTAssertFalse(HandoffContract.throughCompatibleWithDashboard("2024-03-15", inDirectoryOf: sibling))
    }

    func testSearchIndexReachesBeyondTop100AndMatchesArtistAndDiacritics() {
        let archive = try! XCTUnwrap(SongsArchive.normalized(SongTestSupport.archive()))
        let index = SongExplorerIndex(archive.songs)
        XCTAssertEqual(index.songs.count, 150)

        XCTAssertEqual(index.results(query: "cafe beyond", sort: .plays).map(\.id), ["song-145"])
        XCTAssertEqual(index.results(query: "hidden ensemble", sort: .plays).map(\.id), ["song-145"])
        XCTAssertEqual(index.results(query: "  CAFÉ   beyond ", sort: .plays).map(\.id), ["song-145"])
        XCTAssertTrue(index.results(query: "no such song", sort: .plays).isEmpty)
        XCTAssertEqual(index.results(query: "track 149", sort: .plays).map(\.id), ["song-149"])
        XCTAssertEqual(index.results(query: "track 120", sort: .plays).map(\.id), ["song-120"])
        XCTAssertEqual(index.results(query: "", sort: .plays).count, 150)
        // Canonical play order: song-149 has the most plays.
        XCTAssertEqual(index.results(query: "", sort: .plays).first?.id, "song-149")
    }

    func testSortOrdersByPlaysTimeAndSkipsDeterministically() throws {
        let songs = [
            SongTestSupport.song("a", "Beta", months: [
                SongTestSupport.month("2024-01", plays: 2, skips: 5, ms: 900)
            ]),
            SongTestSupport.song("b", "Alpha", months: [
                SongTestSupport.month("2024-02", plays: 4, skips: 1, ms: 400)
            ]),
            SongTestSupport.song("c", "Gamma", months: [
                SongTestSupport.month("2024-02", plays: 4, skips: 1, ms: 900)
            ])
        ]
        let index = SongExplorerIndex(songs)
        XCTAssertEqual(index.results(query: "", sort: .plays).map(\.id), ["c", "b", "a"])
        XCTAssertEqual(index.results(query: "", sort: .time).map(\.id), ["c", "a", "b"])
        XCTAssertEqual(index.results(query: "", sort: .skips).map(\.id), ["a", "c", "b"])
    }

    func testSongExplorerIndexOrderMatchesPresentationSortForTies() {
        func song(
            _ id: String,
            _ title: String,
            artist: String? = "Artist",
            plays: Int,
            skips: Int,
            ms: Int64
        ) -> SongRecord {
            SongRecord(
                id: id,
                title: title,
                artist: artist,
                months: [SongMonth(month: "2024-03", plays: plays, skips: skips, milliseconds: ms)]
            )
        }
        let songs = [
            song("a", "Alpha", artist: "Band", plays: 4, skips: 1, ms: 900),
            song("b", "alpha", artist: "band", plays: 4, skips: 1, ms: 900),
            song("c", "Beta", artist: "Band", plays: 4, skips: 2, ms: 900),
            song("d", "Beta", artist: "Other", plays: 4, skips: 1, ms: 900),
            song("e", "Gamma", artist: nil, plays: 5, skips: 1, ms: 100),
            song("f", "Delta", artist: "Band", plays: 3, skips: 3, ms: 2000),
            song("g", "Café", artist: "Band", plays: 4, skips: 1, ms: 1200)
        ]
        let index = SongExplorerIndex(songs)
        for sort in SongSort.allCases {
            XCTAssertEqual(
                index.results(query: "", sort: sort).map(\.id),
                SongsPresentation.sort(songs, by: sort).map(\.id),
                "Sort \(sort) must keep canonical presentation order"
            )
        }
    }


    func testConfirmedRecordingSpansCatalogIDsButRequiresConfirmation() {
        func track(_ id: String, status: String?) -> SongRecord {
            SongRecord(id: id, title: "Synthetic Song", artist: "Synthetic Artist",
                       months: [SongTestSupport.month("2025-01", plays: 3, ms: 1000)],
                       recordingKey: "USABC2300001", isrc: "USABC2300001",
                       albumTitle: "Synthetic Album", durationMS: 180000,
                       catalogID: id, identityStatus: status)
        }
        let grouped = SongRecord.groupedByRecording([
            track("1001", status: "confirmed"), track("1002", status: "confirmed"),
            track("1003", status: nil)
        ])
        XCTAssertEqual(grouped.map(\.memberIDs), [["1001", "1002"], ["1003"]])
        XCTAssertEqual(grouped.map(\.totalPlays), [6, 3])
    }

    func testGroupedByRecordingCoalescesOnlyConfirmedMatchingMetadata() {
        let first = SongTestSupport.song(
            "track-b", "Grouped Song", artist: "Artist A",
            months: [
                SongTestSupport.month("2024-03", plays: 3, skips: 1, ms: 300),
                SongTestSupport.month("2024-02", plays: 1, ms: 100)
            ],
            recordingKey: "isrc:us-s1z-24-00001", isrc: "US-S1Z-24-00001",
            albumTitle: "Grouped Album", genre: "Pop", durationMS: 180_000,
            catalogID: "123456", identityStatus: "confirmed", metadataSource: "metadata"
        )
        let rawISRCOnly = SongTestSupport.song(
            "raw-isrc", "Raw ISRC", artist: "Artist A",
            months: [SongTestSupport.month("2024-03", plays: 9, ms: 900)],
            isrc: "US-S1Z-24-00001"
        )
        let titleArtistOnly = SongTestSupport.song(
            "title-only", "Grouped Song", artist: "Artist A",
            months: [SongTestSupport.month("2024-03", plays: 8, ms: 800)]
        )
        let second = SongTestSupport.song(
            "track-a", "Grouped Song", artist: "Artist A",
            months: [SongTestSupport.month("2024-03", plays: 2, ms: 200)],
            recordingKey: "isrc:us-s1z-24-00001", isrc: "US-S1Z-24-00001",
            albumTitle: "Grouped Album", genre: "Pop", durationMS: 180_000,
            catalogID: "123456", identityStatus: "confirmed", metadataSource: "metadata"
        )
        let unconfirmed = SongTestSupport.song(
            "unconfirmed", "Grouped Song", artist: "Artist A",
            months: [SongTestSupport.month("2024-03", plays: 7, ms: 700)],
            recordingKey: "isrc:us-s1z-24-00001", identityStatus: "probable"
        )
        let conflict = SongTestSupport.song(
            "conflict", "Grouped Song", artist: "Artist A",
            months: [SongTestSupport.month("2024-03", plays: 5, ms: 500)],
            recordingKey: "isrc:us-s1z-24-00001", albumTitle: "Other Album",
            identityStatus: "confirmed"
        )
        let differentTitle = SongTestSupport.song(
            "different-title", "Other Song", artist: "Artist A",
            months: [SongTestSupport.month("2024-03", plays: 4, ms: 400)],
            recordingKey: "isrc:us-s1z-24-00001", identityStatus: "confirmed"
        )
        let raw = [first, rawISRCOnly, titleArtistOnly, second, unconfirmed, conflict, differentTitle]
        let archive = SongsArchive(schemaVersion: 2, through: "2024-03-15", songs: raw)
        let grouped = SongRecord.groupedByRecording(archive.songs)

        XCTAssertEqual(archive.songs.map(\.id), ["track-b", "raw-isrc", "title-only", "track-a", "unconfirmed", "conflict", "different-title"])
        XCTAssertEqual(grouped.map(\.id), ["track-a", "raw-isrc", "title-only", "unconfirmed", "conflict", "different-title"])
        let merged = grouped[0]
        XCTAssertEqual(merged.memberIDs, ["track-a", "track-b"])
        XCTAssertEqual(merged.totalPlays, 6)
        XCTAssertEqual(merged.totalSkips, 1)
        XCTAssertEqual(merged.totalMilliseconds, 600)
        XCTAssertEqual(merged.months.map(\.month), ["2024-02", "2024-03"])
        XCTAssertEqual(merged.months.map(\.plays), [1, 5])
        XCTAssertEqual(merged.recordingKey, "isrc:us-s1z-24-00001")
        XCTAssertEqual(merged.isrc, "US-S1Z-24-00001")
        XCTAssertEqual(merged.albumTitle, "Grouped Album")
        XCTAssertEqual(merged.genre, "Pop")
        XCTAssertEqual(merged.durationMS, 180_000)
        XCTAssertEqual(merged.catalogID, "123456")
        XCTAssertEqual(merged.identityStatus, "confirmed")
        XCTAssertEqual(merged.metadataSource, "metadata")
    }

    func testGroupedByRecordingCountsDistinctIDsOnceAndRejectsOverflow() {
        let duplicateOne = SongTestSupport.song(
            "dup-a", "Duplicate", artist: "Artist A",
            months: [SongTestSupport.month("2024-03", plays: 2, ms: 20)],
            recordingKey: "isrc:dup", identityStatus: "confirmed"
        )
        let duplicateTwo = SongTestSupport.song(
            "dup-a", "Duplicate", artist: "Artist A",
            months: [SongTestSupport.month("2024-03", plays: 2, ms: 20)],
            recordingKey: "isrc:dup", identityStatus: "confirmed"
        )
        let duplicateB = SongTestSupport.song(
            "dup-b", "Duplicate", artist: "Artist A",
            months: [SongTestSupport.month("2024-03", plays: 3, ms: 30)],
            recordingKey: "isrc:dup", identityStatus: "confirmed"
        )
        let duplicateGroup = SongRecord.groupedByRecording([duplicateOne, duplicateTwo, duplicateB])
        XCTAssertEqual(duplicateGroup.count, 1)
        XCTAssertEqual(duplicateGroup[0].memberIDs, ["dup-a", "dup-b"])
        XCTAssertEqual(duplicateGroup[0].totalPlays, 5)
        XCTAssertEqual(duplicateGroup[0].totalMilliseconds, 50)

        let high = SongTestSupport.song(
            "overflow-a", "Overflow", artist: "Artist A",
            months: [SongTestSupport.month("2024-03", plays: Int.max, ms: 10)],
            recordingKey: "isrc:overflow", identityStatus: "confirmed"
        )
        let one = SongTestSupport.song(
            "overflow-b", "Overflow", artist: "Artist A",
            months: [SongTestSupport.month("2024-03", plays: 1, ms: 10)],
            recordingKey: "isrc:overflow", identityStatus: "confirmed"
        )
        let overflow = SongRecord.groupedByRecording([high, one])
        XCTAssertEqual(overflow.count, 2)
        XCTAssertEqual(overflow.map(\.totalPlays), [Int.max, 1])
        XCTAssertEqual(overflow.map(\.memberIDs), [["overflow-a"], ["overflow-b"]])
    }

    func testSongRecordMetadataCodableNormalizationAndReplacingMonths() throws {
        let original = SongTestSupport.song(
            "s1", "Title", artist: "Artist",
            months: [SongTestSupport.month("2024-03", plays: 2, ms: 200)],
            recordingKey: "isrc:meta", isrc: "US-S1Z-24-00001",
            albumTitle: "Album", genre: "Pop", durationMS: 180_000,
            catalogID: "123", identityStatus: "confirmed", metadataSource: "metadata",
            memberIDs: ["z", "s1", "s1"]
        )
        XCTAssertEqual(original.memberIDs, ["s1", "z"])
        XCTAssertEqual(SongTestSupport.song("default-id", "Default", months: []).memberIDs, ["default-id"])

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SongRecord.self, from: data)
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.recordingKey, "isrc:meta")
        XCTAssertEqual(decoded.isrc, "US-S1Z-24-00001")
        XCTAssertEqual(decoded.albumTitle, "Album")
        XCTAssertEqual(decoded.genre, "Pop")
        XCTAssertEqual(decoded.durationMS, 180_000)
        XCTAssertEqual(decoded.catalogID, "123")
        XCTAssertEqual(decoded.identityStatus, "confirmed")
        XCTAssertEqual(decoded.metadataSource, "metadata")
        XCTAssertEqual(decoded.memberIDs, ["s1", "z"])

        let replaced = original.replacingMonths([SongTestSupport.month("2024-01", plays: 4, skips: 1, ms: 400)])
        XCTAssertEqual(replaced.id, "s1")
        XCTAssertEqual(replaced.title, "Title")
        XCTAssertEqual(replaced.artist, "Artist")
        XCTAssertEqual(replaced.totalPlays, 4)
        XCTAssertEqual(replaced.totalSkips, 1)
        XCTAssertEqual(replaced.totalMilliseconds, 400)
        XCTAssertEqual(replaced.recordingKey, "isrc:meta")
        XCTAssertEqual(replaced.isrc, "US-S1Z-24-00001")
        XCTAssertEqual(replaced.albumTitle, "Album")
        XCTAssertEqual(replaced.genre, "Pop")
        XCTAssertEqual(replaced.durationMS, 180_000)
        XCTAssertEqual(replaced.catalogID, "123")
        XCTAssertEqual(replaced.identityStatus, "confirmed")
        XCTAssertEqual(replaced.metadataSource, "metadata")
        XCTAssertEqual(replaced.memberIDs, ["s1", "z"])

        let unsorted = SongTestSupport.song(
            "s2", "Unsorted", artist: "Artist",
            months: [
                SongTestSupport.month("2024-03", plays: 1, ms: 100),
                SongTestSupport.month("2024-02", plays: 2, ms: 200)
            ],
            recordingKey: "isrc:norm", isrc: "US-S1Z-24-00002",
            albumTitle: "Norm Album", genre: "Rock", durationMS: 90_000,
            catalogID: "456", identityStatus: "confirmed", metadataSource: "metadata",
            memberIDs: ["s2", "s1"]
        )
        let archive = try XCTUnwrap(SongsArchive.normalized(
            SongsArchive(schemaVersion: 2, through: "2024-03-15", songs: [unsorted])
        ))
        let normalized = archive.songs[0]
        XCTAssertEqual(normalized.months.map(\.month), ["2024-02", "2024-03"])
        XCTAssertEqual(normalized.recordingKey, "isrc:norm")
        XCTAssertEqual(normalized.isrc, "US-S1Z-24-00002")
        XCTAssertEqual(normalized.albumTitle, "Norm Album")
        XCTAssertEqual(normalized.genre, "Rock")
        XCTAssertEqual(normalized.durationMS, 90_000)
        XCTAssertEqual(normalized.catalogID, "456")
        XCTAssertEqual(normalized.identityStatus, "confirmed")
        XCTAssertEqual(normalized.metadataSource, "metadata")
        XCTAssertEqual(normalized.memberIDs, ["s1", "s2"])

        let negativeDuration = SongTestSupport.song(
            "s3", "Negative", artist: "Artist",
            months: [SongTestSupport.month("2024-03", plays: 1, ms: 1)],
            durationMS: -1
        )
        XCTAssertNil(SongsArchive.normalized(
            SongsArchive(schemaVersion: 2, through: "2024-03-15", songs: [negativeDuration])
        ))
    }

    func testSongsNormalizationPreservesAlreadySortedMonths() throws {
        let sorted = SongTestSupport.song("a", "Sorted", artist: nil, months: [
            SongTestSupport.month("2023-12", plays: 1, ms: 100),
            SongTestSupport.month("2024-03", plays: 2, ms: 200)
        ])
        let unsorted = SongTestSupport.song("b", "Unsorted", artist: nil, months: [
            SongTestSupport.month("2024-03", plays: 2, ms: 200),
            SongTestSupport.month("2023-12", plays: 1, ms: 100)
        ])
        let archive = try XCTUnwrap(SongsArchive.normalized(
            SongsArchive(schemaVersion: 2, through: "2024-03-15", songs: [sorted, unsorted])
        ))
        XCTAssertEqual(archive.songs.map { $0.months.map(\.month) }, [
            ["2023-12", "2024-03"],
            ["2023-12", "2024-03"]
        ])
        XCTAssertEqual(archive.songs.map(\.totalPlays), [3, 3])
        XCTAssertEqual(archive.songs.map(\.totalMilliseconds), [300, 300])
    }
}

final class SongExplorerViewTests: XCTestCase {
    @MainActor
    func testSearchableBeyondTop100InOwnSongsDestination() throws {
        let view = SongsView(archive: SongTestSupport.archive(), sourcePath: "/tmp/dashboard.json")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.explorer.displayedSongs.count, 150)
        XCTAssertEqual(view.explorer.sourceLabel.stringValue, "Through Mar 15, 2024")

        view.explorer.setSearchQuery("hidden ensemble")
        XCTAssertEqual(view.explorer.displayedSongs.map(\.id), ["song-145"])
        XCTAssertNil(view.explorer.detailView.superview)
    }

    @MainActor
    func testGroupedRecordingExplorerUsesGroupedCountSearchAndMemberSelection() throws {
        let archive = SongsArchive(schemaVersion: 2, through: "2024-03-15", songs: [
            SongTestSupport.song(
                "track-b", "Grouped Song", artist: "Artist A",
                months: [SongTestSupport.month("2024-03", plays: 3, ms: 300)],
                recordingKey: "isrc:explorer-group", albumTitle: "Grouped Album",
                identityStatus: "confirmed", metadataSource: "metadata"
            ),
            SongTestSupport.song(
                "track-a", "Grouped Song", artist: "Artist A",
                months: [SongTestSupport.month("2024-03", plays: 2, ms: 200)],
                recordingKey: "isrc:explorer-group", albumTitle: "Grouped Album",
                identityStatus: "confirmed", metadataSource: "metadata"
            )
        ])
        let view = SongsView(archive: archive, sourcePath: "/tmp/dashboard.json")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()

        XCTAssertEqual(archive.songs.map(\.id), ["track-b", "track-a"])
        XCTAssertEqual(view.explorer.displayedSongs.count, 1)
        XCTAssertEqual(view.explorer.displayedSongs.first?.id, "track-a")
        XCTAssertEqual(view.explorer.displayedSongs.first?.memberIDs, ["track-a", "track-b"])
        XCTAssertEqual(view.explorer.displayedSongs.first?.totalPlays, 5)
        XCTAssertEqual(view.explorer.countLabel.stringValue, "1 song")

        view.explorer.setSearchQuery("grouped artist")
        XCTAssertEqual(view.explorer.displayedSongs.map(\.id), ["track-a"])
        view.explorer.setSearchQuery("")
        XCTAssertEqual(view.explorer.displayedSongs.count, 1)

        view.select(songID: "track-b")
        XCTAssertEqual(view.explorer.selectedSongID, "track-a")

        var opened: MusicRoute?
        view.onOpenSongDetail = { route, _ in opened = route }
        view.openSelectedSongHistory(view.explorer.displayedSongs.first)
        XCTAssertEqual(opened, .song(recordingID: nil, trackID: nil, id: "track-a", title: "Grouped Song", artist: "Artist A"))
    }

    @MainActor
    func testSongsSelectEntryPointPreservesIdentityAndHandlesAbsentIDs() throws {
        let archive = SongTestSupport.archive()
        let view = SongsView(archive: archive, sourcePath: "/tmp/dashboard.json")
        let explorer = view.explorer
        XCTAssertNil(explorer.selectedSongID)

        view.select(songID: "song-145", query: "hidden ensemble")
        XCTAssertEqual(explorer.query, "hidden ensemble")
        XCTAssertEqual(explorer.displayedSongs.map(\.id), ["song-145"])
        XCTAssertEqual(explorer.selectedSongID, "song-145")
        XCTAssertEqual(explorer.searchField.stringValue, "hidden ensemble")

        // A query that would hide the exact song is cleared so identity is kept.
        explorer.setSearchQuery("track 001")
        XCTAssertEqual(explorer.selectedSongID, "song-001")
        view.select(songID: "song-145", query: "track 001")
        XCTAssertEqual(explorer.query, "")
        XCTAssertEqual(explorer.selectedSongID, "song-145")
        XCTAssertEqual(explorer.displayedSongs.count, 150)
        XCTAssertEqual(explorer.searchField.stringValue, "")

        // Nil/missing IDs fall back to the supplied query without selecting a bogus ID.
        view.select(songID: nil, query: "hidden ensemble")
        XCTAssertEqual(explorer.query, "hidden ensemble")
        XCTAssertEqual(explorer.displayedSongs.map(\.id), ["song-145"])
        XCTAssertEqual(explorer.selectedSongID, "song-145")

        // Selecting an exact song clears an empty-result query and restores the list.
        explorer.setSearchQuery("no such match")
        XCTAssertTrue(explorer.displayedSongs.isEmpty)
        XCTAssertFalse(explorer.listEmptyLabel.isHidden)
        view.select(songID: "song-145", query: "no such match")
        XCTAssertEqual(explorer.query, "")
        XCTAssertEqual(explorer.selectedSongID, "song-145")
        XCTAssertTrue(explorer.listEmptyLabel.isHidden)
        XCTAssertEqual(explorer.searchField.stringValue, "")

        view.select(songID: "missing-song", query: "track 001")
        XCTAssertEqual(explorer.query, "track 001")
        XCTAssertEqual(explorer.displayedSongs.map(\.id), ["song-001"])
        XCTAssertEqual(explorer.selectedSongID, "song-001")

        // Absent IDs with no query leave the current search and selection untouched.
        view.select(songID: "missing-song")
        explorer.selectSong(id: "missing-song")
        XCTAssertEqual(explorer.query, "track 001")
        XCTAssertEqual(explorer.selectedSongID, "song-001")

        view.select(songID: "song-001")
        XCTAssertEqual(explorer.selectedSongID, "song-001")

        // No loaded archive is a safe no-op.
        let missing = SongsView(archive: nil, sourcePath: nil)
        missing.select(songID: "song-145", query: "hidden ensemble")
        XCTAssertNil(missing.explorer.selectedSongID)
        XCTAssertEqual(missing.explorer.query, "")
    }

    @MainActor
    func testSongsSectionNavigationUsesDedicatedViewAndCachesIt() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("songs-section-nav-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        let archive = SongTestSupport.archive(count: 10)
        let doc = try JSONDecoder().decode(
            DashboardDocument.self,
            from: Data(contentsOf: InsightTestSupport.dashboardJSONFixtureURL)
        )
        try DuckDBTestFixture.writeDashboardDatabase(
            to: dbURL,
            endDate: doc.endDate,
            rows: doc.rows,
            songs: (through: try XCTUnwrap(archive.through), records: archive.songs)
        )
        let store = DashboardStore.load(path: dbURL.path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        let nav = controller.navigation
        content.layoutSubtreeIfNeeded()

        nav.select(.songs)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .songs)
        XCTAssertEqual(nav.currentSection, .songs)
        let songsView = try XCTUnwrap(controller.songsView)
        XCTAssertFalse(songsView.scrollView.isHidden)
        if songsView.explorer.archive == nil {
            let loaded = expectation(description: "songs archive loaded")
            let previous = songsView.explorer.onArchiveUpdated
            songsView.explorer.onArchiveUpdated = { archive in
                previous?(archive)
                if archive != nil { loaded.fulfill() }
            }
            await fulfillment(of: [loaded], timeout: 3)
        }
        XCTAssertEqual(songsView.explorer.displayedSongs.count, 10)

        nav.select(.overview)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(songsView.scrollView.isHidden || songsView.superview?.isHidden == true)
        nav.select(.songs)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(controller.songsView === songsView, "Songs destination should be cached across section switches")
    }

    @MainActor
    func testSearchClearButtonAndEscapeRestoreSongs() throws {
        let view = SongExplorerView(archive: SongTestSupport.archive(), sourcePath: nil)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1080, height: 700))
        defer { window.close() }
        view.searchField.stringValue = "cafe"
        view.searchField.sendAction(view.searchField.action, to: view.searchField.target)
        XCTAssertEqual(view.displayedSongs.map(\.id), ["song-145"])
        view.searchField.stringValue = "   "
        view.searchField.sendAction(view.searchField.action, to: view.searchField.target)
        XCTAssertEqual(view.query, "")
        XCTAssertEqual(view.displayedSongs.count, 150)

        view.setSearchQuery("cafe")
        let editor = NSTextView()
        XCTAssertTrue(view.control(view.searchField, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(view.query, "")
        XCTAssertFalse(view.control(view.searchField, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    }

    @MainActor
    func testControlTextChangeDebouncesSearchAndImmediatePathsStaySynchronous() async throws {
        let view = SongExplorerView(archive: SongTestSupport.archive(), sourcePath: nil)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1080, height: 700))
        defer { window.close() }
        func notifyTextChanged() {
            view.controlTextDidChange(
                Notification(name: NSControl.textDidChangeNotification, object: view.searchField)
            )
        }

        // Keystrokes are debounced: neither keystroke refreshes immediately.
        view.searchField.stringValue = "cafe"
        notifyTextChanged()
        XCTAssertEqual(view.query, "")
        XCTAssertEqual(view.displayedSongs.count, 150)
        view.searchField.stringValue = "track 001"
        notifyTextChanged()
        XCTAssertEqual(view.query, "")

        // Only the final coalesced text applies once the interval elapses.
        for _ in 0..<100 where view.query != "track 001" {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(view.query, "track 001")
        XCTAssertEqual(view.displayedSongs.map(\.id), ["song-001"])

        // An immediate sort change flushes the pending keystroke synchronously.
        view.searchField.stringValue = "cafe"
        notifyTextChanged()
        XCTAssertEqual(view.query, "track 001")
        view.setSort(.time)
        XCTAssertEqual(view.query, "cafe")
        XCTAssertEqual(view.displayedSongs.map(\.id), ["song-145"])

        // The searchChanged action core remains synchronous.
        view.searchField.stringValue = "track 002"
        view.searchChanged(view.searchField)
        XCTAssertEqual(view.query, "track 002")
        XCTAssertEqual(view.displayedSongs.map(\.id), ["song-002"])
    }

    @MainActor
    func testAsyncMissingSongsNeverSticksSpinningAndEmptySongsCompletesCleanly() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("songs-missing-async-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        let dashboard = dbURL.path

        let missingView = SongExplorerView(prepared: nil, sourcePath: dashboard, loadAsync: true)
        XCTAssertFalse(missingView.isLoading, "Missing listening.duckdb must show empty state immediately without spinning")
        XCTAssertEqual(missingView.emptyStateTitleLabel.stringValue, "Song history not found")

        // Empty songs table completes cleanly with 0 songs and no stuck spinner.
        try DuckDBTestFixture.writeDashboardDatabase(to: dbURL, endDate: "2024-03-15", rows: [], songs: (through: "2024-03-15", records: []))
        let emptyView = SongExplorerView(prepared: nil, sourcePath: dashboard, loadAsync: true)
        let (window, _) = InsightTestSupport.host(emptyView, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        if emptyView.isLoading || emptyView.archive == nil {
            let loaded = expectation(description: "empty songs archive loaded")
            emptyView.onArchiveUpdated = { archive in
                if archive != nil { loaded.fulfill() }
            }
            await fulfillment(of: [loaded], timeout: 3)
        }
        XCTAssertFalse(emptyView.isLoading)
        XCTAssertEqual(emptyView.displayedSongs.count, 0)
        XCTAssertEqual(emptyView.countLabel.stringValue, "0 songs")
        XCTAssertEqual(emptyView.listEmptyLabel.stringValue, "No songs recorded yet.")
    }

    func testAsyncPreparedLoadCachesReusesAndSupportsCancellation() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("songs-async-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sample = SongTestSupport.archive(count: 10)
        let sampleThrough = try XCTUnwrap(sample.through)
        let dbURL = dir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        try DuckDBTestFixture.writeDashboardDatabase(to: dbURL, endDate: sampleThrough, rows: [], songs: (through: sampleThrough, records: sample.songs))
        let dashboard = dbURL.path

        await SongExplorerLoadCache.shared.clear()

        let coldStart = CFAbsoluteTimeGetCurrent()
        let first = await SongsArchive.loadPrepared(beside: dashboard)
        let coldMs = (CFAbsoluteTimeGetCurrent() - coldStart) * 1000
        guard case let .loaded(data1) = first else {
            return XCTFail("Expected loaded result on cold async load")
        }
        XCTAssertEqual(data1.archive.songs.count, 10)
        XCTAssertEqual(data1.results(query: "", sort: .plays).count, 10)

        let warmStart = CFAbsoluteTimeGetCurrent()
        let second = await SongsArchive.loadPrepared(beside: dashboard)
        let warmMs = (CFAbsoluteTimeGetCurrent() - warmStart) * 1000
        guard case let .loaded(data2) = second else {
            return XCTFail("Expected cached loaded result on second async load")
        }
        XCTAssertEqual(data2.archive.songs.count, 10)
        XCTAssertLessThan(warmMs, max(10, coldMs), "Expected cache reuse (\(warmMs)ms) faster than cold load (\(coldMs)ms)")

        // Cancellation returns cleanly without throwing or caching partial state.
        let gate = AsyncTestGate()
        gate.arm()
        let cancelledTask = Task { () -> SongExplorerLoadResult in
            await gate.wait()
            await SongExplorerLoadCache.shared.clear()
            return await SongsArchive.loadPrepared(beside: dashboard)
        }
        cancelledTask.cancel()
        gate.release()
        let cancelled = await cancelledTask.value
        guard case .cancelled = cancelled else {
            return XCTFail("Expected cancelled result, got \(cancelled)")
        }
        let countAfterCancel = await SongExplorerLoadCache.shared.cachedEntryCount
        XCTAssertEqual(countAfterCancel, 0, "cancelled load must not populate the cache")
    }

    @MainActor
    func testAsyncSongExplorerViewLoadsOffMainAndAppliesPreparedData() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("songs-view-async-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = SongTestSupport.archive(count: 10)
        let archiveThrough = try XCTUnwrap(archive.through)
        let dbURL = dir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        try DuckDBTestFixture.writeDashboardDatabase(to: dbURL, endDate: archiveThrough, rows: [], songs: (through: archiveThrough, records: archive.songs))
        let dashboard = dbURL.path

        let view = SongExplorerView(prepared: nil, sourcePath: dashboard, loadAsync: true)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }

        if view.displayedSongs.isEmpty {
            let loaded = expectation(description: "songs archive loaded")
            view.onArchiveUpdated = { archive in
                if archive != nil { loaded.fulfill() }
            }
            await fulfillment(of: [loaded], timeout: 3)
        }
        XCTAssertFalse(view.isLoading)
        XCTAssertEqual(view.displayedSongs.count, 10)
        XCTAssertNotNil(view.detailView.song)
    }
}


final class EmbeddedSongExplorerHost: NSView {
    let scrollView = NSScrollView()
    let document = FlippedView()
    let explorer: SongExplorerView

    init(archive: SongsArchive, sourcePath: String) {
        explorer = SongExplorerView(archive: archive, sourcePath: sourcePath)
        super.init(frame: .zero)
        addSubview(scrollView)
        scrollView.documentView = document
        document.addSubview(explorer)
        for view in [scrollView, document, explorer] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        let clip = scrollView.contentView
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.widthAnchor.constraint(equalTo: clip.widthAnchor),
            explorer.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 28),
            explorer.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -28),
            explorer.topAnchor.constraint(equalTo: document.topAnchor, constant: 60),
            explorer.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -28)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
