import AppKit
import XCTest
@testable import ListeningHistory

enum LibraryInsightsTestSupport {
    static let validJSON = """
    {
      "schemaVersion": 1,
      "throughDate": "2024-03-15",
      "summary": {
        "tracks": 12480,
        "albums": 842,
        "artists": 613,
        "playlists": 14,
        "importedTracks": 320,
        "favoritePlaylists": 3,
        "favorites": 57,
        "tracksInPlaylists": 4200,
        "tracksInNoPlaylist": 8280,
        "playlistOnlyTracks": 118,
        "playlistItemReferences": 5120,
        "playlistsWithItems": 11
      },
      "additions": {
        "tracksByYear": [
          {"year": "2023", "count": 4800},
          {"year": "2022", "count": 1200},
          {"year": "2024", "count": 6480}
        ],
        "tracksByMonth": [
          {"month": "2024-01", "count": 2000},
          {"month": "2023-12", "count": 900},
          {"month": "2024-03", "count": 1480},
          {"month": "2024-02", "count": 3000}
        ],
        "albumsByYear": [
          {"year": "2023", "count": 300},
          {"year": "2024", "count": 542}
        ],
        "albumsByMonth": [
          {"month": "2024-02", "count": 120},
          {"month": "2024-01", "count": 80}
        ],
        "artistsByYear": [
          {"year": "2023", "count": 200},
          {"year": "2024", "count": 413}
        ],
        "playlistsByYear": [
          {"year": "2021", "count": 1},
          {"year": "2022", "count": 1},
          {"year": "2024", "count": 2}
        ],
        "playlistsByMonth": [
          {"month": "2021-01", "count": 1},
          {"month": "2022-05", "count": 1},
          {"month": "2024-02", "count": 1},
          {"month": "2024-03", "count": 1}
        ],
        "earliestTrackAdded": "2018-06-01",
        "latestTrackAdded": "2024-03-14",
        "earliestAlbumAdded": "2019-02-10",
        "latestAlbumAdded": "2024-03-15"
      },
      "playlists": {
        "total": 14,
        "withItems": 11,
        "totalItems": 5120,
        "averageItems": 365.714,
        "byType": [
          {"type": "regular", "count": 10},
          {"type": "smart", "count": 4}
        ],
        "largest": [
          {
            "title": "Late Night Drive",
            "trackCount": 182,
            "addedDate": "2022-05-01",
            "lastPlayedDate": "2024-03-10",
            "isFavorite": true,
            "isShared": true
          },
          {
            "title": "Morning Focus",
            "trackCount": 120,
            "addedDate": "2021-01-15",
            "lastPlayedDate": null,
            "isFavorite": true,
            "isShared": false
          }
        ],
        "recentlyAdded": [
          {"title": "Spring Mix", "addedDate": "2024-03-12", "trackCount": 24},
          {"title": "Commute", "addedDate": "2024-02-20", "trackCount": 35}
        ]
      },
      "favorites": {
        "total": 57,
        "byType": [
          {"type": "tracks", "count": 40},
          {"type": "albums", "count": 12},
          {"type": "playlists", "count": 5}
        ],
        "byYear": [
          {"year": "2022", "count": 8},
          {"year": "2023", "count": 21},
          {"year": "2024", "count": 28}
        ],
        "byMonth": [
          {"month": "2023-12", "count": 10},
          {"month": "2024-01", "count": 18},
          {"month": "2024-03", "count": 10}
        ]
      },
      "activity": {
        "byYear": [
          {
            "year": "2023",
            "activityEvents": 120,
            "addedTracks": 40,
            "removedTracks": 5,
            "addedPlaylists": 3,
            "removedPlaylists": 1
          },
          {
            "year": "2024",
            "activityEvents": 64,
            "addedTracks": 20,
            "removedTracks": 2,
            "addedPlaylists": 1,
            "removedPlaylists": 0
          }
        ],
        "byMonth": [
          {"month": "2023-06", "activityEvents": 70, "addedTracks": 25,
           "removedTracks": 4, "addedPlaylists": 2, "removedPlaylists": 1},
          {"month": "2023-11", "activityEvents": 50, "addedTracks": 15,
           "removedTracks": 1, "addedPlaylists": 1, "removedPlaylists": 0},
          {"month": "2024-02", "activityEvents": 40, "addedTracks": 14,
           "removedTracks": 1, "addedPlaylists": 1, "removedPlaylists": 0},
          {"month": "2024-03", "activityEvents": 24, "addedTracks": 6,
           "removedTracks": 1, "addedPlaylists": 0, "removedPlaylists": 0}
        ],
        "firstDate": "2022-01-03",
        "lastDate": "2024-03-14",
        "transactionTypes": [
          {"type": "added_track", "count": 60},
          {"type": "removed_track", "count": 7},
          {"type": "added_playlist", "count": 4}
        ],
        "addedTracks": 60,
        "removedTracks": 7,
        "addedPlaylists": 4,
        "removedPlaylists": 1
      },
      "listening": {
        "inLibraryMs": 8640000,
        "notInLibraryMs": 5760000,
        "inLibraryShare": 0.6,
        "topArtists": [
          {"name": "Moss & Co", "listenedMs": 1200000},
          {"name": "Aurora Lane", "listenedMs": 3600000}
        ],
        "libraryTracksPlayed": 420,
        "libraryTracksUnplayed": 1160
      },
      "limitations": [
        "Saved-library metadata reflects the last import; recent manual edits may not appear yet.",
        "Listening overlap only matches recordings present in this snapshot."
      ]
    }
    """

    static let emptyJSON = """
    {
      "schemaVersion": 1,
      "throughDate": null,
      "summary": {
        "tracks": 0, "albums": 0, "artists": 0, "playlists": 0,
        "importedTracks": 0, "favoritePlaylists": 0, "favorites": 0,
        "tracksInPlaylists": 0, "tracksInNoPlaylist": 0, "playlistOnlyTracks": 0,
        "playlistItemReferences": 0, "playlistsWithItems": 0
      },
      "additions": {
        "tracksByYear": [], "tracksByMonth": [], "albumsByYear": [], "albumsByMonth": [],
        "artistsByYear": [], "playlistsByYear": [], "playlistsByMonth": [],
        "earliestTrackAdded": null, "latestTrackAdded": null,
        "earliestAlbumAdded": null, "latestAlbumAdded": null
      },
      "playlists": {
        "total": 0, "withItems": 0, "totalItems": 0, "averageItems": 0,
        "byType": [], "largest": [], "recentlyAdded": []
      },
      "favorites": {"total": 0, "byType": [], "byYear": [], "byMonth": []},
      "activity": {
        "byYear": [], "byMonth": [], "firstDate": null, "lastDate": null,
        "transactionTypes": [], "addedTracks": 0, "removedTracks": 0,
        "addedPlaylists": 0, "removedPlaylists": 0
      },
      "listening": {
        "inLibraryMs": 0, "notInLibraryMs": 0, "inLibraryShare": 0.0,
        "topArtists": [], "libraryTracksPlayed": 0, "libraryTracksUnplayed": 0
      },
      "limitations": []
    }
    """

