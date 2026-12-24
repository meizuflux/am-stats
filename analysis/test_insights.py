#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/insights.py.

All fixtures are invented; no private export rows or names are used.
"""

from __future__ import annotations

import calendar
import contextlib
import io
import json
import tempfile
import unittest
from datetime import date, timedelta
from pathlib import Path

import insights

HOUR_MS = 3_600_000


def ranks(*entries):
    out = []
    for entry in entries:
        if len(entry) == 2:
            name, ms = entry
            plays = None
        else:
            name, ms, plays = entry
        out.append({"name": name, "milliseconds": ms, "plays": plays})
    return out


def month_rows(year, month, day_ms, *, days=10, plays_per_day=2, start_day=1):
    rows = []
    count = calendar.monthrange(year, month)[1]
    for day in range(start_day, min(count, start_day + days - 1) + 1):
        value = day_ms(day) if callable(day_ms) else day_ms
        rows.append(
            {
                "date": date(year, month, day).isoformat(),
                "milliseconds": value,
                "plays": plays_per_day,
            }
        )
    return rows


def period(
    key,
    daily_rows,
    *,
    partial=False,
    artists=(),
    songs=(),
    albums=(),
    genres=(),
    milliseconds=None,
    plays=None,
    skips=0,
    active_days=None,
    artist_count=None,
    song_count=None,
    streak_days=0,
    streak_start=None,
    streak_end=None,
    first_day=None,
    last_day=None,
    genre_ms=None,
):
    cal_start, cal_end = insights.calendar_bounds(key)
    if len(daily_rows) > 0:
        dates = sorted(row["date"] for row in daily_rows)
        default_first, default_last = dates[0], dates[-1]
    else:
        default_first, default_last = cal_start.isoformat(), cal_end.isoformat()
    first = first_day or (cal_start.isoformat() if not partial else default_first)
    last = last_day or (cal_end.isoformat() if not partial else default_last)
    if milliseconds is None:
        milliseconds = sum(row["milliseconds"] for row in daily_rows)
    if plays is None:
        plays = sum(row["plays"] for row in daily_rows)
    if active_days is None:
        active_days = sum(1 for row in daily_rows if row["milliseconds"] > 0)
    if artist_count is None:
        artist_count = len(artists)
    if song_count is None:
        song_count = len(songs)
    if genre_ms is None:
        genre_ms = milliseconds
    return {
        "key": key,
        "firstDay": first,
        "lastDay": last,
        "partial": partial,
        "milliseconds": milliseconds,
        "plays": plays,
        "skips": skips,
        "activeDays": active_days,
        "artistCount": artist_count,
        "songCount": song_count,
        "streakDays": streak_days,
        "streakStart": streak_start,
        "streakEnd": streak_end,
        "artists": ranks(*artists),
        "songs": ranks(*songs),
        "albums": ranks(*albums),
        "genres": ranks(*genres),
        "daily": daily_rows,
        "genreMilliseconds": genre_ms,
    }


def archive(periods, *, through=None):
    ordered = sorted(periods, key=lambda p: p["key"])
    if through is None:
        through = max(p["lastDay"] for p in ordered)
    return {"schemaVersion": 1, "through": through, "periods": ordered}


def full_month(key, total_ms, *, days=10, streak_days=0, artists=(), songs=()):
    year, month = int(key[:4]), int(key[5:7])
    each = total_ms // days
    rows = month_rows(year, month, each, days=days)
    remainder = total_ms - each * days
    if rows:
        rows[-1]["milliseconds"] += remainder
    streak_start = streak_end = None
    if streak_days:
        streak_start = date(year, month, 1).isoformat()
        streak_end = (date(year, month, 1) + timedelta(days=streak_days - 1)).isoformat()
    return period(
        key,
        rows,
        artists=artists,
        songs=songs,
        streak_days=streak_days,
        streak_start=streak_start,
        streak_end=streak_end,
    )


def all_insights(data):
    return data["insights"]


def by_kind(data, kind):
    return [row for row in data["insights"] if row["kind"] == kind]


def by_kind_period(data, kind, key):
    return [row for row in data["insights"] if row["kind"] == kind and row["period"] == key]


class SchemaAndLanguageTests(unittest.TestCase):
    def setUp(self):
        self.data = insights.generate_insights(
            archive(
                [
                    full_month(
                        "2025-01",
                        10 * HOUR_MS,
                        artists=[("Synthetic Alpha", 6 * HOUR_MS), ("Synthetic Beta", 4 * HOUR_MS)],
                        songs=[("Song A", 3 * HOUR_MS), ("Song B", 2 * HOUR_MS)],
                    ),
                    full_month(
                        "2025-02",
                        15 * HOUR_MS,
                        artists=[("Synthetic Alpha", 9 * HOUR_MS), ("Synthetic Gamma", 6 * HOUR_MS)],
                        songs=[("Song B", 4 * HOUR_MS), ("Song C", 3 * HOUR_MS)],
                    ),
                ]
            )
        )

    def test_schema_and_order(self):
        data = self.data
        self.assertEqual(data["schemaVersion"], 1)
        self.assertEqual(data["through"], "2025-02-28")
        keys = {p for p in ("2025-01", "2025-02")}
        self.assertTrue(data["insights"])
        scores = [row["score"] for row in data["insights"]]
        self.assertEqual(scores, sorted(scores, reverse=True))
        ids = [row["id"] for row in data["insights"]]
        self.assertEqual(len(ids), len(set(ids)))
        for row in data["insights"]:
            self.assertEqual(
                list(row.keys()),
                ["id", "kind", "period", "title", "detail", "evidence", "score", "comparison"],
            )
            self.assertIn(row["period"], keys)
            self.assertIsInstance(row["title"], str)
            self.assertTrue(row["title"])
            self.assertIn("Coverage:", row["detail"])
            self.assertTrue(0.0 <= row["score"] <= 100.0)
            self.assertRegex(row["evidence"], r"\d")
            if row["comparison"] is not None:
                self.assertIn(row["comparison"], keys)
        json.dumps(data)

    def test_deterministic(self):
        again = insights.generate_insights(
            archive(
                [
                    full_month(
                        "2025-01",
                        10 * HOUR_MS,
                        artists=[("Synthetic Alpha", 6 * HOUR_MS), ("Synthetic Beta", 4 * HOUR_MS)],
                        songs=[("Song A", 3 * HOUR_MS), ("Song B", 2 * HOUR_MS)],
                    ),
                    full_month(
                        "2025-02",
                        15 * HOUR_MS,
                        artists=[("Synthetic Alpha", 9 * HOUR_MS), ("Synthetic Gamma", 6 * HOUR_MS)],
                        songs=[("Song B", 4 * HOUR_MS), ("Song C", 3 * HOUR_MS)],
                    ),
                ]
            )
        )
        self.assertEqual(self.data, again)

    def test_no_causal_or_significance_claims(self):
        banned = [
            "because",
            "caused",
            "cause ",
            "due to",
            "significant",
            "statistically",
            "proves",
            "proven",
            "first-ever",
            "first ever",
            "all-time",
            "all time",
        ]
        for row in all_insights(self.data):
            text = f"{row['title']} {row['detail']}".lower()
            for word in banned:
                self.assertNotIn(word, text, f"{word!r} in {row['kind']}")
            self.assertRegex(text, r"\byou\b|\byour\b")

    def test_private_names_not_printed_by_main(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "replay.json"
            output = root / "insights.json"
            source.write_text(json.dumps(self.data_archive()), encoding="utf-8")
            stdout, stderr = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                code = insights.main(["--input", str(source), "--output", str(output)])
            self.assertEqual(code, 0)
            self.assertNotIn("Synthetic", stdout.getvalue())
            self.assertNotIn("Synthetic", stderr.getvalue())
            self.assertNotIn("Song", stdout.getvalue())
            written = json.loads(output.read_text(encoding="utf-8"))
            self.assertEqual(written["schemaVersion"], 1)

    def data_archive(self):
        return archive(
            [
                full_month(
                    "2025-01",
                    10 * HOUR_MS,
                    artists=[("Synthetic Alpha", 6 * HOUR_MS)],
                    songs=[("Song A", 3 * HOUR_MS)],
                ),
                full_month(
                    "2025-02",
                    15 * HOUR_MS,
                    artists=[("Synthetic Alpha", 9 * HOUR_MS)],
                    songs=[("Song B", 4 * HOUR_MS)],
                ),
            ]
        )


class CalendarCoverageTests(unittest.TestCase):
    def test_years_and_months_and_peak_months(self):
        periods = []
        for year in (2024, 2025):
            year_rows = []
            for month in range(1, 13):
                key = f"{year}-{month:02d}"
                rows = month_rows(
                    year,
                    month,
                    400_000 * month + (200_000 if year == 2025 else 0),
                    days=20,
                )
                year_rows.extend(rows)
                periods.append(
                    period(
                        key,
                        rows,
                        artists=[
                            ("Synthetic Alpha", int(rows[0]["milliseconds"] * 20 * 0.4)),
                            ("Synthetic Beta", int(rows[0]["milliseconds"] * 20 * 0.3)),
                            ("Synthetic Gamma", int(rows[0]["milliseconds"] * 20 * 0.2)),
                        ],
                        songs=[("Song A", 1_000_000), ("Song B", 900_000)],
                    )
                )
            periods.append(
                period(
                    str(year),
                    year_rows,
                    artists=[
                        ("Synthetic Alpha", int(sum(r["milliseconds"] for r in year_rows) * 0.4)),
                        ("Synthetic Beta", int(sum(r["milliseconds"] for r in year_rows) * 0.3)),
                        ("Synthetic Gamma", int(sum(r["milliseconds"] for r in year_rows) * 0.2)),
                    ],
                    songs=[("Song A", 1_000_000), ("Song B", 900_000)],
                )
            )
        data = insights.generate_insights(archive(periods))
        months = [row for row in data["insights"] if len(row["period"]) == 7]
        years = [row for row in data["insights"] if len(row["period"]) == 4]
        self.assertTrue(months)
        self.assertTrue(years)
        peaks = by_kind(data, "peak_month")
        self.assertEqual({row["period"] for row in peaks}, {"2024", "2025"})
        for row in peaks:
            self.assertIn(f"peakMonth={row['period']}-12", row["evidence"])
        self.assertIn("volume_comparison", {row["kind"] for row in years})
        self.assertIn("volume_comparison", {row["kind"] for row in months})
        year_compare = by_kind_period(data, "volume_comparison", "2025")[0]
        self.assertEqual(year_compare["comparison"], "2024")
        self.assertIn("priorCutoff=2024-12-31", year_compare["evidence"])
        self.assertTrue(by_kind(data, "volume_record"))
        self.assertTrue(all(row["comparison"] in {p["key"] for p in periods} for row in data["insights"] if row["comparison"]))

    def test_matched_calendar_cutoff_month_partial_current(self):
        prior_rows = []
        for day in range(1, 29):
            value = HOUR_MS if day <= 24 else 10 * HOUR_MS
            prior_rows.append(
                {"date": date(2025, 2, day).isoformat(), "milliseconds": value, "plays": 1}
            )
        prior = period("2025-02", prior_rows)
        current_rows = [
            {"date": date(2025, 3, day).isoformat(), "milliseconds": HOUR_MS * 3 // 2, "plays": 2}
            for day in range(1, 25)
        ]
        current = period(
            "2025-03",
            current_rows,
            partial=True,
            first_day="2025-03-01",
            last_day="2025-03-24",
        )
        data = insights.generate_insights(
            archive([prior, current], through="2025-03-24")
        )
        rows = by_kind_period(data, "volume_comparison", "2025-03")
        self.assertEqual(len(rows), 1)
        row = rows[0]
        self.assertEqual(row["comparison"], "2025-02")
        self.assertIn("currentMs=" + str(24 * HOUR_MS * 3 // 2), row["evidence"])
        self.assertIn("priorMs=" + str(24 * HOUR_MS), row["evidence"])
        self.assertIn("priorCutoff=2025-02-24", row["evidence"])
        self.assertIn("windowDays=24", row["evidence"])
        self.assertIn("changePct=+50.00", row["evidence"])
        self.assertIn("so far", row["title"])
        self.assertIn("partial", row["detail"].lower())
        self.assertNotIn("competitive", row["detail"].lower())

    def test_matched_calendar_cutoff_year_leap_and_partial_current(self):
        prior_rows = []
        day = date(2024, 1, 1)
        while day <= date(2024, 12, 31):
            if day <= date(2024, 3, 10):
                prior_rows.append({"date": day.isoformat(), "milliseconds": HOUR_MS, "plays": 1})
            day += timedelta(days=1)
        prior = period("2024", prior_rows)
        current_rows = []
        day = date(2025, 1, 1)
        while day <= date(2025, 3, 10):
            current_rows.append({"date": day.isoformat(), "milliseconds": HOUR_MS * 2, "plays": 2})
            day += timedelta(days=1)
        current = period(
            "2025",
            current_rows,
            partial=True,
            first_day="2025-01-01",
            last_day="2025-03-10",
        )
        data = insights.generate_insights(
            archive([prior, current], through="2025-03-10")
        )
        row = by_kind_period(data, "volume_comparison", "2025")[0]
        self.assertIn("priorCutoff=2024-03-10", row["evidence"])
        self.assertIn("windowDays=69", row["evidence"])
        self.assertIn("priorWindowDays=70", row["evidence"])
        self.assertIn("currentMs=" + str(69 * HOUR_MS * 2), row["evidence"])
        self.assertIn("priorMs=" + str(70 * HOUR_MS), row["evidence"])
        self.assertIn("so far", row["title"])

    def test_gap_skips_comparison(self):
        jan = full_month("2025-01", 10 * HOUR_MS, songs=[("A", 1), ("B", 1), ("C", 1), ("D", 1), ("E", 1)])
        mar = full_month("2025-03", 20 * HOUR_MS, songs=[("A", 1), ("B", 1), ("C", 1), ("D", 1), ("E", 1)])
        data = insights.generate_insights(archive([jan, mar]))
        self.assertFalse(by_kind_period(data, "volume_comparison", "2025-03"))
        self.assertFalse(by_kind_period(data, "rotation", "2025-03"))
        self.assertFalse(by_kind_period(data, "artist_rank_change", "2025-03"))
        # A single isolated complete period is never a volume record.
        self.assertFalse(by_kind(data, "volume_record"))

    def test_comparable_support_thresholds(self):
        # Only two active days in the prior month: below comparable support.
        jan_rows = [
            {"date": "2025-01-01", "milliseconds": 5 * HOUR_MS, "plays": 2},
            {"date": "2025-01-02", "milliseconds": 5 * HOUR_MS, "plays": 2},
        ]
        jan = period("2025-01", jan_rows)
        feb = full_month("2025-02", 20 * HOUR_MS)
        data = insights.generate_insights(archive([jan, feb]))
        self.assertFalse(by_kind_period(data, "volume_comparison", "2025-02"))

        # Too short a calendar window is also skipped.
        jan_rows = [
            {"date": date(2025, 1, day).isoformat(), "milliseconds": HOUR_MS, "plays": 1}
            for day in range(1, 5)
        ]
        jan = period("2025-01", jan_rows)
        feb_rows = [
            {"date": date(2025, 2, day).isoformat(), "milliseconds": HOUR_MS, "plays": 1}
            for day in range(1, 5)
        ]
        feb = period("2025-02", feb_rows, partial=True, first_day="2025-02-01", last_day="2025-02-04")
        data = insights.generate_insights(archive([jan, feb], through="2025-02-04"))
        self.assertFalse(by_kind_period(data, "volume_comparison", "2025-02"))

    def test_partial_prior_and_partial_current_start_skip_volume_comparison(self):
        prior_rows = [
            {"date": date(2025, 2, day).isoformat(), "milliseconds": HOUR_MS, "plays": 1}
            for day in range(1, 21)
        ]
        prior_partial = period(
            "2025-02",
            prior_rows,
            partial=True,
            first_day="2025-02-01",
            last_day="2025-02-20",
        )
        current = full_month("2025-03", 20 * HOUR_MS)
        data = insights.generate_insights(archive([prior_partial, current], through="2025-03-31"))
        self.assertFalse(by_kind_period(data, "volume_comparison", "2025-03"))

        prior = period("2025-02", prior_rows)
        late_rows = [
            {"date": date(2025, 3, day).isoformat(), "milliseconds": HOUR_MS, "plays": 1}
            for day in range(10, 25)
        ]
        current_late = period(
            "2025-03",
            late_rows,
            partial=True,
            first_day="2025-03-10",
            last_day="2025-03-24",
        )
        data = insights.generate_insights(archive([prior, current_late], through="2025-03-24"))
        self.assertFalse(by_kind_period(data, "volume_comparison", "2025-03"))

    def test_zero_prior_volume_skips_comparison(self):
        prior_rows = [
            {"date": date(2025, 1, day).isoformat(), "milliseconds": 0, "plays": 0}
            for day in range(1, 11)
        ]
        prior = period("2025-01", prior_rows, milliseconds=0, plays=0, active_days=0)
        current = full_month("2025-02", 20 * HOUR_MS)
        data = insights.generate_insights(archive([prior, current]))
        self.assertFalse(by_kind_period(data, "volume_comparison", "2025-02"))


class MetricTests(unittest.TestCase):
    def test_top_five_share_denominator_and_cap_caveat(self):
        artists = [
            ("A", 2000),
            ("B", 1000),
            ("C", 800),
            ("D", 600),
            ("E", 400),
            ("F", 200),
        ]
        p = period(
            "2025-05",
            month_rows(2025, 5, 1000, days=10),
            artists=artists,
            milliseconds=10_000,
            artist_count=100,
        )
        row = by_kind_period(insights.generate_insights(archive([p])), "top_five_share", "2025-05")[0]
        self.assertIn("topFiveMs=4800; periodMs=10000; sharePct=48.00", row["evidence"])
        self.assertIn("listedArtists=6; artistCount=100", row["evidence"])
        self.assertIn("48%", row["title"])
        self.assertIn("denominator remains the full period milliseconds", row["detail"])

    def test_top_five_fewer_than_five(self):
        p = period(
            "2025-05",
            month_rows(2025, 5, 1000, days=10),
            artists=[("A", 5000), ("B", 3000), ("C", 2000)],
            milliseconds=20_000,
            artist_count=3,
        )
        row = by_kind_period(insights.generate_insights(archive([p])), "top_five_share", "2025-05")[0]
        self.assertIn("topFiveMs=10000; periodMs=20000; sharePct=50.00", row["evidence"])
        self.assertIn("Only 3 artists", row["detail"])
        self.assertIn("3 retained artists", row["title"])

    def test_top_artist_tie_uses_alphabetical_order(self):
        p = period(
            "2025-05",
            month_rows(2025, 5, 1000, days=10),
            artists=[("Synthetic Zebra", 3000), ("Synthetic Alpha", 3000), ("Other", 1000)],
            milliseconds=10_000,
        )
        data = insights.generate_insights(archive([p]))
        row = by_kind_period(data, "artist_dominance", "2025-05")[0]
        self.assertIn("tie=true", row["evidence"])
        self.assertIn("Synthetic Alpha", row["title"])
        self.assertIn("tied", row["detail"])
        top = by_kind_period(data, "top_five_share", "2025-05")[0]
        self.assertIn("topNames=Synthetic Alpha, Synthetic Zebra, Other", top["evidence"])

    def test_intensity_uses_active_days_denominator(self):
        rows = [
            {"date": "2025-05-01", "milliseconds": HOUR_MS * 3, "plays": 10},
            {"date": "2025-05-03", "milliseconds": HOUR_MS * 2, "plays": 10},
            {"date": "2025-05-09", "milliseconds": HOUR_MS * 2, "plays": 10},
        ]
        p = period("2025-05", rows, active_days=3, plays=30)
        row = by_kind_period(insights.generate_insights(archive([p])), "active_day_intensity", "2025-05")[0]
        self.assertIn("totalMs=" + str(7 * HOUR_MS), row["evidence"])
        self.assertIn("activeDays=3", row["evidence"])
        self.assertIn("hoursPerActiveDay=2.333", row["evidence"])
        self.assertIn("playsPerActiveDay=10.000", row["evidence"])
        self.assertIn("Active days, not calendar days", row["detail"])

    def test_peak_month_uses_period_total_and_handles_ties(self):
        # Two equal peak months: earliest key wins deterministically.
        rows = []
        for month in (1, 2, 3):
            ms = 5 * HOUR_MS if month in (1, 3) else 2 * HOUR_MS
            for day in range(1, 6):
                rows.append(
                    {"date": date(2025, month, day).isoformat(), "milliseconds": ms // 5, "plays": 1}
                )
        p = period("2025", rows, milliseconds=100 * HOUR_MS)
        row = by_kind_period(insights.generate_insights(archive([p])), "peak_month", "2025")[0]
        self.assertIn("peakMonth=2025-01", row["evidence"])
        self.assertIn("dailyObservedMs=" + str(12 * HOUR_MS), row["evidence"])
        self.assertIn("periodMs=" + str(100 * HOUR_MS), row["evidence"])
        self.assertIn("sharePct=5.00", row["evidence"])
        self.assertIn("tie=true", row["evidence"])
        self.assertIn("denominator is the reported period total", row["detail"])

    def test_partial_year_peak_is_qualified(self):
        rows = []
        for month in (1, 2):
            for day in range(1, 6):
                rows.append(
                    {"date": date(2025, month, day).isoformat(), "milliseconds": HOUR_MS, "plays": 1}
                )
        p = period(
            "2025",
            rows,
            partial=True,
            first_day="2025-01-01",
            last_day="2025-02-05",
        )
        data = insights.generate_insights(archive([p], through="2025-02-05"))
        row = by_kind_period(data, "peak_month", "2025")[0]
        self.assertIn("so far", row["title"])
        self.assertIn("not a full-year peak", row["detail"])
        self.assertIn("partial", row["detail"].lower())


class RotationAndRecordTests(unittest.TestCase):
    def test_rotation_turnover_and_artist_rank_change(self):
        jan = full_month(
            "2025-01",
            10 * HOUR_MS,
            songs=[("A", 500), ("B", 400), ("C", 300), ("D", 200), ("E", 100)],
            artists=[("A", 5000), ("B", 4000), ("C", 3000), ("D", 2000), ("E", 1000)],
        )
        feb = full_month(
            "2025-02",
            12 * HOUR_MS,
            songs=[("A", 500), ("B", 400), ("C", 300), ("F", 250), ("G", 150)],
            artists=[("A", 5000), ("C", 3000), ("D", 2500), ("E", 2000), ("B", 500)],
        )
        data = insights.generate_insights(archive([jan, feb]))
        rotation = by_kind_period(data, "rotation", "2025-02")[0]
        self.assertEqual(rotation["comparison"], "2025-01")
        self.assertIn("topN=5; entered=2; retained=3; turnoverPct=40.00", rotation["evidence"])
        self.assertIn("turned over 2 of your top 5 songs", rotation["title"])
        rank_change = by_kind_period(data, "artist_rank_change", "2025-02")[0]
        self.assertEqual(rank_change["comparison"], "2025-01")
        self.assertIn("B slipped from #2 to #5", rank_change["title"])
        self.assertIn("priorRank=2; currentRank=5; rankDelta=-3; absRankDelta=3", rank_change["evidence"])
        self.assertIn("complete calendar periods", rank_change["detail"])

    def test_rotation_tie_and_steady_and_full_only(self):
        songs = [("A", 500), ("B", 400), ("C", 300), ("D", 200), ("E", 100)]
        jan = full_month("2025-01", 10 * HOUR_MS, songs=songs)
        feb = full_month("2025-02", 10 * HOUR_MS, songs=songs)
        data = insights.generate_insights(archive([jan, feb]))
        steady = by_kind_period(data, "rotation", "2025-02")[0]
        self.assertIn("entered=0; retained=5; turnoverPct=0.00", steady["evidence"])
        self.assertIn("held steady", steady["title"])
        self.assertFalse(by_kind_period(data, "artist_rank_change", "2025-02"))

        # Partial current period suppresses rotation and rank changes.
        feb_partial = full_month("2025-02", 10 * HOUR_MS, songs=songs)
        feb_partial["partial"] = True
        data = insights.generate_insights(archive([jan, feb_partial], through="2025-02-28"))
        self.assertFalse(by_kind_period(data, "rotation", "2025-02"))
        self.assertFalse(by_kind_period(data, "artist_rank_change", "2025-02"))

        # Fewer than five retained songs is not enough comparable support.
        feb_short = full_month("2025-02", 10 * HOUR_MS, songs=songs[:4])
        data = insights.generate_insights(archive([jan, feb_short]))
        self.assertFalse(by_kind_period(data, "rotation", "2025-02"))

    def test_records_need_two_complete_preceding_periods(self):
        jan = full_month("2025-01", 10 * HOUR_MS, streak_days=2)
        feb = full_month("2025-02", 20 * HOUR_MS, streak_days=3)
        mar = full_month("2025-03", 30 * HOUR_MS, streak_days=4)
        data = insights.generate_insights(archive([jan, feb, mar]))
        self.assertFalse(by_kind_period(data, "volume_record", "2025-01"))
        self.assertFalse(by_kind_period(data, "volume_record", "2025-02"))
        record = by_kind_period(data, "volume_record", "2025-03")[0]
        self.assertIn("currentMs=" + str(30 * HOUR_MS), record["evidence"])
        self.assertIn("previousBestMs=" + str(20 * HOUR_MS), record["evidence"])
        self.assertIn("previousBestPeriod=2025-02; marginPct=50.00", record["evidence"])
        self.assertIn("chainStart=2025-01; priorCompletePeriods=2", record["evidence"])
        self.assertIn("since January 2025", record["title"])
        streak_record = by_kind_period(data, "streak_record", "2025-03")[0]
        self.assertIn("currentStreakDays=4; previousBestStreakDays=3", streak_record["evidence"])
        self.assertIn("previousBestPeriod=2025-02; marginDays=1", streak_record["evidence"])

    def test_record_ties_are_not_records(self):
        jan = full_month("2025-01", 10 * HOUR_MS, streak_days=2)
        feb = full_month("2025-02", 20 * HOUR_MS, streak_days=3)
        mar = full_month("2025-03", 20 * HOUR_MS, streak_days=3)
        data = insights.generate_insights(archive([jan, feb, mar]))
        self.assertFalse(by_kind_period(data, "volume_record", "2025-03"))
        self.assertFalse(by_kind_period(data, "streak_record", "2025-03"))

    def test_record_skips_gap_and_partial_history_but_stays_useful(self):
        jan = full_month("2025-01", 10 * HOUR_MS)
        feb = full_month("2025-02", 20 * HOUR_MS)
        apr = full_month("2025-04", 40 * HOUR_MS)
        data = insights.generate_insights(archive([jan, feb, apr]))
        self.assertFalse(by_kind_period(data, "volume_record", "2025-04"))

        # Partial January is excluded; February and March form a two-period
        # chain, so April can be a record "since February 2025".
        jan_partial = full_month(
            "2025-01", 5 * HOUR_MS, artists=[("Synthetic Alpha", 3 * HOUR_MS)]
        )
        jan_partial["partial"] = True
        feb = full_month("2025-02", 20 * HOUR_MS)
        mar = full_month("2025-03", 30 * HOUR_MS)
        apr = full_month("2025-04", 40 * HOUR_MS)
        data = insights.generate_insights(archive([jan_partial, feb, mar, apr], through="2025-04-30"))
        self.assertFalse(by_kind_period(data, "volume_record", "2025-01"))
        self.assertFalse(by_kind_period(data, "volume_record", "2025-03"))
        record = by_kind_period(data, "volume_record", "2025-04")[0]
        self.assertIn("chainStart=2025-02; priorCompletePeriods=2", record["evidence"])
        self.assertIn("since February 2025", record["title"])
        self.assertIn("partial, or missing periods", record["detail"])
        # Partial archive still produces descriptive insights.
        self.assertTrue(by_kind_period(data, "top_five_share", "2025-01"))
        self.assertTrue(by_kind_period(data, "breadth", "2025-01"))


class MissingDataAndStreakTests(unittest.TestCase):
    def test_empty_lists_and_zero_denominators_do_not_crash(self):
        p = period(
            "2025-06",
            [],
            milliseconds=5000,
            plays=0,
            active_days=0,
            artist_count=0,
            song_count=0,
            albums=[("Synthetic Album", 1000, None)],
        )
        data = insights.generate_insights(archive([p]))
        self.assertEqual(data["insights"], [])

    def test_missing_optional_daily_and_streak_dates(self):
        p = period(
            "2025-06",
            [
                {"date": "2025-06-01", "milliseconds": HOUR_MS, "plays": 1},
                {"date": "2025-06-02", "milliseconds": HOUR_MS, "plays": 1},
            ],
            streak_days=3,
            streak_start=None,
            streak_end=None,
            artists=[("A", 2 * HOUR_MS)],
            albums=[("Synthetic Album", 2 * HOUR_MS, None)],
        )
        data = insights.generate_insights(archive([p]))
        streak = by_kind_period(data, "streak", "2025-06")[0]
        self.assertIn("datesValid=false", streak["evidence"])
        self.assertIn("unavailable or inconsistent", streak["detail"])
        self.assertTrue(by_kind_period(data, "artist_dominance", "2025-06"))

    def test_streak_boundary_and_single_day(self):
        rows = [
            {"date": date(2025, 6, day).isoformat(), "milliseconds": HOUR_MS, "plays": 1}
            for day in range(1, 6)
        ]
        p = period(
            "2025-06",
            rows,
            streak_days=5,
            streak_start="2025-06-01",
            streak_end="2025-06-05",
        )
        data = insights.generate_insights(archive([p]))
        streak = by_kind_period(data, "streak", "2025-06")[0]
        self.assertIn("touchesBoundary=true", streak["evidence"])
        self.assertIn("may continue beyond the retained window", streak["detail"])
        self.assertFalse(by_kind(data, "streak_record"))

        one = full_month("2025-07", HOUR_MS, streak_days=1)
        data = insights.generate_insights(archive([one]))
        self.assertFalse(by_kind_period(data, "streak", "2025-07"))

    def test_album_plays_must_be_nullable_only(self):
        p = period(
            "2025-06",
            month_rows(2025, 6, HOUR_MS, days=5),
            albums=[("Synthetic Album", HOUR_MS, None)],
        )
        insights.validate_archive(archive([p]))
        p["albums"][0]["plays"] = 3
        insights.validate_archive(archive([p]))


class NewDescriptiveKindTests(unittest.TestCase):
    def test_weekday_rhythm_weekend_share_and_peak_day(self):
        rows = []
        for offset in range(7):
            day = date(2025, 1, 6) + timedelta(days=offset)
            ms = 4 * HOUR_MS if day.weekday() >= 5 else HOUR_MS
            rows.append({"date": day.isoformat(), "milliseconds": ms, "plays": 1})
        p = period("2025-01", rows, partial=True, first_day="2025-01-01", last_day="2025-01-12")
        data = insights.generate_insights(archive([p], through="2025-01-12"))
        row = by_kind_period(data, "weekday_rhythm", "2025-01")[0]
        self.assertEqual(row["id"], "weekday_rhythm:2025-01")
        self.assertIsNone(row["comparison"])
        self.assertIn(f"weekendMs={8 * HOUR_MS}; weekdayMs={5 * HOUR_MS}", row["evidence"])
        self.assertIn(f"weekendSharePct={8 / 13 * 100:.2f}", row["evidence"])
        self.assertIn("weekendActiveDays=2; weekdayActiveDays=5", row["evidence"])
        self.assertIn("peakWeekday=Saturday", row["evidence"])
        self.assertIn("62%", row["title"])
        self.assertIn("partial", row["detail"].lower())
        self.assertIn("Coverage:", row["detail"])
        self.assertTrue(0.0 <= row["score"] <= 100.0)
        self.assertIn("across", row["detail"].lower())
        self.assertNotIn("probability", row["detail"].lower())

    def test_weekday_rhythm_skips_sparse_or_one_sided_days(self):
        sparse = period(
            "2025-02",
            [
                {"date": "2025-02-01", "milliseconds": HOUR_MS, "plays": 1},
                {"date": "2025-02-02", "milliseconds": HOUR_MS, "plays": 1},
            ],
        )
        data = insights.generate_insights(archive([sparse]))
        self.assertFalse(by_kind(data, "weekday_rhythm"))

        # Five weekdays only: no weekend active day, so no weekday/weekend split.
        rows = [
            {"date": date(2025, 3, day).isoformat(), "milliseconds": HOUR_MS, "plays": 1}
            for day in range(3, 8)
        ]
        weekdays = period("2025-03", rows)
        data = insights.generate_insights(archive([weekdays]))
        self.assertFalse(by_kind(data, "weekday_rhythm"))

    def test_daily_consistency_steady_varied_and_sparse(self):
        steady_rows = [
            {"date": date(2025, 4, day).isoformat(), "milliseconds": 2 * HOUR_MS, "plays": 1}
            for day in range(7, 12)
        ]
        steady = period("2025-04", steady_rows)
        row = by_kind_period(insights.generate_insights(archive([steady])), "daily_consistency", "2025-04")[0]
        self.assertEqual(row["id"], "daily_consistency:2025-04")
        self.assertIn("observedActiveDays=5", row["evidence"])
        self.assertIn("coefficientOfVariationPct=0.00", row["evidence"])
        self.assertIn("classification=steady", row["evidence"])
        self.assertIn("steady", row["title"])

        varied_rows = []
        for index, day in enumerate(range(12, 17)):
            ms = 9 * HOUR_MS if index == 4 else HOUR_MS
            varied_rows.append(
                {"date": date(2025, 5, day).isoformat(), "milliseconds": ms, "plays": 1}
            )
        varied = period("2025-05", varied_rows)
        row = by_kind_period(insights.generate_insights(archive([varied])), "daily_consistency", "2025-05")[0]
        self.assertIn("classification=varied", row["evidence"])
        self.assertIn("varied", row["title"])
        self.assertIn(f"minActiveDayMs={HOUR_MS}", row["evidence"])
        self.assertIn(f"maxActiveDayMs={9 * HOUR_MS}", row["evidence"])

        # Fewer than five observed active days is below comparison support.
        sparse = period(
            "2025-06",
            [
                {"date": "2025-06-01", "milliseconds": HOUR_MS, "plays": 1},
                {"date": "2025-06-02", "milliseconds": HOUR_MS, "plays": 1},
            ],
        )
        data = insights.generate_insights(archive([sparse]))
        self.assertFalse(by_kind(data, "daily_consistency"))

    def test_year_over_year_comparable_and_partial_cutoff(self):
        prior_rows = [
            {"date": date(2024, 2, day).isoformat(), "milliseconds": HOUR_MS, "plays": 1}
            for day in range(1, 29)
        ]
        prior = period("2024-02", prior_rows)
        current_rows = [
            {"date": date(2025, 2, day).isoformat(), "milliseconds": 2 * HOUR_MS, "plays": 2}
            for day in range(1, 29)
        ]
        current = period("2025-02", current_rows)
        data = insights.generate_insights(archive([prior, current]))
        row = by_kind_period(data, "year_over_year", "2025-02")[0]
        self.assertEqual(row["id"], "year_over_year:2025-02")
        self.assertEqual(row["comparison"], "2024-02")
        self.assertIn(f"currentMs={56 * HOUR_MS}", row["evidence"])
        self.assertIn(f"priorMs={28 * HOUR_MS}", row["evidence"])
        self.assertIn("changePct=+100.00", row["evidence"])
        self.assertIn("windowDays=28; priorWindowDays=28", row["evidence"])
        self.assertIn("priorCutoff=2024-02-28", row["evidence"])
        self.assertIn("rose 100%", row["title"])
        self.assertIn("versus February 2024", row["title"])

        # Partial current month uses the same day cutoff in the prior year.
        partial_rows = [
            {"date": date(2025, 3, day).isoformat(), "milliseconds": 2 * HOUR_MS, "plays": 2}
            for day in range(1, 11)
        ]
        partial = period(
            "2025-03",
            partial_rows,
            partial=True,
            first_day="2025-03-01",
            last_day="2025-03-10",
        )
        prior_mar = period(
            "2024-03",
            [
                {"date": date(2024, 3, day).isoformat(), "milliseconds": HOUR_MS, "plays": 1}
                for day in range(1, 32)
            ],
        )
        data = insights.generate_insights(
            archive([prior_mar, partial], through="2025-03-10")
        )
        row = by_kind_period(data, "year_over_year", "2025-03")[0]
        self.assertIn("so far", row["title"])
        self.assertIn("priorCutoff=2024-03-10", row["evidence"])
        self.assertIn("partial", row["detail"].lower())

    def test_year_over_year_skips_missing_partial_or_weak_prior(self):
        current = full_month("2025-02", 20 * HOUR_MS, days=28)
        data = insights.generate_insights(archive([current]))
        self.assertFalse(by_kind(data, "year_over_year"))

        prior_partial = full_month("2024-02", 10 * HOUR_MS, days=28)
        prior_partial["partial"] = True
        data = insights.generate_insights(
            archive([prior_partial, current], through="2025-02-28")
        )
        self.assertFalse(by_kind(data, "year_over_year"))

        weak_rows = [
            {"date": "2024-02-01", "milliseconds": HOUR_MS, "plays": 1},
            {"date": "2024-02-02", "milliseconds": HOUR_MS, "plays": 1},
        ]
        weak_prior = period("2024-02", weak_rows)
        data = insights.generate_insights(archive([weak_prior, current]))
        self.assertFalse(by_kind(data, "year_over_year"))

        # Annual keys are covered by volume_comparison, not year_over_year.
        y2024 = full_month("2024-02", 10 * HOUR_MS)
        y2025 = full_month("2025-02", 20 * HOUR_MS)
        annual = period(
            "2025",
            [
                {"date": date(2025, 2, day).isoformat(), "milliseconds": HOUR_MS, "plays": 1}
                for day in range(1, 11)
            ],
        )
        annual_prior = period(
            "2024",
            [
                {"date": date(2024, 2, day).isoformat(), "milliseconds": HOUR_MS, "plays": 1}
                for day in range(1, 11)
            ],
        )
        data = insights.generate_insights(archive([y2024, y2025, annual, annual_prior]))
        self.assertFalse(by_kind_period(data, "year_over_year", "2025"))


class DedupAndScoringTests(unittest.TestCase):
    def candidate(self, kind, period_key, support, effect, *, title=None, detail=None, comparison=None):
        return insights._make_candidate(
            kind,
            period_key,
            title or f"Title {kind} {period_key}",
            detail or f"Detail {kind} {period_key} Coverage: complete period.",
            "metric=1",
            comparison,
            support,
            effect,
        )

    def test_support_and_effect_raise_raw_score(self):
        weak = self.candidate("top_five_share", "2025-01", 0.2, 0.2)
        strong = self.candidate("top_five_share", "2025-02", 0.9, 0.9)
        self.assertGreater(strong.raw_score, weak.raw_score)
        ranked = insights.rank_scored_candidates([weak, strong])
        self.assertEqual([c.id for _, c in ranked], [strong.id, weak.id])

    def test_duplicate_suppression_by_kind_period_and_text(self):
        low = self.candidate("top_five_share", "2025-01", 0.2, 0.2)
        high = self.candidate(
            "top_five_share", "2025-01", 0.9, 0.9, title="Stronger title", detail="Stronger detail Coverage: complete period."
        )
        same_text = self.candidate(
            "artist_dominance",
            "2025-02",
            0.8,
            0.8,
            title=high.title,
            detail=high.detail,
        )
        kept = insights.deduplicate([low, high, same_text])
        self.assertEqual([c.id for c in kept], [high.id])

    def test_diversity_penalty_promotes_kind_variety(self):
        same_kind = [
            self.candidate("top_five_share", f"2025-0{i}", 1.0, 1.0)
            for i in range(1, 5)
        ]
        other = self.candidate("breadth", "2025-05", 1.0, 1.0)
        self.assertLess(other.raw_score, same_kind[0].raw_score)
        scored = insights.rank_scored_candidates(same_kind + [other])
        ids = [c.id for _, c in scored]
        self.assertEqual(ids[:2], [same_kind[0].id, other.id])
        scores_by_id = {c.id: score for score, c in scored}
        scores = [score for score, _ in scored]
        self.assertEqual(scores, sorted(scores, reverse=True))
        # Later same-kind entries receive the diversity decay.
        self.assertGreater(scores[0], scores[-1])
        self.assertAlmostEqual(
            scores_by_id[same_kind[1].id],
            round(same_kind[1].raw_score * insights.DIVERSITY_DECAY, 6),
            places=5,
        )

    def test_ranked_candidates_and_insights_are_sorted(self):
        data = insights.generate_insights(
            archive(
                [
                    full_month("2025-01", 10 * HOUR_MS, artists=[("A", 6 * HOUR_MS), ("B", 4 * HOUR_MS)]),
                    full_month("2025-02", 12 * HOUR_MS, artists=[("A", 6 * HOUR_MS), ("C", 6 * HOUR_MS)]),
                    full_month("2025-03", 15 * HOUR_MS, artists=[("C", 9 * HOUR_MS), ("A", 6 * HOUR_MS)]),
                ]
            )
        )
        scores = [row["score"] for row in data["insights"]]
        self.assertEqual(scores, sorted(scores, reverse=True))

        candidates = [
            self.candidate("top_five_share", "2025-01", 0.9, 0.9),
            self.candidate("top_five_share", "2025-02", 0.8, 0.8),
            self.candidate("breadth", "2025-03", 0.75, 0.75),
        ]
        ranked = insights.rank_candidates(candidates)
        self.assertEqual(len(ranked), 3)
        self.assertEqual(ranked[0].id, "top_five_share:2025-01")


class ValidationAndCliTests(unittest.TestCase):
    def simple_archive(self):
        return archive(
            [
                full_month(
                    "2025-01",
                    10 * HOUR_MS,
                    artists=[("Synthetic Alpha", 6 * HOUR_MS)],
                    songs=[("Song A", 3 * HOUR_MS)],
                ),
                full_month(
                    "2025-02",
                    12 * HOUR_MS,
                    artists=[("Synthetic Alpha", 7 * HOUR_MS)],
                    songs=[("Song A", 4 * HOUR_MS)],
                ),
            ]
        )

    def test_cli_atomic_write_and_no_temp_left(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "replay.json"
            output = root / "nested" / "insights.json"
            source.write_text(json.dumps(self.simple_archive()), encoding="utf-8")
            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                code = insights.main(["--input", str(source), "--output", str(output)])
            self.assertEqual(code, 0)
            self.assertTrue(output.exists())
            payload = json.loads(output.read_text(encoding="utf-8"))
            self.assertEqual(payload["schemaVersion"], 1)
            self.assertEqual(payload["through"], "2025-02-28")
            leftovers = [p.name for p in output.parent.iterdir() if p.name != output.name]
            self.assertEqual(leftovers, [])
            self.assertIn("Wrote", stdout.getvalue())

    def test_cli_preserves_existing_output_on_invalid_input(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "replay.json"
            output = root / "insights.json"
            output.write_text('{"old": true}\n', encoding="utf-8")
            bad = self.simple_archive()
            bad["schemaVersion"] = 2
            source.write_text(json.dumps(bad), encoding="utf-8")
            stderr = io.StringIO()
            with contextlib.redirect_stderr(stderr):
                code = insights.main(["--input", str(source), "--output", str(output)])
            self.assertEqual(code, 2)
            self.assertEqual(output.read_text(encoding="utf-8"), '{"old": true}\n')
            self.assertEqual({p.name for p in root.iterdir()}, {"replay.json", "insights.json"})
            self.assertIn("schemaVersion", stderr.getvalue())

    def test_missing_input_and_invalid_json_return_two(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            missing = root / "nope.json"
            output = root / "insights.json"
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(insights.main(["--input", str(missing), "--output", str(output)]), 2)
            self.assertFalse(output.exists())
            broken = root / "broken.json"
            broken.write_text("{not json", encoding="utf-8")
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(insights.main(["--input", str(broken), "--output", str(output)]), 2)
            self.assertFalse(output.exists())

    def test_validation_rejects_contract_violations(self):
        def mutate(change):
            data = self.simple_archive()
            change(data)
            with self.assertRaises(insights.ArchiveError):
                insights.validate_archive(data)

        mutate(lambda d: d.update(schemaVersion=0))
        mutate(lambda d: d.update(through="2025-02-30"))
        mutate(lambda d: d["periods"][0].update(key="2025-13"))
        mutate(lambda d: d["periods"][0].update(key="25-01"))
        mutate(lambda d: d["periods"][1].update(key="2025-01"))
        mutate(lambda d: d["periods"][0].update(firstDay="2025-01-02"))
        mutate(lambda d: d["periods"][0].update(lastDay="2025-03-01"))
        mutate(lambda d: d["periods"][0].update(milliseconds=-1))
        mutate(lambda d: d["periods"][0].update(milliseconds=True))
        mutate(lambda d: d["periods"][0].update(partial="false"))
        mutate(lambda d: d["periods"][0].update(streakStart="2025-02-01", streakEnd="2025-01-01"))
        mutate(lambda d: d["periods"][0]["daily"].append(dict(d["periods"][0]["daily"][0])))
        mutate(lambda d: d["periods"][0]["daily"].append({"date": "2025-02-01", "milliseconds": 1, "plays": 1}))
        mutate(lambda d: d["periods"][0]["artists"].append({"name": "Bad", "milliseconds": "5", "plays": 1}))
        mutate(lambda d: d["periods"][0]["albums"].append({"name": "Bad", "milliseconds": 5, "plays": -1}))
        mutate(lambda d: d["periods"][0].pop("daily"))
        mutate(lambda d: d.update(periods=[]))

    def test_validation_accepts_partial_and_null_streak(self):
        data = self.simple_archive()
        data["periods"][1].update(
            partial=True,
            firstDay="2025-02-01",
            lastDay="2025-02-14",
            streakDays=0,
            streakStart=None,
            streakEnd=None,
        )
        data["through"] = "2025-02-14"
        insights.validate_archive(data)

    def test_cli_defaults_are_repo_root_paths(self):
        self.assertEqual(insights.DEFAULT_INPUT, Path("analysis/local/replay.json"))
        self.assertEqual(insights.DEFAULT_OUTPUT, Path("analysis/local/insights.json"))

    def test_write_atomic_json_cleans_temp_on_replace_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / "insights.json"
            target.write_text("old", encoding="utf-8")
            original = insights.os.replace

            def fail_replace(src, dst):
                raise OSError("simulated replace failure")

            insights.os.replace = fail_replace
            try:
                with self.assertRaises(OSError):
                    insights.write_atomic_json(target, {"schemaVersion": 1})
            finally:
                insights.os.replace = original
            self.assertEqual(target.read_text(encoding="utf-8"), "old")
            self.assertEqual([p.name for p in root.iterdir()], ["insights.json"])


if __name__ == "__main__":
    unittest.main()
