# Screenshot Vault — test plan

How every requirement is verified, what the evidence is, and what a bot is not allowed to
claim. Requirements are in `docs/plan/REQUIREMENTS.md`; bars are in `docs/plan/NFR.md`;
architecture and gate mechanics are in `docs/tech/TECH_DESIGN.md`.

Last updated: 2026-12-15.

## 1. Principles

1. Evidence comes from the commit under test. A pass cites a command or report produced at
   that commit; earlier results do not transfer across a code change unless the change is
   docs-only.
2. Evidence is aggregate-only: counts, latency, booleans, fixed copy, closed codes. No
   filenames, OCR text, entity values, asset/PhotoKit identifiers, or device IDs.
3. If a check cannot be executed by a bot on this host, it is **NOT INSPECTABLE** — never a
   pass. If only half a condition is verifiable, it is **PARTIAL**.
4. One simulator gate and one device run at a time (`.locks/`).
5. Synthetic fixtures for UI/device evidence. Real-library screens and Recently Deleted
   screens are never evidence.

## 2. Verification layers

| Layer | Tool | Proves | Limits |
|---|---|---|---|
| Pure model / harness | `ios/Harness/run.sh` (macOS) | Data layer, rules, selection model, decoding, export serialization, parity | No UI, no PhotoKit |
| Simulator gate | `scripts/sim_gate.sh` | End-to-end index + fixed `duolingo` query + 20-key `gate.json` on a clean synthetic library | No tap automation; DEBUG `-gate` path |
| Benchmarks | `benchmarks/cleanup_latency/`, `benchmarks/latency_1000/`, `benchmarks/usefulness/`, `phase0/` | Latency budgets, OCR recall, usefulness parity | Synthetic data; not device frame pacing |
| Device gate | `scripts/device_gate.sh` | Real PhotoKit/OCR/counts/latency on the phone | Device freed only by human; id never echoed |
| Static audit | Code review + `git grep` | Permission/network/pasteboard surface, copy strings, identifier exposure | Cannot run behavior |
| Human pass | Device/simulator by the user | Taps, VoiceOver speech/focus, Dynamic Type rendering, Recently Deleted placement | Only the human reports results |

## 3. Requirement coverage

