#!/usr/bin/env python3
"""Offline descriptive similar-track discovery from observed listening history.

Reads an extracted Apple Music export, selects eligible reconstructed listens
with ``ml_data``, fits ``ml_vectors.PPMISVD`` session embeddings, and reports
positive cosine neighborhoods among tracks whose human-readable title/artist
labels resolve unambiguously from the export's Library Tracks archive.

This is descriptive past association only: every observed eligible listen is
used, no train/validation/test split is made, and no benchmark or evaluation
metric is computed. Moving the two tracks together in past sessions does not
establish preference, intent, or a causal recommendation.

Labels are resolved from exact normalized (Title, Album) library rows keyed by
the same opaque track key used by the event table. A key with conflicting
title/artist display labels is rejected rather than guessed; blank artists
stay null. The album label is included alongside title/artist so same-title
versions on different albums remain distinguishable in the UI without merging
track IDs; an inconsistent display album for one key stays null.
Neighbors are restricted to included (label-resolved) track IDs.

Working memory/time are bounded by ``max_tracks`` embedding rows,
``dimensions``, ``neighbors``, and sparse session matrices. The seeded SVD is
deterministic for identical input and options. The default JSON output is the
private, git-ignored ``analysis/local/discovery.json``; stdout prints only
aggregate counts, never titles, artists, track IDs, or rows.

Run from the repository root:
    uv run --project analysis --extra ml python analysis/discovery.py \\
        --input temp --output analysis/local/discovery.json
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import tempfile
from collections import Counter
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable, Mapping, Sequence

import numpy as np

_THIS_DIR = Path(__file__).resolve().parents[2]
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats.storage import private_io  # noqa: E402
from amstats.ingestion import events  # noqa: E402
from amstats.ingestion import library  # noqa: E402
from amstats.discovery import ml_data  # noqa: E402
from amstats.discovery.ml_contract import Listen  # noqa: E402
from amstats.discovery.ml_vectors import PPMISVD  # noqa: E402

SCHEMA_VERSION = 1
DEFAULT_INPUT = "temp"
DEFAULT_OUTPUT = "analysis/local/discovery.json"
DEFAULT_NEIGHBORS = 10
DEFAULT_DIMENSIONS = 32
DEFAULT_MAX_TRACKS = 2000
DEFAULT_SEED = 0
MAX_NEIGHBORS = 50
MAX_DIMENSIONS = 256
MAX_TRACKS = 5000
COSINE_EPSILON = 1e-12
SCORE_DIGITS = 6


class DiscoveryError(Exception):
    """Expected privacy-safe discovery validation error."""


@dataclass(frozen=True, slots=True)
class TrackLabel:
    title: str
    artist: str | None
    album: str | None = None


def _validate_options(
    *,
    neighbors: int,
    dimensions: int,
    max_tracks: int,
    seed: int,
) -> None:
    if not isinstance(neighbors, int) or isinstance(neighbors, bool):
        raise DiscoveryError("neighbors must be an integer")
    if neighbors < 1 or neighbors > MAX_NEIGHBORS:
        raise DiscoveryError(f"neighbors must be between 1 and {MAX_NEIGHBORS}")
    if not isinstance(dimensions, int) or isinstance(dimensions, bool):
        raise DiscoveryError("dimensions must be an integer")
    if dimensions < 1 or dimensions > MAX_DIMENSIONS:
        raise DiscoveryError(f"dimensions must be between 1 and {MAX_DIMENSIONS}")
    if not isinstance(max_tracks, int) or isinstance(max_tracks, bool):
        raise DiscoveryError("max_tracks must be an integer")
    if max_tracks < 1 or max_tracks > MAX_TRACKS:
        raise DiscoveryError(f"max_tracks must be between 1 and {MAX_TRACKS}")
    if not isinstance(seed, int) or isinstance(seed, bool):
        raise DiscoveryError("seed must be an integer")


def resolve_labels(track_rows: Iterable[Any]) -> tuple[dict[str, TrackLabel], dict[str, int]]:
    """Resolve opaque track keys to conservative human-readable labels.

    Rows are matched with the same exact normalized (Title, Album) key as
    ``events.track_key``. Multiple identical display rows are consistent; any
    conflicting (title, artist) display pair for one key rejects that key.
    The display album is returned when consistent across rows for that key and
    is null otherwise, without rejecting the resolved title/artist.
    """
    candidates: dict[str, Counter[tuple[str, str | None, str | None]]] = {}
    counts = Counter(
        {
            "library_rows": 0,
            "missing_title_or_album": 0,
            "resolved_keys": 0,
            "colliding_keys": 0,
            "consistent_duplicate_keys": 0,
        }
    )
    for row in track_rows:
        counts["library_rows"] += 1
        if not isinstance(row, Mapping):
            counts["missing_title_or_album"] += 1
            continue
        title = library.clean_display(row.get("Title"))
        album = library.clean_display(row.get("Album"))
        key = events.track_key(title, album)
        if key is None:
            counts["missing_title_or_album"] += 1
            continue
        artist = library.clean_display(row.get("Artist")) or None
        album_label = album or None
        candidates.setdefault(key, Counter())[(title, artist, album_label)] += 1

    labels: dict[str, TrackLabel] = {}
    for key in sorted(candidates):
        choices = candidates[key]
        identities = {(title, artist) for title, artist, _album in choices}
        if len(identities) == 1:
            title, artist = next(iter(identities))
            albums = {album for _title, _artist, album in choices}
            album_label = next(iter(albums)) if len(albums) == 1 else None
            labels[key] = TrackLabel(title=title, artist=artist, album=album_label)
            counts["resolved_keys"] += 1
            if sum(choices.values()) > 1:
                counts["consistent_duplicate_keys"] += 1
        else:
            counts["colliding_keys"] += 1
    return labels, dict(counts)


def _load_library_tracks(activity_dir: Path) -> list[Any]:
    path = activity_dir / library.TRACKS_ZIP
    if not path.is_file():
        raise DiscoveryError("Library Tracks archive is missing from the export")
    try:
        rows = library.load_json_zip(path)
    except (OSError, ValueError) as exc:
        raise DiscoveryError("Could not read Library Tracks archive") from exc
    if not isinstance(rows, list):
        raise DiscoveryError("Library Tracks archive did not contain a JSON list")
    return rows


def _neighbor_payload(
    included_ids: Sequence[str],
    labels: Mapping[str, TrackLabel],
    model: PPMISVD,
    listens: Sequence[Listen],
    *,
    neighbors: int,
) -> list[dict[str, Any]]:
    """Compute positive cosine neighbors only among included IDs."""
    # Count a session once even if either recording was on repeat. Intersect
    # only the exported pairs, keeping storage linear in observed memberships.
    sessions: dict[str, set[int]] = {key: set() for key in included_ids}
    for listen in listens:
        if listen.track in sessions:
            sessions[listen.track].add(listen.session)

    vectors = []
    vector_ids: list[str] = []
    for track_id in included_ids:
        vector = model.lookup(track_id)
        if vector is None:
            continue
        norm = float(np.linalg.norm(vector))
        if not np.isfinite(norm) or norm <= 0.0:
            continue
        vectors.append(np.asarray(vector, dtype=np.float64))
        vector_ids.append(track_id)

    neighbors_by_id: dict[str, list[dict[str, Any]]] = {
        track_id: [] for track_id in included_ids
    }
    if vectors:
        matrix = np.vstack(vectors)
        norms = np.linalg.norm(matrix, axis=1)
        for index, track_id in enumerate(vector_ids):
            dots = matrix @ matrix[index]
            denom = norms * norms[index]
            scored: list[tuple[float, str]] = []
            for other_index, other_id in enumerate(vector_ids):
                if other_id == track_id:
                    continue
                score = float(dots[other_index] / denom[other_index])
                if not np.isfinite(score) or score <= COSINE_EPSILON:
                    continue
                score = min(1.0, score)
                scored.append((score, other_id))
            scored.sort(key=lambda item: (-item[0], item[1]))
            neighbors_by_id[track_id] = [
                {
                    "id": other_id,
                    "score": round(score, SCORE_DIGITS),
                    "sharedSessions": len(sessions[track_id] & sessions[other_id]),
                }
                for score, other_id in scored[:neighbors]
            ]

    return [
        {
            "id": track_id,
            "title": labels[track_id].title,
            "artist": labels[track_id].artist,
            "album": labels[track_id].album,
            "neighbors": neighbors_by_id[track_id],
        }
        for track_id in included_ids
    ]


def build_payload(
    listens: Sequence[Listen],
    track_rows: Iterable[Any],
    *,
    neighbors: int = DEFAULT_NEIGHBORS,
    dimensions: int = DEFAULT_DIMENSIONS,
    max_tracks: int = DEFAULT_MAX_TRACKS,
    seed: int = DEFAULT_SEED,
) -> tuple[dict[str, Any], dict[str, int]]:
    """Build the discovery v1 payload and aggregate-only summary."""
    _validate_options(
        neighbors=neighbors,
        dimensions=dimensions,
        max_tracks=max_tracks,
        seed=seed,
    )
    labels, label_stats = resolve_labels(track_rows)

    model = PPMISVD(
        dimensions=dimensions,
        max_tracks=max_tracks,
        seed=seed,
    )
    model.fit(list(listens))

    vocabulary = set(model.vocabulary)
    included_ids = sorted(track_id for track_id in vocabulary if track_id in labels)
    resolved_absent = sum(1 for track_id in labels if track_id not in vocabulary)
    unresolved_vocabulary = len(vocabulary) - len(included_ids)

    tracks = _neighbor_payload(
        included_ids,
        labels,
        model,
        listens,
        neighbors=neighbors,
    )
    payload = {"schemaVersion": SCHEMA_VERSION, "tracks": tracks}
    summary = {
        "listens": len(listens),
        "vocabulary_tracks": len(vocabulary),
        "label_keys_resolved": label_stats["resolved_keys"],
        "label_keys_colliding": label_stats["colliding_keys"],
        "included_tracks": len(included_ids),
        "unresolved_vocabulary_tracks": unresolved_vocabulary,
        "resolved_absent_tracks": resolved_absent,
        "neighbor_links": sum(len(track["neighbors"]) for track in tracks),
    }
    return payload, summary


def build_discovery(
    input_path: str | os.PathLike[str] = DEFAULT_INPUT,
    *,
    neighbors: int = DEFAULT_NEIGHBORS,
    dimensions: int = DEFAULT_DIMENSIONS,
    max_tracks: int = DEFAULT_MAX_TRACKS,
    seed: int = DEFAULT_SEED,
) -> tuple[dict[str, Any], dict[str, int]]:
    """Load the synthetic/real export offline and build discovery payload."""
    _validate_options(
        neighbors=neighbors,
        dimensions=dimensions,
        max_tracks=max_tracks,
        seed=seed,
    )
    try:
        activity_dir = library.locate_activity_dir(input_path)
    except FileNotFoundError as exc:
        raise DiscoveryError("Could not locate Apple Music Activity export") from exc
    track_rows = _load_library_tracks(activity_dir)
    listens = ml_data.load(Path(input_path))
    return build_payload(
        listens,
        track_rows,
        neighbors=neighbors,
        dimensions=dimensions,
        max_tracks=max_tracks,
        seed=seed,
    )


def write_json_atomic(path: str | os.PathLike[str], payload: Any) -> Path:
    return private_io.write_json_atomic(path, payload)


def export_discovery(
    input_path: str | os.PathLike[str] = DEFAULT_INPUT,
    output_path: str | os.PathLike[str] = DEFAULT_OUTPUT,
    *,
    neighbors: int = DEFAULT_NEIGHBORS,
    dimensions: int = DEFAULT_DIMENSIONS,
    max_tracks: int = DEFAULT_MAX_TRACKS,
    seed: int = DEFAULT_SEED,
) -> tuple[Path, dict[str, int]]:
    payload, summary = build_discovery(
        input_path,
        neighbors=neighbors,
        dimensions=dimensions,
        max_tracks=max_tracks,
        seed=seed,
    )
    destination = write_json_atomic(output_path, payload)
    return destination, summary


def format_summary(summary: Mapping[str, int]) -> str:
    return (
        "discovery: "
        f"eligible_listens={summary['listens']} "
        f"vocabulary_tracks={summary['vocabulary_tracks']} "
        f"resolved_label_keys={summary['label_keys_resolved']} "
        f"colliding_label_keys={summary['label_keys_colliding']} "
        f"included_tracks={summary['included_tracks']} "
        f"unresolved_vocabulary_tracks={summary['unresolved_vocabulary_tracks']} "
        f"resolved_absent_tracks={summary['resolved_absent_tracks']} "
        f"neighbor_links={summary['neighbor_links']}"
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Build private offline similar-track discovery JSON from observed "
            "listening history using PPMISVD session vectors."
        )
    )
    parser.add_argument("--input", default=DEFAULT_INPUT, help="Export root or Activity folder")
    parser.add_argument("--output", default=DEFAULT_OUTPUT, help="Private discovery JSON path")
    parser.add_argument(
        "--neighbors",
        type=int,
        default=DEFAULT_NEIGHBORS,
        help=f"Neighbors per included track (1..{MAX_NEIGHBORS})",
    )
    parser.add_argument(
        "--dimensions",
        type=int,
        default=DEFAULT_DIMENSIONS,
        help=f"PPMISVD dimensions (1..{MAX_DIMENSIONS})",
    )
    parser.add_argument(
        "--max-tracks",
        type=int,
        default=DEFAULT_MAX_TRACKS,
        help=f"Embedding track cap (1..{MAX_TRACKS})",
    )
    parser.add_argument("--seed", type=int, default=DEFAULT_SEED, help="PPMISVD seed")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        from amstats.storage import export_cache

        destination = Path(args.output)
        key = None
        try:
            activity_dir = library.locate_activity_dir(args.input)
            modules = [sys.modules[__name__], library, events, ml_data]
            for name in ("ml_vectors", "ml_contract", "event_cache", "sessions"):
                module = sys.modules.get(name)
                if module is not None:
                    modules.append(module)
            key = export_cache.compute_key(
                "discovery",
                1,
                inputs=[
                    ("play_activity", activity_dir / library.PLAY_ACTIVITY_CSV),
                    ("tracks", activity_dir / library.TRACKS_ZIP),
                    ("daily_tracks", activity_dir / library.DAILY_TRACKS_CSV),
                ],
                options={
                    "input": str(args.input),
                    "output": str(args.output),
                    "neighbors": args.neighbors,
                    "dimensions": args.dimensions,
                    "max_tracks": args.max_tracks,
                    "seed": args.seed,
                },
                modules=modules,
            )
            cached = export_cache.load_cached(
                "discovery", 1, key, ["json", "stdout"]
            )
            if cached is not None:
                export_cache.write_atomic_bytes(destination, cached["json"])
                sys.stdout.write(cached["stdout"].decode("utf-8"))
                return 0
        except Exception:
            key = None
        _destination, summary = export_discovery(
            args.input,
            args.output,
            neighbors=args.neighbors,
            dimensions=args.dimensions,
            max_tracks=args.max_tracks,
            seed=args.seed,
        )
        stdout_text = format_summary(summary) + "\n"
        sys.stdout.write(stdout_text)
        if key is not None:
            export_cache.store_cached(
                "discovery",
                1,
                key,
                {
                    "json": Path(destination).read_bytes(),
                    "stdout": stdout_text.encode("utf-8"),
                },
            )
    except (DiscoveryError, ml_data.DatasetError, events.EventsError) as exc:
        print(f"discovery error: {exc}", file=sys.stderr)
        return 1
    except Exception as exc:  # privacy-safe unexpected error without data/rows
        print(f"discovery failed: {type(exc).__name__}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