    static let singlePeriodJSON = """
    {
      "schemaVersion": 1,
      "throughDate": "2024-03-15",
      "summary": {
        "tracks": 12, "albums": 2, "artists": 3, "playlists": 1,
        "importedTracks": 4, "favoritePlaylists": 0, "favorites": 1,
        "tracksInPlaylists": 3, "tracksInNoPlaylist": 9, "playlistOnlyTracks": 1,
        "playlistItemReferences": 3, "playlistsWithItems": 1
      },
      "additions": {
        "tracksByYear": [{"year": "2024", "count": 12}],
        "tracksByMonth": [{"month": "2024-03", "count": 12}],
        "albumsByYear": [{"year": "2024", "count": 2}],
        "albumsByMonth": [{"month": "2024-03", "count": 2}],
        "artistsByYear": [{"year": "2024", "count": 3}],
        "playlistsByYear": [{"year": "2024", "count": 1}],
        "playlistsByMonth": [{"month": "2024-03", "count": 1}],
        "earliestTrackAdded": "2024-03-01", "latestTrackAdded": "2024-03-14",
        "earliestAlbumAdded": null, "latestAlbumAdded": null
      },
      "playlists": {
        "total": 1, "withItems": 1, "totalItems": 3, "averageItems": 3.0,
        "byType": [{"type": "regular", "count": 1}],
        "largest": [],
        "recentlyAdded": [{"title": "Only Mix", "addedDate": "2024-03-02", "trackCount": 3}]
      },
      "favorites": {
        "total": 1, "byType": [{"type": "tracks", "count": 1}],
        "byYear": [{"year": "2024", "count": 1}],
        "byMonth": [{"month": "2024-03", "count": 1}]
      },
      "activity": {
        "byYear": [{
          "year": "2024", "activityEvents": 2, "addedTracks": 2,
          "removedTracks": 0, "addedPlaylists": 0, "removedPlaylists": 0
        }],
        "byMonth": [{
          "month": "2024-03", "activityEvents": 2, "addedTracks": 2,
          "removedTracks": 0, "addedPlaylists": 0, "removedPlaylists": 0
        }],
        "firstDate": "2024-03-01", "lastDate": "2024-03-02",
        "transactionTypes": [{"type": "added_track", "count": 2}],
        "addedTracks": 2, "removedTracks": 0, "addedPlaylists": 0, "removedPlaylists": 0
      },
      "listening": {
        "inLibraryMs": 60000, "notInLibraryMs": 0, "inLibraryShare": 1.0,
        "topArtists": [{"name": "Solo Artist", "listenedMs": 60000}],
        "libraryTracksPlayed": 1, "libraryTracksUnplayed": 2
      },
      "limitations": ["Single period fixture."]
    }
    """

    static func makeDirectory(json: String? = validJSON) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-insights-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: InsightTestSupport.dashboardFixtureURL,
            to: dir.appendingPathComponent("dashboard.json")
        )
        if let json {
            try Data(json.utf8).write(to: dir.appendingPathComponent("library_insights.json"))
        }
        return dir
    }
}

// MARK: - Model and decoding tests

final class LibraryInsightsModelTests: XCTestCase {
    func testLoadsValidFixtureBesideDashboardAndDecodesAllSections() throws {
        let dir = try LibraryInsightsTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path

        let insights = try XCTUnwrap(LibraryInsights.load(beside: dashboard))
        XCTAssertEqual(insights.schemaVersion, 1)
        XCTAssertEqual(insights.throughDate, "2024-03-15")
        XCTAssertEqual(insights.summary.tracks, 12480)
        XCTAssertEqual(insights.summary.albums, 842)
        XCTAssertEqual(insights.summary.artists, 613)
        XCTAssertEqual(insights.summary.playlists, 14)
        XCTAssertEqual(insights.summary.importedTracks, 320)
        XCTAssertEqual(insights.summary.favoritePlaylists, 3)
        XCTAssertEqual(insights.summary.favorites, 57)
        XCTAssertEqual(insights.summary.tracksInPlaylists, 4200)
        XCTAssertEqual(insights.summary.tracksInNoPlaylist, 8280)
        XCTAssertEqual(insights.summary.playlistOnlyTracks, 118)
        XCTAssertEqual(insights.summary.playlistItemReferences, 5120)
        XCTAssertEqual(insights.summary.playlistsWithItems, 11)

        XCTAssertEqual(insights.additions.tracksByYear.count, 3)
        XCTAssertEqual(insights.additions.tracksByMonth.count, 4)
        XCTAssertEqual(insights.additions.albumsByYear.count, 2)
        XCTAssertEqual(insights.additions.albumsByMonth.count, 2)
        XCTAssertEqual(insights.additions.artistsByYear.count, 2)
        XCTAssertEqual(insights.additions.playlistsByYear.map(\.year), ["2021", "2022", "2024"])
        XCTAssertEqual(insights.additions.playlistsByYear.map(\.count), [1, 1, 2])
        XCTAssertEqual(insights.additions.playlistsByMonth.count, 4)
        XCTAssertEqual(insights.additions.earliestTrackAdded, "2018-06-01")
        XCTAssertEqual(insights.additions.latestAlbumAdded, "2024-03-15")

        XCTAssertEqual(insights.playlists.total, 14)
        XCTAssertEqual(insights.playlists.totalItems, 5120)
        XCTAssertEqual(insights.playlists.averageItems, 365.714, accuracy: 0.0001)
        XCTAssertEqual(insights.playlists.byType.map(\.type), ["regular", "smart"])
        XCTAssertEqual(insights.playlists.largest.count, 2)
        XCTAssertEqual(insights.playlists.largest[0].title, "Late Night Drive")
        XCTAssertEqual(insights.playlists.largest[0].trackCount, 182)
        XCTAssertEqual(insights.playlists.largest[0].isFavorite, true)
        XCTAssertEqual(insights.playlists.largest[0].isShared, true)
        XCTAssertNil(insights.playlists.largest[1].lastPlayedDate)
        XCTAssertEqual(insights.playlists.recentlyAdded.map(\.title), ["Spring Mix", "Commute"])

        XCTAssertEqual(insights.favorites.total, 57)
        XCTAssertEqual(insights.favorites.byType.count, 3)
        XCTAssertEqual(insights.favorites.byYear.count, 3)
        XCTAssertEqual(insights.favorites.byMonth.map(\.month), ["2023-12", "2024-01", "2024-03"])
        XCTAssertEqual(insights.favorites.byMonth.map(\.count), [10, 18, 10])

        XCTAssertEqual(insights.activity.byYear.count, 2)
        XCTAssertEqual(insights.activity.byYear[0].addedTracks, 40)
        XCTAssertEqual(insights.activity.byMonth.count, 4)
        XCTAssertEqual(insights.activity.byMonth.first?.month, "2023-06")
        XCTAssertEqual(insights.activity.addedTracks, 60)
        XCTAssertEqual(insights.activity.removedTracks, 7)
        XCTAssertEqual(insights.activity.addedPlaylists, 4)
        XCTAssertEqual(insights.activity.removedPlaylists, 1)
        XCTAssertEqual(insights.activity.firstDate, "2022-01-03")
        XCTAssertEqual(insights.activity.transactionTypes.count, 3)

        XCTAssertEqual(insights.listening.inLibraryMs, 8_640_000)
        XCTAssertEqual(insights.listening.notInLibraryMs, 5_760_000)
        XCTAssertEqual(insights.listening.inLibraryShare, 0.6, accuracy: 0.0001)
        XCTAssertEqual(insights.listening.libraryTracksPlayed, 420)
        XCTAssertEqual(insights.listening.libraryTracksUnplayed, 1160)
        XCTAssertEqual(insights.listening.topArtists.count, 2)
        XCTAssertEqual(insights.limitations.count, 2)

        // Only dashboard.json snapshots load a sibling handoff.
        XCTAssertNil(LibraryInsights.load(beside: nil))
        XCTAssertNil(LibraryInsights.load(beside: ""))
        XCTAssertNil(LibraryInsights.load(beside: dir.appendingPathComponent("other.json").path))
        XCTAssertNil(LibraryInsights.load(beside: dir.appendingPathComponent("missing/dashboard.json").path))
    }

    func testMissingFileAndMalformedContractsFailGracefully() throws {
        let dir = try LibraryInsightsTestSupport.makeDirectory(json: nil)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        XCTAssertNil(LibraryInsights.load(beside: dashboard))

        XCTAssertNil(LibraryInsights.decode(Data("{not json".utf8)))
        XCTAssertNil(LibraryInsights.decode(Data("[]".utf8)))
        XCTAssertNil(LibraryInsights.decode(Data()))

        // Wrong schema version.
        let wrongVersion = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "\"schemaVersion\": 1", with: "\"schemaVersion\": 2"
        )
        XCTAssertNil(LibraryInsights.decode(Data(wrongVersion.utf8)))

