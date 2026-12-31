"""Mirror of the useful export files as ``export_*`` tables, for ad-hoc SQL and later feature design.

Nothing here feeds coverage, measures or the normalized tables.  Click Activity play rows, CarPlay
history and the statistics files re-count listening that ``activity_events`` already holds, so never
add them to a listening total.

``COLUMNS`` is the allowlist (``source column | type | optional name``); ``EXCLUDED`` names every other
column of the real files with the reason it never enters the snapshot (identifiers, location, billing,
raw device names, bulky or encoded payloads).  ``load`` creates every table even when its file is
absent, so the schema is stable, and records what happened in ``export_files``: ``partial`` there means
the rows are stored but could not be tied to ``source_rows``, so ``row_id`` is NULL.
"""

from __future__ import annotations

import csv
import json
import os
import re
import threading
import zipfile
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path

import duckdb

from amstats import common
from amstats.ingestion import library
from amstats.storage import facts
from amstats.storage.duckdb_bulk import insert_polars

ACTIVITY_DIR, MEDIA_DIR = "Apple Music Activity", "Apple_Media_Services"
ROW_ID_KINDS = {  # table -> kind of the facts source whose rows it mirrors (adds row_id)
    "export_play_activity": "activity", "export_favorites": "favorites", "export_daily_tracks": "daily",
    "export_track_play_history": "track_play_history", "export_recently_played_tracks": "recently_played_tracks",
    "export_container_details": "container_details_album", "export_library_tracks": "tracks",
    "export_library_albums": "albums", "export_library_artists": "artists", "export_library_playlists": "playlists",
    "export_import_tracks": "imports", "export_import_playlists": "import_playlists",
    "export_library_transactions": "transactions",
}
FILES = {
    "export_play_activity": "Apple Music Play Activity.csv",
    "export_click_activity": "Apple Music Click Activity.csv",
    "export_carplay_history": "CarPlay and Android Auto History.csv",
    "export_playlist_editing_sessions": "Apple Music Playlist Editing Sessions.csv",
    "export_playback_positions": "Playback Activity.csv",
    "export_subscription_states": "Subscription State Life Cycle.csv",
    "export_container_details": "Apple Music - Container Details.csv",
    "export_container_origins": "Apple Music - Container Origin.csv",
    "export_favorites": "Apple Music - Favorites.csv",
    "export_feature_statistics": "Apple Music - Feature Statistics.csv",
    "export_daily_tracks": "Apple Music - Play History Daily Tracks.csv",
    "export_play_statistics": "Apple Music - Play Statistics.csv",
    "export_recent_impressions": "Apple Music - Recent Impressions.csv",
    "export_recently_played_containers": "Apple Music - Recently Played Containers.csv",
    "export_recently_played_tracks": "Apple Music - Recently Played Tracks.csv",
    "export_top_content": "Apple Music - Top Content.csv",
    "export_track_play_history": "Apple Music - Track Play History.csv",
    "export_classical_searches": "Apple Music Classical - Recently Searched.csv",
    "export_library_tracks": "Apple Music Library Tracks.json.zip",
    "export_library_albums": "Apple Music Library Albums.json.zip",
    "export_library_artists": "Apple Music Library Artists.json.zip",
    "export_library_playlists": "Apple Music Library Playlists.json.zip",
    "export_import_tracks": "Apple Music Library Import Tracks.json.zip",
    "export_import_playlists": "Apple Music Library Import Playlists.json.zip",
    "export_import_sessions": "Apple Music Library Import Sessions.json.zip",
    "export_library_transactions": "Apple Music Library Activity.json.zip",
    "export_identifier_information": "Identifier Information.json.zip",
    "export_siri_corrections": "Siri Corrections.json.zip",
}

