from amstats.ingestion import library
from tests.test_resolution import MusicFixture


class ReferenceTests(MusicFixture):
    def test_song_favorite_needs_catalog_id_and_matching_label(self):
        self.music(["Record"], [20000], ids=["100"])
        song = {"Favorite Type": "Song", "Item Reference": "100", "Item Description": "Credit - Test"}
        self.csv(library.FAVORITES_CSV, [
            dict(song, **{"Item Reference": "999"}),
            dict(song, **{"Item Description": "Credit - Other"}),
            song,
        ])
        self.resolve()
        self.assertEqual(self.query("SELECT target_ref, track_id IS NOT NULL FROM favorites ORDER BY row_id"),
                         [("999", False), ("100", False), ("100", True)])

    def test_ambiguous_playlist_reference_stays_unlinked(self):
        self.music(["Record", "Other"], [20000, 20000], ids=["100", "100"], codes=[None, None])
        self.archive(library.PLAYLISTS_ZIP, [{"Playlist Item Identifiers": ["100"]}])
        self.resolve()
        self.assertEqual(self.query("""SELECT item_id IS NOT NULL, track_id IS NOT NULL, match_reason
            FROM playlist_items"""), [(False, False, "unknown_or_conflicting_ref")])

    def test_playlist_reference_shared_by_one_track_links_track_not_item(self):
        self.music(["Record", "Record"], [20000, 20000], ids=["100", "100"], codes=[None, None])
        self.archive(library.PLAYLISTS_ZIP, [{"Playlist Item Identifiers": ["100"]}])
        self.resolve()
        self.assertEqual(self.query("SELECT item_id, track_id IS NOT NULL, match_reason FROM playlist_items"),
                         [(None, True, "catalog_ref")])

    def _public_playlists(self, rows):
        self.music(["Record"], [20000], ids=["100"])
        self.archive(library.PLAYLISTS_ZIP, [
            dict(row, **{"Container Type": "PLAYLIST", "Playlist Item Identifiers": ["1"]}) for row in rows])

    def test_favorite_matches_public_playlist_reference_with_label(self):
        self._public_playlists([{"Container Identifier": "11", "Title": "Mix", "Public Playlist Identifier": "pl.pub"}])
        fav = {"Favorite Type": "Playlist", "Item Reference": "pl.pub", "Item Description": "Mix"}
        self.csv(library.FAVORITES_CSV, [fav, dict(fav, **{"Item Description": "Other"})])
        self.resolve()
        self.assertEqual(self.query("SELECT playlist_id IS NOT NULL FROM favorites ORDER BY row_id"),
                         [(True,), (False,)])
        self.assertEqual(self.query("SELECT public_ref FROM playlists"), [("pl.pub",)])

    def test_public_reference_naming_two_playlists_stays_unlinked(self):
        self._public_playlists([
            {"Container Identifier": "11", "Title": "Mix", "Public Playlist Identifier": "pl.pub"},
            {"Container Identifier": "pl.pub", "Title": "Mix"}])
        self.csv(library.FAVORITES_CSV, [
            {"Favorite Type": "Playlist", "Item Reference": "pl.pub", "Item Description": "Mix"}])
        self.resolve()
        self.assertEqual(self.query("SELECT playlist_id IS NOT NULL FROM favorites"), [(False,)])

    def test_play_activity_context_matches_public_playlist_reference(self):
        self._public_playlists([{"Container Identifier": "11", "Title": "Mix", "Public Playlist Identifier": "pl.pub"}])
        self.csv(library.PLAY_ACTIVITY_CSV, [{
            "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
            "Event Start Timestamp": "2026-01-01T12:00:00Z", "Event End Timestamp": "2026-01-01T12:00:20Z",
            "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "20000", "Song Name": "Test",
            "Media Duration In Milliseconds": "20000", "Container Type": "PLAYLIST",
            "Container iTunes Playlist ID": "pl.pub"}])
        self.resolve()
        self.assertEqual(self.query("SELECT playlist_id IS NOT NULL FROM activity_events"), [(True,)])
