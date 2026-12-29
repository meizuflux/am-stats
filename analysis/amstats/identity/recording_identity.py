#!/usr/bin/env python3
"""Conservative, offline recording identity and metadata resolution.

``Resolver`` consumes catalog-like candidate dicts (for example from
``recording_sources.load_candidates(root)``) and resolves one query dict.
Everything is plain Python stdlib data with no network or cache access.

Design rules:

* A merge always requires exact normalized artist and title. Title alone is
  never enough.
* Title qualifiers (live, clean, explicit, remix, edit, acoustic, ...) are
  preserved; they are never stripped or normalized away.
* Album comparison is edition aware. An exact release match can confirm an
  identity; alternate releases/editions are only ever ``probable``.
* Media duration, when present on both sides, must agree within 1000 ms.
* Explicit conflicts (artist, title, duration, ISRC, album) never merge.
* ``confirmed`` requires a valid ISRC corroborated by exact metadata and an
  exact release match. The recording key is the normalized ISRC. Every other
  status returns ``recording_key: None``.
* Known query artist/genre fields are preserved, never overwritten by catalog
  values. Absent catalog matches are unresolved ``noncatalog`` and never imply
  dislike or abandonment.
* Lookups use hash indexes over normalized ISRC and (artist, title).
"""

from __future__ import annotations

import re
import unicodedata
from collections import Counter
from functools import lru_cache
from typing import Any, Iterable

# ISRC: 2-letter country, 3 alphanumeric registrant, 2-digit year, 5 digits.
# Canonical form has no separators; hyphens/spaces are accepted on input.
ISRC_RE = re.compile(r"^[A-Z]{2}[A-Z0-9]{3}\d{7}$")
_ISRC_SEPARATORS_RE = re.compile(r"[\s\-]+")

DURATION_TOLERANCE_MS = 1000

# Album edition/finish markers. These stay distinct from a plain release.
_EDITION_WORDS = (
    "deluxe",
    "remaster",
    "remastered",
    "expanded",
    "anniversary",
    "special",
    "bonus",
    "edition",
    "version",
    "explicit",
    "clean",
    "live",
    "acoustic",
    "instrumental",
    "mono",
    "stereo",
    "collector",
    "limited",
    "reissue",
    "complete",
    "box",
    "original",
    "directors",
    "director's",
    "cut",
    "video",
)
_EDITION_RE = re.compile(
    r"\b(?:" + "|".join(_EDITION_WORDS) + r")\b",
    re.IGNORECASE,
)
_TRAILING_COLON_EDITION_RE = re.compile(
    r"\s*:\s*(?:director'?s\s+cut|deluxe(?:\s+edition)?|expanded(?:\s+edition)?|video\s+album|original)\s*$",
    re.IGNORECASE,
)
_BRACKET_RE = re.compile(r"\s*[\(\[\{]\s*([^)\]\}]*)\s*[\)\]\}]\s*")

_NONCATALOG_TYPES = {
    "noncatalog",
    "non_catalog",
    "non-catalog",
    "noncatalogue",
    "non-catalogue",
    "aggregate_non_catalog_play_time",
    "stream",
    "timed_metadata_ping",
    "unknown_non_catalog",
}

# Title+artist-only history rows never enter the strict catalog indexes; they
# are used only by the conservative missing-artist inference tier.
_HISTORY_ONLY_SOURCES = frozenset(
    {
        "daily_tracks_history",
        "track_play_history",
        "recently_played_tracks",
        "favorites_history",
    }
)
_UNTRUSTED_ALBUM_ARTISTS = frozenset(
    {
        "various artists",
        "various",
        "unknown",
        "unknown artist",
        "unknown artist(s)",
        "n/a",
        "va",
    }
)
_ALBUM_METADATA_SOURCE = "container_details_album"
_ALBUM_CONSENSUS_MIN_TRACKS = 2
_HISTORY_MIN_SOURCES = 2
_UNTRUSTED_GENRES = frozenset(
    {
        "local files",
        "local file",
        "unknown",
        "unknown genre",
        "n/a",
    }
)
# Conservative spelling/parent-label equivalents used only for missing-genre
# inference; known query genres are never rewritten.
_GENRE_ALIASES = {
    "hip-hop": ("hip-hop/rap", "Hip-Hop/Rap"),
    "hip hop": ("hip-hop/rap", "Hip-Hop/Rap"),
    "hip hop/rap": ("hip-hop/rap", "Hip-Hop/Rap"),
    "hip-hop/rap": ("hip-hop/rap", "Hip-Hop/Rap"),
    "rap": ("hip-hop/rap", "Hip-Hop/Rap"),
}


@lru_cache(maxsize=4096)
def _canonical_genre_pair(value: str) -> tuple[str, str]:
    n = normalize_text(value)
    if n in _GENRE_ALIASES:
        return _GENRE_ALIASES[n]
    return n, value


@lru_cache(maxsize=16384)
def _normalize_isrc_text(value: str) -> str | None:
    collapsed = _ISRC_SEPARATORS_RE.sub("", value.strip()).upper()
    if not collapsed or not ISRC_RE.fullmatch(collapsed):
        return None
    return collapsed


def normalize_isrc(value: Any) -> str | None:
    """Return a canonical uppercase ISRC, or None when missing/invalid."""
    if not isinstance(value, str):
        return None
    return _normalize_isrc_text(value)


@lru_cache(maxsize=65536)
def _normalize_text_cached(value: str) -> str:
    if not value:
        return ""
    if value.isascii():
        text = value.lower()
    else:
        text = unicodedata.normalize("NFKC", value).casefold()
    return " ".join(text.split())


def normalize_text(value: Any) -> str:
    """Exact-safe text normalization: width/case/whitespace only.

    Parenthetical and bracket qualifiers are deliberately preserved so live,
    clean, explicit, remix and edit versions never collapse together.
    """
    if not isinstance(value, str):
        return ""
    return _normalize_text_cached(value)


def normalize_album(value: Any) -> str:
    return normalize_text(value)


@lru_cache(maxsize=65536)
def _album_base_normalized(raw: str) -> str:
    if not raw:
        return ""

    def _drop_edition(match: re.Match[str]) -> str:
        inner = match.group(1)
        if _EDITION_RE.search(inner):
            return " "
        return match.group(0)

    without_brackets = _BRACKET_RE.sub(_drop_edition, raw)
    without_brackets = _TRAILING_COLON_EDITION_RE.sub("", without_brackets)
    # Also drop trailing bare edition phrases like "album deluxe edition".
    words = without_brackets.split()
    while words and _EDITION_RE.search(words[-1]):
        words.pop()
    base = " ".join(words).strip(" -:")
    # Collapse punctuation-free comparison without dropping title words.
    base = re.sub(r"[\s\-:]+", " ", base).strip()
    return base or raw


