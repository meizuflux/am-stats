"""Isolated v2 import."""
import csv
import datetime as dt
import re
import zipfile
from collections import Counter, defaultdict
from contextlib import closing
from pathlib import Path
from amstats import common
from amstats.ingestion import recording_sources as rs
from amstats.ingestion import daily_tracks, events, library, segments, timestamps
from amstats.storage import file_io
from amstats.storage.duckdb_bulk import insert_rows

FILES = {
    "tracks": library.TRACKS_ZIP, "imports": library.IMPORT_TRACKS_ZIP,
    "albums": library.ALBUMS_ZIP, "artists": library.ARTISTS_ZIP,
    "playlists": library.PLAYLISTS_ZIP, "import_playlists": library.IMPORT_PLAYLISTS_ZIP,
    "favorites": library.FAVORITES_CSV, "transactions": library.ACTIVITY_ZIP,
    "activity": library.PLAY_ACTIVITY_CSV, "daily": library.DAILY_TRACKS_CSV,
}
FACTS = {
    "tracks": "library_items", "imports": "library_items", "albums": "library_items",
    "artists": "library_items", "playlists": "playlists", "import_playlists": "playlists",
    "favorites": "favorites", "transactions": "library_transactions",
    "activity": "activity_events", "daily": "daily_track_counts",
}
CHILDREN = {"transactions": "transaction_items", "playlists": "playlist_items",
            "import_playlists": "playlist_items"}
TABLES = ("sources", "source_rows", "observations", "artists", "albums", "recordings",
          "tracks", "track_artists", "album_artists", "track_identifiers",
          "library_items", "playlists", "playlist_items", "favorites",
          "library_transactions", "transaction_items", "activity_events", "daily_track_counts",
          "field_evidence", "duplicate_candidates")


class Stage:
    """Private unconstrained batches. Insert each constrained table once, parent first."""

    def __init__(self, db):
        self.db = db
        self.columns = {}
        self.batches = defaultdict(list)
        self.row_id = 0
        self.expected = Counter()
        self.child_counts = {}
        for table in TABLES:
            db.execute(f"CREATE TEMP TABLE st_{table} AS SELECT * FROM {table} LIMIT 0")
            self.columns[table] = [col[0] for col in db.execute(f"SELECT * FROM {table} LIMIT 0").description]

    def day(self, day):
        if day:
            self.first = min(self.first or day, day)
            self.last = max(self.last or day, day)

    def add(self, table, **fields):
        columns = self.columns[table]
        if fields.keys() - columns:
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

    def finish(self, resolve, utc_end):
        from amstats.validation import snapshot

        for table in TABLES:
            self.flush(table)
        if resolve:
            from amstats.identity import attribution
            attribution.resolve(self, utc_end)
        for table in TABLES:
            self.db.execute(f"INSERT INTO {table} SELECT * FROM st_{table}")
            if resolve:
                snapshot.compare_copy(self.db, table)
            self.db.execute(f"DROP TABLE st_{table}")
        if resolve:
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


def number(value, bits=64):
    n = daily_tracks.parse_nonnegative_int(value)
    return n if n is not None and n < 2**(bits - 1) else None


def duration(value):
    return library.parse_duration_ms(value)[0]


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
    stage.add("activity_events", event_id=rid, start_utc=start, end_utc=end,
              offset_s=library.parse_utc_offset_seconds(offset), local_start=local,
              local_end=finish, duration_ms=ms, event_type="PLAY_END", media_type="AUDIO",
              item_type=text(get("Item Type")), end_reason=text(get("End Reason Type")),
              context_type=context, container_ref=text(get("Container ID")),
              container_title=text(get("Container Name")), device_class=text(get("Device Type")),
              playlist_ref=text(get("Container iTunes Playlist ID")) or (text(get("Container ID")) if playlist else None),
              playlist_title=text(get("Container Name")) if playlist else None,
              shuffle=events.parse_flag(get("Shuffle Play"), "SHUFFLE_ON", "SHUFFLE_OFF"),
              autoplay=events.parse_flag(get("Auto Play"), "AUTO_ON", "AUTO_OFF"),
              crossfade=segments.is_crossfade_marked(row) if transition else None,
              repeat_play=repeat_upper,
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
            release_date=date_of(timestamps.parse_datetime(get("Release Date"))))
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


ITEM_FIELDS = {
    "tracks": ("track", "Track Identifier", "Favorite Status - Track"),
    "imports": ("import_track", "Imported Library Track ID", "Favorite Status - Track"),
    "artists": ("artist", "Artist Identifier", "Favorite Artist - Status"),
    "albums": ("album", "Album ID", "Favorite Album - Status"),
}


