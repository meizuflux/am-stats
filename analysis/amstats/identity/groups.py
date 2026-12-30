"""Build release tracks first. Recording equivalence never changes a release."""
import re
from collections import defaultdict
from itertools import combinations
from types import SimpleNamespace

from amstats.identity.recording_identity import DURATION_TOLERANCE_MS, _album_base, normalize_album, normalize_isrc
from amstats.ingestion.library import normalize_text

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


def _multi_artist_canonical_tokens(value: str | None) -> tuple[str, ...] | None:
    """Return sorted tokens only for unambiguous multi-artist credits (>=2 distinct tokens)."""
    tokens = tuple(
        token
        for part in _MULTI_ARTIST_SEP_RE.split(value or "")
        if (token := normalize_text(part))
    )
    if len(tokens) < 2 or len(set(tokens)) < 2:
        return None
    return tuple(sorted(tokens))


def _artists_same_set(left: str | None, right: str | None) -> bool:
    """Exact normalized match, or identical sorted multi-artist token set."""
    nl, nr = normalize_text(left or ""), normalize_text(right or "")
    if not nl or not nr:
        return False
    if nl == nr:
        return True
    tl = _multi_artist_canonical_tokens(left)
    tr = _multi_artist_canonical_tokens(right)
    return tl is not None and tl == tr


def _strip_feature_qualifiers(value: str) -> str:
    return normalize_text(_FEATURE_QUALIFIER_RE.sub("", value or ""))


def _artist_credit_tokens(value: str) -> tuple[str, ...]:
    return tuple(
        token
        for part in _ARTIST_SPLIT_RE.split(value or "")
        if (token := normalize_text(part))
    )


def _titles_formatting_equivalent(
    left: object, right: object
) -> bool:
    if not left.n_title or not right.n_title:
        return True
    if left.n_title == right.n_title:
        return True
    base_left = _strip_feature_qualifiers(left.title)
    base_right = _strip_feature_qualifiers(right.title)
    return bool(base_left) and base_left == base_right


