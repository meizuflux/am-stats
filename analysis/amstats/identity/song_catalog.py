#!/usr/bin/env python3
"""Offline recording metadata enrichment for the Songs catalog.

``enrich_songs(input_root, songs)`` mutates each song dictionary in place with
the shared optional keys, without changing the song's original ``id``,
``title``, ``artist``, or ``months`` counters::

    recordingKey, isrc, albumTitle, genre, durationMS, catalogID,
    identityStatus, metadataSource

Design rules
------------

* Candidates come from ``recording_sources.load_candidates(input_root)``; no
  network, lookup service, cache, or hashing is used.
* A song row links to export candidates only through exact identifier matches
  (the Daily Tracks ``Track Identifier`` against library catalog identifiers
  or import ``Matched IDs``). Artist/title equality alone never links a row.
* Namespaces are preserved. Apple Music Track Identifiers, Purchased Track
  Identifiers, and Apple-service Import ``Matched IDs`` are separate
  namespaces even though all are numeric strings. A library row that carries
  both an Apple Music ID and a Purchased ID aliases those two IDs to the same
  library track; an Import ``Matched ID`` only links to an Apple Music ID in
  that alias component (or directly when no library row exists for the ID).
  ``catalogID`` is emitted only for a verified Apple Music catalog identifier,
  never for a Purchased identifier.
* Metadata fields are populated from ID-linked candidates only, field by
  field, and stay ``None`` when the linked candidates disagree (release,
  duration beyond the shared 1000 ms tolerance, title, artist, genre, or
  multiple ISRCs). A title/artist conflict or ambiguous identifier linkage
  keeps all candidate-derived fields ``None``.
* ``recordingKey`` is a confirmed normalized ISRC only. Confirmation uses
  ``recording_identity.Resolver`` with metadata taken from an independent
  corroborating source (not the ISRC-bearing candidate itself), exact
  normalized artist/title/release, and compatible duration. A single
  ISRC-bearing candidate never self-corroborates. ``isrc`` may still carry an
  unambiguous, ID-linked source ISRC when the recording key is not confirmed.
* ``identityStatus`` is one of ``confirmed``, ``probable``, ``ambiguous``, or
  ``unresolved`` (the Resolver vocabulary). ``metadataSource`` is the
  ``+``-joined, deterministic list of candidate sources examined for an
  ID-linked row, or ``None`` when no trustworthy ID linkage exists.

Export limitations
------------------

* Only the files read by ``recording_sources.load_candidates`` are used
  (Library Tracks archive, Import Tracks archive, Play Activity CSV, and the
  history CSV variants). Optional supplemental Music-library snapshots and
  iTunes Lookup caches are not auto-discovered.
* The Daily Tracks ``Track Identifier`` is unlabeled in the export; its
  namespace is inferred from exact matches in the raw Library Tracks archive.
  An ID absent from the archive or mapped to conflicting library rows is
  never guessed. Purchased identifiers are used for alias linkage only.
* Import Tracks ISRCs are available only for rows that
  ``recording_sources`` accepts (``MATCHED_BY_SERVICE`` + ``ADDED`` with a
  single Matched ID). Other import rows do not link.
* Play Activity and history rows carry no catalog identifier (and Play
  Activity rows carry no artist), so they are not used to link songs or fill
  fields.
* Catalog identifiers can repeat across library rows. Conflicting rows for one
  identifier make that linkage ambiguous rather than selecting a row.
"""

from __future__ import annotations

from collections import Counter, defaultdict
from pathlib import Path
import re
from typing import Any, Iterable

from amstats.identity import recording_identity
from amstats.identity.recording_identity import (
    DURATION_TOLERANCE_MS,
    Resolver,
    normalize_album,
    normalize_isrc,
    normalize_text,
)
from amstats.ingestion import recording_sources

OPTIONAL_KEYS = (
    "recordingKey",
    "isrc",
    "albumTitle",
    "genre",
    "durationMS",
    "catalogID",
    "identityStatus",
    "metadataSource",
)

