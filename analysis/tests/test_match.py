"""Focused unit tests for amstats.identity.match and evidence match-key tables."""

import duckdb

from amstats.identity import evidence, match


def test_artist_set_tokens_and_key_order_insensitive():
    assert match.artist_set_tokens("Artist B & Artist A") == ("artist a", "artist b")
    assert match.artist_set_tokens("Artist A, Artist B") == ("artist a", "artist b")
    assert match.artist_set_tokens("Artist A and Artist A") is None
    assert match.artist_set_tokens("Solo Artist") is None
    assert match.artists_same_set("Artist A & Artist B", "Artist B, Artist A")
    assert not match.artists_same_set("Artist A & Artist B", "Artist A")
    assert match.artist_set_key("Artist A & Artist B") == match.artist_set_key("Artist B, Artist A")
    assert match.artist_set_key("Artist A & Artist B") != match.artist_set_key("Artist A")
    assert match.artist_set_key(None) is None
    assert match.artist_set_key("   ") is None


def test_stacked_and_single_trailing_qualifiers():
    uebok = "uebok (feat. instasamka) [vip]"
    rebound = "rebound! (feat. datpiffmafia) [offline]"
    assert match.strip_trailing_qual(uebok) == "uebok"
    assert match.trailing_qual(uebok) == " (feat. instasamka) [vip]"
    assert match.strip_trailing_qual(rebound) == "rebound!"
    assert match.trailing_qual(rebound) == " (feat. datpiffmafia) [offline]"
    assert match.trailing_qual("plain song") is None
    assert match.strip_trailing_qual("plain song") == "plain song"
    assert match.strip_single_trailing_qual("song (a) [b]") == "song (a)"
    assert match.strip_single_trailing_qual("song (live)") == "song"
    assert match.strip_single_trailing_qual("(live)") is None
    assert match.strip_single_trailing_qual(" (live)") is None
    assert match.strip_single_trailing_qual("song ()") is None


def test_masked_and_purchase_masked_title_match():
    assert match.masked_title_match("f**k it", "fuck it")
    assert match.masked_title_match("fuck it", "f**k it")
    assert match.masked_title_match("(s**t)/b***h", "(shit)/bitch")
    assert not match.masked_title_match("f**k it", "f**k it")
    assert not match.masked_title_match("a**b", "aabb")
    assert match.purchase_masked_title_match("s**t song", "shit song")
    assert not match.purchase_masked_title_match("s**t", "shit")
    assert not match.purchase_masked_title_match("s**t song", "s**t song")


def test_formatting_equivalence_and_album_markers():
    assert match.titles_formatting_equivalent("Song (feat. B)", "Song")
    assert not match.titles_formatting_equivalent("Song (Remix)", "Song")
    assert match.artists_formatting_equivalent("Artist A", "Artist A & Artist B")
    assert not match.artists_formatting_equivalent("Artist A", "Artist B & Artist A")
    assert match.albums_formatting_equivalent("Album - Single", "Album")
    assert match.albums_formatting_equivalent("Album (Deluxe Edition)", "Album")
    assert match.related_albums("Album", "Album: Expanded")
    assert match.is_edition_album_label("album (extended version)")
    assert match.is_edition_album_label("red (red version)")
    assert not match.is_edition_album_label("red (taylors version)")
    assert not match.is_edition_album_label("album (live)")
    assert match.has_master_conflict("album (live)", "song")
    assert not match.has_master_conflict("album (deluxe version)", "song")
    assert match.has_version_album_marker("album (remastered)")
    assert match.has_audio_variant_risk("song (remix)")
    assert not match.has_audio_variant_risk("song (vip)")
    assert match.extract_edition("Album Deluxe Edition") == "Deluxe"
    assert match.extract_version_label("Song (Live)") == "Live"
    assert match.strip_version_suffix("song (live)") == "song"


def test_is_compatible_shadow():
    assert match.is_compatible_shadow(
        200000, 200800,
        shadow_artist="a", target_artist="a",
        shadow_title="t", target_title="t",
        shadow_explicit=True, target_explicit=True,
    )
    assert not match.is_compatible_shadow(
        200000, 201500, shadow_artist="a", target_artist="a",
    )
    assert not match.is_compatible_shadow(
        200000, 200000, shadow_artist="a", target_artist="b",
    )
    assert not match.is_compatible_shadow(
        200000, 200000, shadow_artist=None, target_artist="a",
        shadow_explicit=False, target_explicit=True,
    )
    assert match.is_compatible_shadow(
        200000, 200000, shadow_artist=None, target_artist="a",
        shadow_title=None, target_title="t",
        shadow_explicit=None, target_explicit=True,
    )


