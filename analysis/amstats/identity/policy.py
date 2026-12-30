"""Shared compatibility vetoes for candidate links.

Rules propose candidates; these predicates decide compatibility. Each helper
takes SQL expressions and returns a SQL boolean that is never NULL unless
stated. Rule modules must not restate these conditions inline.
"""

from amstats.identity.match import DURATION_TOLERANCE_MS


def agrees_or_unknown(left, right):
    """Known values must be equal. A missing value on either side is no conflict."""
    return f"({left} IS NULL OR {right} IS NULL OR {left}={right})"


def agrees_if_observed(observed, candidate):
    """An observed value requires an equal candidate. A NULL candidate yields NULL (not a match)."""
    return f"({observed} IS NULL OR {observed}={candidate})"


def duration_within(left, right, tolerance_ms=DURATION_TOLERANCE_MS):
    """Both durations must be known, positive and within tolerance."""
    return (f"coalesce({left}>0 AND {right}>0 "
            f"AND abs({left}-{right})<={int(tolerance_ms)}, false)")


def same_audio_variant(left_risk, right_risk):
    """Live, remix, acoustic and similar audio never matches unmarked audio.

    Inputs are ev_obs_match_keys.qual_audio_risk, where NULL means the title has
    no trailing qualifier and is therefore treated as unmarked.
    """
    return f"(coalesce({left_risk},false)=coalesce({right_risk},false))"


def no_added_audio_variant(play_risk, track_risk):
    """Veto a marked play on unmarked audio, or two known markers that differ.

    An unmarked play may still match a marked track: Play Activity often omits
    a qualifier that the album title or library title carries, so its absence is
    missing information rather than a conflict. Tighten only with reviewed labels.
    """
    return f"coalesce({play_risk}={track_risk}, NOT coalesce({play_risk},false))"
