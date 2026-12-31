import csv
import json
import zipfile
from datetime import datetime

import duckdb

from amstats.storage import export_tables as et

SENTINEL = "SENTINEL"
PLAYBACK = "export_playback_positions"


def make_db(sources=()):
    """sources: (source_id, kind, availability, rows_seen, [row_id per ordinal])."""
    db = duckdb.connect()
    db.execute("CREATE TABLE sources (source_id BIGINT, source_kind VARCHAR, availability VARCHAR, rows_seen BIGINT)")
    db.execute("CREATE TABLE source_rows (row_id BIGINT, source_id BIGINT, ordinal BIGINT, subrow INTEGER)")
    for sid, kind, availability, rows, row_ids in sources:
        db.execute("INSERT INTO sources VALUES (?, ?, ?, ?)", [sid, kind, availability, rows])
        for ordinal, row_id in enumerate(row_ids, 1):
            db.execute("INSERT INTO source_rows VALUES (?, ?, ?, 0)", [row_id, sid, ordinal])
    return db


def header(table, drop=()):
    mapped = [src for src, _, _ in et._parse(et.COLUMNS[table]) if src not in drop]
    return mapped + list(et.EXCLUDED.get(table, {}))


def write_csv(path, table, rows, drop=()):
    """rows: dicts keyed by source column; every other column gets a sentinel (excluded) or ''."""
    path.parent.mkdir(parents=True, exist_ok=True)
    names = header(table, drop)
    with path.open("w", newline="", encoding="utf-8") as handle:
        writer = csv.writer(handle)
        writer.writerow(names)
        for row in rows:
            writer.writerow([row.get(name, f"{SENTINEL}_{name}" if name in et.EXCLUDED.get(table, {}) else "") for name in names])


def dump(db):
    text = []
    for (table,) in db.execute("SELECT table_name FROM information_schema.tables WHERE table_name LIKE 'export_%'").fetchall():
        for row in db.execute(f"SELECT * FROM {table}").fetchall():
            text.append(repr(row))
        text.append(table)
    return "\n".join(text)


def test_spec_is_consistent():
    assert set(et.FILES) == set(et.COLUMNS)
    for table in et.FILES:
        mapped = {src for src, _, _ in et._parse(et.COLUMNS[table])}
        names = [name for _, _, name in et._parse(et.COLUMNS[table])]
        assert len(set(names)) == len(names)
        assert not mapped & set(et.EXCLUDED.get(table, {}))
        assert all(et.EXCLUDED.get(table, {}).values())
        assert all(kind in et.TYPES for _, kind, _ in et._parse(et.COLUMNS[table]))


def test_missing_files_still_create_every_table(tmp_path):
    db = make_db()
    et.load(db, tmp_path)
    for table in et.FILES:
        assert db.execute(f"SELECT count(*) FROM {table}").fetchone() == (0,)
    rows = db.execute("SELECT availability, row_count, cast_failures FROM export_files").fetchall()
    assert len(rows) == len(et.FILES) and set(rows) == {("missing", None, 0)}


def test_types_null_vs_zero_and_cast_failures(tmp_path):
    write_csv(tmp_path / "Apple Music Activity" / "Playback Activity.csv", PLAYBACK, [
        {"Item Reference": "a", "Last activity timestamp": "2024-05-06T07:08:09.250Z", "Playback position": "12.5",
         "Play count": "0", "Has been played?": "Yes"},
        {"Item Reference": "b", "Last activity timestamp": "garbage", "Playback position": "N/A",
         "Play count": "", "Has been played?": "false"},
    ])
    db = make_db()
    report = et.load(db, tmp_path)
    rows = db.execute(f"SELECT ordinal, item_reference, last_activity_timestamp, playback_position, play_count, has_been_played "
                      f"FROM {PLAYBACK} ORDER BY ordinal").fetchall()
    assert rows == [(1, "a", datetime(2024, 5, 6, 7, 8, 9, 250000), 12.5, 0, True),
                    (2, "b", None, None, None, False)]
    assert report[PLAYBACK]["failures"] == {"last_activity_timestamp": 1}
    assert db.execute("SELECT availability, row_count, cast_failures, missing_columns FROM export_files "
                      "WHERE table_name = ?", [PLAYBACK]).fetchone() == ("available", 2, 1, [])