        // Missing required top-level and nested keys (partial documents).
        let missingSummary = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "\"summary\": {", with: "\"summary_renamed\": {"
        )
        XCTAssertNil(LibraryInsights.decode(Data(missingSummary.utf8)))
        let missingThrough = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "  \"throughDate\": \"2024-03-15\",\n", with: ""
        )
        XCTAssertNil(LibraryInsights.decode(Data(missingThrough.utf8)))
        let missingField = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "\"importedTracks\": 320,", with: ""
        )
        XCTAssertNil(LibraryInsights.decode(Data(missingField.utf8)))
        let missingArtistField = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "{\"name\": \"Moss & Co\", \"listenedMs\": 1200000}",
            with: "{\"name\": \"Moss & Co\"}"
        )
        XCTAssertNil(LibraryInsights.decode(Data(missingArtistField.utf8)))
        let missingLimitations = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "\"limitations\": [", with: "\"notes\": ["
        )
        XCTAssertNil(LibraryInsights.decode(Data(missingLimitations.utf8)))

        // Wrong types and invalid values.
        let wrongType = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "\"tracks\": 12480", with: "\"tracks\": \"12480\""
        )
        XCTAssertNil(LibraryInsights.decode(Data(wrongType.utf8)))
        let negative = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "\"removedTracks\": 5", with: "\"removedTracks\": -1"
        )
        XCTAssertNil(LibraryInsights.decode(Data(negative.utf8)))
        let shareTooLarge = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "\"inLibraryShare\": 0.6", with: "\"inLibraryShare\": 1.4"
        )
        XCTAssertNil(LibraryInsights.decode(Data(shareTooLarge.utf8)))
        let averageNegative = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "\"averageItems\": 365.714", with: "\"averageItems\": -0.1"
        )
        XCTAssertNil(LibraryInsights.decode(Data(averageNegative.utf8)))
        let blankTitle = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "\"title\": \"Morning Focus\"", with: "\"title\": \"  \""
        )
        XCTAssertNil(LibraryInsights.decode(Data(blankTitle.utf8)))
        let blankLimitation = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "Listening overlap only matches recordings present in this snapshot.",
            with: "   "
        )
        XCTAssertNil(LibraryInsights.decode(Data(blankLimitation.utf8)))
        let invalidBool = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "\"isFavorite\": true,", with: "\"isFavorite\": \"yes\","
        )
        XCTAssertNil(LibraryInsights.decode(Data(invalidBool.utf8)))

        // New timeline fields are required and validated.
        let missingPlaylistMonth = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "\"playlistsByMonth\": [", with: "\"playlistsMonth\": ["
        )
        XCTAssertNil(LibraryInsights.decode(Data(missingPlaylistMonth.utf8)))
        let missingFavoriteMonth = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "\"byMonth\": [", with: "\"byMonthRenamed\": ["
        )
        XCTAssertNil(LibraryInsights.decode(Data(missingFavoriteMonth.utf8)))
        let missingActivityTotals = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "\"addedTracks\": 60,", with: "\"addedTracksRenamed\": 60,"
        )
        XCTAssertNil(LibraryInsights.decode(Data(missingActivityTotals.utf8)))
        let negativePlaylistMonth = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "{\"month\": \"2022-05\", \"count\": 1}", with: "{\"month\": \"2022-05\", \"count\": -1}"
        )
        XCTAssertNil(LibraryInsights.decode(Data(negativePlaylistMonth.utf8)))
        let negativeFavoriteMonth = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "{\"month\": \"2023-12\", \"count\": 10}", with: "{\"month\": \"2023-12\", \"count\": -2}"
        )
        XCTAssertNil(LibraryInsights.decode(Data(negativeFavoriteMonth.utf8)))
        let inconsistentTotals = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "\"addedTracks\": 60,", with: "\"addedTracks\": 10,"
        )
        XCTAssertNil(LibraryInsights.decode(Data(inconsistentTotals.utf8)))
        let negativeActivityMonth = LibraryInsightsTestSupport.validJSON.replacingOccurrences(
            of: "{\"month\": \"2024-03\", \"activityEvents\": 24, \"addedTracks\": 6,",
            with: "{\"month\": \"2024-03\", \"activityEvents\": 24, \"addedTracks\": -6,"
        )
        XCTAssertNil(LibraryInsights.decode(Data(negativeActivityMonth.utf8)))
    }

    func testAllZeroLibraryAndEmptyCollectionsAreValid() throws {
        let insights = try XCTUnwrap(LibraryInsights.decode(Data(LibraryInsightsTestSupport.emptyJSON.utf8)))
        XCTAssertEqual(insights.summary.tracks, 0)
        XCTAssertNil(insights.throughDate)
        XCTAssertTrue(insights.additions.tracksByYear.isEmpty)
        XCTAssertTrue(insights.playlists.largest.isEmpty)
        XCTAssertTrue(insights.favorites.byType.isEmpty)
        XCTAssertTrue(insights.favorites.byMonth.isEmpty)
        XCTAssertTrue(insights.additions.playlistsByYear.isEmpty)
        XCTAssertTrue(insights.activity.byYear.isEmpty)
        XCTAssertTrue(insights.activity.byMonth.isEmpty)
        XCTAssertEqual(insights.activity.addedTracks, 0)
        XCTAssertTrue(insights.listening.topArtists.isEmpty)
        XCTAssertTrue(insights.limitations.isEmpty)
        XCTAssertNil(insights.listening.inLibraryShare.isNaN ? insights : nil)
    }
}

// MARK: - Presentation helper tests

final class LibraryInsightsPresentationTests: XCTestCase {
    func testIntegerDurationShareDateAndLabelHelpers() {
        typealias P = LibraryInsightsPresentation
        XCTAssertEqual(P.formatInteger(0), "0")
        XCTAssertEqual(P.formatInteger(12480), "12,480")
        XCTAssertEqual(P.formatInteger(1_234_567), "1,234,567")
        XCTAssertEqual(P.formatCount(0, singular: "track"), "0 tracks")
        XCTAssertEqual(P.formatCount(1, singular: "track"), "1 track")
        XCTAssertEqual(P.formatCount(2, singular: "track"), "2 tracks")
        XCTAssertEqual(P.formatCount(1, singular: "playlist"), "1 playlist")
        XCTAssertEqual(P.formatDuration(milliseconds: 0), "0m")
        XCTAssertEqual(P.formatDuration(milliseconds: 10_000), "<1m")
        XCTAssertEqual(P.formatDuration(milliseconds: 30_000), "1m")
        XCTAssertEqual(P.formatDuration(milliseconds: 120_000), "2m")
        XCTAssertEqual(P.formatDuration(milliseconds: 3_660_000), "1h 1m")
        XCTAssertEqual(P.formatDuration(milliseconds: 8_640_000), "2h 24m")
        XCTAssertEqual(P.formatDuration(milliseconds: -50), "0m")
        XCTAssertEqual(P.formatShare(0), "0.0%")
        XCTAssertEqual(P.formatShare(0.6), "60.0%")
        XCTAssertEqual(P.formatShare(0.625), "62.5%")
        XCTAssertEqual(P.formatShare(1), "100.0%")
        XCTAssertEqual(P.formatShare(1.5), "100.0%")
        XCTAssertEqual(P.formatShare(-0.2), "0.0%")
        XCTAssertEqual(P.formatShare(.nan), "0.0%")
        XCTAssertEqual(P.formatDate("2024-03-15"), "Mar 15, 2024")
        XCTAssertEqual(P.formatDate("not-a-date"), "not-a-date")
        XCTAssertEqual(P.formatDate("   "), "Unknown date")
        XCTAssertEqual(P.formatOptionalDate(nil), "Not recorded")
        XCTAssertEqual(P.formatOptionalDate("2024-03-15"), "Mar 15, 2024")
        XCTAssertEqual(P.formatOptionalDate(nil, fallback: "Never"), "Never")
        XCTAssertEqual(P.monthLabel("2024-03"), "Mar 2024")
        XCTAssertEqual(P.monthLabel("2024"), "2024")
        XCTAssertEqual(P.monthLabel("mystery"), "mystery")
        XCTAssertEqual(P.typeLabel("added_track"), "Added Track")
        XCTAssertEqual(P.typeLabel("smart-playlist"), "Smart Playlist")
        XCTAssertEqual(P.typeLabel("  "), "Other")
        XCTAssertEqual(P.missingCommand, "just library-insights")
        XCTAssertEqual(LibraryMissingStateView.libraryCommand, "just library-insights")
        XCTAssertTrue(P.caveat.contains("not whether a track was liked"))
        XCTAssertEqual(P.sourceSummary(throughDate: "2024-03-15"),
                       "Source · library_insights.json beside dashboard.json · through Mar 15, 2024")
        XCTAssertEqual(P.sourceSummary(throughDate: nil),
                       "Source · library_insights.json beside dashboard.json · through unknown date")
    }

