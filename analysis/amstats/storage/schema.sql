-- UTC TIMESTAMP columns store naive UTC instants; local_start/local_end store naive local times.
-- Reads do not depend on session TimeZone.
CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL);
CREATE TABLE sources (
  source_id BIGINT PRIMARY KEY, source_kind VARCHAR NOT NULL,
  part INTEGER NOT NULL CHECK (part >= 0),
  availability VARCHAR NOT NULL CHECK (availability IN
    ('available','partial','missing','unreadable','unsupported')),
  date_rule VARCHAR NOT NULL, first_day DATE, last_day DATE,
  rows_seen BIGINT CHECK (rows_seen >= 0),
  UNIQUE (source_kind, part), CHECK (first_day <= last_day)
);
CREATE TABLE source_rows (
  row_id BIGINT PRIMARY KEY, source_id BIGINT NOT NULL REFERENCES sources(source_id),
  ordinal BIGINT NOT NULL CHECK (ordinal >= 1), subrow INTEGER NOT NULL DEFAULT 0,
  disposition VARCHAR NOT NULL CHECK (disposition IN ('included','excluded','invalid')),
  reason VARCHAR, UNIQUE (source_id, ordinal, subrow),
  CHECK (subrow >= 0 AND (disposition = 'included' OR reason IS NOT NULL))
);
CREATE TABLE observations (
  row_id BIGINT PRIMARY KEY REFERENCES source_rows(row_id),
  description VARCHAR, title VARCHAR, artist VARCHAR, album VARCHAR,
  album_artist VARCHAR, genre VARCHAR, version_label VARCHAR, isrc VARCHAR,
  duration_ms BIGINT CHECK (duration_ms >= 0), explicit_flag BOOLEAN,
  disc_no INTEGER, track_no INTEGER, release_date DATE,
  title_key VARCHAR, artist_key VARCHAR, album_key VARCHAR
);

CREATE TABLE artists (
  artist_id BIGINT PRIMARY KEY, source_row BIGINT NOT NULL REFERENCES source_rows(row_id),
  catalog_artist_id VARCHAR, name VARCHAR NOT NULL, name_key VARCHAR NOT NULL
);
CREATE TABLE albums (
  album_id BIGINT PRIMARY KEY, source_row BIGINT NOT NULL REFERENCES source_rows(row_id),
  catalog_album_id VARCHAR, title VARCHAR NOT NULL, title_key VARCHAR NOT NULL,
  edition VARCHAR, release_year INTEGER, release_date DATE, compilation BOOLEAN
);
CREATE TABLE recordings (
  recording_id BIGINT PRIMARY KEY, title VARCHAR NOT NULL, title_key VARCHAR NOT NULL,
  isrc VARCHAR, duration_ms BIGINT CHECK (duration_ms >= 0)
);
CREATE TABLE tracks (
  track_id BIGINT PRIMARY KEY, source_row BIGINT NOT NULL REFERENCES source_rows(row_id),
  album_id BIGINT REFERENCES albums(album_id),
  recording_id BIGINT REFERENCES recordings(recording_id),
  title VARCHAR, title_key VARCHAR, version_label VARCHAR, genre VARCHAR,
  disc_no INTEGER, track_no INTEGER, duration_ms BIGINT CHECK (duration_ms >= 0),
  explicit_flag BOOLEAN, recording_status VARCHAR NOT NULL CHECK
    (recording_status IN ('confirmed','probable','ambiguous','unresolved')),
  recording_reason VARCHAR NOT NULL,
  CHECK ((recording_status = 'confirmed') = (recording_id IS NOT NULL))
);
CREATE TABLE track_artists (
  track_id BIGINT REFERENCES tracks(track_id), credit_no INTEGER,
  artist_id BIGINT REFERENCES artists(artist_id), credited_as VARCHAR,
  credit_role VARCHAR NOT NULL, PRIMARY KEY (track_id, credit_no),
  CHECK (artist_id IS NOT NULL OR credited_as IS NOT NULL)
);
CREATE TABLE album_artists (
  album_id BIGINT REFERENCES albums(album_id), credit_no INTEGER,
  artist_id BIGINT REFERENCES artists(artist_id), credited_as VARCHAR,
  credit_role VARCHAR NOT NULL, PRIMARY KEY (album_id, credit_no),
  CHECK (artist_id IS NOT NULL OR credited_as IS NOT NULL)
);
CREATE TABLE track_identifiers (
  row_id BIGINT REFERENCES source_rows(row_id), namespace VARCHAR,
  external_id VARCHAR CHECK (length(external_id) > 0),
  track_id BIGINT REFERENCES tracks(track_id),
  match_status VARCHAR NOT NULL CHECK (match_status IN ('confirmed','source_only','ambiguous','unresolved')),
  reason VARCHAR NOT NULL,
  CHECK ((track_id IS NOT NULL) = (match_status IN ('confirmed','source_only'))),
  PRIMARY KEY (row_id, namespace, external_id)
);