_SOURCE_PRIORITY = {
    recording_sources.SOURCE_LIBRARY_TRACKS: 0,
    recording_sources.SOURCE_IMPORT_TRACKS: 1,
    recording_sources.SOURCE_PLAY_ACTIVITY: 2,
    recording_sources.SOURCE_MUSIC_LIBRARY: 3,
    recording_sources.SOURCE_ITUNES_LOOKUP_US: 4,
}

_FEATURE_QUALIFIER_RE = re.compile(
    r"\s*[\(\[]\s*(?:feat\.?|ft\.?|featuring|with)\b[^\)\]]*[\)\]]",
    re.IGNORECASE,
)
_SINGLE_EP_SUFFIX_RE = re.compile(r"\s*-\s*(?:single|ep)\s*$", re.IGNORECASE)
_ARTIST_SPLIT_RE = re.compile(
    r"\s*(?:,|&|\band\b|\bx\b|\bfeat\.?\b|\bft\.?\b|\bwith\b)\s*",
    re.IGNORECASE,
)


def _strip_feature_qualifiers(value: str) -> str:
    return normalize_text(_FEATURE_QUALIFIER_RE.sub("", value or ""))


def _artist_credit_tokens(value: str) -> tuple[str, ...]:
    return tuple(
        token
        for part in _ARTIST_SPLIT_RE.split(value or "")
        if (token := normalize_text(part))
    )


def _titles_formatting_equivalent(
    left: _CandidateView, right: _CandidateView
) -> bool:
    if not left.n_title or not right.n_title:
        return True
    if left.n_title == right.n_title:
        return True
    base_left = _strip_feature_qualifiers(left.title)
    base_right = _strip_feature_qualifiers(right.title)
    return bool(base_left) and base_left == base_right


def _artists_formatting_equivalent(
    left: _CandidateView, right: _CandidateView
) -> bool:
    if not left.n_artist or not right.n_artist:
        return True
    if left.n_artist == right.n_artist:
        return True
    left_tokens = _artist_credit_tokens(left.artist)
    right_tokens = _artist_credit_tokens(right.artist)
    if not left_tokens or not right_tokens:
        return False
    if left_tokens[0] != right_tokens[0]:
        return False
    left_set = set(left_tokens)
    right_set = set(right_tokens)
    return left_set <= right_set or right_set <= left_set


def _albums_formatting_equivalent(
    left: _CandidateView, right: _CandidateView
) -> bool:
    if not left.n_album or not right.n_album:
        return True
    if left.n_album == right.n_album:
        return True
    clean_left = normalize_album(
        _FEATURE_QUALIFIER_RE.sub("", _SINGLE_EP_SUFFIX_RE.sub("", left.album))
    )
    clean_right = normalize_album(
        _FEATURE_QUALIFIER_RE.sub("", _SINGLE_EP_SUFFIX_RE.sub("", right.album))
    )
    if clean_left and clean_left == clean_right:
        return True
    base_left = recording_identity._album_base(left.album)
    base_right = recording_identity._album_base(right.album)
    return bool(base_left) and base_left == base_right


def _import_view_formatting_compatible(
    import_view: _CandidateView,
    library_views: list[_CandidateView],
) -> bool:
    if not library_views:
        return False
    for lib_view in library_views:
        if (
            import_view.duration_ms
            and lib_view.duration_ms
            and abs(import_view.duration_ms - lib_view.duration_ms)
            > DURATION_TOLERANCE_MS
        ):
            return False
        if not _titles_formatting_equivalent(lib_view, import_view):
            return False
        if not _artists_formatting_equivalent(lib_view, import_view):
            return False
        if not _albums_formatting_equivalent(lib_view, import_view):
            return False
    return True