def test_missing_column_is_null_filled_and_listed(tmp_path):
    write_csv(tmp_path / "Playback Activity.csv", PLAYBACK, [{"Item Reference": "a", "Play count": "3"}],
              drop=("Item Description",))
    db = make_db()
    et.load(db, tmp_path)
    assert db.execute(f"SELECT item_description, play_count FROM {PLAYBACK}").fetchone() == (None, 3)
    assert db.execute("SELECT missing_columns FROM export_files WHERE table_name = ?", [PLAYBACK]).fetchone() == (["Item Description"],)


def test_quoted_newlines_fall_back_to_the_serial_reader(tmp_path):
    write_csv(tmp_path / "Playback Activity.csv", PLAYBACK, [
        {"Item Reference": "a", "Item Description": "two\nlines", "Play count": "1"},
        {"Item Reference": "b", "Play count": "2"}])
    db = make_db()
    et.load(db, tmp_path)
    assert db.execute(f"SELECT ordinal, item_description, play_count FROM {PLAYBACK} ORDER BY ordinal").fetchall() == [
        (1, "two\nlines", 1), (2, None, 2)]


def test_row_id_links_to_source_rows_and_count_mismatch_raises(tmp_path):
    write_csv(tmp_path / "Apple Music - Favorites.csv", "export_favorites",
              [{"Item Reference": str(i)} for i in range(3)])
    db = make_db([(1, "favorites", "available", 3, [40, 41, 42])])
    et.load(db, tmp_path)
    assert db.execute("SELECT ordinal, row_id, item_reference FROM export_favorites ORDER BY ordinal").fetchall() == [
        (1, 40, "0"), (2, 41, "1"), (3, 42, "2")]
    assert db.execute("SELECT source_kind FROM export_files WHERE table_name = 'export_favorites'").fetchone() == ("favorites",)
    mismatch = make_db([(1, "favorites", "available", 4, [1, 2, 3, 4])])
    et.load(mismatch, tmp_path)
    assert mismatch.execute("SELECT count(*), count(row_id) FROM export_favorites").fetchone() == (3, 0)
    assert mismatch.execute(
        "SELECT availability FROM export_files WHERE table_name = 'export_favorites'").fetchone() == ("partial",)
    unregistered = make_db()
    et.load(unregistered, tmp_path)
    assert unregistered.execute("SELECT count(row_id) FROM export_favorites").fetchone() == (0,)


def test_files_are_found_in_sibling_folders(tmp_path):
    export = tmp_path / "Part 1 of 2" / "Apple_Media_Services"
    write_csv(export / "Apple Music Activity" / "Apple Music - Favorites.csv", "export_favorites", [{"Item Reference": "x"}])
    write_csv(export / "Stores Activity" / "Play Position Information" / "Playback Activity.csv", PLAYBACK, [{"Item Reference": "p"}])
    for root in (tmp_path, export / "Apple Music Activity"):
        db = make_db()
        et.load(db, root)
        assert db.execute("SELECT count(*) FROM export_favorites").fetchone() == (1,)
        assert db.execute(f"SELECT count(*) FROM {PLAYBACK}").fetchone() == (1,)


def test_unreadable_optional_file_is_recorded(tmp_path):
    (tmp_path / "Apple Music Library Albums.json.zip").write_bytes(b"not a zip")
    db = make_db()
    et.load(db, tmp_path)
    assert db.execute("SELECT availability FROM export_files WHERE table_name = 'export_library_albums'").fetchone() == ("unreadable",)


