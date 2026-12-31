"""Isolated v2 import."""
import csv
import datetime as dt
import duckdb
import re
import zipfile
from collections import Counter, defaultdict
from contextlib import closing
from pathlib import Path
from amstats import common
from amstats.ingestion import recording_sources as rs
from amstats.ingestion import daily_tracks, events, library, segments, timestamps
from amstats.storage import file_io, keys
from amstats.storage.duckdb_bulk import insert_rows, sql_literal

_ASCII_WS_SQL = "' ' || chr(9) || chr(10) || chr(11) || chr(12) || chr(13)"
_TS_FAST_RE = r"^[0-9]{4}-[0-9]{2}-[0-9]{2}[Tt ][0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,6})?[Zz]$"
_INT_FAST_RE = r"^[0-9]+$"
_NEG_INT_RE = r"^-[0-9]+$"
_OFFSET_FAST_RE = r"^[+-]?[0-9]+$"
_REF_VALUE_PATTERN = r"^(l|r|pl|p|ra)[.][A-Za-z0-9._-]{6,}$"
_REF_VALUE_RE = re.compile(_REF_VALUE_PATTERN)
_MAX_PLAYLIST_POSITION = 2**31 - 1
_POSITION_RE = r"^-?[0-9]{1,18}$"
# Only a hardware model like iPhone15,2; never other text from the client string.
_DEVICE_MODEL_RE = r"\bmodel/([A-Za-z]+[0-9]+,[0-9]+)\b"
IDENTIFIER_TITLES_ZIP = "Identifier Information.json.zip"


def _emit(progress, phase, fraction, detail=""):
    if progress is not None:
        progress(phase, float(max(0.0, min(1.0, fraction))), detail)

FILES = {
    "tracks": library.TRACKS_ZIP, "imports": library.IMPORT_TRACKS_ZIP,
    "albums": library.ALBUMS_ZIP, "artists": library.ARTISTS_ZIP,
    "playlists": library.PLAYLISTS_ZIP, "import_playlists": library.IMPORT_PLAYLISTS_ZIP,
    "favorites": library.FAVORITES_CSV, "transactions": library.ACTIVITY_ZIP,
    "activity": library.PLAY_ACTIVITY_CSV, "daily": library.DAILY_TRACKS_CSV,
}
FACTS = {
    "tracks": "library_tracks", "imports": "import_tracks", "albums": "library_albums",
    "artists": "library_artists", "playlists": "playlists", "import_playlists": "playlists",
    "favorites": "favorites", "transactions": "library_transactions",
    "activity": "activity_events", "daily": "daily_track_counts",
}
CHILDREN = {"transactions": "transaction_items", "playlists": "playlist_items",
            "import_playlists": "playlist_items", "imports": "playlist_items"}
TABLES = ("sources", "source_rows", "observations", "artists", "albums", "recordings",
          "tracks", "track_artists", "album_artists", "track_identifiers",
          "library_tracks", "library_albums", "library_artists", "import_tracks",
          "playlists", "playlist_items", "favorites",
          "library_transactions", "transaction_items", "activity_events", "daily_track_counts",
          "field_evidence", "duplicate_candidates")
# Built without key indexes and checked in bulk. ``sources`` stays indexed: coverage_evidence references it.
BULK = frozenset(TABLES) - {"sources"}
# Physical row order, chosen for compression and range scans.
SORT_KEYS = {
    "field_evidence": "field_name, rule_code, row_id",
    "source_rows": "source_id, ordinal, subrow",
    "transaction_items": "transaction_id, operation, position",
    "observations": "row_id",
    "activity_events": "local_start, event_id",
    "daily_track_counts": "source_day, count_id",
    "track_identifiers": "namespace, track_id, row_id",
}

SHARED_JSON_KINDS = frozenset({
    "tracks", "imports", "albums", "artists", "playlists", "import_playlists", "transactions",
})
DEFAULT_SHARED_JSON_RECORDS = 50_000


class SharedExportData:
    """Bounded per-import raw parse cache shared with the export_tables mirror."""

    def __init__(self, *, max_json_records: int = DEFAULT_SHARED_JSON_RECORDS) -> None:
        self.max_json_records = max(0, int(max_json_records))
        self.json_data: dict[str, list] = {}
        self._json_records = 0
        self.csv_data: dict[str, dict[str, object]] = {}

    def cache_json(self, kind: str, records: list) -> None:
        if self.max_json_records <= 0 or kind in self.json_data:
            return
        if self._json_records + len(records) > self.max_json_records:
            return
        self.json_data[kind] = records
        self._json_records += len(records)

    def take_json(self, kind: str) -> list | None:
        records = self.json_data.pop(kind, None)
        if records is not None:
            self._json_records -= len(records)
        return records

    def take_csv(self, kind: str) -> dict[str, object] | None:
        return self.csv_data.pop(kind, None)


def _shared_csv_extra_indices(kind: str, header, col_index) -> tuple[int, ...]:
    from amstats.storage import export_tables

    table = {"activity": "export_play_activity", "daily": "export_daily_tracks"}.get(kind)
    if table is None:
        return ()
    export_index = {}
    for position, name in enumerate(header):
        export_index.setdefault(name, position)
    indices = set()
    for src, _, _ in export_tables._parse(export_tables.COLUMNS[table]):
        for idx in (col_index.get(src), export_index.get(src)):
            if idx is not None:
                indices.add(idx)
    return tuple(sorted(indices))


def _shared_csv_layout(header, col_index, wanted_cols, extra_columns):
    """Map raw header indices to columns already materialized by facts."""
    columns: dict[int, str] = {}
    for alias, col_name in wanted_cols:
        idx = col_index.get(col_name)
        if idx is not None and idx not in columns:
            columns[idx] = alias
    extra: list[int] = []
    for idx in extra_columns:
        if idx in columns:
            continue
        extra.append(idx)
        columns[idx] = f"c{idx}"
    return tuple(extra), columns


class Stage:
    """Private unconstrained batches. Fill each final table once, sorted, then check its keys."""

    def __init__(self, db):
        self.db = db
        self.columns = {}
        self._column_sets = {}
        self.batches = defaultdict(list)
        self.row_id = 0
        self.expected = Counter()
        self.child_counts = {}
        self.pending_positions = []
        self.imported_playlists = defaultdict(list)
        self.catalog_titles = {}
        self.library_titles = {}
        self.library_catalog_ids = set()
        self.older_catalog_ids = defaultdict(set)
        for table in TABLES:
            db.execute(f"CREATE TEMP TABLE st_{table} AS SELECT * FROM {table} LIMIT 0")
            self.columns[table] = [col[0] for col in db.execute(f"SELECT * FROM {table} LIMIT 0").description]
            self._column_sets[table] = frozenset(self.columns[table])

    def day(self, day):
        if day:
            self.first = min(self.first or day, day)
            self.last = max(self.last or day, day)

    def add(self, table, **fields):
        columns = self.columns[table]
        if not fields.keys() <= self._column_sets[table]:
            raise ValueError(f"Unknown {table} field")
        batch = self.batches[table]
        batch.append(tuple(map(fields.get, columns)))
        if len(batch) >= 20000:
            self.flush(table)

    def flush(self, table):
        insert_rows(self.db, "st_" + table, self.batches.pop(table, []), threshold=1)

    def source_row(self, subrow=0, disposition="included", reason=None):
        self.row_id += 1
        self.add("source_rows", row_id=self.row_id, source_id=self.source_id,
                 ordinal=self.ordinal, subrow=subrow, disposition=disposition, reason=reason)
        return self.row_id

    def source_row_at(self, source_id, ordinal, subrow, disposition="included", reason=None):
        self.row_id += 1
        self.add("source_rows", row_id=self.row_id, source_id=source_id,
                 ordinal=ordinal, subrow=subrow, disposition=disposition, reason=reason)
        return self.row_id

    def finish(self, resolve, utc_end, progress=None):
        for table in TABLES:
            self.flush(table)
        copy_start = 0.50
        if resolve:
            from amstats.identity import attribution
            def resolve_progress(phase, frac, detail=""):
                _emit(progress, phase, 0.50 + 0.30 * frac, detail)
            attribution.resolve(self, utc_end, progress=resolve_progress)
            copy_start = 0.80
        copy_end = 0.94 if resolve else 0.96
        total_tables = len(TABLES)
        for idx, table in enumerate(TABLES, 1):
            frac = copy_start + (copy_end - copy_start) * (idx / total_tables)
            _emit(progress, "finish:copy", frac, table)
            order = f" ORDER BY {SORT_KEYS[table]}" if table in SORT_KEYS else ""
            self.db.execute(f"INSERT INTO {table} SELECT * FROM st_{table}{order}")
            self.db.execute(f"DROP TABLE st_{table}")
        keys.check(self.db, BULK)
        if resolve:
            from amstats.validation import snapshot
            _emit(progress, "finish:validate", 0.95)
            snapshot.validate(self.db)


def text(value):
    if not isinstance(value, (str, int)) or isinstance(value, bool):
        return None
    value = str(value).strip()
    return value if value and value != "N/A" else None


def flag(value):
    key = str(value).strip().casefold()
    if key in {"true", "yes", "1", "favorite", "favorited"}:
        return True
    if key in {"false", "no", "0", "not favorited"}:
        return False
    return None


def _is_ref_value(value):
    return bool(value and _REF_VALUE_RE.fullmatch(value))


def _catalog_refs(value):
    entries = value if isinstance(value, (list, tuple)) else [value]
    refs = []
    for entry in entries:
        cleaned = text(entry)
        if cleaned is None:
            continue
        for part in cleaned.split(","):
            ref = text(part)
            if ref is not None:
                refs.append(ref)
    return list(dict.fromkeys(refs))


def _import_explicit_flag(value):
    key = text(value)
    if key is None:
        return None
    key = key.casefold()
    if key == "explicit":
        return True
    if key in ("not explicit", "notexplicit"):
        return False
    return None


def number(value, bits=64):
    n = daily_tracks.parse_nonnegative_int(value)
    return n if n is not None and n < 2**(bits - 1) else None


def duration(value):
    return library.parse_duration_ms(value)[0]


def position(value):
    """Raw playback position: negative and out-of-range values are kept as exported."""
    value = text(value)
    return int(value) if value and re.fullmatch(_POSITION_RE, value) else None


def device_model(value):
    found = re.search(_DEVICE_MODEL_RE, value or "", re.ASCII)
    return found[1] if found else None


def date_of(instant):
    return instant.date() if instant else None


