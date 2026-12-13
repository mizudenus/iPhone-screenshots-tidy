#!/usr/bin/env python3
"""S3-3 paraphrase probe set: 20 authored query/target pairs, fiction only.

Every string here is invented for this benchmark. None is OCR from a real
screenshot, and none names a real person, place, or account.

The point of the set is vocabulary mismatch: each query uses different wording
from the target snippet it should retrieve, so a lexical search (FTS5) would
miss it. Distractors are generated deterministically from fixed word lists so
that the candidate pool is large enough for a top-10 hit to mean something:
with 20 candidates the random baseline is 10/20, so the 12/20 threshold in spec
S3-3 would be nearly vacuous. With 20 targets + 100 distractors it is 10/120.

Usage:
  python paraphrase_set.py --out /tmp/paraphrase.json
  python paraphrase_set.py --selftest
"""

import argparse
import json
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0] if "/" in __file__ else ".")
from filter_rules import select_lines  # noqa: E402

AUTHORED_ITEMS = [
    ("when is my tooth doctor visit", "dentist appointment moved to thursday"),
    ("monthly housing payment deadline", "rent due on the first"),
    ("japan airplane departure time", "flight to osaka leaves at six"),
    ("bread yeast culture maintenance", "sourdough starter needs feeding"),
    ("auto policy price next year", "car insurance renewal quote"),
    ("borrowed novel due date", "library book return by friday"),
    ("share the restaurant cost among us", "split the bill three ways"),
    ("yearly medical exam outcome", "annual health check results"),
    ("lodging reservation called off", "hotel booking cancelled"),
    ("when to water the houseplants", "plant watering schedule"),
    ("presentation deck deadline for the event", "conference talk slides due monday"),
    ("bicycle repair receipt", "bike chain replaced"),
    ("wifi admin login reset", "password reset for the router"),
    ("collect the celebration dessert", "birthday cake order pickup"),
    ("government money back accepted", "tax refund approved"),
    ("fitness club subscription on hold", "gym membership paused"),
    ("travel document picture required", "new passport photo needed"),
    ("power utility charge went up", "electricity bill higher this month"),
    ("company retreat venue moved", "team offsite location changed"),
    ("cinema seats reserved", "movie tickets booked for saturday"),
]

_VERBS = ["renew", "cancel", "confirm", "update", "review", "pay", "collect", "postpone"]
_NOUNS = ["subscription", "invoice", "appointment", "delivery", "booking",
          "receipt", "estimate", "schedule", "reservation", "reminder"]
_TAILS = ["before noon", "on monday", "next week", "by friday"]


def distractors():
    """Deterministic 8x10x4 = 320 plausible UI lines, unrelated to the targets."""
    out = []
    for v in _VERBS:
        for n in _NOUNS:
            for t in _TAILS:
                out.append("%s %s %s" % (v, n, t))
    return out


def build():
    return {
        "note": "authored fiction; not OCR from any real screenshot",
        "items": [{"q": q, "target": t} for q, t in AUTHORED_ITEMS],
        "distractors": distractors(),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out")
    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args()

    data = build()
    targets = [it["target"] for it in data["items"]]
    assert len(set(targets)) == len(targets), "duplicate targets"
    assert len(targets) == 20, "expected 20 authored items"
    assert not (set(targets) & set(data["distractors"])), "target leaked into distractors"

    # The frozen filter must keep every target: a snippet the filter drops can
    # never be retrieved, so the eval would be measuring the filter, not recall.
    dropped = [t for t in targets if select_lines([(t, 0.99)]) != t]
    assert not dropped, "target dropped by filter: %r" % dropped[:1]

    if args.out:
        with open(args.out, "w") as fh:
            json.dump(data, fh, indent=1, sort_keys=True)
        print("wrote %s: %d items, %d distractors, %d candidates"
              % (args.out, len(data["items"]), len(data["distractors"]),
                 len(targets) + len(data["distractors"])))
    if args.selftest or not args.out:
        print("selftest OK: 20 targets survive the frozen filter")
    return 0


if __name__ == "__main__":
    sys.exit(main())