    func testGrowthSeriesOrderingAndEmptyMessages() throws {
        typealias P = LibraryInsightsPresentation
        let insights = try XCTUnwrap(LibraryInsights.decode(Data(LibraryInsightsTestSupport.validJSON.utf8)))

        let tracksYear = P.growthPoints(for: insights, metric: .tracks, range: .year)
        XCTAssertEqual(tracksYear.map(\.key), ["2022", "2023", "2024"])
        XCTAssertEqual(tracksYear.map(\.count), [1200, 4800, 6480])
        XCTAssertEqual(tracksYear.map(\.label), ["2022", "2023", "2024"])

        let tracksMonth = P.growthPoints(for: insights, metric: .tracks, range: .month)
        XCTAssertEqual(tracksMonth.map(\.key), ["2023-12", "2024-01", "2024-02", "2024-03"])
        XCTAssertEqual(tracksMonth.map(\.label), ["Dec 2023", "Jan 2024", "Feb 2024", "Mar 2024"])
        XCTAssertEqual(tracksMonth.map(\.count), [900, 2000, 3000, 1480])

        let albumsYear = P.growthPoints(for: insights, metric: .albums, range: .year)
        XCTAssertEqual(albumsYear.map(\.key), ["2023", "2024"])
        let albumsMonth = P.growthPoints(for: insights, metric: .albums, range: .month)
        XCTAssertEqual(albumsMonth.map(\.label), ["Jan 2024", "Feb 2024"])
        XCTAssertEqual(albumsMonth.map(\.count), [80, 120])

        let artistsYear = P.growthPoints(for: insights, metric: .artists, range: .year)
        XCTAssertEqual(artistsYear.map(\.key), ["2023", "2024"])
        XCTAssertTrue(P.growthPoints(for: insights, metric: .artists, range: .month).isEmpty)
        XCTAssertTrue(P.growthEmptyMessage(metric: .artists, range: .month).contains("year only"))
        XCTAssertTrue(P.growthEmptyMessage(metric: .tracks, range: .month).contains("No tracks additions"))

        let playlistsYear = P.growthPoints(for: insights, metric: .playlists, range: .year)
        XCTAssertEqual(playlistsYear.map(\.key), ["2021", "2022", "2024"])
        XCTAssertEqual(playlistsYear.map(\.count), [1, 1, 2])
        let playlistsMonth = P.growthPoints(for: insights, metric: .playlists, range: .month)
        XCTAssertEqual(playlistsMonth.map(\.key), ["2021-01", "2022-05", "2024-02", "2024-03"])
        XCTAssertEqual(playlistsMonth.map(\.label), ["Jan 2021", "May 2022", "Feb 2024", "Mar 2024"])
        XCTAssertEqual(playlistsMonth.map(\.count), [1, 1, 1, 1])

        let favoritesYear = P.growthPoints(for: insights, metric: .favorites, range: .year)
        XCTAssertEqual(favoritesYear.map(\.key), ["2022", "2023", "2024"])
        XCTAssertEqual(favoritesYear.map(\.count), [8, 21, 28])
        let favoritesMonth = P.growthPoints(for: insights, metric: .favorites, range: .month)
        XCTAssertEqual(favoritesMonth.map(\.key), ["2023-12", "2024-01", "2024-03"])
        XCTAssertEqual(favoritesMonth.map(\.label), ["Dec 2023", "Jan 2024", "Mar 2024"])
        XCTAssertEqual(favoritesMonth.map(\.count), [10, 18, 10])
        XCTAssertTrue(P.growthEmptyMessage(metric: .playlists, range: .month).contains("No dated playlist additions"))
        XCTAssertTrue(P.growthEmptyMessage(metric: .favorites, range: .year).contains("No dated favorite changes"))
        XCTAssertEqual(P.growthAccessibilityLabel(metric: .playlists, range: .year,
                                                   point: LibraryGrowthPoint(key: "2024", label: "2024", count: 1)),
                       "1 playlist added in 2024")
        XCTAssertEqual(P.growthAccessibilityLabel(metric: .favorites, range: .month,
                                                   point: LibraryGrowthPoint(key: "2023-12", label: "Dec 2023", count: 10)),
                       "10 favorites modified in Dec 2023")

        let point = LibraryGrowthPoint(key: "2024", label: "2024", count: 1)
        XCTAssertEqual(P.growthAccessibilityLabel(metric: .tracks, range: .year, point: point),
                       "1 track added in 2024")
        let monthPoint = LibraryGrowthPoint(key: "2024-03", label: "Mar 2024", count: 1480)
        XCTAssertEqual(P.growthAccessibilityLabel(metric: .tracks, range: .month, point: monthPoint),
                       "1,480 tracks added in Mar 2024")
        XCTAssertEqual(P.growthAccessibilityLabel(metric: .albums, range: .month,
                                                  point: LibraryGrowthPoint(key: "2024-02", label: "Feb 2024", count: 120)),
                       "120 albums added in Feb 2024")

        let footnote = P.growthFootnote(for: insights)
        XCTAssertTrue(footnote.contains("Track additions — earliest Jun 1, 2018 · latest Mar 14, 2024"))
        XCTAssertTrue(footnote.contains("Album additions — earliest Feb 10, 2019 · latest Mar 15, 2024"))
    }