def test_evidence_builds_obs_match_keys_and_masked_title_pairs():
    db = duckdb.connect(":memory:")
    try:
        db.execute("""
            CREATE TEMP TABLE st_sources(source_id BIGINT, source_kind VARCHAR, availability VARCHAR);
            CREATE TEMP TABLE st_source_rows(row_id BIGINT, source_id BIGINT, disposition VARCHAR, reason VARCHAR);
            CREATE TEMP TABLE st_observations(
                row_id BIGINT, title VARCHAR, title_key VARCHAR,
                artist VARCHAR, artist_key VARCHAR, album VARCHAR, album_key VARCHAR,
                genre VARCHAR, duration_ms BIGINT, isrc VARCHAR, explicit_flag BOOLEAN,
                disc_no INT, track_no INT, release_date DATE, description VARCHAR
            );
            CREATE TEMP TABLE st_track_identifiers(row_id BIGINT, namespace VARCHAR, external_id VARCHAR);
            CREATE TEMP TABLE st_activity_events(event_id BIGINT);
            CREATE TEMP TABLE st_library_items(row_id BIGINT, item_kind VARCHAR);

            INSERT INTO st_sources VALUES
                (1, 'activity', 'available'),
                (2, 'library', 'available'),
                (3, 'itunes_lookup_us', 'available'),
                (4, 'other', 'available');
            INSERT INTO st_source_rows VALUES
                (10, 1, 'included', ''),
                (11, 1, 'included', ''),
                (20, 2, 'included', ''),
                (30, 3, 'included', ''),
                (40, 4, 'included', '');
            INSERT INTO st_observations VALUES
                (10, 'Uebok (feat. Instasamka) [VIP]', 'uebok (feat. instasamka) [vip]',
                     'B & A', 'b & a', 'Alb (Live)', 'alb (live)', NULL, 200000, NULL, NULL, NULL, NULL, NULL, NULL),
                (11, 'Shit Song', 'shit song',
                     'A', 'a', 'Mask Alb', 'mask alb', NULL, 180000, NULL, NULL, NULL, NULL, NULL, NULL),
                (20, 'S**t Song', 's**t song',
                     'A', 'a', 'Mask Alb', 'mask alb', NULL, 180000, NULL, NULL, NULL, NULL, NULL, NULL),
                (30, 'F**k It (Remix)', 'f**k it (remix)',
                     'A, B', 'a, b', 'Mask Alb', 'mask alb', NULL, 180000, NULL, NULL, NULL, NULL, NULL, NULL),
                (40, 'Unused', 'unused',
                     'X', 'x', 'Unused Alb', 'unused alb', NULL, 1000, NULL, NULL, NULL, NULL, NULL, NULL);
            INSERT INTO st_activity_events VALUES (10), (11);
            INSERT INTO st_library_items VALUES (20, 'track');
        """)
        evidence.build(db)

        keys = {
            row[0]: row[1:]
            for row in db.execute("SELECT * FROM ev_obs_match_keys ORDER BY row_id").fetchall()
        }
        assert set(keys) == {10, 11, 20, 30}
        assert keys[10] == (match.artist_set_key("B & A"), "alb", "uebok", True, False)
        assert keys[11] == ("a", "mask alb", "shit song", False, None)
        assert keys[20] == ("a", "mask alb", "s**t song", False, None)
        assert keys[30] == (match.artist_set_key("A, B"), "mask alb", "f**k it", False, True)

        pairs = db.execute("SELECT * FROM ev_masked_title_pairs ORDER BY 1, 2, 3").fetchall()
        assert pairs == [("mask alb", "shit song", "s**t song")]

        evidence.drop(db)
        remaining = db.execute(
            "SELECT table_name FROM duckdb_tables() WHERE temporary AND table_name IN ('ev_obs_match_keys','ev_masked_title_pairs')"
        ).fetchall()
        assert remaining == []
    finally:
        db.close()
