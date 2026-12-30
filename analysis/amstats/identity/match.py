"""Pure stateless matching, normalization, and qualifier helpers.

Zero database dependencies. Reused across catalog grouping, supplement matching,
activity resolution, daily credit recovery, and build-time validation.
"""

from __future__ import annotations

import re
from functools import lru_cache
from typing import Any

from amstats.ingestion.library import normalize_text

DURATION_TOLERANCE_MS = 1000
DRIFT_TOLERANCE_MS = 5000

PROFANE_WORDS = frozenset({
    "fuck", "fucks", "fucked", "fucker", "fuckers", "fuckin", "fucking",
    "motherfuck", "motherfucker", "motherfuckers", "motherfuckin", "motherfucking",
    "shit", "shits", "shitty", "bullshit",
    "bitch", "bitches", "bitchin", "bitching",
    "asshole", "assholes", "bastard", "bastards",
    "cunt", "cunts", "dick", "dicks", "cock", "cocks", "pussy", "pussies",
    "nigga", "niggas", "nigger", "niggers", "fag", "fags", "faggot", "faggots",
    "whore", "whores", "slut", "sluts", "piss", "pissed", "damn", "damned",
    "dickhead", "dipshit", "dumbass", "jackass", "shithead",
})
EDGE_PUNCT = "()[]{}.,!?;:\"'`’"

# ISRC: 2-letter country, 3 alphanumeric registrant, 2-digit year, 5 digits.
ISRC_RE = re.compile(r"^[A-Z]{2}[A-Z0-9]{3}\d{7}$")
_ISRC_SEPARATORS_RE = re.compile(r"[\s\-]+")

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

_FEATURE_QUALIFIER_RE = re.compile(
    r"\s*[\(\[]\s*(?:feat\.?|ft\.?|featuring|with)\b[^\)\]]*[\)\]]",
    re.IGNORECASE,
)
_SINGLE_EP_SUFFIX_RE = re.compile(r"\s*-\s*(?:single|ep)\s*$", re.IGNORECASE)
_ARTIST_SPLIT_RE = re.compile(
    r"\s*(?:,|&|\band\b|\bx\b|\bfeat\.?\b|\bft\.?\b|\bwith\b)\s*",
    re.IGNORECASE,
)
_MULTI_ARTIST_SEP_RE = re.compile(r"\s*(?:,|&|\band\b)\s*", re.IGNORECASE)

_ALBUM_EDITION_RE = re.compile(
    r"\b(deluxe|expanded|anniversary|reissue|remaster(?:ed)?|single|bonus|edition)\b",
    re.I,
)
_VERSION_ALBUM_RE = re.compile(
    r"\b(live|remix|edit|remaster(?:ed)?|acoustic|instrumental|demo|clean|explicit|mono|stereo)\b",
    re.I,
)
_VERSION_SUFFIX_RE = re.compile(
    r"\s*[(\[]([^()\[\]]*(?:live|remix|edit|remaster|acoustic|instrumental|version|demo)[^()\[\]]*)[)\]]$",
    re.I,
)
_ALTERNATE_AUDIO_RE = re.compile(
    r"\b(?:live|remix(?:es)?|edit|remaster(?:ed)?|acoustic|instrumental|demo|clean|explicit|"
    r"mono|stereo|version|karaoke|unplugged|sped up|slowed|re-recorded|mix)\b",
    re.I,
)
_EDITION_VERSION_RE = re.compile(
    r"\b(?:deluxe|expanded|extended|anniversary|bonus|special|standard|digital|international|platinum)"
    r" (?:edition |album )?version\b",
    re.I,
)
_TRAILING_QUAL_RE = re.compile(r"(?:\s*[\(\[][^)\]]*[\)\]])+\s*$")
_SINGLE_TRAILING_QUAL_RE = re.compile(r" (?:\([^()]+\)|\[[^\[\]]+\])$")
_AUDIO_VERSION_RISK_RE = re.compile(
    r"\b(?:live|remix(?:es)?|edit|acoustic|instrumental|demo|karaoke|unplugged|sped up|slowed|re-recorded|mix)\b",
    re.I,
)

_ARTIST_SET_SEP = "\x1f"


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


def album_base(value: Any) -> str:
    """Base album name with edition qualifiers removed for comparison only."""
    raw = normalize_album(value)
    if not raw:
        return ""
    return _album_base_normalized(raw)


def artist_set_tokens(value: str | None) -> tuple[str, ...] | None:
    """Return sorted tokens only for unambiguous multi-artist credits (>=2 distinct tokens)."""
    tokens = tuple(
        token
        for part in _MULTI_ARTIST_SEP_RE.split(value or "")
        if (token := normalize_text(part))
    )
    if len(tokens) < 2 or len(set(tokens)) < 2:
        return None
    return tuple(sorted(tokens))