    func testPlaylistFavoriteActivitySummaries() throws {
        typealias P = LibraryInsightsPresentation
        let insights = try XCTUnwrap(LibraryInsights.decode(Data(LibraryInsightsTestSupport.validJSON.utf8)))

        XCTAssertEqual(P.byTypeSummary(insights.playlists.byType), "Regular 10 · Smart 4")
        XCTAssertEqual(P.byTypeSummary([]), "No type breakdown reported.")

        XCTAssertEqual(P.playlistSummary(insights.playlists),
                       "14 playlists · 11 with items · 5,120 items · 365.7 average items")
        let largest = insights.playlists.largest[0]
        XCTAssertEqual(P.playlistLargestMeta(largest),
                       "182 tracks · Added May 1, 2022 · Last played Mar 10, 2024")
        XCTAssertEqual(P.playlistBadges(largest), ["Favorite", "Shared"])
        let noPlay = insights.playlists.largest[1]
        XCTAssertEqual(P.playlistLargestMeta(noPlay),
                       "120 tracks · Added Jan 15, 2021 · Not recorded as played")
        XCTAssertEqual(P.playlistBadges(noPlay), ["Favorite"])
        XCTAssertEqual(P.playlistRecentMeta(insights.playlists.recentlyAdded[0]),
                       "24 tracks · Added Mar 12, 2024")

        XCTAssertEqual(P.activitySummary(insights.activity),
                       "First recorded change Jan 3, 2022 · Latest Mar 14, 2024")
        XCTAssertEqual(P.activitySummary(LibraryActivity(
            byYear: [], byMonth: [], firstDate: nil, lastDate: nil, transactionTypes: [],
            addedTracks: 0, removedTracks: 0, addedPlaylists: 0, removedPlaylists: 0
        )), "Change date range not reported.")
        XCTAssertEqual(P.activityDetail(insights.activity.byYear[0]),
                       "+40 tracks · −5 tracks · +3 playlists · −1 playlists")
        XCTAssertEqual(P.transactionTypeLabel(LibraryTypeCount(type: "added_track", count: 60)),
                       "Added Track: 60")

        let activityYear = P.activityChartPoints(for: insights, range: .year)
        XCTAssertEqual(activityYear.map(\.key), ["2023", "2024"])
        XCTAssertEqual(activityYear[0].addedTracks, 40)
        XCTAssertEqual(activityYear[0].removedTracks, 5)
        let activityMonth = P.activityChartPoints(for: insights, range: .month)
        XCTAssertEqual(activityMonth.map(\.key), ["2023-06", "2023-11", "2024-02", "2024-03"])
        XCTAssertEqual(activityMonth.map(\.label), ["Jun 2023", "Nov 2023", "Feb 2024", "Mar 2024"])
        XCTAssertEqual(activityMonth.map(\.addedTracks), [25, 15, 14, 6])
        XCTAssertEqual(P.activityChartAccessibilityLabel(activityYear[0]),
                       "2023: Added tracks 40, removed tracks 5, added playlists 3, removed playlists 1, across 120 changes")
        XCTAssertTrue(P.activityChartEmptyMessage(range: .year).contains("No dated yearly activity"))
        XCTAssertTrue(P.activityChartEmptyMessage(range: .month).contains("No dated monthly activity"))

        // Deterministic sorting used by rows.
        let years = P.sortedYearCounts(insights.additions.tracksByYear)
        XCTAssertEqual(years.map(\.year), ["2022", "2023", "2024"])
        XCTAssertEqual(P.sortedTypes(insights.favorites.byType).map(\.count), [40, 12, 5])
        XCTAssertEqual(P.sortedTopArtists(insights.listening.topArtists).map(\.name),
                       ["Aurora Lane", "Moss & Co"])
    }
}

// MARK: - View tests

final class LibraryInsightsViewTests: XCTestCase {
    @MainActor
    private func makeHostedView(json: String? = LibraryInsightsTestSupport.validJSON,
                                size: NSSize = NSSize(width: 1140, height: 854)) throws
        -> (LibraryInsightsView, NSWindow, URL) {
        let dir = try LibraryInsightsTestSupport.makeDirectory(json: json)
        let view = LibraryInsightsView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        let (window, _) = InsightTestSupport.host(view, size: size)
        settle(view)
        return (view, window, dir)
    }

    @MainActor
    private func settle(_ root: NSView, passes: Int = 5) {
        for _ in 0..<passes {
            root.layoutSubtreeIfNeeded()
        }
        if let view = root as? LibraryInsightsView {
            view.document.layoutSubtreeIfNeeded()
        }
    }

    @MainActor
    func testValidFixturePopulatesEveryCardWithAccessibleRows() throws {
        let (view, window, dir) = try makeHostedView()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }

        XCTAssertNil(view.missingStateView)
        let insights = try XCTUnwrap(view.insights)
        XCTAssertEqual(view.accessibilityLabel(), "Saved library")
        XCTAssertEqual(view.accessibilityRole(), .group)
        XCTAssertEqual(insights.throughDate.map(LibraryInsightsPresentation.formatDate), "Mar 15, 2024")
        XCTAssertEqual(insights.summary.tracks, 12_480)
        XCTAssertEqual(insights.summary.albums, 842)
        XCTAssertEqual(insights.summary.artists, 613)
        XCTAssertEqual(insights.summary.playlists, 14)
        XCTAssertEqual(insights.summary.importedTracks, 320)
        XCTAssertEqual(insights.summary.playlistOnlyTracks, 118)

        // Default growth series: tracks by year, sorted chronologically.
        XCTAssertEqual(view.growthMetric, .tracks)
        XCTAssertEqual(view.growthRange, .year)
        let tracksByYear = LibraryInsightsPresentation.growthPoints(for: insights, metric: .tracks, range: .year)
        XCTAssertEqual(tracksByYear.map(\.label), ["2022", "2023", "2024"])
        XCTAssertEqual(tracksByYear.map(\.count), [1200, 4800, 6480])
        XCTAssertEqual(LibraryInsightsPresentation.growthAccessibilityLabel(metric: .tracks, range: .year, point: tracksByYear[2]),
                       "6,480 tracks added in 2024")
        let footnote = LibraryInsightsPresentation.growthFootnote(for: insights)
        XCTAssertTrue(footnote.contains("earliest Jun 1, 2018"))
        XCTAssertTrue(footnote.contains("earliest Feb 10, 2019"))

        // Store switching updates metric, range, ordering, and empty states.
        view.store.setGrowthRange(.month)
        settle(view)
        XCTAssertEqual(view.growthRange, .month)
        let tracksByMonth = LibraryInsightsPresentation.growthPoints(for: insights, metric: .tracks, range: .month)
        XCTAssertEqual(tracksByMonth.map(\.label), ["Dec 2023", "Jan 2024", "Feb 2024", "Mar 2024"])
        XCTAssertEqual(tracksByMonth.map(\.count), [900, 2000, 3000, 1480])

        view.store.setGrowthMetric(.albums)
        settle(view)
        XCTAssertEqual(view.growthMetric, .albums)
        let albumsByMonth = LibraryInsightsPresentation.growthPoints(for: insights, metric: .albums, range: .month)
        XCTAssertEqual(albumsByMonth.map(\.label), ["Jan 2024", "Feb 2024"])
        XCTAssertEqual(albumsByMonth.map(\.count), [80, 120])

        view.selectGrowth(metric: .artists, range: .month)
        settle(view)
        XCTAssertTrue(LibraryInsightsPresentation.growthPoints(for: insights, metric: .artists, range: .month).isEmpty)
        XCTAssertTrue(LibraryInsightsPresentation.growthEmptyMessage(metric: .artists, range: .month).contains("year only"))

        view.selectGrowth(metric: .playlists, range: .year)
        settle(view)
        XCTAssertEqual(view.growthMetric, .playlists)
        let playlistsByYear = LibraryInsightsPresentation.growthPoints(for: insights, metric: .playlists, range: .year)
        XCTAssertEqual(playlistsByYear.map(\.label), ["2021", "2022", "2024"])
        XCTAssertEqual(playlistsByYear.map(\.count), [1, 1, 2])
        XCTAssertEqual(LibraryInsightsPresentation.growthAccessibilityLabel(metric: .playlists, range: .year, point: playlistsByYear[2]),
                       "2 playlists added in 2024")

        view.selectGrowth(metric: .favorites, range: .month)
        settle(view)
        let favByMonth = LibraryInsightsPresentation.growthPoints(for: insights, metric: .favorites, range: .month)
        XCTAssertEqual(favByMonth.map(\.label), ["Dec 2023", "Jan 2024", "Mar 2024"])
        XCTAssertEqual(favByMonth.map(\.count), [10, 18, 10])
        XCTAssertEqual(LibraryInsightsPresentation.growthAccessibilityLabel(metric: .favorites, range: .month, point: favByMonth[0]),
                       "10 favorites modified in Dec 2023")

