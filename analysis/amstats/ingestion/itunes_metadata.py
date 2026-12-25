"""Offline US iTunes Lookup matches for catalog playback only."""

import sys
from pathlib import Path
_ANALYSIS_DIR = Path(__file__).resolve().parents[2]
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

from amstats.identity import enrichment
from amstats.ingestion import library
from amstats.identity.itunes_lookup import ItunesLookupCache


class ITunesMetadata:
    def __init__(self, daily_csv, cache_path):
        self.index = enrichment.build_daily_track_id_index(daily_csv)
        self.cache = ItunesLookupCache(cache_path)
        self.cache.load()

    def resolve_event(self, date, title, album, artist, genre, item_type, play_ms, media_ms):
        missing = (artist, genre, "no_match")
        norm = library.normalize_text
        if (item_type != "ITUNES_STORE_CONTENT" or not date or not norm(title)
                or not norm(album) or not media_ms or media_ms <= 0):
            return missing
        # Hour is unused with the date/hour fallback disabled.
        link, _ = enrichment.link_event_to_catalog_id(
            utc_date=date, utc_hour=0, song_name=title, duration_ms=play_ms,
            item_type=item_type, daily_index=self.index, include_date_hour_dur=False,
        )
        if not link or not link.expected_artist_norm:
            return missing
        cid = link.catalog_id
        record = self.cache.get(self.cache.make_key("us", cid))
        if not record or any(record.get(k) != v for k, v in {
            "provider": "itunes-lookup", "scope": "us", "catalogId": cid, "status": "ok",
        }.items()):
            return missing
        row = record.get("attributes")
        if not isinstance(row, dict):
            return missing
        length = row.get("trackTimeMillis")
        if (row.get("trackId") != cid or row.get("kind") != "song"
                or row.get("country") != "USA" or type(length) is not int
                or length <= 0 or abs(length - media_ms) > 1000
                or norm(row.get("trackName")) != norm(title)
                or norm(row.get("collectionName")) != norm(album)):
            return missing
        credit = library.clean_display(row.get("artistName"))
        label = library.clean_display(row.get("primaryGenreName"))
        if norm(credit) != link.expected_artist_norm or (artist and norm(artist) != norm(credit)):
            return artist, genre, "artist_conflict"
        if norm(label) in {"", "music", "other", "unknown", "unknown genre", "unclassified"}:
            label = None
        if genre and label and norm(genre) != norm(label):
            return artist, genre, "genre_conflict"
        if artist and (genre or not label):
            return missing
        return artist or credit, genre or label, "matched"