def artist_set_key(value: str | None) -> str | None:
    """Canonical string key for exact or order-insensitive multi-artist matching."""
    norm = normalize_text(value)
    if not norm:
        return None
    tokens = artist_set_tokens(value)
    if tokens is not None:
        return _ARTIST_SET_SEP.join(tokens)
    return norm


def artists_same_set(left: str | None, right: str | None) -> bool:
    """Exact normalized match, or identical sorted multi-artist token set."""
    nl, nr = normalize_text(left or ""), normalize_text(right or "")
    if not nl or not nr:
        return False
    if nl == nr:
        return True
    tl = artist_set_tokens(left)
    tr = artist_set_tokens(right)
    return tl is not None and tl == tr


def _artist_credit_tokens(value: str) -> tuple[str, ...]:
    return tuple(
        token
        for part in _ARTIST_SPLIT_RE.split(value or "")
        if (token := normalize_text(part))
    )


def artists_formatting_equivalent(left: str | None, right: str | None) -> bool:
    nl, nr = normalize_text(left), normalize_text(right)
    if not nl or not nr:
        return True
    if nl == nr:
        return True
    left_tokens = _artist_credit_tokens(left or "")
    right_tokens = _artist_credit_tokens(right or "")
    if not left_tokens or not right_tokens:
        return False
    if left_tokens[0] != right_tokens[0]:
        return False
    left_set = set(left_tokens)
    right_set = set(right_tokens)
    return left_set <= right_set or right_set <= left_set


def titles_formatting_equivalent(left: str | None, right: str | None) -> bool:
    nl, nr = normalize_text(left), normalize_text(right)
    if not nl or not nr:
        return True
    if nl == nr:
        return True
    base_left = normalize_text(_FEATURE_QUALIFIER_RE.sub("", left or ""))
    base_right = normalize_text(_FEATURE_QUALIFIER_RE.sub("", right or ""))
    return bool(base_left) and base_left == base_right


def albums_formatting_equivalent(left: str | None, right: str | None) -> bool:
    nl, nr = normalize_album(left), normalize_album(right)
    if not nl or not nr:
        return True
    if nl == nr:
        return True
    clean_left = normalize_album(
        _FEATURE_QUALIFIER_RE.sub("", _SINGLE_EP_SUFFIX_RE.sub("", left or ""))
    )
    clean_right = normalize_album(
        _FEATURE_QUALIFIER_RE.sub("", _SINGLE_EP_SUFFIX_RE.sub("", right or ""))
    )
    if clean_left and clean_left == clean_right:
        return True
    base_left = album_base(left)
    base_right = album_base(right)
    return bool(base_left) and base_left == base_right


def masked_title_match(left: str | None, right: str | None) -> bool:
    """True when one normalized title masks interior letters of a known profanity with '*'."""
    if not left or not right or left == right or len(left) != len(right):
        return False
    if "*" not in left and "*" not in right:
        return False

    def fits(raw: str, masked: str) -> bool:
        if "*" not in masked:
            return False
        raw_tokens, masked_tokens = raw.split(" "), masked.split(" ")
        if len(raw_tokens) != len(masked_tokens):
            return False
        stars = 0
        for raw_tok, masked_tok in zip(raw_tokens, masked_tokens):
            if len(raw_tok) != len(masked_tok):
                return False
            if "*" not in masked_tok:
                if raw_tok != masked_tok:
                    return False
                continue
            raw_parts = raw_tok.split("/")
            masked_parts = masked_tok.split("/")
            if len(raw_parts) != len(masked_parts):
                return False
            for raw_part, masked_part in zip(raw_parts, masked_parts):
                if len(raw_part) != len(masked_part):
                    return False
                if "*" not in masked_part:
                    if raw_part != masked_part:
                        return False
                    continue
                core_raw = raw_part.strip(EDGE_PUNCT)
                core_masked = masked_part.strip(EDGE_PUNCT)
                if (len(core_raw) < 4
                        or core_raw not in PROFANE_WORDS
                        or len(core_raw) != len(core_masked)
                        or core_masked[0] != core_raw[0]
                        or core_masked[-1] != core_raw[-1]
                        or any(ch != "*" for ch in core_masked[1:-1])):
                    return False
                # Surrounding punctuation must still match identically.
                if raw_part.replace(core_raw, "") != masked_part.replace(core_masked, ""):
                    return False
                stars += len(core_masked) - 2
        return stars >= 2

    return fits(left, right) or fits(right, left)