# Types: str int big dbl bool | ts (ISO ...Z, naive UTC) tsl (no zone, naive local) utc (naive UTC) ms (epoch ms)
# | min (epoch minutes) | date8 (YYYYMMDD) date | url (query and fragment dropped) | model (token after "model/") | list (VARCHAR[]) | json (text)
COLUMNS = {
    "export_play_activity": """
        Album Name
        Apple Music Subscription | bool
        Auto Play
        Bundle Version
        Client Build Version
        Client Device Name | model | device_model
        Client Platform
        Container Album Name
        Container Artist Name
        Container Global Playlist ID
        Container ID
        Container iTunes Playlist ID
        Container Library ID
        Container Name
        Container Origin Type
        Container Playlist ID
        Container Radio Station ID
        Container Radio Station Version
        Container Type
        Device App Name
        Device App Version
        Device OS Name
        Device OS Version
        Device Type
        Display Count | int
        Display Language
        Display Type
        End Position In Milliseconds | int
        End Reason Type
        Evaluation Variant
        Event End Timestamp | ts
        Event ID
        Event Post Date Time | min
        Event Reason Hint Type
        Event Received Timestamp | ts
        Event Start Timestamp | ts
        Event Timestamp | ts
        Event Type
        Feature Name
        Grouping
        Is CMA Station | bool
        Is Collaborative | bool
        Is Delegated | bool
        Is Heatseeker Station | bool
        Is Heavy Rotation Station | bool
        Is Subscription Owner? | bool
        Is Vocal Attenuation
        Item Type
        Media Bundle App Name
        Media Bundle Type
        Media Duration In Milliseconds | int
        Media Type
        Milliseconds Since Play | big
        Offline | bool
        Ownership Type
        Personalized Name
        Play Duration Milliseconds | int
        Promotion Scenario ID
        Pronunciation Displayed | bool
        Provided Audio Bit Depth | int
        Provided Audio Channel
        Provided Audio Sample Rate | int
        Provided Bit Rate | int
        Provided Codec
        Provided Playback Format
        Provider ID
        Radio Seed ID
        Radio Station ID
        Radio Type
        Recommended Content Localization Key
        Referral ID
        Repeat Play
        Report Type
        Royalty Free | bool
        Session Is Shared | bool
        Shared Activity Devices-Current
        Shared Activity Devices-Max
        Shared Activity Type
        Shelf Content Identifier
        Shelf Content Position | int
        Shelf Index | int
        Shelf Type
        Shelf Visible | bool
        Shuffle Play
        Siri Request | bool
        Song Name
        Source Radio Type
        Source Type
        Start Position In Milliseconds | int
        Store Front Name
        Transition Type
        Translation Displayed | bool
        Use Listening History | bool
        User's Audio Quality
        User's Playback Format
        User's Transition Type
        UTC Offset In Seconds | int
        Vocal Attenuation Duration | int
    """,
    "export_click_activity": """
        Action Context
        Action Details
        Action Type
        Album ID
        Album Name
        App Name
        App Version
        Artist Name
        Broadcast Type
        Click Target
        Click Target Type
        Client Platform
        Client Timezone Offset | int
        Cloud Playlist
        Connection
        Container Album Name
        Container Artist Name
        Container ID
        Container Origin Type
        Container Type
        Container Universal Library ID
        Cumulative Duration | int
        Device OS Name
        Device OS Version
        Device Type
        Dialog Event
        Dialog ID
        Dialog Options
        Dialog Result
        Dialog Type
        Duplicate Cloud Album ID
        Duplicate Container Name
        End Position In Milliseconds | int
        End Reason Type
        Evaluation Variant
        Event Date Time | ts
        Event Date Time - Localized | tsl | event_date_time_local
        Event End Timestamp | ts
        Event Start Timestamp | ts
        Event Type
        Event Version | int
        Feature Name
        Global Playlist ID
        Hardware Brand
        Hardware Family
        Hardware Model
        Hardware Type
        Host App Name
        Is Siri Initiated? | bool
        Item Type
        iTunes Playlist ID
        Media Duration In Milliseconds | int
        Media Type
        Operating System Languages
        OS Build Number
        OS Major Version | int
        OS Minor Version
        Page
        Page Click UI Location
        Page Details
        Page Display Type
        Page History
        Page ID
        Page Type
        Page URL | url
        Personalized Name
        Play Activity Type
        Playback Session Action Type
        Playback Session Content Group ID
        Playback Session Content Group Type
        Playback Session Content ID
        Playback Session Feature Name
        Playback Session ID
        Playback Session Start Time | ts
        Playback Session Tab Name
        Playlist Version ID
        Promotion Scenario ID
        Public Playlist ID
        Radio Seed ID
        Radio Station ID
        Radio Station Information ID
        Record Content ID
        Record Content Index | int
        Record Content Type Name
        Referral App Name
        Search Term
        Session ID
        Session Is Shared | bool
        Shared Activity Devices-Current
        Shared Activity Devices-Max
        Shelf Index | int
        Shelf Location Key
        Shelf Module Type Name
        Shelf View Type Name
        Song Name
        Start Position Milliseconds | int
        Store Front
        Store Front Header
        Tab
        Timezone Offset Min | int
        Type
        Universal Library ID
        User Actions
        Visit End Time | ts
        Visit ID
        Visit Start Timestamp | tsl
        Vocal Attenuation
    """,  # Visit Start Timestamp has no zone (it tracks the local clock); Visit End Time is UTC
    "export_carplay_history": """
        Action Context
        App Name
        App Version
        Base Version | int
        Event Date Time | ts
        Event ID
        Event Type
        Event Version | int
        Host App Name
        OS Version
        Platform
        Play Count | int
        Play Duration | big
        Shared Activity Max Devices
        Shared Sessions | int
        Store Front
        Timezone Offset Min | int
        Topic
        UTC End Time | utc
        UTC Event Date | date
        UTC Start Time | utc
    """,
    "export_playlist_editing_sessions": """
        Playlist Created
        Playlist Curation Assistance Requested | bool
        Playlist Revision Details
        Session Created Time | ts
        Session Ended Time | ts
        Session ID
        Session Status
        Store Front
    """,
    "export_playback_positions": """
        Item Reference
        Item Description
        Last activity timestamp | ts
        Playback position | dbl
        Play count | int
        Has been played? | bool
    """,
    "export_subscription_states": """
        Container Name
        Product Type
        Item Description
        Subscription Type
        Previous Subscription State
        Subscription State
        Next Subscription State
        Subscription State Start Time | ts
        Subscription State End Time | ts
        Subscription Event Name
        Subscription Purchased Date | ts
        Subscription Expiry Date | ts
        Subscription Cancellation Date | ts
        Subscription Renewal Period Type
        Is Part of Subscription Bundle? | bool
        Subscription Status Change Count | int
    """,
    "export_container_details": """
        Container Description
        Container Type
        Origin
        Date Created | date8
        Play Duration Milliseconds | big
        Artist Name
        Last Played | ms
        Play Count | int
        Genres
        Artists
    """,
    "export_container_origins": """
        Origin
        Date Created | date8
        Play Duration Milliseconds | big
        Artist Name
        Last Played | ms
        Play Count | int
        Genres
        Artists
    """,
    "export_favorites": """
        Favorite Type
        Item Reference
        Item Description
        Last Modified | ts
        Preference
    """,
    "export_feature_statistics": """
        Feature Name
        Play Duration Milliseconds | big
        First Played | ms
        Last Played | ms
        Source Type
        Date Created | date8
    """,
    "export_daily_tracks": """
        Track Identifier | big
        Media type
        Date Played | date8
        Hours
        Play Duration Milliseconds | big
        End Reason Type
        Source Type
        Play Count | int
        Skip Count | int
        Ignore For Recommendations | bool
        Track Reference
        Track Description
    """,
    "export_play_statistics": """
        Play Duration Milliseconds | big
        First Played | ms
        Last Played | ms
        Source Type
        Date Created | date8
    """,
    "export_recent_impressions": """
        Container Name
        Impression Create Date | date8
        Location
        Recommendation ID
    """,
    "export_recently_played_containers": """
        Total Plays | int
        Last Plays in Sequence | int
        Entry Creation Date | ts
        Entry Modification Date | ts
        Container Type
        Container Description
        Track Description
        Ignore for recommendations | bool
        Container Reference
        Track Reference
    """,
    "export_recently_played_tracks": """
        Last Modified | ts
        Container Type
        Container Description
        Track Description
        Ignore For Recommendations | bool
        Container Reference
        Track Reference
        Feature Name
        First Event Timestamp | ts
        Last End Reason Tyoe | str | last_end_reason_type
        Last Event End Timestamp | ts
        Last Event Received Timestamp | ts
        Last Event Start Timestamp | ts
        Max Event End Position in millis | int
        Max Play Duration in millis | int
        Media duration in millis | int
        Media type
        Min Event Start Position in millis | int
        Total plays | int
        Total skips | int
        Total play duration in millis | big
    """,
    "export_top_content": """
        Content
        Play Duration Milliseconds | big
        First Played | ms
        Last Played | ms
        Last Received | ms
        Source Type
        Rankings | int
    """,
    "export_track_play_history": """
        Track Name
        Last Played Date | ms
        Is User Initiated | bool
    """,
    "export_classical_searches": """
        Search Reference ID
        Type
        User Query
        Last Modified Date | ts
    """,
    "export_library_tracks": """
        Content Type
        Track Identifier | big
        Title
        Sort Name
        Artist
        Sort Artist
        Composer
        Is Part of Compilation | bool
        Album
        Sort Album
        Album Artist
        Genre
        Track Year | int
        Track Number On Album | int
        Track Count On Album | int
        Disc Number Of Album | int
        Disc Count Of Album | int
        Track Duration | int
        Track Play Count | int
        Date Added To Library | ts
        Date Added To iCloud Music Library | ts
        Last Modified Date | ts
        Last Played Date | ts
        Skip Count | int
        Date of Last Skip | ts
        Is Purchased | bool
        Audio File Extension
        Is Checked | bool
        Copyright
        Playlist Only Track | bool
        Release Date | ts
        Purchased Track Identifier | big
        Apple Music Track Identifier | big
        Track Like Rating
        Sort Album Artist
        Work Name
        Movement Name
        Movement Number | int
        Movement Count | int
        Display Work Name | bool
        Beats Per Minute | int
        Rating | int
        Album Rating | int
        Remember Playback Position | bool
        Album Like Rating
        Album Rating Method
        Favorite Status - Track | bool
        Favorite Date - Track | ts
        Comments
        Grouping
        Sort Composer
        Favorite Status - Album | bool
        Favorite Date - Album | ts
        Tag Matched Track Identifier | big
    """,
    "export_library_albums": """
        Album ID
        Title
        Date Created | ts
        Date Created In Library | ts
        Visible | bool
        Catalog Identifiers - Album
        Favorite Album - Status | bool
        Favorite Album - Date | ts
    """,
    "export_library_artists": """
        Artist Identifier
        Artist Name
        Date Created | ts
        Date Created In Library | ts
        Visible | bool
        Catalog Identifiers - Artist
        Favorite Artist - Status | bool
        Favorite Artist - Date | ts
    """,
    "export_library_playlists": """
        Container Type
        Container Identifier | big
        Title
        Playlist Item Identifiers | list
        Favorite Status - Playlist | bool
        Favorite Date - Playlist | ts
        Added Date | ts
        Name or Description Modified Date | ts
        Playlist Items Modified Date | ts
        Description
        Play Count | int
        Public Playlist Identifier
        Playlist Is Shared | bool
        Playlist Previously Shared | bool
        Last Played Date | ts
        Available On Apple Music Profile | bool
        Parent Folder Identifier | big
    """,
    "export_import_tracks": """
        Matched IDs | list
        Multiple Album Artist Names | list
        Track Positions | json
        Track Artwork
        Multiple Artist Names | list
        External Track ID
        Track Name
        Track Artist Name
        Album Name
        Visible
        ISRC ID
        Imported Library Track ID
        Track Rating
        Album Artist Name
        Match State
        Library State
        Track ID
        Track Duration | int
        Session ID
        Type
    """,
    "export_import_playlists": """
        Playlist Name
        Imported Playlist ID
        Artwork URL
        Exported Playlist ID
        Playlist Description
        Match State
        Library State
        Track Count | int
        Session ID
    """,
    "export_import_sessions": """
        Import Source
        Import Summary | json
        External Rating
        Received State
        Matching State
        Library Import State
        Last Session | ts
        Import Session Timestamp | ts
        Status
        Store Front Name
        Session ID
    """,
    "export_library_transactions": """
        Transaction Type
        Transaction Identifier | big
        Transaction Date | ts
        Subscription Start Date | ts
        Subscription Type
        Language
        Playlists | json
        Playlist Identifier | big
        Playlist | json
        Tracks | json
        Playlist Item Identifiers Appended | list
        Public Playlist Identifier
        Track Identifiers | list
        Modified Container Identifiers | list
        Subscription End Date | ts
        Subscription Types
        Collaboration Identifier
        Source Playlist Identifier | big
        Collaboration Playlist Identifier | big
        Undeleted Source Playlist Identifier | big
        Artists | json
        Albums | json
    """,
    "export_identifier_information": """
        Identifier
        Title
    """,
    "export_siri_corrections": """
        Event Date | ts
        Playback Identifier
        Currently Playing Track Identifier | big
        Currently Playing Track Name
        Change List | json
    """,
}