def _library_views_clean(
    library_views: list[_CandidateView],
    *,
    n_song_title: str,
    n_song_artist: str,
) -> bool:
    if not library_views or not n_song_title:
        return False
    if any(view.n_title and view.n_title != n_song_title for view in library_views):
        return False
    if n_song_artist:
        if any(
            view.n_artist and view.n_artist != n_song_artist
            for view in library_views
        ):
            return False
    else:
        if len({view.n_artist for view in library_views if view.n_artist}) > 1:
            return False
    if len({view.n_album for view in library_views if view.n_album}) > 1:
        return False
    durations = [
        view.duration_ms
        for view in library_views
        if view.duration_ms and view.duration_ms > 0
    ]
    if durations and (max(durations) - min(durations)) > DURATION_TOLERANCE_MS:
        return False
    return True


def _source_priority(source: str | None) -> int:
    if not isinstance(source, str):
        return 9
    return _SOURCE_PRIORITY.get(source, 9)


def _clean_text(value: Any) -> str:
    if not isinstance(value, str):
        return ""
    return value.strip()


def _positive_int(value: Any) -> int | None:
    if isinstance(value, bool) or not isinstance(value, int):
        return None
    return value if value > 0 else None


class _CandidateView:
    __slots__ = (
        "title",
        "artist",
        "album",
        "genre",
        "duration_ms",
        "isrc",
        "catalog_id",
        "source",
        "n_title",
        "n_artist",
        "n_album",
        "n_genre",
    )

    def __init__(self, raw: dict[str, Any]) -> None:
        self.title = _clean_text(raw.get("title"))
        self.artist = _clean_text(raw.get("artist"))
        self.album = _clean_text(raw.get("album"))
        self.genre = recording_sources._trusted_genre(raw.get("genre")) or ""
        self.duration_ms = _positive_int(raw.get("duration_ms"))
        self.isrc = normalize_isrc(raw.get("isrc"))
        catalog_raw = raw.get("catalog_id")
        self.catalog_id = (
            catalog_raw.strip()
            if isinstance(catalog_raw, str) and catalog_raw.strip()
            else None
        )
        source_raw = raw.get("source")
        self.source = (
            source_raw.strip()
            if isinstance(source_raw, str) and source_raw.strip()
            else ""
        )
        self.n_title = normalize_text(self.title)
        self.n_artist = normalize_text(self.artist)
        self.n_album = normalize_album(self.album)
        self.n_genre = normalize_text(self.genre)


class _NamespaceComponent:
    __slots__ = ("ids", "apple_ids", "purchased_ids", "conflicted")

    def __init__(
        self,
        ids: set[str],
        apple_ids: set[str],
        purchased_ids: set[str],
        conflicted: bool,
    ) -> None:
        self.ids = ids
        self.apple_ids = apple_ids
        self.purchased_ids = purchased_ids
        self.conflicted = conflicted


