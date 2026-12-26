import contextlib
import io
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import duckdb

from amstats.metrics import song_explorer
from amstats.storage import duckdb_songs
from tests.test_song_explorer import make_row, write_csv


class StagedSongsTests(unittest.TestCase):
    def test_fresh_cached_repeat_and_rollback(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.ExitStack() as stack:
            root = Path(tmp)
            stack.enter_context(patch.dict(os.environ, {"AM_STATS_EXPORT_CACHE": str(root / "cache")}))
            os.environ.pop("AM_STATS_EXPORT_CACHE_REFRESH", None)
            stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            source = write_csv(root / song_explorer.CSV_NAME, [
                make_row(), make_row(**{"Date Played": "20250301"}),
                make_row(**{"Track Identifier": "other"}),
                make_row(**{"Track Identifier": "bare", "Track Description": "Unsplit"}),
            ])
            for stage in ("cold", "warm"):
                folder = root / stage
                folder.mkdir()
                db = folder / "listening.duckdb"
                output = folder / "songs.json"
                with duckdb.connect(str(db)) as con:
                    con.execute("CREATE TABLE metadata AS SELECT 'schema_version' AS key, '1' AS value")
                    con.execute("CREATE TABLE replay_metadata AS SELECT 1 AS schema_version")
                if stage == "warm":
                    stack.enter_context(patch.object(song_explorer, "build_songs", side_effect=AssertionError))
                args = ["--input", str(source), "--output", str(output), "--staged-database", str(db)]
                self.assertEqual(song_explorer.main(args), 0)
                songs = json.loads(output.read_bytes())["songs"]
                self.assertEqual(len(songs), 3)
                with duckdb.connect(str(db), read_only=True) as con:
                    self.assertEqual(con.execute(
                        "SELECT id, title, artist FROM songs_catalog ORDER BY position"
                    ).fetchall(), [(s["id"], s["title"], s["artist"]) for s in songs])
                    self.assertEqual(con.execute(
                        "SELECT song_id, month, plays, skips, milliseconds FROM songs_monthly m "
                        "JOIN songs_catalog c ON c.id=m.song_id ORDER BY c.position,m.position"
                    ).fetchall(), [(s["id"], m["month"], m["plays"], m["skips"], m["milliseconds"])
                                   for s in songs for m in s["months"]])
            self.assertEqual(song_explorer.main(args), 0)

            def fail(con, report):
                con.execute("DROP TABLE songs_catalog")
                raise RuntimeError("synthetic failure")

            with patch.object(duckdb_songs, "write_songs", fail), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(song_explorer.main(args), 1)
            with duckdb.connect(str(db), read_only=True) as con:
                self.assertEqual(con.execute("SELECT count(*) FROM songs_catalog").fetchone(), (3,))
                self.assertEqual(con.execute("SELECT * FROM replay_metadata").fetchone(), (1,))
