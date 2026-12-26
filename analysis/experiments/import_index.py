#!/usr/bin/env python3
"""Fast, deterministic, read-only projected CSV reader for Apple Play Activity.

This module is standalone and does not change existing consumers. It locates an
unambiguous export file, validates headers and row widths, streams only narrow
projected columns, and offers a benchmark against csv.DictReader. It prints
only aggregate counts and timings, never row data.

Run from the repository root:
    env PYTHONPATH=analysis uv run --project analysis python -m experiments.import_index \
        --input /path/to/extracted/export
"""

from __future__ import annotations

import argparse
import csv
import os
import sys
import time
from collections.abc import Iterator, Sequence
from decimal import Decimal, InvalidOperation
from pathlib import Path

PLAY_ACTIVITY_NAME = "Apple Music Play Activity.csv"
PROJECTED_COLUMNS = ("Event Type", "Media Type", "Play Duration Milliseconds")


class ImportCsvError(ValueError):
    """Raised for unreadable, ambiguous, or structurally invalid CSV input."""


def locate_play_activity(input_path: str | os.PathLike[str]) -> Path:
    """Return the single Play Activity CSV at or below input_path.

    Raises ImportCsvError when none or more than one candidate exists. Results
    are deterministic because directory traversal is sorted.
    """
    root = Path(input_path)
    if not root.exists():
        raise ImportCsvError("Input path does not exist")
    if root.is_file():
        if root.name != PLAY_ACTIVITY_NAME:
            raise ImportCsvError(
                f"Input file is not {PLAY_ACTIVITY_NAME}"
            )
        return root

    matches: list[Path] = []
    for current, dirs, files in os.walk(root):
        dirs.sort()
        for name in sorted(files):
            if name == PLAY_ACTIVITY_NAME:
                matches.append(Path(current) / name)
    if not matches:
        raise ImportCsvError(f"Could not locate {PLAY_ACTIVITY_NAME}")
    if len(matches) > 1:
        raise ImportCsvError(
            f"Ambiguous input: found {len(matches)} copies of {PLAY_ACTIVITY_NAME}"
        )
    return matches[0]


class ProjectedCsvReader:
    """Streaming CSV reader yielding only projected columns as tuples.

    The header is read and validated on entry. Duplicate header names and
    missing required/projected columns are rejected. Every data row must have
    exactly the header width; errors identify only the row number and widths.
    """

    def __init__(
        self,
        path: str | os.PathLike[str],
        columns: Sequence[str] = PROJECTED_COLUMNS,
        *,
        required_columns: Sequence[str] = (),
    ) -> None:
        self.path = Path(path)
        self.columns = tuple(columns)
        self.required_columns = tuple(required_columns)
        self._handle = None
        self._reader: csv.reader | None = None
        self._indices: tuple[int, ...] = ()
        self.header: tuple[str, ...] = ()
        self.ncols = 0

    def __enter__(self) -> ProjectedCsvReader:
        handle = open(
            self.path, "r", encoding="utf-8-sig", newline=""
        )
        try:
            reader = csv.reader(handle)
            try:
                raw_header = next(reader)
            except StopIteration:
                raise ImportCsvError("CSV file is empty (no header row)") from None
            except csv.Error as exc:
                raise ImportCsvError(
                    f"CSV parse error in header: {exc}"
                ) from None
            header = tuple(raw_header)
            if len(set(header)) != len(header):
                seen: set[str] = set()
                duplicates: set[str] = set()
                for name in header:
                    if name in seen:
                        duplicates.add(name)
                    seen.add(name)
                raise ImportCsvError(
                    "Duplicate CSV column(s): " + ", ".join(sorted(duplicates))
                )
            index = {name: i for i, name in enumerate(header)}
            wanted = list(dict.fromkeys((*self.required_columns, *self.columns)))
            missing = [name for name in wanted if name not in index]
            if missing:
                raise ImportCsvError(
                    "Missing CSV column(s): " + ", ".join(missing)
                )
            self.header = header
            self.ncols = len(header)
            self._indices = tuple(index[name] for name in self.columns)
            self._reader = reader
            self._handle = handle
            return self
        except BaseException:
            handle.close()
            raise

    def __exit__(self, *exc_info: object) -> None:
        if self._handle is not None:
            self._handle.close()
            self._handle = None
            self._reader = None

    def __iter__(self) -> Iterator[tuple[str, ...]]:
        reader = self._reader
        if reader is None:
            raise ImportCsvError("Reader is not open; use a with statement")
        ncols = self.ncols
        indices = self._indices
        try:
            for row_number, row in enumerate(reader, start=2):
                if len(row) != ncols:
                    raise ImportCsvError(
                        f"Malformed CSV row {row_number}: expected {ncols} "
                        f"columns, got {len(row)}"
                    )
                yield tuple(row[i] for i in indices)
        except csv.Error as exc:
            raise ImportCsvError(
                f"CSV parse error near row {reader.line_num}: {exc}"
            ) from None