def purchase_masked_title_match(name: str | None, title: str | None) -> bool:
    """True when a normalized purchase title masks letters of a normalized play title."""
    if not name or not title:
        return False
    return (
        "**" in name
        and "*" not in title
        and len(name) == len(title)
        and all(x == y or (x == "*" and y.isalpha()) for x, y in zip(name, title))
        and any("*" not in word and word.isalpha() for word in name.split())
    )


def trailing_qual(title_key: str | None) -> str | None:
    """Return stacked trailing (...)/[...] qualifiers, or None if absent."""
    if not title_key:
        return None
    match = _TRAILING_QUAL_RE.search(title_key)
    return match.group(0) if match else None


def strip_trailing_qual(title_key: str | None) -> str:
    """Strip stacked trailing (...)/[...] qualifiers."""
    if not title_key:
        return ""
    return _TRAILING_QUAL_RE.sub("", title_key).strip()


def strip_single_trailing_qual(title_key: str | None) -> str | None:
    """Strip one space-separated non-empty trailing (...)/[...] group, or return None."""
    if not title_key:
        return None
    match = _SINGLE_TRAILING_QUAL_RE.search(title_key)
    if not match or match.start() == 0:
        return None
    return title_key[:match.start()]


def has_master_conflict(album_key: str | None, title_key: str | None) -> bool:
    """True when album (after stripping edition version phrases) or title marks alternate audio."""
    return bool(
        _ALTERNATE_AUDIO_RE.search(_EDITION_VERSION_RE.sub("", album_key or ""))
        or _ALTERNATE_AUDIO_RE.search(title_key or "")
    )


def has_version_album_marker(album_key: str | None) -> bool:
    return bool(_VERSION_ALBUM_RE.search(album_key or ""))


def is_edition_album_label(album_key: str | None) -> bool:
    # Permit an album's own branding in a trailing "(… Version)" only.
    # A different artist's version or an audio qualifier remains a veto.
    label = _EDITION_VERSION_RE.sub("", album_key or "")
    suffix = re.fullmatch(r"(.+) \(([\w ]+) version\)", label)
    if suffix and set(suffix[2].split()) <= set(re.findall(r"\w+", suffix[1])):
        label = suffix[1]
    return not _ALTERNATE_AUDIO_RE.search(label)


def related_albums(left: str, right: str) -> bool:
    short, long = sorted((left, right), key=len)
    base = album_base(short)
    return bool(base) and (
        album_base(long) == base
        or long.startswith(tuple(short + sep for sep in (" - ", " – ", " — ", ": ")))
    )


def has_audio_variant_risk(text: str | None) -> bool:
    return bool(_AUDIO_VERSION_RISK_RE.search(text or ""))


def extract_edition(album: str | None) -> str | None:
    if not album:
        return None
    match = _ALBUM_EDITION_RE.search(album)
    return match.group(0) if match else None


def extract_version_label(title: str | None) -> str | None:
    if not title:
        return None
    match = _VERSION_SUFFIX_RE.search(title)
    return match.group(1) if match else None


def strip_version_suffix(title_key: str | None) -> str:
    return _VERSION_SUFFIX_RE.sub("", title_key or "")


def is_compatible_shadow(
    shadow_dur: int | None,
    target_dur: int | None,
    *,
    shadow_artist: str | None,
    target_artist: str | None,
    shadow_title: str | None = None,
    target_title: str | None = None,
    shadow_explicit: bool | None = None,
    target_explicit: bool | None = None,
    tolerance_ms: int = DURATION_TOLERANCE_MS,
) -> bool:
    """True when a conflicting shadow row agrees on duration and present metadata."""
    if shadow_dur is None or target_dur is None:
        return False
    if abs(shadow_dur - target_dur) > tolerance_ms:
        return False
    if shadow_artist is not None and shadow_artist != target_artist:
        return False
    if shadow_title is not None and shadow_title != target_title:
        return False
    if (
        shadow_explicit is not None
        and target_explicit is not None
        and shadow_explicit != target_explicit
    ):
        return False
    return True


__all__ = [
    "DURATION_TOLERANCE_MS",
    "DRIFT_TOLERANCE_MS",
    "PROFANE_WORDS",
    "EDGE_PUNCT",
    "normalize_text",
    "normalize_isrc",
    "normalize_album",
    "album_base",
    "artist_set_tokens",
    "artist_set_key",
    "artists_same_set",
    "artists_formatting_equivalent",
    "titles_formatting_equivalent",
    "albums_formatting_equivalent",
    "masked_title_match",
    "purchase_masked_title_match",
    "trailing_qual",
    "strip_trailing_qual",
    "strip_single_trailing_qual",
    "has_master_conflict",
    "has_version_album_marker",
    "is_edition_album_label",
    "related_albums",
    "has_audio_variant_risk",
    "extract_edition",
    "extract_version_label",
    "strip_version_suffix",
    "is_compatible_shadow",
]
