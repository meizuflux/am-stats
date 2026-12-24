import XCTest
@testable import ListeningHistory

final class PerfPassRegressionTests: XCTestCase {
    private func withTemporaryJSON(_ contents: String, body: (String) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("perf-pass-test-\(UUID().uuidString).json")
        try Data(contents.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(url.path)
    }

    // MARK: - Single-pass dashboard loader error precedence

    func testLoaderPreservesErrorPrecedenceWhenRowsAreMalformed() throws {
        // Unsupported schema must win over malformed rows, as the header used to decode first.
        try withTemporaryJSON("""
        {"schemaVersion": 2, "endDate": "2024-03-15", "rows": "not-an-array"}
        """) { path in
            XCTAssertThrowsError(try ListeningDataLoader.load(atPath: path)) { error in
                guard case let ListeningDataLoader.LoadError.unsupportedSchema(_, found) = error else {
                    return XCTFail("Expected unsupportedSchema, got \(error)")
                }
                XCTAssertEqual(found, 2)
            }
            let msg = DashboardStore.load(path: path).loadError ?? ""
            XCTAssertTrue(msg.contains("schemaVersion 2"))
        }

        // Invalid endDate must win over malformed rows too.
        try withTemporaryJSON("""
        {"schemaVersion": 1, "endDate": "2024-02-30", "rows": [{"date": 1}]}
        """) { path in
            XCTAssertThrowsError(try ListeningDataLoader.load(atPath: path)) { error in
                guard case let ListeningDataLoader.LoadError.invalidEndDate(_, raw) = error else {
                    return XCTFail("Expected invalidEndDate, got \(error)")
                }
                XCTAssertEqual(raw, "2024-02-30")
            }
        }

        // A valid header followed by malformed rows is still invalidJSON.
        try withTemporaryJSON("""
        {"schemaVersion": 1, "endDate": "2024-03-15", "rows": [{"date": 1}]}
        """) { path in
            XCTAssertThrowsError(try ListeningDataLoader.load(atPath: path)) { error in
                guard case ListeningDataLoader.LoadError.invalidJSON = error else {
                    return XCTFail("Expected invalidJSON, got \(error)")
                }
            }
        }

        // Valid header and rows still produce the same document as direct decoding.
        let json = """
        {"schemaVersion": 1, "endDate": "2024-03-15", "rows": [
          {"date": "2024-03-15", "artist": "A", "genre": "G", "milliseconds": 120000},
          {"date": "2024-03-14", "artist": null, "genre": null, "milliseconds": 60000}
        ]}
        """
        try withTemporaryJSON(json) { path in
            let loaded = try ListeningDataLoader.load(atPath: path)
            let direct = try JSONDecoder().decode(DashboardDocument.self, from: Data(json.utf8))
            XCTAssertEqual(loaded.document, direct)
            XCTAssertEqual(loaded.endDate.isoString, "2024-03-15")
            XCTAssertEqual(loaded.url.path, path)
        }
    }

    func testLoaderMissingHeaderFieldsStillReportInvalidJSON() throws {
        try withTemporaryJSON("{\"endDate\": \"2024-03-15\", \"rows\": []}") { path in
            XCTAssertThrowsError(try ListeningDataLoader.load(atPath: path)) { error in
                guard case ListeningDataLoader.LoadError.invalidJSON = error else {
                    return XCTFail("Expected invalidJSON, got \(error)")
                }
            }
        }
        try withTemporaryJSON("{\"schemaVersion\": 1, \"rows\": []}") { path in
            XCTAssertThrowsError(try ListeningDataLoader.load(atPath: path)) { error in
                guard case ListeningDataLoader.LoadError.invalidJSON = error else {
                    return XCTFail("Expected invalidJSON, got \(error)")
                }
            }
        }
        try withTemporaryJSON("[]") { path in
            XCTAssertThrowsError(try ListeningDataLoader.load(atPath: path)) { error in
                guard case ListeningDataLoader.LoadError.invalidJSON = error else {
                    return XCTFail("Expected invalidJSON, got \(error)")
                }
            }
        }
    }

    // MARK: - Discovery matching and ordering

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

    // MARK: - Song explorer index ordering parity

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

    func testSongsNormalizationPreservesAlreadySortedMonths() throws {
        let json = """
        {"schemaVersion":1,"through":"2024-03-15","songs":[
          {"id":"a","title":"Sorted","artist":null,"months":[
            {"month":"2023-12","plays":1,"skips":0,"milliseconds":100},
            {"month":"2024-03","plays":2,"skips":0,"milliseconds":200}
          ]},
          {"id":"b","title":"Unsorted","artist":null,"months":[
            {"month":"2024-03","plays":2,"skips":0,"milliseconds":200},
            {"month":"2023-12","plays":1,"skips":0,"milliseconds":100}
          ]}
        ]}
        """
        let archive = try XCTUnwrap(SongsArchive.decode(Data(json.utf8)))
        XCTAssertEqual(archive.songs.map { $0.months.map(\.month) }, [
            ["2023-12", "2024-03"],
            ["2023-12", "2024-03"]
        ])
        XCTAssertEqual(archive.songs.map(\.totalPlays), [3, 3])
        XCTAssertEqual(archive.songs.map(\.totalMilliseconds), [300, 300])
    }
}
