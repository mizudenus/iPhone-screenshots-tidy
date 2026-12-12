"""Deterministic entity extraction and strict validation for OCR lines.

Five entity kinds are extracted: ``url``, ``email``, ``phone``, ``date`` and
``amount``. Extraction is deliberately permissive; every candidate is then run
through an independent strict validator (a URL parser, an address parser, a
calendar check, a decimal parse) so that the evaluation can report a precision
proxy without ever reading OCR text by eye.

Privacy: this module never prints or logs OCR text. Callers receive spans and
canonical keys; the raw match is kept only for local validation and is marked
``repr=False`` so accidental dataclass printing cannot leak text.

Public surface:
    extract(text) -> list[EntityHit]        # all candidates, ``valid`` flag set
    valid_kinds(text) -> set[str]           # kinds with >=1 validated candidate
    count_by_kind(hits) -> dict[str, int]   # validated counts per kind
    to_counts(text) -> dict[str, int]       # convenience wrapper

All functions are pure and deterministic; no locale, clock, or randomness.
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from datetime import date
from decimal import Decimal, InvalidOperation
from urllib.parse import urlsplit

KINDS = ("url", "email", "phone", "date", "amount")

# Match-conflict priority: a longer, higher-priority span wins.
_PRIORITY = {"email": 0, "url": 1, "amount": 2, "phone": 3, "date": 4}

# --------------------------------------------------------------------------- #
# Patterns
# --------------------------------------------------------------------------- #

_URL_SCHEME = re.compile(r"\bhttps?://[^\s<>\"'`]+", re.I)
_URL_WWW = re.compile(r"\bwww\.[a-z0-9-]+(?:\.[a-z0-9-]+)+[^\s<>\"'`]*", re.I)
_URL_BARE = re.compile(
    r"\b(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+"
    r"(?:com|org|net|io|dev|app|co|ai|edu|gov|me|tv|xyz|shop|site|info)"
    r"(?:/[^\s<>\"'`]*)?",
    re.I,
)
_EMAIL = re.compile(
    r"\b[A-Z0-9](?:[A-Z0-9._%+-]*[A-Z0-9])?@(?:[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?\.)+"
    r"[A-Z]{2,24}\b",
    re.I,
)
_PHONE = re.compile(
    r"(?<![\d.\-/])"
    r"(?:\+\d{1,3}[\s.\-]?(?:\(\d{1,4}\)[\s.\-]?)?\d(?:[\d\s.\-]{4,16})\d"
    r"|\(?\d{3,4}\)?[\s.\-]\d{3}[\s.\-]\d{4})"
    r"(?![\d.\-/])"
)
_MONTH = (
    r"Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|"
    r"Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|"
    r"Dec(?:ember)?"
)
_DATE_MONTH = re.compile(
    rf"\b(?:{_MONTH})\.?\s+\d{{1,2}}(?:,?\s+\d{{2,4}})?\b", re.I
)
_DATE_NUMERIC = re.compile(r"\b\d{1,4}[-/.]\d{1,2}[-/.]\d{1,4}\b")
_AMOUNT_SYMBOL = re.compile(
    r"[€£¥₹$]\s?\d{1,3}(?:[,\s]\d{3})*(?:\.\d{1,2})?"
    r"|\d{1,3}(?:[,\s]\d{3})*(?:\.\d{1,2})?\s?"
    r"(?:USD|EUR|GBP|JPY|CNY|RMB|INR|CAD|AUD)\b",
    re.I,
)

_CURRENCY_CODES = {
    "$": "USD",
    "€": "EUR",
    "£": "GBP",
    "¥": "JPY",
    "₹": "INR",
    "US$": "USD",
    "CN¥": "CNY",
    "RMB": "CNY",
    "USD": "USD",
    "EUR": "EUR",
    "GBP": "GBP",
    "JPY": "JPY",
    "CNY": "CNY",
    "INR": "INR",
    "CAD": "CAD",
    "AUD": "AUD",
}

_MONTHS = {
    "jan": 1, "january": 1, "feb": 2, "february": 2, "mar": 3, "march": 3,
    "apr": 4, "april": 4, "may": 5, "jun": 6, "june": 6, "jul": 7, "july": 7,
    "aug": 8, "august": 8, "sep": 9, "sept": 9, "september": 9, "oct": 10,
    "october": 10, "nov": 11, "november": 11, "dec": 12, "december": 12,
}

_EMAIL_LOCAL_RE = re.compile(r"^[a-z0-9](?:[a-z0-9._%+-]*[a-z0-9])?$", re.I)
_DOMAIN_LABEL_RE = re.compile(r"^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$", re.I)

_URL_TRAILING = ".,);]}'\"!?"


@dataclass(frozen=True)
class EntityHit:
    """A candidate entity. ``raw`` is intentionally excluded from repr."""

    kind: str
    canonical: str
    start: int
    end: int
    valid: bool
    raw: str = field(default="", repr=False, compare=False)


# --------------------------------------------------------------------------- #
# Validators (precision instrument, independent of the extraction pattern)
# --------------------------------------------------------------------------- #


def _valid_url(raw: str) -> str | None:
    text = raw.strip().rstrip(_URL_TRAILING)
    if not text:
        return None
    if text.lower().startswith("www."):
        text = "http://" + text
    if "://" not in text:
        text = "http://" + text
    try:
        parts = urlsplit(text)
    except ValueError:
        return None
    if parts.scheme not in {"http", "https"}:
        return None
    host = (parts.hostname or "").strip().lower()
    if host.startswith("www."):
        host = host[4:]
    if not host or " " in host or "." not in host:
        return None
    if host.startswith(".") or host.endswith("."):
        return None
    tld = host.rsplit(".", 1)[-1]
    if not tld.isalpha() or not (2 <= len(tld) <= 24):
        return None
    if not all(_DOMAIN_LABEL_RE.match(label) for label in host.split(".")):
        return None
    path = parts.path.rstrip("/")
    return f"{host}{path}".lower()


def _valid_email(raw: str) -> str | None:
    text = raw.strip().rstrip(_URL_TRAILING).lower()
    if text.count("@") != 1:
        return None
    local, _, domain = text.partition("@")
    if not local or not domain or ".." in text:
        return None
    if not _EMAIL_LOCAL_RE.match(local):
        return None
    if not all(_DOMAIN_LABEL_RE.match(label) for label in domain.split(".")):
        return None
    tld = domain.rsplit(".", 1)[-1]
    if not tld.isalpha() or len(tld) < 2:
        return None
    return text


def _valid_phone(raw: str) -> str | None:
    text = raw.strip()
    digits = re.sub(r"\D", "", text)
    if not (7 <= len(digits) <= 15):
        return None
    if set(digits) == {"0"}:
        return None
    has_structure = bool(re.search(r"[+\-().\s]", text))
    if not has_structure:
        return None  # bare digit runs are not phone numbers in screenshots
    # Reject shapes that are almost certainly a date or an amount.
    if re.fullmatch(r"\d{4}[\s.\-]\d{1,2}[\s.\-]\d{1,2}", text):
        return None
    if re.search(r"[€£¥₹$]", text):
        return None
    return digits


def _valid_date(raw: str) -> str | None:
    text = raw.strip().rstrip(_URL_TRAILING)
    month_match = re.fullmatch(r"([A-Za-z]+)\.?\s+(\d{1,2})(?:,?\s+(\d{2,4}))?", text)
    if month_match:
        month = _MONTHS.get(month_match.group(1).lower())
        day = int(month_match.group(2))
        year_text = month_match.group(3)
        year = None
        if year_text:
            year = int(year_text)
            if len(year_text) == 2:
                year += 2000
        if month and 1 <= day <= 31:
            if year is not None and not (1990 <= year <= 2100):
                return None
            return f"{year:04d}-{month:02d}-{day:02d}" if year else f"--{month:02d}-{day:02d}"
        return None
    parts = re.split(r"[-/.]", text)
    if len(parts) != 3:
        return None
    a, b, c = parts
    year: int | None = None
    if len(a) == 4:
        year, rest = int(a), (b, c)
    elif len(c) == 4:
        year, rest = int(c), (a, b)
    elif len(c) == 2:
        year, rest = 2000 + int(c), (a, b)
    else:
        return None
    if not (1990 <= year <= 2100):
        return None
    try:
        first, second = int(rest[0]), int(rest[1])
    except ValueError:
        return None
    month, day = (first, second) if first <= 12 else (second, first)
    try:
        date(year, month, day)
    except ValueError:
        return None
    return f"{year:04d}-{month:02d}-{day:02d}"


def _valid_amount(raw: str) -> str | None:
    text = raw.strip()
    code = None
    upper = text.upper()
    for token, resolved in _CURRENCY_CODES.items():
        if token in upper:
            code = resolved
            break
    if code is None:
        return None
    number = re.sub(r"[€£¥₹$]|USD|EUR|GBP|JPY|CNY|RMB|INR|CAD|AUD", "", upper)
    number = number.replace(",", "").replace(" ", "")
    if not number:
        return None
    try:
        value = Decimal(number)
    except InvalidOperation:
        return None
    if value <= 0 or value >= Decimal("1000000000"):
        return None
    cents = int((value * 100).to_integral_value())
    return f"{code}:{cents}"


_VALIDATORS = {
    "url": _valid_url,
    "email": _valid_email,
    "phone": _valid_phone,
    "date": _valid_date,
    "amount": _valid_amount,
}

_PATTERNS = {
    "url": (_URL_SCHEME, _URL_WWW, _URL_BARE),
    "email": (_EMAIL,),
    "phone": (_PHONE,),
    "date": (_DATE_MONTH, _DATE_NUMERIC),
    "amount": (_AMOUNT_SYMBOL,),
}


# --------------------------------------------------------------------------- #
# Extraction
# --------------------------------------------------------------------------- #


def _candidates(text: str, kind: str) -> list[tuple[int, int, str]]:
    spans: list[tuple[int, int, str]] = []
    for pattern in _PATTERNS[kind]:
        for match in pattern.finditer(text):
            value = match.group(0)
            if value.strip():
                spans.append((match.start(), match.end(), value))
    return spans


def extract(text: str) -> list[EntityHit]:
    """All candidates with validated flags, spans conflict-resolved."""
    if not text:
        return []
    spans: list[tuple[int, int, str, str]] = []
    for kind in KINDS:
        for start, end, raw in _candidates(text, kind):
            spans.append((start, end, kind, raw))

    # Prefer earlier, longer, higher-priority spans when candidates overlap.
    spans.sort(key=lambda item: (item[0], -(item[1] - item[0]), _PRIORITY[item[2]]))
    taken: list[tuple[int, int]] = []
    hits: list[EntityHit] = []
    for start, end, kind, raw in spans:
        if any(start < t_end and t_start < end for t_start, t_end in taken):
            continue
        taken.append((start, end))
        canonical = _VALIDATORS[kind](raw)
        hits.append(
            EntityHit(
                kind=kind,
                canonical=canonical or "",
                start=start,
                end=end,
                valid=canonical is not None,
                raw=raw,
            )
        )
    hits.sort(key=lambda hit: (hit.start, hit.end))
    return hits


def valid_hits(hits: list[EntityHit]) -> list[EntityHit]:
    return [hit for hit in hits if hit.valid]


def count_by_kind(hits: list[EntityHit], *, only_valid: bool = True) -> dict[str, int]:
    counts = {kind: 0 for kind in KINDS}
    for hit in hits:
        if only_valid and not hit.valid:
            continue
        counts[hit.kind] += 1
    return counts


def valid_kinds(text: str) -> set[str]:
    return {hit.kind for hit in extract(text) if hit.valid}


def to_counts(text: str) -> dict[str, int]:
    return count_by_kind(extract(text))


def same_entity(kind: str, left: str, right: str) -> bool:
    """Cross-engine equality, tolerant of phone formatting differences."""
    if left == right:
        return True
    if kind == "phone" and left.isdigit() and right.isdigit():
        short, long = sorted((left, right), key=len)
        return len(short) >= 7 and long.endswith(short)
    return False


def canonical_set(hits: list[EntityHit]) -> set[str]:
    return {f"{hit.kind}:{hit.canonical}" for hit in hits if hit.valid}
