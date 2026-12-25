#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/import_index.py (no personal data)."""

from __future__ import annotations

import csv
import sys
import tempfile
import unittest
from pathlib import Path

_THIS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(_THIS_DIR))
from experiments import import_index  # noqa: E402

HEADER = [
    "Event Type",
    "Media Type",
    "Play Duration Milliseconds",
    "Song Name",
]
ROWS = [
    ["PLAY_END", "AUDIO", "1000", "Alpha"],
    ["PLAY_END", "AUDIO", "0", "Zero"],
    ["PLAY_END", "AUDIO", "-5", "Negative"],
    ["PLAY_END", "AUDIO", "12.5", "Fraction"],
    ["PLAY_END", "AUDIO", "NaN", "NotANumber"],
    ["PLAY_END", "AUDIO", "3e3", "Exponent"],
    ["PLAY_END", "AUDIO", " 250 ", "SPACE"],
    ["PLAY_END", "VIDEO", "5000", "Video"],
    ["PLAY_START", "AUDIO", "5000", "Start"],
    ["PLAY_END", "AUDIO", "5000", "Beta"],
]


def write_csv(path: Path, header=HEADER, rows=ROWS, *, bom=False) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    encoding = "utf-8-sig" if bom else "utf-8"
    with open(path, "w", encoding=encoding, newline="") as handle:
        writer = csv.writer(handle)
        writer.writerow(header)
        writer.writerows(rows)
    return path


class ImportIndexTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_projection_and_positive_integer_scan(self) -> None:
        path = write_csv(self.root / "activity.csv")
        with import_index.ProjectedCsvReader(path) as reader:
            self.assertEqual(reader.header, tuple(HEADER))
            rows = list(reader)
        self.assertEqual(rows[0], ("PLAY_END", "AUDIO", "1000"))
        self.assertEqual(len(rows), len(ROWS))
        # 1000 + 3000 (3e3) + 250 (spaces) + 5000 = 9250
        self.assertEqual(import_index.scan_import_index(path), (4, 9250))
        self.assertEqual(
            import_index.scan_import_index(path),
            import_index.scan_dict_reader(path),
        )

    def test_bom_header_is_stripped(self) -> None:
        path = write_csv(self.root / "bom.csv", bom=True)
        with import_index.ProjectedCsvReader(path) as reader:
            self.assertEqual(reader.header[0], "Event Type")
            self.assertEqual(len(list(reader)), len(ROWS))
        self.assertEqual(import_index.scan_import_index(path), (4, 9250))

    def test_duplicate_header_rejected(self) -> None:
        path = write_csv(
            self.root / "dup.csv",
            HEADER + ["Event Type"],
            [row + ["x"] for row in ROWS],
        )
        with self.assertRaisesRegex(import_index.ImportCsvError, "Duplicate"):
            with import_index.ProjectedCsvReader(path):
                pass

    def test_missing_header_rejected(self) -> None:
        path = write_csv(
            self.root / "missing.csv",
            ["Event Type", "Media Type", "Song Name"],
            [["PLAY_END", "AUDIO", "Alpha"]],
        )
        with self.assertRaisesRegex(import_index.ImportCsvError, "Play Duration"):
            with import_index.ProjectedCsvReader(path):
                pass

    def test_projected_columns_all_required(self) -> None:
        path = write_csv(self.root / "narrow.csv", ["Event Type"], [["PLAY_END"]])
        with self.assertRaisesRegex(import_index.ImportCsvError, "Missing"):
            with import_index.ProjectedCsvReader(
                path, ("Event Type",), required_columns=("Media Type",)
            ):
                pass

    def test_empty_file_rejected(self) -> None:
        path = self.root / "empty.csv"
        path.write_text("", encoding="utf-8")
        with self.assertRaisesRegex(import_index.ImportCsvError, "empty"):
            with import_index.ProjectedCsvReader(path):
                pass

    def test_malformed_width_short_and_long(self) -> None:
        for name, bad_row in (
            ("short.csv", ["PLAY_END", "AUDIO"]),
            ("long.csv", ["PLAY_END", "AUDIO", "1000", "Alpha", "extra"]),
        ):
            path = write_csv(self.root / name, HEADER, [ROWS[0], bad_row])
            with import_index.ProjectedCsvReader(path) as reader:
                with self.assertRaisesRegex(
                    import_index.ImportCsvError, "row 3"
                ):
                    list(reader)

    def test_locate_unique_nested(self) -> None:
        target = write_csv(
            self.root / "Export" / "Apple Music Activity" / "Apple Music Play Activity.csv"
        )
        write_csv(self.root / "Export" / "Other.csv", ["Event Type"], [["X"]])
        self.assertEqual(import_index.locate_play_activity(self.root), target)
        self.assertEqual(import_index.locate_play_activity(target), target)

    def test_locate_missing_and_ambiguous(self) -> None:
        with self.assertRaisesRegex(import_index.ImportCsvError, "Could not locate"):
            import_index.locate_play_activity(self.root)

        write_csv(self.root / "a" / import_index.PLAY_ACTIVITY_NAME)
        write_csv(self.root / "b" / import_index.PLAY_ACTIVITY_NAME)
        with self.assertRaisesRegex(import_index.ImportCsvError, "Ambiguous"):
            import_index.locate_play_activity(self.root)

    def test_locate_wrong_explicit_file(self) -> None:
        path = write_csv(self.root / "Other.csv", ["Event Type"], [["X"]])
        with self.assertRaisesRegex(import_index.ImportCsvError, "not"):
            import_index.locate_play_activity(path)


if __name__ == "__main__":
    unittest.main()