def utc_naive(instant):
    """Normalize a parsed instant to naive UTC for TIMESTAMP columns."""
    if instant is None or instant.tzinfo is None:
        return instant
    return instant.astimezone(dt.timezone.utc).replace(tzinfo=None)


def observe(stage, rid, title=None, artist=None, album=None, **extra):
    labels = dict(title=text(title), artist=text(artist), album=text(album))
    keys = {k + "_key": library.normalize_text(v) or None for k, v in labels.items()}
    stage.add("observations", row_id=rid, **labels, **keys, **extra)


def identifier(stage, rid, namespace, value):
    if ref := text(value):
        stage.add("track_identifiers", row_id=rid, namespace=namespace, external_id=ref,
                  match_status="unresolved", reason="pending")


def activity(stage, row):
    get = row.get
    if text(get("Event Type")) != "PLAY_END":
        stage.source_row(disposition="excluded", reason="other_event")
        return
    if text(get("Media Type")) != "AUDIO":
        stage.source_row(disposition="excluded", reason="non_audio")
        return
    ms, reason = library.parse_duration_ms(get("Play Duration Milliseconds"))
    if ms is None:
        stage.source_row(disposition="excluded" if reason == "zero" else "invalid",
                         reason="duration_" + reason)
        return
    offset = get("UTC Offset In Seconds")
    local, start, reason = timestamps.parse_event_start(get("Event Start Timestamp"), offset)
    if start is None:
        stage.source_row(disposition="invalid", reason=reason)
        return
    finish, end, reason = timestamps.parse_event_start(get("Event End Timestamp"), offset)
    start, end = utc_naive(start), utc_naive(end)
    row_reason = "end_" + reason if end is None else ("end_before_start" if end < start else None)
    rid = stage.source_row(reason=row_reason)
    stage.expected["activity_ms"] += ms
    stage.expected["activity_ms_rows"] += 1
    stage.day(local.date())
    observe(stage, rid, get("Song Name"), get("Artist Name"), get("Album Name"),
            duration_ms=duration(get("Media Duration In Milliseconds")))
    context = text(get("Container Type"))
    playlist = "PLAYLIST" in (context or "").upper()
    transition = get("Transition Type") or get("User's Transition Type")
    repeat_raw = text(get("Repeat Play"))
    repeat_upper = repeat_raw.upper() if repeat_raw else None
    if repeat_upper == "REPEAT_UNKNOWN":
        repeat_upper = None
    container_ref = text(get("Container ID"))
    container_name = text(get("Container Name"))
    if _is_ref_value(container_name):
        container_ref = container_ref or container_name
        container_name = None
    stage.add("activity_events", event_id=rid, start_utc=start, end_utc=end,
              offset_s=library.parse_utc_offset_seconds(offset), local_start=local,
              local_end=finish, duration_ms=ms, event_type="PLAY_END", media_type="AUDIO",
              item_type=text(get("Item Type")), end_reason=text(get("End Reason Type")),
              context_type=context, container_ref=container_ref,
              container_title=container_name, device_class=text(get("Device Type")),
              playlist_ref=text(get("Container iTunes Playlist ID")) or (container_ref if playlist else None),
              playlist_title=container_name if playlist else None,
              shuffle=events.parse_flag(get("Shuffle Play"), "SHUFFLE_ON", "SHUFFLE_OFF"),
              autoplay=events.parse_flag(get("Auto Play"), "AUTO_ON", "AUTO_OFF"),
              crossfade=segments.is_crossfade_marked(row) if transition else None,
              repeat_play=repeat_upper,
              start_position_ms=position(get("Start Position In Milliseconds")),
              end_position_ms=position(get("End Position In Milliseconds")),
              feature_name=text(get("Feature Name")),
              container_origin_type=text(get("Container Origin Type")),
              os_name=text(get("Device OS Name")), os_version=text(get("Device OS Version")),
              app_name=text(get("Device App Name")),
              device_model=device_model(get("Client Device Name")),
              library_match="unmatched" if stage.has_library else "unavailable", match_reason="pending")


def daily(stage, row):
    disposition, reason, fact = daily_tracks.parse(row)
    rid = stage.source_row(disposition=disposition, reason=reason)
    if fact is None:
        return
    stage.day(fact["source_day"])
    for key in ("plays", "skips", "reported_ms"):
        if fact[key] is not None:
            stage.expected[key] += fact[key]
            stage.expected[key + "_rows"] += 1
    desc = text(row.get("Track Description"))
    artist, title = daily_tracks.split_description(desc) or (None, None)
    observe(stage, rid, title, artist, description=desc)
    raw = text(row.get("Track Identifier"))
    identifier(stage, rid, "daily_unknown", raw)
    stage.add("daily_track_counts", count_id=rid, raw_track_id=raw, **fact,
              track_reference=text(row.get("Track Reference")),
              end_reason=text(row.get("End Reason Type")), source_type=text(row.get("Source Type")))

def track(stage, rid, row, imported=False, emit_identifiers=True):
    get = row.get
    observe(stage, rid, get("Track Name" if imported else "Title"),
            get("Track Artist Name" if imported else "Artist"),
            get("Album Name" if imported else "Album"),
            album_artist=text(get("Album Artist Name" if imported else "Album Artist")),
            genre=text(get("Genre")), isrc=text(get("ISRC ID")),
            duration_ms=duration(get("Track Duration")), disc_no=number(get("Disc Number Of Album"), 32),
            track_no=number(get("Track Number On Album"), 32),
            release_date=date_of(timestamps.parse_datetime(get("Release Date"))),
            explicit_flag=_import_explicit_flag(get("Track Rating")) if imported else None)
    if not emit_identifiers:
        return
    if imported:
        identifier(stage, rid, "import_track", get("Track ID"))
        identifier(stage, rid, "external_track", get("External Track ID"))
        identifier(stage, rid, "import_library", get("Imported Library Track ID"))
        matched = get("Matched IDs")
        if isinstance(matched, list):
            for ref in dict.fromkeys(map(text, matched)):
                identifier(stage, rid, "service_matched", ref)
    else:
        identifier(stage, rid, "library", get("Track Identifier"))
        identifier(stage, rid, "apple_music", get("Apple Music Track Identifier"))
        identifier(stage, rid, "purchased", get("Purchased Track Identifier"))
        identifier(stage, rid, "tag_matched", get("Tag Matched Track Identifier"))


LIBRARY_KINDS = ("tracks", "imports", "artists", "albums")


def _added(stage, row):
    added = utc_naive(timestamps.parse_datetime(row.get("Date Added To Library") or row.get("Date Created In Library")))
    stage.day(date_of(added))
    return {"added_at": added, "added_day": date_of(added)}


def library_track(stage, rid, row):
    get = row.get
    track(stage, rid, row)
    stage.library_titles[text(get("Track Identifier"))] = (rid, library.normalize_text(get("Title")))
    stage.library_catalog_ids.update(
        (text(get("Apple Music Track Identifier")), text(get("Purchased Track Identifier"))))
    stage.add("library_tracks", item_id=rid, row_id=rid, library_ref=text(get("Track Identifier")),
              catalog_refs=_catalog_refs(get("Catalog Identifiers - Track")) or None, **_added(stage, row),
              last_played_at=utc_naive(timestamps.parse_datetime(get("Last Played Date"))),
              release_year=number(get("Track Year"), 32), file_format=text(get("Audio File Extension")),
              purchased=flag(get("Is Purchased")), playlist_only=flag(get("Playlist Only Track")),
              compilation=flag(get("Is Part of Compilation")), checked_flag=flag(get("Is Checked")),
              favorite=flag(get("Favorite Status - Track")), metadata_plays=number(get("Track Play Count")),
              metadata_skips=number(get("Skip Count")),
              icloud_added_at=utc_naive(timestamps.parse_datetime(get("Date Added To iCloud Music Library"))),
              last_skipped_at=utc_naive(timestamps.parse_datetime(get("Date of Last Skip"))),
              composer=text(get("Composer")))


def library_entity(stage, rid, kind, row):
    get = row.get
    ref, label, favorite = {
        "albums": ("Album ID", "Album", "Favorite Album - Status"),
        "artists": ("Artist Identifier", "Artist", "Favorite Artist - Status"),
    }[kind]
    observe(stage, rid, artist=get("Artist Name"), album=get("Title"))
    refs = _catalog_refs(get("Catalog Identifiers - " + label))
    stage.add("library_" + kind, item_id=rid, row_id=rid, library_ref=text(get(ref)),
              catalog_ref=refs[0] if len(refs)==1 else None, catalog_refs=refs or None,
              favorite=flag(get(favorite)), **_added(stage, row))


def import_track(stage, rid, row):
    get = row.get
    track(stage, rid, row, imported=True)
    matched = get("Matched IDs")
    stage.add("import_tracks", import_item_id=rid, row_id=rid, library_ref=text(get("Imported Library Track ID")),
              match_state=text(get("Match State")), library_state=text(get("Library State")),
              matched_id_count=len(matched) if isinstance(matched, list) else None)


def playlist(stage, rid, row, imported):
    get = row.get
    refs = get("Playlist Item Identifiers")
    added = utc_naive(timestamps.parse_datetime(get("Created Date" if imported else "Added Date")))
    stage.day(date_of(added))
    public_ref = None if imported else text(get("Public Playlist Identifier"))
    title = text(get("Playlist Name" if imported else "Title")) or stage.catalog_titles.get(public_ref)
    exported = text(get("Exported Playlist ID"))
    if imported and exported:
        stage.imported_playlists[exported].append((rid, isinstance(refs, list) and bool(refs)))
    stage.add("playlists", playlist_id=rid, row_id=rid, imported=imported,
              playlist_ref=text(get("Imported Playlist ID" if imported else "Container Identifier")),
              exported_ref=exported, parent_ref=text(get("Parent Folder Identifier")),
              title=title, container_type=text(get("Container Type")),
              added_at=added,
              modified_at=utc_naive(
                  timestamps.parse_datetime(get("Last Modified Date"))
                  if imported
                  else (
                      timestamps.parse_datetime(get("Playlist Items Modified Date"))
                      or timestamps.parse_datetime(get("Name or Description Modified Date"))
                  )
              ),
              last_played_at=utc_naive(timestamps.parse_datetime(get("Last Played Date"))), favorite=flag(get("Favorite Status - Playlist")),
              shared=flag(get("Playlist Is Shared")), collaboration_type=text(get("Collaboration Type")),
              items_available=isinstance(refs, list),
              public_ref=public_ref)
    if isinstance(refs, list):
        for pos, ref in enumerate(refs, 1):
            stage.add("playlist_items", row_id=stage.source_row(pos), playlist_id=rid,
                      position=pos, item_ref=text(ref), match_reason="pending" if text(ref) else "missing_ref")