-- Saved songs. Plays, playlists and transactions link to these.
CREATE TABLE library_tracks (
  item_id BIGINT PRIMARY KEY,
  row_id BIGINT NOT NULL UNIQUE REFERENCES source_rows(row_id),
  library_ref VARCHAR, catalog_refs VARCHAR[], track_id BIGINT REFERENCES tracks(track_id),
  added_at TIMESTAMP, added_day DATE, last_played_at TIMESTAMP,
  release_year INTEGER, file_format VARCHAR, purchased BOOLEAN,
  playlist_only BOOLEAN, compilation BOOLEAN, checked_flag BOOLEAN, favorite BOOLEAN,
  metadata_plays BIGINT CHECK (metadata_plays >= 0),
  metadata_skips BIGINT CHECK (metadata_skips >= 0),
  icloud_added_at TIMESTAMP, last_skipped_at TIMESTAMP, composer VARCHAR
);
CREATE TABLE library_albums (
  item_id BIGINT PRIMARY KEY,
  row_id BIGINT NOT NULL UNIQUE REFERENCES source_rows(row_id),
  library_ref VARCHAR, catalog_ref VARCHAR, catalog_refs VARCHAR[],
  album_id BIGINT REFERENCES albums(album_id),
  added_at TIMESTAMP, added_day DATE, favorite BOOLEAN
);
CREATE TABLE library_artists (
  item_id BIGINT PRIMARY KEY,
  row_id BIGINT NOT NULL UNIQUE REFERENCES source_rows(row_id),
  library_ref VARCHAR, catalog_ref VARCHAR, catalog_refs VARCHAR[],
  artist_id BIGINT REFERENCES artists(artist_id),
  added_at TIMESTAMP, added_day DATE, favorite BOOLEAN
);
-- Songs offered to Apple Music by a library import. Not proof of library membership.
CREATE TABLE import_tracks (
  import_item_id BIGINT PRIMARY KEY,
  row_id BIGINT NOT NULL UNIQUE REFERENCES source_rows(row_id),
  library_ref VARCHAR, track_id BIGINT REFERENCES tracks(track_id),
  match_state VARCHAR, library_state VARCHAR,
  matched_id_count INTEGER CHECK (matched_id_count >= 0)
);
CREATE TABLE playlists (
  playlist_id BIGINT PRIMARY KEY,
  row_id BIGINT NOT NULL UNIQUE REFERENCES source_rows(row_id),
  playlist_ref VARCHAR, exported_ref VARCHAR, parent_ref VARCHAR, title VARCHAR, container_type VARCHAR, imported BOOLEAN NOT NULL,
  added_at TIMESTAMP, modified_at TIMESTAMP, last_played_at TIMESTAMP,
  favorite BOOLEAN, shared BOOLEAN, collaboration_type VARCHAR, items_available BOOLEAN,
  public_ref VARCHAR
);
CREATE TABLE playlist_items (
  row_id BIGINT PRIMARY KEY REFERENCES source_rows(row_id),
  playlist_id BIGINT NOT NULL REFERENCES playlists(playlist_id),
  position INTEGER NOT NULL CHECK (position >= 1),
  item_ref VARCHAR, item_id BIGINT REFERENCES library_tracks(item_id),
  import_item_id BIGINT REFERENCES import_tracks(import_item_id),
  track_id BIGINT REFERENCES tracks(track_id), match_reason VARCHAR NOT NULL,
  UNIQUE (playlist_id, position), CHECK (item_id IS NULL OR import_item_id IS NULL)
);
CREATE TABLE favorites (
  row_id BIGINT PRIMARY KEY REFERENCES source_rows(row_id),
  target_ref VARCHAR, track_id BIGINT REFERENCES tracks(track_id),
  artist_id BIGINT REFERENCES artists(artist_id), album_id BIGINT REFERENCES albums(album_id),
  playlist_id BIGINT REFERENCES playlists(playlist_id),
  favorite_type VARCHAR NOT NULL, preference VARCHAR, modified_at TIMESTAMP, modified_day DATE,
  CHECK ((track_id IS NOT NULL)::INT + (artist_id IS NOT NULL)::INT +
         (album_id IS NOT NULL)::INT + (playlist_id IS NOT NULL)::INT <= 1)
);
CREATE TABLE library_transactions (
  row_id BIGINT PRIMARY KEY REFERENCES source_rows(row_id),
  playlist_id BIGINT REFERENCES playlists(playlist_id),
  playlist_ref VARCHAR, transaction_type VARCHAR NOT NULL, occurred_at TIMESTAMP, transaction_day DATE,
  device_model VARCHAR, os_family VARCHAR, os_version VARCHAR
);
CREATE TABLE transaction_items (
  row_id BIGINT PRIMARY KEY REFERENCES source_rows(row_id),
  transaction_id BIGINT NOT NULL REFERENCES library_transactions(row_id),
  operation VARCHAR NOT NULL, position INTEGER NOT NULL CHECK (position >= 1),
  parent_subrow INTEGER NOT NULL CHECK (parent_subrow >= 0),
  item_ref VARCHAR, item_id BIGINT REFERENCES library_tracks(item_id),
  UNIQUE (transaction_id, parent_subrow, operation, position)
);

