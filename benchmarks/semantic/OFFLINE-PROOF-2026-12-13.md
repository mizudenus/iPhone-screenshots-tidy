# Offline proof — NLEmbedding sentence embeddings (C-SEM-6)

Owner: Echo · Date: 2026-12-13 · Scope: `docs/specs/phase3.md` §4, Sentinel C-SEM-6…10
Probe: `benchmarks/semantic/probe/` (throwaway, not in the app target). Numbers: `results-2026-12-13.json`.

## Verdict

**NOT INSPECTABLE for the iOS 18.x gate. Do not implement semantic search.** The chosen model
does not exist in the iOS 18.6 simulator runtime; the only physical device here runs iOS 27.0.1
and needs a signed throwaway app installed, a device mutation outside this brief. A clean trace
exists only for macOS 27.2 — the wrong platform to sign off an iOS gate, as is the iOS 27.2 sim.

## 1. Static surface — what inspection can and cannot prove

SDK 27.2 (`iPhoneSimulator27.2.sdk`), deployment target 18.0. No web claims used.

| Symbol | Availability | Network surface |
|---|---|---|
| `NLEmbedding.sentenceEmbedding(for:)` | ios 14.0 / macos 11.0 (`NLEmbedding.h:25`) | no download API; URL init reads a caller file only |
| `dimension` / `vocabularySize` / `revision` / `language` | ios 13.0+ (`:46-49`) | read-only |
| `NLContextualEmbedding` (deferred) | ios 17.0 / macos 14.0 (`NLContextualEmbedding.h:39`) | **OTA by design**: `hasAvailableAssets` (`:184`), `requestEmbeddingAssets…` (`:203`) |

`NaturalLanguage` (1,880,384 B) links CoreML, Espresso, Montreal, LinguisticData,
LanguageModeling, CoreAnalytics — **no direct CFNetwork or URLSession linkage** — and carries no
weights (two plists). The English sentence model is a *MobileAsset*: `sentence.dat` (2,634,568 B)
under `AssetsV2/com_apple_MobileAsset_UAF_LinguisticData/…`, family `com.apple.linguisticdata`.
Can prove: the symbol/availability surface, no app-callable download code, no network linkage,
where weights live. Cannot prove: whether the OS asset service fetches during a load, whether a
device has the asset, or per-language runtime support.

## 2. Runtime evidence

| Host | en | zh-Hans | ja | fr | ko / ar |
|---|---|---|---|---|---|
| macOS 27.2.1 (26B131) | 512, rev 1 | **640**, rev 1 | **absent** | 640 | absent |
| iOS 18.6 sim (22G86) | **absent** | absent | absent | absent | absent |
| iOS 27.2 sim (24B8117) | absent | absent | absent | absent | absent |

- iOS 18.6 runtime root has **0** `AssetsV2` directories and no `sentence.dat`; only
  `RequiredAssets_en.bundle/AssetData/embedding.dat` (word vectors, dim 300 — which *does* work in
  the simulator). The simulator gap is a missing MobileAsset, not a code difference.
- `NLContextualEmbedding` objects exist on iOS with `hasAvailableAssets == false` everywhere: the
  documented download path, and the reason §4.2 defers it.

**Trace (the gate).** `lsof -nP -a -i -p PID` at 20 ms for the probe's whole life. `-a` is
required: without it lsof ORs `-i` and `-p` and reports every host socket (measured 187 rows vs
0 for a socketless process), which would hide the signal.

| Run | Samples | Sockets | Non-loopback | Verdict |
|---|---|---|---|---|
| Control, macOS (loopback HTTP, held 1.5 s) | 44 | 36 | 0 | sampler works, server hit 1 |
| Control, via `simctl spawn` | 43 | 35 | 0 | works for simulator processes too |
| Embed A / B (macOS) | 18 / 18 | 0 / 0 | 0 / 0 | clean |
| Embed attempt, iOS 18.6 sim | 8 | 0 | 0 | load fails locally, no fetch |

**Result equality, separate processes:** Float16 vectors byte-identical, max abs diff 0.0, dim
512; 200 embeddings in 345 ms, self-distance 0.000000, unrelated pair 0.999977. The quantized
dump went to a temp path outside the repo and was deleted; no vector value or input text was
printed or committed. Limits: this observes the app process, not daemons; a <20 ms socket could
be missed; it says nothing about iOS.

