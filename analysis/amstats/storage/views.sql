CREATE OR REPLACE VIEW v_activity AS
SELECT a.*, a.local_start::DATE AS local_day, t.album_id,
       coalesce(t.recording_id, a.direct_recording_id) AS recording_id,
       coalesce(t.recording_status,
                CASE WHEN a.direct_recording_id IS NOT NULL THEN 'confirmed' END) AS recording_status,
       t.recording_reason
FROM activity_events a LEFT JOIN tracks t ON t.track_id = a.track_id;

CREATE OR REPLACE VIEW v_counts AS
SELECT d.*, t.album_id, coalesce(t.recording_id, d.direct_recording_id) AS recording_id
FROM daily_track_counts d LEFT JOIN tracks t ON t.track_id = d.track_id;

-- Exactly one row per contributing observation. The two day bases stay separate.
CREATE OR REPLACE VIEW v_song_facts AS
SELECT event_id AS row_id, track_id, recording_id,
       CASE WHEN recording_id IS NULL THEN track_id END AS standalone_track_id,
       artist_id, local_day AS day, 'local' AS basis, duration_ms AS activity_ms,
       NULL::BIGINT AS plays, NULL::BIGINT AS skips, NULL::BIGINT AS reported_ms,
       NULL::VARCHAR AS day_status, match_reason
FROM v_activity
UNION ALL
SELECT count_id, track_id, recording_id,
       CASE WHEN recording_id IS NULL THEN track_id END,
       artist_id, source_day, 'source', NULL, plays, skips, reported_ms, day_status, match_reason
FROM v_counts;

-- Local-day projection: activity events plus daily counts uniquely allocated to local_day.
-- Unallocated daily rows (local_day IS NULL) stay in v_unallocated and affect local coverage.
CREATE OR REPLACE VIEW v_local_song_facts AS
SELECT event_id AS row_id, track_id, recording_id,
       CASE WHEN recording_id IS NULL THEN track_id END AS standalone_track_id,
       artist_id, local_day AS day, 'local' AS basis, duration_ms AS activity_ms,
       NULL::BIGINT AS plays, NULL::BIGINT AS skips, NULL::BIGINT AS reported_ms,
       NULL::VARCHAR AS day_status, match_reason
FROM v_activity
UNION ALL
SELECT count_id, track_id, recording_id,
       CASE WHEN recording_id IS NULL THEN track_id END,
       artist_id, local_day, 'local', NULL, plays, skips, reported_ms, day_status, match_reason
FROM v_counts
WHERE local_day IS NOT NULL;

CREATE OR REPLACE VIEW v_song_totals AS
SELECT recording_id, standalone_track_id,
       CAST(sum(plays) AS BIGINT) AS plays,
       CAST(sum(skips) AS BIGINT) AS skips,
       CAST(sum(reported_ms) AS BIGINT) AS reported_ms,
       CAST(sum(activity_ms) AS BIGINT) AS activity_ms
FROM v_song_facts WHERE recording_id IS NOT NULL OR standalone_track_id IS NOT NULL
GROUP BY recording_id, standalone_track_id;

CREATE OR REPLACE VIEW v_release_totals AS
SELECT track_id,
       CAST(sum(plays) AS BIGINT) AS plays,
       CAST(sum(skips) AS BIGINT) AS skips,
       CAST(sum(reported_ms) AS BIGINT) AS reported_ms,
       CAST(sum(activity_ms) AS BIGINT) AS activity_ms
FROM v_song_facts WHERE track_id IS NOT NULL GROUP BY track_id;

-- Track-grain rollup keeps unique and shared library matches separate without multiplying items.
CREATE OR REPLACE VIEW v_library_track_activity AS
WITH items AS (
  SELECT track_id,
         count(*) AS item_count,
         count(*) FILTER (WHERE NOT playlist_only) AS saved_item_count,
         count(*) FILTER (WHERE playlist_only) AS playlist_only_item_count,
         count(*) FILTER (WHERE playlist_only IS NULL) AS unknown_item_count
  FROM library_tracks
  WHERE track_id IS NOT NULL
  GROUP BY track_id
),
unique_ms AS (
  SELECT track_id, CAST(sum(duration_ms) AS BIGINT) AS unique_activity_ms
  FROM activity_events
  WHERE library_match = 'unique' AND track_id IS NOT NULL
  GROUP BY track_id
),
shared_ms AS (
  SELECT track_id, CAST(sum(duration_ms) AS BIGINT) AS shared_activity_ms
  FROM activity_events
  WHERE library_match = 'shared' AND track_id IS NOT NULL
  GROUP BY track_id
)
SELECT i.track_id,
       i.item_count,
       i.saved_item_count,
       i.playlist_only_item_count,
       i.unknown_item_count,
       u.unique_activity_ms,
       s.shared_activity_ms,
       CASE WHEN u.unique_activity_ms IS NULL AND s.shared_activity_ms IS NULL THEN NULL::BIGINT
            ELSE CAST(coalesce(u.unique_activity_ms, 0) + coalesce(s.shared_activity_ms, 0) AS BIGINT)
       END AS matched_activity_ms
FROM items i
LEFT JOIN unique_ms u USING (track_id)
LEFT JOIN shared_ms s USING (track_id);

-- Item-grain membership carries only unique item-matched activity_ms; shared matches are flagged.
CREATE OR REPLACE VIEW v_library_membership AS
SELECT i.item_id, i.track_id, i.added_day,
       CASE WHEN i.playlist_only THEN 'playlist_only'
            WHEN NOT i.playlist_only THEN 'saved' ELSE 'unknown' END AS membership,
       a.activity_ms,
       coalesce(s.shared_activity_ms IS NOT NULL, false) AS has_shared_activity
FROM library_tracks i
LEFT JOIN (
  SELECT item_id, CAST(sum(duration_ms) AS BIGINT) AS activity_ms FROM activity_events
  WHERE library_match = 'unique' GROUP BY item_id
) a USING (item_id)
LEFT JOIN (
  SELECT track_id, shared_activity_ms FROM v_library_track_activity
  WHERE shared_activity_ms IS NOT NULL
) s USING (track_id);

CREATE OR REPLACE VIEW v_observed AS
WITH observations_by_day AS (
  SELECT local_start::DATE AS day, 'local' AS basis, 'activity_ms' AS measure,
         duration_ms AS amount FROM activity_events
  UNION ALL
  SELECT source_day, 'source', 'plays', plays FROM daily_track_counts
  UNION ALL
  SELECT source_day, 'source', 'skips', skips FROM daily_track_counts
  UNION ALL
  SELECT source_day, 'source', 'reported_ms', reported_ms FROM daily_track_counts
  UNION ALL
  SELECT local_day, 'local', 'plays', plays FROM daily_track_counts WHERE local_day IS NOT NULL
  UNION ALL
  SELECT local_day, 'local', 'skips', skips FROM daily_track_counts WHERE local_day IS NOT NULL
  UNION ALL
  SELECT local_day, 'local', 'reported_ms', reported_ms FROM daily_track_counts WHERE local_day IS NOT NULL
)
SELECT * FROM observations_by_day;

-- Required input-part availability per (basis, measure). Every part for each required kind must be available.
CREATE OR REPLACE VIEW v_measure_sources AS
WITH pairs(basis, measure, source_kind) AS (VALUES
  ('source', 'plays', 'daily'),
  ('source', 'skips', 'daily'),
  ('source', 'reported_ms', 'daily'),
  ('local', 'plays', 'daily'),
  ('local', 'plays', 'activity'),
  ('local', 'skips', 'daily'),
  ('local', 'skips', 'activity'),
  ('local', 'reported_ms', 'daily'),
  ('local', 'reported_ms', 'activity'),
  ('local', 'activity_ms', 'activity')
),
kind_status AS (
  SELECT p.basis, p.measure, p.source_kind,
         count(s.source_id) AS part_count,
         count(s.source_id) FILTER (WHERE s.availability = 'available') AS available_parts,
         bool_and(s.availability = 'available') AS kind_ok
  FROM pairs p LEFT JOIN sources s USING (source_kind)
  GROUP BY p.basis, p.measure, p.source_kind
)
SELECT basis, measure,
       CAST(sum(part_count) AS BIGINT) AS required_part_count,
       CAST(sum(available_parts) AS BIGINT) AS available_part_count,
       coalesce(bool_and(coalesce(part_count > 0 AND kind_ok, false)), false) AS required_sources_available