OPERATIONS = {
    "Tracks": "track", "Track Identifiers": "track_ref", "Albums": "album",
    "Artists": "artist", "Playlist": "single_playlist", "Playlists": "playlist",
    "Playlist Item Identifiers Appended": "append",
    "Modified Container Identifiers": "modified_container",
}
_OPERATIONS_ITEMS = tuple(OPERATIONS.items())
_CHILD_REF_FIELDS = {
    "playlist": "Container Identifier",
    "single_playlist": "Container Identifier",
    "artist": "Artist Identifier",
    "album": "Album Identifier",
}


def transaction(stage, rid, row):
    instant = utc_naive(timestamps.parse_datetime(row.get("Transaction Date")))
    stage.day(date_of(instant))
    # Never fall back to a raw user-agent token for unknown devices.
    agent = text(row.get("UserAgent")) or ""
    if not agent:
        device_model, os_family, os_version = "Unknown", "Unknown", None
    elif agent.startswith("Internal"):
        device_model, os_family, os_version = "Internal", "Internal", None
    else:
        model = re.search(r"\bmodel/((?:iPhone|iPad|iPod|Mac\w*|Watch|AppleTV)\d+,\d+)\b", agent)
        os_match = re.search(r"\b(iOS|macOS|watchOS|tvOS|iPadOS)/(\d+(?:\.\d+)*)\b", agent)
        device_model = model[1] if model else "Other"
        os_family = os_match[1] if os_match else "Other"
        os_version = os_match[2] if os_match else None
    stage.add("library_transactions", row_id=rid, playlist_ref=text(row.get("Playlist Identifier")),
              transaction_type=text(row.get("Transaction Type")) or "unknown",
              device_model=device_model,
              os_family=os_family,
              os_version=os_version,
              occurred_at=instant, transaction_day=date_of(instant))
    subrow = 0
    stage_add = stage.add
    stage_source_row = stage.source_row
    text_fn = text
    for field, operation in _OPERATIONS_ITEMS:
        items = row.get(field)
        if field == "Playlist" and isinstance(items, dict):
            items = [items]
        if not isinstance(items, list):
            continue
        for pos, child in enumerate(items, 1):
            subrow += 1
            cid = stage_source_row(subrow)
            ref = text_fn(child)
            if isinstance(child, dict):
                ref = text_fn(child.get(_CHILD_REF_FIELDS.get(operation, "Track Identifier")))
                if operation == "track":
                    track(stage, cid, child, emit_identifiers=False)
                    if catalog_id := text_fn(child.get("Apple Music Track Identifier")):
                        stage.older_catalog_ids[catalog_id].add(ref)
                elif operation in ("playlist", "single_playlist"):
                    observe(stage, cid, child.get("Title"))
            stage_add("transaction_items", row_id=cid, transaction_id=rid, operation=operation,
                      position=pos, parent_subrow=0, item_ref=ref)
            if operation in ("playlist", "single_playlist") and isinstance(child, dict):
                nested = child.get("Playlist Item Identifiers")
                if isinstance(nested, list):
                    parent = subrow
                    for nested_position, item in enumerate(nested, 1):
                        subrow += 1
                        stage_add("transaction_items", row_id=stage_source_row(subrow), transaction_id=rid,
                                  operation="playlist_item", position=nested_position,
                                  parent_subrow=parent, item_ref=text_fn(item))


def count_children(kind, row):
    """Count input positions before dispatch, independently of the writer."""
    if not isinstance(row, dict):
        return 0
    if kind in ("playlists", "import_playlists"):
        refs = row.get("Playlist Item Identifiers")
        return len(refs) if isinstance(refs, list) else 0
    if kind == "imports":
        positions = row.get("Track Positions")
        return len(positions) if isinstance(positions, list) else 0
    count = 0
    for key, _operation in _OPERATIONS_ITEMS:
        value = row.get(key)
        if isinstance(value, list):
            count += len(value)
            if key in ("Playlist", "Playlists"):
                count += sum(count_children("playlists", child) for child in value)
        elif key == "Playlist" and isinstance(value, dict):
            count += 1 + count_children("playlists", value)
    return count


def consume(stage, kind, row):
    if not isinstance(row, dict):
        stage.source_row(disposition="invalid", reason="not_object")
    elif kind == "activity":
        activity(stage, row)
    elif kind == "daily":
        daily(stage, row)
    else:
        rid = stage.source_row()
        if kind in LIBRARY_KINDS:
            if kind == "tracks":
                library_track(stage, rid, row)
            elif kind != "imports":
                library_entity(stage, rid, kind, row)
            else:
                import_track(stage, rid, row)
                positions = row.get("Track Positions")
                if isinstance(positions, list):
                    imported_ref = text(row.get("Imported Library Track ID"))
                    for subrow, entry in enumerate(positions, 1):
                        stage.pending_positions.append((
                            stage.source_id, stage.ordinal, subrow, rid, imported_ref, entry
                        ))
        elif kind in ("playlists", "import_playlists"):
            playlist(stage, rid, row, kind == "import_playlists")
        elif kind == "transactions":
            transaction(stage, rid, row)
        elif kind == "favorites":
            instant = utc_naive(timestamps.parse_datetime(row.get("Last Modified")))
            stage.day(date_of(instant))
            observe(stage, rid, description=text(row.get("Item Description")))
            stage.add("favorites", row_id=rid, target_ref=text(row.get("Item Reference")),
                      favorite_type=text(row.get("Favorite Type")) or "unknown",
                      preference=text(row.get("Preference")), modified_at=instant, modified_day=date_of(instant))

def _validate_csv_header(path, kind):
    with path.open(encoding="utf-8-sig", newline="") as handle:
        reader = csv.reader(handle)
        header = next(reader, [])
    required = {
        "activity": {"Event Type", "Media Type", "Event Start Timestamp",
                     "UTC Offset In Seconds", "Play Duration Milliseconds"},
        "daily": {"Date Played", "Media type"}, "favorites": {"Favorite Type"},
    }[kind]
    if not required.issubset(header) or (kind == "daily" and not set(daily_tracks.COUNTERS).intersection(header)):
        raise ValueError("Unsupported header")
    col_index = {name: idx for idx, name in enumerate(header)}
    return header, col_index


def _load_csv_temp(db, table_name, path, header, col_index, wanted_cols, trimmed=(), extra_columns=()):
    """Load the wanted columns as raw text, in file order: a row's ordinal is ``rowid + 1``.

    Columns in ``trimmed`` also get an ASCII-trimmed ``<alias>_t``. The CSV scan uses every
    core; numbering rows with a window function here would make it single-threaded, and later
    passes over the table get only one thread per 122,880 rows.
    """
    columns_sql = ", ".join(f"'c{i}': 'VARCHAR'" for i in range(len(header)))
    select_parts = []
    for alias, col_name in wanted_cols:
        idx = col_index.get(col_name)
        if idx is None:
            select_parts.append(f"CAST(NULL AS VARCHAR) AS {alias}")
        else:
            select_parts.append(f"coalesce(c{idx}, '') AS {alias}")
        if alias in trimmed:
            raw = "CAST(NULL AS VARCHAR)" if idx is None else f"coalesce(c{idx}, '')"
            select_parts.append(f"trim({raw}, {_ASCII_WS_SQL}) AS {alias}_t")
    for idx in extra_columns:
        select_parts.append(f"c{idx} AS c{idx}")
    db.execute(f"DROP TABLE IF EXISTS temp.{table_name}")
    db.execute(f"""
        CREATE TEMP TABLE {table_name} AS
        SELECT {", ".join(select_parts)}
        FROM read_csv({sql_literal(str(path))},
            columns={{{columns_sql}}},
            header=false, skip=1, delim=',', quote='"', escape='"',
            null_padding=true, auto_detect=false)
    """)


def _build_norm_map(db, table_name, table_col_pairs):
    """Map distinct non-NULL raw strings to (cleaned, normalized) using Python for exact parity."""
    unions = " UNION ".join(
        f"SELECT {col} AS v FROM temp.{table_name} WHERE {col} IS NOT NULL AND {col} <> ''"
        for col in table_col_pairs
    )
    distinct_vals = [row[0] for row in db.execute(unions).fetchall()]
    db.execute(f"DROP TABLE IF EXISTS temp.{table_name}_norm")
    db.execute(f"CREATE TEMP TABLE {table_name}_norm(raw VARCHAR, cleaned VARCHAR, norm VARCHAR)")
    if distinct_vals:
        mapped = []
        for raw in distinct_vals:
            cleaned = text(raw)
            norm = (library.normalize_text(cleaned) or None) if cleaned is not None else None
            mapped.append((raw, cleaned, norm))
        insert_rows(db, f"{table_name}_norm", mapped, threshold=64)


def _exec_fast_insert(db, table, sql):
    """Execute one fast-path staged INSERT (isolated seam for failure tests)."""
    db.execute(sql)


def _rollback_fast_ingest(stage, kind, saved_row_id, saved_expected, saved_first, saved_last):
    """Remove partial staged rows and restore Stage counters after a fast-path failure."""
    db = stage.db
    db.execute("DELETE FROM st_source_rows WHERE row_id > ?", [saved_row_id])
    db.execute("DELETE FROM st_observations WHERE row_id > ?", [saved_row_id])
    if kind == "activity":
        db.execute("DELETE FROM st_activity_events WHERE event_id > ?", [saved_row_id])
    else:
        db.execute("DELETE FROM st_track_identifiers WHERE row_id > ?", [saved_row_id])
        db.execute("DELETE FROM st_daily_track_counts WHERE count_id > ?", [saved_row_id])
    stage.row_id = saved_row_id
    stage.ordinal = 0
    stage.expected = saved_expected
    stage.first = saved_first
    stage.last = saved_last


