"""Canonical event timestamps when a provider sends missing or malformed values."""

from app.services.economic_calendar.economic_event_identity import (
    canonical_istanbul_iso,
)


def test_missing_timestamp_has_empty_identity_component():
    assert canonical_istanbul_iso(None) == ""


def test_naive_timestamp_assumes_istanbul_timezone():
    assert canonical_istanbul_iso("2026-08-17T12:00:00") == "2026-08-17T12:00:00+03:00"


def test_malformed_timestamp_retains_trimmed_original():
    assert canonical_istanbul_iso(" invalid timestamp ") == "invalid timestamp"