def _album_base(value: Any) -> str:
    """Base album name with edition qualifiers removed for comparison only."""
    raw = normalize_album(value)
    if not raw:
        return ""
    return _album_base_normalized(raw)


_TITLE_REMASTER_RE = re.compile(
    r"\b(?:remaster(?:ed)?|reissue|mono|stereo)\b",
    re.IGNORECASE,
)


@lru_cache(maxsize=65536)
def _title_remaster_base_normalized(raw: str) -> str:
    if not raw:
        return ""

    def _drop_remaster(match: re.Match[str]) -> str:
        return " " if _TITLE_REMASTER_RE.search(match.group(1)) else match.group(0)

    without = _BRACKET_RE.sub(_drop_remaster, raw)
    base = re.sub(r"[\s\-:]+", " ", without).strip()
    return base or raw


def _title_remaster_base(value: Any) -> str:
    """Strip only mastering/reissue qualifiers (never Live/Remix/Clean/Acoustic)."""
    raw = normalize_text(value)
    if not raw:
        return ""
    return _title_remaster_base_normalized(raw)


_SINGLE_TRAILING_QUALIFIER_RE = re.compile(r"\s*[\(\[][^\)\]]*[\)\]]\s*$")


@lru_cache(maxsize=65536)
def _title_stripped_prefixes(raw: str) -> tuple[str, ...]:
    """Return progressive titles after peeling trailing (...)/[...] qualifiers."""
    if not raw:
        return ()
    results: list[str] = []
    current = raw
    while True:
        stripped = _SINGLE_TRAILING_QUALIFIER_RE.sub("", current).strip()
        if not stripped or stripped == current:
            break
        results.append(stripped)
        current = stripped
    return tuple(results)


def _norm_duration(value: Any) -> int | None:
    if isinstance(value, bool) or not isinstance(value, int):
        return None
    if value <= 0:
        return None
    return value


def _clean_str(value: Any) -> str:
    if not isinstance(value, str):
        return ""
    return value.strip()


class _Candidate:
    __slots__ = (
        "artist",
        "title",
        "album",
        "genre",
        "duration_ms",
        "isrc",
        "catalog_id",
        "source",
        "n_artist",
        "n_title",
        "n_album",
        "album_base",
    )

    def __init__(self, raw: dict[str, Any]) -> None:
        self.artist = _clean_str(raw.get("artist"))
        self.title = _clean_str(raw.get("title"))
        self.album = _clean_str(raw.get("album"))
        self.genre = _clean_str(raw.get("genre"))
        self.duration_ms = _norm_duration(raw.get("duration_ms"))
        self.isrc = normalize_isrc(raw.get("isrc"))
        raw_catalog = raw.get("catalog_id")
        self.catalog_id = (
            raw_catalog.strip()
            if isinstance(raw_catalog, str) and raw_catalog.strip()
            else None
        )
        raw_source = raw.get("source")
        self.source = (
            raw_source.strip()
            if isinstance(raw_source, str) and raw_source.strip()
            else None
        )
        self.n_artist = normalize_text(self.artist)
        self.n_title = normalize_text(self.title)
        self.n_album = normalize_album(self.album)
        self.album_base = (
            _album_base_normalized(self.n_album) if self.n_album else ""
        )


def _album_relation(
    query_album: str, candidate_album: str
) -> str:
    """Classify album agreement as exact, edition_diff, conflict or missing."""
    if not query_album or not candidate_album:
        return "missing"
    if query_album == candidate_album:
        return "exact"
    if _album_base(query_album) == _album_base(candidate_album):
        return "edition_diff"
    return "conflict"


def _duration_compatible(
    query_duration: int | None, candidate_duration: int | None
) -> str:
    if query_duration is None or candidate_duration is None:
        return "unknown"
    if abs(query_duration - candidate_duration) <= DURATION_TOLERANCE_MS:
        return "match"
    return "conflict"