def _ingest_activity_fast(stage, path, shared=None):
    """DuckDB-vectorized Play Activity ingest with exact Python parity fallback."""
    header, col_index = _validate_csv_header(path, "activity")
    db = stage.db
    for tbl in ("source_rows", "observations", "activity_events"):
        stage.flush(tbl)
    wanted = [
        ("event_type", "Event Type"),
        ("media_type", "Media Type"),
        ("play_ms_raw", "Play Duration Milliseconds"),
        ("media_ms_raw", "Media Duration In Milliseconds"),
        ("start_raw", "Event Start Timestamp"),
        ("end_raw", "Event End Timestamp"),
        ("offset_raw", "UTC Offset In Seconds"),
        ("song_raw", "Song Name"),
        ("artist_raw", "Artist Name"),
        ("album_raw", "Album Name"),
        ("item_type_raw", "Item Type"),
        ("end_reason_raw", "End Reason Type"),
        ("context_raw", "Container Type"),
        ("container_id_raw", "Container ID"),
        ("container_name_raw", "Container Name"),
        ("device_class_raw", "Device Type"),
        ("playlist_itunes_raw", "Container iTunes Playlist ID"),
        ("shuffle_raw", "Shuffle Play"),
        ("autoplay_raw", "Auto Play"),
        ("transition_raw", "Transition Type"),
        ("user_transition_raw", "User's Transition Type"),
        ("repeat_raw", "Repeat Play"),
        ("start_pos_raw", "Start Position In Milliseconds"),
        ("end_pos_raw", "End Position In Milliseconds"),
        ("feature_raw", "Feature Name"),
        ("origin_raw", "Container Origin Type"),
        ("os_name_raw", "Device OS Name"),
        ("os_version_raw", "Device OS Version"),
        ("app_name_raw", "Device App Name"),
        ("client_raw", "Client Device Name"),
    ]
    tmp = "_fast_act"
    temps = [tmp, f"{tmp}_dur", f"{tmp}_ts", f"{tmp}_norm", f"{tmp}_txt", f"{tmp}_out"]
    try:
        if shared is not None:
            extra, column_map = _shared_csv_layout(
                header, col_index, wanted, _shared_csv_extra_indices("activity", header, col_index)
            )
        else:
            extra, column_map = (), {}
        untrimmed = {"song_raw", "artist_raw", "album_raw", "transition_raw", "user_transition_raw", "client_raw"}
        _load_csv_temp(db, tmp, path, header, col_index, wanted,
                       trimmed={alias for alias, _ in wanted} - untrimmed, extra_columns=extra)
        if shared is not None:
            shared.csv_data["activity"] = {
                "table": tmp, "header": list(header), "columns": column_map,
            }
        # Check for non-ASCII strings in text-only columns to guarantee Python strip() parity.
        txt_cols = (
            "event_type", "media_type", "item_type_raw", "end_reason_raw",
            "context_raw", "container_id_raw", "container_name_raw",
            "device_class_raw", "playlist_itunes_raw", "repeat_raw",
            "shuffle_raw", "autoplay_raw", "start_pos_raw", "end_pos_raw", "feature_raw",
            "origin_raw", "os_name_raw", "os_version_raw", "app_name_raw",
        )
        nonascii_union = " UNION ".join(
            f"SELECT {c} AS v FROM temp.{tmp} WHERE {c} IS NOT NULL AND strlen({c}) <> length({c})"
            for c in txt_cols
        )
        nonascii_vals = [r[0] for r in db.execute(nonascii_union).fetchall()]
        db.execute(f"DROP TABLE IF EXISTS temp.{tmp}_txt")
        db.execute(f"CREATE TEMP TABLE {tmp}_txt(raw VARCHAR, cleaned VARCHAR, clean_upper VARCHAR)")
        if nonascii_vals:
            insert_rows(
                db, f"{tmp}_txt",
                ((v, text(v), library.clean_display(v).upper()) for v in nonascii_vals),
                threshold=64,
            )

        def clean_sql(col):
            fast = f"NULLIF(NULLIF({col}_t, ''), 'N/A')"
            if not nonascii_vals:
                return fast
            return (
                f"CASE WHEN strlen({col}) = length({col}) THEN {fast} "
                f"ELSE (SELECT t.cleaned FROM temp.{tmp}_txt t WHERE t.raw = {col}) END"
            )

        def flag_sql(col, on_val, off_val):
            upper_fast = f"upper({col}_t)"
            if not nonascii_vals:
                return (
                    f"CASE {upper_fast} "
                    f"WHEN '{on_val}' THEN TRUE WHEN '{off_val}' THEN FALSE ELSE NULL END"
                )
            upper_expr = (
                f"CASE WHEN strlen({col}) = length({col}) THEN {upper_fast} "
                f"ELSE (SELECT t.clean_upper FROM temp.{tmp}_txt t WHERE t.raw = {col}) END"
            )
            return (
                f"CASE WHEN {col} IS NULL THEN NULL "
                f"WHEN ({upper_expr}) = '{on_val}' THEN TRUE "
                f"WHEN ({upper_expr}) = '{off_val}' THEN FALSE ELSE NULL END"
            )

        # Fallback lookup for any non-standard duration string (decimals, NaN, overflow, non-ASCII).
        dur_fb_vals = [r[0] for r in db.execute(f"""
            SELECT DISTINCT v FROM (
                SELECT play_ms_raw AS v, play_ms_raw_t AS t FROM temp.{tmp}
                UNION ALL
                SELECT media_ms_raw, media_ms_raw_t FROM temp.{tmp}
            )
            WHERE v IS NOT NULL AND v <> ''
              AND NOT (
                strlen(v) = length(v)
                AND (
                    t = ''
                    OR (regexp_matches(t, '{_INT_FAST_RE}')
                        AND length(t) <= 18)
                    OR regexp_matches(t, '{_NEG_INT_RE}')
                )
              )
        """).fetchall()]
        db.execute(f"DROP TABLE IF EXISTS temp.{tmp}_dur")
        db.execute(f"CREATE TEMP TABLE {tmp}_dur(raw VARCHAR, ms BIGINT, reason VARCHAR)")
        if dur_fb_vals:
            dur_rows = []
            for v in dur_fb_vals:
                ms, reason = library.parse_duration_ms(v)
                dur_rows.append((v, ms, reason))
            insert_rows(db, f"{tmp}_dur", dur_rows, threshold=64)

        def dur_ms_sql(col):
            t = f"{col}_t"
            if not dur_fb_vals:
                return (
                    f"CASE WHEN {col} IS NULL THEN NULL "
                    f"WHEN regexp_matches({t}, '{_INT_FAST_RE}') AND length({t}) <= 18 "
                    f"THEN NULLIF(TRY_CAST({t} AS BIGINT), 0) ELSE NULL END"
                )
            return (
                f"CASE WHEN {col} IS NULL THEN NULL "
                f"WHEN strlen({col}) = length({col}) AND {t} = '' THEN NULL "
                f"WHEN strlen({col}) = length({col}) AND regexp_matches({t}, '{_INT_FAST_RE}') AND length({t}) <= 18 "
                f"THEN NULLIF(TRY_CAST({t} AS BIGINT), 0) "
                f"WHEN strlen({col}) = length({col}) AND regexp_matches({t}, '{_NEG_INT_RE}') THEN NULL "
                f"ELSE (SELECT d.ms FROM temp.{tmp}_dur d WHERE d.raw = {col}) END"
            )

        def position_sql(col):
            value = f"({clean_sql(col)})"
            return f"CASE WHEN regexp_matches({value}, '{_POSITION_RE}') THEN CAST({value} AS BIGINT) END"

        def dur_reason_sql(col):
            t = f"{col}_t"
            if not dur_fb_vals:
                return (
                    f"CASE WHEN {col} IS NULL OR {t} = '' THEN 'blank' "
                    f"WHEN regexp_matches({t}, '{_INT_FAST_RE}') AND length({t}) <= 18 "
                    f"THEN CASE WHEN TRY_CAST({t} AS BIGINT) = 0 THEN 'zero' ELSE 'positive_integer' END "
                    f"WHEN regexp_matches({t}, '{_NEG_INT_RE}') THEN 'negative' "
                    f"ELSE 'non_numeric' END"
                )
            return (
                f"CASE WHEN {col} IS NULL THEN 'blank' "
                f"WHEN strlen({col}) = length({col}) AND {t} = '' THEN 'blank' "
                f"WHEN strlen({col}) = length({col}) AND regexp_matches({t}, '{_INT_FAST_RE}') AND length({t}) <= 18 "
                f"THEN CASE WHEN TRY_CAST({t} AS BIGINT) = 0 THEN 'zero' ELSE 'positive_integer' END "
                f"WHEN strlen({col}) = length({col}) AND regexp_matches({t}, '{_NEG_INT_RE}') THEN 'negative' "
                f"ELSE coalesce((SELECT d.reason FROM temp.{tmp}_dur d WHERE d.raw = {col}), 'non_numeric') END"
            )

        # Fallback lookup for any non-standard (timestamp, offset) pairs.
        def is_fast_ts(ts_col, off_col):
            ts_t = f"{ts_col}_t"
            off_t = f"{off_col}_t"
            return (
                f"{ts_col} IS NOT NULL AND {off_col} IS NOT NULL "
                f"AND strlen({ts_col}) = length({ts_col}) "
                f"AND strlen({off_col}) = length({off_col}) "
                f"AND regexp_matches({off_t}, '{_OFFSET_FAST_RE}') "
                f"AND TRY_CAST({off_t} AS BIGINT) BETWEEN -50400 AND 50400 "
                f"AND regexp_matches({ts_t}, '{_TS_FAST_RE}') "
                f"AND TRY_CAST(substr({ts_t}, 1, length({ts_t}) - 1) AS TIMESTAMP) IS NOT NULL"
            )

        ts_fb_pairs = db.execute(f"""
            SELECT DISTINCT ts, off FROM (
                SELECT start_raw AS ts, offset_raw AS off FROM temp.{tmp}
                WHERE NOT ({is_fast_ts('start_raw', 'offset_raw')})
                UNION ALL
                SELECT end_raw AS ts, offset_raw AS off FROM temp.{tmp}
                WHERE NOT ({is_fast_ts('end_raw', 'offset_raw')})
            )
        """).fetchall()
        db.execute(f"DROP TABLE IF EXISTS temp.{tmp}_ts")
        db.execute(f"CREATE TEMP TABLE {tmp}_ts(ts_raw VARCHAR, off_raw VARCHAR, local_dt TIMESTAMP, utc_dt TIMESTAMP, status VARCHAR, off_s INTEGER)")
        if ts_fb_pairs:
            ts_rows = []
            for ts_v, off_v in ts_fb_pairs:
                loc, utc, st = timestamps.parse_event_start(ts_v, off_v)
                ts_rows.append((
                    ts_v, off_v, loc, utc_naive(utc), st,
                    library.parse_utc_offset_seconds(off_v) if utc is not None else None,
                ))
            insert_rows(db, f"{tmp}_ts", ts_rows, threshold=64)

        _build_norm_map(db, tmp, ("song_raw", "artist_raw", "album_raw"))

        base_row_id = stage.row_id
        source_id = stage.source_id
        lib_match = "unmatched" if stage.has_library else "unavailable"
        et_sql = clean_sql("event_type")
        mt_sql = clean_sql("media_type")
        start_fast = is_fast_ts("start_raw", "offset_raw")
        end_fast = is_fast_ts("end_raw", "offset_raw")

        db.execute(f"DROP TABLE IF EXISTS temp.{tmp}_out")
        db.execute(f"""
            CREATE TEMP TABLE {tmp}_out AS
            WITH pre AS (
                SELECT *, rowid + 1 AS ordinal,
                    ({start_fast}) AS s_fast,
                    ({end_fast}) AS e_fast,
                    TRY_CAST(substr(start_raw_t, 1, length(start_raw_t) - 1) AS TIMESTAMP) AS s_ts,
                    TRY_CAST(substr(end_raw_t, 1, length(end_raw_t) - 1) AS TIMESTAMP) AS e_ts,
                    TRY_CAST(offset_raw_t AS BIGINT) AS off_b
                FROM temp.{tmp}
            ),
            parsed AS (
                SELECT
                    r.ordinal,
                    {base_row_id} + r.ordinal AS row_id,
                    ({et_sql}) AS ev_type,
                    ({mt_sql}) AS md_type,
                    ({dur_ms_sql('r.play_ms_raw')}) AS play_ms,
                    ({dur_reason_sql('r.play_ms_raw')}) AS play_reason,
                    ({dur_ms_sql('r.media_ms_raw')}) AS media_ms,
                    CASE WHEN r.s_fast THEN r.s_ts ELSE sf.utc_dt END AS start_utc,
                    CASE WHEN r.s_fast THEN r.s_ts + to_seconds(r.off_b) ELSE sf.local_dt END AS local_start,
                    CASE WHEN r.s_fast THEN 'ok' ELSE sf.status END AS start_status,
                    CASE WHEN r.s_fast THEN r.off_b::INTEGER ELSE sf.off_s END AS offset_s,
                    CASE WHEN r.e_fast THEN r.e_ts ELSE ef.utc_dt END AS end_utc,
                    CASE WHEN r.e_fast THEN r.e_ts + to_seconds(r.off_b) ELSE ef.local_dt END AS local_end,
                    CASE WHEN r.e_fast THEN 'ok' ELSE ef.status END AS end_status,
                    r.song_raw, r.artist_raw, r.album_raw,
                    ({clean_sql('r.item_type_raw')}) AS item_type,
                    ({clean_sql('r.end_reason_raw')}) AS end_reason,
                    ({clean_sql('r.context_raw')}) AS context_type,
                    ({clean_sql('r.container_id_raw')}) AS container_ref_raw,
                    ({clean_sql('r.container_name_raw')}) AS container_title_raw,
                    ({clean_sql('r.device_class_raw')}) AS device_class,
                    ({clean_sql('r.playlist_itunes_raw')}) AS playlist_itunes,
                    ({flag_sql('r.shuffle_raw', 'SHUFFLE_ON', 'SHUFFLE_OFF')}) AS shuffle,
                    ({flag_sql('r.autoplay_raw', 'AUTO_ON', 'AUTO_OFF')}) AS autoplay,
                    CASE WHEN coalesce(r.transition_raw, '') = '' AND coalesce(r.user_transition_raw, '') = ''
                         THEN NULL
                         ELSE contains(lower(coalesce(r.transition_raw, '')), 'crossfade')
                           OR contains(lower(coalesce(r.user_transition_raw, '')), 'crossfade')
                    END AS crossfade,
                    NULLIF(upper(({clean_sql('r.repeat_raw')})), 'REPEAT_UNKNOWN') AS repeat_play,
                    {position_sql('r.start_pos_raw')} AS start_position_ms,
                    {position_sql('r.end_pos_raw')} AS end_position_ms,
                    ({clean_sql('r.feature_raw')}) AS feature_name,
                    ({clean_sql('r.origin_raw')}) AS container_origin_type,
                    ({clean_sql('r.os_name_raw')}) AS os_name,
                    ({clean_sql('r.os_version_raw')}) AS os_version,
                    ({clean_sql('r.app_name_raw')}) AS app_name,
                    NULLIF(regexp_extract(r.client_raw, {sql_literal(_DEVICE_MODEL_RE)}, 1), '') AS device_model
                FROM pre r
                LEFT JOIN temp.{tmp}_ts sf
                  ON sf.ts_raw IS NOT DISTINCT FROM r.start_raw
                 AND sf.off_raw IS NOT DISTINCT FROM r.offset_raw
                LEFT JOIN temp.{tmp}_ts ef
                  ON ef.ts_raw IS NOT DISTINCT FROM r.end_raw
                 AND ef.off_raw IS NOT DISTINCT FROM r.offset_raw
            ),
            titled AS (
                SELECT *,
                    CASE WHEN container_title_raw IS NOT NULL
                              AND regexp_matches(container_title_raw, {sql_literal(_REF_VALUE_PATTERN)})
                         THEN NULL ELSE container_title_raw END AS container_title,
                    CASE WHEN container_title_raw IS NOT NULL
                              AND regexp_matches(container_title_raw, {sql_literal(_REF_VALUE_PATTERN)})
                         THEN coalesce(container_ref_raw, container_title_raw)
                         ELSE container_ref_raw END AS container_ref
                FROM parsed
            )
            SELECT *,
                CASE
                    WHEN ev_type IS DISTINCT FROM 'PLAY_END' THEN 'excluded'
                    WHEN md_type IS DISTINCT FROM 'AUDIO' THEN 'excluded'
                    WHEN play_ms IS NULL THEN CASE WHEN play_reason = 'zero' THEN 'excluded' ELSE 'invalid' END
                    WHEN start_utc IS NULL THEN 'invalid'
                    ELSE 'included'
                END AS disposition,
                CASE
                    WHEN ev_type IS DISTINCT FROM 'PLAY_END' THEN 'other_event'
                    WHEN md_type IS DISTINCT FROM 'AUDIO' THEN 'non_audio'
                    WHEN play_ms IS NULL THEN 'duration_' || play_reason
                    WHEN start_utc IS NULL THEN start_status
                    WHEN end_utc IS NULL THEN 'end_' || end_status
                    WHEN end_utc < start_utc THEN 'end_before_start'
                    ELSE NULL
                END AS row_reason
            FROM titled
        """)

        db.begin()
        try:
            _exec_fast_insert(db, "st_source_rows", f"""
                INSERT INTO st_source_rows (row_id, source_id, ordinal, subrow, disposition, reason)
                SELECT row_id, {source_id}, ordinal, 0, disposition, row_reason
                FROM temp.{tmp}_out
            """)
            _exec_fast_insert(db, "st_observations", f"""
                INSERT INTO st_observations (
                    row_id, description, title, artist, album, album_artist, genre,
                    version_label, isrc, duration_ms, explicit_flag, disc_no, track_no,
                    release_date, title_key, artist_key, album_key
                )
                SELECT o.row_id, NULL, ns.cleaned, na.cleaned, nl.cleaned, NULL, NULL,
                       NULL, NULL, o.media_ms, NULL, NULL, NULL,
                       NULL, ns.norm, na.norm, nl.norm
                FROM temp.{tmp}_out o
                LEFT JOIN temp.{tmp}_norm ns ON ns.raw = o.song_raw
                LEFT JOIN temp.{tmp}_norm na ON na.raw = o.artist_raw
                LEFT JOIN temp.{tmp}_norm nl ON nl.raw = o.album_raw
                WHERE o.disposition = 'included'
            """)
            _exec_fast_insert(db, "st_activity_events", f"""
                INSERT INTO st_activity_events (
                    event_id, start_utc, end_utc, offset_s, local_start, local_end,
                    duration_ms, event_type, media_type, item_type, end_reason,
                    context_type, container_ref, container_title, playlist_ref,
                    playlist_title, device_class, shuffle, autoplay, crossfade,
                    repeat_play, artist_id, resolved_artist, resolved_genre,
                    track_id, direct_recording_id, playlist_id, item_id,
                    library_match, match_reason,
                    start_position_ms, end_position_ms, feature_name, container_origin_type,
                    os_name, os_version, app_name, device_model
                )
                SELECT row_id, start_utc, end_utc, offset_s, local_start, local_end,
                       play_ms, 'PLAY_END', 'AUDIO', item_type, end_reason,
                       context_type, container_ref, container_title,
                       coalesce(playlist_itunes,
                                CASE WHEN upper(coalesce(context_type, '')) LIKE '%PLAYLIST%'
                                     THEN container_ref END),
                       CASE WHEN upper(coalesce(context_type, '')) LIKE '%PLAYLIST%'
                            THEN container_title END,
                       device_class, shuffle, autoplay, crossfade,
                       repeat_play, NULL, NULL, NULL,
                       NULL, NULL, NULL, NULL,
                       {sql_literal(lib_match)}, 'pending',
                       start_position_ms, end_position_ms, feature_name, container_origin_type,
                       os_name, os_version, app_name, device_model
                FROM temp.{tmp}_out
                WHERE disposition = 'included'
            """)
            db.commit()
        except Exception:
            try:
                db.rollback()
            except duckdb.Error:
                pass
            raise
        total_rows, inc_rows, inc_ms, min_day, max_day = db.execute(f"""
            SELECT count(*),
                   count(*) FILTER (WHERE disposition = 'included'),
                   sum(play_ms) FILTER (WHERE disposition = 'included'),
                   min(local_start::DATE) FILTER (WHERE disposition = 'included'),
                   max(local_start::DATE) FILTER (WHERE disposition = 'included')
            FROM temp.{tmp}_out
        """).fetchone()
        stage.ordinal = total_rows
        stage.row_id = base_row_id + total_rows
        if inc_rows:
            stage.expected["activity_ms"] += inc_ms
            stage.expected["activity_ms_rows"] += inc_rows
            stage.day(min_day)
            stage.day(max_day)
    finally:
        for name in temps:
            if shared is not None and name == tmp and shared.csv_data.get("activity", {}).get("table") == tmp:
                continue
            db.execute(f"DROP TABLE IF EXISTS temp.{name}")


