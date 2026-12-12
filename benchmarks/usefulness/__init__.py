"""Phase 2 usefulness rules and entity-extraction evaluation (local only).

Modules:
    entities      extraction + strict validation for url/email/phone/date/amount
    usefulness    deterministic keep / review / discard scoring with reasons
    label_helper  opaque-id layout fingerprints + local label authoring
    evaluate      metrics vs hand labels, entity precision proxies, runtime

See ``README.md`` for thresholds, measured aggregates, and the iOS-parity table.
"""