def _artists_formatting_equivalent(
    left: object, right: object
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
    left: object, right: object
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
    base_left = _album_base(left.album)
    base_right = _album_base(right.album)
    return bool(base_left) and base_left == base_right


from amstats.storage.duckdb_bulk import insert_rows

EDITION = re.compile(r"\b(deluxe|expanded|anniversary|reissue|remaster(?:ed)?|single|bonus|edition)\b", re.I)
VERSION_ALBUM = re.compile(
    r"\b(live|remix|edit|remaster(?:ed)?|acoustic|instrumental|demo|clean|explicit|mono|stereo)\b", re.I)
VERSION = re.compile(r"\s*[(\[]([^()\[\]]*(?:live|remix|edit|remaster|acoustic|instrumental|version|demo)[^()\[\]]*)[)\]]$", re.I)


def rows(db, sql):
    result = db.execute(sql)
    keys = [c[0] for c in result.description]
    return [SimpleNamespace(**dict(zip(keys, row))) for row in result.fetchall()]


def only(values):
    return next(iter(values)) if len(values) == 1 else None


def compatible(group, *, release, order_insensitive_artist=False):
    fields = ["title_key", "explicit_flag"]
    if not order_insensitive_artist:
        fields.append("artist_key")
    albums = {x.album_key for x in group if x.album_key}
    if len(albums) > 1 and any(VERSION_ALBUM.search(album) for album in albums):
        return False
    if release:
        fields.extend(("album_key", "disc_no", "track_no", "release_date"))
        if len({normalize_text(x.album_artist) for x in group if x.album_artist}) > 1:
            return False
    if any(len({getattr(x, k) for x in group if getattr(x, k) is not None}) > 1 for k in fields):
        return False
    if order_insensitive_artist:
        artists = [x.artist or x.artist_key for x in group if x.artist or x.artist_key]
        if artists and any(not _artists_same_set(artists[0], other) for other in artists[1:]):
            return False
    lengths = [x.duration_ms for x in group if x.duration_ms is not None]
    return not lengths or max(lengths) - min(lengths) <= DURATION_TOLERANCE_MS


def evidence(stage, subject, field, ref, rule, origin, selected=True, external_id="", direction=None):
    stage.add("field_evidence", row_id=subject, field_name=field, evidence_row=ref,
              rule_code=rule, direction=direction or ("supports" if selected else "conflicts"),
              selected=selected, origin=origin, external_id=external_id)


def release_groups(tracks, ids):
    """Quarantine a whole connected component if one typed alias bridges conflicts."""
    parents = {rid: rid for rid in tracks}

    def root(key):
        while key != parents[key]:
            parents[key] = parents[parents[key]]
            key = parents[key]
        return key

    for members in ids.values():
        if members:
            first = min(members)
            for member in members:
                a, b = root(first), root(member)
                parents[max(a,b)] = min(a,b)
    components = defaultdict(list)
    for rid in tracks:
        components[root(rid)].append(tracks[rid])
    targets = {}
    for group in components.values():
        complete = all(x.title_key and x.artist_key and x.album_key for x in group)
        if complete and compatible(group, release=True):
            for row in group:
                targets[row.row_id] = root(row.row_id)
            continue
        # If an unpurchased alias poisoned a component, still merge identical
        # purchased release copies without pulling in the conflicting shadow row.
        sub_parents = {x.row_id: x.row_id for x in group}

        def sub_root(key):
            while key != sub_parents[key]:
                sub_parents[key] = sub_parents[sub_parents[key]]
                key = sub_parents[key]
            return key

        for (namespace, _), members in ids.items():
            if namespace != "purchased":
                continue
            in_group = [member for member in members if member in sub_parents]
            if len(in_group) > 1:
                first = min(in_group)
                for member in in_group:
                    a, b = sub_root(first), sub_root(member)
                    sub_parents[max(a, b)] = min(a, b)
        subgroups = defaultdict(list)
        for row in group:
            subgroups[sub_root(row.row_id)].append(row)
        for subgroup in subgroups.values():
            sub_complete = all(x.title_key and x.artist_key and x.album_key for x in subgroup)
            sub_merge = len(subgroup) > 1 and sub_complete and compatible(subgroup, release=True)
            for row in subgroup:
                targets[row.row_id] = sub_root(row.row_id) if sub_merge else row.row_id
    return targets


def import_formatting_equivalent(imp, track):
    """True when an import row differs from a clean track only in Spotify-style formatting or 1-day date skew."""
    if (imp.duration_ms is not None and track.duration_ms is not None
            and abs(imp.duration_ms - track.duration_ms) > DURATION_TOLERANCE_MS):
        return False
    if (imp.explicit_flag is not None and track.explicit_flag is not None
            and imp.explicit_flag != track.explicit_flag):
        return False
    if (imp.disc_no is not None and track.disc_no is not None
            and imp.disc_no != track.disc_no):
        return False
    if (imp.track_no is not None and track.track_no is not None
            and imp.track_no != track.track_no):
        return False
    if (imp.release_date is not None and track.release_date is not None
            and abs((imp.release_date - track.release_date).days) > 1):
        return False
    imp_view = SimpleNamespace(
        title=imp.title, artist=imp.artist, album=imp.album,
        n_title=imp.title_key, n_artist=imp.artist_key, n_album=imp.album_key,
    )
    track_view = SimpleNamespace(
        title=track.title, artist=track.artist, album=track.album,
        n_title=track.title_key, n_artist=track.artist_key, n_album=track.album_key,
    )
    if not _titles_formatting_equivalent(track_view, imp_view):
        return False
    if not _artists_formatting_equivalent(track_view, imp_view):
        return False
    if not _albums_formatting_equivalent(track_view, imp_view):
        return False
    if imp.album_artist and track.album_artist:
        imp_aa = SimpleNamespace(artist=imp.album_artist, n_artist=normalize_text(imp.album_artist))
        track_aa = SimpleNamespace(artist=track.album_artist, n_artist=normalize_text(track.album_artist))
        if not _artists_formatting_equivalent(track_aa, imp_aa):
            return False
    return True


def entities(stage, items, tracks):
    artist_ids, album_ids, credits = defaultdict(set), defaultdict(set), defaultdict(set)
    album_compilations = defaultdict(set)
    album_tracks = defaultdict(list)
    for row in tracks.values():
        if row.album_key:
            credits[row.album_key].add(normalize_text(row.album_artist or row.artist))
            album_compilations[row.album_key].add(row.compilation)
    for row in items:
        rid = row.row_id
        if row.item_kind == "artist" and row.artist_key:
            artist_ids[row.artist_key].add(rid)
            stage.add("artists", artist_id=rid, source_row=rid, catalog_artist_id=row.catalog_ref,
                      name=row.artist, name_key=row.artist_key)
            evidence(stage, rid, "artist_id", rid, "library_artist", "artists")
        if row.item_kind == "album" and row.album_key:
            album_ids[row.album_key].add(rid)
    for row in tracks.values():
        rid = row.row_id
        row.artist_id = only(artist_ids[row.artist_key])
        row.album_id = None
        if row.artist:
            stage.add("track_artists", track_id=rid, credit_no=1, artist_id=row.artist_id,
                      credited_as=row.artist, credit_role="primary")
            evidence(stage, rid, "credit", rid, "original_artist", "tracks")
        if row.artist_id:
            evidence(stage, rid, "artist_id", row.artist_id, "unique_library_credit", "artists")
        if row.genre:
            evidence(stage, rid, "genre", rid, "original_genre", "tracks")
        is_compilation = album_compilations.get(row.album_key) == {True}
        if only(credits[row.album_key]) or is_compilation:
            row.album_id = only(album_ids[row.album_key])
        if row.album_id:
            album_tracks[row.album_id].append(row)
            evidence(stage, rid, "album_id", row.album_id, "unique_release_and_credit", "albums")
    for row in items:
        if row.item_kind == "album" and row.album_key:
            rid = row.row_id
            members = album_tracks.get(rid, ())
            years = {x.release_year for x in members if x.release_year is not None}
            dates = {x.release_date for x in members if x.release_date is not None}
            comps = {x.compilation for x in members if x.compilation is not None}
            year = row.release_year if row.release_year is not None else only(years)
            rel_date = row.release_date if row.release_date is not None else only(dates)
            comp = row.compilation if row.compilation is not None else only(comps)
            edition = EDITION.search(row.album)
            stage.add("albums", album_id=rid, source_row=rid, catalog_album_id=row.catalog_ref,
                      title=row.album, title_key=row.album_key, edition=edition[0] if edition else None,
                      release_year=year, release_date=rel_date, compilation=comp)
            evidence(stage, rid, "album_id", rid, "library_album", "albums")
    album_credits = {}
    for row in tracks.values():
        if row.album_id and row.album_artist:
            album_credits.setdefault(row.album_id, row)
    for album_id, row in album_credits.items():
        artist = only(artist_ids[normalize_text(row.album_artist)])
        stage.add("album_artists", album_id=album_id, credit_no=1, artist_id=artist,
                  credited_as=row.album_artist, credit_role="album")
        evidence(stage, album_id, "album_credit", row.row_id, "original_album_artist", "tracks")
        if artist:
            evidence(stage, album_id, "artist_id", artist, "unique_album_credit", "artists")


def edition_reason(a, b):
    if a.album_key == b.album_key:
        return "same_release_label"
    left_album, right_album = sorted((a.album_key or "", b.album_key or ""))
    match = EDITION.search(left_album + " " + right_album)
    return match[0].lower() if match else "different_release"


_ALTERNATE_AUDIO = re.compile(
    r"\b(?:live|remix(?:es)?|edit|remaster(?:ed)?|acoustic|instrumental|demo|clean|explicit|"
    r"mono|stereo|version|karaoke|unplugged|sped up|slowed|re-recorded|mix)\b", re.I)


_EDITION_VERSION = re.compile(
    r"\b(?:deluxe|expanded|extended|anniversary|bonus|special|standard|digital|international|platinum)"
    r" (?:edition |album )?version\b", re.I)

def _version_marker(row):
    return (_ALTERNATE_AUDIO.search(_EDITION_VERSION.sub("", row.album_key or ""))
            or _ALTERNATE_AUDIO.search(row.title_key or ""))


def _edition_label(album):
    # Permit an album's own branding in a trailing "(… Version)" only.
    # A different artist's version or an audio qualifier remains a veto.
    label = _EDITION_VERSION.sub("", album)
    suffix = re.fullmatch(r"(.+) \(([\w ]+) version\)", label)
    if suffix and set(suffix[2].split()) <= set(re.findall(r"\w+", suffix[1])):
        label = suffix[1]
    return not _ALTERNATE_AUDIO.search(label)


def _related_albums(left, right):
    short, long = sorted((left, right), key=len)
    base = _album_base(short)
    return bool(base) and (_album_base(long) == base or
                           long.startswith(tuple(short + sep for sep in (" - ", " – ", " — ", ": "))))


def _edition_pairs(tracks):
    """Compare releases by album artist and shared positions, without transitive links."""
    releases = defaultdict(dict)
    by_signature = defaultdict(list)
    for tid, row in tracks.items():
        artist = normalize_text(row.album_artist)
        if not (artist and row.album_key and row.disc_no and row.track_no
                and _edition_label(row.album_key)) or row.compilation:
            continue
        release = artist, row.album_key
        slot = row.disc_no, row.track_no
        positions = releases[release]
        # Two distinct catalog placements at one position cannot vote twice.
        positions[slot] = None if slot in positions else tid

    for (artist, album), positions in releases.items():
        for slot, tid in positions.items():
            if tid is None:
                continue
            row = tracks[tid]
            if (row.artist_key and row.title_key and row.duration_ms and row.duration_ms > 0
                    and not _ALTERNATE_AUDIO.search(row.title_key)):
                by_signature[artist, slot, row.artist_key, row.title_key, row.duration_ms].append(
                    (album, tid))

    matches = defaultdict(list)
    for (artist, *_), copies in by_signature.items():
        for (left, a), (right, b) in combinations(sorted(copies), 2):
            if tracks[a].explicit_flag is not None and tracks[b].explicit_flag is not None:
                if tracks[a].explicit_flag != tracks[b].explicit_flag:
                    continue
            matches[artist, left, right].append((min(a, b), max(a, b)))

    accepted = set()
    for (artist, left, right), pairs in matches.items():
        if len(pairs) < 3 or not _related_albums(left, right):
            continue
        shared = releases[artist, left].keys() & releases[artist, right].keys()
        if len(pairs) * 5 >= len(shared) * 4:
            accepted.update(pairs)
    return accepted


def _review_reason(a, b, delta, excluded, confirmed):
    if a.album_key and a.album_key == b.album_key:
        return "same_album_unverified"
    if a.row_id in confirmed or b.row_id in confirmed:
        return "separate_isrc_evidence"
    if a.explicit_flag != b.explicit_flag:
        return "incomplete_explicit_flag"
    if not a.album_key or not b.album_key:
        return "missing_album"
    if _version_marker(a) or _version_marker(b):
        return "version_marker"
    if a.row_id in excluded or b.row_id in excluded:
        return "disputed_identifier"
    if delta:
        return "duration_difference"
    return "group_evidence"


def _same_release_positions(rows):
    """Require one complete disc/track position per release and one album artist."""
    positions = {}
    artists = []
    for row in rows:
        if not row.disc_no or not row.track_no or not row.album_key:
            return False
        slot = row.disc_no, row.track_no
        if positions.setdefault(row.album_key, slot) != slot:
            return False
        artist = normalize_text(row.album_artist)
        if not artist:
            return False
        artists.append(row.album_artist)
    return bool(artists) and all(_artists_same_set(artists[0], other) for other in artists[1:])


def _credit_groups(tracks, placements, excluded):
    editions = _edition_pairs(tracks)
    buckets = defaultdict(list)
    slots = defaultdict(list)
    for tid, row in tracks.items():
        if tid in excluded or not (row.artist_key and row.title_key and row.album_key
                                   and row.duration_ms and row.duration_ms > 0):
            continue
        buckets[row.artist_key, row.title_key, row.duration_ms].append(tid)
        canon_artist = _multi_artist_canonical_tokens(row.artist) or (row.artist_key,)
        slots[canon_artist, row.title_key, row.album_key, row.disc_no, row.track_no].append(tid)

    assigned = set()
    for members in buckets.values():
        if len(members) < 2:
            continue
        repeated = len({tracks[k].album_key for k in members}) != len(members)
        aliases = [x for tid in members for x in placements[tid]]
        if (not compatible(aliases, release=False)
                or any(x.duration_ms != tracks[tid].duration_ms or x.isrc
                       for tid in members for x in placements[tid])):
            continue
        aligned = all(pair in editions for pair in combinations(sorted(members), 2))
        if aligned:
            rule = "aligned_album_editions"
        elif (not any(_version_marker(x) for x in aliases)
              and len({x.explicit_flag for x in aliases}) == 1):
            if repeated and not _same_release_positions(aliases):
                # Allow distinct-album exact-duration peers alongside a verified
                # same-album shared_release_position subset when every repeated
                # album independently passes _same_release_positions().
                by_album = defaultdict(list)
                for tid in members:
                    by_album[tracks[tid].album_key].append(tid)
                repeated_albums = {alb for alb, tids in by_album.items() if len(tids) > 1}
                if not repeated_albums or not all(
                    _same_release_positions([x for tid in by_album[alb] for x in placements[tid]])
                    for alb in repeated_albums
                ):
                    continue
                rule = {
                    tid: ("shared_release_position" if tracks[tid].album_key in repeated_albums
                          else "exact_credit_duration")
                    for tid in members
                }
            else:
                rule = "shared_release_position" if repeated else "exact_credit_duration"
        else:
            continue
        assigned.update(members)
        yield members, rule

    # Allow encoding differences within one release only. Never chain a
    # near match onto an exact group or pick one of its placements for playback.
    for members in slots.values():
        if len(members) < 2 or not assigned.isdisjoint(members):
            continue
        aliases = [x for tid in members for x in placements[tid]]
        if (_same_release_positions(aliases)
                and compatible(aliases, release=False, order_insensitive_artist=True)
                and len({x.explicit_flag for x in aliases}) == 1
                and all(x.duration_ms and x.duration_ms > 0 and not x.isrc
                        and not _version_marker(x) for x in aliases)):
            yield members, "shared_release_position"


def _library_recordings(stage, tracks, placements, excluded, confirmed, service_codes, origins=None):
    automatic = {}
    # Only independently corroborated multi-track groups are already assigned.
    for members, rule in _credit_groups(tracks, placements, excluded | confirmed.keys()):
        if len({code for tid in members for code in service_codes[tid]}) > 1:
            continue
        key = min(members)
        first = tracks[key]
        stage.add("recordings", recording_id=key, title=min(tracks[k].title for k in members),
                  title_key=first.title_key, duration_ms=min(tracks[k].duration_ms for k in members),
                  isrc=None)
        for tid in members:
            member_rule = rule[tid] if isinstance(rule, dict) else rule
            confirmed[tid] = key
            automatic[tid] = member_rule
            for peer in members:
                if peer != tid:
                    origin = origins.get(peer, "tracks") if origins else "tracks"
                    evidence(stage, tid, "recording_id", peer, member_rule, origin)
    return automatic


def recordings(stage, tracks, corroboration, observations, placements, excluded, service_codes, origins=None):
    """A code observed on only one release cannot decide a metadata match."""
    codes = defaultdict(set)
    singletons = {}
    confirmed = {}
    collision = set()
    for tid, refs in corroboration.items():
        for ref in refs:
            if code := normalize_isrc(ref.isrc):
                codes[code].add(tid)
    for code, members in sorted(codes.items()):
        group = [tracks[k] for k in sorted(members)]
        all_rows = [row for tid in members for row in placements[tid]] + observations[code]
        if (not compatible(all_rows, release=False)
                or any(len({normalize_isrc(r.isrc) for r in corroboration[k] if normalize_isrc(r.isrc)}) != 1
                       for k in members)
                or any(not x.duration_ms or not x.artist_key or not x.title_key for x in all_rows)):
            collision.update(members)
            continue
        first = group[0]
        if len(group) == 1:
            singletons[first.row_id] = code
            continue
        display = min(group, key=lambda x: (x.title or "", x.duration_ms, x.album_key or "", x.row_id))
        stage.add("recordings", recording_id=first.row_id, title=display.title, title_key=display.title_key,
                  isrc=code, duration_ms=display.duration_ms)
        for k in members:
            confirmed[k] = first.row_id
    automatic = _library_recordings(stage, tracks, placements, excluded | collision,
                                    confirmed, service_codes, origins)
    for tid, code in singletons.items():
        if tid in automatic:
            continue
        row = tracks[tid]
        stage.add("recordings", recording_id=tid, title=row.title, title_key=row.title_key,
                  isrc=code, duration_ms=row.duration_ms)
        confirmed[tid] = tid
    for tid, refs in corroboration.items():
        for ref in refs:
            if normalize_isrc(ref.isrc):
                if tid in automatic:
                    evidence(stage, tid, "isrc", ref.row_id, "import_release_isrc", "imports")
                    continue
                evidence(stage, tid, "recording_id", ref.row_id, "isrc_release_check",
                         "imports", tid in confirmed)

    isrc_members = confirmed.keys() - automatic.keys()
    buckets = defaultdict(set)
    for tid, row in tracks.items():
        if row.title_key and row.artist_key:
            buckets["labels", row.artist_key, VERSION.sub("", row.title_key)].add(tid)
    for code, members in codes.items():
        buckets["isrc", code].update(members)
    for tid, rec_id in confirmed.items():
        buckets["confirmed", rec_id].add(tid)
    pairs = {pair for bucket in buckets.values() for pair in combinations(sorted(bucket), 2)}
    probable = set()
    for left, right in sorted(pairs):
        a, b = tracks[left], tracks[right]
        delta = abs(a.duration_ms - b.duration_ms) if a.duration_ms and b.duration_ms else None
        if left in confirmed and confirmed[left] == confirmed.get(right):
            status = "confirmed"
            reason = automatic.get(left) or automatic.get(right) or "corroborated_isrc"
        elif not compatible([a,b], release=False):
            status, reason = "rejected", "metadata_conflict"
        elif left in collision or right in collision:
            status, reason = "ambiguous", "group_conflict"
        elif left in confirmed and right in confirmed and left not in automatic and right not in automatic:
            status, reason = "rejected", "different_isrc"
        elif delta is not None:
            status, reason = "probable", _review_reason(a, b, delta, excluded, isrc_members)
            probable.update((left,right))
        else:
            status, reason = "ambiguous", "missing_duration"
        stage.add("duplicate_candidates", left_track=left, right_track=right, status=status,
                  reason=reason + ":" + edition_reason(a,b), duration_delta_ms=delta)
    for tid, row in tracks.items():
        status, reason = "unresolved", "insufficient_evidence"
        if tid in confirmed:
            status = "confirmed"
            reason = automatic.get(tid, "corroborated_isrc")
        elif tid in collision:
            status, reason = "ambiguous", "group_conflict"
        elif tid in probable:
            status, reason = "probable", "labels_duration"
        version = VERSION.search(row.title or "")
        stage.add("tracks", track_id=tid, source_row=tid, album_id=row.album_id,
                  recording_id=confirmed.get(tid), title=row.title, title_key=row.title_key,
                  version_label=version[1] if version else None, genre=row.genre, disc_no=row.disc_no,
                  track_no=row.track_no, duration_ms=row.duration_ms, explicit_flag=row.explicit_flag,
                  recording_status=status, recording_reason=reason)

def prepare_catalog(stage):
    db = stage.db
    items = rows(db, """SELECT o.*, i.item_kind, i.library_ref, i.catalog_ref, i.match_state,
        i.library_state, i.matched_id_count, i.release_year, i.compilation FROM st_library_items i
        JOIN st_observations o USING(row_id) ORDER BY row_id""")
    library = {x.row_id:x for x in items if x.item_kind == "track"}
    ids = defaultdict(set)
    matched = {}
    service_refs = defaultdict(set)
    for rid, namespace, ref in db.execute("""
            SELECT row_id, namespace, external_id FROM st_track_identifiers
            JOIN st_library_items USING(row_id)""").fetchall():
        if rid in library:
            ids[namespace,ref].add(rid)
        if namespace == "service_matched":
            matched[rid] = ref
            service_refs[ref].add(rid)
    targets = release_groups(library, ids)
    tracks = {k:library[k] for k in sorted(set(targets.values()))}
    aliases = {key:{targets[r] for r in values} for key,values in ids.items()}
    excluded = {tid for tids in aliases.values() if len(tids) > 1 for tid in tids}
    service = defaultdict(set)
    service_codes = defaultdict(set)
    for (namespace, ref), tids in aliases.items():
        if namespace in ("apple_music", "purchased") and ref in service_refs:
            for tid in tids:
                service[tid].update(service_refs[ref])
    checked = defaultdict(set)
    placements = defaultdict(list)
    for rid, tid in targets.items():
        placements[tid].append(library[rid])
        evidence(stage, rid, "track_id", tid, "library_placement", "tracks")
    itunes_by_id = {
        row.catalog_id: row
        for row in rows(db, "SELECT * FROM ev_itunes_by_id")
    }
    if itunes_by_id:
        # Enrich saved library placements from unambiguous offline US iTunes entries
        # in the unified evidence index. Explicitness conflicts veto grouping;
        # release-specific fields require title, artist, and album agreement.
        track_flags = defaultdict(set)
        track_flag_evidence = defaultdict(list)
        track_release_fields = defaultdict(lambda: defaultdict(set))
        track_release_evidence = defaultdict(lambda: defaultdict(list))
        for (namespace, ref), tids in aliases.items():
            if namespace not in ("apple_music", "purchased") or ref not in itunes_by_id:
                continue
            info = itunes_by_id[ref]
            for tid in tids:
                if info.explicit_conflict:
                    excluded.add(tid)
                elif info.explicit_flag is not None:
                    track_flags[tid].add(info.explicit_flag)
                    track_flag_evidence[tid].append(info.evidence_row)
                tr = tracks[tid]
                if (info.title_key == tr.title_key
                        and info.artist_key == tr.artist_key
                        and info.album_key is not None
                        and info.album_key == tr.album_key):
                    for field in ("disc_no", "track_no", "release_date"):
                        val = getattr(info, field)
                        if val is not None:
                            track_release_fields[tid][field].add(val)
                            track_release_evidence[tid][field].append(info.evidence_row)
        for tid, flags in track_flags.items():
            if len(flags) > 1 or (tracks[tid].explicit_flag is not None
                                  and tracks[tid].explicit_flag not in flags):
                excluded.add(tid)
            elif len(flags) == 1:
                flag = next(iter(flags))
                if any(x.explicit_flag not in (None, flag) for x in placements[tid]):
                    excluded.add(tid)
                    continue
                had_value = tracks[tid].explicit_flag is not None
                for x in placements[tid]:
                    x.explicit_flag = flag
                if not had_value:
                    for ev_row in dict.fromkeys(track_flag_evidence[tid]):
                        evidence(stage, tid, "explicit_flag", ev_row,
                                 "catalog_enrichment", "itunes_lookup_us")
        for tid, field_vals in track_release_fields.items():
            for field, vals in field_vals.items():
                if len(vals) != 1 or getattr(tracks[tid], field) is not None:
                    continue
                value = next(iter(vals))
                if any(getattr(x, field) not in (None, value) for x in placements[tid]):
                    continue
                for x in placements[tid]:
                    setattr(x, field, value)
                for ev_row in dict.fromkeys(track_release_evidence[tid][field]):
                    evidence(stage, tid, field, ev_row,
                             "catalog_enrichment", "itunes_lookup_us")
    entities(stage, items, tracks)
    corroboration, observations = defaultdict(list), defaultdict(list)
    for row in items:
        if row.item_kind != "import_track":
            continue
        rid = row.row_id
        if (row.library_state != "ADDED" or row.match_state != "MATCHED_BY_SERVICE"
                or row.matched_id_count != 1 or rid not in matched):
            continue
        if code := normalize_isrc(row.isrc):
            observations[code].append(row)
        tid = only(aliases.get(("apple_music", matched[rid]), set()))
        if not tid:
            # If an unpurchased shadow poisoned apple_music, allow purchased only
            # when every conflicting row is unpurchased, within duration tolerance,
            # and compatible on non-null artist/title.
            cand_tid = only(aliases.get(("purchased", matched[rid]), set()))
            if cand_tid is not None and tracks[cand_tid].duration_ms is not None:
                cand = tracks[cand_tid]
                shadow_rows = [
                    library[r] for r in ids.get(("apple_music", matched[rid]), set())
                    if targets[r] != cand_tid
                ]
                purchased_rows = {
                    r for (ns, _), members in ids.items() if ns == "purchased" for r in members
                }
                if shadow_rows and all(
                    sr.row_id not in purchased_rows
                    and sr.duration_ms is not None
                    and abs(sr.duration_ms - cand.duration_ms) <= DURATION_TOLERANCE_MS
                    and (sr.artist_key is None or sr.artist_key == cand.artist_key)
                    and (sr.title_key is None or sr.title_key == cand.title_key)
                    for sr in shadow_rows
                ):
                    tid = cand_tid
        local = aliases.get(("library", row.library_ref), set())
        if not tid:
            continue
        if (row.library_ref and local != {tid}) or not row.album_key or not row.artist_key or not row.title_key or not tracks[tid].album_key or not tracks[tid].artist_key or not tracks[tid].title_key:
            evidence(stage, rid, "track_id", tid, "import_conflict", "tracks", False)
            continue
        exact = compatible([row, tracks[tid]], release=True)
        formatting = not exact and import_formatting_equivalent(row, tracks[tid])
        if code and row.duration_ms and (exact or formatting):
            checked[tid].add(rid)
            service_codes[tid].add(code)
        if not exact:
            if formatting:
                # Keep the formatting-equivalent import in observations[code]
                # only for global ISRC collision checks; never let it confirm
                # a recording key or masquerade as an exact import_conflict.
                evidence(stage, tid, "recording_id", rid, "import_formatting_equivalent",
                         "imports", False, direction="missing")
            else:
                evidence(stage, rid, "track_id", tid, "import_conflict", "tracks", False)
            continue
        targets[rid] = tid
        corroboration[tid].append(row)
        evidence(stage, rid, "track_id", tid, "service_release", "tracks")
    excluded.update(tid for tid, refs in service.items() if refs != checked[tid])
    for table in list(stage.batches):
        stage.flush(table)
    db.execute("""
        CREATE TEMP TABLE placements(row_id BIGINT, track_id BIGINT);
        CREATE TEMP TABLE aliases(namespace VARCHAR, external_id VARCHAR, track_id BIGINT)
    """)
    insert_rows(db, "placements", targets.items())
    insert_rows(db, "aliases", ((ns, ref, only(tids)) for (ns,ref),tids in aliases.items()))
    db.execute("""
        UPDATE st_library_items i SET track_id=p.track_id FROM placements p WHERE i.row_id=p.row_id;
        UPDATE st_library_items i SET artist_id=a.artist_id FROM st_artists a WHERE i.row_id=a.source_row;
        UPDATE st_library_items i SET album_id=a.album_id FROM st_albums a WHERE i.row_id=a.source_row;
        UPDATE st_track_identifiers i SET track_id=p.track_id, match_status='confirmed',
            reason='placement' FROM placements p WHERE i.row_id=p.row_id;
        UPDATE st_track_identifiers i SET track_id=NULL, match_status='ambiguous', reason='identifier_conflict'
            FROM aliases a WHERE i.namespace=a.namespace AND i.external_id=a.external_id AND a.track_id IS NULL;
        CREATE TEMP TABLE conflicting_ids AS
          SELECT namespace,external_id FROM st_track_identifiers
          GROUP BY namespace,external_id HAVING count(DISTINCT track_id)>1;
        UPDATE st_track_identifiers i SET track_id=NULL, match_status='ambiguous', reason='identifier_conflict'
          FROM conflicting_ids c WHERE i.namespace=c.namespace AND i.external_id=c.external_id;
        UPDATE st_track_identifiers SET reason='no_verified_alias' WHERE reason='pending';
    """)
    origins = {tid: "tracks" for tid in tracks}
    return SimpleNamespace(
        tracks=tracks,
        corroboration=corroboration,
        observations=observations,
        placements=placements,
        excluded=excluded,
        service_codes=service_codes,
        origins=origins,
    )


def reconcile_recordings(stage, state):
    recordings(
        stage,
        state.tracks,
        state.corroboration,
        state.observations,
        state.placements,
        state.excluded,
        state.service_codes,
        state.origins,
    )
    for table in list(stage.batches):
        stage.flush(table)


def resolve_catalog(stage):
    state = prepare_catalog(stage)
    reconcile_recordings(stage, state)
    return state
