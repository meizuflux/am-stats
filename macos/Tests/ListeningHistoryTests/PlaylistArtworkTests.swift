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
    }

    @MainActor
    func testHomePlaylistsDisplaysPlayTimeOnly() throws {
        let legacy = try XCTUnwrap(LibraryInsights.decode(Data(LibraryInsightsTestSupport.validJSON.utf8)))
        XCTAssertNil(legacy.playlists.topByPlayTime)

        let homeView = HomePlaylistsView(frame: .zero)
        let (window, _) = InsightTestSupport.host(homeView, size: NSSize(width: 520, height: 320))
        defer { window.close() }

        // Missing topByPlayTime never falls back to track counts on Home.
        homeView.update(insights: legacy, covers: nil, resolved: true)
        let legacyTexts = InsightTestSupport.allViews(homeView).compactMap { $0 as? NSTextField }.map(\.stringValue)
        XCTAssertTrue(legacyTexts.contains("No recorded play-time matched saved playlists."))
        XCTAssertFalse(legacyTexts.contains("182 tracks"))
        XCTAssertFalse(legacyTexts.contains { $0.contains("By track count") })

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
        let modern = try XCTUnwrap(LibraryInsights.decode(JSONSerialization.data(withJSONObject: object)))
        homeView.update(insights: modern, covers: nil, resolved: true)
        let modernTexts = InsightTestSupport.allViews(homeView).compactMap { $0 as? NSTextField }.map(\.stringValue)
        XCTAssertTrue(modernTexts.contains { $0.contains("By track play-time") })
        XCTAssertTrue(modernTexts.contains("Short Heavy"))
        XCTAssertTrue(modernTexts.contains("2h"))
        XCTAssertTrue(modernTexts.contains("10m"))
        XCTAssertFalse(modernTexts.contains("182 tracks"))

        playlists["topByPlayTime"] = []
        object["playlists"] = playlists
        let emptyPlayTime = try XCTUnwrap(LibraryInsights.decode(JSONSerialization.data(withJSONObject: object)))
        homeView.update(insights: emptyPlayTime, covers: nil, resolved: true)
        let emptyTexts = InsightTestSupport.allViews(homeView).compactMap { $0 as? NSTextField }.map(\.stringValue)
        XCTAssertTrue(emptyTexts.contains("No recorded play-time matched saved playlists."))
    }
}