ID, LOC = "account, user, house, client or device identifier", "network or location"
DEMO, BILL, EMPTY = "age, gender, user agent or hardware model", "price, billing, order, partner, offer or subscription commerce", "empty in the export"
COUNTRY = "storefront country, constant; location-like so left out"


def _x(reason, names):
    return {name.strip(): reason for name in names.split(";")}


EXCLUDED = {
    "export_play_activity": {
        **_x(ID, "Apple ID Number; Device Identifier; House ID; Managed ID; Metrics Client ID; Sales Order Vendor ID; Subscription User  ID"),
        **_x(LOC, "Client IP Address; IP City; IP Country Code; IP Latitude; IP Longitude; IP Network; IP Network Type; IP Region Code; ISO Country; Carrier Name"),
        **_x(DEMO, "Age Bucket"),
        **_x("full client string", "Build Version"),
        **_x(BILL, "Grace Period; Subscription Offer ID; Subscription Partner; Subscription Pool Type; Subscription Product Code"),
        **_x(EMPTY, "Camera Option; Container Personalized ID; Container Playlist Folder ID; Container Season ID; Contingency; Continuity Microphone Used; Key Request; Lease Limit; Legacy Playback ID; Local Radio Station ID; Local Radio Station TuneIn ID; Matched Content; Radio Format; Radio Station Country; Radio Station Position; Radio User ID; Source Model; Source Radio Name; Subscribed State; Subscription Bundle ID; Subscription Discovery Mode; Subscription Period; Vocal Attenuation Model ID"),
    },
    "export_click_activity": {
        **_x(ID, "Apple ID Number; Client ID; Client Event ID; Event ID"),
        **_x(LOC, "IP City; IP Country Code; IP Network; IP Network type; IP Region Code"),
        **_x(DEMO, "Gender; User Agent; User Hardware Model"),
        **_x("raw JSON payload, 186 MB", "Impressions"),
        **_x("referral URL, URI or dialog text", "Click Event Referral URL; External Referral URL; URI; Dialog Text"),
        **_x("encoded duplicate of Search Term", "Search Term (encoded)"),
        **_x(BILL, "Analytics Subscription Mode; Analytics Subscription Type; Eligibility Offer; Offer Placement Type; Subscription Campaign Name; Subscription Grace Period Indicator; Subscription Hardware Offer; Subscription Mode Name; Subscription Period; Subscription Product Code; Subscription Purchase Date; Subscription State; Subscription Type; Subscription Type Details; Subscriptions; User Subscription Status"),
        **_x(EMPTY, "Age Verification Trigger Content Identifier; Album Metadata Artists; Album Metadata Available; Album Metadata Content ID; Album Metadata Deluxe; Album Metadata Explicit Flag; Album Metadata ID; Album Metadata Release Date; Album Metadata Streamable; Amount Paid; Apple Music Subscription; Billing Currency Code; Channel Partner; Channel Partner ID; Channel Partner Type ID; Channel Product Code; Container Name; Content Is Shared; Content Type that Triggered Age Verification; Correlation Key; Eligibility Type; Error Type; Free Trial; Host App Version; Item Descriptions; Marketed Product Code; Marketed Subscription Billing Plan; Marketed Subscription ID; Marketed Subscription Offer; Marketing Placement Component; Marketing Placement Kind; Marketing Placement Page; Message Engagement ID; Music Upgrade; Offer Placement; Offer Trial Period; Offer Type; Offer Upsell; Offer Variant; Parent Folder ID; Price; Purchase Result Type; Record Available; Record Content Type; Record Reason Location Key; Record Reason Type; Record Reasons; Request ID; Season ID; Station Personalized ID; Stream Source; Subscription Offer ID; System Dialog ID; Transaction Date; Transaction ID; URL; User Playlist ID; Widget Name; Widget Size; Widget Subject; Widget Type"),
    },
    "export_carplay_history": {
        **_x(ID, "Apple Account Number; Client ID"), **_x(DEMO, "User Agent"), **_x(EMPTY, "Host App Version; Vehicle Manufacturer"),
    },
    "export_playlist_editing_sessions": {**_x(ID, "Apple Account Number"), **_x(EMPTY, "Cloud Playlist; Media Tracks in Playlist")},
    "export_subscription_states": {
        **_x(ID, "Apple Account Number; Family Sharing Apple Account Number; Family Sharing Group ID; Device Identifier; Billing Information ID; Apple Account Linked Date"),
        **_x(LOC, "Biling State/Province; Billing Postal Code; Country Code"),
        **_x(BILL, "Activated from Partner to Direct; App Name; Apple Application Name; Auto Renew Enabled Days; Automatic Renewal?; Billing Frequency; Campaign Name; Cancellation Type; Channel Partner Product Code; Container Reference Number; Content Type; Currency Code; Device Details; Dollar Conversion Rate; Genre Name; Intro Offer Usage Count; Introductory Subscription Price Type; Is Initial Purchase; Item Reference Number; Last Automatic Renewal Disabled Date; Last Automatic Renewal Enabled Date; Offer Installment Number; Offer Mechanic; Order Number; Partner Name; Payment Method Type; Payment Type; Purchase Channel Name; Purchase Price; Remaining Introductory Price Periods; Seller; Subscription Discount Type; Subscription Grace Period Expiry Date; Subscription Introductory Period; Subscription Promotion Funding Type; Subscription Purchase Channel; Tax Inclusive Purchase Price; Total Introductory Price Periods"),
        **_x(EMPTY, "Agreement Number; Auto Renew Failure Reason; Billing Installment Number; Billing Periods Number; Bundle Item Description; Bundle Item Reference Number; Bundle Subscription Type; Carrier Partner Name; Discount Qualifying Item Reference Number; Discounted Subscription Price; Host App Name; Migration Type; Missed Payment Indicator; Missed Payment Recovery Time; Price Increase Notice Type; Remaining Discount Periods; Retail Channel Code; Subscription Benefits; Subscription Bonus Period Hours; Subscription Bundle Event Type; Subscription Bundle LOB; Subscription Cancellation Reason; Subscription Charge Back Time; Subscription Discount Period In Months; Subscription Service History ID; Total Discount Periods; User Subscription Segment"),
    },
    **{t: _x(COUNTRY, "Country") for t in (
        "export_daily_tracks", "export_recent_impressions", "export_recently_played_containers",
        "export_recently_played_tracks", "export_top_content")},
    "export_import_tracks": _x(EMPTY, "UPC; Track Description"),
    "export_import_playlists": _x(EMPTY, "Created Date; Last Modified Date"),
    "export_library_transactions": {**_x(ID, "User; UserAgent"), **_x(COUNTRY, "Country")},
}
# Note: Client Device Name is mapped with type "model": only the token after "model/" is stored, never the raw name.