def test_json_zip_types_lists_and_exclusions(tmp_path):
    records = [
        {"Transaction Type": "T", "Transaction Identifier": 7, "Transaction Date": "2024-01-02T03:04:05Z",
         "UserAgent": f"{SENTINEL}_ua", "User": {"x": f"{SENTINEL}_user"}, "Country": f"{SENTINEL}_c", "Language": "en",
         "Track Identifiers": [1, 2], "Tracks": [{"Track Identifier": 5}], "Playlist Identifier": 0},
        {"Transaction Type": "U", "Transaction Identifier": "oops", "Transaction Date": "nope"},
    ]
    with zipfile.ZipFile(tmp_path / "Apple Music Library Activity.json.zip", "w") as archive:
        archive.writestr("x.json", json.dumps(records))
    db = make_db([(1, "transactions", "available", 2, [100, 101])])
    report = et.load(db, tmp_path)
    assert db.execute("SELECT row_id, transaction_identifier, transaction_date, track_identifiers, tracks, playlist_identifier "
                      "FROM export_library_transactions ORDER BY ordinal").fetchall() == [
        (100, 7, datetime(2024, 1, 2, 3, 4, 5), ["1", "2"], '[{"Track Identifier":5}]', 0),
        (101, None, None, None, None, None)]
    assert report["export_library_transactions"]["failures"] == {"transaction_identifier": 1, "transaction_date": 1}
    assert SENTINEL not in dump(db)


def test_excluded_columns_never_reach_the_database(tmp_path):
    for table, name in et.FILES.items():
        if name.endswith(".csv"):
            row = {src: "1" for src, kind, _ in et._parse(et.COLUMNS[table]) if kind in ("str",)}
            write_csv(tmp_path / name, table, [row])
    write_csv(tmp_path / "Apple Music Play Activity.csv", "export_play_activity",
              [{"Client Device Name": f"{SENTINEL}_name model/iPhone9,1 {SENTINEL}", "Song Name": "s"},
              {"Client Device Name": f"model/{SENTINEL}", "Song Name": "s"}])
    write_csv(tmp_path / "Apple Music Click Activity.csv", "export_click_activity", [
        {"Page URL": "https://example.test/a/b?q=1&x=2#frag", "Song Name": "s"},
        {"Page URL": "https://example.test/c", "Song Name": "t"}])
    db = make_db()
    et.load(db, tmp_path)
    assert db.execute("SELECT device_model FROM export_play_activity ORDER BY ordinal").fetchall() == [("iPhone9,1",), (None,)]
    assert db.execute("SELECT page_url FROM export_click_activity ORDER BY ordinal").fetchall() == [
        ("https://example.test/a/b",), ("https://example.test/c",)]
    assert SENTINEL not in dump(db)
    for table in et.EXCLUDED:
        columns = {row[0] for row in db.execute(f"DESCRIBE {table}").fetchall()}
        assert not {name.lower().replace(" ", "_") for name in et.EXCLUDED[table]} & columns


class _SpyConnection:
    def __init__(self, db, queries=None):
        self._db = db
        self.queries = queries if queries is not None else []

    def execute(self, sql, *args, **kwargs):
        self.queries.append(str(sql))
        return self._db.execute(sql, *args, **kwargs)

    def executemany(self, sql, *args, **kwargs):
        return self._db.executemany(sql, *args, **kwargs)


def test_preserve_insertion_order_scoped_to_csv_mirror_creation_and_restored(tmp_path):
    write_csv(
        tmp_path / "Apple Music Activity" / "Apple Music - Favorites.csv",
        "export_favorites",
        [{"Item Reference": str(i)} for i in range(3)],
    )
    for previous in (True, False):
        db = make_db([(1, "favorites", "available", 3, [40, 41, 42])])
        db.execute(f"SET preserve_insertion_order={'true' if previous else 'false'}")
        seen = []

        class Spy(_SpyConnection):
            def execute(self, sql, *args, **kwargs):
                if "CREATE TABLE EXPORT_FAVORITES" in str(sql).upper():
                    seen.append(
                        self._db.execute(
                            "SELECT current_setting('preserve_insertion_order')"
                        ).fetchone()[0]
                    )
                return super().execute(sql, *args, **kwargs)

        et.load(Spy(db), tmp_path)
        assert seen and all(value is False for value in seen)
        assert db.execute("SELECT current_setting('preserve_insertion_order')").fetchone()[0] is previous
        assert db.execute(
            "SELECT ordinal, row_id, item_reference FROM export_favorites ORDER BY ordinal"
        ).fetchall() == [(1, 40, "0"), (2, 41, "1"), (3, 42, "2")]


