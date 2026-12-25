#!/usr/bin/env python3
"""Unit tests for analysis/replay.py using synthetic fixtures only.

The optional real-export reconciliation test runs only when
REPLAY_REFERENCE_HTML is set and the private local export exists; it never
prints private names, identifiers, or rows.
"""

from __future__ import annotations

import calendar
import contextlib
import csv
import datetime as dt
import io
import json
import os
import re
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.reports import replay  # noqa: E402

DAILY_HEADER = [
    "Track Identifier",
    "Media type",
    "Date Played",
    "Play Duration Milliseconds",
    "Play Count",
    "Skip Count",
    "Track Description",
    "Track Reference",
]

PLAY_HEADER = [
    "Event Type",
    "Media Type",
    "Item Type",
    "Event Start Timestamp",
    "UTC Offset In Seconds",
    "Play Duration Milliseconds",
    "Album Name",
    "Song Name",
]
PLAY_HEADER_WITH_CONTEXT = PLAY_HEADER + ["Container Type"]


def daily_row(
    *,
    track_id: str = "id-1",
    media: str = "AUDIO",
    date: str = "2024-05-01",
    duration: str = "1000",
    plays: str = "1",
    skips: str = "0",
    description: str = "Artist - Song",
    reference: str = "",
) -> dict[str, str]:
    return {
        "Track Identifier": track_id,
        "Media type": media,
        "Date Played": date,
        "Play Duration Milliseconds": duration,
        "Play Count": plays,
        "Skip Count": skips,
        "Track Description": description,
        "Track Reference": reference,
    }


def play_row(
    *,
    event: str = "PLAY_END",
    media: str = "AUDIO",
    item_type: str = "ITUNES_STORE_CONTENT",
    timestamp: str = "2024-03-05T12:00:00Z",
    offset: str = "0",
    duration: str = "60000",
    album: str = "Album A",
    song: str = "Song A",
    context: str | None = None,
) -> dict[str, str]:
    row = {
        "Event Type": event,
        "Media Type": media,
        "Item Type": item_type,
        "Event Start Timestamp": timestamp,
        "UTC Offset In Seconds": offset,
        "Play Duration Milliseconds": duration,
        "Album Name": album,
        "Song Name": song,
    }
    if context is not None:
        row["Container Type"] = context
    return row


def make_track(
    *,
    apple_id: str = "",
    tag_id: str = "",
    purchased_id: str = "",
    track_id: str = "",
    artist: str = "Artist",
    genre: str = "Pop",
    title: str = "Title",
    album: str = "Album",
) -> dict[str, str]:
    return {
        "Apple Music Track Identifier": apple_id,
        "Tag Matched Track Identifier": tag_id,
        "Purchased Track Identifier": purchased_id,
        "Track Identifier": track_id,
        "Artist": artist,
        "Genre": genre,
        "Title": title,
        "Album": album,
    }


