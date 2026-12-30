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
