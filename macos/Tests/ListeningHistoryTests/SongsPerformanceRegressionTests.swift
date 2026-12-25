import Foundation
import XCTest
@testable import ListeningHistory

/// Regression coverage for the sorted-path normalization optimization and
/// prepared-data ordering parity. Uses only synthetic fixtures.
final class SongsPerformanceRegressionTests: XCTestCase {
    private func makeSortedArchive() -> SongsArchive {
        var songs: [SongRecord] = []
        songs.reserveCapacity(60)
        for i in 0..<60 {
            let id = String(format: "song-%03d", i)
            let title: String
            if i % 11 == 0 {
                title = "Café \(String(format: "%02d", i))"
            } else if i % 7 == 0 {
                title = "The Same Title"
            } else {
                title = "Track \(String(format: "%02d", i))"
            }
            let artist: String? = i % 4 == 0 ? nil : "Artist \(String(format: "%02d", i % 13))"
            let months = (0..<(1 + i % 4)).map { index -> SongMonth in
                SongMonth(
                    month: String(format: "2024-%02d", index + 1),
                    plays: (i * 5 + index * 3) % 17,
                    skips: (i + index) % 5,
                    milliseconds: Int64(((i * 7 + index * 13) % 41) * 1_000)
                )
            }
            songs.append(SongRecord(id: id, title: title, artist: artist, months: months))
        }
        return SongsArchive(schemaVersion: 1, through: "2024-12-31", songs: songs)
    }

    private func referenceResults(_ songs: [SongRecord], query: String, sort: SongSort) -> [SongRecord] {
        let tokens = SongsPresentation.tokens(for: query)
        let matches: [SongRecord]
        if tokens.isEmpty {
            matches = songs
        } else {
            matches = songs.filter { song in
                let title = SongsPresentation.fold(song.title)
                let artist = song.displayArtist.map(SongsPresentation.fold) ?? ""
                return tokens.allSatisfy { title.contains($0) || artist.contains($0) }
            }
        }
        return SongsPresentation.sort(matches, by: sort)
    }

    private func normalized(
        songs: [SongRecord],
        schemaVersion: Int = 1,
        through: String = "2024-03-15"
    ) -> SongsArchive? {
        SongsArchive.normalized(SongsArchive(schemaVersion: schemaVersion, through: through, songs: songs))
    }

    func testNormalizedAlreadySortedPreservesRecordsMarksNormalizedAndMatchesPreparedReference() throws {
        let raw = makeSortedArchive()
        let normalized = try XCTUnwrap(SongsArchive.normalized(raw))
        XCTAssertEqual(normalized.schemaVersion, 1)
        XCTAssertEqual(normalized.through, raw.through)
        XCTAssertEqual(normalized.songs.map(\.id), raw.songs.map(\.id))
        XCTAssertEqual(normalized.songs.count, raw.songs.count)
        for (actual, original) in zip(normalized.songs, raw.songs) {
            XCTAssertEqual(actual.id, original.id)
            XCTAssertEqual(actual.title, original.title)
            XCTAssertEqual(actual.artist, original.artist)
            XCTAssertEqual(actual.months, original.months)
            XCTAssertEqual(actual.months.map(\.month), original.months.map(\.month).sorted())
            XCTAssertEqual(actual.totalPlays, original.months.reduce(0) { $0 + $1.plays })
            XCTAssertEqual(actual.totalSkips, original.months.reduce(0) { $0 + $1.skips })
            XCTAssertEqual(actual.totalMilliseconds, original.months.reduce(Int64(0)) { $0 + $1.milliseconds })
        }
        let mirror = Mirror(reflecting: normalized)
        XCTAssertEqual(mirror.children.first { $0.label == "isNormalized" }?.value as? Bool, true)
        XCTAssertEqual(SongsArchive.normalized(normalized)?.songs, normalized.songs)

        let prepared = try XCTUnwrap(SongExplorerPreparedData.build(from: raw))
        XCTAssertEqual(prepared.archive, normalized)
        let index = try XCTUnwrap(SongExplorerIndex.build(normalized.songs))
        for sort in SongSort.allCases {
            let expected = referenceResults(normalized.songs, query: "", sort: sort)
            XCTAssertEqual(prepared.results(query: "", sort: sort).map(\.id), expected.map(\.id))
            XCTAssertEqual(index.results(query: "", sort: sort).map(\.id), expected.map(\.id))
        }
    }