## 3. Content-line filter freeze (§4.1) — `benchmarks/semantic/filter_rules.py`

R1 confidence < 0.5 → drop. R2 status bar, whole line after NFKC + whitespace collapse: clock
`\d{1,2}:\d{2}`, clock with AM/PM, battery `\d{1,3}\s?%`, and `5G|5G+|LTE|4G|3G|E|Wi-Fi|WLAN|
VPN|SOS|No SIM|Searching…`. R3 empty → drop. R4 normalized length < 2 → drop. R5 exact
duplicate normalized line → drop. R6 join survivors with one space, cut at the last whole line
that keeps ≤ 1,000 chars. R7 nothing survives → no vector, no semantic hit. No stemming,
lowercasing, or language detection: extra normalization is not reproducible across model
revisions. Self-test 5 fixtures OK. R4 is an addition beyond §4.1 needing Sentinel sign-off;
known false drop: a content line that is only a clock or `83%`.

## 4. Dimension and storage (measured, real SQLite, N = 14,979)

`storage_model.py`: page_count × page_size + WAL, metadata included (asset id, model id 46 B,
revision, quant tag, created).
| Layout | en f16 (1024 B) | zh f16 (1280 B) | en i8 | zh i8 |
|---|---|---|---|---|
| A row-per-asset | 20.50 MB FAIL | 20.50 MB FAIL | 8.79 | 12.31 |
| B chunk-256 fixed stride | **15.63 PASS** | **19.47 PASS** | 7.96 | 9.88 |
| C sidecar file + meta table | 16.32 | 20.16 FAIL | 8.65 | 10.57 |

Float16 at 512 dims does **not** fit row-per-asset: SQLite spills payloads over ~1,004 B on a
4 KiB page. Chunked storage passes with 22 % (en) and 2.7 % (zh) headroom, so Int8 is the safe
default if zh is in scope. The budget is per language, not one global number. No Int8 retrieval
evaluation yet, so C-SEM-9 is unmet.

## 5. S3-3 paraphrase set — `benchmarks/semantic/paraphrase_set.py`

20 authored fiction pairs (no real OCR text) + 320 deterministic distractors = 340 candidates.
A 20-candidate pool would put the random baseline at 10/20, making 12/20 nearly vacuous; 340
candidates move it to ~0.3 hits per probe. macOS en: hit@1 7/20, **hit@10 11/20**, p50 rank 8,
worst 339 — below the 12/20 threshold. Failures are abstract nominal paraphrases with no shared
vocabulary ("monthly housing payment" vs "rent due"); near misses at ranks 11 and 28 show the
threshold is wording-sensitive. Not transferable to iOS, where the model is absent. No bot can
validate human paraphrase labels or zh-Hans retrieval (dim 640, untested).

## 6. Recommendation

1. **NO-GO / NOT INSPECTABLE** for C-SEM-6 on iOS: no production code, no index, no toggle.
2. Decide the model question first. The chosen path is a MobileAsset, so "ships with iOS, no
   download" holds only once the OS installed the asset. If Sentinel requires "works on a fresh
   device with no network", NLEmbedding sentence embeddings may not qualify; ja-JP is excluded
   regardless (absent on every host tested).
3. If a device window opens: signed throwaway probe on the target build, `devicectl` plus
   `log stream` or network isolation to attribute daemon traffic, and the same equality check —
   the only path to a GO.
4. Storage must be chunked fixed-stride (B); §4.3's "one row per asset" assumption fails at 512
   dims as measured, so it needs amending before any implementation.

Residual risks for Sentinel: host trace ≠ device trace; MobileAsset delivery is OS-controlled and
updatable at any time; a revision bump can change vectors with no app change (rev 1 today, only
storable, not pinnable); `sentenceEmbedding(for:)` returns nil rather than an error on iOS 18.6,
so "absent" must be a normal state; CoreAnalytics is linked privately by the framework — no
socket appeared from our process, but framework telemetry is not app-controlled; the probe is
ad-hoc signed with no entitlements, and the app must stay equally entitlement-free.

## 7. Reproduce

`bash benchmarks/semantic/probe/run_proof.sh <udid>` (build, trace, equality, eval); then `filter_rules.py`, `paraphrase_set.py --selftest`, `storage_model.py --dir /tmp/vtest`.