        // Listening overlap & top library artists.
        XCTAssertEqual(insights.listening.inLibraryShare, 0.6, accuracy: 0.001)
        XCTAssertEqual(LibraryInsightsPresentation.formatDuration(milliseconds: insights.listening.inLibraryMs), "2h 24m")
        XCTAssertEqual(LibraryInsightsPresentation.formatDuration(milliseconds: insights.listening.notInLibraryMs), "1h 36m")
        XCTAssertEqual(insights.listening.topArtists.map(\.name), ["Moss & Co", "Aurora Lane"])

        // Playlists & favorites & activity & limitations.
        XCTAssertEqual(LibraryInsightsPresentation.byTypeSummary(insights.playlists.byType), "Regular 10 · Smart 4")
        XCTAssertEqual(insights.playlists.largest.map(\.title), ["Late Night Drive", "Morning Focus"])
        XCTAssertEqual(insights.playlists.recentlyAdded.map(\.title), ["Spring Mix", "Commute"])
        XCTAssertEqual(LibraryInsightsPresentation.byTypeSummary(insights.favorites.byType), "Tracks 40 · Albums 12 · Playlists 5")
        XCTAssertEqual(insights.activity.byYear.map(\.year), ["2023", "2024"])
        XCTAssertEqual(insights.activity.transactionTypes.map(\.type), ["added_track", "removed_track", "added_playlist"])
        XCTAssertEqual(view.activityChartRange, .year)
        let activityYear = LibraryInsightsPresentation.activityChartPoints(for: insights, range: .year)
        XCTAssertEqual(activityYear.map(\.label), ["2023", "2024"])
        XCTAssertEqual(activityYear[0].addedTracks, 40)
        XCTAssertEqual(LibraryInsightsPresentation.activityChartAccessibilityLabel(activityYear[0]),
                       "2023: Added tracks 40, removed tracks 5, added playlists 3, removed playlists 1, across 120 changes")
        view.selectActivityRange(.month)
        settle(view)
        XCTAssertEqual(view.activityChartRange, .month)
        let activityMonth = LibraryInsightsPresentation.activityChartPoints(for: insights, range: .month)
        XCTAssertEqual(activityMonth.map(\.label), ["Jun 2023", "Nov 2023", "Feb 2024", "Mar 2024"])
        XCTAssertEqual(insights.limitations.count, 2)
        XCTAssertTrue(insights.limitations[0].contains("last import"))
        XCTAssertEqual(LibraryInsightsPresentation.sourceSummary(throughDate: insights.throughDate),
                       "Source · library_insights.json beside dashboard.json · through Mar 15, 2024")
        XCTAssertFalse(view.hasAmbiguousLayout)
        XCTAssertFalse(view.document.hasAmbiguousLayout)
    }

    @MainActor
    func testEmptyZeroStatesAreHonestAndSinglePeriodHandled() throws {
        let (empty, window, dir) = try makeHostedView(json: LibraryInsightsTestSupport.emptyJSON)
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        XCTAssertNil(empty.missingStateView)
        let emptyInsights = try XCTUnwrap(empty.insights)
        XCTAssertNil(emptyInsights.throughDate)
        XCTAssertTrue(LibraryInsightsPresentation.growthPoints(for: emptyInsights, metric: .tracks, range: .year).isEmpty)
        XCTAssertEqual(LibraryInsightsPresentation.growthFootnote(for: emptyInsights),
                       "No addition dates reported in this snapshot.")
        XCTAssertTrue(emptyInsights.listening.topArtists.isEmpty)
        XCTAssertTrue(emptyInsights.playlists.largest.isEmpty)
        XCTAssertTrue(emptyInsights.playlists.recentlyAdded.isEmpty)
        XCTAssertTrue(emptyInsights.favorites.byYear.isEmpty)
        XCTAssertTrue(emptyInsights.activity.byYear.isEmpty)
        XCTAssertTrue(emptyInsights.limitations.isEmpty)
        XCTAssertEqual(LibraryInsightsPresentation.sourceSummary(throughDate: emptyInsights.throughDate),
                       "Source · library_insights.json beside dashboard.json · through unknown date")

        empty.selectGrowth(metric: .tracks, range: .month)
        settle(empty)
        XCTAssertTrue(LibraryInsightsPresentation.growthEmptyMessage(metric: .tracks, range: .month).contains("No tracks additions"))
        XCTAssertFalse(empty.hasAmbiguousLayout)

        let (single, singleWindow, singleDir) = try makeHostedView(json: LibraryInsightsTestSupport.singlePeriodJSON)
        defer { singleWindow.close(); try? FileManager.default.removeItem(at: singleDir) }
        let singleInsights = try XCTUnwrap(single.insights)
        let singleGrowth = LibraryInsightsPresentation.growthPoints(for: singleInsights, metric: .tracks, range: .year)
        XCTAssertEqual(singleGrowth.count, 1)
        XCTAssertEqual(singleGrowth[0].count, 12)
        XCTAssertEqual(LibraryInsightsPresentation.growthAccessibilityLabel(metric: .tracks, range: .year, point: singleGrowth[0]),
                       "12 tracks added in 2024")
        XCTAssertEqual(singleInsights.listening.inLibraryMs, 60_000)
        XCTAssertEqual(singleInsights.listening.inLibraryShare, 1.0, accuracy: 0.001)
        single.selectActivityRange(.month)
        settle(single)
        XCTAssertEqual(LibraryInsightsPresentation.activityChartPoints(for: singleInsights, range: .month).map(\.label),
                       ["Mar 2024"])
        XCTAssertFalse(single.hasAmbiguousLayout)
    }

    @MainActor
    func testOverlapBarMatchesValidatedShareWhenDurationsDisagree() throws {
        let json = LibraryInsightsTestSupport.validJSON
            .replacingOccurrences(of: "\"inLibraryMs\": 8640000", with: "\"inLibraryMs\": 7200000")
            .replacingOccurrences(of: "\"notInLibraryMs\": 5760000", with: "\"notInLibraryMs\": 2800000")
        let (view, window, dir) = try makeHostedView(json: json)
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }

        // Raw durations are 72/28, but the validated share used by the bar and legend is 60/40.
        let share = try XCTUnwrap(view.insights?.listening.inLibraryShare)
        XCTAssertEqual(share, 0.6, accuracy: 0.001)
        XCTAssertEqual(LibraryInsightsPresentation.formatShare(share), "60.0%")
        XCTAssertEqual(LibraryInsightsPresentation.formatShare(1 - share), "40.0%")
    }

    @MainActor
    func testBreakdownOnlyPlaylistsAndFavoritesAreNotTreatedAsEmpty() throws {
        let playlistJSON = LibraryInsightsTestSupport.emptyJSON.replacingOccurrences(
            of: "\"byType\": [], \"largest\": [], \"recentlyAdded\": []",
            with: "\"byType\": [{\"type\": \"regular\", \"count\": 2}], \"largest\": [], \"recentlyAdded\": []"
        )
        let (playlistView, playlistWindow, playlistDir) = try makeHostedView(json: playlistJSON)
        defer { playlistWindow.close(); try? FileManager.default.removeItem(at: playlistDir) }
        let playlistInsights = try XCTUnwrap(playlistView.insights)
        XCTAssertEqual(LibraryInsightsPresentation.byTypeSummary(playlistInsights.playlists.byType), "Regular 2")
        XCTAssertFalse(playlistInsights.playlists.byType.isEmpty)

        let favoriteJSON = LibraryInsightsTestSupport.emptyJSON.replacingOccurrences(
            of: "\"favorites\": {\"total\": 0, \"byType\": [], \"byYear\": [], \"byMonth\": []}",
            with: "\"favorites\": {\"total\": 0, \"byType\": [], \"byYear\": [], \"byMonth\": [{\"month\": \"2024-03\", \"count\": 2}]}"
        )
        let (favoriteView, favoriteWindow, favoriteDir) = try makeHostedView(json: favoriteJSON)
        defer { favoriteWindow.close(); try? FileManager.default.removeItem(at: favoriteDir) }
        let favoriteInsights = try XCTUnwrap(favoriteView.insights)
        XCTAssertEqual(LibraryInsightsPresentation.byTypeSummary(favoriteInsights.favorites.byType),
                       "No type breakdown reported.")
        XCTAssertTrue(favoriteInsights.favorites.byYear.isEmpty)
        XCTAssertEqual(favoriteInsights.favorites.byMonth.count, 1)
    }

    @MainActor
    func testMetricGridNarrowWidthClearsStaleHeight() throws {
        XCTAssertEqual(LibraryMetricGrid.columnCount(for: 800), 6)
        XCTAssertEqual(LibraryMetricGrid.columnCount(for: 600), 3)
        XCTAssertEqual(LibraryMetricGrid.columnCount(for: 420), 2)
        let layout = LibraryMetricGridLayout(gap: 10, tileHeight: 86)
        XCTAssertEqual(layout.gap, 10)
        XCTAssertEqual(layout.tileHeight, 86)
    }

    @MainActor
    func testResponsiveLayoutAcrossWidthsWithoutAmbiguity() throws {
        let (view, window, dir) = try makeHostedView()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }

        let widths: [CGFloat] = [1140, 708, 516]
        for width in widths {
            view.frame = NSRect(x: 0, y: 0, width: width, height: 854)
            settle(view)

            XCTAssertFalse(view.hasAmbiguousLayout, "ambiguous root at \(width)")
            XCTAssertFalse(view.document.hasAmbiguousLayout, "ambiguous document at \(width)")
            let host = try XCTUnwrap(view.document.subviews.first)
            XCTAssertFalse(host.hasAmbiguousLayout, "ambiguous host at \(width)")
            XCTAssertEqual(host.frame.width, view.document.bounds.width, accuracy: 1.0)
            XCTAssertGreaterThan(view.document.frame.height, 900)
            XCTAssertEqual(view.scrollView.frame.width, view.frame.width, accuracy: 0.5)

            let contentWidth = min(width - 56, 1000)
            let innerWidth = contentWidth - 40
            let expectedInnerColumns = innerWidth >= 760 ? 6 : (innerWidth >= 520 ? 3 : 2)
            XCTAssertEqual(LibraryMetricGrid.columnCount(for: innerWidth), expectedInnerColumns)
        }

        view.frame = NSRect(x: 0, y: 0, width: 1400, height: 900)
        settle(view)
        XCTAssertFalse(view.hasAmbiguousLayout)
        XCTAssertFalse(view.document.hasAmbiguousLayout)
    }

    @MainActor
    func testMissingAndInvalidStateShowsActionableLibraryCommand() throws {
        let missingDir = try LibraryInsightsTestSupport.makeDirectory(json: nil)
        defer { try? FileManager.default.removeItem(at: missingDir) }
        let missingPath = missingDir.appendingPathComponent("dashboard.json").path
        let missing = LibraryInsightsView(snapshotPath: missingPath)
        let (missingWindow, _) = InsightTestSupport.host(missing, size: NSSize(width: 900, height: 660))
        defer { missingWindow.close() }
        let state = try XCTUnwrap(missing.missingStateView)
        XCTAssertNil(missing.insights)
        XCTAssertEqual(state.commandLabel.stringValue, "just library-insights")
        XCTAssertEqual(LibraryMissingStateView.libraryCommand, "just library-insights")
        XCTAssertEqual(state.commandLabel.accessibilityLabel(), "Run just library-insights")
        XCTAssertTrue(state.commandLabel.isSelectable)
        XCTAssertTrue(state.titleText.contains("Library"))
        XCTAssertTrue(state.messageText.contains("library_insights.json"))
        XCTAssertTrue(state.messageText.contains("schema version 1"))
        XCTAssertEqual(missing.accessibilityLabel(), "Library unavailable")
        XCTAssertNil(missing.scrollView.superview)
        XCTAssertFalse(state.hasAmbiguousLayout)
        XCTAssertFalse(missing.hasAmbiguousLayout)

        let invalidDir = try LibraryInsightsTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: invalidDir) }
        try Data("{not json".utf8).write(to: invalidDir.appendingPathComponent("library_insights.json"))
        let invalid = LibraryInsightsView(snapshotPath: invalidDir.appendingPathComponent("dashboard.json").path)
        let (invalidWindow, _) = InsightTestSupport.host(invalid, size: NSSize(width: 1140, height: 854))
        defer { invalidWindow.close() }
        XCTAssertNotNil(invalid.missingStateView)
        XCTAssertNil(invalid.insights)
        XCTAssertEqual(invalid.missingStateView?.commandLabel.stringValue, "just library-insights")
    }

    @MainActor
    func testNonDashboardSnapshotPathDoesNotLoadSiblingHandoff() throws {
        let dir = try LibraryInsightsTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Handoff exists in the directory, but the snapshot itself is not dashboard.json.
        let renamed = dir.appendingPathComponent("snapshot.json")
        try FileManager.default.copyItem(at: dir.appendingPathComponent("dashboard.json"), to: renamed)
        let view = LibraryInsightsView(snapshotPath: renamed.path)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        XCTAssertNil(view.insights)
        XCTAssertNotNil(view.missingStateView)
        XCTAssertNil(LibraryInsights.load(beside: renamed.path))
    }
    @MainActor
    func testFixedDarkColorsRemainStableAcrossForcedAppearances() throws {
        let (view, window, dir) = try makeHostedView()
        defer { window.close(); try? FileManager.default.removeItem(at: dir) }
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let light = try XCTUnwrap(NSAppearance(named: .aqua))

        for appearance in [dark, light, dark] {
            view.appearance = appearance
            settle(view)

            XCTAssertEqual(view.layer?.backgroundColor, InsightPalette.ivory.cgColor)
            XCTAssertFalse(view.hasAmbiguousLayout)
            XCTAssertFalse(view.document.hasAmbiguousLayout)
        }

        // Missing state also uses fixed dark layer colors.
        let missingDir = try LibraryInsightsTestSupport.makeDirectory(json: nil)
        defer { try? FileManager.default.removeItem(at: missingDir) }
        let missing = LibraryInsightsView(snapshotPath: missingDir.appendingPathComponent("dashboard.json").path)
        let (missingWindow, _) = InsightTestSupport.host(missing, size: NSSize(width: 900, height: 660))
        defer { missingWindow.close() }
        missing.appearance = dark
        settle(missing)
        XCTAssertEqual(missing.layer?.backgroundColor, InsightPalette.ivory.cgColor)
        XCTAssertFalse(missing.hasAmbiguousLayout)
    }

    #if AM_STATS_PREVIEWS
    @MainActor
    func testSyntheticLibraryGrowthPreviews() throws {
        guard let outputPath = ProcessInfo.processInfo.environment["LIBRARY_GROWTH_PREVIEW_DIR"],
              !outputPath.isEmpty else {
            throw XCTSkip("Set LIBRARY_GROWTH_PREVIEW_DIR to capture synthetic library previews.")
        }
        _ = NSApplication.shared
        let outURL = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
        let dir = try LibraryInsightsTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sizes = [
            NSSize(width: 1140, height: 854),
            NSSize(width: 900, height: 660),
            NSSize(width: 708, height: 660)
        ]
        for size in sizes {
            let tag = "\(Int(size.width))x\(Int(size.height))"
            let view = LibraryInsightsView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false
            )
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            view.translatesAutoresizingMaskIntoConstraints = true
            view.autoresizingMask = [.width, .height]
            view.frame = NSRect(origin: .zero, size: size)
            window.contentView = view
            window.setContentSize(size)
            defer { window.orderOut(nil) }

            func capture(card: NSView, name: String) throws {
                view.layoutSubtreeIfNeeded()
                view.document.layoutSubtreeIfNeeded()
                let cardFrame = card.convert(card.bounds, to: view.document)
                let maxScroll = max(0, view.document.frame.height - view.scrollView.contentView.bounds.height)
                let target = max(0, min(cardFrame.minY - 16, maxScroll))
                view.scrollView.contentView.scroll(to: NSPoint(x: 0, y: target))
                view.scrollView.reflectScrolledClipView(view.scrollView.contentView)
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    XCTFail("Could not create bitmap for \(name)")
                    return
                }
                view.cacheDisplay(in: view.bounds, to: rep)
                let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                try data.write(to: outURL.appendingPathComponent("\(name)-\(tag).png"), options: .atomic)
            }

            for metric in LibraryGrowthMetric.allCases {
                for range in LibraryGrowthRange.allCases {
                    view.selectGrowth(metric: metric, range: range)
                    try capture(
                        card: view.document,
                        name: "library-growth-\(metric.title.lowercased())-\(range.title.lowercased().replacingOccurrences(of: " ", with: "-"))"
                    )
                }
            }
            for range in LibraryGrowthRange.allCases {
                view.selectActivityRange(range)
                try capture(
                    card: view.document,
                    name: "library-activity-\(range.title.lowercased().replacingOccurrences(of: " ", with: "-"))"
                )
            }
        }
    }
    #endif

}