def parse_positive_integer_ms(raw: str) -> int | None:
    """Return positive integral milliseconds or None, matching library.py."""
    text = str(raw).strip()
    if not text:
        return None
    if text.isascii() and text.isdigit():
        value = int(text)
        return value if value > 0 else None
    try:
        number = Decimal(text)
    except (InvalidOperation, ValueError):
        return None
    if not number.is_finite() or number <= 0:
        return None
    if number != number.to_integral_value():
        return None
    return int(number)


def scan_import_index(path: str | os.PathLike[str]) -> tuple[int, int]:
    """Return (qualifying_count, total_ms) using ProjectedCsvReader."""
    count = 0
    total_ms = 0
    with ProjectedCsvReader(path, PROJECTED_COLUMNS) as reader:
        for event_type, media_type, duration_raw in reader:
            if (
                event_type.strip() != "PLAY_END"
                or media_type.strip() != "AUDIO"
            ):
                continue
            duration_ms = parse_positive_integer_ms(duration_raw)
            if duration_ms is None:
                continue
            count += 1
            total_ms += duration_ms
    return count, total_ms


def scan_dict_reader(path: str | os.PathLike[str]) -> tuple[int, int]:
    """Reference baseline using csv.DictReader over every column."""
    count = 0
    total_ms = 0
    with open(path, "r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.DictReader(handle)
        for row in reader:
            if (
                (row["Event Type"] or "").strip() != "PLAY_END"
                or (row["Media Type"] or "").strip() != "AUDIO"
            ):
                continue
            duration_ms = parse_positive_integer_ms(
                row["Play Duration Milliseconds"] or ""
            )
            if duration_ms is None:
                continue
            count += 1
            total_ms += duration_ms
    return count, total_ms


def _run_timed(fn, path: Path) -> tuple[tuple[int, int], float]:
    started = time.perf_counter()
    result = fn(path)
    elapsed = time.perf_counter() - started
    return result, elapsed


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", required=True, help="Read-only export root")
    args = parser.parse_args(argv)

    try:
        csv_path = locate_play_activity(args.input)
        indexed, indexed_seconds = _run_timed(scan_import_index, csv_path)
        baseline, baseline_seconds = _run_timed(scan_dict_reader, csv_path)
    except (ImportCsvError, OSError, csv.Error) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    parity = indexed == baseline
    count, total_ms = indexed
    print(f"qualifying_count={count}")
    print(f"total_ms={total_ms}")
    print(f"indexed_seconds={indexed_seconds:.6f}")
    print(f"dictreader_seconds={baseline_seconds:.6f}")
    if indexed_seconds > 0:
        print(f"speedup={baseline_seconds / indexed_seconds:.3f}")
    print(f"parity={str(parity).lower()}")
    return 0 if parity else 2


if __name__ == "__main__":
    raise SystemExit(main())