TYPES = {"str": "VARCHAR", "int": "INTEGER", "big": "BIGINT", "dbl": "DOUBLE", "bool": "BOOLEAN", "ts": "TIMESTAMP",
         "tsl": "TIMESTAMP", "utc": "TIMESTAMP", "ms": "TIMESTAMP", "min": "TIMESTAMP", "date8": "DATE", "date": "DATE", "url": "VARCHAR",
         "model": "VARCHAR", "list": "VARCHAR[]", "json": "VARCHAR"}
SQL_CASTS = {  # {v} is the cleaned text ('' and 'N/A' already NULL); a failed cast must come out NULL
    "int": "try_cast({v} AS INTEGER)", "big": "try_cast({v} AS BIGINT)", "dbl": "try_cast({v} AS DOUBLE)",
    "bool": "CASE lower({v}) WHEN 'true' THEN true WHEN 'yes' THEN true WHEN 'false' THEN false WHEN 'no' THEN false END",
    "ts": "CASE WHEN {v} LIKE '%Z' THEN try_cast(substr({v}, 1, length({v}) - 1) AS TIMESTAMP) END",
    "tsl": "CASE WHEN {v} NOT LIKE '%Z' THEN try_cast({v} AS TIMESTAMP) END",
    "utc": "try_cast({v} AS TIMESTAMP)",
    "min": "CASE WHEN try_cast({v} AS BIGINT) BETWEEN 0 AND 100000000 THEN epoch_ms(try_cast({v} AS BIGINT) * 60000) END",
    "ms": "CASE WHEN try_cast({v} AS BIGINT) BETWEEN -62135596800000 AND 253402300799999 "
          "THEN epoch_ms(try_cast({v} AS BIGINT)) END",
    "date8": "CASE WHEN length({v}) = 8 THEN CAST(try_strptime({v}, '%Y%m%d') AS DATE) END",
    "date": "try_cast({v} AS DATE)",
}
NEVER_FAIL = {"str": "{v}", "url": "regexp_replace({v}, '[?#].*$', '')",
              "model": "nullif(regexp_extract({v}, '\\bmodel/([A-Za-z]+[0-9]+,[0-9]+)\\b', 1), '')"}


