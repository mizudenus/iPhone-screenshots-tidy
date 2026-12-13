#!/usr/bin/env python3
"""Frozen content-line filter for the Phase 3 semantic index (spec §4.1).

This module is the normative definition of *which OCR lines are embedded*. It is
deliberately dependency-free and deterministic: same input lines in the same
order always yield the same embedded text, byte for byte.

Rules, applied in order to each OCR line (confidence + text):
  R1  drop lines with confidence < 0.5
  R2  drop lines that are status-bar chrome (exact whole-line match after
      trimming and NFKC normalization; see STATUS_BAR_PATTERNS)
  R3  drop empty lines
  R4  drop lines whose normalized form is shorter than 2 characters
  R5  drop exact duplicate normalized lines after the first occurrence
Then, across the surviving lines in reading order:
  R6  join with a single space and cut at the last whole line that keeps the
      embedded text within 1,000 characters; never cut mid-line
  R7  if nothing survives, the asset gets no vector (and no semantic hit)

Status-bar patterns are anchored whole-line matches. They cover the iOS status
bar as OCR sees it: clock, battery percentage, carrier/network tokens, and the
"No SIM"/"Searching" states. Screenshot chrome is otherwise handled by the
existing usefulness score, which is not an input here on purpose - the filter
must stay independent of any later ranking change.

Deliberate non-rules: no stemming, no lowercasing, no punctuation stripping, no
language detection. The embedding model does its own tokenization; any extra
normalization would be unreproducible across model revisions.
"""

import re
import unicodedata

CONFIDENCE_FLOOR = 0.5
CHAR_CAP = 1000
MIN_NORMALIZED_LENGTH = 2

STATUS_BAR_PATTERNS = (
    r"\d{1,2}:\d{2}",                          # 9:41, 21:05
    r"\d{1,2}:\d{2}\s*[APap]\.?[Mm]\.?",       # 9:41 AM
    r"\d{1,3}\s?%",                            # 83%
    r"(5G\+?|LTE|4G|3G|E|Wi-?Fi|WLAN|VPN|SOS|No SIM|Searching.*)",
)
_STATUS_BAR_RE = re.compile(r"^(?:%s)$" % "|".join(STATUS_BAR_PATTERNS))


def normalize(text):
    """NFKC, collapse internal whitespace, strip ends. Nothing else."""
    return " ".join(unicodedata.normalize("NFKC", text).split())


def is_status_bar(normalized):
    return bool(_STATUS_BAR_RE.match(normalized))


def select_lines(lines):
    """lines: iterable of (text, confidence). Returns the text to embed (str).

    Returns "" when the asset must be skipped (R7).
    """
    kept = []
    seen = set()
    for text, confidence in lines:
        if confidence < CONFIDENCE_FLOOR:                       # R1
            continue
        norm = normalize(text)
        if not norm:                                            # R3
            continue
        if is_status_bar(norm):                                 # R2
            continue
        # R4 is semantic-index only (Sentinel sign-off 2026-12-13): never applied to FTS, OCR storage, deletion, review, or evidence.
        if len(norm) < MIN_NORMALIZED_LENGTH:                    # R4
            continue
        if norm in seen:                                        # R5
            continue
        seen.add(norm)
        kept.append(norm)

    out = ""
    for norm in kept:                                           # R6
        candidate = norm if not out else out + " " + norm
        if len(candidate) > CHAR_CAP:
            break
        out = candidate
    return out                                                     # R7 covered by ""


if __name__ == "__main__":
    fixtures = [
        (("9:41", 0.99), ("83%", 0.98), ("5G", 0.9), ("Duolingo", 0.97),
         ("Your daily streak is 12 days", 0.95), ("Continue", 0.93)),
        (("9:41", 0.99), ("low confidence line", 0.20), ("ok", 0.9)),
        (("9:41", 0.99), ("83%", 0.98), ("", 0.99), ("Wi-Fi", 0.9)),
        (("Repeat me", 0.9), ("Repeat me", 0.9), ("different", 0.9)),
        (("x" * 600, 0.9), ("y" * 600, 0.9)),
        # R2 chrome, known false drop: a percentage-only line carries content but
        # matches the battery/signal pattern, so it is dropped (Sentinel, 2026-12-13).
        (("83%", 0.98),),
        # R2 chrome: a clock-only line is status-bar chrome.
        (("10:30", 0.99),),
        # R4: one normalized character of non-chrome content is dropped by length.
        (("q", 0.99),),
        # R4 boundary: two normalized characters of non-chrome content survive.
        (("Go", 0.9),),
    ]
    expected = [
        "Duolingo Your daily streak is 12 days Continue",
        "ok",
        "",
        "Repeat me different",
        "x" * 600,
        "",
        "",
        "",
        "Go",
    ]
    for (fx, exp) in zip(fixtures, expected):
        got = select_lines(fx)
        assert got == exp, (got[:60], exp[:60])
    # Rule attribution: the chrome fixtures are dropped by R2 itself, and the
    # length fixtures are decided by R4 alone (R2 matches neither string).
    assert is_status_bar(normalize("83%"))
    assert is_status_bar(normalize("10:30"))
    assert normalize("q") == "q" and not is_status_bar("q")
    assert len(normalize("Go")) == 2 and not is_status_bar("Go")
    print("filter self-test OK (%d fixtures)" % len(fixtures))
