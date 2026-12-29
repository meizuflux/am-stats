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
        self.db.execute("UPDATE coverage SET state='complete' WHERE day='2025-01-01' AND measure='reported_ms'")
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
            FROM v_month_coverage WHERE basis='source' AND measure='plays'"""),[(1,30,False)])
        self.db.execute("""UPDATE coverage SET state='complete', reason='fixture'
            WHERE basis='source' AND measure='plays' AND day='2025-01-01'""")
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