| Requirement | Primary verification | Layer | Bot status |
|---|---|---|---|
| F1 scan/index (no silent skips, retry, low disk) | sim gate + device gate + forced-failure retry | Gate | Verifiable |
| F2 OCR (Vision passes, lines stored) | harness decode fixtures + sim/device line counts | Harness + gate | Verifiable |
| F3 search (Duolingo, states, latency) | sim/device gate (`searchHits`, p95) + harness | Gate | Verifiable; VoiceOver speech human |
| F4 entities/usefulness/source app/cards | harness parity tests + device entity counts | Harness | Verifiable |
| F5 export X0/X1 | harness serializers; launch sweep runtime | Harness + sim | File cleanup verifiable; share/tap NOT INSPECTABLE |
| F5.5 combined content export | harness (`ContentExport`/`ContentExportFile` checks: format, escaping, cap 1/50, rejection 0/51/empty, write/sweep/remove); typecheck; sim gate for unchanged indexing/search | Harness + sim | Harness-verifiable fields gated at 1251/0; tap path, share handoff, Files round-trip, airplane-mode identity NOT INSPECTABLE |
| F9 IA/auto-scan/copy (2026-12-15) | typecheck; harness for copy + identifiers; sim gate (`-gate` no auto-scan; tab 0 search results); static audit (no new permission/entitlement/network/schema/gate key, one `performChanges`) | Harness + sim + audit | Static/harness/sim verifiable; taps (pill, Scan sheet Done, Export N…, Select All in toolbar), auto-scan on a real permission state, VoiceOver, Dynamic Type NOT INSPECTABLE |
| F6 cleanup C-DEL-1…7 | harness C4/D9–D13; sim static states | Harness + sim | Selection model verifiable; taps NOT INSPECTABLE. C-DEL-2 amended 2026-12-14: no per-item ack; gate PASS at `855c044` (harness 1220, 4 synthetic T1 screens) |
| F6.8–F6.11 R1 grid/Select All/Keep | harness (model), sim screenshots (static) | Harness | Gated at `6045d3b` (harness 1040, 7 synthetic screens); checkmarks/notices tap-dependent; device p95 unmeasured |
| F6.12–F6.15 R2 chips/per-chip Select All/**Review N…** | harness (chip order/counts/identifiers, tile VoiceOver, action titles), sim static screens | Harness | Gated at `9e6c582` (harness 1227, sim 23/23, 20 keys); taps/VoiceOver speech/Dynamic Type NOT INSPECTABLE; O-2 residual, O-3 accepted limitation, O-4 wording open |
| F7 semantic search | none | — | Parked; must prove offline model first |
| F8 governance/evidence | `gate.json` key check, privacy sweeps in each gate | Gate + audit | Verifiable |
| NFR-1.2 C0 budget | `benchmarks/cleanup_latency/` | Benchmark | **Met on host at `d7a923e`**: R2 first paint p50/p95/p99 48.78/56.60/62.90 ms, Select-All walk 73.92/80.84/87.25 ms; device unmeasured |
| NFR-4 accessibility | `scripts/a11y_shots.sh` + human pass | Sim + human | Dynamic Type truncation verifiable; VoiceOver human |
| NFR-7 build quality | typecheck + Debug/Release builds + harness | Build | Verifiable |

## 4. Commands

```sh
# Retrieval/OCR lab gate (Phase 0 must stay PASS)
.venv/bin/python -m pytest phase0/tests -q

# Data-layer harness (macOS)
./ios/Harness/run.sh

# Simulator gate (HEAD, clean synthetic library, 23 fixtures)
./scripts/sim_gate.sh

# Device gate (human-attended; device id read from a local file, never echoed)
VAULT_DEVICE_ID="$(cat /tmp/vault_device_id)" ./scripts/device_gate.sh

# Cleanup first-page benchmark (synthetic 14,979-row vault; realistic profile gates)
( cd benchmarks/cleanup_latency && swift run -c release )   # see its README for the db path contract

# Search latency synthetic
( cd benchmarks/latency_1000 && swift run -c release )
```

Gate outputs (`gate.json`, logs) are written per run and are gitignored; retain masked copies
only. Each report states the commit and the command that produced it.

## 5. Cleanup-specific rules (C-DEL / R1)

- The harness must cover: eligibility/content parity (including whitespace-only lines/cards and
  damaged cards), selection fill at 0/1/49/50/51, Kept consuming cap room, no-content
  unselectable, per-filter counts, keyset order with equal dates, failed page/count preserving
  state, filter change clearing selection, and "0 PhotoKit / 0 vault / 0 marker" for
  Keep/Select All/Done.
- Simulator evidence may show static preview states (synthetic tiles) but cannot prove taps,
  checkmarks, notices, or the alert; those are NOT INSPECTABLE unless a human runs them.
- A device deletion run requires explicit user approval, a synthetic library, and aggregate
  evidence only. It is never a bot step.

## 6. Release gate (Phase 6, not yet active)

Planned minimum before TestFlight: every F-row verifiable by harness or gate is green at the
release commit; human accessibility pass recorded; signing current; privacy manifest matches
the actual permission/network surface; `gate.json` still 20 keys; no new permission, network,
or schema change since the last Sentinel review.

## 7. What is NOT INSPECTABLE on this host

- Any real tap sequence (select, deselect, Review, Keep, Done, Cancel, confirm, status pill,
  Scan sheet Done, Export N…, Export text, Share…).
- VoiceOver speech/focus order.
- Dynamic Type at runtime beyond captured screenshots (R1 grid unverified).
- Recently Deleted placement after a real deletion.
- Real multi-card share handoff, combined content-export share handoff, Files round-trip, and
  airplane-mode identity.
- Auto-scan on a real `.authorized`/`.limited` device launch (simulator gate opt-out `-gate`
  only proves the gate path).
- Mid-pass kill/resume of the one-time re-derivation.
- Device marker-clear failure.

These stay open until a human runs them; they are never counted as passes.