CREATE TABLE activity_events (
  event_id BIGINT PRIMARY KEY REFERENCES source_rows(row_id),
  start_utc TIMESTAMP NOT NULL, end_utc TIMESTAMP,
  offset_s INTEGER NOT NULL CHECK (offset_s BETWEEN -50400 AND 50400),
  local_start TIMESTAMP NOT NULL, local_end TIMESTAMP,
  duration_ms BIGINT NOT NULL CHECK (duration_ms > 0),
  event_type VARCHAR, media_type VARCHAR, item_type VARCHAR, end_reason VARCHAR,
  context_type VARCHAR, container_ref VARCHAR, container_title VARCHAR, playlist_ref VARCHAR, playlist_title VARCHAR, device_class VARCHAR,
  shuffle BOOLEAN, autoplay BOOLEAN, crossfade BOOLEAN, repeat_play VARCHAR,
  artist_id BIGINT REFERENCES artists(artist_id), resolved_artist VARCHAR, resolved_genre VARCHAR,
  track_id BIGINT REFERENCES tracks(track_id),
  direct_recording_id BIGINT REFERENCES recordings(recording_id),
  playlist_id BIGINT REFERENCES playlists(playlist_id),
  item_id BIGINT REFERENCES library_tracks(item_id),
  library_match VARCHAR NOT NULL CHECK (library_match IN
    ('unique','shared','ambiguous','unmatched','unavailable')),
  match_reason VARCHAR NOT NULL,
  -- As exported: a position may exceed the track length or run backwards.
  start_position_ms BIGINT, end_position_ms BIGINT,
  feature_name VARCHAR, container_origin_type VARCHAR,
  os_name VARCHAR, os_version VARCHAR, app_name VARCHAR, device_model VARCHAR,
  CHECK (track_id IS NULL OR direct_recording_id IS NULL),
  CHECK ((library_match = 'unique') = (item_id IS NOT NULL)),
  CHECK ((end_utc IS NULL) = (local_end IS NULL))
);
CREATE TABLE daily_track_counts (
  count_id BIGINT PRIMARY KEY REFERENCES source_rows(row_id),
  source_day DATE NOT NULL, raw_track_id VARCHAR, track_reference VARCHAR,
  reported_hours UTINYINT[], end_reason VARCHAR, source_type VARCHAR,
  plays BIGINT CHECK (plays >= 0), skips BIGINT CHECK (skips >= 0),
  reported_ms BIGINT CHECK (reported_ms >= 0),
  artist_id BIGINT REFERENCES artists(artist_id),
  track_id BIGINT REFERENCES tracks(track_id),
  direct_recording_id BIGINT REFERENCES recordings(recording_id),
  match_reason VARCHAR NOT NULL,
  local_day DATE, day_status VARCHAR NOT NULL CHECK (day_status IN
    ('unique','ambiguous','unmatched','unsupported')),
  day_reason VARCHAR NOT NULL,
  CHECK ((day_status = 'unique') = (local_day IS NOT NULL)),
  CHECK (track_id IS NULL OR direct_recording_id IS NULL),
  CHECK (plays IS NOT NULL OR skips IS NOT NULL OR reported_ms IS NOT NULL)
);