def _ingest_daily_fast(stage, path, shared=None):
    """DuckDB-vectorized Daily Tracks ingest with exact Python parity fallback."""
    header, col_index = _validate_csv_header(path, "daily")
    db = stage.db
    for tbl in ("source_rows", "observations", "daily_track_counts", "track_identifiers"):
        stage.flush(tbl)
    wanted = [
        ("media_raw", "Media type"),
        ("desc_raw", "Track Description"),
        ("date_raw", "Date Played"),
        ("plays_raw", "Play Count"),
        ("skips_raw", "Skip Count"),
        ("ms_raw", "Play Duration Milliseconds"),
        ("hours_raw", "Hours"),
        ("track_id_raw", "Track Identifier"),
        ("track_ref_raw", "Track Reference"),
        ("end_reason_raw", "End Reason Type"),
        ("source_type_raw", "Source Type"),
    ]
    tmp = "_fast_daily"
    temps = [tmp, f"{tmp}_desc", f"{tmp}_hrs", f"{tmp}_txt", f"{tmp}_out"]
    try:
        if shared is not None:
            extra, column_map = _shared_csv_layout(
                header, col_index, wanted, _shared_csv_extra_indices("daily", header, col_index)
            )
        else:
            extra, column_map = (), {}
        _load_csv_temp(db, tmp, path, header, col_index, wanted, extra_columns=extra)
        if shared is not None:
            shared.csv_data["daily"] = {
                "table": tmp, "header": list(header), "columns": column_map,
            }
        # Distinct media/description/hours/text lookups via Python for 100% parity.
        media_vals = [r[0] for r in db.execute(f"SELECT DISTINCT media_raw FROM temp.{tmp} WHERE media_raw IS NOT NULL").fetchall()]
        non_audio_media = {v for v in media_vals if library.clean_display(v).upper() != "AUDIO"}

        desc_vals = [r[0] for r in db.execute(f"SELECT DISTINCT desc_raw FROM temp.{tmp} WHERE desc_raw IS NOT NULL").fetchall()]
        db.execute(f"DROP TABLE IF EXISTS temp.{tmp}_desc")
        db.execute(f"""
            CREATE TEMP TABLE {tmp}_desc(
                raw VARCHAR, is_radio BOOLEAN, cleaned VARCHAR,
                title VARCHAR, artist VARCHAR, title_key VARCHAR, artist_key VARCHAR
            )
        """)
        if desc_vals:
            desc_rows = []
            for raw in desc_vals:
                disp = library.clean_display(raw)
                is_radio = disp in daily_tracks.EXPLICIT_APPLE_RADIO_STATIONS
                cleaned = text(raw)
                split = daily_tracks.split_description(cleaned) if cleaned is not None else None
                artist, title = split if split else (None, None)
                desc_rows.append((
                    raw, is_radio, cleaned, title, artist,
                    (library.normalize_text(title) or None) if title is not None else None,
                    (library.normalize_text(artist) or None) if artist is not None else None,
                ))
            insert_rows(db, f"{tmp}_desc", desc_rows, threshold=64)

        hrs_vals = [r[0] for r in db.execute(f"SELECT DISTINCT hours_raw FROM temp.{tmp}").fetchall()]
        db.execute(f"DROP TABLE IF EXISTS temp.{tmp}_hrs")
        db.execute(f"CREATE TEMP TABLE {tmp}_hrs(raw VARCHAR, parsed UTINYINT[], reason VARCHAR)")
        hrs_rows = []
        for raw in hrs_vals:
            vals, reason = daily_tracks.hours(raw)
            hrs_rows.append((raw, vals, reason))
        if hrs_rows:
            insert_rows(db, f"{tmp}_hrs", hrs_rows, threshold=64)

        txt_cols = ("track_id_raw", "track_ref_raw", "end_reason_raw", "source_type_raw")
        nonascii_union = " UNION ".join(
            f"SELECT {c} AS v FROM temp.{tmp} WHERE {c} IS NOT NULL AND strlen({c}) <> length({c})"
            for c in txt_cols
        )
        nonascii_vals = [r[0] for r in db.execute(nonascii_union).fetchall()]
        db.execute(f"DROP TABLE IF EXISTS temp.{tmp}_txt")
        db.execute(f"CREATE TEMP TABLE {tmp}_txt(raw VARCHAR, cleaned VARCHAR)")
        if nonascii_vals:
            insert_rows(db, f"{tmp}_txt", ((v, text(v)) for v in nonascii_vals), threshold=64)

        def clean_sql(col):
            return (
                f"CASE WHEN strlen({col}) = length({col}) "
                f"THEN NULLIF(NULLIF(trim({col}, {_ASCII_WS_SQL}), ''), 'N/A') "
                f"ELSE (SELECT t.cleaned FROM temp.{tmp}_txt t WHERE t.raw = {col}) END"
            )

        def counter_sql(col):
            t = f"trim({col}, {_ASCII_WS_SQL})"
            return (
                f"CASE WHEN {col} IS NOT NULL AND strlen({col}) = length({col}) "
                f"AND regexp_matches({t}, '{_INT_FAST_RE}') "
                f"THEN TRY_CAST({t} AS BIGINT) ELSE NULL END"
            )

        non_audio_sql = (
            f"media_raw IN ({', '.join(sql_literal(v) for v in non_audio_media)})"
            if non_audio_media else "FALSE"
        )
        base_row_id = stage.row_id
        source_id = stage.source_id
        date_t = f"trim(date_raw, {_ASCII_WS_SQL})"
        parsed_day_sql = (
            f"CASE WHEN date_raw IS NOT NULL AND strlen(date_raw) = length(date_raw) "
            f"AND regexp_matches({date_t}, '^[0-9]{{8}}$') "
            f"THEN TRY_STRPTIME({date_t}, '%Y%m%d')::DATE ELSE NULL END"
        )

        db.execute(f"DROP TABLE IF EXISTS temp.{tmp}_out")
        db.execute(f"""
            CREATE TEMP TABLE {tmp}_out AS
            WITH parsed AS (
                SELECT
                    r.rowid + 1 AS ordinal,
                    {base_row_id} + r.rowid + 1 AS row_id,
                    ({non_audio_sql}) OR r.media_raw IS NULL AS is_non_audio,
                    coalesce(d.is_radio, FALSE) AS is_radio,
                    ({parsed_day_sql}) AS source_day,
                    ({counter_sql('r.plays_raw')}) AS plays_val,
                    ({counter_sql('r.skips_raw')}) AS skips_val,
                    ({counter_sql('r.ms_raw')}) AS ms_val,
                    (r.plays_raw IS NOT NULL AND r.plays_raw <> '') AS plays_truthy,
                    (r.skips_raw IS NOT NULL AND r.skips_raw <> '') AS skips_truthy,
                    (r.ms_raw IS NOT NULL AND r.ms_raw <> '') AS ms_truthy,
                    h.parsed AS reported_hours,
                    h.reason AS day_reason,
                    d.cleaned AS desc_clean,
                    d.title, d.artist, d.title_key, d.artist_key,
                    ({clean_sql('r.track_id_raw')}) AS raw_track_id,
                    ({clean_sql('r.track_ref_raw')}) AS track_reference,
                    ({clean_sql('r.end_reason_raw')}) AS end_reason,
                    ({clean_sql('r.source_type_raw')}) AS source_type
                FROM temp.{tmp} r
                LEFT JOIN temp.{tmp}_desc d ON d.raw IS NOT DISTINCT FROM r.desc_raw
                LEFT JOIN temp.{tmp}_hrs h ON h.raw IS NOT DISTINCT FROM r.hours_raw
            ),
            issues AS (
                SELECT *,
                    CASE WHEN plays_val IS NULL
                         THEN CASE WHEN plays_truthy THEN 'invalid_plays' ELSE 'missing_plays' END END AS iss_plays,
                    CASE WHEN skips_val IS NULL
                         THEN CASE WHEN skips_truthy THEN 'invalid_skips' ELSE 'missing_skips' END END AS iss_skips,
                    CASE WHEN ms_val IS NULL
                         THEN CASE WHEN ms_truthy THEN 'invalid_reported_ms' ELSE 'missing_reported_ms' END END AS iss_ms,
                    CASE WHEN reported_hours IS NULL THEN day_reason END AS iss_hrs
                FROM parsed
            )
            SELECT *,
                CASE
                    WHEN is_non_audio THEN 'excluded'
                    WHEN is_radio THEN 'excluded'
                    WHEN source_day IS NULL THEN 'invalid'
                    WHEN plays_val IS NULL AND skips_val IS NULL AND ms_val IS NULL THEN 'invalid'
                    ELSE 'included'
                END AS disposition,
                CASE
                    WHEN is_non_audio THEN 'non_audio'
                    WHEN is_radio THEN 'radio'
                    WHEN source_day IS NULL THEN 'invalid_date'
                    WHEN plays_val IS NULL AND skips_val IS NULL AND ms_val IS NULL
                         THEN NULLIF(concat_ws(',', iss_plays, iss_skips, iss_ms), '')
                    ELSE NULLIF(concat_ws(',', iss_plays, iss_skips, iss_ms, iss_hrs), '')
                END AS row_reason
            FROM issues
        """)

        db.begin()
        try:
            _exec_fast_insert(db, "st_source_rows", f"""
                INSERT INTO st_source_rows (row_id, source_id, ordinal, subrow, disposition, reason)
                SELECT row_id, {source_id}, ordinal, 0, disposition, row_reason
                FROM temp.{tmp}_out
            """)
            _exec_fast_insert(db, "st_observations", f"""
                INSERT INTO st_observations (
                    row_id, description, title, artist, album, album_artist, genre,
                    version_label, isrc, duration_ms, explicit_flag, disc_no, track_no,
                    release_date, title_key, artist_key, album_key
                )
                SELECT row_id, desc_clean, title, artist, NULL, NULL, NULL,
                       NULL, NULL, NULL, NULL, NULL, NULL,
                       NULL, title_key, artist_key, NULL
                FROM temp.{tmp}_out
                WHERE disposition = 'included'
            """)
            _exec_fast_insert(db, "st_track_identifiers", f"""
                INSERT INTO st_track_identifiers (
                    row_id, namespace, external_id, track_id, match_status, reason
                )
                SELECT row_id, 'daily_unknown', raw_track_id, NULL, 'unresolved', 'pending'
                FROM temp.{tmp}_out
                WHERE disposition = 'included' AND raw_track_id IS NOT NULL
            """)
            _exec_fast_insert(db, "st_daily_track_counts", f"""
                INSERT INTO st_daily_track_counts (
                    count_id, source_day, raw_track_id, track_reference,
                    reported_hours, end_reason, source_type, plays, skips, reported_ms,
                    artist_id, track_id, direct_recording_id, match_reason,
                    local_day, day_status, day_reason
                )
                SELECT row_id, source_day, raw_track_id, track_reference,
                       reported_hours, end_reason, source_type, plays_val, skips_val, ms_val,
                       NULL, NULL, NULL, 'pending',
                       NULL, 'unsupported', day_reason
                FROM temp.{tmp}_out
                WHERE disposition = 'included'
            """)
            db.commit()
        except Exception:
            try:
                db.rollback()
            except duckdb.Error:
                pass
            raise
        (total_rows, plays_sum, plays_rows, skips_sum, skips_rows,
         ms_sum, ms_rows, min_day, max_day) = db.execute(f"""
            SELECT count(*),
                   sum(plays_val) FILTER (WHERE disposition = 'included'),
                   count(plays_val) FILTER (WHERE disposition = 'included'),
                   sum(skips_val) FILTER (WHERE disposition = 'included'),
                   count(skips_val) FILTER (WHERE disposition = 'included'),
                   sum(ms_val) FILTER (WHERE disposition = 'included'),
                   count(ms_val) FILTER (WHERE disposition = 'included'),
                   min(source_day) FILTER (WHERE disposition = 'included'),
                   max(source_day) FILTER (WHERE disposition = 'included')
            FROM temp.{tmp}_out
        """).fetchone()
        stage.ordinal = total_rows
        stage.row_id = base_row_id + total_rows
        if plays_rows:
            stage.expected["plays"] += plays_sum
            stage.expected["plays_rows"] += plays_rows
        if skips_rows:
            stage.expected["skips"] += skips_sum
            stage.expected["skips_rows"] += skips_rows
        if ms_rows:
            stage.expected["reported_ms"] += ms_sum
            stage.expected["reported_ms_rows"] += ms_rows
        stage.day(min_day)
        stage.day(max_day)
    finally:
        for name in temps:
            if shared is not None and name == tmp and shared.csv_data.get("daily", {}).get("table") == tmp:
                continue
            db.execute(f"DROP TABLE IF EXISTS temp.{name}")


