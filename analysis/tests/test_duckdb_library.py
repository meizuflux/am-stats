#!/usr/bin/env python3
"""Focused synthetic tests for DuckDB library-insights tables."""
from __future__ import annotations
import sys
import tempfile
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.storage import duckdb_library  # noqa: E402
try:
    import duckdb
except ImportError:  # pragma: no cover - dependency is declared in pyproject
    duckdb = None
def make_report() -> dict:
    return {
        "schemaVersion": 1, "throughDate": "2024-04-05",
        "summary": {
            "tracks": 4, "albums": 2, "artists": 2, "playlists": 3, "importedTracks": 2,
            "favoritePlaylists": 2, "favorites": 5, "tracksInPlaylists": 2,
            "tracksInNoPlaylist": 2, "playlistOnlyTracks": 1,
            "playlistItemReferences": 5, "playlistsWithItems": 2},
        "additions": {
            "tracksByYear": [{"year": "2023", "count": 1}, {"year": "2024", "count": 2}],
            "tracksByMonth": [{"month": "2023-12", "count": 1}, {"month": "2024-01", "count": 2}],
            "albumsByYear": [{"year": "2023", "count": 1}, {"year": "2024", "count": 1}],
            "albumsByMonth": [{"month": "2023-06", "count": 1}, {"month": "2024-02", "count": 1}],
            "artistsByYear": [{"year": "2022", "count": 1}, {"year": "2024", "count": 1}],
            "playlistsByYear": [{"year": "2023", "count": 1}, {"year": "2024", "count": 2}],
            "playlistsByMonth": [{"month": "2023-01", "count": 1}, {"month": "2024-01", "count": 1},
                                 {"month": "2024-03", "count": 1}],
            "earliestTrackAdded": "2023-12-31T23:30:00Z",
            "latestTrackAdded": "2024-01-15T10:00:00Z",
            "earliestAlbumAdded": "2023-06-01T00:00:00Z",
            "latestAlbumAdded": "2024-02-10T00:00:00Z"},
        "playlists": {
            "total": 3, "withItems": 2, "totalItems": 5, "averageItems": 1.6667,
            "byType": [{"type": "Folder", "count": 1}, {"type": "Playlist", "count": 1},
                       {"type": "Smart Playlist", "count": 1}],
            "largest": [
                {"title": "Rock Mix", "trackCount": 4, "addedDate": "2024-01-10T00:00:00Z",
                 "lastPlayedDate": "2024-05-01T00:00:00Z", "isFavorite": True,
                 "isShared": True, "artworkKey": "art-largest"},
                {"title": "Chill", "trackCount": 1, "addedDate": "2023-01-01T00:00:00Z",
                 "lastPlayedDate": None, "isFavorite": False, "isShared": False}],
            "recentlyAdded": [
                {"title": "Chill", "addedDate": "2024-03-05T00:00:00Z", "trackCount": 1},
                {"title": "Rock Mix", "addedDate": "2024-01-10T00:00:00Z", "trackCount": 4}],
            "topByPlayTime": [
                {"title": "Short Heavy", "trackCount": 2, "addedDate": "2024-03-05T00:00:00Z",
                 "lastPlayedDate": None, "isFavorite": True, "isShared": False,
                 "listenedMs": 300000, "representativeSongID": "1003",
                 "representativeTitle": "Beta", "representativeArtist": "Artist Two",
                 "artworkKey": "art-play"},
                {"title": "Zero Played", "trackCount": 1, "addedDate": None,
                 "lastPlayedDate": None, "isFavorite": False, "isShared": False,
                 "listenedMs": 0}]},
        "favorites": {
            "total": 5,
            "byType": [{"type": "Song", "count": 2}, {"type": "Album", "count": 1}],
            "byYear": [{"year": "2023", "count": 2}, {"year": "2024", "count": 3}],
            "byMonth": [{"month": "2023-12", "count": 2}, {"month": "2024-01", "count": 3}]},
        "activity": {
            "byYear": [
                {"year": "2023", "activityEvents": 3, "addedTracks": 2,
                 "removedTracks": 0, "addedPlaylists": 3, "removedPlaylists": 1},
                {"year": "2024", "activityEvents": 4, "addedTracks": 0,
                 "removedTracks": 1, "addedPlaylists": 2, "removedPlaylists": 0}],
            "byMonth": [
                {"month": "2023-05", "activityEvents": 3, "addedTracks": 2,
                 "removedTracks": 0, "addedPlaylists": 3, "removedPlaylists": 1},
                {"month": "2023-04", "activityEvents": 4, "addedTracks": 0,
                 "removedTracks": 1, "addedPlaylists": 2, "removedPlaylists": 0}],
            "firstDate": "2023-05-01", "lastDate": "2024-04-05",
            "transactionTypes": [{"type": "addItems", "count": 2},
                                 {"type": "deleteItems", "count": 1}],
            "addedTracks": 2, "removedTracks": 1,
            "addedPlaylists": 5, "removedPlaylists": 1},
        "listening": {
            "inLibraryMs": 150000, "notInLibraryMs": 50000, "inLibraryShare": 0.75,
            "topArtists": [{"name": "Alpha", "listenedMs": 100000},
                           {"name": "Beta", "listenedMs": 50000}],
            "libraryTracksPlayed": 2, "libraryTracksUnplayed": 2,
            "includedMs": 200000, "ambiguousMs": 30000, "unmatchedMs": 20000,
            "includedRows": 4, "libraryMatchingRows": 2,
            "ambiguousRows": 1, "unmatchedRows": 1},
        "extended": {
            "growth": {
                "totalDurationMs": 3_600_000, "totalHours": 1.0,
                "cumulativeByMonth": [
                    {"month": "2023-12", "added": 1, "txAdded": 2, "purged": 0,
                     "net": 1, "cumulativeTracks": 1, "cumulativeDurationMs": 600_000},
                    {"month": "2024-01", "added": 2, "txAdded": 0, "purged": 1,
                     "net": 1, "cumulativeTracks": 2, "cumulativeDurationMs": 3_000_000}],
                "peakAddDays": [{"date": "2024-01-15", "count": 2},
                                {"date": "2023-12-31", "count": 1}],
                "peakPurgeMonths": [{"month": "2024-01", "purged": 1, "added": 2, "net": 1}],
                "genreStreamgraph": {
                    "series": ["Rock", "Jazz", "Other"],
                    "months": [
                        {"month": "2023-12", "counts": {"Rock": 1, "Jazz": 0, "Other": 0}},
                        {"month": "2024-01", "counts": {"Rock": 2, "Jazz": 1, "Other": 0}}]}},
            "composition": {
                "genres": [{"genre": "Rock", "count": 3, "share": 0.75, "durationMs": 180000}],
                "releaseDecades": [{"decade": "2020s", "count": 4, "share": 1.0}],
                "releaseYears": [{"year": "2023", "count": 4}],
                "musicAge": {
                    "datedTracks": 4, "medianAgeYears": 1, "averageAgeYears": 1.25,
                    "sameYear": 1, "sameYearShare": 0.25, "withinOneYear": 2,
                    "withinOneYearShare": 0.5, "twoToFourYears": 1,
                    "fiveToNineYears": 1, "tenPlusYears": 0,
                    "tenPlusYearsShare": 0.0, "unknown": 0},
                "formats": [{"extension": "m4a", "count": 4, "share": 1.0,
                             "durationMs": 180000}],
                "topSavedArtists": [{"artist": "Alpha", "trackCount": 3, "share": 0.75,
                                     "durationMs": 150000, "albumCount": 2}],
                "artistBreadth": {
                    "totalArtists": 2, "oneTrackArtists": 1, "oneTrackShare": 0.5,
                    "twoToFourTrackArtists": 1, "fiveToNineTrackArtists": 0,
                    "tenPlusTrackArtists": 0},
                "topSavedAlbums": [
                    {"album": "Album One", "artist": "Alpha", "trackCount": 4,
                     "durationMs": 180000, "year": 2020},
                    {"album": "Unknown Year", "artist": "Beta", "trackCount": 1,
                     "durationMs": 1000, "year": None}],
                "flags": {"purchasedCount": 1, "playlistOnlyCount": 2,
                          "compilationCount": 0, "checkedCount": 3, "uncheckedCount": 1}},
            "playlistEcosystem": {
                "overlap": {
                    "uniqueTracksInPlaylists": 2, "inTwoPlusPlaylists": 1,
                    "inTwoPlusShare": 0.5, "inThreePlusPlaylists": 0,
                    "maxPlaylistsPerTrack": 2,
                    "distribution": [{"playlists": "1", "count": 1},
                                     {"playlists": "2", "count": 1}]},
                "freshness": {
                    "totalNonFolder": 2, "modifiedIn2026": 1, "modifiedLast90Days": 1,
                    "modifiedLast365Days": 2, "dormantOverYear": 0,
                    "dormantBefore2025": 1,
                    "byLastModifiedYear": [{"year": "2024", "count": 1},
                                           {"year": "2025", "count": 1}]},
                "growth": {
                    "totalTrackedPlaylists": 1, "totalAppendEvents": 2,
                    "totalAppendedItems": 3,
                    "globalByMonth": [
                        {"month": "2024-03", "appendEvents": 1, "itemsAppended": 2,
                         "containersUpdated": 1, "containersCreated": 0,
                         "containersDeleted": 0},
                        {"month": "2024-07", "appendEvents": 1, "itemsAppended": 1,
                         "containersUpdated": 0, "containersCreated": 1,
                         "containersDeleted": 1}],
                    "playlists": [
                        {"id": "27", "title": "Mix", "type": "Playlist",
                         "currentCount": 4, "addedDate": "2020-01-01",
                         "lastModifiedDate": "2024-07-01", "isFavorite": True,
                         "isShared": False, "editCount": 2, "appendEvents": 2,
                         "appendedItems": 3, "firstActivityDate": "2024-01-02",
                         "lastActivityDate": "2024-07-01", "isActive2026": False,
                         "monthlyPoints": [
                             {"month": "2024-01", "count": 1, "delta": 1,
                              "edits": 1, "hasSnapshot": False},
                             {"month": "2024-03", "count": 3, "delta": 2,
                              "edits": 2, "hasSnapshot": True},
                             {"month": "2024-07", "count": 4, "delta": 1,
                              "edits": 1, "hasSnapshot": True}]},
                        {"id": "28", "title": "Legacy", "type": "Smart Playlist",
                         "currentCount": 0, "addedDate": None, "lastModifiedDate": None,
                         "isFavorite": False, "isShared": False, "editCount": 0,
                         "appendEvents": 0, "appendedItems": 0, "firstActivityDate": None,
                         "lastActivityDate": None, "isActive2026": False,
                         "monthlyPoints": [{"month": "2024-01", "count": 0,
                                            "delta": 0, "edits": 0}]}]},
                "chordMatrix": {
                    "playlists": [{"id": "27", "title": "Mix", "count": 4},
                                  {"id": "28", "title": "Legacy", "count": 0}],
                    "matrix": [[4, 0], [0, 0]]},
                "collaborations": {"total": 1, "byType": [
                    {"type": "addCollaboration", "count": 1}]}},
            "health": {
                "playActivityEngagement": {
                    "source": "play_activity_exact_title_album", "totalTracks": 4,
                    "playedTracks": 2, "playedShare": 0.5, "unplayedTracks": 2,
                    "unplayedShare": 0.5, "playedDurationMs": 180000,
                    "unplayedDurationMs": 10000, "totalMatchedListenMs": 150000,
                    "playBuckets": [{"label": "0 plays", "count": 2, "share": 0.5,
                                     "durationMs": 10000},
                                    {"label": "1 play", "count": 2, "share": 0.5,
                                     "durationMs": 180000}],
                    "playedNotTouched180Days": 1, "playedNotTouched365Days": 0},
                "libraryMetadataPlayCounts": {
                    "buckets": [{"label": "0 plays", "count": 2, "share": 0.5}],
                    "totalRecordedSkips": 3, "tracksWithSkips": 1,
                    "skippedWithZeroPlays": 1},
                "genreListeningVsLibrary": [
                    {"genre": "Rock", "savedTracks": 3, "libraryShare": 0.75,
                     "listenMs": 150000, "listeningShare": 1.0,
                     "listenToSaveRatio": 1.333},
                    {"genre": "Jazz", "savedTracks": 1, "libraryShare": 0.25,
                     "listenMs": 0, "listeningShare": 0.0,
                     "listenToSaveRatio": 0.0}],
                "favoritesCumulativeByMonth": [
                    {"month": "2023-12", "added": 2, "cumulative": 2},
                    {"month": "2024-01", "added": 3, "cumulative": 5}]},
            "devices": {
                "totalTransactions": 8,
                "byModel": [{"model": "iPhone", "count": 5, "share": 0.625},
                            {"model": "Mac", "count": 3, "share": 0.375}],
                "byOSVersion": [{"os": "iOS 17", "count": 5, "share": 0.625},
                                {"os": "macOS 14", "count": 3, "share": 0.375}],
                "byMonth": [{"month": "2024-01", "counts": {"iPhone": 3, "Mac": 2}},
                            {"month": "2024-02", "counts": {"iPhone": 2}}]}},
        "limitations": ["First limitation.", "Second limitation."],
    }
