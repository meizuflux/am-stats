import io
import json
import stat
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

import duckdb

from amstats.storage import file_io
from benchmarks import identity_review as ir

SCHEMA = Path(ir.__file__).resolve().parents[1] / "amstats" / "storage" / "schema.sql"


class Build:
    """Tiny hand-built resolved database (schema only, no resolver)."""

    def __init__(self, path):
        self.db = duckdb.connect(str(path))
        self.db.execute(SCHEMA.read_text())
        self.db.execute("BEGIN TRANSACTION")
        self.db.execute("INSERT INTO sources VALUES (1,'play_activity',0,'available','t',NULL,NULL,NULL)")
        self.n = 0
        self.db.execute("INSERT INTO artists VALUES (1, %d, NULL, 'Band', 'band')" % self.row())
        self.recording = 0

    def finish(self):
        self.db.execute("COMMIT")
        self.db.close()

    def row(self):
        self.n += 1
        self.db.execute("INSERT INTO source_rows VALUES (?,1,?,0,'included',NULL)", [self.n, self.n])
        return self.n

    def track(self, tid, title, album="Album", dur=200000, reason="library", recording=None):
        key = title.lower()
        album_id = tid
        self.db.execute("INSERT INTO albums VALUES (?,?,NULL,?,?,NULL,NULL,NULL,NULL)",
                        [album_id, self.row(), album, album.lower()])
        if recording:
            self.db.execute("INSERT INTO recordings SELECT ?,?,?,NULL,? WHERE NOT EXISTS "
                            "(SELECT 1 FROM recordings WHERE recording_id=?)", [recording, title, key, dur, recording])
        status = "confirmed" if recording else "unresolved"
        self.db.execute("INSERT INTO tracks VALUES (?,?,?,?,?,?,NULL,NULL,NULL,NULL,?,NULL,?,?)",
                        [tid, self.row(), album_id, recording, title, key, dur, status, reason])
        self.db.execute("INSERT INTO track_artists VALUES (?,1,1,NULL,'primary')", [tid])

    def play(self, title, track, rule, count=1, ms=1000, rec=None, artist=True):
        for _ in range(count):
            row = self.row()
            self.db.execute("INSERT INTO observations (row_id,title,artist,album,duration_ms,title_key,artist_key,"
                            "album_key) VALUES (?,?,'Band','Album',200000,?,?,'album')", [row, title, title.lower(), "band" if artist else None])
            self.db.execute("""INSERT INTO activity_events (event_id,start_utc,offset_s,local_start,duration_ms,
                track_id,direct_recording_id,library_match,match_reason) VALUES (?,TIMESTAMP '2025-01-01',0,
                TIMESTAMP '2025-01-01',?,?,?,'unmatched',?)""", [row, ms, track, rec, rule])

    def daily(self, raw, desc, track, rule, plays=2):
        row = self.row()
        self.db.execute("INSERT INTO observations (row_id,description) VALUES (?,?)", [row, desc])
        self.db.execute("""INSERT INTO daily_track_counts (count_id,source_day,raw_track_id,plays,track_id,
            match_reason,day_status,day_reason) VALUES (?,DATE '2025-01-01',?,?,?,?,'unmatched','x')""",
                        [row, raw, plays, track, rule])


def make_db(path, relink=False, broken=False):
    b = Build(path)
    b.track(1, "Alpha", recording=7)
    b.track(2, "Alpha (Remaster)", recording=7)
    b.track(3, "Alpha Live", reason="library")
    b.track(4, "Gamma", reason="activity_only")
    b.track(5, "Beta")
    b.play("Alpha", 5 if broken else 2 if relink else 1, "exact", count=3)
    b.play("Alpha", 3, "exact", count=1)  # split mention; majority wins
    b.play("Gamma", None if broken else 4, "no_match", count=2)  # source-only target is unlinked
    b.play("Beta", None, "no_match", count=1)
    b.play("Delta", None, "conflict", count=1)
    b.track(6, "Omega", recording=8)
    b.play("Omega", 6, "exact", count=2)
    b.play("Omega", None, "recording_only", count=1, rec=8)
    b.play("Beta", None, "no_match", count=1, artist=False)
    for i in range(10):
        b.play(f"Rare{i}", 5, "popular", count=1, ms=100 + i)
    b.daily("d1", "Band - Alpha", 1, "daily_id")
    b.finish()


class IdentityReviewTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.shared_dir = Path(tmp.name)
        cls.db_path = cls.shared_dir / "a.duckdb"
        make_db(cls.db_path)

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)

    def sample(self, per_rule=3, seed=0, path=None):
        db = ir.duckdb.connect(str(path or self.db_path), read_only=True)
        try:
            return ir.build_sample(db, per_rule, seed)
        finally:
            db.close()

    def test_deterministic_and_stratified(self):
        a, b = self.sample(), self.sample()
        self.assertEqual(a, b)
        rules = {(i["kind"], i["rule"]) for i in a}
        self.assertIn(("activity", "no_match"), rules)
        self.assertIn(("activity", "conflict"), rules)
        self.assertIn(("daily", "daily_id"), rules)
        popular = [i for i in a if i["rule"] == "popular"]
        self.assertEqual(len(popular), 3)  # capped at N
        self.assertEqual(len({ir.item_id(i) for i in a}), len(a))
        seeds = {frozenset(ir.item_id(i) for i in self.sample(seed=n)) for n in range(8)}
        self.assertGreater(len(seeds), 1)

    def test_source_only_target_is_unlinked_and_split_flagged(self):
        items = {i["mention"].get("title"): i for i in self.sample(per_rule=20) if i["kind"] == "activity"}
        self.assertIsNone(items["Gamma"]["proposed"])
        alpha = items["Alpha"]
        self.assertTrue(alpha["split"])
        self.assertTrue(alpha["proposed"]["title"].startswith("Alpha"))  # canonical member of recording 7
        alt_titles = [a["title"] for a in alpha["alternatives"]]
        self.assertIn("Alpha Live", alt_titles)
        self.assertNotIn("Alpha (Remaster)", alt_titles)  # same recording as proposed

    def test_shows_the_matched_release_not_the_canonical_one(self):
        path = self.dir / "releases.duckdb"
        b = Build(path)
        b.track(1, "Alpha", album="A First", recording=7)
        b.track(2, "Alpha", album="Zed", recording=7)
        b.play("Alpha", 2, "exact")
        b.finish()
        item, = self.sample(path=path)
        self.assertEqual((item["proposed"]["album"], item["shown"]["album"]), ("A First", "Zed"))

    def test_merge_keeps_labels_and_review_resumes(self):
        path = self.dir / "out" / "s.json"
        items = self.sample(per_rule=20)
        ir.save_file(path, {"version": 1, "items": items})
        answers = iter(["y", "q"])
        ir.review(path, input_fn=lambda _: next(answers), out=lambda *_: None)
        first = ir.load_file(path)["items"]
        self.assertIsNotNone(first[0]["label"])
        self.assertTrue(all(i["label"] is None for i in first[1:]))
        merged = ir.merge(first, self.sample(per_rule=20, seed=9))
        self.assertEqual(merged[0]["label"], first[0]["label"])
        answers = iter(["s", "u", "q"])
        ir.review(path, input_fn=lambda _: next(answers), out=lambda *_: None)
        labelled = [i for i in ir.load_file(path)["items"] if i["label"]]
        self.assertEqual([i["label"]["verdict"] for i in labelled], ["correct", "unsure"])
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(file_io.write_json_atomic(self.dir / "x.json", {}).stat().st_mode), 0o600)

    def label_file(self, **verdicts):
        items = [i for i in self.sample(per_rule=20) if i["kind"] == "activity"]
        by_title = {i["mention"]["title"]: i for i in items}
        by_title["Alpha"]["label"] = {"verdict": "correct", "target": by_title["Alpha"]["proposed"]}
        by_title["Gamma"]["label"] = {"verdict": "alt", "target": by_title["Alpha"]["proposed"]}
        by_title["Beta"]["label"] = {"verdict": "correct", "target": None}
        path = self.dir / "labels.json"
        ir.save_file(path, {"version": 1, "items": items})
        return path

    def score(self, path, db_path):
        db = ir.duckdb.connect(str(db_path), read_only=True)
        try:
            return ir.score(path, db)
        finally:
            db.close()

    def test_score_detects_correct_wrong_missed(self):
        path = self.label_file()
        result = self.score(path, self.db_path)
        self.assertEqual(result["overall"]["correct"], 1)  # Alpha
        self.assertEqual(result["overall"]["missed"], 1)  # Gamma stays unlinked
        self.assertEqual(result["overall"]["correctly_unlinked"], 1)  # Beta
        self.assertEqual(result["regressions"], 0)
        # A later build links Alpha to the other track on the same recording: still correct.
        later = self.dir / "b.duckdb"
        make_db(later, relink=True)
        self.assertEqual(self.score(path, later)["overall"]["correct"], 1)
        # Break it: Alpha mention now resolves to Beta's track.
        bad = self.dir / "c.duckdb"
        make_db(bad, broken=True)
        broken = self.score(path, bad)
        self.assertEqual(broken["overall"]["wrong"], 1)
        self.assertEqual(broken["overall"]["missed"], 1)
        self.assertEqual(broken["regressions"], 1)

    def test_recording_only_is_linked_not_split_and_scores_correct(self):
        omega = next(i for i in self.sample(per_rule=30) if i["mention"].get("title") == "Omega")
        self.assertFalse(omega["split"])
        self.assertEqual(omega["proposed"]["title"], "Omega")
        omega["label"] = {"verdict": "correct", "target": omega["proposed"]}
        path = self.dir / "rec.json"
        ir.save_file(path, {"version": 1, "items": [omega]})
        self.assertEqual(self.score(path, self.db_path)["overall"]["correct"], 1)
        only = self.dir / "only.duckdb"
        b = Build(only)
        b.track(1, "Omega", recording=8)
        b.play("Omega", None, "recording_only", count=2, rec=8)
        b.finish()
        self.assertEqual(self.score(path, only)["overall"]["correct"], 1)

    def test_artistless_mention_gets_title_alternatives(self):
        items = [i for i in self.sample(per_rule=30) if i["kind"] == "activity"
                 and i["mention"]["title"] == "Beta" and i["mention"]["artist_key"] is None]
        self.assertEqual([a["title"] for a in items[0]["alternatives"]], ["Beta"])

    def test_default_output_has_no_titles_and_exit_code(self):
        path = self.label_file()
        text = ir.format_score(self.score(path, self.db_path))
        for name in ("Alpha", "Gamma", "Beta", "Band"):
            self.assertNotIn(name, text)
        self.assertIn("/", text)  # denominators
        buffer = io.StringIO()
        with redirect_stdout(buffer):
            code = ir.main(["score", "--file", str(path), "--database", str(self.db_path),
                            "--json", "--fail-on-regression"])
        self.assertEqual(code, 0)
        self.assertNotIn("Alpha", buffer.getvalue())
        self.assertIn("regressions", json.loads(buffer.getvalue()))


if __name__ == "__main__":
    unittest.main()