def read_rows(path, kind, shared=None):
    if path.suffix == ".zip":
        records = library.load_json_zip(path)
        if shared is not None and kind in SHARED_JSON_KINDS:
            shared.cache_json(kind, records)
        yield from records
        return
    header, _ = _validate_csv_header(path, kind)
    with path.open(encoding="utf-8-sig", newline="") as handle:
        reader = csv.reader(handle)
        next(reader, [])
        for row in reader:
            yield dict(zip(header, row))


EVIDENCE_FILES = {
    "track_play_history": rs.TRACK_PLAY_HISTORY_CSV,
    "recently_played_tracks": rs.RECENTLY_PLAYED_TRACKS_CSV,
    "container_details_album": rs.CONTAINER_DETAILS_CSV,
    "music_library": None, "itunes_lookup_us": None,
}


SUPPLEMENT_HEADERS = {
    "track_play_history": {"Track Name"},
    "recently_played_tracks": {"Track Description"},
    "container_details_album": {"Container Type", "Container Description"},
}


class UnsupportedHeaderError(ValueError):
    pass


def _parse_release_date(value):
    if not isinstance(value, str):
        return None
    return date_of(timestamps.parse_datetime(value))


def _music_file_provenance(raw):
    is_cloud = raw.get("isCloud")
    has_local = raw.get("hasLocalFile")
    cloud = is_cloud if isinstance(is_cloud, bool) else None
    local = has_local if isinstance(has_local, bool) else None
    if cloud is True and local is True:
        return "local_and_cloud"
    if local is True:
        return "local_file"
    if cloud is True:
        return "cloud_only"
    return None