def _parse(text):
    out = []
    for line in text.strip().splitlines():
        parts = [part.strip() for part in line.split("|")]
        src, kind = parts[0], (parts[1] if len(parts) > 1 else "str")
        name = parts[2] if len(parts) > 2 else re.sub(r"[^0-9a-z]+", "_", src.lower()).strip("_")
        out.append((src, kind, name))
    return out


def _find(root):
    """basename -> path under the export; sibling folders count when root is the activity folder."""
    top = root
    if root.name == ACTIVITY_DIR:
        top = root.parent
        if top.name == MEDIA_DIR:
            top = top.parent
    wanted, found = set(FILES.values()), {}
    for current, dirs, files in os.walk(top):
        dirs.sort()
        for name in sorted(files):
            if name in wanted:
                path = Path(current) / name
                if name not in found or str(path) < str(found[name]):
                    found[name] = path
    try:  # files the importer reads come from the folder it picked
        activity = common.locate_activity_dir(root, [facts.FILES["activity"]])
        registered = set(facts.FILES.values()) | {v for v in facts.EVIDENCE_FILES.values() if v}
        for name in registered & wanted:
            if (activity / name).is_file():
                found[name] = activity / name
    except FileNotFoundError:
        pass
    return found


def _py_cast(kind, value):
    """JSON value -> python value for ``kind``; raises ValueError when it does not fit."""
    if value is None or value in ("", "N/A"):
        return None
    if kind == "json":
        return json.dumps(value, separators=(",", ":"), ensure_ascii=False)
    if kind == "list":
        if not isinstance(value, list) or any(isinstance(x, (list, dict)) for x in value):
            raise ValueError
        return [None if x is None else json.dumps(x) if isinstance(x, bool) else str(x) for x in value]
    if isinstance(value, (list, dict)):
        raise ValueError
    if kind == "str":
        return json.dumps(value) if isinstance(value, bool) else str(value)
    if kind in ("int", "big"):
        if isinstance(value, (bool, float)):
            raise ValueError
        number = int(value)
        if kind == "int" and abs(number) >= 2**31:
            raise ValueError
        return number
    if kind == "dbl":
        return float(value)
    if kind == "bool":
        if isinstance(value, bool):
            return value
        if str(value).lower() in ("true", "false", "yes", "no"):
            return str(value).lower() in ("true", "yes")
        raise ValueError
    if kind in ("ts", "tsl", "utc"):
        text = re.sub(r"\[[^\]]*\]$", "", str(value))
        if kind == "ts" and not text.endswith("Z") or kind == "tsl" and text.endswith("Z"):
            raise ValueError
        return datetime.fromisoformat(text.removesuffix("Z"))
    raise ValueError


