"""Deterministic Phase 2 usefulness rules (v1) for OCR'd screenshots.

The rules turn one asset's OCR lines into:

    score    float in [0, 1]   (higher = more likely worth keeping)
    verdict  "keep" | "review" | "discard"   (score bucketed by thresholds)
    reasons  tuple[str, ...]   (generic, user-showable strings; never raw OCR)
    signals  dict[str, float]  (aggregate features; safe to log)

Design constraints
------------------
* Deterministic and pure: same lines in, same assessment out. No clock, no
  locale, no randomness, no I/O.
* Text never leaves this module except as counts and matched *patterns*. Reason
  strings come from a closed vocabulary defined below, so a caller can display
  them without exposing the screenshot's content.
* Engine-agnostic: accepts any sequence of objects with ``text`` and optional
  ``bbox`` (x, y_top, width, height) normalised to 0..1, matching
  ``phase0.models.Line``. Missing bboxes degrade gracefully to a character-count
  coverage proxy.
* iOS parity target: every threshold and weight is a module constant so the
  Swift port (Iris) can mirror them 1:1. See ``README.md`` for the port table.

The rules are Stage A of DEV_PLAN.md §7.1: they sort into keep / review /
discard and never delete anything.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Iterable, Mapping, Protocol, Sequence

from . import entities

# --------------------------------------------------------------------------- #
# Tunables (mirror these exactly in Swift)
# --------------------------------------------------------------------------- #

KEEP_THRESHOLD = 0.75
DISCARD_THRESHOLD = 0.35

# Content volume.
DENSE_LINES = 15
SOLID_LINES = 8
MIN_CONTENT_LINES = 4
SHORT_LINES = 3

# Line length, measured in effective characters: Latin/digit characters count 1,
# CJK/kana/hangul count 2 (three CJK glyphs carry roughly six Latin characters of
# information, so a 3-glyph line must not look like a 3-character stub).
LONG_LINE = 16
STUB_LINE = 3.5

# Text coverage as a fraction of the image area.
DENSE_COVERAGE = 0.20
LOW_COVERAGE = 0.035

# Repetition.
HIGH_REPETITION = 0.50
MILD_REPETITION = 0.30
DOMINANT_LINE_SHARE = 0.45

# Noise shares, measured over content lines.
STATUS_SHARE = 0.20
KEYBOARD_SHARE = 0.30
SETTINGS_SHARE = 0.30
CHROME_SHARE = 0.40

# Keyboard triage: only harmful when there is little text above the keyboard.
KEYBOARD_BAND_Y = 0.60
MIN_CONTENT_ABOVE_KEYBOARD = 4

# Weighted score composition (must sum to 1.0; mirrored in Swift).
WEIGHT_VOLUME = 0.22
WEIGHT_LENGTH = 0.16
WEIGHT_COVERAGE = 0.22
WEIGHT_ENTITIES = 0.10
WEIGHT_REPETITION = 0.10
WEIGHT_NOISE = 0.20

MAX_REASONS = 4

# --------------------------------------------------------------------------- #
# Noise vocabularies (generic UI words, not user content)
# --------------------------------------------------------------------------- #

_STATUS_PATTERNS = (
    re.compile(r"^\d{1,2}[:.]\d{2}$"),  # status-bar clock
    re.compile(r"^\d{1,3}\s?%$"),  # battery percentage
    re.compile(r"^(?:LTE|5G|4G|3G|EDGE|Wi-?Fi|No SIM|SOS|Search)$", re.I),
    re.compile(r"^(?:Battery|Charging|Airplane Mode|Bluetooth|VPN)$", re.I),
)

_KEYBOARD_TOKENS = {
    "q", "w", "e", "r", "t", "y", "u", "i", "o", "p",
    "a", "s", "d", "f", "g", "h", "j", "k", "l",
    "z", "x", "c", "v", "b", "n", "m",
    "space", "return", "shift", "delete", "caps", "123", "globe",
    "qwertyuiop", "asdfghjkl", "zxcvbnm",
}

_SETTINGS_TOKENS = {
    "settings", "general", "privacy", "privacy & security", "security",
    "notifications", "bluetooth", "wi-fi", "wifi", "cellular", "about",
    "accessibility", "display & brightness", "display", "brightness",
    "sounds & haptics", "sounds", "haptics", "focus", "screen time",
    "storage", "battery", "app store", "icloud", "wallet", "siri & search",
    "password", "passwords", "face id", "touch id", "software update",
    "airplane mode", "personal hotspot", "mobile data", "background app refresh",
    "keyboard", "language & region", "date & time", "location", "tracking",
}

_CHROME_TOKENS = {
    "cancel", "done", "back", "next", "skip", "continue", "ok", "close",
    "edit", "share", "delete", "save", "search", "dismiss", "retry", "later",
    "allow", "not now", "got it",
}

_NON_WORD = re.compile(r"[^\w\s]", re.UNICODE)
_SPACE = re.compile(r"\s+")
_ALNUM = re.compile(r"[^\W_]", re.UNICODE)
_CJK = re.compile(r"[\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uac00-\ud7af]")


class LineLike(Protocol):
    text: str
    bbox: tuple[float, float, float, float] | None


@dataclass(frozen=True)
class Assessment:
    score: float
    verdict: str
    reasons: tuple[str, ...]
    signals: Mapping[str, float]
    entity_counts: Mapping[str, int]


# --------------------------------------------------------------------------- #
# Signal helpers
# --------------------------------------------------------------------------- #


def _normalise(text: str) -> str:
    return _SPACE.sub(" ", text.strip()).casefold()


def _effective_len(text: str) -> int:
    """Visible characters, with CJK/kana/hangul weighted 2 (information density).

    A three-glyph CJK line is real content, not a three-character stub; without
    this weighting every zh-Hans / ja-JP screenshot looks "short-lined".
    """
    compact = _SPACE.sub("", text)
    glyphs = len(_ALNUM.findall(compact))
    return glyphs + len(_CJK.findall(compact))


def _strip_edges(text: str) -> str:
    return _NON_WORD.sub("", text.casefold())


def _band_centre(bbox: tuple[float, float, float, float]) -> float:
    _, y, _, height = bbox
    return y + height / 2.0


def _coverage(lines: Sequence[LineLike]) -> tuple[float, float]:
    """Return (coverage, share of lines carrying a bbox)."""
    if not lines:
        return 0.0, 0.0
    area = 0.0
    with_box = 0
    for line in lines:
        bbox = getattr(line, "bbox", None)
        if not bbox or len(bbox) != 4:
            continue
        with_box += 1
        _, _, width, height = bbox
        area += max(0.0, min(1.0, float(width))) * max(0.0, min(1.0, float(height)))
    return min(1.0, area), with_box / len(lines)


def _is_keyboard_line(text: str) -> bool:
    key = _normalise(text)
    if key in _KEYBOARD_TOKENS:
        return True
    # Single Latin letters are keyboard keys; single CJK glyphs are content.
    return len(key) == 1 and key.isascii() and key.isalpha()


def _is_status_line(text: str) -> bool:
    key = text.strip()
    return any(pattern.match(key) for pattern in _STATUS_PATTERNS)


def _is_settings_line(text: str) -> bool:
    key = _normalise(text)
    return key in _SETTINGS_TOKENS or key.rstrip(">›").strip() in _SETTINGS_TOKENS


def _is_chrome_line(text: str) -> bool:
    return _normalise(text) in _CHROME_TOKENS


# --------------------------------------------------------------------------- #
# Assessment
# --------------------------------------------------------------------------- #


def assess(lines: Iterable[LineLike]) -> Assessment:
    content = [line for line in lines if _ALNUM.search(getattr(line, "text", "") or "")]
    texts = [getattr(line, "text", "") for line in content]
    total = len(content)

    chars = sum(_effective_len(text) for text in texts)
    avg_len = (chars / total) if total else 0.0
    coverage, bbox_share = _coverage(content)
    estimated_coverage = bbox_share < 0.5
    if estimated_coverage:
        # Fallback: ~4,000 visible characters is roughly a dense phone screen.
        coverage = min(0.5, chars / 4000.0)

    counted: dict[str, int] = {}
    for text in texts:
        key = _strip_edges(text)
        if key:
            counted[key] = counted.get(key, 0) + 1
    unique = len(counted)
    repetition = 1.0 - (unique / total) if total else 0.0
    dominant = (max(counted.values()) / total) if counted else 0.0

    status = sum(1 for text in texts if _is_status_line(text))
    settings = sum(1 for text in texts if _is_settings_line(text))
    chrome = sum(1 for text in texts if _is_chrome_line(text))
    keyboard = sum(1 for text in texts if _is_keyboard_line(text))

    def share(value: int) -> float:
        return (value / total) if total else 0.0

    above_keyboard = 0
    for line in content:
        bbox = getattr(line, "bbox", None)
        text = getattr(line, "text", "")
        if bbox and _band_centre(bbox) > KEYBOARD_BAND_Y:
            continue
        if not _is_keyboard_line(text):
            above_keyboard += 1
    keyboard_overlay = (
        share(keyboard) >= KEYBOARD_SHARE
        and above_keyboard <= MIN_CONTENT_ABOVE_KEYBOARD
    )

    joined = "\n".join(texts)
    hits = entities.extract(joined)
    entity_counts = entities.count_by_kind(hits, only_valid=True)
    kinds_present = sum(1 for value in entity_counts.values() if value)

    signals: dict[str, float] = {
        "line_count": float(total),
        "avg_line_length": round(avg_len, 3),
        "coverage": round(coverage, 4),
        "coverage_estimated": 1.0 if estimated_coverage else 0.0,
        "repetition_ratio": round(repetition, 4),
        "dominant_line_share": round(dominant, 4),
        "status_share": round(share(status), 4),
        "keyboard_share": round(share(keyboard), 4),
        "settings_share": round(share(settings), 4),
        "chrome_share": round(share(chrome), 4),
        "entity_types": float(kinds_present),
        "chars": float(chars),
    }

    reasons: list[str] = []
    if total == 0:
        return Assessment(
            score=0.0,
            verdict="discard",
            reasons=("very little text",),
            signals=signals,
            entity_counts=dict(entity_counts),
        )

    # Weighted score: every component is normalised to [0, 1], then blended.
    volume = min(1.0, total / DENSE_LINES)
    length = min(1.0, avg_len / LONG_LINE)
    coverage_score = min(1.0, coverage / DENSE_COVERAGE)
    entity_score = min(1.0, kinds_present / 3.0)
    repetition_score = max(0.0, 1.0 - (repetition / HIGH_REPETITION))
    noise_penalty = max(
        min(1.0, share(status) / 0.5),
        min(1.0, share(settings) / 0.5),
        1.0 if keyboard_overlay else min(1.0, share(keyboard) / 0.6) * 0.4,
        min(1.0, share(chrome) / 0.8) * 0.5,
    )
    noise_score = 1.0 - noise_penalty
    score = (
        WEIGHT_VOLUME * volume
        + WEIGHT_LENGTH * length
        + WEIGHT_COVERAGE * coverage_score
        + WEIGHT_ENTITIES * entity_score
        + WEIGHT_REPETITION * repetition_score
        + WEIGHT_NOISE * noise_score
    )
    score = max(0.0, min(1.0, round(score, 4)))

    # Reasons are threshold calls on the same signals; they explain, not score.
    if total >= DENSE_LINES:
        reasons.append("dense text")
    elif total <= SHORT_LINES:
        reasons.append("very little text")

    if avg_len >= LONG_LINE and total >= MIN_CONTENT_LINES:
        reasons.append("multi-line content")
    elif avg_len < STUB_LINE:
        reasons.append("short lines only")

    if coverage < LOW_COVERAGE:
        reasons.append("low text coverage")

    if repetition >= HIGH_REPETITION:
        reasons.append("mostly repeated lines")
    elif repetition >= MILD_REPETITION:
        reasons.append("repeated lines")
    if dominant >= DOMINANT_LINE_SHARE:
        reasons.append("one line dominates")

    if share(status) >= STATUS_SHARE:
        reasons.append("looks like a status bar")
    if keyboard_overlay:
        reasons.append("keyboard overlay with little content")
    if share(settings) >= SETTINGS_SHARE:
        reasons.append("settings-style list")
    if share(chrome) >= CHROME_SHARE and total <= SOLID_LINES:
        reasons.append("navigation chrome only")

    if kinds_present:
        labels = {
            "url": "contains a link",
            "email": "contains an email address",
            "phone": "contains a phone number",
            "date": "contains a date",
            "amount": "contains an amount",
        }
        for kind in entities.KINDS:
            if entity_counts.get(kind):
                reasons.append(labels[kind])

    verdict = classify(score)

    if not reasons:
        reasons.append(
            "dense content" if verdict == "keep" else "mixed signals"
        )
    ordered = _order_reasons(reasons, verdict)
    return Assessment(
        score=score,
        verdict=verdict,
        reasons=tuple(ordered[:MAX_REASONS]),
        signals=signals,
        entity_counts=dict(entity_counts),
    )


def classify(score: float) -> str:
    if score >= KEEP_THRESHOLD:
        return "keep"
    if score <= DISCARD_THRESHOLD:
        return "discard"
    return "review"


def _order_reasons(reasons: Iterable[str], verdict: str) -> list[str]:
    """De-duplicate, then lead with the reasons that explain the verdict."""
    positive = {
        "dense text", "multi-line content", "dense content",
        "contains a link", "contains an email address", "contains a phone number",
        "contains a date", "contains an amount",
    }
    seen: list[str] = []
    for reason in reasons:
        if reason not in seen:
            seen.append(reason)
    if verdict == "keep":
        return [r for r in seen if r in positive] + [r for r in seen if r not in positive]
    return [r for r in seen if r not in positive] + [r for r in seen if r in positive]


def assess_texts(texts: Sequence[str], bboxes: Sequence[tuple | None] | None = None) -> Assessment:
    """Convenience for tests and synthetic data (no DB dependency)."""

    @dataclass
    class _Line:
        text: str
        bbox: tuple[float, float, float, float] | None

    boxes = list(bboxes) if bboxes is not None else [None] * len(texts)
    return assess([_Line(text, box) for text, box in zip(texts, boxes)])