def make_empty_report() -> dict:
    return {
        "schemaVersion": 1, "throughDate": None,
        "summary": dict.fromkeys((
            "tracks", "albums", "artists", "playlists", "importedTracks",
            "favoritePlaylists", "favorites", "tracksInPlaylists", "tracksInNoPlaylist",
            "playlistOnlyTracks", "playlistItemReferences", "playlistsWithItems"), 0),
        "additions": {
            **dict.fromkeys((
                "tracksByYear", "tracksByMonth", "albumsByYear", "albumsByMonth",
                "artistsByYear", "playlistsByYear", "playlistsByMonth"), []),
            **dict.fromkeys((
                "earliestTrackAdded", "latestTrackAdded",
                "earliestAlbumAdded", "latestAlbumAdded"), None)},
        "playlists": {"total": 0, "withItems": 0, "totalItems": 0,
                      "averageItems": 0.0, "byType": [], "largest": [],
                      "recentlyAdded": []},
        "favorites": {"total": 0, "byType": [], "byYear": [], "byMonth": []},
        "activity": {
            "byYear": [], "byMonth": [], "firstDate": None, "lastDate": None,
            "transactionTypes": [], "addedTracks": 0, "removedTracks": 0,
            "addedPlaylists": 0, "removedPlaylists": 0},
        "listening": {
            "inLibraryMs": 0, "notInLibraryMs": 0, "inLibraryShare": 0.0,
            "topArtists": [], "libraryTracksPlayed": 0, "libraryTracksUnplayed": 0,
            "includedMs": 0, "ambiguousMs": 0, "unmatchedMs": 0, "includedRows": 0,
            "libraryMatchingRows": 0, "ambiguousRows": 0, "unmatchedRows": 0},
        "limitations": [],
    }