def library_item(stage, rid, kind, row):
    get = row.get
    item, ref, favorite = ITEM_FIELDS[kind]
    if kind in ("artists", "albums"):
        observe(stage, rid, artist=get("Artist Name"), album=get("Title"))
    else:
        track(stage, rid, row, kind == "imports")
    added = utc_naive(timestamps.parse_datetime(get("Date Added To Library") or get("Date Created In Library")))
    stage.day(date_of(added))
    raw = get("Catalog Identifiers - " + item.title())
    refs = list(dict.fromkeys(filter(None, map(text, raw if isinstance(raw, list) else [raw]))))
    stage.add("library_items", item_id=rid, row_id=rid, item_kind=item, library_ref=text(get(ref)),
              catalog_ref=refs[0] if len(refs)==1 else None, catalog_refs=refs or None,
              matched_id_count=len(get("Matched IDs")) if isinstance(get("Matched IDs"), list) else None,
              match_state=text(get("Match State")), library_state=text(get("Library State")),
              added_at=added, added_day=date_of(added),
              last_played_at=utc_naive(timestamps.parse_datetime(get("Last Played Date"))),
              release_year=number(get("Track Year"), 32), file_format=text(get("Audio File Extension")),
              purchased=flag(get("Is Purchased")), playlist_only=flag(get("Playlist Only Track")),
              compilation=flag(get("Is Part of Compilation")), checked_flag=flag(get("Is Checked")),
              favorite=flag(get(favorite)), metadata_plays=number(get("Track Play Count")),
              metadata_skips=number(get("Skip Count")))


def playlist(stage, rid, row, imported):
    get = row.get
    refs = get("Playlist Item Identifiers")
    added = utc_naive(timestamps.parse_datetime(get("Created Date" if imported else "Added Date")))
    stage.day(date_of(added))
    stage.add("playlists", playlist_id=rid, row_id=rid, imported=imported,
              playlist_ref=text(get("Imported Playlist ID" if imported else "Container Identifier")),
              exported_ref=text(get("Exported Playlist ID")), parent_ref=text(get("Parent Folder Identifier")),
              title=text(get("Playlist Name" if imported else "Title")), container_type=text(get("Container Type")),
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
              items_available=isinstance(refs, list))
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
    for field, operation in OPERATIONS.items():
        items = row.get(field)
        if field == "Playlist" and isinstance(items, dict):
            items = [items]
        if not isinstance(items, list):
            continue
        for pos, child in enumerate(items, 1):
            subrow += 1
            cid = stage.source_row(subrow)
            ref = text(child)
            if isinstance(child, dict):
                ref_field = {"playlist": "Container Identifier", "single_playlist": "Container Identifier",
                             "artist": "Artist Identifier", "album": "Album Identifier"}
                ref = text(child.get(ref_field.get(operation, "Track Identifier")))
                if operation == "track":
                    track(stage, cid, child, emit_identifiers=False)
                elif operation in ("playlist", "single_playlist"):
                    observe(stage, cid, child.get("Title"))
            stage.add("transaction_items", row_id=cid, transaction_id=rid, operation=operation,
                      position=pos, parent_subrow=0, item_ref=ref)
            if operation in ("playlist", "single_playlist") and isinstance(child, dict):
                nested = child.get("Playlist Item Identifiers")
                if isinstance(nested, list):
                    parent = subrow
                    for nested_position, item in enumerate(nested, 1):
                        subrow += 1
                        stage.add("transaction_items", row_id=stage.source_row(subrow), transaction_id=rid,
                                  operation="playlist_item", position=nested_position,
                                  parent_subrow=parent, item_ref=text(item))


def count_children(kind, row):
    """Count input positions before dispatch, independently of the writer."""
    if not isinstance(row, dict):
        return 0
    if kind in ("playlists", "import_playlists"):
        refs = row.get("Playlist Item Identifiers")
        return len(refs) if isinstance(refs, list) else 0
    count = 0
    for key in OPERATIONS:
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
        if kind in ITEM_FIELDS:
            library_item(stage, rid, kind, row)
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

def read_rows(path, kind):
    if path.suffix == ".zip":
        yield from library.load_json_zip(path)
        return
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
    if kind == "track_play_history":
        identifier(stage,rid,"track_play_history_reference",row.get("Track Reference"))


def ingest(stage, root, supplements=None):
    files = dict(FILES)
    explicit = supplements or {}
    if supplements is not None:
        if supplements.keys() - EVIDENCE_FILES.keys():
            raise ValueError("Unsupported evidence source")
        files.update(EVIDENCE_FILES)
        files.update(supplements)
    expected = {}
    for source_id, (kind, filename) in enumerate(files.items(), 1):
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
        if state == "available":
            rows = supplemental_rows(path, kind) if kind in EVIDENCE_FILES else read_rows(path, kind)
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


def build(db, root, snapshot_id, *, resolve=False, utc_end=False, supplements=None):
    """Use an empty private connection. No enrichment, snapshot discovery or publication."""
    root = common.locate_activity_dir(root, [FILES["activity"]])
    db.execute(Path(__file__).with_name("schema.sql").read_text())
    insert_rows(db, "metadata", [("schema_version", "2"), ("snapshot_id", str(snapshot_id)),
                                 ("resolver_version", "1" if resolve else "pending"), ("normalization_version", "1")])
    stage = Stage(db)
    expected = ingest(stage, root, supplements)
    stage.finish(resolve, utc_end)
    report = reconcile(db, expected, stage.expected, stage.child_counts)
    if resolve:
        from amstats.validation import snapshot
        report["resolution"] = snapshot.summary(db)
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
