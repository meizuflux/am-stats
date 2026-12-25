"""Shared Play Activity row eligibility helpers.

Only rows whose trimmed labels are exactly ``Event Type == PLAY_END`` and
``Media Type == AUDIO`` contribute listening aggregates. Callers retain their
own date, timestamp, and duration validation.
"""

from __future__ import annotations

PLAY_END_EVENT_TYPE = "PLAY_END"
AUDIO_MEDIA_TYPE = "AUDIO"

AUDIO_PLAY_END = "audio_play_end"
NON_AUDIO_PLAY_END = "non_audio_play_end"
OTHER_EVENT = "other"


def _row_label(value: object) -> str:
    return "" if value is None else str(value).strip()


def classify_play_activity_row(
    event_type: object, media_type: object
) -> str:
    """Classify a Play Activity row by its trimmed Event Type and Media Type."""
    if _row_label(event_type) != PLAY_END_EVENT_TYPE:
        return OTHER_EVENT
    if _row_label(media_type) != AUDIO_MEDIA_TYPE:
        return NON_AUDIO_PLAY_END
    return AUDIO_PLAY_END


def is_audio_play_end(event_type: object, media_type: object) -> bool:
    """Return True only for AUDIO PLAY_END rows."""
    return classify_play_activity_row(event_type, media_type) == AUDIO_PLAY_END