CREATE TABLE field_evidence (
  row_id BIGINT REFERENCES source_rows(row_id), field_name VARCHAR,
  evidence_row BIGINT REFERENCES source_rows(row_id), rule_code VARCHAR,
  direction VARCHAR CHECK (direction IN ('supports','conflicts','missing')),
  selected BOOLEAN NOT NULL, origin VARCHAR NOT NULL,
  external_id VARCHAR NOT NULL DEFAULT '',
  PRIMARY KEY (row_id, field_name, evidence_row, rule_code, direction, external_id),
  CHECK (NOT selected OR direction = 'supports')
);
CREATE TABLE duplicate_candidates (
  left_track BIGINT REFERENCES tracks(track_id), right_track BIGINT REFERENCES tracks(track_id),
  status VARCHAR NOT NULL CHECK (status IN ('confirmed','probable','ambiguous','rejected')),
  reason VARCHAR NOT NULL, duration_delta_ms BIGINT CHECK (duration_delta_ms >= 0),
  PRIMARY KEY (left_track, right_track), CHECK (left_track < right_track)
);

CREATE TABLE coverage_evidence (
  evidence_id BIGINT PRIMARY KEY,
  source_id BIGINT REFERENCES sources(source_id),
  origin VARCHAR NOT NULL CHECK (length(trim(origin)) > 0),
  rule_code VARCHAR NOT NULL CHECK (length(trim(rule_code)) > 0),
  basis VARCHAR NOT NULL CHECK (basis IN ('source','local')),
  measure VARCHAR NOT NULL CHECK (measure IN ('plays','skips','reported_ms','activity_ms')),
  first_day DATE NOT NULL,
  last_day DATE NOT NULL,
  independent BOOLEAN NOT NULL CHECK (independent),
  CHECK (basis = 'local' OR measure <> 'activity_ms'),
  CHECK (first_day <= last_day)
);

CREATE TABLE coverage (
  day DATE, basis VARCHAR CHECK (basis IN ('source','local')),
  measure VARCHAR CHECK (measure IN ('plays','skips','reported_ms','activity_ms')),
  CHECK (basis IS NOT NULL AND measure IS NOT NULL AND (basis='local' OR measure<>'activity_ms')),
  state VARCHAR NOT NULL CHECK (state IN ('complete','partial','unknown')),
  reason VARCHAR NOT NULL,
  evidence_id BIGINT REFERENCES coverage_evidence(evidence_id),
  CHECK (state <> 'complete' OR evidence_id IS NOT NULL),
  PRIMARY KEY (day, basis, measure)
);