def write_fixture(
    root: Path,
    *,
    nde: str = "Apple Music Activity",
    tracks: list[dict[str, str]] | None = None,
    daily: list[dict[str, str]] | None = None,
    play: list[dict[str, str]] | None = None,
    play_header: list[str] | None = None,
) -> Path:
    activity = root / "Synthetic Export" / nde
    activity.mkdir(parents=True, exist_ok=True)
    tracks = tracks or []
    daily = daily or []
    play = play or []
    with zipfile.ZipFile(activity / replay.TRACKS_ZIP, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.writestr(
            replay.TRACKS_ZIP[: -len(".zip")],
            json.dumps(tracks),
        )
    with open(activity / replay.DAILY_TRACKS_CSV, "w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=DAILY_HEADER)
        writer.writeheader()
        writer.writerows(daily)
    with open(activity / replay.PLAY_ACTIVITY_CSV, "w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=play_header or PLAY_HEADER)
        writer.writeheader()
        writer.writerows(play)
    return activity


def period_by_key(archive: dict, key: str) -> dict:
    for period in archive["periods"]:
        if period["key"] == key:
            return period
    raise AssertionError(f"missing period {key}")


class ReplaySyntheticTests(unittest.TestCase):
    def test_top_union_rankings_and_sorting(self) -> None:
        rows = []
        for index in range(105):
            if index <= 54:
                duration = (200 - index) * 1000
                plays = 1
            else:
                duration = 1000
                plays = 100 + index
            rows.append(
                daily_row(
                    track_id=f"track-{index}",
                    date="2024-05-01",
                    duration=str(duration),
                    plays=str(plays),
                    description=f"Artist {index:03d} - Song {index:03d}",
                )
            )
        with tempfile.TemporaryDirectory() as tmp:
            activity = write_fixture(Path(tmp), daily=rows)
            archive = replay.build_archive(activity)
        period = period_by_key(archive, "2024-05")
        expected_names = {f"Artist {i:03d}" for i in range(50)} | {
            f"Artist {i:03d}" for i in range(55, 105)
        }
        self.assertEqual(len(period["artists"]), 100)
        self.assertEqual({item["name"] for item in period["artists"]}, expected_names)
        self.assertNotIn("Artist 050", {item["name"] for item in period["artists"]})
        self.assertEqual(
            {item["name"] for item in period["songs"]},
            {f"Artist {i:03d} - Song {i:03d}" for i in range(50)}
            | {f"Artist {i:03d} - Song {i:03d}" for i in range(55, 105)},
        )
        for field in ("artists", "songs"):
            entries = period[field]
            expected_order = sorted(
                entries,
                key=lambda item: (-item["milliseconds"], item["name"].casefold(), item["name"]),
            )
            self.assertEqual(entries, expected_order)
            self.assertTrue(all(isinstance(item["plays"], int) for item in entries))
        self.assertTrue(all(item["plays"] is None for item in period["albums"]))
        # Each selected item carries the time-based total even if plays selected it.
        by_name = {item["name"]: item for item in period["artists"]}
        self.assertEqual(by_name["Artist 060"]["milliseconds"], 1000)
        self.assertEqual(by_name["Artist 060"]["plays"], 160)
        self.assertEqual(by_name["Artist 000"]["milliseconds"], 200000)
        self.assertEqual(period["milliseconds"], 9565 * 1000)

    def test_coverage_leap_day_gaps_streaks_and_partial_boundaries(self) -> None:
        rows = [
            daily_row(date="2024-02-28", duration="1000", plays="1", description="A - One"),
            daily_row(date="2024-02-29", duration="2000", plays="2", description="A - Two"),
            daily_row(date="2024-03-01", duration="3000", plays="1", description="A - Three"),
            daily_row(date="2024-03-02", duration="0", plays="0", skips="1", description="A - SkippedZero"),
            daily_row(date="2024-03-03", duration="4000", plays="2", description="A - Four"),
            daily_row(date="2024-03-04", duration="5000", plays="1", description="A - Five"),
            daily_row(date="20240230", duration="9999", description="A - InvalidDate"),
            daily_row(date="2024-03-03", media="VIDEO", duration="7777", description="A - Video"),
            daily_row(date="2024-03-03", duration="8888", description="Apple Music 1"),
            daily_row(date="2024-03-04", duration="6666", description="Beats 1"),
            daily_row(date="2024-03-03", duration="", description="A - BlankDuration"),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            activity = write_fixture(Path(tmp), daily=rows)
            archive = replay.build_archive(activity)

        self.assertEqual(archive["schemaVersion"], 1)
        self.assertEqual(archive["through"], "2024-03-04")
        self.assertEqual(
            [period["key"] for period in archive["periods"]],
            ["2024", "2024-02", "2024-03"],
        )
        feb = period_by_key(archive, "2024-02")
        self.assertEqual(feb["firstDay"], "2024-02-28")
        self.assertEqual(feb["lastDay"], "2024-02-29")
        self.assertTrue(feb["partial"])
        self.assertEqual(feb["milliseconds"], 3000)
        self.assertEqual(feb["plays"], 3)
        self.assertEqual(feb["activeDays"], 2)
        self.assertEqual(feb["streakDays"], 2)
        self.assertEqual((feb["streakStart"], feb["streakEnd"]), ("2024-02-28", "2024-02-29"))
        self.assertEqual(
            feb["daily"],
            [
                {"date": "2024-02-28", "milliseconds": 1000, "plays": 1},
                {"date": "2024-02-29", "milliseconds": 2000, "plays": 2},
            ],
        )

        march = period_by_key(archive, "2024-03")
        self.assertTrue(march["partial"])
        self.assertEqual(march["milliseconds"], 12000)
        self.assertEqual(march["plays"], 4)
        self.assertEqual(march["skips"], 1)
        self.assertEqual(march["activeDays"], 3)
        self.assertEqual(march["streakDays"], 2)
        self.assertEqual((march["streakStart"], march["streakEnd"]), ("2024-03-03", "2024-03-04"))
        self.assertEqual(len(march["daily"]), 4)
        self.assertEqual(
            march["daily"][1],
            {"date": "2024-03-02", "milliseconds": 0, "plays": 0},
        )
        self.assertEqual(march["songCount"], 4)

        annual = period_by_key(archive, "2024")
        self.assertTrue(annual["partial"])
        self.assertEqual(annual["milliseconds"], 15000)
        self.assertEqual(annual["plays"], 7)
        self.assertEqual(annual["skips"], 1)
        self.assertEqual(annual["activeDays"], 5)
        self.assertEqual(annual["artistCount"], 1)
        self.assertEqual(annual["songCount"], 6)
        self.assertEqual(annual["streakDays"], 3)
        self.assertEqual((annual["streakStart"], annual["streakEnd"]), ("2024-02-28", "2024-03-01"))
        self.assertEqual(len(annual["daily"]), 6)

    def test_full_leap_february_not_partial_and_internal_months_not_boundary_partial(self) -> None:
        rows = [daily_row(date="2024-01-31", description="A - Jan")]
        rows += [
            daily_row(date=f"2024-02-{day:02d}", description=f"A - Feb {day}")
            for day in range(1, 30)
        ]
        rows += [daily_row(date="2024-03-01", description="A - Mar")]
        rows += [
            daily_row(date="2024-04-15", description="A - Apr"),
            daily_row(date="2024-04-30", description="A - Apr End"),
        ]
        rows.append(daily_row(date="20230229", description="A - Invalid Leap"))
        with tempfile.TemporaryDirectory() as tmp:
            activity = write_fixture(Path(tmp), daily=rows)
            archive = replay.build_archive(activity)
        self.assertNotIn("2023", [period["key"] for period in archive["periods"]])
        feb = period_by_key(archive, "2024-02")
        self.assertEqual(feb["firstDay"], "2024-02-01")
        self.assertEqual(feb["lastDay"], "2024-02-29")
        self.assertFalse(feb["partial"])
        self.assertEqual(feb["activeDays"], 29)
        self.assertEqual(feb["streakDays"], 29)
        self.assertEqual(len(feb["daily"]), 29)
        # Internal sparse months are not archive boundaries.
        self.assertEqual(period_by_key(archive, "2024-03")["firstDay"], "2024-03-01")
        self.assertFalse(period_by_key(archive, "2024-03")["partial"])
        april = period_by_key(archive, "2024-04")
        self.assertEqual(april["firstDay"], "2024-04-15")
        self.assertEqual(april["lastDay"], "2024-04-30")
        self.assertFalse(april["partial"])
        self.assertTrue(period_by_key(archive, "2024-01")["partial"])
        self.assertTrue(period_by_key(archive, "2024")["partial"])
        self.assertEqual(
            [period["key"] for period in archive["periods"]],
            ["2024", "2024-01", "2024-02", "2024-03", "2024-04"],
        )

    def test_catalog_albums_are_independent_and_limited_to_minutes(self) -> None:
        daily = [
            daily_row(
                track_id="song-1",
                date="2024-03-01",
                duration="1000",
                plays="1",
                description="Artist - Song",
            )
        ]
        expected_albums: dict[str, int] = {}
        play: list[dict[str, str]] = []
        for index in range(55):
            name = f"Album {index:03d}"
            duration = (100 - index) * 1000 if index < 54 else 50000
            expected_albums[name] = duration
            play.append(
                play_row(
                    duration=str(duration),
                    album=name,
                    timestamp="2024-03-05T12:00:00Z",
                )
            )
        # Local time conversion moves this segment from Feb 29 to March 1.
        expected_albums["Local Date Album"] = 70000
        play.append(
            play_row(
                duration="70000",
                album="Local Date Album",
                timestamp="2024-02-29T23:30:00Z",
                offset="3600",
            )
        )
        # Excluded rows that must never affect rankings or daily totals.
        play += [
            play_row(event="PLAY_START", duration="999999", album="Excluded Start"),
            play_row(media="VIDEO", duration="999999", album="Excluded Video"),
            play_row(item_type="STREAM", duration="999999", album="Excluded Stream"),
            play_row(item_type="AGGREGATE_NON_CATALOG_PLAY_TIME", duration="999999", album="Excluded Aggregate"),
            play_row(item_type="TIMED_METADATA_PING", duration="999999", album="Excluded Ping"),
            play_row(duration="0", album="Excluded Zero"),
            play_row(duration="-5", album="Excluded Negative"),
            play_row(duration="12.5", album="Excluded Fraction"),
            play_row(duration="abc", album="Excluded Text"),
            play_row(duration="999999", album="   "),
            play_row(duration="999999", album="Excluded Empty Time", timestamp=""),
            play_row(duration="999999", album="Excluded Naive Time", timestamp="2024-03-05T12:00:00"),
            play_row(duration="999999", album="Excluded Missing Offset", offset=""),
            play_row(duration="999999", album="Excluded Bad Offset", offset="99999"),
            play_row(duration="999999", album="Excluded Fraction Offset", offset="1.5"),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            activity = write_fixture(Path(tmp), daily=daily, play=play)
            archive = replay.build_archive(activity)
            self.assertEqual([period["key"] for period in archive["periods"]], ["2024", "2024-03"])
            self.assertEqual(archive["through"], "2024-03-01")

        for key in ("2024-03", "2024"):
            period = period_by_key(archive, key)
            self.assertEqual(period["milliseconds"], 1000)
            self.assertEqual(period["plays"], 1)
            expected = sorted(
                expected_albums.items(),
                key=lambda item: (-item[1], item[0].casefold(), item[0]),
            )[:50]
            self.assertEqual(
                [(item["name"], item["milliseconds"]) for item in period["albums"]],
                expected,
            )
            self.assertTrue(all(item["plays"] is None for item in period["albums"]))
            self.assertEqual(len(period["albums"]), 50)
        # Album segments after the latest daily date are still included independently.
        self.assertIn("Album 000", {item["name"] for item in period_by_key(archive, "2024-03")["albums"]})
        self.assertIn("Local Date Album", {item["name"] for item in period_by_key(archive, "2024-03")["albums"]})
        self.assertNotIn("2024-02", [period["key"] for period in archive["periods"]])

    def test_album_context_breakdown_semantics(self) -> None:
        daily = [
            daily_row(track_id="song-1", date="2024-02-15", description="Artist - Feb Song"),
            daily_row(track_id="song-1", date="2024-03-01", description="Artist - Mar Song"),
        ]
        play = [
            # March rows for Album A across all context labels.
            play_row(duration="1000", album="Album A", context="ALBUM"),
            play_row(duration="2000", album="Album A", context="  album  "),
            play_row(duration="4000", album="Album A", context="Playlist"),
            play_row(duration="8000", album="Album A", context="UNKNOWN"),
            play_row(duration="16000", album="Album A", context=""),
            play_row(duration="32000", album="Album A", context="unknown"),
            play_row(duration="64000", album="Album A", context=" Up Next "),
            # Local date conversion moves this segment from Feb 29 to Mar 1.
            play_row(
                duration="128000",
                album="Album A",
                timestamp="2024-02-29T23:30:00Z",
                offset="3600",
                context="Album",
            ),
            # Album B appears only in a non-album context: known absence is 0.
            play_row(duration="512000", album="Album B", context="Playlist"),
            # February segment for Album C.
            play_row(
                duration="256000",
                album="Album C",
                timestamp="2024-02-15T12:00:00Z",
                context="ALBUM",
            ),
            # Excluded rows must never influence any context totals.
            play_row(event="PLAY_START", duration="999999", album="Album A", context="ALBUM"),
            play_row(media="VIDEO", duration="999999", album="Album A", context="ALBUM"),
            play_row(item_type="STREAM", duration="999999", album="Album A", context="ALBUM"),
            play_row(duration="0", album="Album A", context="ALBUM"),
            play_row(duration="-5", album="Album A", context="ALBUM"),
            play_row(duration="12.5", album="Album A", context="ALBUM"),
            play_row(duration="999999", album="Album A", timestamp="", context="ALBUM"),
            play_row(duration="999999", album="Album A", offset="99999", context="ALBUM"),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            activity = write_fixture(
                Path(tmp),
                daily=daily,
                play=play,
                play_header=PLAY_HEADER_WITH_CONTEXT,
            )
            archive = replay.build_archive(activity)

        self.assertEqual(archive["schemaVersion"], 1)
        self.assertEqual(
            [period["key"] for period in archive["periods"]],
            ["2024", "2024-02", "2024-03"],
        )
        march = period_by_key(archive, "2024-03")
        albums = {item["name"]: item for item in march["albums"]}
        self.assertEqual(
            [(item["name"], item["milliseconds"]) for item in march["albums"]],
            [("Album B", 512000), ("Album A", 255000)],
        )
        self.assertEqual(albums["Album A"]["milliseconds"], 255000)
        self.assertEqual(albums["Album A"]["albumContextMilliseconds"], 131000)
        self.assertEqual(albums["Album A"]["unknownContextMilliseconds"], 56000)
        self.assertEqual(albums["Album B"]["milliseconds"], 512000)
        self.assertEqual(albums["Album B"]["albumContextMilliseconds"], 0)
        self.assertEqual(albums["Album B"]["unknownContextMilliseconds"], 0)
        for item in march["albums"]:
            self.assertIsNone(item["plays"])
            self.assertLessEqual(
                item["albumContextMilliseconds"] + item["unknownContextMilliseconds"],
                item["milliseconds"],
            )

        annual = period_by_key(archive, "2024")
        annual_albums = {item["name"]: item for item in annual["albums"]}
        self.assertEqual(annual_albums["Album A"]["milliseconds"], 255000)
        self.assertEqual(annual_albums["Album A"]["albumContextMilliseconds"], 131000)
        self.assertEqual(annual_albums["Album A"]["unknownContextMilliseconds"], 56000)
        self.assertEqual(annual_albums["Album C"]["milliseconds"], 256000)
        self.assertEqual(annual_albums["Album C"]["albumContextMilliseconds"], 256000)
        self.assertEqual(annual_albums["Album C"]["unknownContextMilliseconds"], 0)

        february = period_by_key(archive, "2024-02")
        feb_albums = {item["name"]: item for item in february["albums"]}
        self.assertEqual(set(feb_albums), {"Album C"})
        self.assertEqual(feb_albums["Album C"]["albumContextMilliseconds"], 256000)
        self.assertEqual(feb_albums["Album C"]["unknownContextMilliseconds"], 0)

    def test_missing_container_type_column_reports_unavailable_not_zero(self) -> None:
        daily = [daily_row(track_id="song-1", date="2024-03-01", description="Artist - Song")]
        play = [
            play_row(duration="1000", album="Album A"),
            play_row(duration="5000", album="Album B"),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            activity = write_fixture(Path(tmp), daily=daily, play=play)
            archive = replay.build_archive(activity)
            legacy = replay.load_album_totals(activity / replay.PLAY_ACTIVITY_CSV)

        march = period_by_key(archive, "2024-03")
        self.assertEqual(
            [(item["name"], item["milliseconds"]) for item in march["albums"]],
            [("Album B", 5000), ("Album A", 1000)],
        )
        for item in march["albums"]:
            self.assertIsNone(item["albumContextMilliseconds"])
            self.assertIsNone(item["unknownContextMilliseconds"])
        self.assertEqual(dict(legacy["2024-03"]), {"Album A": 1000, "Album B": 5000})

    def test_album_context_zero_when_column_present_with_only_other_contexts(self) -> None:
        daily = [daily_row(track_id="song-1", date="2024-03-01", description="Artist - Song")]
        play = [
            play_row(duration="1000", album="Album A", context="Playlist"),
            play_row(duration="2000", album="Album B", context="Radio"),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            activity = write_fixture(
                Path(tmp),
                daily=daily,
                play=play,
                play_header=PLAY_HEADER_WITH_CONTEXT,
            )
            archive = replay.build_archive(activity)
        march = period_by_key(archive, "2024-03")
        for item in march["albums"]:
            self.assertEqual(item["albumContextMilliseconds"], 0)
            self.assertEqual(item["unknownContextMilliseconds"], 0)

    def test_sparse_missing_metadata_attribution_and_collisions(self) -> None:
        tracks = [
            make_track(apple_id="10", artist="Credited One", genre="Rock", title="T1"),
            make_track(apple_id="20", artist="Conflict Artist", genre="Jazz", title="T2"),
            make_track(apple_id="20", artist="Conflict Artist", genre="Rock", title="T2"),
            make_track(apple_id="30", artist="Solo Artist", genre="Pop", title="T3"),
            make_track(apple_id="30", artist="Solo Artist", genre="", title="T3"),
            make_track(apple_id="40", tag_id="tag40", artist="Tag Artist", genre="Electronic", title="T4"),
            make_track(tag_id="400", artist="Tag Only", genre="Electronic", title="T4"),
            make_track(purchased_id="500", artist="Purchased Artist", genre="Folk", title="T5"),
            make_track(track_id="lib600", artist="Lib ID Artist", genre="Metal", title="T6"),
            make_track(apple_id="60", artist="No Genre Artist", genre="", title="T7"),
            make_track(apple_id="70", artist="Conflict One", genre="Ambient", title="T8"),
            make_track(apple_id="70", artist="Conflict Two", genre="Ambient", title="T9"),
            make_track(apple_id="80", artist="Solo Artist", genre=" Blues ", title="T10"),
        ]
        daily = [
            daily_row(
                track_id="10",
                date="2024-06-01",
                duration="1000",
                plays="2",
                skips="1",
                description="Collaborator A & Collaborator B - Joint Track",
            ),
            daily_row(track_id="20", date="2024-06-01", duration="2000", plays="1", description="N/A"),
            daily_row(track_id="30", date="2024-06-01", duration="3000", plays="3", skips="2", description="No Delimiter Label"),
            daily_row(
                track_id="tag40",
                date="2024-06-01",
                duration="4000",
                plays="1",
                description="Missing Desc Artist - Multi - Delimiter - Title",
            ),
            daily_row(track_id="400", date="2024-06-01", duration="500", plays="4", description="No Delimiter Four"),
            daily_row(track_id="500", date="2024-06-01", duration="600", plays="1", description="Purchased Row - Song Five"),
            daily_row(track_id="lib600", date="2024-06-01", duration="700", plays="1", description="Lib Row - Song Six"),
            daily_row(track_id="60", date="2024-06-01", duration="800", plays="1", description=""),
            daily_row(track_id="70", date="2024-06-01", duration="900", plays="1", description="N/A"),
            daily_row(track_id="80", date="2024-06-01", duration="400", plays="1", description="Artist Desc - Song Ten"),
            daily_row(track_id="10", date="2024-06-01", duration="99999", plays="5", description="Apple Music 1"),
            daily_row(track_id="10", date="2024-06-01", duration="88888", plays="4", description="Beats 1"),
            daily_row(track_id="10", media="VIDEO", date="2024-06-01", duration="77777", description="Video Artist - Video Song"),
            daily_row(date="20240230", duration="6666", description="Bad Date Artist - Bad Date"),
            daily_row(date="2024-06-01", duration="bad", description="Bad Duration Artist - Bad Duration"),
            daily_row(date="2024-06-01", duration="-10", description="Negative Artist - Negative"),
            daily_row(track_id="unknown", date="2024-06-03", duration="0", plays="0", skips="7", description="Zero Artist - Zero Song"),
            daily_row(track_id="unknown2", date="2024-06-02", duration="500", plays="", skips="", description="Blank Counts - Blank"),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            activity = write_fixture(Path(tmp), tracks=tracks, daily=daily)
            archive = replay.build_archive(activity)

        self.assertEqual(archive["periods"][0]["key"], "2024")
        period = period_by_key(archive, "2024-06")
        self.assertEqual(period["firstDay"], "2024-06-01")
        self.assertEqual(period["lastDay"], "2024-06-03")
        self.assertTrue(period["partial"])
        self.assertEqual(period["milliseconds"], 14400)
        self.assertEqual(period["plays"], 16)
        self.assertEqual(period["skips"], 10)
        self.assertEqual(period["activeDays"], 2)
        self.assertEqual(period["streakDays"], 2)
        self.assertEqual((period["streakStart"], period["streakEnd"]), ("2024-06-01", "2024-06-02"))
        self.assertEqual(period["artistCount"], 11)
        self.assertEqual(period["songCount"], 11)
        self.assertEqual(period["genreMilliseconds"], 11100)
        self.assertEqual(len(period["daily"]), 3)
        self.assertEqual(
            period["daily"][2],
            {"date": "2024-06-03", "milliseconds": 0, "plays": 0},
        )

        artists = {item["name"]: item for item in period["artists"]}
        self.assertEqual(artists["Collaborator A & Collaborator B"]["plays"], 2)
        self.assertEqual(artists["Conflict Artist"]["milliseconds"], 2000)
        self.assertEqual(artists["Solo Artist"]["milliseconds"], 3000)
        self.assertEqual(artists["Missing Desc Artist"]["milliseconds"], 4000)
        self.assertNotIn("Tag Artist", artists)
        self.assertEqual(artists["Tag Only"]["milliseconds"], 500)
        self.assertEqual(artists["Lib Row"]["milliseconds"], 700)
        self.assertEqual(artists["No Genre Artist"]["milliseconds"], 800)
        self.assertEqual(artists["Zero Artist"]["milliseconds"], 0)
        self.assertEqual(artists["Blank Counts"]["milliseconds"], 500)
        self.assertNotIn("Conflict One", artists)
        self.assertNotIn("Conflict Two", artists)
        self.assertNotIn("Apple Music 1", {item["name"] for item in period["songs"]})
        self.assertNotIn("Beats 1", {item["name"] for item in period["songs"]})

        songs = {item["name"]: item for item in period["songs"]}
        self.assertEqual(songs["N/A"]["milliseconds"], 2900)
        self.assertEqual(songs["N/A"]["plays"], 2)
        self.assertEqual(songs["Collaborator A & Collaborator B - Joint Track"]["milliseconds"], 1000)
        self.assertIn("Missing Desc Artist - Multi - Delimiter - Title", songs)
        self.assertIn("", songs)
        self.assertEqual(songs["Artist Desc - Song Ten"]["milliseconds"], 400)
        self.assertNotIn("Video Artist - Video Song", songs)
        self.assertNotIn("Bad Date Artist - Bad Date", songs)

        genres = {item["name"]: item for item in period["genres"]}
        self.assertEqual(
            set(genres),
            {"Rock", "Pop", "Electronic", "Folk", "Metal", "Ambient", "Blues"},
        )
        self.assertEqual(genres["Electronic"]["milliseconds"], 4500)
        self.assertEqual(genres["Electronic"]["plays"], 5)
        self.assertEqual(genres["Ambient"]["milliseconds"], 900)
        self.assertNotIn("Jazz", genres)

    def test_atomic_cli_output_is_private_safe_and_cleans_temp_files(self) -> None:
        tracks = [
            make_track(apple_id="secret-id", artist="SECRET LIBRARY ARTIST", genre="SECRET GENRE", title="SECRET TITLE")
        ]
        daily = [
            daily_row(
                track_id="secret-id",
                date="2024-07-04",
                duration="1500",
                plays="2",
                skips="1",
                description="SECRET ARTIST - SECRET SONG",
            )
        ]
        play = [
            play_row(
                duration="90000",
                album="SECRET ALBUM",
                timestamp="2024-07-04T12:00:00Z",
            )
        ]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            activity = write_fixture(root, tracks=tracks, daily=daily, play=play)
            output = root / "out" / "replay.json"
            stdout = io.StringIO()
            stderr = io.StringIO()
            with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                code = replay.main(["--input", str(activity), "--output", str(output)])
            self.assertEqual(code, 0)
            self.assertEqual(stderr.getvalue(), "")
            self.assertTrue(output.is_file())
            self.assertEqual([path.name for path in output.parent.iterdir()], ["replay.json"])
            for secret in ("SECRET ARTIST", "SECRET SONG", "SECRET ALBUM", "SECRET GENRE", "secret-id"):
                self.assertNotIn(secret, stdout.getvalue())
                self.assertNotIn(secret, stderr.getvalue())
            archive = json.loads(output.read_text(encoding="utf-8"))
            self.assertEqual(archive["schemaVersion"], 1)
            self.assertEqual(archive["through"], "2024-07-04")
            self.assertEqual(len(archive["periods"]), 2)
            self.assertEqual(
                set(archive["periods"][0].keys()),
                {
                    "key",
                    "firstDay",
                    "lastDay",
                    "partial",
                    "milliseconds",
                    "plays",
                    "skips",
                    "activeDays",
                    "artistCount",
                    "songCount",
                    "streakDays",
                    "streakStart",
                    "streakEnd",
                    "artists",
                    "songs",
                    "albums",
                    "genres",
                    "daily",
                    "genreMilliseconds",
                },
            )
            month = period_by_key(archive, "2024-07")
            self.assertEqual(month["artists"][0]["name"], "SECRET ARTIST")
            self.assertEqual(month["songs"][0]["name"], "SECRET ARTIST - SECRET SONG")
            self.assertEqual(month["albums"][0]["name"], "SECRET ALBUM")
            self.assertIsNone(month["albums"][0]["plays"])
            self.assertEqual(month["genres"][0]["name"], "SECRET GENRE")
            self.assertEqual(month["genreMilliseconds"], 1500)
            # A second run overwrites atomically and still leaves no temp files.
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(replay.main(["--input", str(root), "--output", str(output)]), 0)
            self.assertEqual([path.name for path in output.parent.iterdir()], ["replay.json"])

            # Failing serialization removes the temporary file and keeps target intact.
            before = output.read_text(encoding="utf-8")
            with self.assertRaises(TypeError):
                replay.write_json_atomic(output, {"bad": {1, 2}})
            self.assertEqual(output.read_text(encoding="utf-8"), before)
            self.assertEqual([path.name for path in output.parent.iterdir()], ["replay.json"])

            # Missing input is a safe, non-zero CLI error without row data.
            err = io.StringIO()
            with contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(
                    replay.main(["--input", str(root / "absent"), "--output", str(output)]),
                    1,
                )
            self.assertIn("error", err.getvalue())

    def test_reference_reconciliation_when_available(self) -> None:
        reference_path = os.environ.get("REPLAY_REFERENCE_HTML")
        if not reference_path:
            self.skipTest("REPLAY_REFERENCE_HTML is not set")
        html_path = Path(reference_path)
        if not html_path.is_file():
            self.skipTest("reference HTML is unavailable")
        input_path = Path(os.environ.get("REPLAY_REAL_INPUT", str(replay.DEFAULT_INPUT)))
        if not input_path.exists():
            self.skipTest("real export is unavailable")
        html = html_path.read_text(encoding="utf-8")
        match = re.search(
            r'<script id="replay-data" type="application/json">(.*?)</script>',
            html,
            re.DOTALL,
        )
        if match is None:
            self.skipTest("reference HTML has no replay data")
        reference = json.loads(match.group(1))
        archive = replay.build_archive(input_path)
        periods = {period["key"]: period for period in archive["periods"]}

        self.assertEqual(archive["through"], reference["latest_recorded_day"])
        expected_keys = []
        for year, year_data in reference["years"].items():
            expected_keys.append(year)
            for index, month_data in enumerate(year_data["periods"]["12-31"]["months"]):
                if month_data.get("recorded_from"):
                    expected_keys.append(f"{year}-{index + 1:02d}")
        expected_keys.sort()
        self.assertEqual(sorted(periods), expected_keys)
        self.assertEqual([period["key"] for period in archive["periods"]], expected_keys)

        first_global = dt.date.fromisoformat(reference["macro"]["first_day"])
        last_global = dt.date.fromisoformat(reference["latest_recorded_day"])

        def expected_partial(key: str, first_day: str, last_day: str) -> bool:
            first = dt.date.fromisoformat(first_day)
            last = dt.date.fromisoformat(last_day)
            if len(key) == 4:
                year = int(key)
                cal_start, cal_end = dt.date(year, 1, 1), dt.date(year, 12, 31)
                first_boundary = first_global.year == year
                last_boundary = last_global.year == year
            else:
                year, month = int(key[:4]), int(key[5:7])
                cal_start = dt.date(year, month, 1)
                cal_end = dt.date(year, month, calendar.monthrange(year, month)[1])
                first_boundary = first_global.strftime("%Y-%m") == key
                last_boundary = last_global.strftime("%Y-%m") == key
            return (first_boundary and first > cal_start) or (
                last_boundary and last < cal_end
            )

        def check_period(key: str, ref: dict) -> None:
            period = periods.get(key)
            self.assertIsNotNone(period, f"missing period {key}")
            assert period is not None
            scalar_pairs = (
                ("milliseconds", "ms"),
                ("plays", "plays"),
                ("skips", "skips"),
                ("activeDays", "active_days"),
                ("artistCount", "artists"),
                ("songCount", "track_labels"),
                ("genreMilliseconds", "genre_coverage_ms"),
                ("firstDay", "recorded_from"),
                ("lastDay", "recorded_through"),
            )
            for field, ref_field in scalar_pairs:
                if period[field] != ref[ref_field]:
                    self.fail(f"metric mismatch {key}:{field}")
            if (
                period["streakDays"],
                period["streakStart"],
                period["streakEnd"],
            ) != (ref["streak"]["days"], ref["streak"]["start"], ref["streak"]["end"]):
                self.fail(f"streak mismatch {key}")
            if period["partial"] != expected_partial(key, period["firstDay"], period["lastDay"]):
                self.fail(f"partial mismatch {key}")
            our_days = [(row["date"], row["milliseconds"], row["plays"]) for row in period["daily"]]
            ref_days = [(row["date"], row["ms"], row["plays"]) for row in ref["days"]]
            if our_days != ref_days:
                self.fail(f"daily mismatch {key}")
            for field, ref_field in (
                ("artists", "artist_ranks"),
                ("songs", "tracks"),
                ("genres", "genres"),
            ):
                ref_ms = {item["name"]: (item["ms"], item["plays"]) for item in ref[ref_field]["ms"]}
                ref_plays = {item["name"]: (item["ms"], item["plays"]) for item in ref[ref_field]["plays"]}
                union = {**ref_plays, **ref_ms}
                ours = {
                    item["name"]: (item["milliseconds"], item["plays"])
                    for item in period[field]
                }
                if set(ours) != set(union):
                    self.fail(f"ranking membership mismatch {key}:{field}")
                if ours != union:
                    self.fail(f"ranking value mismatch {key}:{field}")
                if any(item["plays"] is None for item in period[field]):
                    self.fail(f"ranking plays null {key}:{field}")
                ordered = sorted(
                    period[field],
                    key=lambda item: (
                        -item["milliseconds"],
                        item["name"].casefold(),
                        item["name"],
                    ),
                )
                if period[field] != ordered:
                    self.fail(f"ranking order mismatch {key}:{field}")
            our_albums = [
                (item["name"], item["milliseconds"]) for item in period["albums"]
            ]
            ref_albums = [(item["name"], item["ms"]) for item in ref["albums"]["ranks"]]
            if our_albums != ref_albums:
                self.fail(f"album mismatch {key}")
            if any(item["plays"] is not None for item in period["albums"]):
                self.fail(f"album plays not null {key}")

        for year, year_data in reference["years"].items():
            annual = year_data["periods"]["12-31"]["annual"]
            check_period(year, annual)
            for index, month_data in enumerate(year_data["periods"]["12-31"]["months"]):
                if month_data.get("recorded_from"):
                    check_period(f"{year}-{index + 1:02d}", month_data)


if __name__ == "__main__":
    unittest.main()