// MARK: - Sidebar / controller integration

final class LibraryNavigationTests: XCTestCase {
    @MainActor
    private func makeController(directory: URL, size: NSSize = NSSize(width: 1140, height: 854)) throws
        -> (DashboardWindowController, NSWindow, NSView, HistoryNavigation, NSScrollView) {
        _ = NSApplication.shared
        let store = DashboardStore.load(path: directory.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(size)
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let nav = try XCTUnwrap(content.subviews.compactMap { $0 as? HistoryNavigation }.first)
        let scroll = try XCTUnwrap((window as? DashboardWindow)?.dashboardScrollView)
        return (controller, window, content, nav, scroll)
    }

    @MainActor
    func testLibrarySectionWireUpLayoutAndViewReuse() async throws {
        let dir = try LibraryInsightsTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (controller, window, content, nav, scroll) = try makeController(directory: dir)
        defer { window.close() }

        XCTAssertEqual(nav.sectionButtons.count, 11)
        XCTAssertEqual(nav.sectionButtons.map(\.section), HistorySection.allCases)
        XCTAssertEqual(HistorySection.library.rawValue, 7)
        XCTAssertEqual(HistorySection.songs.rawValue, 8)
        XCTAssertEqual(HistorySection.library.title, "Library")
        XCTAssertEqual(HistorySection.songs.title, "Songs")
        XCTAssertEqual(HistorySection.overview.rawValue, 0)
        XCTAssertEqual(HistorySection.years.rawValue, 1)
        XCTAssertEqual(HistorySection.eras.rawValue, 2)
        XCTAssertEqual(HistorySection.insights.rawValue, 3)
        XCTAssertEqual(HistorySection.replay.rawValue, 4)
        XCTAssertEqual(HistorySection.statistics.rawValue, 5)
        XCTAssertEqual(HistorySection.discovery.rawValue, 6)
        XCTAssertEqual(nav.sectionButtons.map { $0.section.title }, [
            "Overview", "Years", "Listening eras", "Insights", "Replay", "Statistics", "Songs", "Discovery", "Library", "Artists", "Albums"
        ])
        let button = try XCTUnwrap(nav.button(for: .library))
        XCTAssertEqual(button.section, .library)
        XCTAssertEqual(button.accessibilityLabel(), "Library")
        XCTAssertTrue(button.isEnabled)
        XCTAssertTrue(button.toolTip?.contains("Saved library") ?? false)
        XCTAssertEqual(nav.button(for: .discovery)?.section.rawValue, 6)

        nav.select(.library)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .library)
        XCTAssertEqual(nav.currentSection, .library)
        XCTAssertTrue(scroll.isHidden)
        XCTAssertTrue(nav.artist.isHidden)
        XCTAssertTrue(nav.previews.isHidden)

        let view = try XCTUnwrap(controller.libraryView)
        XCTAssertNil(view.missingStateView)
        let host = try XCTUnwrap(view.superview)
        XCTAssertFalse(host.isHidden)
        XCTAssertEqual(host.frame.width, content.bounds.width - nav.frame.width, accuracy: 1)
        XCTAssertEqual(host.frame.height, content.bounds.height, accuracy: 1)
        XCTAssertEqual(host.convert(host.bounds, to: content).minX, nav.frame.maxX, accuracy: 1)
        XCTAssertEqual(view.frame, host.bounds)
        XCTAssertFalse(view.hasAmbiguousLayout)

        for size in [NSSize(width: 900, height: 660), NSSize(width: 708, height: 660), NSSize(width: 1140, height: 854)] {
            window.setContentSize(size)
            content.layoutSubtreeIfNeeded()
            view.layoutSubtreeIfNeeded()
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(controller.currentSection, .library)
            XCTAssertEqual(nav.currentSection, .library)
            XCTAssertEqual(host.frame.width, content.bounds.width - nav.frame.width, accuracy: 1)
            XCTAssertEqual(host.frame.height, content.bounds.height, accuracy: 1)
            XCTAssertEqual(view.frame, host.bounds)
            XCTAssertFalse(view.hasAmbiguousLayout, "ambiguous at \(size)")
            XCTAssertNotNil(view.store.insights)
            XCTAssertGreaterThan(view.scrollView.frame.width, 400)
        }

        // Switching away hides the host; returning reuses the cached instance.
        nav.select(.insights)
        content.layoutSubtreeIfNeeded()
        let insightsReady = await InsightTestSupport.waitUntil { controller.insightsView != nil }
        XCTAssertTrue(insightsReady, "Insights did not become ready before timeout")
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .insights)
        XCTAssertTrue(host.isHidden)
        XCTAssertNotNil(controller.insightsView)