class _LibraryNamespaceIndex:
    """Index raw Library Tracks rows by identifier namespace and alias group."""

    def __init__(self, rows: list[dict[str, Any]]) -> None:
        self._rows = rows
        self._parent = list(range(len(rows)))
        self._rows_by_id: dict[str, list[int]] = defaultdict(list)
        for index, row in enumerate(rows):
            apple = row["apple"]
            purchased = row["purchased"]
            if apple:
                self._rows_by_id[apple].append(index)
            if purchased and purchased != apple:
                self._rows_by_id[purchased].append(index)
        self._conflicted_ids: set[str] = set()
        self._components: dict[int, _NamespaceComponent] = {}
        self._build_components()

    def _find(self, index: int) -> int:
        parent = self._parent
        while parent[index] != index:
            parent[index] = parent[parent[index]]
            index = parent[index]
        return index

    def _union(self, left: int, right: int) -> None:
        root_left = self._find(left)
        root_right = self._find(right)
        if root_left == root_right:
            return
        if root_left < root_right:
            self._parent[root_right] = root_left
        else:
            self._parent[root_left] = root_right

    @staticmethod
    def _bucket_conflicts(rows: list[dict[str, Any]], indices: list[int]) -> bool:
        titles: set[str] = set()
        artists: set[str] = set()
        albums: set[str] = set()
        durations: list[int] = []
        for index in indices:
            row = rows[index]
            if row["n_title"]:
                titles.add(row["n_title"])
            if row["n_artist"]:
                artists.add(row["n_artist"])
            if row["n_album"]:
                albums.add(row["n_album"])
            if row["duration"]:
                durations.append(row["duration"])
        if len(titles) > 1 or len(artists) > 1 or len(albums) > 1:
            return True
        if durations and (max(durations) - min(durations)) > DURATION_TOLERANCE_MS:
            return True
        return False

    def _build_components(self) -> None:
        for identifier, indices in self._rows_by_id.items():
            if self._bucket_conflicts(self._rows, indices):
                self._conflicted_ids.add(identifier)
                continue
            first = indices[0]
            for other in indices[1:]:
                self._union(first, other)
        grouped: dict[int, list[int]] = defaultdict(list)
        for index in range(len(self._rows)):
            grouped[self._find(index)].append(index)
        for root, indices in grouped.items():
            ids: set[str] = set()
            apple_ids: set[str] = set()
            purchased_ids: set[str] = set()
            for index in indices:
                row = self._rows[index]
                if row["apple"]:
                    ids.add(row["apple"])
                    apple_ids.add(row["apple"])
                if row["purchased"]:
                    ids.add(row["purchased"])
                    purchased_ids.add(row["purchased"])
            conflicted = bool(ids & self._conflicted_ids)
            self._components[root] = _NamespaceComponent(
                ids, apple_ids, purchased_ids, conflicted
            )

    def has_rows(self) -> bool:
        return bool(self._rows)

    def resolve(
        self, identifier: str
    ) -> tuple[set[str], set[str], set[str], bool, bool]:
        """Return (linked ids, apple ids, purchased ids, ambiguous, has_raw)."""
        indices = self._rows_by_id.get(identifier)
        if not indices:
            return set(), set(), set(), False, False
        if identifier in self._conflicted_ids:
            return set(), set(), set(), True, True
        component = self._components.get(self._find(indices[0]))
        if component is None:
            return set(), set(), set(), True, True
        if component.conflicted:
            return set(), set(), set(), True, True
        return (
            set(component.ids),
            set(component.apple_ids),
            set(component.purchased_ids),
            False,
            True,
        )


def _load_raw_library_rows(root: Path) -> list[dict[str, Any]]:
    try:
        path = recording_sources._find_single(root, recording_sources.TRACKS_ZIP)
    except recording_sources.RecordingSourcesError:
        raise
    if path is None:
        return []
    payload = recording_sources._load_json_zip(path)
    rows: list[dict[str, Any]] = []
    for raw in payload:
        if not isinstance(raw, dict):
            continue
        title = recording_sources._clean_text(raw.get("Title"))
        if title is None:
            continue
        apple = recording_sources._catalog_id(
            raw.get("Apple Music Track Identifier")
        )
        purchased = recording_sources._catalog_id(
            raw.get("Purchased Track Identifier")
        )
        if not apple and not purchased:
            continue
        artist = recording_sources._clean_text(raw.get("Artist"))
        album = recording_sources._clean_text(raw.get("Album"))
        genre = recording_sources._trusted_genre(raw.get("Genre"))
        duration = recording_sources._nonnegative_int(raw.get("Track Duration"))
        rows.append(
            {
                "title": title,
                "artist": artist,
                "album": album,
                "genre": genre,
                "duration": duration if duration and duration > 0 else None,
                "apple": apple,
                "purchased": purchased,
                "n_title": normalize_text(title),
                "n_artist": normalize_text(artist),
                "n_album": normalize_album(album),
            }
        )
    return rows


def _choose_display(values: Iterable[str]) -> str | None:
    counter = Counter(value for value in values if value)
    if not counter:
        return None
    return sorted(counter.items(), key=lambda item: (-item[1], item[0]))[0][0]


