import AppKit
import XCTest
@testable import ListeningHistory

final class PlaylistArtworkTests: XCTestCase {
    @MainActor
    func testQuotedTitleMonogramUsesFirstAlphanumericCharacter() {
        let art = AlbumArtView(cornerStyle: .rounded(radius: 6))
        art.display(using: nil, artist: "\"MUSIC\"")
        XCTAssertEqual(art.monogram, "M")
    }

    func testPlaylistKeyMatchesPythonArtworkKeyV1Vector() {
        let key = ArtworkKeyHasher.playlist(title: "  \"MUSIC\"  ")
        XCTAssertEqual(key, "a5e8cd0f8cc3ee9547ea9db939c16e6251712b184f01a6bf9bc5d0631453b5b1")
        XCTAssertEqual(
            ArtworkKeyHasher.playlist(title: "Café   Mix"),
            "2362597ad1d8a2d9d2e9e149bb852f626995c02002c5d95a5b3a0070057e5724"
        )
        XCTAssertEqual(
            ArtworkKeyHasher.playlist(title: "e\u{0301}tude\t#1"),
            "9ab312cd256468e7bdd6b4dca895d61c43a77de9e16f758ca6127026d201c326"
        )
        XCTAssertNil(ArtworkKeyHasher.playlist(title: ""))
        XCTAssertNil(ArtworkKeyHasher.playlist(title: "   "))
        let artistKey = ArtworkKeyHasher.artist(name: "  Artist   ONE ")
        XCTAssertEqual(artistKey, "38cb49f146af0fe7e1681af112045b92551658b0f99ec74f103c751d1253175b")
    }

    func testPlaylistArtworkStoreLoadsValidImageAndSkipsMissing() async throws {
        let key = try XCTUnwrap(ArtworkKeyHasher.playlist(title: "\"MUSIC\""))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("playlist-art-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tinyPNG = try XCTUnwrap(
            Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
        )
        try tinyPNG.write(to: tempDir.appendingPathComponent("\(key).png"))

        let store = PlaylistArtworkStore(directoryURL: tempDir)
        let loaded = await store.image(title: "\"MUSIC\"")
        XCTAssertNotNil(loaded)
        let missing = await store.image(title: "Not Cached")
        XCTAssertNil(missing)

        let tiffKey = try XCTUnwrap(ArtworkKeyHasher.playlist(title: "Tiff Mix"))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tinyPNG))
        let tinyTIFF = try XCTUnwrap(rep.tiffRepresentation)
        try tinyTIFF.write(to: tempDir.appendingPathComponent("\(tiffKey).tiff"))
        let loadedTIFF = await store.image(title: "Tiff Mix")
        XCTAssertNotNil(loadedTIFF)
    }

    @MainActor
    func testHomeNeverRanksLibraryMembershipTotals() throws {
        let withoutPlaytime = try XCTUnwrap(LibraryInsightsTestSupport.decode(Data(LibraryInsightsTestSupport.validJSON.utf8)))
        XCTAssertNil(withoutPlaytime.playlists.topByPlayTime)

        let homeView = HomePlaylistsView(frame: .zero)
        let (window, _) = InsightTestSupport.host(homeView, size: NSSize(width: 520, height: 320))
        defer { window.close() }

        homeView.apply(nil, loading: false, covers: nil)
        // Missing topByPlayTime never falls back to track counts on Home.
        homeView.update(insights: withoutPlaytime, covers: nil, resolved: true)
        XCTAssertEqual(homeView.emptyTextForTesting, "No playlist data available for this selection.")
        XCTAssertFalse(homeView.emptyTextForTesting.contains("182 tracks"))
        XCTAssertFalse(homeView.emptyTextForTesting.contains("By track count"))

        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(LibraryInsightsTestSupport.validJSON.utf8)) as? [String: Any]
        )
        var playlists = try XCTUnwrap(object["playlists"] as? [String: Any])
        playlists["topByPlayTime"] = [
            [
                "title": "Short Heavy",
                "trackCount": 2,
                "addedDate": "2024-01-01",
                "lastPlayedDate": "2024-03-10",
                "isFavorite": false,
                "isShared": false,
                "listenedMs": 7_200_000,
                "representativeSongID": "1003",
                "representativeTitle": "Beta",
                "representativeArtist": "Artist Two"
            ],
            [
                "title": "Huge Quiet",
                "trackCount": 182,
                "addedDate": "2022-05-01",
                "lastPlayedDate": "2024-03-10",
                "isFavorite": true,
                "isShared": true,
                "listenedMs": 600_000
            ]
        ]
        object["playlists"] = playlists
        let modern = try XCTUnwrap(LibraryInsightsTestSupport.decode(JSONSerialization.data(withJSONObject: object)))
        homeView.update(insights: modern, covers: nil, resolved: true)
        XCTAssertTrue(homeView.playlistTitlesForTesting.isEmpty)
        XCTAssertFalse(homeView.emptyTextForTesting.contains("By track play-time"))
        XCTAssertFalse(homeView.emptyTextForTesting.contains("Short Heavy"))
        XCTAssertFalse(homeView.emptyTextForTesting.contains("2h"))
        XCTAssertFalse(homeView.emptyTextForTesting.contains("10m"))
        XCTAssertFalse(homeView.emptyTextForTesting.contains("182 tracks"))

        playlists["topByPlayTime"] = []
        object["playlists"] = playlists
        let emptyPlayTime = try XCTUnwrap(LibraryInsightsTestSupport.decode(JSONSerialization.data(withJSONObject: object)))
        homeView.update(insights: emptyPlayTime, covers: nil, resolved: true)
        XCTAssertEqual(homeView.emptyTextForTesting, "No playlist data available for this selection.")
    }
}
