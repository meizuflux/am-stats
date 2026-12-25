import AppKit
import XCTest
@testable import ListeningHistory

final class LibraryExtendedLayoutTests: XCTestCase {
    @MainActor
    func testOpeningAndResizingLibraryWithExtendedAnalytics() throws {
        var report = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(LibraryInsightsTestSupport.validJSON.utf8)) as? [String: Any])
        report["extended"] = try JSONSerialization.jsonObject(with: Data(Self.extended.utf8))
        let json = try JSONSerialization.data(withJSONObject: report)
        let dir = try LibraryInsightsTestSupport.makeDirectory(json: String(decoding: json, as: UTF8.self))
        defer { try? FileManager.default.removeItem(at: dir) }
        let view = LibraryInsightsView(snapshotPath: dir.appendingPathComponent("dashboard.json").path)
        XCTAssertNotNil(view.insights?.extended)
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        for width: CGFloat in [900, 516, 1140] {
            window.setContentSize(NSSize(width: width, height: 660))
            view.layoutSubtreeIfNeeded()
            view.document.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(view.document.frame.height, 660)
            XCTAssertEqual(view.document.frame.width, view.scrollView.contentView.bounds.width, accuracy: 1)
        }
    }

    @MainActor
    func testPlaylistHistoryBreaksAtGapsAndChangesOfBasis() throws {
        let data = try JSONDecoder().decode(LibraryExtendedInsights.self, from: Data(Self.extended.utf8))
        let curve = try XCTUnwrap(data.playlistEcosystem.growth.playlists.first)
        let points = PlaylistTimeline(curve: curve).observations
        XCTAssertEqual(points.map { $0.point.count }, [5, 30, 32, 42])
        XCTAssertNotEqual(points[0].segment, points[1].segment)
        XCTAssertEqual(points[1].segment, points[2].segment)
        XCTAssertEqual(points[3].id - points[2].id, 3)
        XCTAssertNotEqual(points[2].segment, points[3].segment)
    }

    private static let extended = """
    {
      "growth": {
        "totalDurationMs": 0,
        "totalHours": 0,
        "cumulativeByMonth": [
          {
            "month": "2024-01",
            "added": 1,
            "txAdded": 1,
            "purged": 0,
            "net": 1,
            "cumulativeTracks": 1,
            "cumulativeDurationMs": 60000
          },
          {
            "month": "2024-02",
            "added": 1,
            "txAdded": 1,
            "purged": 0,
            "net": 1,
            "cumulativeTracks": 2,
            "cumulativeDurationMs": 120000
          }
        ],
        "peakAddDays": [],
        "peakPurgeMonths": [],
        "genreStreamgraph": {
          "series": [],
          "months": []
        }
      },
      "composition": {
        "genres": [],
        "releaseDecades": [],
        "releaseYears": [],
        "musicAge": {
          "datedTracks": 0,
          "medianAgeYears": null,
          "averageAgeYears": null,
          "sameYear": 0,
          "sameYearShare": 0,
          "withinOneYear": 0,
          "withinOneYearShare": 0,
          "twoToFourYears": 0,
          "fiveToNineYears": 0,
          "tenPlusYears": 0,
          "tenPlusYearsShare": 0,
          "unknown": 0
        },
        "formats": [],
        "topSavedArtists": [],
        "artistBreadth": {
          "totalArtists": 0,
          "oneTrackArtists": 0,
          "oneTrackShare": 0,
          "twoToFourTrackArtists": 0,
          "fiveToNineTrackArtists": 0,
          "tenPlusTrackArtists": 0
        },
        "topSavedAlbums": [],
        "flags": {
          "purchasedCount": 0,
          "playlistOnlyCount": 0,
          "compilationCount": 0,
          "checkedCount": 0,
          "uncheckedCount": 0
        }
      },
      "playlistEcosystem": {
        "overlap": {
          "uniqueTracksInPlaylists": 0,
          "inTwoPlusPlaylists": 0,
          "inTwoPlusShare": 0,
          "inThreePlusPlaylists": 0,
          "maxPlaylistsPerTrack": 0,
          "distribution": []
        },
        "freshness": {
          "totalNonFolder": 0,
          "modifiedIn2026": 0,
          "modifiedLast90Days": 0,
          "modifiedLast365Days": 0,
          "dormantOverYear": 0,
          "dormantBefore2025": 0,
          "byLastModifiedYear": []
        },
        "growth": {
          "totalTrackedPlaylists": 0,
          "totalAppendEvents": 0,
          "totalAppendedItems": 0,
          "globalByMonth": [],
          "playlists": [{
            "id":"mix-1", "title":"Mix", "type":"Playlist", "currentCount":42,
            "isFavorite":false, "isShared":false, "editCount":4, "appendEvents":1, "appendedItems":5,
            "isActive2026":false, "monthlyPoints":[
              {"month":"2021-01","count":42,"delta":42,"edits":0},
              {"month":"2023-12","count":5,"delta":5,"edits":1,"hasSnapshot":false},
              {"month":"2024-01","count":30,"delta":0,"edits":1,"hasSnapshot":true},
              {"month":"2024-02","count":32,"delta":2,"edits":1,"hasSnapshot":true},
              {"month":"2024-05","count":42,"delta":10,"edits":1,"hasSnapshot":true}
            ]
          }]
        },
        "chordMatrix": {
          "playlists": [],
          "matrix": []
        },
        "collaborations": {
          "total": 0,
          "byType": []
        }
      },
      "health": {
        "playActivityEngagement": {
          "source": "test",
          "totalTracks": 0,
          "playedTracks": 0,
          "playedShare": 0,
          "unplayedTracks": 0,
          "unplayedShare": 0,
          "playedDurationMs": 0,
          "unplayedDurationMs": 0,
          "totalMatchedListenMs": 0,
          "playBuckets": [],
          "playedNotTouched180Days": 0,
          "playedNotTouched365Days": 0
        },
        "libraryMetadataPlayCounts": {
          "buckets": [],
          "totalRecordedSkips": 0,
          "tracksWithSkips": 0,
          "skippedWithZeroPlays": 0
        },
        "genreListeningVsLibrary": [],
        "favoritesCumulativeByMonth": []
      },
      "devices": {
        "totalTransactions": 0,
        "byModel": [],
        "byOSVersion": [],
        "byMonth": []
      }
    }
    """
}