    func testNormalizedSortsUnsortedMonthsAndRecomputesTotals() throws {
        let unsortedMonths = [
            SongMonth(month: "2024-03", plays: 3, skips: 1, milliseconds: 300),
            SongMonth(month: "2023-12", plays: 5, skips: 0, milliseconds: 500),
            SongMonth(month: "2024-01", plays: 2, skips: 4, milliseconds: 200)
        ]
        let archive = SongsArchive(schemaVersion: 1, through: "2024-03-15", songs: [
            SongRecord(id: "a", title: "Unsorted", artist: "Band", months: unsortedMonths)
        ])
        let normalized = try XCTUnwrap(SongsArchive.normalized(archive))
        let song = try XCTUnwrap(normalized.songs.first)
        XCTAssertEqual(song.months.map(\.month), ["2023-12", "2024-01", "2024-03"])
        XCTAssertEqual(song.months.map(\.plays), [5, 2, 3])
        XCTAssertEqual(song.months.map(\.skips), [0, 4, 1])
        XCTAssertEqual(song.months.map(\.milliseconds), [500, 200, 300])
        XCTAssertEqual(song.totalPlays, 10)
        XCTAssertEqual(song.totalSkips, 5)
        XCTAssertEqual(song.totalMilliseconds, 1_000)
        XCTAssertEqual(song.monthsNewestFirst.map(\.month), ["2024-03", "2024-01", "2023-12"])
    }