def _polars_type(kind):
    import polars as pl
    return {"int": pl.Int64, "big": pl.Int64, "dbl": pl.Float64, "bool": pl.Boolean, "date": pl.Date,
            "date8": pl.Date, "list": pl.List(pl.String)}.get(kind, pl.Datetime("us") if TYPES[kind] == "TIMESTAMP" else pl.String)


def _read_json(path, cols, *, shared=None, kind=None):
    records = shared.take_json(kind) if shared is not None and kind is not None else None
    if records is None:
        records = library.load_json_zip(path)
    records = [r if isinstance(r, dict) else {} for r in records]
    failures = dict.fromkeys((c[2] for c in cols), 0)
    values = {name: [] for _, _, name in cols}
    for record in records:
        for src, kind, name in cols:
            try:
                values[name].append(_py_cast(kind, record.get(src)))
            except (ValueError, TypeError, OverflowError):
                values[name].append(None)
                failures[name] += 1
    missing = [src for src, _, _ in cols if not any(src in r for r in records)]
    return len(records), values, failures, missing


def _read_csv(db, path, cols, tmp, *, shared=None, kind=None):
    """Raw wanted columns into temp table ``tmp`` (file order: ordinal = rowid + 1)."""
    cached = shared.take_csv(kind) if shared is not None and kind is not None else None
    if cached is not None:
        raw_table = cached["table"]
        header = cached["header"]
        columns = cached.get("columns") or {}
        index = {}
        for position, name in enumerate(header):
            index.setdefault(name, position)
        present = [(position, c) for c in cols if (position := index.get(c[0])) is not None]

        def raw_ref(position):
            column = columns.get(position)
            return f'"{column}"' if column is not None else f"c{position}"

        select = ", ".join(
            f"nullif(nullif({raw_ref(position)}, ''), 'N/A') AS \"{c[2]}\""
            for position, c in present
        ) or "1 AS _"
        try:
            db.execute(f"DROP TABLE IF EXISTS temp.{tmp}")
            db.execute(f"CREATE TEMP TABLE {tmp} AS SELECT {select} FROM temp.{raw_table}")
        except duckdb.Error:
            db.execute(f"DROP TABLE IF EXISTS temp.{tmp}")
        else:
            db.execute(f"DROP TABLE IF EXISTS temp.{raw_table}")
            return [c[0] for c in cols if c[0] not in index], {c[2] for _, c in present}
        try:
            db.execute(f"DROP TABLE IF EXISTS temp.{raw_table}")
        except duckdb.Error:
            pass
    with path.open(encoding="utf-8-sig", newline="") as handle:
        header = next(csv.reader(handle), [])
    index = {}
    for position, name in enumerate(header):
        index.setdefault(name, position)
    present = [(position, c) for c in cols if (position := index.get(c[0])) is not None]
    select = ", ".join(f"nullif(nullif(c{position}, ''), 'N/A') AS \"{c[2]}\"" for position, c in present) or "1 AS _"
    spec = ", ".join(f"'c{i}': 'VARCHAR'" for i in range(len(header)))
    literal = "'" + str(path).replace("'", "''") + "'"
    for parallel in ("", ", parallel=false"):  # the parallel reader rejects quoted newlines with null_padding
        try:
            db.execute(f"DROP TABLE IF EXISTS temp.{tmp}")
            db.execute(f"""CREATE TEMP TABLE {tmp} AS SELECT {select} FROM read_csv({literal}, columns={{{spec}}},
                header=false, skip=1, delim=',', quote='"', escape='"', null_padding=true, auto_detect=false{parallel})""")
            break
        except duckdb.Error:
            if parallel:
                raise
    return [c[0] for c in cols if c[0] not in index], {c[2] for _, c in present}


def _preserve_insertion_order(db) -> bool:
    row = db.execute("SELECT current_setting('preserve_insertion_order')").fetchone()
    return bool(row[0]) if row else True


def _set_preserve_insertion_order(db, value: bool) -> None:
    db.execute(f"SET preserve_insertion_order={'true' if value else 'false'}")


def _csv_failure_probe(db, tmp, probe_cols, casts, raw_exprs=None):
    exprs = raw_exprs or {}
    probe = [
        f'sum(CASE WHEN ({exprs.get(name, f"{chr(34)}{name}{chr(34)}")}) IS NOT NULL '
        f'AND ({casts[name]}) IS NULL THEN 1 ELSE 0 END)'
        for _, _, name in probe_cols
    ]
    counts = db.execute(f"SELECT {', '.join(probe) or '0'} FROM {tmp}").fetchone() if probe else ()
    return dict(zip((name for _, _, name in probe_cols), counts))


def _csv_cast_failures(db, tmp, table, probe_cols, casts, raw_rows, raw_exprs=None):
    names = [name for _, _, name in probe_cols]
    if not names:
        return {}
    typed_rows = db.execute(f"SELECT count(*) FROM {table}").fetchone()[0]
    if typed_rows != raw_rows:
        return _csv_failure_probe(db, tmp, probe_cols, casts, raw_exprs=raw_exprs)
    # Each SQL_CASTS expression preserves NULL, so only failed conversions
    # can reduce a column’s non-null count in a one-to-one projection.
    exprs = raw_exprs or {}
    raw_sql = ", ".join(f'count({exprs.get(name, f"{chr(34)}{name}{chr(34)}")})' for name in names)
    typed_sql = ", ".join(f'count("{name}")' for name in names)
    raw_counts = db.execute(f"SELECT {raw_sql} FROM {tmp}").fetchone()
    typed_counts = db.execute(f"SELECT {typed_sql} FROM {table}").fetchone()
    failures = {}
    for name, raw_count, typed_count in zip(names, raw_counts, typed_counts):
        raw_nonnull = int(raw_count or 0)
        typed_nonnull = int(typed_count or 0)
        if typed_nonnull > raw_nonnull:
            return _csv_failure_probe(db, tmp, probe_cols, casts, raw_exprs=raw_exprs)
        failures[name] = raw_nonnull - typed_nonnull
    return failures


