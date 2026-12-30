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


def compatible(group, *, release):
    fields = ["title_key", "artist_key", "explicit_flag"]
    albums = {x.album_key for x in group if x.album_key}
    if len(albums) > 1 and any(VERSION_ALBUM.search(album) for album in albums):
        return False
    if release:
        fields.extend(("album_key", "disc_no", "track_no", "release_date"))
        if len({normalize_text(x.album_artist) for x in group if x.album_artist}) > 1:
            return False
    if any(len({getattr(x, k) for x in group if getattr(x, k) is not None}) > 1 for k in fields):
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


def recordings(stage, tracks, corroboration, observations, placements):
    """An import must independently corroborate each placement, including its album."""
    codes = defaultdict(set)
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
        display = min(group, key=lambda x: (x.title or "", x.duration_ms, x.album_key or "", x.row_id))
        stage.add("recordings", recording_id=first.row_id, title=display.title, title_key=display.title_key,
                  isrc=code, duration_ms=display.duration_ms)
        for k in members:
            confirmed[k] = first.row_id
    for tid, refs in corroboration.items():
        for ref in refs:
            if normalize_isrc(ref.isrc):
                evidence(stage, tid, "recording_id", ref.row_id, "isrc_release_check",
                         "imports", tid in confirmed)

    buckets = defaultdict(set)
    for tid, row in tracks.items():
        if row.title_key and row.artist_key:
            buckets["labels", row.artist_key, VERSION.sub("", row.title_key)].add(tid)
    for code, members in codes.items():
        buckets["isrc", code].update(members)
    pairs = {pair for bucket in buckets.values() for pair in combinations(sorted(bucket), 2)}
    probable = set()
    for left, right in sorted(pairs):
        a, b = tracks[left], tracks[right]
        delta = abs(a.duration_ms - b.duration_ms) if a.duration_ms and b.duration_ms else None
        if left in confirmed and confirmed[left] == confirmed.get(right):
            status, reason = "confirmed", "corroborated_isrc"
        elif not compatible([a,b], release=False):
            status, reason = "rejected", "metadata_conflict"
        elif left in collision or right in collision:
            status, reason = "ambiguous", "group_conflict"
        elif left in confirmed and right in confirmed:
            status, reason = "rejected", "different_isrc"
        elif delta is not None:
            status, reason = "probable", "labels_duration"
            probable.update((left,right))
        else:
            status, reason = "ambiguous", "missing_duration"
        stage.add("duplicate_candidates", left_track=left, right_track=right, status=status,
                  reason=reason + ":" + edition_reason(a,b), duration_delta_ms=delta)
    for tid, row in tracks.items():
        status, reason = "unresolved", "insufficient_evidence"
        if tid in confirmed:
            status, reason = "confirmed", "corroborated_isrc"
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

def resolve_catalog(stage):
    db = stage.db
    items = rows(db, """SELECT o.*, i.item_kind, i.library_ref, i.catalog_ref, i.match_state,
        i.library_state, i.matched_id_count, i.release_year, i.compilation FROM st_library_items i
        JOIN st_observations o USING(row_id) ORDER BY row_id""")
    library = {x.row_id:x for x in items if x.item_kind == "track"}
    ids = defaultdict(set)
    matched = {}
    for rid, namespace, ref in db.execute("""
            SELECT row_id, namespace, external_id FROM st_track_identifiers
            JOIN st_library_items USING(row_id)""").fetchall():
        if rid in library:
            ids[namespace,ref].add(rid)
        if namespace == "service_matched":
            matched[rid] = ref
    targets = release_groups(library, ids)
    tracks = {k:library[k] for k in sorted(set(targets.values()))}
    aliases = {key:{targets[r] for r in values} for key,values in ids.items()}
    placements = defaultdict(list)
    for rid, tid in targets.items():
        placements[tid].append(library[rid])
        evidence(stage, rid, "track_id", tid, "library_placement", "tracks")
    itunes_explicit = getattr(stage, "itunes_explicit", None) or {}
    if itunes_explicit:
        # Populate tracks.explicit_flag from offline US iTunes cache only when
        # all catalog/purchased IDs for the track agree on one boolean.
        track_flags = defaultdict(set)
        for (namespace, ref), tids in aliases.items():
            if namespace not in ("apple_music", "purchased") or ref not in itunes_explicit:
                continue
            for tid in tids:
                track_flags[tid].add(itunes_explicit[ref])
        for tid, flags in track_flags.items():
            if tracks[tid].explicit_flag is None and len(flags) == 1:
                tracks[tid].explicit_flag = next(iter(flags))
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
        if not compatible([row, tracks[tid]], release=True):
            if import_formatting_equivalent(row, tracks[tid]):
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
    recordings(stage, tracks, corroboration, observations, placements)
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
