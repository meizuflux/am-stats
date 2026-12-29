import datetime as dt

from tests import test_resolution as fixtures
from amstats.ingestion import library
from amstats.storage import songs


class SongTests(fixtures.MusicFixture):
    def prepare(self, codes=None):
        self.music(["Record", "Test - Single"], [20000, 20500], codes=codes)
        self.csv(library.PLAY_ACTIVITY_CSV, [
            self.event, dict(self.event, **{"Album Name": "Test - Single"})])
        daily = {"Media type":"AUDIO", "Date Played":"20250102", "Hours":"0",
                 "Track Description":"Credit - Test", "Track Identifier":"100",
                 "Play Count":"3", "Skip Count":"0"}
        self.csv(library.DAILY_TRACKS_CSV, [
            daily, dict(daily, **{"Track Identifier":"101", "Play Count":"5", "Hours":"2"})])
        self.resolve()
        songs.install(self.db)

    def test_song_keeps_releases_and_positions(self):
        self.prepare()
        song = songs.detail(self.db, 2)
        self.assertEqual(song["totals"], dict(plays=8, skips=0, reported_ms=None, activity_ms=40000))
        self.assertEqual([x["plays"] for x in song["releases"]], [3, 5])
        self.assertEqual([x["position"] for x in song["positions"]], [1, 2])
        self.assertEqual([x["membership"] for x in song["items"]], ["saved","saved"])
        self.assertEqual(song["source"][0]["day"], dt.date(2025,1,2))
        self.assertEqual(song["local"][0]["day"], dt.date(2025,1,1))
        self.assertEqual(song["unallocated"][0]["plays"], 5)
        self.assertEqual(song["totals"], songs.detail(self.db,1)["totals"])

    def test_probable_pair_is_review_only(self):
        self.prepare([None,None])
        left, right = (songs.detail(self.db, i) for i in (1,2))
        self.assertEqual(left["totals"]["plays"], 3)
        self.assertEqual(right["totals"]["plays"], 5)
        self.assertEqual(left["candidates"][0]["status"], "probable")
        self.assertEqual(right["positions"], [])
        with self.assertRaises(KeyError):
            songs.detail(self.db,99999)

    def test_direct_recording_is_counted_once_without_release(self):
        self.music(["Record","Record"], [20000,20000])
        self.resolve()
        songs.install(self.db)
        result = songs.detail(self.db,1)
        self.assertEqual(result["totals"]["activity_ms"],20000)
        self.assertEqual(result["without_track"]["activity_ms"],20000)
        self.assertEqual([r["activity_ms"] for r in result["releases"]], [None,None])

    def test_local_reported_and_unknown_gap(self):
        self.music(["Record"],[20000])
        self.csv(library.DAILY_TRACKS_CSV,[{"Media type":"AUDIO","Date Played":date,
            "Hours":"0","Track Description":"Credit - Test","Track Identifier":"100",
            "Play Duration Milliseconds":"567"} for date in ("20250102","20250104")])
        self.resolve()
        songs.install(self.db)
        self._certify(1, "local", "reported_ms", "2025-01-01", "2025-01-01")
        self._set_coverage("2025-01-01", "local", "reported_ms", "complete", "fixture", 1)
        self.assertEqual(self.query("""SELECT amount,state FROM v_day_measures WHERE
            basis='local' AND measure='reported_ms' AND day='2025-01-01'"""),[(567,"complete")])
        self.assertEqual(self.query("""SELECT amount,state FROM v_day_measures WHERE
            basis='source' AND measure='plays' AND day='2025-01-03'"""),[(None,"unknown")])
        self.assertEqual(self.query("SELECT activity_ms FROM v_song_activity_months"),[(20000,)])

    def test_artist_filter_is_nonmultiplying(self):
        self.music(["Record","Record"],[20000,20000])
        self.resolve()
        songs.install(self.db)
        artist = self.query("SELECT artist_id FROM artists")[0][0]
        self.db.execute("""INSERT INTO track_artists SELECT track_id,2,artist_id,credited_as,'guest'
                            FROM track_artists WHERE credit_no=1""")
        self.assertEqual(songs.rankings(self.db,artist_id=artist)[0]["activity_ms"],20000)
        self.assertEqual(songs.rankings(self.db,first="2025-01-02")[0]["activity_ms"],None)

    def test_unverified_month_vs_certified_silence(self):
        self.prepare()
        self.assertEqual(self.query("""SELECT observed_days, unknown_days, complete
            FROM v_month_coverage
            WHERE month_start='2025-01-01' AND basis='source' AND measure='plays'"""),[(1,30,False)])
        self._certify(1, "source", "plays", "2025-01-01", "2025-01-01")
        self._set_coverage("2025-01-01", "source", "plays", "complete", "fixture", 1)
        self.assertEqual(self.query("""SELECT amount,state FROM v_day_measures
            WHERE day='2025-01-01' AND basis='source' AND measure='plays'"""),[(0,"complete")])

    def test_null_measure_does_not_claim_observed_subtotal(self):
        self.music(["Record"], [20000])
        self.csv(library.DAILY_TRACKS_CSV, [{
            "Media type": "AUDIO", "Date Played": "20250102", "Hours": "0",
            "Track Description": "Credit - Test", "Track Identifier": "100",
            "Play Duration Milliseconds": "567"}])
        self.resolve()
        songs.install(self.db)
        self.assertEqual(self.query("""SELECT day,state,reason FROM coverage
            WHERE basis='source' AND measure='plays' ORDER BY day"""), [
                (dt.date(2025,1,1), "unknown", "no_observations"),
                (dt.date(2025,1,2), "unknown", "no_observations")])
        self.assertEqual(self.query("""SELECT day,amount,state,reason FROM v_day_measures
            WHERE basis='source' AND measure='plays' ORDER BY day"""), [
                (dt.date(2025,1,1), None, "unknown", "no_observations"),
                (dt.date(2025,1,2), None, "unknown", "no_observations")])
        self.assertEqual(self.query("""SELECT observed_days,unknown_days,gap_days,complete
            FROM v_month_coverage WHERE basis='source' AND measure='plays'"""),
            [(0,31,0,False)])
        self.assertEqual(self.query("""SELECT day,state,reason FROM coverage
            WHERE basis='source' AND measure='reported_ms' ORDER BY day"""), [
                (dt.date(2025,1,1), "unknown", "outside_observed_range"),
                (dt.date(2025,1,2), "partial", "observed_subtotal")])
        self.assertEqual(self.query("""SELECT day,amount,state,reason FROM v_day_measures
            WHERE basis='source' AND measure='reported_ms' ORDER BY day"""), [
                (dt.date(2025,1,1), None, "unknown", "outside_observed_range"),
                (dt.date(2025,1,2), 567, "partial", "observed_subtotal")])
        self.assertEqual(self.query("""SELECT observed_days,unknown_days,gap_days,complete
            FROM v_month_coverage WHERE basis='source' AND measure='reported_ms'"""),
            [(1,30,0,False)])

    def test_mixed_null_rows_keep_observed_day_partial(self):
        self.music(["Record"], [20000])
        row = {"Media type": "AUDIO", "Date Played": "20250102", "Hours": "0",
               "Track Description": "Credit - Test", "Track Identifier": "100",
               "Play Count": "", "Play Duration Milliseconds": ""}
        self.csv(library.DAILY_TRACKS_CSV, [
            dict(row, **{"Play Duration Milliseconds": "567"}),
            dict(row, **{"Play Count": "3"})])
        self.resolve()
        songs.install(self.db)
        self.assertEqual(self.query("""SELECT day,state,reason FROM coverage
            WHERE basis='source' AND measure='plays' ORDER BY day"""), [
                (dt.date(2025,1,1), "unknown", "outside_observed_range"),
                (dt.date(2025,1,2), "partial", "observed_subtotal")])
        self.assertEqual(self.query("""SELECT day,amount,state,reason FROM v_day_measures
            WHERE basis='source' AND measure='plays' ORDER BY day"""), [
                (dt.date(2025,1,1), None, "unknown", "outside_observed_range"),
                (dt.date(2025,1,2), 3, "partial", "observed_subtotal")])
        self.assertEqual(self.query("""SELECT observed_days,unknown_days,gap_days,complete
            FROM v_month_coverage WHERE basis='source' AND measure='plays'"""),
            [(1,30,0,False)])

    def test_typed_target_constraints(self):
        import duckdb
        self.prepare()
        for statement in [
            """INSERT INTO library_items(item_id,row_id,item_kind,track_id)
               SELECT 999,event_id,'album',1 FROM activity_events LIMIT 1""",
            """INSERT INTO favorites(row_id,track_id,album_id,favorite_type)
               SELECT event_id,1,album_id,'song' FROM activity_events CROSS JOIN albums LIMIT 1"""]:
            with self.assertRaises(duckdb.ConstraintException):
                self.db.execute(statement)

    def _certify(self, evidence_id, basis, measure, first_day, last_day, *,
                 origin="fixture_cert", rule_code="complete_export", independent=True):
        self.db.execute("""
            INSERT INTO coverage_evidence(evidence_id,source_id,origin,rule_code,basis,measure,first_day,last_day,independent)
            VALUES (?,NULL,?,?,?,?,?,?,?)
        """, [evidence_id, origin, rule_code, basis, measure, first_day, last_day, independent])

    def _set_coverage(self, day, basis, measure, state, reason, evidence_id=None):
        # DuckDB 1.1.3 rejects UPDATE on PK+FK rows; replace via DELETE + INSERT.
        self.db.execute("""
            DELETE FROM coverage WHERE day=?::DATE AND basis=? AND measure=?
        """, [day, basis, measure])
        self.db.execute("""
            INSERT INTO coverage(day,basis,measure,state,reason,evidence_id)
            VALUES (?::DATE,?,?,?,?,?)
        """, [day, basis, measure, state, reason, evidence_id])

    def test_month_and_day_outside_loaded_span(self):
        self.music(["Record"], [20000])
        daily = {"Media type": "AUDIO", "Hours": "0", "Track Description": "Credit - Test",
                 "Track Identifier": "100", "Play Count": "2", "Skip Count": ""}
        self.csv(library.DAILY_TRACKS_CSV, [
            dict(daily, **{"Date Played": "20250115"}),
            dict(daily, **{"Date Played": "20250310"}),
        ])
        self.resolve()
        songs.install(self.db)
        # Dec 2024 and Apr 2025 are outside observed range; Feb 2025 is an internal gap.
        months = self.query("""
            SELECT month_start, observed_days, unknown_days, gap_days, outside_range_days,
                   no_observation_days, complete
            FROM month_coverage('2024-12-01'::DATE, '2025-04-01'::DATE)
            WHERE basis='source' AND measure='plays'
            ORDER BY month_start
        """)
        self.assertEqual(months, [
            (dt.date(2024, 12, 1), 0, 31, 0, 31, 0, False),
            (dt.date(2025, 1, 1), 1, 30, 16, 14, 0, False),
            (dt.date(2025, 2, 1), 0, 28, 28, 0, 0, False),
            (dt.date(2025, 3, 1), 1, 30, 9, 21, 0, False),
            (dt.date(2025, 4, 1), 0, 30, 0, 30, 0, False),
        ])
        skips = self.query("""
            SELECT observed_days, unknown_days, gap_days, outside_range_days, no_observation_days, complete
            FROM month_coverage('2024-12-01'::DATE, '2024-12-01'::DATE)
            WHERE basis='source' AND measure='skips'
        """)
        self.assertEqual(skips, [(0, 31, 0, 0, 31, False)])
        days = self.query("""
            SELECT day, amount, state, reason
            FROM day_measures('2024-12-31'::DATE, '2025-04-01'::DATE)
            WHERE basis='source' AND measure='plays'
              AND day IN ('2024-12-31','2025-01-15','2025-02-10','2025-03-10','2025-04-01')
            ORDER BY day
        """)
        self.assertEqual(days, [
            (dt.date(2024, 12, 31), None, "unknown", "outside_observed_range"),
            (dt.date(2025, 1, 15), 2, "partial", "observed_subtotal"),
            (dt.date(2025, 2, 10), None, "unknown", "unverified_gap"),
            (dt.date(2025, 3, 10), 2, "partial", "observed_subtotal"),
            (dt.date(2025, 4, 1), None, "unknown", "outside_observed_range"),
        ])

    def test_complete_requires_independent_evidence(self):
        import duckdb
        self.prepare()
        with self.assertRaises(duckdb.ConstraintException):
            self.db.execute("""
                INSERT INTO coverage(day,basis,measure,state,reason)
                VALUES ('2025-01-03','source','plays','complete','unproven')
            """)
        with self.assertRaises(duckdb.ConstraintException):
            self.db.execute("""
                UPDATE coverage SET state='complete', reason='unproven'
                WHERE day='2025-01-01' AND basis='source' AND measure='plays'
            """)
        with self.assertRaises(duckdb.ConstraintException):
            self.db.execute("""
                INSERT INTO coverage(day,basis,measure,state,reason,evidence_id)
                VALUES ('2025-01-03','source','plays','complete','missing_fk',999)
            """)
        with self.assertRaises(duckdb.ConstraintException):
            self._certify(1, "source", "plays", "2025-01-01", "2025-01-01", independent=False)

        # Valid independent evidence authorizes a silent zero.
        self._certify(1, "source", "plays", "2025-01-01", "2025-01-01")
        self._set_coverage("2025-01-01", "source", "plays", "complete", "certified_zero", 1)
        self.assertEqual(self.query("""
            SELECT amount, state, reason FROM v_day_measures
            WHERE day='2025-01-01' AND basis='source' AND measure='plays'
        """), [(0, "complete", "certified_zero")])
        self.assertEqual(self.query("""
            SELECT amount, state, reason FROM day_measures('2025-01-01'::DATE, '2025-01-01'::DATE)
            WHERE basis='source' AND measure='plays'
        """), [(0, "complete", "certified_zero")])

        # Mismatched evidence (wrong measure/day range) cannot authorize complete or zero.
        self._certify(2, "source", "skips", "2025-01-01", "2025-01-01")
        self._set_coverage("2025-01-03", "source", "plays", "complete", "wrong_evidence", 2)
        self.assertEqual(self.query("""
            SELECT amount, state, reason FROM v_day_measures
            WHERE day='2025-01-03' AND basis='source' AND measure='plays'
        """), [(None, "unknown", "invalid_coverage_evidence")])
        self.assertEqual(self.query("""
            SELECT amount, state, reason FROM day_measures('2025-01-03'::DATE, '2025-01-03'::DATE)
            WHERE basis='source' AND measure='plays'
        """), [(None, "unknown", "invalid_coverage_evidence")])

    def test_unallocated_local_day_marks_affected_days_partial(self):
        self.music(["Record"], [20000])
        daily = {"Media type": "AUDIO", "Date Played": "20250105", "Hours": "2",
                 "Track Description": "Credit - Test", "Track Identifier": "100",
                 "Play Count": "5", "Skip Count": "0"}
        self.csv(library.DAILY_TRACKS_CSV, [daily])
        self.resolve(verified=True)
        songs.install(self.db)
        # source_day=2025-01-05 (unmatched) marks [2025-01-03..2025-01-06] partial for plays/skips.
        self._certify(1, "local", "plays", "2025-01-01", "2025-01-06")
        self._set_coverage("2025-01-04", "local", "plays", "complete", "certified", 1)
        self._set_coverage("2025-01-01", "local", "plays", "complete", "certified", 1)
        rows = self.query("""
            SELECT day, amount, state, reason
            FROM day_measures('2025-01-01'::DATE, '2025-01-07'::DATE)
            WHERE basis='local' AND measure='plays'
            ORDER BY day
        """)
        self.assertEqual(rows, [
            (dt.date(2025, 1, 1), 0, "complete", "certified"),
            (dt.date(2025, 1, 2), None, "unknown", "no_observations"),
            (dt.date(2025, 1, 3), None, "partial", "unallocated_local_day"),
            (dt.date(2025, 1, 4), None, "partial", "unallocated_local_day"),
            (dt.date(2025, 1, 5), None, "partial", "unallocated_local_day"),
            (dt.date(2025, 1, 6), None, "partial", "unallocated_local_day"),
            (dt.date(2025, 1, 7), None, "unknown", "no_observations"),
        ])
        # Unallocated row has reported_ms=NULL, so local/reported_ms and local/activity_ms stay unaffected.
        self.assertEqual(self.query("""
            SELECT state FROM day_measures('2025-01-04'::DATE, '2025-01-04'::DATE)
            WHERE basis='local' AND measure='reported_ms'
        """), [("unknown",)])
        self.assertEqual(self.query("""
            SELECT state FROM day_measures('2025-01-04'::DATE, '2025-01-04'::DATE)
            WHERE basis='source' AND measure='plays'
        """), [("unknown",)])

    def test_unverified_clock_unallocated_blocks_all_local_days(self):
        self.music(["Record"], [20000])
        self.resolve(verified=False)
        songs.install(self.db)
        self._certify(1, "local", "plays", "2025-01-01", "2025-01-01")
        self._set_coverage("2025-01-01", "local", "plays", "complete", "certified", 1)
        self.assertEqual(self.query("""
            SELECT amount, state, reason FROM v_day_measures
            WHERE day='2025-01-01' AND basis='local' AND measure='plays'
        """), [(None, "partial", "unallocated_unbounded")])
        self.assertEqual(self.query("""
            SELECT amount, state, reason FROM day_measures('2025-06-01'::DATE, '2025-06-01'::DATE)
            WHERE basis='local' AND measure='plays'
        """), [(None, "partial", "unallocated_unbounded")])

    def test_required_source_parts_block_complete(self):
        self.prepare()
        self.db.execute("""
            INSERT INTO sources(source_id,source_kind,part,availability,date_rule,first_day,last_day,rows_seen)
            VALUES (99,'daily',1,'missing','utc_end_to_local_start',NULL,NULL,NULL)
        """)
        self.assertEqual(self.query("""
            SELECT basis, measure, required_part_count, available_part_count, required_sources_available
            FROM v_measure_sources ORDER BY basis, measure
        """), [
            ("local", "activity_ms", 1, 1, True),
            ("local", "plays", 3, 2, False),
            ("local", "reported_ms", 3, 2, False),
            ("local", "skips", 3, 2, False),
            ("source", "plays", 2, 1, False),
            ("source", "reported_ms", 2, 1, False),
            ("source", "skips", 2, 1, False),
        ])
        self._certify(1, "source", "plays", "2025-01-01", "2025-01-01")
        self._set_coverage("2025-01-01", "source", "plays", "complete", "certified", 1)
        self.assertEqual(self.query("""
            SELECT amount, state, reason FROM v_day_measures
            WHERE day='2025-01-01' AND basis='source' AND measure='plays'
        """), [(None, "partial", "incomplete_required_sources")])
        self.assertEqual(self.query("""
            SELECT required_sources_available, complete FROM v_month_coverage
            WHERE month_start='2025-01-01' AND basis='source' AND measure='plays'
        """), [(False, False)])
        self.db.execute("UPDATE sources SET availability='available' WHERE source_id=99")
        self.assertEqual(self.query("""
            SELECT amount, state, reason FROM v_day_measures
            WHERE day='2025-01-01' AND basis='source' AND measure='plays'
        """), [(0, "complete", "certified")])

    def test_repeated_install_is_idempotent_and_preserves_certified_rows(self):
        self.prepare()
        self._certify(1, "source", "plays", "2025-01-01", "2025-01-01")
        self._set_coverage("2025-01-01", "source", "plays", "complete", "certified", 1)
        first = self.query("SELECT * FROM coverage ORDER BY day, basis, measure")
        songs.install(self.db)
        songs.install(self.db)
        second = self.query("SELECT * FROM coverage ORDER BY day, basis, measure")
        self.assertEqual(first, second)
        self.assertEqual(self.query("""
            SELECT state, evidence_id FROM coverage
            WHERE day='2025-01-01' AND basis='source' AND measure='plays'
        """), [("complete", 1)])

    def test_empty_database_install_and_range_query(self):
        import duckdb
        from pathlib import Path
        empty = duckdb.connect()
        self.addCleanup(empty.close)
        empty.execute(Path("analysis/amstats/storage/schema.sql").read_text())
        songs.install(empty)
        self.assertEqual(empty.execute("SELECT count(*) FROM coverage").fetchone(), (0,))
        # Without registered sources rows, required sources are unavailable.
        self.assertEqual(empty.execute("""
            SELECT observed_days, unknown_days, gap_days, outside_range_days,
                   no_observation_days, required_sources_available, complete
            FROM month_coverage('2025-01-01'::DATE, '2025-01-01'::DATE)
            WHERE basis='source' AND measure='plays'
        """).fetchall(), [(0, 31, 0, 0, 0, False, False)])
        self.assertEqual(empty.execute("""
            SELECT DISTINCT state, reason
            FROM day_measures('2025-01-01'::DATE, '2025-01-03'::DATE)
            WHERE basis='source' AND measure='plays'
        """).fetchall(), [("unknown", "incomplete_required_sources")])
        # Once the daily source is registered available with zero observations, reason is no_observations.
        empty.execute("""
            INSERT INTO sources(source_id,source_kind,part,availability,date_rule,first_day,last_day,rows_seen)
            VALUES (1,'daily',0,'available','utc_end_to_local_start',NULL,NULL,0)
        """)
        self.assertEqual(empty.execute("""
            SELECT observed_days, unknown_days, gap_days, outside_range_days,
                   no_observation_days, required_sources_available, complete
            FROM month_coverage('2025-01-01'::DATE, '2025-01-01'::DATE)
            WHERE basis='source' AND measure='plays'
        """).fetchall(), [(0, 31, 0, 0, 31, True, False)])

    def test_aggregate_columns_are_bigint(self):
        self.prepare()
        expected_bigint = {
            "v_day_measures": ("amount",),
            "v_library_membership": ("activity_ms",),
            "v_library_track_activity": ("item_count", "saved_item_count", "playlist_only_item_count",
                                         "unknown_item_count", "unique_activity_ms",
                                         "shared_activity_ms", "matched_activity_ms"),
            "v_release_totals": ("plays", "skips", "reported_ms", "activity_ms"),
            "v_song_activity_months": ("activity_ms",),
            "v_song_months": ("plays", "skips", "reported_ms"),
            "v_song_totals": ("plays", "skips", "reported_ms", "activity_ms"),
            "v_unattributed": ("plays", "skips", "reported_ms", "activity_ms"),
            "v_month_coverage": ("observed_days", "unknown_days", "gap_days",
                                 "outside_range_days", "no_observation_days",
                                 "partial_days", "unallocated_days"),
            "v_measure_sources": ("required_part_count", "available_part_count"),
            "v_artist_credit_multiplicity": ("artist_count",),
        }
        for view, cols in expected_bigint.items():
            types = dict(self.query(f"SELECT column_name, column_type FROM (DESCRIBE {view})"))
            for col in cols:
                self.assertEqual(types[col], "BIGINT", f"{view}.{col} was {types[col]}")
        dm_types = dict(self.query(
            "SELECT column_name, column_type FROM (DESCRIBE SELECT * FROM day_measures('2025-01-01'::DATE,'2025-01-02'::DATE))"))
        self.assertEqual(dm_types["amount"], "BIGINT")
        for sql in (
            f"SELECT {songs.SUMS} FROM v_song_facts",
            "SELECT sum(plays)::BIGINT AS plays FROM v_counts",
        ):
            pass
        cur = self.db.execute(f"SELECT {songs.SUMS} FROM v_song_facts")
        desc_types = dict(self.db.execute(
            f"SELECT column_name, column_type FROM (DESCRIBE SELECT {songs.SUMS} FROM v_song_facts)").fetchall())
        self.assertEqual(desc_types, {k: "BIGINT" for k in ("plays", "skips", "reported_ms", "activity_ms")})
        cur.fetchall()

    def test_artist_credit_multiplicity_flags_non_additive(self):
        self.music(["Record"], [20000])
        self.resolve()
        songs.install(self.db)
        artist1 = self.query("SELECT artist_id FROM artists")[0][0]
        # Duplicate role for the same artist is NOT multi-credit.
        self.db.execute("""
            INSERT INTO track_artists SELECT track_id, 2, artist_id, credited_as, 'guest'
            FROM track_artists WHERE credit_no=1
        """)
        self.assertEqual(self.query("""
            SELECT DISTINCT artist_count, is_multi_credit, non_additive_across_artists
            FROM v_artist_credit_multiplicity WHERE track_id=1
        """), [(1, False, False)])
        # Second distinct artist marks the facts multi-credit / non-additive without multiplying totals.
        self.db.execute("""
            INSERT INTO artists(artist_id,source_row,name,name_key)
            SELECT 2, source_row, 'Guest', 'guest' FROM artists LIMIT 1
        """)
        self.db.execute("""
            INSERT INTO track_artists(track_id,credit_no,artist_id,credited_as,credit_role)
            VALUES (1, 3, 2, 'Guest', 'feat')
        """)
        self.assertEqual(self.query("""
            SELECT DISTINCT artist_count, is_multi_credit, non_additive_across_artists
            FROM v_artist_credit_multiplicity WHERE track_id=1
        """), [(2, True, True)])
        self.assertEqual(self.query("SELECT plays, activity_ms FROM v_song_totals"), [(3, 20000)])
        self.assertEqual(songs.rankings(self.db, artist_id=artist1)[0]["activity_ms"], 20000)
        self.assertEqual(songs.rankings(self.db, artist_id=2)[0]["activity_ms"], 20000)

    def test_shared_library_match_activity_not_dropped_or_multiplied(self):
        self.music(["Record", "Record"], [20000, 20000], ids=["100", "100"])
        self.resolve()
        songs.install(self.db)
        self.assertEqual(self.query("SELECT library_match, item_id, duration_ms FROM activity_events"),
                         [("shared", None, 20000)])
        self.assertEqual(self.query("""
            SELECT membership, activity_ms, has_shared_activity
            FROM v_library_membership ORDER BY item_id
        """), [("saved", None, True), ("saved", None, True)])
        self.assertEqual(self.query("""
            SELECT track_id, item_count, saved_item_count, unique_activity_ms,
                   shared_activity_ms, matched_activity_ms
            FROM v_library_track_activity
        """), [(1, 2, 2, None, 20000, 20000)])
        self.assertEqual(self.query("SELECT sum(activity_ms) FROM v_library_membership"), [(None,)])
        self.assertEqual(self.query("SELECT sum(shared_activity_ms) FROM v_library_track_activity"), [(20000,)])