def _load_music_snapshot_v2(path):
    """Single-pass Music snapshot loader retaining local/cloud provenance."""
    payload = rs._load_json_file(path)
    if not isinstance(payload, dict):
        raise rs.RecordingSourcesError("Music snapshot must be a JSON object")
    if (isinstance(payload.get("schemaVersion"), bool)
            or payload.get("schemaVersion") != rs.MUSIC_SNAPSHOT_VERSION):
        raise rs.RecordingSourcesError("Unsupported Music snapshot schemaVersion")
    tracks = payload.get("tracks")
    if not isinstance(tracks, list):
        raise rs.RecordingSourcesError("Music snapshot tracks must be a list")
    rows = []
    for raw in tracks:
        if not isinstance(raw, dict):
            raise rs.RecordingSourcesError("Music snapshot tracks must be objects")
        title = raw.get("title")
        if title is not None and not isinstance(title, str):
            raise rs.RecordingSourcesError("Invalid Music snapshot track field")
        clean_title = rs._clean_text(title)
        if clean_title is None:
            continue
        for field in ("artist", "album", "genre"):
            value = raw.get(field)
            if value is not None and not isinstance(value, str):
                raise rs.RecordingSourcesError("Invalid Music snapshot track field")
        dur = raw.get("durationMs")
        if dur is not None and (isinstance(dur, bool) or not isinstance(dur, int) or dur < 0):
            raise rs.RecordingSourcesError("Invalid Music snapshot track field")
        rows.append({
            "title": clean_title,
            "artist": rs._clean_text(raw.get("artist")),
            "album": rs._clean_text(raw.get("album")),
            "genre": rs._trusted_genre(raw.get("genre")),
            "duration_ms": rs._nonnegative_int(dur),
            "isrc": None,
            "catalog_id": None,
            "explicit_flag": None,
            "disc_no": None,
            "track_no": None,
            "release_date": None,
            "file_provenance": _music_file_provenance(raw),
            "source": rs.SOURCE_MUSIC_LIBRARY,
        })
    return rows


def _load_itunes_cache_v2(path):
    """Single-pass US iTunes cache loader keeping explicitness, positions, and release dates."""
    payload = rs._load_json_file(path)
    if not isinstance(payload, dict):
        raise rs.RecordingSourcesError("iTunes cache must be a JSON object")
    if (isinstance(payload.get("schemaVersion"), bool)
            or payload.get("schemaVersion") != rs.ITUNES_CACHE_VERSION
            or payload.get("provider") != rs.ITUNES_PROVIDER
            or not isinstance(payload.get("entries"), dict)):
        raise rs.RecordingSourcesError("Unsupported iTunes cache schema or payload")
    rows = []
    explicit_by_id = {}
    conflicts = set()
    for key, raw in payload["entries"].items():
        if not isinstance(key, str) or not isinstance(raw, dict):
            continue
        if (raw.get("provider") != rs.ITUNES_PROVIDER
                or not isinstance(raw.get("scope"), str)
                or raw["scope"].strip().lower() != "us"
                or raw.get("status") != "ok"):
            continue
        cid = rs._catalog_id(raw.get("catalogId"))
        if cid is None or key != f"{rs.ITUNES_PROVIDER}:us:{cid}":
            continue
        attrs = raw.get("attributes")
        if (not isinstance(attrs, dict)
                or rs._catalog_id(attrs.get("trackId")) != cid
                or attrs.get("kind") != "song"
                or attrs.get("country") != "USA"):
            continue
        clean_title = rs._clean_text(attrs.get("trackName"))
        clean_artist = rs._clean_text(attrs.get("artistName"))
        if clean_title is None or clean_artist is None:
            continue
        dur = attrs.get("trackTimeMillis")
        if isinstance(dur, bool) or not isinstance(dur, int) or dur <= 0:
            continue
        raw_exp = attrs.get("trackExplicitness")
        exp = True if raw_exp == "explicit" else (False if raw_exp in ("notExplicit", "cleaned") else None)
        if exp is not None:
            if cid in explicit_by_id and explicit_by_id[cid] != exp:
                conflicts.add(cid)
            else:
                explicit_by_id[cid] = exp
        rows.append({
            "title": clean_title,
            "artist": clean_artist,
            "album": rs._clean_text(attrs.get("collectionName")),
            "genre": rs._trusted_genre(attrs.get("primaryGenreName")),
            "duration_ms": rs._nonnegative_int(dur),
            "isrc": rs._canonical_isrc(attrs.get("isrc")),
            "catalog_id": cid,
            "explicit_flag": exp,
            "disc_no": rs._positive_int(attrs.get("discNumber")),
            "track_no": rs._positive_int(attrs.get("trackNumber")),
            "release_date": _parse_release_date(attrs.get("releaseDate")),
            "file_provenance": None,
            "source": rs.SOURCE_ITUNES_LOOKUP_US,
        })
    if conflicts:
        for row in rows:
            if row["catalog_id"] in conflicts:
                row["explicit_flag"] = None
    return rows


def supplemental_rows(path, kind):
    # JSON ordinals refer to validated adapter outputs, before candidate deduplication.
    if kind == "music_library":
        yield from _load_music_snapshot_v2(path)
    elif kind == "itunes_lookup_us":
        yield from _load_itunes_cache_v2(path)
    else:
        with path.open(encoding="utf-8-sig", newline="") as handle:
            reader = csv.DictReader(handle)
            header = set(reader.fieldnames or ())
            if not SUPPLEMENT_HEADERS[kind].issubset(header):
                raise UnsupportedHeaderError(f"Unsupported {kind} header")
            yield from reader


def supplemental_observation(stage, kind, row):
    if kind in ("music_library", "itunes_lookup_us"):
        rid = stage.source_row(reason=row.get("file_provenance") if kind == "music_library" else None)
        observe(stage, rid, text(row.get("title")), text(row.get("artist")), text(row.get("album")),
                genre=text(row.get("genre")), duration_ms=duration(row.get("duration_ms")),
                isrc=text(row.get("isrc")), explicit_flag=row.get("explicit_flag"),
                disc_no=row.get("disc_no"), track_no=row.get("track_no"),
                release_date=row.get("release_date"))
        identifier(stage, rid, kind, row.get("catalog_id"))
        return
    if kind == "container_details_album":
        if (text(row.get("Container Type")) or "").upper() != "ALBUM":
            stage.source_row(disposition="excluded", reason="non_album")
            return
        desc = text(row.get("Container Description"))
        artist, album = daily_tracks.split_description(desc) or (None,None)
        observe(stage,stage.source_row(),artist=artist,album=album,description=desc)
        return
    desc = text(row.get("Track Name" if kind=="track_play_history" else "Track Description"))
    artist, title = daily_tracks.split_description(desc) or (None,None)
    rid = stage.source_row()
    observe(stage,rid,title,artist,description=desc,duration_ms=duration(row.get("Media duration in millis")))


def _read_catalog_titles(root):
    """Apple's id-to-title list. Optional: without it nothing below is inferred."""
    try:
        rows = library.load_json_zip(root / IDENTIFIER_TITLES_ZIP)
    except (OSError, ValueError, zipfile.BadZipFile):
        return {}
    return {text(row.get("Identifier")): text(row.get("Title")) for row in rows if isinstance(row, dict)}