def _join_sources(views: Iterable[_CandidateView]) -> str | None:
    sources = {view.source for view in views if view.source}
    if not sources:
        return None
    ordered = sorted(sources, key=lambda source: (_source_priority(source), source))
    return "+".join(ordered)


def _choose_duration(views: Iterable[_CandidateView]) -> int | None:
    candidates = [
        view for view in views if view.duration_ms and view.duration_ms > 0
    ]
    if not candidates:
        return None
    ordered = sorted(
        candidates,
        key=lambda view: (
            _source_priority(view.source),
            view.duration_ms,
            view.source,
        ),
    )
    return ordered[0].duration_ms


def _assign(song: dict[str, Any], **values: Any) -> None:
    for key in OPTIONAL_KEYS:
        song[key] = values.get(key)


def _enrich_one(
    song: dict[str, Any],
    *,
    resolver: Resolver,
    views_by_id: dict[str, list[_CandidateView]],
    namespace_index: _LibraryNamespaceIndex,
) -> None:
    if not isinstance(song, dict):
        return
    raw_id = song.get("id")
    song_id = (
        raw_id.strip()
        if isinstance(raw_id, str)
        else (str(raw_id).strip() if isinstance(raw_id, int) else "")
    )
    song_title_raw = _clean_text(song.get("title"))
    song_artist_raw = _clean_text(song.get("artist"))
    n_song_title = normalize_text(song_title_raw)
    n_song_artist = normalize_text(song_artist_raw)

    if not song_id:
        _assign(song, identityStatus="unresolved")
        return

    (
        linked_ids,
        apple_ids,
        purchased_ids,
        raw_ambiguous,
        has_raw,
    ) = namespace_index.resolve(song_id)
    if raw_ambiguous:
        _assign(song, identityStatus="ambiguous")
        return
    if not linked_ids:
        linked_ids = {song_id}

    linked_views: list[_CandidateView] = []
    for identifier in linked_ids:
        for view in views_by_id.get(identifier, ()):
            if view.source == recording_sources.SOURCE_IMPORT_TRACKS:
                # Import Matched IDs are Apple Music catalog IDs. When raw
                # library rows define the namespace, only accept them as an
                # Apple Music identifier in the same alias component.
                if has_raw and identifier not in apple_ids:
                    continue
            if view.source == recording_sources.SOURCE_ITUNES_LOOKUP_US and has_raw:
                # Raw Library Tracks already owns this identifier; skip
                # redundant iTunes Lookup rows so minor store/library wording
                # differences never degrade a clean library match.
                continue
            linked_views.append(view)

    if not linked_views:
        catalog_id = None
        if has_raw and len(apple_ids) == 1:
            catalog_id = next(iter(apple_ids))
        elif not has_raw and not raw_ambiguous:
            # With no raw library row the only verified Apple namespace is an
            # Import Matched ID or US iTunes Lookup ID matching the song ID.
            if any(
                view.source
                in (
                    recording_sources.SOURCE_IMPORT_TRACKS,
                    recording_sources.SOURCE_ITUNES_LOOKUP_US,
                )
                and view.catalog_id == song_id
                for view in views_by_id.get(song_id, ())
            ):
                catalog_id = song_id
        _assign(
            song,
            catalogID=catalog_id,
            identityStatus="unresolved",
            metadataSource=(
                recording_sources.SOURCE_LIBRARY_TRACKS if catalog_id else None
            ),
        )
        return

    metadata_source = _join_sources(linked_views)

    # When raw library rows cleanly match the song, keep formatting-only
    # Spotify import differences (e.g. "- Single" suffixes, "(feat. ...)" title
    # credits, or primary-only artist credits with matching duration) from
    # blanking library metadata while still preserving their ISRC and strict
    # confirmation rules.
    library_views = [
        view
        for view in linked_views
        if view.source == recording_sources.SOURCE_LIBRARY_TRACKS
    ]
    formatting_import_views: list[_CandidateView] = []
    active_views: list[_CandidateView] = []
    if _library_views_clean(
        library_views,
        n_song_title=n_song_title,
        n_song_artist=n_song_artist,
    ):
        lib_albums = {view.n_album for view in library_views if view.n_album}
        lib_artists = {view.n_artist for view in library_views if view.n_artist}
        for view in linked_views:
            if view.source == recording_sources.SOURCE_IMPORT_TRACKS:
                differs_metadata = (
                    (bool(view.n_title) and view.n_title != n_song_title)
                    or (
                        bool(view.n_artist)
                        and bool(lib_artists)
                        and view.n_artist not in lib_artists
                    )
                    or (
                        bool(view.n_album)
                        and bool(lib_albums)
                        and view.n_album not in lib_albums
                    )
                )
                if differs_metadata and _import_view_formatting_compatible(
                    view, library_views
                ):
                    formatting_import_views.append(view)
                    continue
            active_views.append(view)
    else:
        active_views = list(linked_views)

    # Title/artist consistency against the observed Daily Tracks description
    # and across every active ID-linked candidate.
    title_conflict = not n_song_title
    if not title_conflict:
        for view in active_views:
            if view.n_title and view.n_title != n_song_title:
                title_conflict = True
                break
    artist_conflict = False
    effective_artist_norm = n_song_artist
    effective_artist_display = song_artist_raw or None
    if n_song_artist:
        for view in active_views:
            if view.n_artist and view.n_artist != n_song_artist:
                artist_conflict = True
                break
    else:
        artist_norms = {view.n_artist for view in active_views if view.n_artist}
        if len(artist_norms) > 1:
            artist_conflict = True
        elif len(artist_norms) == 1:
            effective_artist_norm = next(iter(artist_norms))
            effective_artist_display = _choose_display(
                view.artist
                for view in active_views
                if view.n_artist == effective_artist_norm
            )

    if title_conflict or artist_conflict:
        _assign(
            song,
            identityStatus="ambiguous",
            metadataSource=metadata_source,
        )
        return

    album_norms = {view.n_album for view in active_views if view.n_album}
    album_conflict = len(album_norms) > 1
    album_display = None
    if len(album_norms) == 1:
        only_album = next(iter(album_norms))
        album_display = _choose_display(
            view.album for view in active_views if view.n_album == only_album
        )

    genre_norms = {view.n_genre for view in active_views if view.n_genre}
    genre_conflict = len(genre_norms) > 1
    genre_display = None
    if len(genre_norms) == 1:
        only_genre = next(iter(genre_norms))
        genre_display = _choose_display(
            view.genre for view in active_views if view.n_genre == only_genre
        )

    durations = [
        view.duration_ms
        for view in active_views
        if view.duration_ms and view.duration_ms > 0
    ]
    duration_conflict = bool(durations) and (
        max(durations) - min(durations)
    ) > DURATION_TOLERANCE_MS
    duration_display = None if duration_conflict else _choose_duration(active_views)

    isrc_values = {view.isrc for view in linked_views if view.isrc}
    isrc_conflict = len(isrc_values) > 1
    unique_isrc = next(iter(isrc_values)) if len(isrc_values) == 1 else None

    catalog_id = None
    if has_raw:
        if len(apple_ids) == 1:
            catalog_id = next(iter(apple_ids))
    elif not raw_ambiguous:
        if any(
            view.source
            in (
                recording_sources.SOURCE_IMPORT_TRACKS,
                recording_sources.SOURCE_ITUNES_LOOKUP_US,
            )
            and view.catalog_id == song_id
            for view in active_views
        ):
            catalog_id = song_id

    # Resolve a confirmed recording key only when an independent source
    # corroborates the release/title/artist and the ISRC candidate itself
    # agrees. Without a corroborating source the ISRC is never self-confirmed.
    recording_key = None
    identity_status = "probable"
    resolver_result: dict[str, Any] | None = None
    can_try_key = (
        unique_isrc is not None
        and not isrc_conflict
        and not album_conflict
        and not duration_conflict
    )
    if can_try_key:
        assert unique_isrc is not None
        exact_isrc_views = [
            view for view in active_views if view.isrc == unique_isrc
        ]
        if exact_isrc_views:
            isrc_sources = {view.source for view in exact_isrc_views}
            consensus_album = next(iter(album_norms)) if len(album_norms) == 1 else ""
            corroborators = [
                view
                for view in active_views
                if view.source not in isrc_sources
                and view.n_title == n_song_title
                and effective_artist_norm
                and view.n_artist == effective_artist_norm
                and view.n_album
                and view.n_album == consensus_album
            ]
            if corroborators and album_display:
                corroborator_duration = _choose_duration(corroborators)
                query = {
                    "title": song_title_raw,
                    "artist": effective_artist_display,
                    "album": album_display,
                    "genre": None,
                    "duration_ms": corroborator_duration,
                    "isrc": unique_isrc,
                    "catalog_id": catalog_id,
                    "source": None,
                    "item_type": "track",
                }
                resolver_result = resolver.resolve(query)
                if (
                    resolver_result.get("status") == "confirmed"
                    and normalize_isrc(resolver_result.get("recording_key"))
                    == unique_isrc
                ):
                    recording_key = unique_isrc
            else:
                # Still consult the resolver for global ISRC collision detection,
                # but omit release metadata so a lone ISRC source cannot confirm.
                query = {
                    "title": song_title_raw,
                    "artist": effective_artist_display,
                    "album": None,
                    "genre": None,
                    "duration_ms": None,
                    "isrc": unique_isrc,
                    "catalog_id": catalog_id,
                    "source": None,
                    "item_type": "track",
                }
                resolver_result = resolver.resolve(query)
        else:
            # ISRC came from a formatting-equivalent import view: never confirm
            # recordingKey, but still run global ISRC collision detection using
            # the import view's own title/artist.
            isrc_view = next(
                view
                for view in formatting_import_views
                if view.isrc == unique_isrc
            )
            query = {
                "title": isrc_view.title or song_title_raw,
                "artist": isrc_view.artist or effective_artist_display,
                "album": None,
                "genre": None,
                "duration_ms": None,
                "isrc": unique_isrc,
                "catalog_id": catalog_id,
                "source": None,
                "item_type": "track",
            }
            resolver_result = resolver.resolve(query)

    if recording_key is not None:
        identity_status = "confirmed"
    elif resolver_result is not None and resolver_result.get("status") in (
        "ambiguous",
        "unresolved",
    ):
        identity_status = str(resolver_result["status"])
    elif isrc_conflict or album_conflict or duration_conflict:
        identity_status = "ambiguous"

    _assign(
        song,
        recordingKey=recording_key,
        isrc=unique_isrc if not isrc_conflict else None,
        albumTitle=album_display if not album_conflict else None,
        genre=genre_display if not genre_conflict else None,
        durationMS=duration_display if not duration_conflict else None,
        catalogID=catalog_id,
        identityStatus=identity_status,
        metadataSource=metadata_source,
    )


def enrich_songs(
    input_root: Path,
    songs: list[dict],
    *,
    candidates: list[dict[str, Any]] | None = None,
) -> None:
    root = Path(input_root)
    raw_candidates = (
        candidates
        if candidates is not None
        else recording_sources.load_candidates(root)
    )
    raw_library_rows = _load_raw_library_rows(root)
    namespace_index = _LibraryNamespaceIndex(raw_library_rows)
    filtered_candidates = [
        candidate for candidate in raw_candidates if isinstance(candidate, dict)
    ]
    views_by_id: dict[str, list[_CandidateView]] = defaultdict(list)
    for candidate in filtered_candidates:
        view = _CandidateView(candidate)
        if view.catalog_id:
            views_by_id[view.catalog_id].append(view)
    resolver = Resolver(filtered_candidates)
    for song in songs:
        _enrich_one(
            song,
            resolver=resolver,
            views_by_id=views_by_id,
            namespace_index=namespace_index,
        )


__all__ = ["OPTIONAL_KEYS", "enrich_songs"]