def test_preserve_insertion_order_restored_when_mirror_write_raises(tmp_path):
    write_csv(
        tmp_path / "Apple Music Activity" / "Apple Music - Favorites.csv",
        "export_favorites",
        [{"Item Reference": "0"}],
    )
    db = make_db([(1, "favorites", "available", 1, [1])])
    db.execute("SET preserve_insertion_order=false")
    cols = et._parse(et.COLUMNS["export_favorites"])
    path = tmp_path / "Apple Music Activity" / "Apple Music - Favorites.csv"
    real_read_csv = et._read_csv

    def failing_read_csv(*_args, **_kwargs):
        raise OSError("synthetic mirror failure")

    et._read_csv = failing_read_csv
    try:
        try:
            et._write(
                db, "export_favorites", path, cols, True,
                (1, "available", 1), shared=None, kind="favorites",
            )
        except OSError:
            pass
        else:
            raise AssertionError("expected mirror failure")
    finally:
        et._read_csv = real_read_csv
    assert db.execute("SELECT current_setting('preserve_insertion_order')").fetchone()[0] is False


def test_csv_cast_failures_compare_nonnull_counts_without_recast_probe(tmp_path):
    write_csv(tmp_path / "Apple Music Activity" / "Playback Activity.csv", PLAYBACK, [
        {"Item Reference": "a", "Last activity timestamp": "2024-05-06T07:08:09.250Z",
         "Playback position": "12.5", "Play count": "0", "Has been played?": "Yes"},
        {"Item Reference": "b", "Last activity timestamp": "garbage",
         "Playback position": "oops", "Play count": "bad", "Has been played?": "maybe"},
        {"Item Reference": "c", "Last activity timestamp": "",
         "Playback position": "N/A", "Play count": "", "Has been played?": ""},
    ])
    db = make_db()
    spy = _SpyConnection(db)
    report = et.load(spy, tmp_path)
    assert report[PLAYBACK]["failures"] == {
        "last_activity_timestamp": 1,
        "playback_position": 1,
        "play_count": 1,
        "has_been_played": 1,
    }
    assert not any("sum(CASE WHEN" in query for query in spy.queries)


def test_csv_cast_failure_counts_fallback_when_join_not_one_to_one(tmp_path):
    write_csv(
        tmp_path / "Apple Music Activity" / "Apple Music - Play History Daily Tracks.csv",
        "export_daily_tracks",
        [
            {"Track Identifier": "1", "Media type": "AUDIO",
             "Date Played": "bad", "Play Count": "bad"},
            {"Track Identifier": "2", "Media type": "AUDIO",
             "Date Played": "20250101", "Play Count": "1"},
        ],
    )
    db = make_db([(1, "daily", "available", 2, [10, 11])])
    db.execute("INSERT INTO source_rows VALUES (999, 1, 1, 0)")
    report = et.load(db, tmp_path)
    assert report["export_daily_tracks"]["failures"] == {
        "date_played": 1,
        "play_count": 1,
    }
    assert db.execute("SELECT count(*) FROM export_daily_tracks").fetchone() == (3,)

