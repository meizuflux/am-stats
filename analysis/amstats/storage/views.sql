CREATE VIEW v_activity AS
SELECT a.*, a.local_start::DATE AS local_day, t.album_id,
       coalesce(t.recording_id, a.direct_recording_id) AS recording_id
FROM activity_events a LEFT JOIN tracks t ON t.track_id = a.track_id;
CREATE VIEW v_counts AS
SELECT d.*, t.album_id, coalesce(t.recording_id, d.direct_recording_id) AS recording_id
FROM daily_track_counts d LEFT JOIN tracks t ON t.track_id = d.track_id;

-- Exactly one row per contributing observation. The two day bases stay separate.
CREATE VIEW v_song_facts AS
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

CREATE VIEW v_song_totals AS
SELECT recording_id, standalone_track_id, sum(plays) AS plays, sum(skips) AS skips,
       sum(reported_ms) AS reported_ms, sum(activity_ms) AS activity_ms
FROM v_song_facts WHERE recording_id IS NOT NULL OR standalone_track_id IS NOT NULL
GROUP BY recording_id, standalone_track_id;

CREATE VIEW v_release_totals AS
SELECT track_id, sum(plays) AS plays, sum(skips) AS skips, sum(reported_ms) AS reported_ms,
       sum(activity_ms) AS activity_ms
FROM v_song_facts WHERE track_id IS NOT NULL GROUP BY track_id;

CREATE VIEW v_library_membership AS
SELECT i.item_id, i.track_id, i.added_day,
       CASE WHEN i.playlist_only THEN 'playlist_only'
            WHEN NOT i.playlist_only THEN 'saved' ELSE 'unknown' END AS membership,
       a.activity_ms
FROM library_items i LEFT JOIN (
  SELECT item_id, sum(duration_ms) AS activity_ms FROM activity_events
  WHERE library_match='unique' GROUP BY item_id
) a USING(item_id) WHERE i.item_kind='track';

CREATE VIEW v_observed AS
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

-- An observation proves a subtotal only. No export source currently certifies silence.
INSERT INTO coverage
WITH bounds AS (
  SELECT basis, measure, min(day) AS lo, max(day) AS hi FROM v_observed
  WHERE amount IS NOT NULL GROUP BY ALL
), span AS (
  SELECT unnest(generate_series(min(day),max(day),INTERVAL 1 DAY))::DATE AS day FROM v_observed
), pairs(basis,measure) AS (VALUES ('source','plays'),('source','skips'),('source','reported_ms'),
  ('local','plays'),('local','skips'),('local','reported_ms'),('local','activity_ms')),
seen AS (SELECT DISTINCT day,basis,measure FROM v_observed WHERE amount IS NOT NULL)
SELECT day,basis,measure,CASE WHEN seen.day IS NOT NULL THEN 'partial' ELSE 'unknown' END,
  CASE WHEN seen.day IS NOT NULL THEN 'observed_subtotal'
       WHEN lo IS NULL THEN 'no_observations'
       WHEN day BETWEEN lo AND hi THEN 'unverified_gap' ELSE 'outside_observed_range' END
FROM span CROSS JOIN pairs LEFT JOIN bounds USING(basis,measure)
LEFT JOIN seen USING(day,basis,measure);

CREATE VIEW v_day_measures AS
WITH totals AS (
  SELECT day, basis, measure, sum(amount) AS subtotal,
         count(*) - count(amount) AS missing
  FROM v_observed GROUP BY day, basis, measure HAVING count(amount) > 0
)
SELECT day, basis, measure,
       CASE WHEN c.state = 'complete' AND t.missing IS NULL THEN 0
            ELSE t.subtotal END AS amount,
       CASE WHEN t.missing > 0 THEN 'partial'
            WHEN t.subtotal IS NOT NULL AND coalesce(c.state,'unknown') = 'unknown'
              THEN 'partial'
            ELSE coalesce(c.state,'unknown') END AS state,
       c.reason
FROM coverage c FULL JOIN totals t USING (day, basis, measure);
CREATE VIEW v_unallocated AS
SELECT count_id, source_day, day_status, day_reason, plays, skips, reported_ms
FROM v_counts WHERE local_day IS NULL;
CREATE VIEW v_month_coverage AS
SELECT date_trunc('month',day)::DATE AS month_start, basis, measure,
       count(amount) AS observed_days,
       day(last_day(min(day))) - count(*) FILTER (WHERE state <> 'unknown') AS unknown_days,
       count(*) FILTER (WHERE reason='unverified_gap') AS gap_days,
       count(*) FILTER (WHERE state='complete') = day(last_day(min(day))) AS complete
FROM v_day_measures GROUP BY 1,2,3;

CREATE VIEW v_song_months AS
WITH scope AS (
  SELECT * FROM v_month_coverage WHERE basis='source'
), monthly AS (
  SELECT date_trunc('month',source_day)::DATE AS month_start, recording_id,
         CASE WHEN recording_id IS NULL THEN track_id END AS standalone_track_id,
         sum(plays) AS plays, sum(skips) AS skips, sum(reported_ms) AS reported_ms
  FROM v_counts WHERE recording_id IS NOT NULL OR track_id IS NOT NULL
  GROUP BY 1, 2, 3
), unresolved AS (
  SELECT DISTINCT date_trunc('month',source_day)::DATE AS month_start
  FROM v_counts WHERE recording_id IS NULL AND track_id IS NULL
)
SELECT m.*, coalesce(p.complete,false) AS plays_complete,
       coalesce(s.complete,false) AS skips_complete,
       coalesce(r.complete,false) AS reported_ms_complete,
       u.month_start IS NULL AS attribution_complete
FROM monthly m
LEFT JOIN scope p ON m.month_start = p.month_start AND p.measure = 'plays'
LEFT JOIN scope s ON m.month_start = s.month_start AND s.measure = 'skips'
LEFT JOIN scope r ON m.month_start = r.month_start AND r.measure = 'reported_ms'
LEFT JOIN unresolved u ON m.month_start = u.month_start;

CREATE VIEW v_song_activity_months AS
SELECT date_trunc('month',day)::DATE AS month_start, recording_id, standalone_track_id,
       sum(activity_ms) AS activity_ms
FROM v_song_facts WHERE basis='local' AND (recording_id IS NOT NULL OR standalone_track_id IS NOT NULL)
GROUP BY ALL;

-- Only credits independently present on every placement apply without a release.
CREATE VIEW v_recording_artists AS
SELECT t.recording_id,c.artist_id,c.credit_role
FROM tracks t JOIN track_artists c USING(track_id)
WHERE t.recording_id IS NOT NULL AND c.artist_id IS NOT NULL
GROUP BY t.recording_id,c.artist_id,c.credit_role
HAVING count(DISTINCT t.track_id)=(SELECT count(*) FROM tracks x WHERE x.recording_id=t.recording_id);

CREATE VIEW v_fact_artists AS
SELECT row_id,artist_id FROM v_song_facts WHERE artist_id IS NOT NULL
UNION
SELECT f.row_id,c.artist_id FROM v_song_facts f JOIN track_artists c USING(track_id)
WHERE c.artist_id IS NOT NULL
UNION
SELECT f.row_id,c.artist_id FROM v_song_facts f JOIN v_recording_artists c USING(recording_id)
WHERE f.track_id IS NULL;

CREATE VIEW v_unattributed AS
SELECT basis,day,match_reason,sum(plays) AS plays,sum(skips) AS skips,
       sum(reported_ms) AS reported_ms,sum(activity_ms) AS activity_ms
FROM v_song_facts WHERE track_id IS NULL AND recording_id IS NULL GROUP BY ALL;