def _add_older_catalog_ids(stage):
    """Library history names catalog ids a saved song had before Apple replaced them.

    Accept one only if no library song holds it now, history ties it to a single library
    song, and Apple's own title for the id is that song's title.
    """
    for catalog_id, refs in stage.older_catalog_ids.items():
        if catalog_id in stage.library_catalog_ids or len(refs) != 1:
            continue
        rid, title = stage.library_titles.get(next(iter(refs)), (None, None))
        if title and library.normalize_text(stage.catalog_titles.get(catalog_id)) == title:
            identifier(stage, rid, "apple_music", catalog_id)


def _finalize_import_positions(stage):
    """Emit imported playlist_items only for unique exported playlists and positions."""
    if not stage.pending_positions:
        return
    plans = []
    for source_id, ordinal, subrow, import_item_id, item_ref, entry in stage.pending_positions:
        plan = {"source_id": source_id, "ordinal": ordinal, "subrow": subrow,
                "import_item_id": import_item_id, "item_ref": item_ref, "status": None}
        if not isinstance(entry, dict):
            plan["status"] = "invalid_track_position"
        else:
            exported = text(entry.get("playlistId"))
            pos = entry.get("position")
            if (exported is None or isinstance(pos, bool) or not isinstance(pos, int)
                    or pos < 0 or pos >= _MAX_PLAYLIST_POSITION):
                plan["status"] = "invalid_track_position"
            else:
                matches = stage.imported_playlists.get(exported, [])
                if not matches:
                    plan["status"] = "missing_exported_playlist"
                elif len(matches) > 1:
                    plan["status"] = "ambiguous_exported_playlist"
                else:
                    playlist_id, explicit_items = matches[0]
                    if explicit_items:
                        plan["status"] = "explicit_playlist_items"
                    else:
                        plan["playlist_id"] = playlist_id
                        plan["position"] = pos + 1
        plans.append(plan)
    position_counts = Counter(
        (p["playlist_id"], p["position"]) for p in plans if p["status"] is None
    )
    accepted_playlists = set()
    for plan in plans:
        if plan["status"] is None and position_counts[(plan["playlist_id"], plan["position"])] > 1:
            plan["status"] = "duplicate_position"
        if plan["status"] is None:
            accepted_playlists.add(plan["playlist_id"])
            row_id = stage.source_row_at(plan["source_id"], plan["ordinal"], plan["subrow"])
            stage.add("playlist_items", row_id=row_id, playlist_id=plan["playlist_id"],
                      position=plan["position"], item_ref=plan["item_ref"],
                      import_item_id=plan["import_item_id"], track_id=None, match_reason="pending")
        else:
            stage.source_row_at(plan["source_id"], plan["ordinal"], plan["subrow"],
                                disposition="excluded", reason=plan["status"])
    if accepted_playlists:
        stage.flush("playlists")
        stage.db.execute(
            "UPDATE st_playlists SET items_available=TRUE "
            "WHERE playlist_id IN (SELECT unnest(?))",
            [sorted(accepted_playlists)],
        )


def ingest(stage, root, supplements=None, progress=None, shared=None):
    files = dict(FILES)
    explicit = supplements or {}
    if supplements is not None:
        if supplements.keys() - EVIDENCE_FILES.keys():
            raise ValueError("Unsupported evidence source")
        files.update(EVIDENCE_FILES)
        files.update(supplements)
    stage.catalog_titles = _read_catalog_titles(root)
    expected = {}
    total_sources = len(files)
    for source_id, (kind, filename) in enumerate(files.items(), 1):
        _emit(progress, f"ingest:{kind}", 0.50 * (source_id - 1) / total_sources)
        stage.source_id = source_id
        stage.ordinal = stage.children = 0
        stage.first = stage.last = None
        if not filename:
            path = None
        elif kind in explicit:
            candidate = Path(filename)
            path = candidate if candidate.is_absolute() else candidate.resolve()
        else:
            path = root / filename
        state = "available" if path and path.is_file() else "missing"
        used_fast = False
        if state == "available" and kind in ("activity", "daily"):
            saved_row_id = stage.row_id
            saved_expected = Counter(stage.expected)
            saved_first, saved_last = stage.first, stage.last
            try:
                if kind == "activity":
                    _ingest_activity_fast(stage, path, shared=shared)
                else:
                    _ingest_daily_fast(stage, path, shared=shared)
                used_fast = True
            except (duckdb.Error, OSError, ValueError, csv.Error):
                # Clean up any partial fast-path rows before falling back to row-by-row consume().
                _rollback_fast_ingest(
                    stage, kind, saved_row_id, saved_expected, saved_first, saved_last
                )
                used_fast = False
        if state == "available" and not used_fast:
            rows = supplemental_rows(path, kind) if kind in EVIDENCE_FILES else read_rows(path, kind, shared=shared)
            with closing(rows):
                while True:
                    try:
                        row = next(rows)
                    except StopIteration:
                        break
                    except UnsupportedHeaderError:
                        state = "unsupported"
                        break
                    except (OSError, ValueError, csv.Error, zipfile.BadZipFile):
                        if kind == "activity":
                            raise ValueError(f"Unreadable required {kind} input") from None
                        state = "partial" if stage.ordinal else "unreadable"
                        break
                    stage.ordinal += 1
                    if kind in CHILDREN:
                        children = count_children(kind, row)
                        if children:
                            stage.child_counts[source_id, stage.ordinal] = children
                            stage.children += children
                    if kind in EVIDENCE_FILES:
                        supplemental_observation(stage, kind, row)
                    else:
                        consume(stage, kind, row)
        if kind == "tracks":
            stage.has_library = state in ("available", "partial")
        rule = {"activity": "local_start", "daily": "source_day_unallocated"}.get(kind, "utc")
        if kind in EVIDENCE_FILES:
            rule = "evidence_only"
        count = stage.ordinal if state in ("available", "partial") else None
        stage.add("sources", source_id=source_id, source_kind=kind, part=0, availability=state,
                  date_rule=rule, rows_seen=count, first_day=stage.first, last_day=stage.last)
        expected[kind] = dict(rows=count, children=stage.children, availability=state)
        detail = f"{count} rows" if count is not None else state
        _emit(progress, f"ingest:{kind}", 0.50 * source_id / total_sources, detail)
    _finalize_import_positions(stage)
    _add_older_catalog_ids(stage)
    return expected


def reconcile(db, expected, totals, child_counts):
    """Each included top-level or child position must own exactly one appropriate fact."""
    actual = db.execute("""
        SELECT source_id, ordinal, count(*), max(subrow)
        FROM source_rows WHERE subrow > 0 GROUP BY source_id, ordinal
    """).fetchall()
    if len(actual) != len(child_counts) or any(
        n != last or n != child_counts.get((source, ordinal))
        for source, ordinal, n, last in actual
    ):
        raise ValueError("Unbalanced nested positions")
    unions = []
    for table in set(FACTS.values()) | set(CHILDREN.values()):
        key = {"activity_events": "event_id", "daily_track_counts": "count_id"}.get(table, "row_id")
        unions.append(f"SELECT {key} AS row_id, '{table}' AS destination FROM {table}")
    unions.append("""SELECT row_id,'observations' FROM observations JOIN source_rows USING(row_id)
                     JOIN sources USING(source_id) WHERE date_rule='evidence_only'""")
    rows = db.execute(f"""
        WITH facts AS ({" UNION ALL ".join(unions)})
        SELECT source_kind, subrow > 0, disposition, destination, count(*)
        FROM source_rows JOIN sources USING (source_id)
        LEFT JOIN facts USING (row_id) GROUP BY ALL
    """).fetchall()
    counts = Counter()
    for kind, child, disposition, table, count in rows:
        target = (CHILDREN if child else FACTS).get(kind)
        if kind in EVIDENCE_FILES:
            target = "observations"
        if (disposition == "included" and (not target or table != target)) or (
                disposition != "included" and table is not None):
            raise ValueError(f"Incorrect {kind} destination")
        counts[kind, child] += count
        if not child:
            expected[kind][disposition] = count
    for kind, info in expected.items():
        if counts[kind, False] != (info["rows"] or 0) or counts[kind, True] != info["children"]:
            raise ValueError(f"Unbalanced {kind} input")
    result = {"sources": expected}
    for field in ("activity_ms", "plays", "skips", "reported_ms"):
        table, column = ("activity_events", "duration_ms") if field == "activity_ms" else ("daily_track_counts", field)
        value, count = db.execute(f"SELECT sum({column}), count({column}) FROM {table}").fetchone()
        if value != totals.get(field) or count != totals[field + "_rows"]:
            raise ValueError(f"Unbalanced {field}")
        result[field] = value
        result[field + "_rows"] = count
    return result


def build(db, root, snapshot_id, *, resolve=False, utc_end=False, supplements=None, progress=None, shared=None):
    """Use an empty private connection. No enrichment, snapshot discovery or publication."""
    root = common.locate_activity_dir(root, [FILES["activity"]])
    keys.create(db, BULK)
    insert_rows(db, "metadata", [("schema_version", "2"), ("snapshot_id", str(snapshot_id)),
                                 ("resolver_version", "1" if resolve else "pending"), ("normalization_version", "1")])
    stage = Stage(db)
    expected = ingest(stage, root, supplements, progress=progress, shared=shared)
    stage.finish(resolve, utc_end, progress=progress)
    _emit(progress, "reconcile", 0.97)
    report = reconcile(db, expected, stage.expected, stage.child_counts)
    if resolve:
        from amstats.validation import snapshot
        report["resolution"] = snapshot.summary(db)
    _emit(progress, "reconcile", 1.0, "ok")
    return report


def compare(report, audit):
    inventory = audit["inventory"]
    for kind, info in report["sources"].items():
        if kind in EVIDENCE_FILES:
            continue
        if info["rows"] != inventory[kind].get("rows"):
            raise ValueError(f"Phase 1 row mismatch for {kind}")
    activity = inventory["activity"]["eligibility"]
    daily = inventory["daily"]["eligible"]
    if (report["activity_ms"] != activity["ms"] or report["activity_ms_rows"] != activity["included"]
            or report["sources"]["daily"].get("included", 0) != daily["rows"]
            or (report["plays"], report["skips"], report["reported_ms"]) !=
               (daily["plays"], daily["skips"], daily["ms"])):
        raise ValueError("Phase 1 measure mismatch")