@unittest.skipIf(duckdb is None, "duckdb dependency missing")
class DuckDbLibraryTests(unittest.TestCase):
    def setUp(self):
        self.con = duckdb.connect()
        self.addCleanup(self.con.close)
    def rows(self, sql):
        return self.con.execute(sql).fetchall()
    def check(self, sql, expected, msg=None):
        self.assertEqual(self.rows(sql), expected, msg or sql)
    def test_existing_tables_types_and_order(self):
        self.con.execute("CREATE TABLE keep_me (id INTEGER)")
        self.con.execute("INSERT INTO keep_me VALUES (7)")
        duckdb_library.write_library(self.con, make_report())
        tables = [r[0] for r in self.rows(
            "SELECT table_name FROM information_schema.tables "
            "WHERE table_schema = 'main' ORDER BY table_name")]
        self.assertIn("keep_me", tables)
        for name in ("library_summary", "library_addition_bounds",
                     "library_additions_yearly", "library_additions_monthly",
                     "library_growth_summary", "library_growth_monthly",
                     "library_playlist_summary", "library_playlist_type_counts",
                     "library_playlist_largest", "library_playlist_recently_added",
                     "library_playlist_top_by_play_time"):
            self.assertIn(name, tables)
        self.assertEqual(len([t for t in tables if t.startswith("library_")]), 58)
        types = dict(self.rows(
            "SELECT table_name || '.' || column_name, data_type "
            "FROM information_schema.columns WHERE table_name LIKE 'library_%'"))
        self.assertEqual(
            (types["library_playlist_top_by_play_time.listened_ms"],
             types["library_playlist_top_by_play_time.is_shared"],
             types["library_playlist_summary.average_items"],
             types["library_summary.through_date"],
             types["library_listening_summary.in_library_share"],
             types["library_playlist_curve_points.has_snapshot"]),
            ("BIGINT", "BOOLEAN", "DOUBLE", "VARCHAR", "DOUBLE", "BOOLEAN"))
        self.assertTrue(set(types.values()).isdisjoint({"JSON", "BLOB"}))
        self.check("SELECT * FROM library_summary",
                   [(1, 1, "2024-04-05", 4, 2, 2, 3, 2, 2, 5, 2, 2, 1, 5, 2)])
        self.check("SELECT * FROM library_addition_bounds",
                   [(1, "2023-12-31T23:30:00Z", "2024-01-15T10:00:00Z",
                     "2023-06-01T00:00:00Z", "2024-02-10T00:00:00Z")])
        self.check("SELECT entity, year, position, count FROM library_additions_yearly "
                   "ORDER BY entity, position", [
                       ("albums", "2023", 0, 1), ("albums", "2024", 1, 1),
                       ("artists", "2022", 0, 1), ("artists", "2024", 1, 1),
                       ("playlists", "2023", 0, 1), ("playlists", "2024", 1, 2),
                       ("tracks", "2023", 0, 1), ("tracks", "2024", 1, 2)])
        self.check("SELECT entity, month, position, count FROM library_additions_monthly "
                   "ORDER BY entity, position", [
                       ("albums", "2023-06", 0, 1), ("albums", "2024-02", 1, 1),
                       ("playlists", "2023-01", 0, 1), ("playlists", "2024-01", 1, 1),
                       ("playlists", "2024-03", 2, 1), ("tracks", "2023-12", 0, 1),
                       ("tracks", "2024-01", 1, 2)])
        # Dated additions stay distinct from reconstructed cumulative totals.
        self.check("SELECT SUM(count) FROM library_additions_yearly "
                   "WHERE entity = 'tracks'", [(3,)])
        self.check("SELECT * FROM library_growth_summary", [(1, 3_600_000, 1.0)])
        self.check("SELECT * FROM library_growth_monthly ORDER BY position", [
            ("2023-12", 0, 1, 2, 0, 1, 1, 600_000),
            ("2024-01", 1, 2, 0, 1, 1, 2, 3_000_000)])
        self.check("SELECT * FROM library_playlist_summary", [(1, 3, 2, 5, 1.6667)])
        self.check("SELECT * FROM library_playlist_type_counts ORDER BY position",
                   [("Folder", 0, 1), ("Playlist", 1, 1), ("Smart Playlist", 2, 1)])
        self.check("SELECT * FROM library_playlist_largest ORDER BY rank", [
            (1, "Rock Mix", 4, "2024-01-10T00:00:00Z", "2024-05-01T00:00:00Z",
             True, True, "art-largest"),
            (2, "Chill", 1, "2023-01-01T00:00:00Z", None, False, False, None)])
        self.check("SELECT * FROM library_playlist_recently_added ORDER BY rank", [
            (1, "Chill", "2024-03-05T00:00:00Z", 1, None),
            (2, "Rock Mix", "2024-01-10T00:00:00Z", 4, None)])
        self.check("SELECT * FROM library_playlist_top_by_play_time ORDER BY rank", [
            (1, "Short Heavy", 2, "2024-03-05T00:00:00Z", None, True, False,
             300000, "1003", "Beta", "Artist Two", "art-play"),
            (2, "Zero Played", 1, None, None, False, False, 0, None, None, None, None)])
        self.check("SELECT id FROM keep_me", [(7,)])
    def test_remaining_sections_source_parity(self):
        duckdb_library.write_library(self.con, make_report())
        self.check("SELECT * FROM library_limitations ORDER BY position",
                   [(0, "First limitation."), (1, "Second limitation.")])
        self.check("SELECT * FROM library_favorites_summary", [(1, 5)])
        self.check("SELECT * FROM library_favorites_type_counts ORDER BY position",
                   [("Song", 0, 2), ("Album", 1, 1)])
        self.check("SELECT * FROM library_favorites_yearly ORDER BY position",
                   [("2023", 0, 2), ("2024", 1, 3)])
        self.check("SELECT * FROM library_favorites_monthly ORDER BY position",
                   [("2023-12", 0, 2), ("2024-01", 1, 3)])
        self.check("SELECT * FROM library_activity_summary",
                   [(1, "2023-05-01", "2024-04-05", 2, 1, 5, 1)])
        self.check("SELECT * FROM library_activity_yearly ORDER BY position", [
            ("2023", 0, 3, 2, 0, 3, 1), ("2024", 1, 4, 0, 1, 2, 0)])
        self.check("SELECT * FROM library_activity_monthly ORDER BY position", [
            ("2023-05", 0, 3, 2, 0, 3, 1), ("2023-04", 1, 4, 0, 1, 2, 0)])
        self.check("SELECT * FROM library_activity_transaction_types ORDER BY position",
                   [("addItems", 0, 2), ("deleteItems", 1, 1)])
        self.check("SELECT * FROM library_listening_summary",
                   [(1, 150000, 50000, 0.75, 2, 2, 200000, 30000, 20000, 4, 2, 1, 1)])
        self.check("SELECT * FROM library_listening_top_artists ORDER BY rank",
                   [(1, "Alpha", 100000), (2, "Beta", 50000)])
        self.check("SELECT * FROM library_growth_peak_days ORDER BY position",
                   [(0, "2024-01-15", 2), (1, "2023-12-31", 1)])
        self.check("SELECT * FROM library_growth_peak_purge_months ORDER BY position",
                   [(0, "2024-01", 1, 2, 1)])
        self.check("SELECT * FROM library_growth_genre_series ORDER BY position",
                   [(0, "Rock"), (1, "Jazz"), (2, "Other")])
        self.check("SELECT month, genre, month_position, genre_position, count "
                   "FROM library_growth_genre_months ORDER BY month_position, genre_position", [
                       ("2023-12", "Rock", 0, 0, 1), ("2023-12", "Jazz", 0, 1, 0),
                       ("2023-12", "Other", 0, 2, 0), ("2024-01", "Rock", 1, 0, 2),
                       ("2024-01", "Jazz", 1, 1, 1), ("2024-01", "Other", 1, 2, 0)])
        self.check("SELECT * FROM library_composition_genres ORDER BY position",
                   [(0, "Rock", 3, 0.75, 180000)])
        self.check("SELECT * FROM library_composition_release_decades ORDER BY position",
                   [(0, "2020s", 4, 1.0)])
        self.check("SELECT * FROM library_composition_release_years ORDER BY position",
                   [("2023", 0, 4)])
        self.check("SELECT * FROM library_composition_music_age",
                   [(1, 4, 1, 1.25, 1, 0.25, 2, 0.5, 1, 1, 0, 0.0, 0)])
        self.check("SELECT * FROM library_composition_formats ORDER BY position",
                   [(0, "m4a", 4, 1.0, 180000)])
        self.check("SELECT * FROM library_composition_top_saved_artists ORDER BY position",
                   [(0, "Alpha", 3, 0.75, 150000, 2)])
        self.check("SELECT * FROM library_composition_artist_breadth",
                   [(1, 2, 1, 0.5, 1, 0, 0)])
        self.check("SELECT * FROM library_composition_top_saved_albums ORDER BY position", [
            (0, "Album One", "Alpha", 4, 180000, 2020),
            (1, "Unknown Year", "Beta", 1, 1000, None)])
        self.check("SELECT * FROM library_composition_flags", [(1, 1, 2, 0, 3, 1)])
        self.check("SELECT * FROM library_playlist_overlap", [(1, 2, 1, 0.5, 0, 2)])
        self.check("SELECT * FROM library_playlist_overlap_distribution ORDER BY position",
                   [(0, "1", 1), (1, "2", 1)])
        self.check("SELECT * FROM library_playlist_freshness", [(1, 2, 1, 1, 2, 0, 1)])
        self.check("SELECT * FROM library_playlist_freshness_years ORDER BY position",
                   [(0, "2024", 1), (1, "2025", 1)])
        self.check("SELECT * FROM library_playlist_growth_summary", [(1, 1, 2, 3)])
        self.check("SELECT * FROM library_playlist_growth_monthly ORDER BY position", [
            ("2024-03", 0, 1, 2, 1, 0, 0), ("2024-07", 1, 1, 1, 0, 1, 1)])
        self.check("SELECT * FROM library_playlist_curves ORDER BY position", [
            (0, "27", "Mix", "Playlist", 4, "2020-01-01", "2024-07-01", True, False,
             2, 2, 3, "2024-01-02", "2024-07-01", False),
            (1, "28", "Legacy", "Smart Playlist", 0, None, None, False, False,
             0, 0, 0, None, None, False)])
        self.check("SELECT * FROM library_playlist_curve_points "
                   "ORDER BY playlist_position, point_position", [
                       (0, 0, "2024-01", 1, 1, 1, False),
                       (0, 1, "2024-03", 3, 2, 2, True),
                       (0, 2, "2024-07", 4, 1, 1, True),
                       (1, 0, "2024-01", 0, 0, 0, None)])
        self.check("SELECT * FROM library_playlist_chord_playlists ORDER BY position", [
            (0, "27", "Mix", 4), (1, "28", "Legacy", 0)])
        self.check("SELECT * FROM library_playlist_chord_cells "
                   "ORDER BY row_position, col_position", [
                       (0, 0, 4), (0, 1, 0), (1, 0, 0), (1, 1, 0)])
        self.check("SELECT * FROM library_playlist_collaboration_summary", [(1, 1)])
        self.check("SELECT * FROM library_playlist_collaboration_types ORDER BY position",
                   [(0, "addCollaboration", 1)])
        self.check("SELECT * FROM library_health_playback_engagement",
                   [(1, "play_activity_exact_title_album", 4, 2, 0.5, 2, 0.5,
                     180000, 10000, 150000, 1, 0)])
        self.check("SELECT * FROM library_health_playback_buckets ORDER BY position", [
            (0, "0 plays", 2, 0.5, 10000), (1, "1 play", 2, 0.5, 180000)])
        self.check("SELECT * FROM library_health_metadata_play_counts", [(1, 3, 1, 1)])
        self.check("SELECT * FROM library_health_metadata_play_buckets ORDER BY position",
                   [(0, "0 plays", 2, 0.5)])
        self.check("SELECT * FROM library_health_genre_listening ORDER BY position", [
            (0, "Rock", 3, 0.75, 150000, 1.0, 1.333),
            (1, "Jazz", 1, 0.25, 0, 0.0, 0.0)])
        self.check("SELECT * FROM library_health_favorites_cumulative ORDER BY position", [
            ("2023-12", 0, 2, 2), ("2024-01", 1, 3, 5)])
        self.check("SELECT * FROM library_devices_summary", [(1, 8)])
        self.check("SELECT * FROM library_devices_models ORDER BY position",
                   [(0, "iPhone", 5, 0.625), (1, "Mac", 3, 0.375)])
        self.check("SELECT * FROM library_devices_os_versions ORDER BY position",
                   [(0, "iOS 17", 5, 0.625), (1, "macOS 14", 3, 0.375)])
        self.check("SELECT * FROM library_devices_months ORDER BY position",
                   [(0, "2024-01"), (1, "2024-02")])
        self.check("SELECT * FROM library_devices_month_counts "
                   "ORDER BY month_position, model_position", [
                       (0, 0, "iPhone", 3), (0, 1, "Mac", 2), (1, 0, "iPhone", 2)])
    def test_missing_versus_zero_and_optional_sections(self):
        empty = make_empty_report()
        duckdb_library.write_library(self.con, empty)
        self.check("SELECT through_date, tracks, playlists FROM library_summary",
                   [(None, 0, 0)])
        self.check("SELECT * FROM library_addition_bounds", [(1, None, None, None, None)])
        self.check("SELECT * FROM library_growth_summary", [])
        self.check("SELECT * FROM library_favorites_summary", [(1, 0)])
        self.check("SELECT * FROM library_activity_summary",
                   [(1, None, None, 0, 0, 0, 0)])
        self.check("SELECT in_library_share, included_ms FROM library_listening_summary",
                   [(0.0, 0)])
        self.check("SELECT COUNT(*) FROM library_limitations", [(0,)])
        for table in ("library_additions_yearly", "library_additions_monthly",
                      "library_growth_monthly", "library_playlist_type_counts",
                      "library_playlist_largest", "library_playlist_recently_added",
                      "library_playlist_top_by_play_time", "library_favorites_type_counts",
                      "library_activity_yearly", "library_listening_top_artists",
                      "library_growth_peak_days", "library_composition_genres",
                      "library_playlist_curves", "library_playlist_curve_points",
                      "library_health_playback_engagement", "library_devices_summary"):
            self.check(f"SELECT COUNT(*) FROM {table}", [(0,)], table)
        empty["additions"]["tracksByYear"] = [{"year": "2024", "count": 0}]
        empty["extended"] = {
            "growth": {"totalDurationMs": 0, "totalHours": 0.0, "cumulativeByMonth": []},
            "devices": {"totalTransactions": 0, "byModel": [], "byOSVersion": [],
                        "byMonth": []}}
        empty["playlists"]["topByPlayTime"] = [{
            "title": "Zero Played", "trackCount": 0, "addedDate": None,
            "lastPlayedDate": None, "isFavorite": False, "isShared": False,
            "listenedMs": 0}]
        duckdb_library.write_library(self.con, empty)
        self.check("SELECT entity, year, count FROM library_additions_yearly",
                   [("tracks", "2024", 0)])
        self.check("SELECT COUNT(*) FROM library_additions_monthly", [(0,)])
        self.check("SELECT * FROM library_growth_summary", [(1, 0, 0.0)])
        self.check("SELECT * FROM library_devices_summary", [(1, 0)])
        self.check("SELECT COUNT(*) FROM library_composition_genres", [(0,)])
        self.check("SELECT listened_ms, representative_song_id, artwork_key "
                   "FROM library_playlist_top_by_play_time", [(0, None, None)])
    def test_actual_emitted_report_and_optional_extended(self):
        from amstats.reports import library_insights
        with duckdb.connect() as source:
            source.execute(
                (Path(__file__).resolve().parent.parent / "amstats" / "storage" / "schema.sql").read_text()
            )
            payload = library_insights.build_insights(source)
        duckdb_library.write_library(self.con, payload)
        self.check("SELECT tracks, playlists FROM library_summary", [(0, 0)])
        self.check("SELECT COUNT(*) FROM library_favorites_summary", [(1,)])
        self.check("SELECT COUNT(*) FROM library_activity_summary", [(1,)])
        self.check("SELECT COUNT(*) FROM library_listening_summary", [(1,)])
        self.check("SELECT COUNT(*) FROM library_listening_top_artists", [(0,)])
        self.check("SELECT COUNT(*) FROM library_devices_summary", [(1,)])
        self.check("SELECT COUNT(*) FROM library_composition_genres", [(0,)])
        self.assertGreater(self.rows("SELECT COUNT(*) FROM library_limitations")[0][0], 0)
        payload.pop("extended")
        duckdb_library.write_library(self.con, payload)
        self.check("SELECT COUNT(*) FROM library_devices_summary", [(0,)])
        self.check("SELECT COUNT(*) FROM library_growth_summary", [(0,)])
    def test_repeated_writes_and_caller_transaction(self):
        self.con.execute("CREATE TABLE keep_me (id INTEGER)")
        self.con.execute("INSERT INTO keep_me VALUES (9)")
        report = make_report()
        duckdb_library.write_library(self.con, report)
        duckdb_library.write_library(self.con, report)
        counts = tuple(self.rows(f"SELECT COUNT(*) FROM {name}")[0][0] for name in (
            "library_additions_yearly", "library_growth_monthly",
            "library_playlist_largest", "library_playlist_top_by_play_time",
            "library_favorites_summary", "library_activity_yearly",
            "library_listening_summary", "library_playlist_curves",
            "library_playlist_curve_points", "library_devices_month_counts"))
        self.assertEqual(counts, (8, 2, 2, 2, 1, 2, 1, 2, 4, 3))
        duckdb_library.write_library(self.con, make_empty_report())
        self.check("SELECT COUNT(*) FROM library_playlist_largest", [(0,)])
        self.check("SELECT COUNT(*) FROM library_growth_monthly", [(0,)])
        self.check("SELECT COUNT(*) FROM library_favorites_summary", [(1,)])
        self.check("SELECT COUNT(*) FROM library_activity_yearly", [(0,)])
        self.check("SELECT COUNT(*) FROM library_playlist_curves", [(0,)])
        self.check("SELECT id FROM keep_me", [(9,)])
        con = duckdb.connect()
        self.addCleanup(con.close)
        con.execute("CREATE TABLE keep_me (id INTEGER)")
        con.execute("INSERT INTO keep_me VALUES (11)")
        con.execute("BEGIN TRANSACTION")
        duckdb_library.write_library(con, make_report())
        con.execute("ROLLBACK")
        self.assertEqual(con.execute(
            "SELECT COUNT(*) FROM information_schema.tables "
            "WHERE table_name LIKE 'library_%'").fetchone()[0], 0)
        self.assertEqual(con.execute("SELECT id FROM keep_me").fetchall(), [(11,)])
        con.execute("BEGIN TRANSACTION")
        duckdb_library.write_library(con, make_report())
        con.execute("COMMIT")
        self.assertEqual(con.execute(
            "SELECT COUNT(*) FROM library_playlist_largest").fetchone()[0], 2)
if __name__ == "__main__":
    unittest.main()