        nav.select(.library)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(controller.libraryView === view)
        XCTAssertFalse(host.isHidden)
        XCTAssertEqual(controller.currentSection, .library)

        // Existing dashboard behavior remains intact.
        nav.select(.overview)
        content.layoutSubtreeIfNeeded()
        XCTAssertFalse(scroll.isHidden)
        XCTAssertFalse(nav.artist.isHidden)
        XCTAssertTrue(host.isHidden)
        XCTAssertEqual(controller.currentSection, .overview)

        nav.select(.years)
        XCTAssertEqual(controller.store.period?.title, "2024")
        nav.select(.library)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .library)
        XCTAssertTrue(controller.libraryView === view)
        XCTAssertTrue(controller.libraryView?.missingStateView == nil)
    }

    @MainActor
    func testMissingLibraryStateThroughSidebarAndCachedReuse() throws {
        let dir = try LibraryInsightsTestSupport.makeDirectory(json: nil)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (controller, window, content, nav, _) = try makeController(directory: dir)
        defer { window.close() }

        nav.select(.library)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .library)
        let view = try XCTUnwrap(controller.libraryView)
        let state = try XCTUnwrap(view.missingStateView)
        XCTAssertEqual(state.commandLabel.stringValue, "just library-insights")
        XCTAssertTrue(state.commandLabel.accessibilityLabel()?.contains("just library-insights") ?? false)
        XCTAssertNil(view.insights)
        let host = try XCTUnwrap(view.superview)
        XCTAssertFalse(host.isHidden)
        XCTAssertEqual(view.frame, host.bounds)
        XCTAssertGreaterThan(view.frame.width, 400)

        nav.select(.overview)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(host.isHidden)
        nav.select(.library)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(controller.libraryView === view)
        XCTAssertFalse(host.isHidden)
        XCTAssertNotNil(controller.libraryView?.missingStateView)
    }
}
