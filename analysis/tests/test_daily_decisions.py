import duckdb

from amstats.ingestion import library
from amstats.identity import daily
from tests.test_resolution import MusicFixture


def decision_db(base):
    """Synthetic daily_base plus the propose/decide temp tables."""
    db = duckdb.connect()
    db.execute("""CREATE TEMP TABLE daily_base(raw_track_id VARCHAR, anchor BIGINT,
                  rule VARCHAR, candidate BIGINT)""")
    db.executemany("INSERT INTO daily_base VALUES (?,?,?,?)", base)
    daily._create_decision_tables(db)
    return db


class DecisionLayerTests(MusicFixture):
    def decided(self, db):
        return dict((r, (rule, c)) for r, rule, c in db.execute(
            "SELECT raw_track_id, rule, candidate FROM daily_decided").fetchall())

    def test_lowest_tier_wins_and_base_survives_without_proposals(self):
        db = decision_db([("a", 1, "credit_conflict", 10), ("b", 2, "credit_conflict", 11)])
        daily._propose(db, 2, [("a", "typed_id_artist_duration", 10)])
        daily._propose(db, 1, [("a", "typed_id_and_masked_title", 12)])
        self.assertEqual(self.decided(db), {"a": ("typed_id_and_masked_title", 12),
                                            "b": ("credit_conflict", 11)})

    def test_purchase_recovery_beats_daily_only_and_conflict_stays_otherwise(self):
        db = decision_db([("a", 1, "identifier_conflict", None),
                          ("b", 2, "identifier_conflict", None),
                          ("c", 3, "identifier_conflict", None)])
        daily._propose(db, 3, [("a", "purchase_repeated_credit", 50), ("b", "daily_only", None)])
        daily._propose(db, 4, [("a", "daily_only", None)])
        self.assertEqual(self.decided(db), {"a": ("purchase_repeated_credit", 50),
                                            "b": ("daily_only", None),
                                            "c": ("identifier_conflict", None)})

    def test_supplement_link_requires_daily_only(self):
        db = decision_db([("100", 1, "daily_only", None), ("101", 2, "credit_conflict", 5),
                          ("102", 3, "identifier_conflict", None)])
        db.execute("""
            CREATE TEMP TABLE st_observations AS SELECT * FROM (VALUES
              (1,'t','Credit','t'),(2,'t','Credit','t'),(3,'t','Credit','t'))
              v(row_id,title_key,artist,x);
            CREATE TEMP TABLE recovered_credits(anchor BIGINT, artist VARCHAR, title VARCHAR,
                                                title_key VARCHAR, original_rule VARCHAR);
            CREATE TEMP TABLE supplement_promoted AS SELECT * FROM (VALUES
              ('100',900,'t','Credit','credit','itunes_lookup_us'),
              ('101',901,'t','Credit','credit','itunes_lookup_us'),
              ('102',902,'t','Credit','credit','itunes_lookup_us'))
              v(catalog_id,target,title_key,artist,artist_key,origin);
        """)
        daily._propose(db, 3, [("102", "daily_only", None)])  # recovered conflict is daily_only
        self.assertEqual(daily._propose_supplement_links(db),
                         [("100", "itunes_lookup_us", 900), ("102", "itunes_lookup_us", 902)])
        daily._propose(db, 3, [("102", "purchase_repeated_credit", 50)])
        daily._propose(db, 1, [("102", "typed_id_and_credit", 7)])
        self.assertEqual([r for r, *_ in daily._propose_supplement_links(db)], ["100"])

    def test_unresolved_conflict_stays_unlinked_end_to_end(self):
        self.music(["Record"], [20000])
        self.csv(library.DAILY_TRACKS_CSV, [{"Media type": "AUDIO", "Date Played": "20250102",
            "Hours": "0", "Track Description": "Credit - Unrelated", "Track Identifier": "100",
            "Play Count": "2"}])
        self.resolve()
        self.assertEqual(self.query("SELECT match_reason, track_id FROM daily_track_counts"),
                         [("credit_conflict", None)])
        self.assertEqual(self.query("SELECT count(*) FROM tracks WHERE recording_reason='daily_only'"),
                         [(0,)])