def _ddl(table, cols, with_row_id):
    body = ["ordinal BIGINT"] + (["row_id BIGINT"] if with_row_id else [])
    body += [f'"{name}" {TYPES[kind]}' for _, kind, name in cols]
    return f"CREATE TABLE {table} ({', '.join(body)})"


@contextmanager
def preload_click_activity(db, root):
    """Build the independent ``export_click_activity`` mirror on a cursor during ``facts.build``.

    Leaves ``preserve_insertion_order`` untouched on the worker cursor so it never races
    with the main connection; falls back to normal loading in ``load`` on any failure.
    """
    preloaded = {}
    table = "export_click_activity"
    thread = None
    try:
        path = _find(Path(root)).get(FILES[table])
        cursor = db.cursor() if path is not None and _preserve_insertion_order(db) else None
    except (duckdb.Error, OSError, AttributeError):
        cursor = None
    if cursor is not None:
        cols = _parse(COLUMNS[table])

        def run():
            try:
                preloaded[table] = _write(
                    cursor, table, path, cols, False, None, toggle_insertion_order=False
                )
            except (duckdb.Error, OSError, ValueError, OverflowError,
                    zipfile.BadZipFile, UnicodeDecodeError, csv.Error):
                try:
                    cursor.execute(f"DROP TABLE IF EXISTS {table}")
                except duckdb.Error:
                    pass
            finally:
                try:
                    cursor.close()
                except duckdb.Error:
                    pass

        thread = threading.Thread(target=run, name="import-click-activity")
        try:
            thread.start()
        except RuntimeError:
            thread = None
            try:
                cursor.close()
            except duckdb.Error:
                pass
    try:
        yield preloaded
    finally:
        if thread is not None:
            thread.join()


def load(db, root, shared=None, preloaded=None):
    """Create every export table plus ``export_files``; returns ``{table: info}`` for reporting."""
    root = Path(root)
    found = _find(root)
    sources = {kind: (sid, avail, rows) for sid, kind, avail, rows in db.execute(
        "SELECT source_id, source_kind, availability, rows_seen FROM sources").fetchall()}
    report, summary = {}, []
    for table, name in FILES.items():
        cols = _parse(COLUMNS[table])
        kind = ROW_ID_KINDS.get(table)
        source = sources.get(kind)
        path = found.get(name)
        info = dict(rows=None, failures={}, missing=[], availability="missing")
        report[table] = info
        written = False
        cached_result = preloaded.pop(table, None) if preloaded is not None else None
        if cached_result is not None:
            _, info = cached_result
            written = True
            report[table] = info
        elif path is not None:
            info["availability"] = "unreadable"
            try:
                _, info = _write(db, table, path, cols, kind is not None, source, shared=shared, kind=kind)
                written = True
                report[table] = info
            except (duckdb.Error, OSError, ValueError, zipfile.BadZipFile, UnicodeDecodeError, csv.Error):
                db.execute(f"DROP TABLE IF EXISTS {table}")
        if not written:
            db.execute(_ddl(table, cols, kind is not None))
        summary.append((table, name, kind, info["availability"], info["rows"],
                        sum(info["failures"].values()), info["missing"]))
    db.execute("""CREATE TABLE export_files (table_name VARCHAR, file_name VARCHAR, source_kind VARCHAR,
                  availability VARCHAR, row_count BIGINT, cast_failures BIGINT, missing_columns VARCHAR[])""")
    db.executemany("INSERT INTO export_files VALUES (?, ?, ?, ?, ?, ?, ?)", summary)
    return report


def _write_from_shared_csv(db, table, cols, has_row_id, source, cached, *, toggle_insertion_order=True):
    """Cast straight from a ``facts`` temp table without materializing an intermediate copy."""
    raw_table = cached["table"]
    header = cached["header"]
    columns = cached.get("columns") or {}
    index = {}
    for position, name in enumerate(header):
        index.setdefault(name, position)
    present = [(position, c) for c in cols if (position := index.get(c[0])) is not None]
    present_names = {c[2] for _, c in present}
    missing = [c[0] for c in cols if c[0] not in index]
    pos_by_name = {c[2]: position for position, c in present}

    def raw_expr(position):
        column = columns.get(position)
        ref = f'"{column}"' if column is not None else f"c{position}"
        return f"nullif(nullif({ref}, ''), 'N/A')"

    raw_exprs = {name: raw_expr(pos_by_name[name]) for name in present_names}
    raw_exprs_t = {
        name: f"nullif(nullif({f't.{chr(34)}{columns[pos_by_name[name]]}{chr(34)}' if pos_by_name[name] in columns else f't.c{pos_by_name[name]}'}, ''), 'N/A')"
        for name in present_names
    }
    casts = {name: (NEVER_FAIL.get(kind) or SQL_CASTS[kind]).format(v=raw_exprs[name])
             for _, kind, name in cols if name in present_names}
    probe_cols = [(src, kind, name) for src, kind, name in cols if name in present_names and kind in SQL_CASTS]
    previous_order = _preserve_insertion_order(db) if toggle_insertion_order else None
    try:
        rows = db.execute(f"SELECT count(*) FROM temp.{raw_table}").fetchone()[0]
        mapped = bool(source and source[1] in ("available", "partial") and source[2] == rows)
        if mapped and has_row_id:
            db.execute(f"DROP TABLE IF EXISTS temp.m_{table}")
            db.execute(f"CREATE TEMP TABLE m_{table} AS SELECT ordinal, row_id FROM source_rows "
                       f"WHERE source_id = {int(source[0])} AND subrow = 0")
        select = ["t.rowid + 1 AS ordinal"] + (
            ["m.row_id AS row_id" if mapped else "CAST(NULL AS BIGINT) AS row_id"] if has_row_id else []
        )
        for _, kind, name in cols:
            expr = (NEVER_FAIL.get(kind) or SQL_CASTS[kind]).format(v=raw_exprs_t[name]) if name in present_names else "NULL"
            select.append(f'CAST({expr} AS {TYPES[kind]}) AS "{name}"')
        join = f"LEFT JOIN m_{table} m ON m.ordinal = t.rowid + 1" if mapped and has_row_id else ""
        try:
            if toggle_insertion_order:
                _set_preserve_insertion_order(db, False)
            db.execute(f"CREATE TABLE {table} AS SELECT {', '.join(select)} FROM temp.{raw_table} t {join}")
        finally:
            if toggle_insertion_order:
                _set_preserve_insertion_order(db, previous_order)
        failures = _csv_cast_failures(db, f"temp.{raw_table}", table, probe_cols, casts, rows, raw_exprs=raw_exprs)
        linked = mapped or not has_row_id
        return rows, dict(
            availability="available" if linked else "partial",
            rows=rows, failures={k: v for k, v in failures.items() if v}, missing=missing,
        )
    except duckdb.Error:
        try:
            db.execute(f"DROP TABLE IF EXISTS {table}")
        except duckdb.Error:
            pass
        return None
    finally:
        if toggle_insertion_order:
            _set_preserve_insertion_order(db, previous_order)
        for temp_name in (f"temp.{raw_table}", f"temp.m_{table}"):
            try:
                db.execute(f"DROP TABLE IF EXISTS {temp_name}")
            except duckdb.Error:
                pass