    func testNormalizedRejectsInvalidContracts() {
        let validMonth = SongTestSupport.month("2024-03", plays: 1, ms: 1)
        let valid = SongTestSupport.song("a", "Valid", artist: "Artist", months: [validMonth])
        XCTAssertNotNil(normalized(songs: [valid]))
        XCTAssertEqual(normalized(songs: [])?.songs.count, 0)

        // Schema and through contracts.
        XCTAssertNil(normalized(songs: [valid], schemaVersion: 2))
        XCTAssertNil(normalized(songs: [valid], schemaVersion: 0))
        XCTAssertNil(normalized(songs: [valid], through: "2024-02-30"))
        XCTAssertNil(normalized(songs: [valid], through: "2024-3-15"))
        XCTAssertNil(normalized(songs: [valid], through: "1899-12-31"))
        XCTAssertNil(normalized(songs: [valid], through: "2101-01-01"))
        XCTAssertNil(normalized(songs: [valid], through: "not-a-date"))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-04", plays: 1, ms: 1)])]))
        XCTAssertNotNil(normalized(songs: [SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-03", plays: 1, ms: 1)])]))

        // Month format and range.
        for month in ["2024-13", "2024-00", "2024-3", "24-03", "2024-03-01", "2024-0a", "2024- 3", "+024-03", "2024-03 "] {
            XCTAssertNil(
                normalized(songs: [SongTestSupport.song("a", "Valid", months: [SongTestSupport.month(month, plays: 1, ms: 1)])]),
                "expected invalid month \(month)"
            )
        }

        // Negative counts and durations.
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-03", plays: -1, ms: 1)])]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-03", plays: 1, skips: -1, ms: 1)])]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "Valid", months: [SongTestSupport.month("2024-03", plays: 1, ms: -1)])]))

        // Blank, control-character, and duplicate text contracts.
        XCTAssertNil(normalized(songs: [SongTestSupport.song("", "Valid")]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song(" ", "Valid")]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("\u{00A0}", "Valid")]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a\u{0}", "Valid")]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a\n", "Valid")]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a\u{7F}", "Valid")]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "")]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "  ")]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "\u{00A0}")]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "Bad\u{1}Title")]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "Bad\u{7F}Title")]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "Bad\nTitle")]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "Valid", artist: "Bad\u{7}Artist")]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "Valid", artist: "Bad\nArtist")]))
        XCTAssertNotNil(normalized(songs: [SongTestSupport.song("a", "Valid", artist: "Good Artist")]))
        let emptyArtist = normalized(songs: [SongTestSupport.song("a", "Valid", artist: "", months: [validMonth])])
        XCTAssertNotNil(emptyArtist)
        XCTAssertNil(emptyArtist?.songs.first?.displayArtist)
        XCTAssertNil(normalized(songs: [
            SongTestSupport.song("a", "One"),
            SongTestSupport.song("a", "Two")
        ]))

        // Duplicate months are rejected in both sorted and unsorted orders.
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "Dup", months: [
            SongTestSupport.month("2024-03", plays: 1, ms: 1),
            SongTestSupport.month("2024-03", plays: 2, ms: 2)
        ])]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "Dup", months: [
            SongTestSupport.month("2024-03", plays: 1, ms: 1),
            SongTestSupport.month("2024-02", plays: 1, ms: 1),
            SongTestSupport.month("2024-03", plays: 2, ms: 2)
        ])]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "Dup", months: [
            SongTestSupport.month("2024-01", plays: 1, ms: 1),
            SongTestSupport.month("2024-03", plays: 1, ms: 1),
            SongTestSupport.month("2024-02", plays: 1, ms: 1),
            SongTestSupport.month("2024-01", plays: 1, ms: 1)
        ])]))

        // Overflowing totals are rejected while exact Int.max totals remain valid.
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "Overflow", months: [
            SongTestSupport.month("2024-01", plays: Int.max, ms: 1),
            SongTestSupport.month("2024-02", plays: Int.max, ms: 1)
        ])]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "Overflow", months: [
            SongTestSupport.month("2024-01", plays: 1, skips: Int.max, ms: 1),
            SongTestSupport.month("2024-02", plays: 1, skips: Int.max, ms: 1)
        ])]))
        XCTAssertNil(normalized(songs: [SongTestSupport.song("a", "Overflow", months: [
            SongTestSupport.month("2024-01", plays: 1, ms: Int64.max),
            SongTestSupport.month("2024-02", plays: 1, ms: 1)
        ])]))
        let maxTotals = normalized(songs: [SongTestSupport.song("a", "Max", months: [
            SongTestSupport.month("2024-01", plays: Int.max, skips: Int.max, ms: Int64.max)
        ])])
        XCTAssertEqual(maxTotals?.songs.first?.totalPlays, Int.max)
        XCTAssertEqual(maxTotals?.songs.first?.totalSkips, Int.max)
        XCTAssertEqual(maxTotals?.songs.first?.totalMilliseconds, Int64.max)
    }

    func testPreparedAndIndexResultsMatchReferenceForQueriesAndSorts() throws {
        let archive = makeSortedArchive()
        let normalized = try XCTUnwrap(SongsArchive.normalized(archive))
        let prepared = try XCTUnwrap(SongExplorerPreparedData.build(from: archive))
        let index = try XCTUnwrap(SongExplorerIndex.build(normalized.songs))
        let queries = [
            "", "   ", "cafe", "CAFÉ", "  Cafe   00 ",
            "the same", "artist 00", "artist 007", "track 01", "zzzz", "  the   artist  "
        ]

        let cafeIDs = prepared.results(query: "cafe", sort: .plays).map(\.id)
        XCTAssertFalse(cafeIDs.isEmpty)
        XCTAssertEqual(cafeIDs, prepared.results(query: "CAFÉ", sort: .plays).map(\.id))
        XCTAssertGreaterThan(prepared.results(query: "the same", sort: .plays).count, 1)
        XCTAssertTrue(prepared.results(query: "zzzz", sort: .plays).isEmpty)

        for sort in SongSort.allCases {
            for query in queries {
                let expected = referenceResults(normalized.songs, query: query, sort: sort)
                let actual = prepared.results(query: query, sort: sort)
                XCTAssertEqual(actual.map(\.id), expected.map(\.id), "prepared query=\(query) sort=\(sort)")
                XCTAssertEqual(actual, expected, "prepared query=\(query) sort=\(sort)")
                let indexed = index.results(query: query, sort: sort)
                XCTAssertEqual(indexed.map(\.id), expected.map(\.id), "index query=\(query) sort=\(sort)")
                XCTAssertEqual(indexed, expected, "index query=\(query) sort=\(sort)")
            }
        }
    }
}