def test_shared_csv_mirror_reads_directly_without_temp_copy(tmp_path):
    from amstats.storage import facts

    csv_path = tmp_path / "Apple Music Activity" / "Apple Music - Play History Daily Tracks.csv"
    write_csv(csv_path, "export_daily_tracks", [
        {"Track Identifier": "1", "Media type": "AUDIO", "Date Played": "20250101", "Play Count": "2"},
        {"Track Identifier": "2", "Media type": "AUDIO", "Date Played": "bad", "Play Count": "N/A"},
        {"Track Identifier": "3", "Media type": "AUDIO", "Date Played": "", "Play Count": "bad"},
    ])
    db = make_db([(1, "daily", "available", 3, [10, 11, 12])])
    db.execute(
        "CREATE TEMP TABLE _fast_daily AS "
        "SELECT '1' AS track_id_raw, 'AUDIO' AS media_raw, '20250101' AS date_raw, '2' AS plays_raw "
        "UNION ALL SELECT '2', 'AUDIO', 'bad', 'N/A' "
        "UNION ALL SELECT '3', 'AUDIO', '', 'bad'"
    )
    shared = facts.SharedExportData()
    shared.csv_data["daily"] = {
        "table": "_fast_daily",
        "header": ["Track Identifier", "Media type", "Date Played", "Play Count"],
        "columns": {0: "track_id_raw", 1: "media_raw", 2: "date_raw", 3: "plays_raw"},
    }
    spy = _SpyConnection(db)
    report = et.load(spy, tmp_path, shared=shared)
    assert report["export_daily_tracks"]["availability"] == "available"
    assert report["export_daily_tracks"]["rows"] == 3
    assert report["export_daily_tracks"]["failures"] == {"date_played": 1, "play_count": 1}
    assert not any("CREATE TEMP TABLE x_export_daily_tracks" in q for q in spy.queries)
    assert not any(
        r[0] == "_fast_daily"
        for r in db.execute("SELECT table_name FROM duckdb_tables() WHERE temporary").fetchall()
    )
    rows = db.execute(
        "SELECT ordinal, row_id, track_identifier, date_played, play_count "
        "FROM export_daily_tracks ORDER BY ordinal"
    ).fetchall()
    assert rows == [
        (1, 10, 1, datetime(2025, 1, 1).date(), 2),
        (2, 11, 2, None, None),
        (3, 12, 3, None, None),
    ]


def test_preload_click_activity_loads_and_skips_insertion_order_toggle(tmp_path):
    csv_path = tmp_path / "Apple_Media_Services" / "Apple Music Activity" / "Apple Music Click Activity.csv"
    write_csv(csv_path, "export_click_activity", [
        {"Action Type": "play", "Client Timezone Offset": "-18000"},
        {"Action Type": "skip", "Client Timezone Offset": "bad"},
        {"Action Type": "pause", "Client Timezone Offset": ""},
    ])
    db = make_db()
    db.execute("SET preserve_insertion_order=true")
    with et.preload_click_activity(db, tmp_path) as preloaded:
        pass
    assert "export_click_activity" in preloaded
    report = et.load(db, tmp_path, preloaded=preloaded)
    assert report["export_click_activity"]["availability"] == "available"
    assert report["export_click_activity"]["rows"] == 3
    assert report["export_click_activity"]["failures"] == {"client_timezone_offset": 1}
    assert db.execute(
        "SELECT ordinal, action_type, client_timezone_offset "
        "FROM export_click_activity ORDER BY ordinal"
    ).fetchall() == [(1, "play", -18000), (2, "skip", None), (3, "pause", None)]
    assert db.execute("SELECT current_setting('preserve_insertion_order')").fetchone()[0] is True


def test_preload_click_activity_falls_back_when_worker_fails(tmp_path):
    csv_path = tmp_path / "Apple Music Click Activity.csv"
    write_csv(csv_path, "export_click_activity", [
        {"Action Type": "play", "Client Timezone Offset": "0"},
    ])
    db = make_db()
    real_write = et._write
    calls = []

    def fail_first_click(*args, **kwargs):
        calls.append(kwargs.get("toggle_insertion_order", True))
        if len(calls) == 1:
            raise OSError("synthetic worker failure")
        return real_write(*args, **kwargs)

    et._write = fail_first_click
    try:
        with et.preload_click_activity(db, tmp_path) as preloaded:
            pass
    finally:
        et._write = real_write
    assert calls == [False]
    assert "export_click_activity" not in preloaded
    report = et.load(db, tmp_path, preloaded=preloaded)
    assert report["export_click_activity"]["availability"] == "available"
    assert report["export_click_activity"]["rows"] == 1


def test_preload_click_activity_falls_back_when_thread_start_raises(tmp_path):
    import threading
    from unittest import mock

    csv_path = tmp_path / "Apple Music Click Activity.csv"
    write_csv(csv_path, "export_click_activity", [{"Action Type": "play"}])
    db = make_db()
    with mock.patch.object(threading.Thread, "start", side_effect=RuntimeError("no threads")):
        with et.preload_click_activity(db, tmp_path) as preloaded:
            pass
    assert preloaded == {}
    report = et.load(db, tmp_path, preloaded=preloaded)
    assert report["export_click_activity"]["rows"] == 1
