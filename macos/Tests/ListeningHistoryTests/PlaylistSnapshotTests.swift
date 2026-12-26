import XCTest
@testable import ListeningHistory

final class PlaylistSnapshotTests: XCTestCase {
    private func decode(_ extra: String = "") throws -> LibraryPlaylists {
        let json = """
        {"total":1,"withItems":1,"totalItems":2,"averageItems":2,"byType":[],
         "largest":[{"title":"Fixture","trackCount":2,"isFavorite":false,"isShared":false}],
         "recentlyAdded":[]\(extra)}
        """
        return try JSONDecoder().decode(LibraryPlaylists.self, from: Data(json.utf8))
    }

    func testMissingRankingPreservesTrackCountFallback() throws {
        let playlists = try decode()
        XCTAssertNil(playlists.topByPlayTime)
        XCTAssertEqual(playlists.largest.first?.trackCount, 2)
        XCTAssertNil(playlists.largest.first?.listenedMs)
        XCTAssertEqual(try decode(#","topByPlayTime":[]"#).topByPlayTime, [])
    }

    func testRankingDecodesPlaybackAndArtwork() throws {
        let playlists = try decode("""
        ,"topByPlayTime":[{"title":"Fixture","trackCount":2,"isFavorite":false,
        "isShared":false,"listenedMs":12345,"representativeSongID":"synthetic",
        "representativeTitle":"Sample","representativeArtist":"Example"}]
        """)
        let item = try XCTUnwrap(playlists.topByPlayTime?.first)
        XCTAssertEqual(item.listenedMs, 12345)
        XCTAssertEqual(item.representativeSongID, "synthetic")
        XCTAssertEqual(item.representativeTitle, "Sample")
        XCTAssertEqual(item.representativeArtist, "Example")
    }
}