FROM kind_status
GROUP BY basis, measure;

-- Unallocated rows whose clock convention is unverified cannot be bounded to local dates.
CREATE OR REPLACE VIEW v_unallocated_local_measures AS
WITH unalloc AS (
  SELECT 'local' AS basis, 'plays' AS measure FROM daily_track_counts
  WHERE local_day IS NULL AND day_status = 'unsupported' AND plays IS NOT NULL
  UNION ALL
  SELECT 'local', 'skips' FROM daily_track_counts
  WHERE local_day IS NULL AND day_status = 'unsupported' AND skips IS NOT NULL
  UNION ALL
  SELECT 'local', 'reported_ms' FROM daily_track_counts
  WHERE local_day IS NULL AND day_status = 'unsupported' AND reported_ms IS NOT NULL
)
SELECT basis, measure, count(*) AS unallocated_row_count
FROM unalloc
GROUP BY basis, measure;

-- Unallocated rows under a verified UTC-end convention mark their offset/duration envelope
-- (plus any candidate event local_start dates for ambiguous rows) as potentially affected.
CREATE OR REPLACE VIEW v_unallocated_local_days AS
WITH back_span AS (
  SELECT CAST(least(greatest(1, coalesce((
    SELECT max(coalesce(
      least(greatest(0, datediff('day', local_start::DATE, local_end::DATE)), 14),
      least(greatest(0, CAST(duration_ms // 86400000 AS BIGINT) + 1), 14)
    ))
    FROM activity_events
    WHERE duration_ms <= 86400000
      AND (local_end IS NULL OR local_end >= local_start)
  ), 0)), 14) + 1 AS INTEGER) AS back_days
),
unalloc_days AS (
  SELECT DISTINCT source_day, 'plays' AS measure FROM daily_track_counts
  WHERE local_day IS NULL AND day_status IN ('ambiguous', 'unmatched') AND plays IS NOT NULL
  UNION
  SELECT DISTINCT source_day, 'skips' FROM daily_track_counts
  WHERE local_day IS NULL AND day_status IN ('ambiguous', 'unmatched') AND skips IS NOT NULL
  UNION
  SELECT DISTINCT source_day, 'reported_ms' FROM daily_track_counts
  WHERE local_day IS NULL AND day_status IN ('ambiguous', 'unmatched') AND reported_ms IS NOT NULL
),
envelope AS (
  SELECT unnest(generate_series(
           u.source_day - b.back_days,
           u.source_day + 1,
           INTERVAL 1 DAY
         ))::DATE AS day,
         'local' AS basis,
         u.measure
  FROM unalloc_days u CROSS JOIN back_span b
),
candidates AS (
  SELECT DISTINCT a.local_start::DATE AS day, 'local' AS basis, m.measure
  FROM daily_track_counts d
  JOIN field_evidence e ON e.row_id = d.count_id AND e.field_name = 'local_day'
  JOIN activity_events a ON a.event_id = e.evidence_row
  CROSS JOIN (VALUES ('plays'), ('skips'), ('reported_ms')) m(measure)
  WHERE d.local_day IS NULL AND d.day_status = 'ambiguous'
    AND ((m.measure = 'plays' AND d.plays IS NOT NULL)
      OR (m.measure = 'skips' AND d.skips IS NOT NULL)
      OR (m.measure = 'reported_ms' AND d.reported_ms IS NOT NULL))
)
SELECT day, basis, measure FROM envelope
UNION
SELECT day, basis, measure FROM candidates;

-- An observation proves a subtotal only. No export source currently certifies silence.
-- Preserve any explicitly certified rows (with evidence_id) across reinstalls.
DELETE FROM coverage WHERE evidence_id IS NULL;
INSERT INTO coverage (day, basis, measure, state, reason, evidence_id)
WITH bounds AS (
  SELECT basis, measure, min(day) AS lo, max(day) AS hi FROM v_observed
  WHERE amount IS NOT NULL GROUP BY ALL
),
span_bounds AS (
  SELECT min(day) AS min_day, max(day) AS max_day FROM v_observed
),
span AS (
  SELECT unnest(generate_series(min_day, max_day, INTERVAL 1 DAY))::DATE AS day
  FROM span_bounds WHERE min_day IS NOT NULL
),
pairs(basis, measure) AS (VALUES
  ('source','plays'),('source','skips'),('source','reported_ms'),
  ('local','plays'),('local','skips'),('local','reported_ms'),('local','activity_ms')
),
seen AS (SELECT DISTINCT day, basis, measure FROM v_observed WHERE amount IS NOT NULL)
SELECT s.day, p.basis, p.measure,
       CASE WHEN seen.day IS NOT NULL OR um.measure IS NOT NULL OR ud.day IS NOT NULL
            THEN 'partial' ELSE 'unknown' END,
       CASE WHEN seen.day IS NOT NULL AND (um.measure IS NOT NULL OR ud.day IS NOT NULL)
            THEN 'observed_subtotal_with_unallocated'
            WHEN seen.day IS NOT NULL THEN 'observed_subtotal'
            WHEN um.measure IS NOT NULL THEN 'unallocated_unbounded'
            WHEN ud.day IS NOT NULL THEN 'unallocated_local_day'
            WHEN b.lo IS NULL AND NOT coalesce(ms.required_sources_available, false)
            THEN 'incomplete_required_sources'
            WHEN b.lo IS NULL THEN 'no_observations'
            WHEN s.day BETWEEN b.lo AND b.hi THEN 'unverified_gap'
            ELSE 'outside_observed_range' END,
       NULL::BIGINT
FROM span s
CROSS JOIN pairs p
LEFT JOIN bounds b USING (basis, measure)
LEFT JOIN seen USING (day, basis, measure)
LEFT JOIN v_measure_sources ms USING (basis, measure)
LEFT JOIN v_unallocated_local_measures um USING (basis, measure)
LEFT JOIN v_unallocated_local_days ud ON ud.day = s.day AND ud.basis = p.basis AND ud.measure = p.measure
ON CONFLICT (day, basis, measure) DO NOTHING;

-- Parameterized range contract: callers request any calendar span and distinguish
-- observed subtotals, unallocated local impacts, internal gaps, outside-range days,
-- missing required source parts, invalid completeness evidence, and absent measures.
CREATE OR REPLACE MACRO day_measures(p_first_day, p_last_day) AS TABLE
WITH days AS (
  SELECT unnest(generate_series(p_first_day, p_last_day, INTERVAL 1 DAY))::DATE AS day
  WHERE p_first_day IS NOT NULL AND p_last_day IS NOT NULL AND p_first_day <= p_last_day
),
pairs(basis, measure) AS (VALUES
  ('source','plays'),('source','skips'),('source','reported_ms'),
  ('local','plays'),('local','skips'),('local','reported_ms'),('local','activity_ms')
),
bounds AS (
  SELECT basis, measure, min(day) AS lo, max(day) AS hi FROM v_observed
  WHERE amount IS NOT NULL GROUP BY ALL
),
totals AS (
  SELECT day, basis, measure, CAST(sum(amount) AS BIGINT) AS subtotal,
         count(*) - count(amount) AS missing
  FROM v_observed GROUP BY day, basis, measure
),
joined AS (
  SELECT d.day, p.basis, p.measure,
         t.subtotal, t.missing,
         c.state AS cov_state, c.reason AS cov_reason, c.evidence_id,
         coalesce(
           c.evidence_id IS NOT NULL
           AND ce.evidence_id IS NOT NULL
           AND ce.independent
           AND ce.basis = p.basis
           AND ce.measure = p.measure
           AND d.day BETWEEN ce.first_day AND ce.last_day,
           false
         ) AS ev_valid,
         coalesce(ms.required_sources_available, false) AS src_ok,
         (um.measure IS NOT NULL) AS unalloc_unbounded,
         (ud.day IS NOT NULL) AS unalloc_bounded,
         b.lo, b.hi
  FROM days d
  CROSS JOIN pairs p
  LEFT JOIN bounds b USING (basis, measure)
  LEFT JOIN totals t ON t.day = d.day AND t.basis = p.basis AND t.measure = p.measure
  LEFT JOIN coverage c ON c.day = d.day AND c.basis = p.basis AND c.measure = p.measure
  LEFT JOIN coverage_evidence ce ON ce.evidence_id = c.evidence_id
  LEFT JOIN v_measure_sources ms USING (basis, measure)
  LEFT JOIN v_unallocated_local_measures um USING (basis, measure)
  LEFT JOIN v_unallocated_local_days ud ON ud.day = d.day AND ud.basis = p.basis AND ud.measure = p.measure
)
SELECT day, basis, measure,
       CASE WHEN subtotal IS NOT NULL THEN CAST(subtotal AS BIGINT)
            WHEN coalesce(missing, 0) > 0 THEN NULL::BIGINT
            WHEN cov_state = 'complete' AND ev_valid AND src_ok
                 AND NOT unalloc_unbounded AND NOT unalloc_bounded THEN CAST(0 AS BIGINT)
            ELSE NULL::BIGINT END AS amount,
       CASE WHEN subtotal IS NOT NULL AND missing > 0 THEN 'partial'
            WHEN subtotal IS NOT NULL THEN
              CASE WHEN cov_state = 'complete' AND ev_valid AND src_ok
                        AND NOT unalloc_unbounded AND NOT unalloc_bounded
                   THEN 'complete' ELSE 'partial' END
            WHEN coalesce(missing, 0) > 0 AND cov_state = 'complete' THEN
              CASE WHEN NOT ev_valid THEN 'unknown'
                   WHEN unalloc_unbounded OR unalloc_bounded THEN 'partial'
                   ELSE 'partial' END
            WHEN unalloc_unbounded OR unalloc_bounded THEN 'partial'
            WHEN cov_state = 'complete' THEN
              CASE WHEN ev_valid AND src_ok THEN 'complete'
                   WHEN ev_valid AND NOT src_ok THEN 'partial'
                   ELSE 'unknown' END
            ELSE coalesce(cov_state, 'unknown') END AS state,
       CASE WHEN subtotal IS NOT NULL AND (unalloc_unbounded OR unalloc_bounded)
            THEN 'observed_subtotal_with_unallocated'
            WHEN subtotal IS NOT NULL AND cov_state = 'complete' AND NOT ev_valid
            THEN 'invalid_coverage_evidence'
            WHEN subtotal IS NOT NULL AND cov_state = 'complete' AND NOT src_ok
            THEN 'incomplete_required_sources'
            WHEN subtotal IS NOT NULL THEN coalesce(cov_reason, 'observed_subtotal')
            WHEN coalesce(missing, 0) > 0 AND cov_state = 'complete' THEN
              CASE WHEN NOT ev_valid THEN 'invalid_coverage_evidence'
                   WHEN NOT src_ok THEN 'incomplete_required_sources'
                   WHEN unalloc_unbounded OR unalloc_bounded THEN 'observed_subtotal_with_unallocated'
                   ELSE 'missing_values' END
            WHEN unalloc_unbounded THEN 'unallocated_unbounded'
            WHEN unalloc_bounded THEN 'unallocated_local_day'
            WHEN cov_state = 'complete' AND NOT ev_valid THEN 'invalid_coverage_evidence'
            WHEN cov_state = 'complete' AND NOT src_ok THEN 'incomplete_required_sources'
            WHEN cov_reason IS NOT NULL THEN
              CASE WHEN NOT src_ok AND cov_reason = 'no_observations'
                   THEN 'incomplete_required_sources' ELSE cov_reason END
            WHEN NOT src_ok AND lo IS NULL THEN 'incomplete_required_sources'
            WHEN lo IS NULL THEN 'no_observations'
            WHEN day BETWEEN lo AND hi THEN 'unverified_gap'
            ELSE 'outside_observed_range' END AS reason
FROM joined;

CREATE OR REPLACE VIEW v_day_measures AS
WITH span AS (
  SELECT min(day) AS lo, max(day) AS hi FROM (
    SELECT day FROM coverage
    UNION ALL
    SELECT day FROM v_observed WHERE amount IS NOT NULL
    UNION ALL
    SELECT day FROM v_unallocated_local_days
  )
)
SELECT dm.*
FROM span, day_measures(span.lo, span.hi) dm
WHERE span.lo IS NOT NULL;

CREATE OR REPLACE MACRO month_coverage(p_first_month, p_last_month) AS TABLE
WITH months AS (
  SELECT unnest(generate_series(
    date_trunc('month', p_first_month)::DATE,
    date_trunc('month', p_last_month)::DATE,
    INTERVAL 1 MONTH
  ))::DATE AS month_start
  WHERE p_first_month IS NOT NULL AND p_last_month IS NOT NULL
    AND date_trunc('month', p_first_month)::DATE <= date_trunc('month', p_last_month)::DATE
),
days AS (
  SELECT m.month_start,
         unnest(generate_series(m.month_start, last_day(m.month_start), INTERVAL 1 DAY))::DATE AS day
  FROM months m
),
dm AS (
  SELECT * FROM day_measures(
    date_trunc('month', p_first_month)::DATE,
    last_day(p_last_month)::DATE
  )
)
SELECT d.month_start,
       dm.basis,
       dm.measure,
       count(dm.amount) AS observed_days,
       count(*) FILTER (WHERE dm.state = 'unknown') AS unknown_days,
       count(*) FILTER (WHERE dm.reason = 'unverified_gap') AS gap_days,
       count(*) FILTER (WHERE dm.state = 'complete') = day(last_day(d.month_start)) AS complete,
       count(*) FILTER (WHERE dm.reason = 'outside_observed_range') AS outside_range_days,
       count(*) FILTER (WHERE dm.reason = 'no_observations') AS no_observation_days,
       count(*) FILTER (WHERE dm.state = 'partial') AS partial_days,
       count(*) FILTER (WHERE dm.reason IN (
         'unallocated_local_day', 'unallocated_unbounded', 'observed_subtotal_with_unallocated'
       )) AS unallocated_days,
       coalesce(bool_and(coalesce(ms.required_sources_available, false)), false) AS required_sources_available
FROM days d
JOIN dm USING (day)
LEFT JOIN v_measure_sources ms USING (basis, measure)
GROUP BY d.month_start, dm.basis, dm.measure;

CREATE OR REPLACE VIEW v_unallocated AS
SELECT count_id, source_day, day_status, day_reason, plays, skips, reported_ms
FROM v_counts WHERE local_day IS NULL;

CREATE OR REPLACE VIEW v_month_coverage AS
WITH span AS (
  SELECT date_trunc('month', min(day))::DATE AS lo,
         date_trunc('month', max(day))::DATE AS hi
  FROM v_day_measures
)
SELECT mc.*
FROM span, month_coverage(span.lo, span.hi) mc
WHERE span.lo IS NOT NULL;

CREATE OR REPLACE VIEW v_song_months AS
WITH scope AS (
  SELECT month_start,
         bool_or(complete) FILTER (WHERE measure = 'plays') AS p_complete,
         bool_or(complete) FILTER (WHERE measure = 'skips') AS s_complete,
         bool_or(complete) FILTER (WHERE measure = 'reported_ms') AS r_complete,
         max(partial_days) FILTER (WHERE measure = 'plays') AS p_partial,
         max(partial_days) FILTER (WHERE measure = 'skips') AS s_partial,
         max(partial_days) FILTER (WHERE measure = 'reported_ms') AS r_partial,
         max(observed_days) FILTER (WHERE measure = 'plays') AS p_obs,
         max(observed_days) FILTER (WHERE measure = 'skips') AS s_obs,
         max(observed_days) FILTER (WHERE measure = 'reported_ms') AS r_obs,
         max(unknown_days) FILTER (WHERE measure = 'plays') AS p_unk,
         max(unknown_days) FILTER (WHERE measure = 'skips') AS s_unk,
         max(unknown_days) FILTER (WHERE measure = 'reported_ms') AS r_unk,
         max(gap_days) FILTER (WHERE measure = 'plays') AS p_gap,
         max(gap_days) FILTER (WHERE measure = 'skips') AS s_gap,
         max(gap_days) FILTER (WHERE measure = 'reported_ms') AS r_gap,
         count(*) FILTER (WHERE measure IN ('plays', 'skips', 'reported_ms')) = 3
           AND coalesce(bool_and(required_sources_available) FILTER (WHERE measure IN ('plays', 'skips', 'reported_ms')), false) AS req_ok
  FROM v_month_coverage WHERE basis = 'source'
  GROUP BY month_start
), monthly AS (
  SELECT date_trunc('month', source_day)::DATE AS month_start, recording_id,
         CASE WHEN recording_id IS NULL THEN track_id END AS standalone_track_id,
         CAST(sum(plays) AS BIGINT) AS plays,
         CAST(sum(skips) AS BIGINT) AS skips,
         CAST(sum(reported_ms) AS BIGINT) AS reported_ms
  FROM v_counts WHERE recording_id IS NOT NULL OR track_id IS NOT NULL
  GROUP BY 1, 2, 3
), unresolved AS (
  SELECT DISTINCT date_trunc('month', source_day)::DATE AS month_start
  FROM v_counts WHERE recording_id IS NULL AND track_id IS NULL
)
SELECT m.*,
       coalesce(sc.p_complete, false) AS plays_complete,
       coalesce(sc.s_complete, false) AS skips_complete,
       coalesce(sc.r_complete, false) AS reported_ms_complete,
       u.month_start IS NULL AS attribution_complete,
       CASE WHEN coalesce(sc.p_complete, false) THEN 'complete'
            WHEN coalesce(sc.p_partial, 0) > 0 OR coalesce(sc.p_obs, 0) > 0 THEN 'partial'
            ELSE 'unknown' END AS plays_state,
       CASE WHEN coalesce(sc.s_complete, false) THEN 'complete'
            WHEN coalesce(sc.s_partial, 0) > 0 OR coalesce(sc.s_obs, 0) > 0 THEN 'partial'
            ELSE 'unknown' END AS skips_state,
       CASE WHEN coalesce(sc.r_complete, false) THEN 'complete'
            WHEN coalesce(sc.r_partial, 0) > 0 OR coalesce(sc.r_obs, 0) > 0 THEN 'partial'
            ELSE 'unknown' END AS reported_ms_state,
       coalesce(sc.p_obs, 0) AS plays_observed_days,
       coalesce(sc.p_unk, 0) AS plays_unknown_days,
       coalesce(sc.p_gap, 0) AS plays_gap_days,
       coalesce(sc.s_obs, 0) AS skips_observed_days,
       coalesce(sc.s_unk, 0) AS skips_unknown_days,
       coalesce(sc.s_gap, 0) AS skips_gap_days,
       coalesce(sc.r_obs, 0) AS reported_ms_observed_days,
       coalesce(sc.r_unk, 0) AS reported_ms_unknown_days,
       coalesce(sc.r_gap, 0) AS reported_ms_gap_days,
       coalesce(sc.req_ok, false) AS required_sources_available
FROM monthly m
LEFT JOIN scope sc ON m.month_start = sc.month_start
LEFT JOIN unresolved u ON m.month_start = u.month_start;

CREATE OR REPLACE VIEW v_song_activity_months AS
WITH scope AS (
  SELECT * FROM v_month_coverage WHERE basis = 'local' AND measure = 'activity_ms'
), monthly AS (
  SELECT date_trunc('month', day)::DATE AS month_start, recording_id, standalone_track_id,
         CAST(sum(activity_ms) AS BIGINT) AS activity_ms
  FROM v_song_facts WHERE basis = 'local' AND (recording_id IS NOT NULL OR standalone_track_id IS NOT NULL)
  GROUP BY ALL
), unresolved AS (
  SELECT DISTINCT date_trunc('month', local_day)::DATE AS month_start
  FROM v_activity
  WHERE (recording_id IS NULL AND track_id IS NULL)
     OR recording_reason = 'activity_only'
)
SELECT m.*,
       coalesce(a.complete, false) AS activity_ms_complete,
       CASE WHEN coalesce(a.complete, false) THEN 'complete'
            WHEN coalesce(a.partial_days, 0) > 0 OR coalesce(a.observed_days, 0) > 0 THEN 'partial'
            ELSE 'unknown' END AS activity_ms_state,
       coalesce(a.observed_days, 0) AS observed_days,
       coalesce(a.unknown_days, 0) AS unknown_days,
       coalesce(a.gap_days, 0) AS gap_days,
       coalesce(a.outside_range_days, 0) AS outside_range_days,
       coalesce(a.partial_days, 0) AS partial_days,
       coalesce(a.required_sources_available, false) AS required_sources_available,
       u.month_start IS NULL AS attribution_complete
FROM monthly m
LEFT JOIN scope a ON m.month_start = a.month_start
LEFT JOIN unresolved u ON m.month_start = u.month_start;

-- Only credits independently present on every placement apply without a release.
CREATE OR REPLACE VIEW v_recording_artists AS
SELECT t.recording_id, c.artist_id, c.credit_role
FROM tracks t JOIN track_artists c USING (track_id)
WHERE t.recording_id IS NOT NULL AND c.artist_id IS NOT NULL
GROUP BY t.recording_id, c.artist_id, c.credit_role
HAVING count(DISTINCT t.track_id) = (SELECT count(*) FROM tracks x WHERE x.recording_id = t.recording_id);

CREATE OR REPLACE VIEW v_fact_artists AS
SELECT row_id, artist_id FROM v_song_facts WHERE artist_id IS NOT NULL
UNION
SELECT f.row_id, c.artist_id FROM v_song_facts f JOIN track_artists c USING (track_id)
WHERE c.artist_id IS NOT NULL
UNION
SELECT f.row_id, c.artist_id FROM v_song_facts f JOIN v_recording_artists c USING (recording_id)
WHERE f.track_id IS NULL;

-- Multi-credit facts overlap across artists; totals sliced by artist are non-additive.
CREATE OR REPLACE VIEW v_artist_credit_multiplicity AS
SELECT f.row_id,
       f.track_id,
       f.recording_id,
       f.standalone_track_id,
       count(DISTINCT fa.artist_id) AS artist_count,
       count(DISTINCT fa.artist_id) > 1 AS is_multi_credit,
       count(DISTINCT fa.artist_id) > 1 AS non_additive_across_artists
FROM v_song_facts f
LEFT JOIN v_fact_artists fa USING (row_id)
GROUP BY f.row_id, f.track_id, f.recording_id, f.standalone_track_id;

CREATE OR REPLACE VIEW v_unattributed AS
SELECT basis, day, match_reason,
       CAST(sum(plays) AS BIGINT) AS plays,
       CAST(sum(skips) AS BIGINT) AS skips,
       CAST(sum(reported_ms) AS BIGINT) AS reported_ms,
       CAST(sum(activity_ms) AS BIGINT) AS activity_ms
FROM (
  SELECT basis, day, match_reason, plays, skips, reported_ms, activity_ms
  FROM v_song_facts
  WHERE track_id IS NULL AND recording_id IS NULL
  UNION ALL
  SELECT 'local' AS basis, local_day AS day, match_reason,
         NULL::BIGINT AS plays, NULL::BIGINT AS skips, NULL::BIGINT AS reported_ms,
         duration_ms AS activity_ms
  FROM v_activity
  WHERE recording_reason = 'activity_only'
)
GROUP BY ALL;

-- Report-parity v2 views (no v1 table aliases, no capability flag shims, BIGINT sums).

CREATE OR REPLACE VIEW v_coverage_bounds AS
WITH act_src AS (
  SELECT CASE
    WHEN count(*) = 0 THEN 'missing'
    WHEN bool_and(availability = 'available') THEN 'available'
    WHEN bool_or(availability IN ('available', 'partial')) THEN 'partial'
    WHEN bool_or(availability = 'unreadable') THEN 'unreadable'
    WHEN bool_or(availability = 'unsupported') THEN 'unsupported'
    ELSE 'missing'
  END AS availability
  FROM sources WHERE source_kind = 'activity'
),
day_src AS (
  SELECT CASE
    WHEN count(*) = 0 THEN 'missing'
    WHEN bool_and(availability = 'available') THEN 'available'
    WHEN bool_or(availability IN ('available', 'partial')) THEN 'partial'
    WHEN bool_or(availability = 'unreadable') THEN 'unreadable'
    WHEN bool_or(availability = 'unsupported') THEN 'unsupported'
    ELSE 'missing'
  END AS availability
  FROM sources WHERE source_kind = 'daily'
),
act_days AS (
  SELECT min(local_start::DATE) AS start_day, max(local_start::DATE) AS end_day
  FROM activity_events
),
day_days AS (
  SELECT min(source_day) AS start_day, max(source_day) AS through_day
  FROM daily_track_counts
  WHERE plays IS NOT NULL OR skips IS NOT NULL OR reported_ms IS NOT NULL
)
SELECT a.start_day AS activity_start_day,
       a.end_day AS activity_end_day,
       (a_src.availability IN ('available', 'partial')) AS activity_available,
       a_src.availability AS activity_source_availability,
       d.start_day AS daily_start_day,
       d.through_day AS daily_through_day,
       (d_src.availability IN ('available', 'partial')) AS daily_available,
       d_src.availability AS daily_source_availability,
       (SELECT value FROM metadata WHERE key = 'schema_version') AS schema_version,
       (SELECT value FROM metadata WHERE key = 'resolver_version') AS resolver_version,
       (SELECT value FROM metadata WHERE key = 'normalization_version') AS normalization_version,
       (SELECT value FROM metadata WHERE key = 'snapshot_id') AS snapshot_id
FROM act_src a_src
CROSS JOIN day_src d_src
CROSS JOIN act_days a
CROSS JOIN day_days d;

-- Shared "last eligible Daily Tracks source day" contract for Songs and song_behavior.through.
CREATE OR REPLACE VIEW v_songs_through AS
SELECT daily_start_day, daily_through_day, daily_available, daily_source_availability
FROM v_coverage_bounds;

CREATE OR REPLACE VIEW v_home_daily_activity AS
WITH events_by_day AS (
  SELECT local_day AS day, count(*) AS event_count
  FROM v_activity GROUP BY local_day
)
SELECT dm.day,
       dm.amount AS activity_ms,
       CASE WHEN dm.amount IS NOT NULL THEN coalesce(e.event_count, 0) ELSE NULL::BIGINT END AS event_count,
       dm.state,
       dm.reason
FROM v_day_measures dm
LEFT JOIN events_by_day e USING (day)
WHERE dm.basis = 'local' AND dm.measure = 'activity_ms';

CREATE OR REPLACE VIEW v_home_daily_counts AS
SELECT day,
       max(amount) FILTER (WHERE measure = 'plays') AS plays,
       max(state) FILTER (WHERE measure = 'plays') AS plays_state,
       max(reason) FILTER (WHERE measure = 'plays') AS plays_reason,
       max(amount) FILTER (WHERE measure = 'skips') AS skips,
       max(state) FILTER (WHERE measure = 'skips') AS skips_state,
       max(reason) FILTER (WHERE measure = 'skips') AS skips_reason,
       max(amount) FILTER (WHERE measure = 'reported_ms') AS reported_ms,
       max(state) FILTER (WHERE measure = 'reported_ms') AS reported_ms_state,
       max(reason) FILTER (WHERE measure = 'reported_ms') AS reported_ms_reason
FROM v_day_measures
WHERE basis = 'source'
GROUP BY day;

CREATE OR REPLACE VIEW v_home_daily_allocated AS
WITH dm AS (
  SELECT day,
         max(amount) FILTER (WHERE measure = 'plays') AS plays,
         max(state) FILTER (WHERE measure = 'plays') AS plays_state,
         max(reason) FILTER (WHERE measure = 'plays') AS plays_reason,
         max(amount) FILTER (WHERE measure = 'skips') AS skips,
         max(state) FILTER (WHERE measure = 'skips') AS skips_state,
         max(reason) FILTER (WHERE measure = 'skips') AS skips_reason,
         max(amount) FILTER (WHERE measure = 'reported_ms') AS reported_ms,
         max(state) FILTER (WHERE measure = 'reported_ms') AS reported_ms_state,
         max(reason) FILTER (WHERE measure = 'reported_ms') AS reported_ms_reason
  FROM v_day_measures
  WHERE basis = 'local'
  GROUP BY day
),
um AS (
  SELECT coalesce(bool_or(measure = 'plays'), false) AS p,
         coalesce(bool_or(measure = 'skips'), false) AS s,
         coalesce(bool_or(measure = 'reported_ms'), false) AS r
  FROM v_unallocated_local_measures
),
ud AS (
  SELECT day,
         coalesce(bool_or(measure = 'plays'), false) AS p,
         coalesce(bool_or(measure = 'skips'), false) AS s,
         coalesce(bool_or(measure = 'reported_ms'), false) AS r
  FROM v_unallocated_local_days
  GROUP BY day
)
SELECT dm.day,
       dm.plays, dm.plays_state, dm.plays_reason,
       dm.skips, dm.skips_state, dm.skips_reason,
       dm.reported_ms, dm.reported_ms_state, dm.reported_ms_reason,
       (um.p OR coalesce(ud.p, false)) AS plays_unallocated_impact,
       (um.s OR coalesce(ud.s, false)) AS skips_unallocated_impact,
       (um.r OR coalesce(ud.r, false)) AS reported_ms_unallocated_impact,
       (um.p OR um.s OR um.r OR coalesce(ud.p OR ud.s OR ud.r, false)) AS has_unallocated_impact
FROM dm
CROSS JOIN um
LEFT JOIN ud USING (day);

CREATE OR REPLACE VIEW v_home_hourly AS
SELECT local_day AS day,
       CAST(hour(local_start) AS INTEGER) AS hour,
       CAST(sum(duration_ms) AS BIGINT) AS activity_ms,
       count(*) AS event_count
FROM v_activity
GROUP BY local_day, CAST(hour(local_start) AS INTEGER);

-- Non-additive across artists; filter by a single artist_id when scoping hourly activity.
CREATE OR REPLACE VIEW v_home_artist_hourly AS
SELECT a.local_day AS day,
       CAST(hour(a.local_start) AS INTEGER) AS hour,
       fa.artist_id,
       CAST(sum(a.duration_ms) AS BIGINT) AS activity_ms,
       count(*) AS event_count
FROM v_activity a
JOIN v_fact_artists fa ON fa.row_id = a.event_id
GROUP BY a.local_day, CAST(hour(a.local_start) AS INTEGER), fa.artist_id;

-- Keyed by typed id or ref so deleted/historical playlists never collapse into NULL.
CREATE OR REPLACE VIEW v_home_top_playlists AS
SELECT CASE WHEN a.playlist_id IS NOT NULL THEN 'id:' || CAST(a.playlist_id AS VARCHAR)
            ELSE 'ref:' || a.playlist_ref END AS playlist_key,
       min(a.playlist_id) AS playlist_id,
       min(coalesce(p.playlist_ref, a.playlist_ref)) AS playlist_ref,
       coalesce(
         min(p.title),
         (array_agg(a.playlist_title ORDER BY a.start_utc DESC, a.event_id DESC)
            FILTER (WHERE a.playlist_title IS NOT NULL))[1]
       ) AS playlist_title,
       CAST(sum(a.duration_ms) AS BIGINT) AS activity_ms,
       count(*) AS event_count
FROM v_activity a
LEFT JOIN playlists p ON p.playlist_id = a.playlist_id
WHERE a.playlist_id IS NOT NULL OR a.playlist_ref IS NOT NULL
GROUP BY CASE WHEN a.playlist_id IS NOT NULL THEN 'id:' || CAST(a.playlist_id AS VARCHAR)
              ELSE 'ref:' || a.playlist_ref END;

CREATE OR REPLACE VIEW v_home_unattributed_summary AS
WITH unattr AS (
  SELECT 'local' AS basis, match_reason, item_type,
         duration_ms AS activity_ms,
         NULL::BIGINT AS plays, NULL::BIGINT AS skips, NULL::BIGINT AS reported_ms
  FROM v_activity
  WHERE (track_id IS NULL AND recording_id IS NULL)
     OR recording_reason = 'activity_only'
  UNION ALL
  SELECT 'source' AS basis, match_reason, NULL::VARCHAR AS item_type,
         NULL::BIGINT AS activity_ms, plays, skips, reported_ms
  FROM v_counts
  WHERE track_id IS NULL AND recording_id IS NULL
)
SELECT basis, match_reason, item_type,
       count(*) AS row_count,
       CAST(sum(activity_ms) AS BIGINT) AS activity_ms,
       CAST(sum(plays) AS BIGINT) AS plays,
       CAST(sum(skips) AS BIGINT) AS skips,
       CAST(sum(reported_ms) AS BIGINT) AS reported_ms
FROM unattr
GROUP BY basis, match_reason, item_type;

CREATE OR REPLACE VIEW v_day_detail_events AS
SELECT a.event_id,
       a.local_day,
       a.local_start,
       a.local_end,
       a.start_utc,
       a.end_utc,
       a.offset_s,
       a.duration_ms,
       coalesce(t.title, r.title, o.title) AS title,
       coalesce(ar.name, a.resolved_artist, o.artist) AS artist,
       coalesce(al.title, o.album) AS album,
       a.resolved_genre,
       a.item_type,
       a.end_reason,
       a.context_type,
       a.playlist_id,
       a.playlist_ref,
       a.playlist_title,
       a.track_id,
       a.recording_id,
       CASE WHEN a.recording_id IS NULL THEN a.track_id END AS standalone_track_id,
       a.artist_id,
       a.library_match,
       a.match_reason,
       a.shuffle,
       a.autoplay,
       a.crossfade
FROM v_activity a
LEFT JOIN observations o ON o.row_id = a.event_id
LEFT JOIN tracks t ON t.track_id = a.track_id
LEFT JOIN albums al ON al.album_id = a.album_id
LEFT JOIN artists ar ON ar.artist_id = a.artist_id
LEFT JOIN recordings r ON r.recording_id = a.recording_id;

-- Source basis carries exact per-source-day unallocated sums; local basis sets unallocated_* sums
-- to NULL while flagging has_unallocated_impact and counting potentially affecting rows.
CREATE OR REPLACE VIEW v_day_play_coverage AS
WITH dm AS MATERIALIZED (
  SELECT day, basis,
         max(amount) FILTER (WHERE measure = 'plays') AS plays,
         max(state) FILTER (WHERE measure = 'plays') AS plays_state,
         max(reason) FILTER (WHERE measure = 'plays') AS plays_reason,
         max(amount) FILTER (WHERE measure = 'skips') AS skips,
         max(state) FILTER (WHERE measure = 'skips') AS skips_state,
         max(reason) FILTER (WHERE measure = 'skips') AS skips_reason,
         max(amount) FILTER (WHERE measure = 'reported_ms') AS reported_ms,
         max(state) FILTER (WHERE measure = 'reported_ms') AS reported_ms_state,
         max(reason) FILTER (WHERE measure = 'reported_ms') AS reported_ms_reason
  FROM v_day_measures
  WHERE basis IN ('source', 'local')
  GROUP BY day, basis
),
b AS MATERIALIZED (SELECT * FROM v_coverage_bounds),
unalloc AS MATERIALIZED (SELECT * FROM v_unallocated),
src_unalloc AS (
  SELECT source_day AS day,
         count(*) AS unallocated_rows,
         CAST(sum(plays) AS BIGINT) AS unallocated_plays,
         CAST(sum(skips) AS BIGINT) AS unallocated_skips,
         CAST(sum(reported_ms) AS BIGINT) AS unallocated_reported_ms
  FROM unalloc
  GROUP BY source_day
),
back_span AS MATERIALIZED (
  SELECT CAST(least(greatest(1, coalesce((
    SELECT max(coalesce(
      least(greatest(0, datediff('day', local_start::DATE, local_end::DATE)), 14),
      least(greatest(0, CAST(duration_ms // 86400000 AS BIGINT) + 1), 14)
    ))
    FROM activity_events
    WHERE duration_ms <= 86400000
      AND (local_end IS NULL OR local_end >= local_start)
  ), 0)), 14) + 1 AS INTEGER) AS back_days
),
unalloc_by_src_day AS MATERIALIZED (
  SELECT source_day, day_status, count(*) AS row_count
  FROM unalloc
  GROUP BY source_day, day_status
),
unsupported_count AS (
  SELECT coalesce(sum(row_count), 0) AS n FROM unalloc_by_src_day WHERE day_status = 'unsupported'
),
um AS (
  SELECT coalesce(bool_or(measure = 'plays'), false) AS p,
         coalesce(bool_or(measure = 'skips'), false) AS s,
         coalesce(bool_or(measure = 'reported_ms'), false) AS r
  FROM v_unallocated_local_measures
),
ud AS (
  SELECT day,
         coalesce(bool_or(measure = 'plays'), false) AS p,
         coalesce(bool_or(measure = 'skips'), false) AS s,
         coalesce(bool_or(measure = 'reported_ms'), false) AS r
  FROM v_unallocated_local_days
  GROUP BY day
),
local_dm AS MATERIALIZED (
  SELECT dm.day, dm.plays, dm.skips, dm.reported_ms,
         dm.plays_state, dm.plays_reason,
         dm.skips_state, dm.skips_reason,
         dm.reported_ms_state, dm.reported_ms_reason,
         (um.p OR um.s OR um.r OR coalesce(ud.p OR ud.s OR ud.r, false)) AS has_unallocated_impact
  FROM dm
  CROSS JOIN um
  LEFT JOIN ud USING (day)
  WHERE dm.basis = 'local'
),
local_unalloc_unmatched AS (
  SELECT d.day, sum(u.row_count) AS n
  FROM local_dm d
  CROSS JOIN back_span bs
  JOIN unalloc_by_src_day u
    ON u.day_status = 'unmatched'
   AND d.day BETWEEN u.source_day - bs.back_days AND u.source_day + 1
  GROUP BY d.day
),
local_unalloc_ambiguous AS (
  SELECT day, count(*) AS n
  FROM (
    SELECT d.day, u2.count_id
    FROM local_dm d
    CROSS JOIN back_span bs
    JOIN unalloc u2
      ON u2.day_status = 'ambiguous'
     AND d.day BETWEEN u2.source_day - bs.back_days AND u2.source_day + 1
    UNION
    SELECT a.local_start::DATE AS day, u2.count_id
    FROM unalloc u2
    JOIN field_evidence e ON e.row_id = u2.count_id AND e.field_name = 'local_day'
    JOIN activity_events a ON a.event_id = e.evidence_row
    WHERE u2.day_status = 'ambiguous'
  )
  GROUP BY day
)
SELECT c.day, 'source' AS basis,
       c.plays, c.skips, c.reported_ms,
       CASE WHEN c.plays_state = 'complete' AND c.skips_state = 'complete' AND c.reported_ms_state = 'complete'
            THEN 'complete'
            WHEN c.plays_state = 'partial' OR c.skips_state = 'partial' OR c.reported_ms_state = 'partial'
                 OR c.plays_state = 'complete' OR c.skips_state = 'complete' OR c.reported_ms_state = 'complete'
            THEN 'partial'
            ELSE 'unknown' END AS state,
       CASE WHEN c.plays_reason = c.skips_reason AND c.plays_reason = c.reported_ms_reason
            THEN c.plays_reason ELSE 'mixed_coverage' END AS reason,
       c.plays_state, c.plays_reason,
       c.skips_state, c.skips_reason,
       c.reported_ms_state, c.reported_ms_reason,
       coalesce(u.unallocated_rows, 0) > 0 AS has_unallocated_impact,
       CAST(coalesce(u.unallocated_rows, 0) AS BIGINT) AS unallocated_rows,
       u.unallocated_plays,
       u.unallocated_skips,
       u.unallocated_reported_ms,
       b.daily_available,
       b.daily_through_day
FROM dm c
LEFT JOIN src_unalloc u USING (day)
CROSS JOIN b
WHERE c.basis = 'source'
UNION ALL
SELECT l.day, 'local' AS basis,
       l.plays, l.skips, l.reported_ms,
       CASE WHEN l.plays_state = 'complete' AND l.skips_state = 'complete' AND l.reported_ms_state = 'complete'
            THEN 'complete'
            WHEN l.plays_state = 'partial' OR l.skips_state = 'partial' OR l.reported_ms_state = 'partial'
                 OR l.plays_state = 'complete' OR l.skips_state = 'complete' OR l.reported_ms_state = 'complete'
            THEN 'partial'
            ELSE 'unknown' END AS state,
       CASE WHEN l.plays_reason = l.skips_reason AND l.plays_reason = l.reported_ms_reason
            THEN l.plays_reason ELSE 'mixed_coverage' END AS reason,
       l.plays_state, l.plays_reason,
       l.skips_state, l.skips_reason,
       l.reported_ms_state, l.reported_ms_reason,
       l.has_unallocated_impact,
       CASE WHEN l.has_unallocated_impact THEN CAST(uc.n + coalesce(um2.n, 0) + coalesce(ua.n, 0) AS BIGINT) ELSE CAST(0 AS BIGINT) END AS unallocated_rows,
       NULL::BIGINT AS unallocated_plays,
       NULL::BIGINT AS unallocated_skips,
       NULL::BIGINT AS unallocated_reported_ms,
       b.daily_available,
       b.daily_through_day
FROM local_dm l
CROSS JOIN unsupported_count uc
LEFT JOIN local_unalloc_unmatched um2 USING (day)
LEFT JOIN local_unalloc_ambiguous ua USING (day)
CROSS JOIN b;

CREATE OR REPLACE VIEW v_songs_catalog AS
WITH song_members AS (
  SELECT t.track_id,
         t.recording_id,
         CASE WHEN t.recording_id IS NULL THEN t.track_id END AS standalone_track_id,
         t.album_id,
         t.title,
         t.genre,
         t.recording_status,
         t.recording_reason,
         o.title AS obs_title,
         coalesce(o.artist, credit.credited_as) AS obs_artist,
         o.album AS obs_album,
         o.genre AS obs_genre,
         o.isrc AS obs_isrc
  FROM tracks t
  JOIN observations o ON o.row_id = t.source_row
  LEFT JOIN track_artists credit ON credit.track_id=t.track_id AND credit.credit_no=1
),
primary_track AS (
  SELECT m.recording_id, m.standalone_track_id,
         m.track_id, m.album_id, m.title, m.genre,
         m.recording_status, m.recording_reason,
         m.obs_title, m.obs_artist, m.obs_album, m.obs_genre, m.obs_isrc
  FROM song_members m
  QUALIFY row_number() OVER (
    PARTITION BY m.recording_id, m.standalone_track_id
    ORDER BY (m.obs_title IS NOT NULL) DESC,
             (m.obs_artist IS NOT NULL) DESC,
             (m.obs_album IS NOT NULL) DESC,
             m.track_id ASC
  ) = 1
),
release_counts AS (
  SELECT recording_id, standalone_track_id, count(*) AS release_count
  FROM song_members
  GROUP BY recording_id, standalone_track_id
),
pos_counts AS (
  SELECT m.recording_id, m.standalone_track_id, count(pi.row_id) AS playlist_position_count
  FROM song_members m
  JOIN playlist_items pi ON pi.track_id = m.track_id
  JOIN playlists p ON p.playlist_id = pi.playlist_id AND NOT p.imported
  GROUP BY m.recording_id, m.standalone_track_id
),
dup_flags AS (
  SELECT m.recording_id, m.standalone_track_id,
         bool_or(dc.status = 'probable') AS has_probable_duplicates,
         bool_or(dc.status IN ('probable', 'ambiguous')) AS has_review_candidates
  FROM song_members m
  JOIN duplicate_candidates dc ON dc.left_track = m.track_id OR dc.right_track = m.track_id
  GROUP BY m.recording_id, m.standalone_track_id
),
track_isrcs AS (
  SELECT track_id,
         CASE WHEN count(DISTINCT isrc) = 1 THEN min(isrc) END AS import_isrc
  FROM (
    SELECT li.track_id, o.isrc
    FROM import_tracks li
    JOIN observations o ON o.row_id = li.row_id
    WHERE li.track_id IS NOT NULL
      AND o.isrc IS NOT NULL
    UNION
    SELECT e.row_id AS track_id, o.isrc
    FROM field_evidence e
    JOIN observations o ON o.row_id = e.evidence_row
    WHERE ((e.rule_code = 'import_formatting_equivalent' AND e.field_name = 'recording_id')
        OR (e.rule_code = 'supplement_metadata' AND e.field_name = 'isrc' AND e.selected))
      AND o.isrc IS NOT NULL
  )
  GROUP BY track_id
),
multi AS (
  SELECT recording_id, standalone_track_id,
         coalesce(bool_or(non_additive_across_artists), false) AS non_additive_across_artists
  FROM v_artist_credit_multiplicity
  WHERE recording_id IS NOT NULL OR standalone_track_id IS NOT NULL
  GROUP BY recording_id, standalone_track_id
),
inferred_activity AS (
  SELECT recording_id, standalone_track_id,
         true AS has_inferred_activity,
         CAST(sum(activity_ms) AS BIGINT) AS inferred_activity_ms
  FROM v_song_facts
  WHERE basis = 'local'
    AND match_reason = 'local_duration_inferred'
    AND (recording_id IS NOT NULL OR standalone_track_id IS NOT NULL)
  GROUP BY recording_id, standalone_track_id
),
states AS (
  SELECT coalesce(max(CASE WHEN basis = 'source' AND measure = 'plays' THEN state END), 'unknown') AS plays_state,
         coalesce(max(CASE WHEN basis = 'source' AND measure = 'skips' THEN state END), 'unknown') AS skips_state,
         coalesce(max(CASE WHEN basis = 'source' AND measure = 'reported_ms' THEN state END), 'unknown') AS reported_ms_state,
         coalesce(max(CASE WHEN basis = 'local' AND measure = 'activity_ms' THEN state END), 'unknown') AS activity_ms_state
  FROM (
    SELECT basis, measure,
           CASE WHEN count(*) > 0 AND count(*) FILTER (WHERE state = 'complete') = count(*)
                THEN 'complete'
                WHEN count(*) FILTER (WHERE state IN ('partial', 'complete')) > 0
                THEN 'partial'
                ELSE 'unknown' END AS state
    FROM v_day_measures
    GROUP BY basis, measure
  )
)
SELECT pt.recording_id,
       pt.standalone_track_id,
       coalesce(r.title, pt.title, pt.obs_title) AS title,
       coalesce(ar.name, pt.obs_artist) AS artist,
       coalesce(al.title, pt.obs_album) AS album,
       coalesce(pt.genre, pt.obs_genre) AS genre,
       CASE WHEN rc.release_count > 1 THEN r.isrc
            ELSE coalesce(r.isrc, pt.obs_isrc, ti.import_isrc) END AS isrc,
       rc.release_count,
       coalesce(pc.playlist_position_count, 0) AS playlist_position_count,
       st.plays, st.skips, st.reported_ms, st.activity_ms,
       sv.plays_state,
       sv.skips_state,
       sv.reported_ms_state,
       sv.activity_ms_state,
       coalesce(mu.non_additive_across_artists, false) AS non_additive_across_artists,
       coalesce(df.has_probable_duplicates, false) AS has_probable_duplicates,
       coalesce(df.has_review_candidates, false) AS has_review_candidates,
       coalesce(pt.recording_status, CASE WHEN pt.recording_id IS NOT NULL THEN 'confirmed' ELSE 'unresolved' END) AS recording_status,
       pt.recording_reason,
       coalesce(pt.recording_reason IN ('activity_only', 'daily_only'), false) AS is_source_only,
       coalesce(inf.has_inferred_activity, false) AS has_inferred_activity,
       inf.inferred_activity_ms
FROM primary_track pt
CROSS JOIN states sv
LEFT JOIN v_song_totals st
  ON st.recording_id IS NOT DISTINCT FROM pt.recording_id
 AND st.standalone_track_id IS NOT DISTINCT FROM pt.standalone_track_id
LEFT JOIN inferred_activity inf
  ON inf.recording_id IS NOT DISTINCT FROM pt.recording_id
 AND inf.standalone_track_id IS NOT DISTINCT FROM pt.standalone_track_id
LEFT JOIN release_counts rc
  ON rc.recording_id IS NOT DISTINCT FROM pt.recording_id
 AND rc.standalone_track_id IS NOT DISTINCT FROM pt.standalone_track_id
LEFT JOIN pos_counts pc
  ON pc.recording_id IS NOT DISTINCT FROM pt.recording_id
 AND pc.standalone_track_id IS NOT DISTINCT FROM pt.standalone_track_id
LEFT JOIN dup_flags df
  ON df.recording_id IS NOT DISTINCT FROM pt.recording_id
 AND df.standalone_track_id IS NOT DISTINCT FROM pt.standalone_track_id
LEFT JOIN multi mu
  ON mu.recording_id IS NOT DISTINCT FROM pt.recording_id
 AND mu.standalone_track_id IS NOT DISTINCT FROM pt.standalone_track_id
LEFT JOIN recordings r ON r.recording_id = pt.recording_id
LEFT JOIN albums al ON al.album_id = pt.album_id
LEFT JOIN track_artists ta ON ta.track_id = pt.track_id AND ta.credit_no = 1
LEFT JOIN artists ar ON ar.artist_id = ta.artist_id
LEFT JOIN track_isrcs ti ON ti.track_id = pt.track_id;

CREATE OR REPLACE VIEW v_artwork_catalog_ids AS
SELECT DISTINCT t.track_id,
       t.recording_id,
       t.album_id,
       al.title AS album_title,
       coalesce(ar.name, o.artist) AS artist,
       ti.namespace,
       ti.external_id
FROM track_identifiers ti
JOIN tracks t ON t.track_id = ti.track_id
JOIN observations o ON o.row_id = t.source_row
LEFT JOIN albums al ON al.album_id = t.album_id
LEFT JOIN track_artists ta ON ta.track_id = t.track_id AND ta.credit_no = 1
LEFT JOIN artists ar ON ar.artist_id = ta.artist_id
WHERE ti.namespace IN ('apple_music', 'purchased', 'service_matched')
  AND ti.track_id IS NOT NULL
  AND ti.match_status = 'confirmed';

CREATE OR REPLACE VIEW v_library_summary AS
WITH items AS (
  SELECT count(*) AS item_count,
         count(*) FILTER (WHERE membership = 'saved') AS saved_item_count,
         count(*) FILTER (WHERE membership = 'playlist_only') AS playlist_only_item_count,
         count(*) FILTER (WHERE membership = 'unknown') AS unknown_item_count,
         count(*) FILTER (WHERE membership = 'saved' AND activity_ms IS NOT NULL) AS saved_items_played
  FROM v_library_membership
),
tracks_agg AS (
  SELECT count(*) AS distinct_track_count,
         count(*) FILTER (WHERE saved_item_count > 0 AND shared_activity_ms IS NOT NULL) AS saved_tracks_with_shared_activity,
         CAST(sum(unique_activity_ms) AS BIGINT) AS unique_activity_ms,
         CAST(sum(shared_activity_ms) AS BIGINT) AS shared_activity_ms,
         CAST(sum(matched_activity_ms) AS BIGINT) AS matched_activity_ms
  FROM v_library_track_activity
)
SELECT i.item_count,
       i.saved_item_count,
       i.playlist_only_item_count,
       i.unknown_item_count,
       i.saved_items_played,
       t.distinct_track_count,
       t.saved_tracks_with_shared_activity,
       t.unique_activity_ms,
       t.shared_activity_ms,
       t.matched_activity_ms
FROM items i
CROSS JOIN tracks_agg t;

-- Artist-scoped facts for Home genres, hourly activity, and Scoped Browse (non-additive across artists).
CREATE OR REPLACE VIEW v_song_artist_facts AS
WITH facts AS (
  SELECT a.event_id AS row_id, 'local' AS basis, a.local_day AS day,
         CAST(hour(a.local_start) AS INTEGER) AS hour,
         a.recording_id,
         CASE WHEN a.recording_id IS NULL THEN a.track_id END AS standalone_track_id,
         a.track_id, a.resolved_genre AS genre,
         a.duration_ms AS activity_ms,
         NULL::BIGINT AS plays, NULL::BIGINT AS skips, NULL::BIGINT AS reported_ms
  FROM v_activity a
  UNION ALL
  SELECT d.count_id, 'source', d.source_day,
         NULL::INTEGER,
         d.recording_id,
         CASE WHEN d.recording_id IS NULL THEN d.track_id END,
         d.track_id, coalesce(t.genre, o.genre),
         NULL::BIGINT, d.plays, d.skips, d.reported_ms
  FROM v_counts d
  LEFT JOIN tracks t ON t.track_id = d.track_id
  LEFT JOIN observations o ON o.row_id = t.source_row
),
multi AS (
  SELECT row_id, count(DISTINCT artist_id) > 1 AS non_additive_across_artists
  FROM v_fact_artists GROUP BY row_id
)
SELECT f.row_id, f.basis, f.day, f.hour, fa.artist_id, ar.name AS artist_name,
       f.recording_id, f.standalone_track_id, f.track_id, f.genre,
       f.activity_ms, f.plays, f.skips, f.reported_ms,
       coalesce(m.non_additive_across_artists, false) AS non_additive_across_artists
FROM facts f
JOIN v_fact_artists fa ON fa.row_id = f.row_id
LEFT JOIN artists ar ON ar.artist_id = fa.artist_id
LEFT JOIN multi m ON m.row_id = f.row_id;

-- Additive global genre totals (NULL genre stays NULL; use v_song_artist_facts when filtering by artist_id).
CREATE OR REPLACE VIEW v_fact_genres AS
WITH facts AS (
  SELECT 'local' AS basis, local_day AS day, resolved_genre AS genre,
         duration_ms AS activity_ms,
         NULL::BIGINT AS plays, NULL::BIGINT AS skips, NULL::BIGINT AS reported_ms
  FROM v_activity
  UNION ALL
  SELECT 'source', d.source_day, coalesce(t.genre, o.genre),
         NULL::BIGINT, d.plays, d.skips, d.reported_ms
  FROM v_counts d
  LEFT JOIN tracks t ON t.track_id = d.track_id
  LEFT JOIN observations o ON o.row_id = t.source_row
)
SELECT basis, day, genre,
       count(*) AS row_count,
       CAST(sum(activity_ms) AS BIGINT) AS activity_ms,
       CAST(sum(plays) AS BIGINT) AS plays,
       CAST(sum(skips) AS BIGINT) AS skips,
       CAST(sum(reported_ms) AS BIGINT) AS reported_ms
FROM facts
GROUP BY basis, day, genre;