class Resolver:

    def __init__(
        self,
        candidates: Iterable[dict[str, Any]] | None = None,
        *,
        infer_missing_artist: bool = False,
        infer_missing_genre: bool = False,
        album_metadata: Iterable[dict[str, Any]] | None = None,
    ) -> None:
        self.infer_missing_artist = bool(infer_missing_artist)
        self.infer_missing_genre = bool(infer_missing_genre)
        self._candidates: list[_Candidate] = []
        self._by_isrc: dict[str, list[_Candidate]] = {}
        self._by_artist_title: dict[tuple[str, str], list[_Candidate]] = {}
        self._by_title: dict[str, list[_Candidate]] = {}
        self._by_title_base: dict[str, list[_Candidate]] = {}
        self._by_album_stripped_title: dict[tuple[str, str], list[_Candidate]] = {}
        self._history_by_title: dict[str, dict[str, dict[str, Any]]] = {}
        self._known_album_artists: dict[str, dict[str, Counter[str]]] = {}
        self._known_album_titles: dict[str, dict[str, set[str]]] = {}
        self._genres_by_artist_title: dict[tuple[str, str], dict[str, list[str]]] = {}
        self._genres_by_artist_album: dict[tuple[str, str], dict[str, list[str]]] = {}
        self._genres_by_album: dict[str, dict[str, list[str]]] = {}
        self._genres_by_artist: dict[str, dict[str, list[str]]] = {}
        for raw in candidates or ():
            if not isinstance(raw, dict):
                continue
            candidate = _Candidate(raw)
            source_raw = raw.get("source")
            if (
                isinstance(source_raw, str)
                and source_raw.strip() in _HISTORY_ONLY_SOURCES
            ):
                if candidate.n_title and candidate.n_artist:
                    bucket = self._history_by_title.setdefault(
                        candidate.n_title, {}
                    )
                    info = bucket.setdefault(
                        candidate.n_artist, {"displays": Counter(), "sources": set()}
                    )
                    if candidate.artist:
                        info["displays"][candidate.artist] += 1
                    if candidate.source:
                        info["sources"].add(candidate.source)
                continue
            self._candidates.append(candidate)
            if candidate.isrc:
                self._by_isrc.setdefault(candidate.isrc, []).append(candidate)
            if candidate.n_artist and candidate.n_title:
                key = (candidate.n_artist, candidate.n_title)
                self._by_artist_title.setdefault(key, []).append(candidate)
            if candidate.n_title:
                self._by_title.setdefault(candidate.n_title, []).append(candidate)
                title_base = _title_remaster_base(candidate.n_title)
                if title_base:
                    self._by_title_base.setdefault(title_base, []).append(candidate)
            if candidate.n_album:
                if candidate.n_artist:
                    self._known_album_artists.setdefault(
                        candidate.n_album, {}
                    ).setdefault(candidate.n_artist, Counter())[
                        candidate.artist
                    ] += 1
                    if candidate.n_title:
                        self._known_album_titles.setdefault(
                            candidate.n_album, {}
                        ).setdefault(candidate.n_artist, set()).add(
                            candidate.n_title
                        )
                        for stripped_title in _title_stripped_prefixes(
                            candidate.n_title
                        ):
                            self._by_album_stripped_title.setdefault(
                                (candidate.n_album, stripped_title), []
                            ).append(candidate)
            n_genre = normalize_text(candidate.genre)
            if candidate.genre and n_genre and n_genre not in _UNTRUSTED_GENRES:
                if n_genre in _GENRE_ALIASES:
                    c_genre_key, c_genre_display = _GENRE_ALIASES[n_genre]
                else:
                    c_genre_key, c_genre_display = n_genre, candidate.genre
                if candidate.n_artist and candidate.n_title:
                    self._genres_by_artist_title.setdefault(
                        (candidate.n_artist, candidate.n_title), {}
                    ).setdefault(c_genre_key, []).append(c_genre_display)
                if candidate.n_artist and candidate.n_album:
                    self._genres_by_artist_album.setdefault(
                        (candidate.n_artist, candidate.n_album), {}
                    ).setdefault(c_genre_key, []).append(c_genre_display)
                if candidate.n_album:
                    self._genres_by_album.setdefault(
                        candidate.n_album, {}
                    ).setdefault(c_genre_key, []).append(c_genre_display)
                if candidate.n_artist:
                    self._genres_by_artist.setdefault(
                        candidate.n_artist, {}
                    ).setdefault(c_genre_key, []).append(c_genre_display)
        self._album_metadata: dict[str, dict[str, Counter[str]]] = {}
        self._album_metadata_conflicted: set[str] = set()
        for raw in album_metadata or ():
            if not isinstance(raw, dict):
                continue
            album_norm = normalize_album(raw.get("album"))
            artist_clean = _clean_str(raw.get("artist"))
            artist_norm = normalize_text(artist_clean)
            if not album_norm or not artist_norm:
                continue
            if artist_norm in _UNTRUSTED_ALBUM_ARTISTS:
                self._album_metadata_conflicted.add(album_norm)
                continue
            raw_artists = raw.get("artists")
            if isinstance(raw_artists, str) and _clean_str(raw_artists):
                if normalize_text(raw_artists) != artist_norm:
                    self._album_metadata_conflicted.add(album_norm)
                    continue
            elif isinstance(raw_artists, (list, tuple)):
                cleaned = [
                    _clean_str(item)
                    for item in raw_artists
                    if _clean_str(item)
                ]
                normalized = {normalize_text(item) for item in cleaned}
                if normalized != {artist_norm}:
                    self._album_metadata_conflicted.add(album_norm)
                    continue
            self._album_metadata.setdefault(album_norm, {}).setdefault(
                artist_norm, Counter()
            )[artist_clean] += 1

    def __len__(self) -> int:
        return len(self._candidates)


    @staticmethod
    def _result(
        status: str,
        *,
        artist: Any,
        genre: Any,
        recording_key: str | None,
        reason: str,
        evidence: list[str],
    ) -> dict[str, Any]:
        return {
            "status": status,
            "artist": artist if isinstance(artist, str) and artist.strip() else None,
            "genre": genre if isinstance(genre, str) and genre.strip() else None,
            "recording_key": recording_key,
            "reason": reason,
            "evidence": evidence,
        }

    @staticmethod
    def _resolved_genre(
        query_genre: str, chosen: list[_Candidate], evidence: list[str]
    ) -> str | None:
        # Never override a known query genre.
        if query_genre:
            if any(c.genre and c.genre != query_genre for c in chosen):
                evidence.append("genre:preserved_query")
            return query_genre
        genres = {c.genre for c in chosen if c.genre}
        if len(genres) == 1:
            return next(iter(genres))
        if len(genres) > 1:
            evidence.append("genre:conflict")
        return None

    @staticmethod
    def _isrc_consistent(
        isrc: str,
        candidates: list[_Candidate],
        query_artist: str,
        query_title: str,
    ) -> tuple[bool, str]:
        """Check one ISRC is not a collision across conflicting recordings."""
        titles_artists: set[tuple[str, str]] = set()
        durations: list[int] = []
        for c in candidates:
            if c.n_artist and c.n_title:
                titles_artists.add((c.n_artist, c.n_title))
            if c.duration_ms is not None:
                durations.append(c.duration_ms)
        if len(titles_artists) > 1:
            return False, "isrc_collision"
        if len(durations) > 1 and (max(durations) - min(durations)) > DURATION_TOLERANCE_MS:
            return False, "isrc_collision"
        return True, "isrc_consistent"

    def _evaluate_matches(
        self,
        chosen: list[_Candidate],
        *,
        query_artist: str,
        query_title: str,
        query_genre: str,
        query_album: str,
        query_duration: int | None,
        isrc_supplied: bool,
    ) -> dict[str, Any]:
        evidence: list[str] = []
        artist_out = query_artist
        if not chosen:
            return self._result(
                "unresolved",
                artist=artist_out,
                genre=query_genre or None,
                recording_key=None,
                reason="noncatalog",
                evidence=["match:none"],
            )

        # Album relation of selected exact-release matches (if any).
        exact_album = [
            c
            for c in chosen
            if _album_relation(query_album, c.n_album) == "exact"
        ]
        release_exact = bool(exact_album)
        if exact_album:
            chosen = exact_album
            evidence.append("album:exact")
        else:
            relations = {
                _album_relation(query_album, c.n_album) for c in chosen
            }
            if "edition_diff" in relations:
                evidence.append("album:edition_diff")
            elif "conflict" in relations:
                evidence.append("album:conflict")
            else:
                evidence.append("album:missing")

        # Pairwise duration conflicts among survivors are material ambiguity.
        durations = [c.duration_ms for c in chosen if c.duration_ms is not None]
        if len(durations) > 1 and (max(durations) - min(durations)) > DURATION_TOLERANCE_MS:
            evidence.append("conflict:duration_among_candidates")
            return self._result(
                "ambiguous",
                artist=artist_out,
                genre=query_genre or None,
                recording_key=None,
                reason="duration_collision",
                evidence=evidence,
            )

        valid_isrcs = {c.isrc for c in chosen if c.isrc}
        if len(valid_isrcs) > 1:
            evidence.append("conflict:multiple_isrcs")
            return self._result(
                "ambiguous",
                artist=artist_out,
                genre=query_genre or None,
                recording_key=None,
                reason="multiple_recordings",
                evidence=evidence,
            )

        # Run collision guard on every selected valid ISRC against all entries.
        for isrc in valid_isrcs:
            consistent, code = self._isrc_consistent(
                isrc, self._by_isrc.get(isrc, []), normalize_text(query_artist), normalize_text(query_title)
            )
            if not consistent:
                evidence.append(f"conflict:{code}")
                return self._result(
                    "ambiguous",
                    artist=artist_out,
                    genre=query_genre or None,
                    recording_key=None,
                    reason="isrc_collision",
                    evidence=evidence,
                )

        # Guard explicit genre conflicts while always preserving known query genre.
        if query_genre:
            n_query_genre = normalize_text(query_genre)
            if any(c.genre and normalize_text(c.genre) != n_query_genre for c in chosen):
                evidence.append("conflict:genre")
                evidence.append("genre:preserved_query")
                return self._result(
                    "unresolved",
                    artist=artist_out,
                    genre=query_genre,
                    recording_key=None,
                    reason="genre_conflict",
                    evidence=evidence,
                )

        # Without a single valid ISRC corroborated by the query itself we can never confirm.
        if not valid_isrcs or not isrc_supplied:
            # Multiple alternate releases without any ISRC are not safe to merge.
            album_bases = {c.album_base for c in chosen if c.album_base}
            if not valid_isrcs and not release_exact and len(album_bases) > 1:
                evidence.append("conflict:alternate_releases")
                return self._result(
                    "ambiguous",
                    artist=artist_out,
                    genre=query_genre or None,
                    recording_key=None,
                    reason="ambiguous_releases",
                    evidence=evidence,
                )
            if not valid_isrcs:
                evidence.append("isrc:missing")
            else:
                evidence.append("isrc:uncorroborated_by_query")
            reason = "alternate_release" if not release_exact else "metadata_only"
            genre_out = self._resolved_genre(query_genre, chosen, evidence)
            return self._result(
                "probable",
                artist=artist_out,
                genre=genre_out,
                recording_key=None,
                reason=reason,
                evidence=evidence,
            )

        isrc = next(iter(valid_isrcs))
        evidence.append("isrc:exact_match")

        if not release_exact:
            # Alternate editions/releases are probable only, never confirmed.
            evidence.append("confirmation:blocked_alt_release")
            genre_out = self._resolved_genre(query_genre, chosen, evidence)
            return self._result(
                "probable",
                artist=artist_out,
                genre=genre_out,
                recording_key=None,
                reason="alternate_release",
                evidence=evidence,
            )

        # Confirmation still requires exact metadata on at least one selected
        # candidate. Sparse duplicate ISRC entries with missing artist/title
        # neither conflict nor corroborate, so inspect every chosen entry in a
        # deterministic order-independent way.
        normalized_query_artist = normalize_text(query_artist)
        normalized_query_title = normalize_text(query_title)
        exact_metadata = False
        duration_match = False
        for c in chosen:
            if c.n_artist and c.n_artist != normalized_query_artist:
                evidence.append("conflict:artist")
                return self._result(
                    "ambiguous",
                    artist=artist_out,
                    genre=query_genre or None,
                    recording_key=None,
                    reason="artist_conflict",
                    evidence=evidence,
                )
            if c.n_title and c.n_title != normalized_query_title:
                evidence.append("conflict:title")
                return self._result(
                    "ambiguous",
                    artist=artist_out,
                    genre=query_genre or None,
                    recording_key=None,
                    reason="title_conflict",
                    evidence=evidence,
                )
            if (
                c.n_artist != normalized_query_artist
                or c.n_title != normalized_query_title
            ):
                continue
            rel = _duration_compatible(query_duration, c.duration_ms)
            if rel == "conflict":
                evidence.append("conflict:duration")
                return self._result(
                    "ambiguous",
                    artist=artist_out,
                    genre=query_genre or None,
                    recording_key=None,
                    reason="duration_conflict",
                    evidence=evidence,
                )
            exact_metadata = True
            if rel == "match":
                duration_match = True

        if not exact_metadata:
            if any(
                c.n_artist != normalized_query_artist for c in chosen
            ):
                evidence.append("conflict:artist")
                return self._result(
                    "ambiguous",
                    artist=artist_out,
                    genre=query_genre or None,
                    recording_key=None,
                    reason="artist_conflict",
                    evidence=evidence,
                )
            evidence.append("conflict:title")
            return self._result(
                "ambiguous",
                artist=artist_out,
                genre=query_genre or None,
                recording_key=None,
                reason="title_conflict",
                evidence=evidence,
            )

        if duration_match:
            evidence.append("duration:within_1000ms")
        else:
            evidence.append("duration:unavailable")
        evidence.append("artist:exact")
        evidence.append("title:exact")
        genre_out = self._resolved_genre(query_genre, chosen, evidence)
        return self._result(
            "confirmed",
            artist=artist_out,
            genre=genre_out,
            recording_key=isrc,
            reason="isrc_confirmed",
            evidence=evidence,
        )

    # -- conservative missing-artist inference -------------------------

    @staticmethod
    def _choose_display(values: list[str]) -> str:
        """Pick a deterministic display string for one normalized value."""
        counts: dict[str, int] = {}
        for value in values:
            counts[value] = counts.get(value, 0) + 1
        return sorted(counts.items(), key=lambda item: (-item[1], item[0]))[0][0]

    def _infer_missing_artist(
        self,
        *,
        query_title: str,
        query_genre: str,
        query_album: str,
        query_duration: int | None,
    ) -> dict[str, Any]:
        """Infer an absent artist from exact title plus corroborating evidence.

        Never returns ``confirmed`` or a recording key. Album conflicts and
        duration conflicts disqualify candidates; edition-album matches need
        duration agreement; missing album or duration requires stronger
        uniqueness corroboration. Multiple distinct normalized artists stay
        ambiguous and are never guessed.
        """
        evidence: list[str] = ["query:missing_artist", "inference:missing_artist"]
        title_matches = self._by_title.get(normalize_text(query_title), [])
        if not title_matches:
            evidence.append("match:none")
            return self._result(
                "unresolved",
                artist=None,
                genre=query_genre or None,
                recording_key=None,
                reason="noncatalog",
                evidence=evidence,
            )

        eligible: list[tuple[_Candidate, str, str]] = []
        album_conflicts = 0
        duration_conflicts = 0
        for c in title_matches:
            if not c.artist or not c.n_artist:
                continue
            drel = _duration_compatible(query_duration, c.duration_ms)
            if drel == "conflict":
                duration_conflicts += 1
                continue
            arel = _album_relation(query_album, c.n_album)
            if arel == "conflict":
                album_conflicts += 1
                continue
            # Edition-delta albums and missing-album relations require an
            # explicit duration agreement; unknown duration is not enough.
            if arel in ("edition_diff", "missing") and drel != "match":
                album_conflicts += 1
                continue
            eligible.append((c, arel, drel))

        if not eligible:
            if duration_conflicts:
                evidence.append("conflict:duration")
                return self._result(
                    "unresolved",
                    artist=None,
                    genre=query_genre or None,
                    recording_key=None,
                    reason="duration_conflict",
                    evidence=evidence,
                )
            if album_conflicts:
                evidence.append("conflict:album")
                return self._result(
                    "unresolved",
                    artist=None,
                    genre=query_genre or None,
                    recording_key=None,
                    reason="inferred_album_conflict",
                    evidence=evidence,
                )
            evidence.append("match:none")
            return self._result(
                "unresolved",
                artist=None,
                genre=query_genre or None,
                recording_key=None,
                reason="inferred_no_artist_candidate",
                evidence=evidence,
            )

        def broader_artists() -> set[str]:
            values: set[str] = set()
            for c in title_matches:
                if not c.artist or not c.n_artist:
                    continue
                if _duration_compatible(query_duration, c.duration_ms) == "conflict":
                    continue
                values.add(c.n_artist)
            return values

        # Missing album on either side requires uniqueness across all
        # duration-compatible title candidates, not just the album-less subset.
        if any(arel == "missing" for _, arel, _ in eligible):
            if len(broader_artists()) > 1:
                evidence.extend(["album:missing", "conflict:artist"])
                return self._result(
                    "ambiguous",
                    artist=None,
                    genre=query_genre or None,
                    recording_key=None,
                    reason="ambiguous_artist",
                    evidence=evidence,
                )

        # Missing duration requires exact album/title plus a unique artist
        # across the non-duration-conflicting title candidates.
        duration_missing = query_duration is None or any(
            c.duration_ms is None for c, _, _ in eligible
        )
        if duration_missing:
            if len(broader_artists()) > 1:
                evidence.extend(["duration:unavailable", "conflict:artist"])
                return self._result(
                    "ambiguous",
                    artist=None,
                    genre=query_genre or None,
                    recording_key=None,
                    reason="ambiguous_artist",
                    evidence=evidence,
                )

        artists = {c.n_artist for c, _, _ in eligible}
        if len(artists) > 1:
            evidence.append("conflict:artist")
            return self._result(
                "ambiguous",
                artist=None,
                genre=query_genre or None,
                recording_key=None,
                reason="ambiguous_artist",
                evidence=evidence,
            )
        chosen_norm = next(iter(artists))
        # Edition-suffixed recordings by a different artist (for example, a
        # remastered original vs an exact-titled cover on the same album base
        # and duration) are not in self._by_title[query_title], so check the
        # edition-stripped title index before accepting a unique artist.
        query_title_base = _title_remaster_base(normalize_text(query_title))
        if query_title_base:
            for other in self._by_title_base.get(query_title_base, ()):
                if not other.n_artist or other.n_artist == chosen_norm:
                    continue
                if _duration_compatible(query_duration, other.duration_ms) != "match":
                    continue
                other_arel = _album_relation(query_album, other.n_album)
                if other_arel in ("exact", "edition_diff"):
                    evidence.extend(["conflict:title_edition_artist", "conflict:artist"])
                    return self._result(
                        "ambiguous",
                        artist=None,
                        genre=query_genre or None,
                        recording_key=None,
                        reason="ambiguous_artist",
                        evidence=evidence,
                    )
        artist_out = self._choose_display(
            [c.artist for c, _, _ in eligible if c.n_artist == chosen_norm]
        )

        # Genre is filled only when the query lacked one and all eligible
        # candidates agree on a single normalized genre. Known genre preserved.
        if query_genre:
            genre_out = query_genre
            n_query_genre = normalize_text(query_genre)
            if any(
                c.genre and normalize_text(c.genre) != n_query_genre
                for c, _, _ in eligible
            ):
                evidence.append("conflict:genre")
                evidence.append("genre:preserved_query")
        else:
            by_norm: dict[str, list[str]] = {}
            for c, _, _ in eligible:
                if c.genre:
                    by_norm.setdefault(normalize_text(c.genre), []).append(c.genre)
            if len(by_norm) == 1:
                genre_out = self._choose_display(next(iter(by_norm.values())))
                evidence.append("genre:inferred_unique")
            else:
                if len(by_norm) > 1:
                    evidence.append("genre:conflict")
                genre_out = None

        relations = {arel for _, arel, _ in eligible}
        if "exact" in relations:
            exact_durations = {
                drel
                for _, arel, drel in eligible
                if arel == "exact"
            }
            if exact_durations == {"match"}:
                reason = "inferred_title_exact_album_duration"
                evidence.extend(
                    ["title:exact", "album:exact", "duration:within_1000ms"]
                )
            else:
                reason = "inferred_title_exact_album_unique_artist"
                evidence.extend(
                    ["title:exact", "album:exact", "duration:unavailable"]
                )
        elif "edition_diff" in relations:
            reason = "inferred_title_edition_album_duration"
            evidence.extend(
                ["title:exact", "album:edition_diff", "duration:within_1000ms"]
            )
        else:
            reason = "inferred_title_missing_album_duration"
            evidence.extend(
                ["title:exact", "album:missing", "duration:within_1000ms"]
            )
        evidence.append("artist:unique_normalized")
        return self._result(
            "probable",
            artist=artist_out,
            genre=genre_out,
            recording_key=None,
            reason=reason,
            evidence=evidence,
        )


    @staticmethod
    def _choose_counted(counter: Counter[str]) -> str:
        return sorted(counter.items(), key=lambda item: (-item[1], item[0]))[0][0]

    def _infer_from_album_or_history(
        self,
        *,
        query_title: str,
        query_genre: str,
        query_album: str,
        query_duration: int | None,
    ) -> dict[str, Any] | None:
        """Resolve absent artist from stored album metadata or history rows.

        Returns ``None`` when no new evidence applies so the baseline result
        is preserved unchanged. Every applied result is ``probable`` with no
        recording key; conflicting new evidence returns ``ambiguous``.
        """
        album_norm = normalize_album(query_album)
        title_norm = normalize_text(query_title)
        if not album_norm:
            return None

        predictions: dict[str, dict[str, Any]] = {}
        metadata = self._album_metadata.get(album_norm, {})
        metadata_rejected = (
            album_norm in self._album_metadata_conflicted
            or len(metadata) > 1
        )
        metadata_present = bool(metadata) or album_norm in self._album_metadata_conflicted
        known_artists = self._known_album_artists.get(album_norm, {})
        known_artist_keys = set(known_artists)

        if metadata and not metadata_rejected:
            meta_norm, meta_displays = next(iter(metadata.items()))
            if not known_artist_keys or known_artist_keys == {meta_norm}:
                predictions["album_metadata"] = {
                    "norm": meta_norm,
                    "display": self._choose_counted(meta_displays),
                    "reason": "inferred_album_metadata",
                    "evidence": [
                        "album:container_details_exact",
                        f"source:{_ALBUM_METADATA_SOURCE}",
                        "artist:unique_album_metadata",
                    ],
                }
            else:
                metadata_rejected = True
                metadata_present = True

        if metadata_present and metadata_rejected:
            # Conflicted/multi-artist album container blocks album consensus.
            pass
        elif len(known_artist_keys) == 1:
            only_norm = next(iter(known_artist_keys))
            titles = self._known_album_titles.get(album_norm, {}).get(
                only_norm, set()
            )
            if len(titles) >= _ALBUM_CONSENSUS_MIN_TRACKS:
                predictions["album_consensus"] = {
                    "norm": only_norm,
                    "display": self._choose_counted(known_artists[only_norm]),
                    "reason": "inferred_album_artist_consensus",
                    "evidence": [
                        "album:consensus_exact",
                        f"album_consensus_tracks:{len(titles)}",
                        "source:album_consensus",
                        "artist:album_consensus_unique",
                    ],
                }

        history = self._history_by_title.get(title_norm, {})
        if (
            query_duration is not None
            and len(history) == 1
        ):
            hist_norm, hist_info = next(iter(history.items()))
            sources = sorted(hist_info.get("sources") or ())
            strong = len(sources) >= _HISTORY_MIN_SOURCES
            album_agrees = any(
                prediction["norm"] == hist_norm
                for prediction in predictions.values()
            )
            if strong or album_agrees:
                predictions["title_history"] = {
                    "norm": hist_norm,
                    "display": self._choose_counted(hist_info["displays"]),
                    "reason": "inferred_title_history_artist",
                    "evidence": [
                        "title:history_exact",
                        f"history_sources:{len(sources)}",
                        *[f"source:{source}" for source in sources],
                        "artist:history_unique",
                    ],
                }

        if not predictions:
            return None
        base_evidence = ["query:missing_artist", "inference:missing_artist"]
        normalized_artists = {value["norm"] for value in predictions.values()}
        if len(normalized_artists) > 1:
            return self._result(
                "ambiguous",
                artist=None,
                genre=query_genre or None,
                recording_key=None,
                reason="ambiguous_inferred_sources",
                evidence=base_evidence + ["conflict:cross_source_artist"],
            )

        priority = ("album_metadata", "album_consensus", "title_history")
        chosen_key = next(key for key in priority if key in predictions)
        chosen = predictions[chosen_key]
        displays: Counter[str] = Counter()
        evidence = list(base_evidence)
        for key in priority:
            if key not in predictions:
                continue
            prediction = predictions[key]
            displays.update({prediction["display"]: 1})
            for token in prediction["evidence"]:
                if token not in evidence:
                    evidence.append(token)
        artist_display = self._choose_counted(displays)
        return self._result(
            "probable",
            artist=artist_display,
            genre=query_genre or None,
            recording_key=None,
            reason=chosen["reason"],
            evidence=evidence,
        )

    def _unique_genre(self, mapping: dict[str, list[str]]) -> str | None:
        if len(mapping) != 1:
            return None
        return self._choose_display(next(iter(mapping.values())))

    def _infer_genre(
        self,
        *,
        artist: str | None,
        title: str,
        album: str,
    ) -> tuple[str | None, str | None]:
        n_artist = normalize_text(artist)
        n_title = normalize_text(title)
        n_album = normalize_album(album)
        if n_artist and n_title:
            g = self._unique_genre(
                self._genres_by_artist_title.get((n_artist, n_title), {})
            )
            if g:
                return g, "genre:artist_title_unique"
        if n_artist and n_album:
            g = self._unique_genre(
                self._genres_by_artist_album.get((n_artist, n_album), {})
            )
            if g:
                return g, "genre:artist_album_unique"
        if n_album and len(self._known_album_artists.get(n_album, {})) == 1:
            g = self._unique_genre(self._genres_by_album.get(n_album, {}))
            if g:
                return g, "genre:album_unique"
        if n_artist:
            g = self._unique_genre(self._genres_by_artist.get(n_artist, {}))
            if g:
                return g, "genre:artist_unique"
        return None, None

    def _maybe_fill_genre(
        self,
        result: dict[str, Any],
        *,
        query_artist: str,
        query_title: str,
        query_genre: str,
        query_album: str,
    ) -> dict[str, Any]:
        if not self.infer_missing_genre or query_genre or result.get("genre"):
            return result
        effective_artist = result.get("artist") or query_artist
        if not effective_artist:
            return result
        inferred_genre, token = self._infer_genre(
            artist=effective_artist,
            title=query_title,
            album=query_album,
        )
        if not inferred_genre or not token:
            return result
        updated = dict(result)
        updated["genre"] = inferred_genre
        updated["evidence"] = list(updated.get("evidence") or []) + [token]
        if updated["status"] == "unresolved":
            updated["status"] = "probable"
            updated["recording_key"] = None
            updated["reason"] = f"inferred_{token.replace(':', '_')}"
        return updated

    def _corroborated_album_conflict(
        self,
        *,
        enhanced: dict[str, Any],
        query_title: str,
        query_genre: str,
        query_duration: int | None,
    ) -> dict[str, Any] | None:
        """Accept an album-conflict inference only with dual corroboration.

        Requires that the enhanced album/history inference produces a single
        probable artist AND that all duration-compatible catalog candidates for
        the exact title agree on that same normalized artist.
        """
        if enhanced.get("status") != "probable" or not enhanced.get("artist"):
            return None
        title_matches = self._by_title.get(normalize_text(query_title), [])
        compatible = [
            c
            for c in title_matches
            if c.artist
            and c.n_artist
            and _duration_compatible(query_duration, c.duration_ms) == "match"
        ]
        if not compatible:
            return None
        catalog_artists = {c.n_artist for c in compatible}
        enhanced_norm = normalize_text(enhanced["artist"])
        if catalog_artists != {enhanced_norm}:
            return None
        genre_out = query_genre or enhanced.get("genre")
        evidence = list(enhanced.get("evidence") or []) + [
            "album:conflict_corroborated",
            "title:exact",
            "duration:within_1000ms",
        ]
        if not genre_out:
            by_norm: dict[str, list[str]] = {}
            for c in compatible:
                ng = normalize_text(c.genre)
                if c.genre and ng and ng not in _UNTRUSTED_GENRES:
                    by_norm.setdefault(ng, []).append(c.genre)
            if len(by_norm) == 1:
                genre_out = self._choose_display(next(iter(by_norm.values())))
                evidence.append("genre:inferred_unique")
        return self._result(
            "probable",
            artist=enhanced["artist"],
            genre=genre_out,
            recording_key=None,
            reason="inferred_album_conflict_corroborated",
            evidence=evidence,
        )


    def _infer_stripped_title_qualifier(
        self,
        *,
        query_title: str,
        query_genre: str,
        query_album: str,
        query_duration: int | None,
    ) -> dict[str, Any] | None:
        """Recover artist when Play Activity stripped a trailing qualifier.

        Requires exact normalized album, explicit duration agreement within
        1000 ms (never unknown), no exact-album exact-title duration conflict,
        one unique normalized artist, and one unique qualified candidate title.
        Never returns ``confirmed`` or a recording key.
        """
        if not query_album or query_duration is None:
            return None
        title_norm = normalize_text(query_title)
        if not title_norm:
            return None
        # Never override an exact-title duration conflict on the exact same album.
        for exact_cand in self._by_title.get(title_norm, ()):
            if (
                exact_cand.n_album == query_album
                and _duration_compatible(query_duration, exact_cand.duration_ms)
                == "conflict"
            ):
                return None

        candidates = self._by_album_stripped_title.get(
            (query_album, title_norm), ()
        )
        matched = [
            c
            for c in candidates
            if c.artist
            and c.n_artist
            and c.n_title != title_norm
            and _duration_compatible(query_duration, c.duration_ms) == "match"
        ]
        if not matched:
            return None
        artists = {c.n_artist for c in matched}
        titles = {c.n_title for c in matched}
        if len(artists) != 1 or len(titles) != 1:
            return None

        chosen_norm = next(iter(artists))
        artist_out = self._choose_display(
            [c.artist for c in matched if c.n_artist == chosen_norm]
        )
        evidence = [
            "query:missing_artist",
            "inference:missing_artist",
            "title:stripped_trailing_qualifier",
            "album:exact",
            "duration:within_1000ms",
            "artist:unique_normalized",
        ]
        if query_genre:
            genre_out: str | None = query_genre
            n_query_genre = normalize_text(query_genre)
            if any(
                c.genre and normalize_text(c.genre) != n_query_genre
                for c in matched
            ):
                evidence.append("conflict:genre")
                evidence.append("genre:preserved_query")
        else:
            by_norm: dict[str, list[str]] = {}
            for c in matched:
                ng = normalize_text(c.genre)
                if c.genre and ng and ng not in _UNTRUSTED_GENRES:
                    by_norm.setdefault(ng, []).append(c.genre)
            if len(by_norm) == 1:
                genre_out = self._choose_display(next(iter(by_norm.values())))
                evidence.append("genre:inferred_unique")
            else:
                if len(by_norm) > 1:
                    evidence.append("genre:conflict")
                genre_out = None
        return self._result(
            "probable",
            artist=artist_out,
            genre=genre_out,
            recording_key=None,
            reason="inferred_stripped_title_qualifier_exact_album_duration",
            evidence=evidence,
        )

    def resolve(
        self,
        query: dict[str, Any],
        *,
        infer_missing_artist: bool | None = None,
    ) -> dict[str, Any]:
        if not isinstance(query, dict):
            query = {}
        raw_artist = query.get("artist")
        raw_title = query.get("title")
        raw_genre = query.get("genre")
        raw_album = query.get("album")
        query_artist = _clean_str(raw_artist)
        query_title = _clean_str(raw_title)
        query_genre = _clean_str(raw_genre)
        query_album = normalize_album(raw_album)
        query_duration = _norm_duration(query.get("duration_ms"))
        item_type = normalize_text(query.get("item_type"))

        evidence: list[str] = []

        if item_type in _NONCATALOG_TYPES:
            return self._result(
                "unresolved",
                artist=query_artist or None,
                genre=query_genre or None,
                recording_key=None,
                reason="noncatalog",
                evidence=["item_type:noncatalog"],
            )

        infer_enabled = (
            self.infer_missing_artist
            if infer_missing_artist is None
            else bool(infer_missing_artist)
        )
        raw_isrc = query.get("isrc")
        isrc_present = isinstance(raw_isrc, str) and bool(raw_isrc.strip())
        query_isrc = normalize_isrc(raw_isrc) if isrc_present else None

        # Opt-in conservative inference tier for metadata-only queries that
        # lack an artist. Strict behavior remains the default and ISRC-bearing
        # queries keep their existing semantics.
        if (
            infer_enabled
            and not query_artist
            and query_title
            and not isrc_present
        ):
            baseline = self._infer_missing_artist(
                query_title=query_title,
                query_genre=query_genre,
                query_album=query_album,
                query_duration=query_duration,
            )
            if baseline["status"] == "unresolved" and baseline["reason"] in (
                "inferred_no_artist_candidate",
                "noncatalog",
                "duration_conflict",
                "inferred_album_conflict",
            ):
                stripped = self._infer_stripped_title_qualifier(
                    query_title=query_title,
                    query_genre=query_genre,
                    query_album=query_album,
                    query_duration=query_duration,
                )
                if stripped is not None:
                    return self._maybe_fill_genre(
                        stripped,
                        query_artist=query_artist,
                        query_title=query_title,
                        query_genre=query_genre,
                        query_album=query_album,
                    )
            if baseline["status"] == "unresolved" and baseline["reason"] in (
                "inferred_no_artist_candidate",
                "noncatalog",
            ):
                enhanced = self._infer_from_album_or_history(
                    query_title=query_title,
                    query_genre=query_genre,
                    query_album=query_album,
                    query_duration=query_duration,
                )
                if enhanced is not None:
                    return self._maybe_fill_genre(
                        enhanced,
                        query_artist=query_artist,
                        query_title=query_title,
                        query_genre=query_genre,
                        query_album=query_album,
                    )
            elif (
                baseline["status"] == "unresolved"
                and baseline["reason"] == "inferred_album_conflict"
            ):
                enhanced = self._infer_from_album_or_history(
                    query_title=query_title,
                    query_genre=query_genre,
                    query_album=query_album,
                    query_duration=query_duration,
                )
                if enhanced is not None:
                    corroborated = self._corroborated_album_conflict(
                        enhanced=enhanced,
                        query_title=query_title,
                        query_genre=query_genre,
                        query_duration=query_duration,
                    )
                    if corroborated is not None:
                        return self._maybe_fill_genre(
                            corroborated,
                            query_artist=query_artist,
                            query_title=query_title,
                            query_genre=query_genre,
                            query_album=query_album,
                        )
            return self._maybe_fill_genre(
                baseline,
                query_artist=query_artist,
                query_title=query_title,
                query_genre=query_genre,
                query_album=query_album,
            )

        # Never merge on title alone (or artist alone).
        if not query_artist or not query_title:
            reason = "missing_artist" if not query_artist else "missing_title"
            return self._result(
                "unresolved",
                artist=query_artist or None,
                genre=query_genre or None,
                recording_key=None,
                reason=reason,
                evidence=[f"query:{reason}"],
            )
        if isrc_present and query_isrc is None:
            return self._result(
                "unresolved",
                artist=query_artist,
                genre=query_genre or None,
                recording_key=None,
                reason="invalid_isrc",
                evidence=["isrc:invalid"],
            )
        if query_isrc:
            evidence.append("isrc:valid")

        meta_key = (normalize_text(query_artist), normalize_text(query_title))
        meta_candidates = self._by_artist_title.get(meta_key, [])

        # Filter metadata candidates with explicit artist/title/duration guards.
        compatible: list[_Candidate] = []
        duration_conflict = False
        for c in meta_candidates:
            if c.n_artist != meta_key[0] or c.n_title != meta_key[1]:
                continue
            rel = _duration_compatible(query_duration, c.duration_ms)
            if rel == "conflict":
                duration_conflict = True
                continue
            compatible.append(c)

        if query_isrc:
            isrc_candidates = self._by_isrc.get(query_isrc, [])
            if isrc_candidates:
                # Same ISRC entries could be a collision; verify metadata first.
                consistent, code = self._isrc_consistent(
                    query_isrc, isrc_candidates, meta_key[0], meta_key[1]
                )
                if not consistent:
                    evidence.append(f"conflict:{code}")
                    return self._result(
                        "ambiguous",
                        artist=query_artist,
                        genre=query_genre or None,
                        recording_key=None,
                        reason="isrc_collision",
                        evidence=evidence,
                    )
                # Explicit ISRC entries that disagree with query metadata block.
                meta_matching_isrc = [
                    c
                    for c in isrc_candidates
                    if (not c.n_artist or c.n_artist == meta_key[0])
                    and (not c.n_title or c.n_title == meta_key[1])
                ]
                if not meta_matching_isrc:
                    evidence.append("conflict:isrc_metadata")
                    return self._result(
                        "unresolved",
                        artist=query_artist,
                        genre=query_genre or None,
                        recording_key=None,
                        reason="isrc_conflict",
                        evidence=evidence,
                    )
                filtered: list[_Candidate] = []
                has_duration_conflict = False
                for c in meta_matching_isrc:
                    rel = _duration_compatible(query_duration, c.duration_ms)
                    if rel == "conflict":
                        has_duration_conflict = True
                        continue
                    filtered.append(c)
                if not filtered:
                    evidence.append("conflict:duration")
                    return self._result(
                        "unresolved",
                        artist=query_artist,
                        genre=query_genre or None,
                        recording_key=None,
                        reason="duration_conflict",
                        evidence=evidence,
                    )
                if has_duration_conflict:
                    evidence.append("conflict:duration_candidate")
                return self._evaluate_matches(
                    filtered,
                    query_artist=query_artist,
                    query_title=query_title,
                    query_genre=query_genre,
                    query_album=query_album,
                    query_duration=query_duration,
                    isrc_supplied=True,
                )

            # Query asserts a valid ISRC that the catalog does not contain.
            if compatible:
                if any(c.isrc and c.isrc != query_isrc for c in compatible):
                    evidence.append("conflict:isrc_mismatch")
                    return self._result(
                        "unresolved",
                        artist=query_artist,
                        genre=query_genre or None,
                        recording_key=None,
                        reason="isrc_conflict",
                        evidence=evidence,
                    )
                evidence.append("isrc:not_in_catalog")
                return self._result(
                    "unresolved",
                    artist=query_artist,
                    genre=query_genre or None,
                    recording_key=None,
                    reason="unknown_isrc",
                    evidence=evidence,
                )
            evidence.append("match:none")
            return self._result(
                "unresolved",
                artist=query_artist,
                genre=query_genre or None,
                recording_key=None,
                reason="noncatalog",
                evidence=evidence,
            )

        # No query ISRC: metadata-only resolution over exact artist/title index.
        if duration_conflict:
            evidence.append("conflict:duration")
        if not compatible:
            if duration_conflict:
                return self._maybe_fill_genre(
                    self._result(
                        "unresolved",
                        artist=query_artist,
                        genre=query_genre or None,
                        recording_key=None,
                        reason="duration_conflict",
                        evidence=evidence + ["match:duration_conflict_only"],
                    ),
                    query_artist=query_artist,
                    query_title=query_title,
                    query_genre=query_genre,
                    query_album=query_album,
                )
            evidence.append("match:none")
            return self._maybe_fill_genre(
                self._result(
                    "unresolved",
                    artist=query_artist,
                    genre=query_genre or None,
                    recording_key=None,
                    reason="noncatalog",
                    evidence=evidence,
                ),
                query_artist=query_artist,
                query_title=query_title,
                query_genre=query_genre,
                query_album=query_album,
            )
        evidence.append("artist:exact")
        evidence.append("title:exact")
        return self._maybe_fill_genre(
            self._evaluate_matches(
                compatible,
                query_artist=query_artist,
                query_title=query_title,
                query_genre=query_genre,
                query_album=query_album,
                query_duration=query_duration,
                isrc_supplied=False,
            ),
            query_artist=query_artist,
            query_title=query_title,
            query_genre=query_genre,
            query_album=query_album,
        )