def _write(db, table, path, cols, has_row_id, source, *, shared=None, kind=None, toggle_insertion_order=True):
    """One file -> final table. Row links need the importer to have read the same number of rows."""
    tmp = f"x_{table}"
    csv_file = path.name.endswith(".csv")
    if csv_file:
        cached = shared.take_csv(kind) if shared is not None and kind is not None else None
        if cached is not None:
            result = _write_from_shared_csv(
                db, table, cols, has_row_id, source, cached,
                toggle_insertion_order=toggle_insertion_order,
            )
            if result is not None:
                return result
        previous_order = _preserve_insertion_order(db) if toggle_insertion_order else None
        try:
            # Raw CSV ordinals depend on rowid insertion order.
            if toggle_insertion_order:
                _set_preserve_insertion_order(db, True)
            missing, present = _read_csv(db, path, cols, tmp)
            rows = db.execute(f"SELECT count(*) FROM {tmp}").fetchone()[0]
            mapped = bool(source and source[1] in ("available", "partial") and source[2] == rows)
            casts = {name: (NEVER_FAIL.get(kind) or SQL_CASTS[kind]).format(v=f'"{name}"') for _, kind, name in cols if name in present}
            probe_cols = [
                (src, kind, name) for src, kind, name in cols
                if name in present and kind in SQL_CASTS
            ]
            if mapped:
                db.execute(f"DROP TABLE IF EXISTS temp.m_{table}")
                db.execute(f"CREATE TEMP TABLE m_{table} AS SELECT ordinal, row_id FROM source_rows "
                           f"WHERE source_id = {int(source[0])} AND subrow = 0")
            select = ["t.rowid + 1 AS ordinal"] + (["m.row_id AS row_id" if mapped else "CAST(NULL AS BIGINT) AS row_id"] if has_row_id else [])
            for _, kind, name in cols:
                expr = casts[name].replace(f'"{name}"', f't."{name}"') if name in present else "NULL"
                select.append(f'CAST({expr} AS {TYPES[kind]}) AS "{name}"')
            join = f"LEFT JOIN m_{table} m ON m.ordinal = t.rowid + 1" if mapped and has_row_id else ""
            try:
                if toggle_insertion_order:
                    _set_preserve_insertion_order(db, False)
                db.execute(f"CREATE TABLE {table} AS SELECT {', '.join(select)} FROM {tmp} t {join}")
            finally:
                if toggle_insertion_order:
                    _set_preserve_insertion_order(db, previous_order)
            failures = _csv_cast_failures(db, tmp, table, probe_cols, casts, rows)
            db.execute(f"DROP TABLE IF EXISTS temp.{tmp}")
            db.execute(f"DROP TABLE IF EXISTS temp.m_{table}")
        finally:
            if toggle_insertion_order:
                _set_preserve_insertion_order(db, previous_order)
    else:
        import polars as pl
        rows, values, failures, missing = _read_json(path, cols, shared=shared, kind=kind)
        mapped = bool(source and source[1] in ("available", "partial") and source[2] == rows)
        db.execute(_ddl(table, cols, has_row_id))
        if rows:
            row_ids = dict.fromkeys(range(1, rows + 1))
            if mapped and has_row_id:
                row_ids.update(db.execute("SELECT ordinal, row_id FROM source_rows WHERE source_id = ? AND subrow = 0",
                                          [source[0]]).fetchall())
            frame = {"ordinal": pl.Series(range(1, rows + 1), dtype=pl.Int64)}
            if has_row_id:
                frame["row_id"] = pl.Series(list(row_ids.values()), dtype=pl.Int64)
            for _, kind, name in cols:
                frame[name] = pl.Series(values[name], dtype=_polars_type(kind))
            insert_polars(db, table, pl.DataFrame(frame))
    linked = mapped or not has_row_id
    return rows, dict(availability="available" if linked else "partial", rows=rows, failures={k: v for k, v in failures.items() if v}, missing=missing)
