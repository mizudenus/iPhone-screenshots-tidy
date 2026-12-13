// C0 cleanup candidate-read latency benchmark (Phase 4 reviewed deletion).
//
// Measures the production read the Cleanup screen performs when it opens:
// `VaultDatabase.cleanupCandidates()` (default `Cleanup.candidateLimit` = 500).
// That query has no SQL LIMIT, decodes every eligible row's cards
// (`contentCardCountLocked`) and snippet, then applies `prefix(limit)` in Swift
// -- an N+1 read pattern whose cost has to be known before a device deletion
// gate (Sentinel C4-6 residual, phase4-code-scope-rereview-2026-12-14.md).
//
// Compiles the production files unchanged; every asset, OCR line, decision,
// card, and score is generated deterministically in process. Nothing reads
// samples/, reports/, Photos, or a real vault, and no identifier, filename, or
// OCR line is printed. Output is aggregate only: counts, latency, verdict.
//
// Usage: cleanup_latency [database-path] [json-output-path] [iterations] [profile]
//   database-path  default $TMPDIR/cleanup_latency.sqlite (rebuilt every run)
//   json-output-path  optional aggregate JSON
//   iterations     measured calls, default 40
//   profile        realistic (default) | dense (pathological upper bound:
//                  every indexed asset carries a card, half are discard-marked,
//                  so the N+1 card read runs over the whole library)
//
// Methodology
//   * One unbounded diagnostic read (limit 100000) reports the true eligible
//     population; it is timed once and reported as a single sample, never as a
//     percentile.
//   * `warmupIterations` unmeasured calls, then `iterations` measured calls of
//     `cleanupCandidates(limit: 500)`; each sample includes the database serial
//     queue hop because `AppModel.loadCleanupCandidates()` takes the same hop.
//   * Nearest-rank percentiles on sorted samples.
//   * Gate (Atlas provisional budget, pre-device): p50 <= 250 ms, p95 <= 500 ms.
//     Exits non-zero on FAIL. The budget belongs to Atlas; this harness only
//     measures and enforces the numbers it is given.
//
// Fidelity limits, stated so nobody over-reads the numbers
//   * Warm OS page cache: the vault is written and then read in one process,
//     and the WAL is not checkpointed. A post-scan device vault looks the same
//     (WAL present, pages hot), so this is the realistic steady-state read, not
//     a cold-start figure. Cold start is NOT measured here.
//   * macOS host, not iPhone hardware. Treat PASS as headroom, not a device
//     guarantee.
//   * Only well-formed cards are written. C4-9 (a damaged card must not abort
//     the read) is pinned by the app harness, not by this benchmark.

import Foundation

// MARK: - Dataset shape

/// Real device vault at the Phase 1 exit (14,979 assets, 547,855 lines).
/// This harness keeps the asset count and the roughly-40k-line order of
/// magnitude of `benchmarks/latency_1000/`, not the full device line count.
let totalAssets = 14_979
let linesPerTextAsset = 3
let defaultIterations = 40
let warmupIterations = 3
let gateP50Ms = 250.0
let gateP95Ms = 500.0

/// Production cap this benchmark must exercise.
let expectedCandidateLimit = 500

/// Deterministic bucket in 0..<100 for one asset and one attribute salt, so the
/// five attributes of an asset are independent of each other and of its index.
func percent(_ index: Int, _ salt: UInt64) -> UInt64 {
    var z = UInt64(bitPattern: Int64(index)) &* 0x9E37_79B9_7F4A_7C15 &+ salt &* 0xD6E8_FEB8_6659_FD93
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    z ^= z >> 31
    return z % 100
}

struct AssetPlan {
    let decision: ReviewDecision?
    let hasText: Bool
    let hasCard: Bool
    let cardUsesFields: Bool
    let isPending: Bool
    let score: Double
}

func plan(for index: Int, profile: String) -> AssetPlan {
    let decisionBucket = percent(index, 0xA1)
    let decision: ReviewDecision?
    if decisionBucket < 10 {
        decision = .discard           // 10% marked not useful
    } else if decisionBucket < 22 {
        decision = .keep              // 12% keep (excluded by Keep-wins)
    } else if decisionBucket < 25 {
        decision = .review            // 3% review (excluded)
    } else {
        decision = nil                // 75% undecided
    }

    // Card rate depends on the decision so the two C-DEL-1 classes both exist:
    // discard+card -> both reasons, undecided+card -> "Saved in a card".
    let cardRate: UInt64
    if profile == "dense" {
        // Upper bound: the N+1 card read runs for every indexed asset.
        cardRate = 100
    } else {
        switch decision {
        case .discard: cardRate = 40
        case .keep: cardRate = 15
        case .review: cardRate = 5
        case nil: cardRate = 6
        }
    }
    return AssetPlan(
        decision: decision,
        hasText: percent(index, 0xB2) < 90,
        hasCard: percent(index, 0xC3) < cardRate,
        cardUsesFields: percent(index, 0xD4) < 40,
        isPending: percent(index, 0xE5) < 2,
        score: percent(index, 0xF6) < 20 ? 0.15 : 0.72
    )
}

// Synthetic vocabulary. Words are generic and carry no user content.
let latinPool = [
    "alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel",
    "india", "juliet", "kilo", "lima", "mike", "november", "oscar", "papa",
    "quebec", "romeo", "sierra", "tango", "uniform", "victor", "whiskey",
    "xray", "yankee", "zulu", "ledger", "receipt", "invoice", "balance",
    "budget", "travel", "ticket", "boarding", "message", "calendar", "meeting",
    "photo", "article", "note", "draft", "version", "update", "status", "queue"
]

func word(_ index: Int, _ salt: UInt64) -> String {
    latinPool[Int(percent(index, salt) % UInt64(latinPool.count))]
}

func syntheticLine(asset: Int, line: Int) -> String {
    "\(word(asset, UInt64(0x11 + line))) \(word(asset, UInt64(0x21 + line))) " +
        "\(word(asset, UInt64(0x31 + line))) \(word(asset, UInt64(0x41 + line)))"
}

func nearestRank(_ sorted: [Double], _ fraction: Double) -> Double {
    guard !sorted.isEmpty else { return 0 }
    let rank = Int((fraction * Double(sorted.count)).rounded(.up)) - 1
    return sorted[max(0, min(sorted.count - 1, rank))]
}

func run() throws {
    let arguments = CommandLine.arguments
    let dbPath = arguments.count > 1 ? arguments[1] : NSTemporaryDirectory() + "cleanup_latency.sqlite"
    let jsonPath = arguments.count > 2 ? arguments[2] : nil
    let iterations = arguments.count > 3 ? (Int(arguments[3]) ?? defaultIterations) : defaultIterations
    let profile = arguments.count > 4 ? arguments[4] : "realistic"
    guard profile == "realistic" || profile == "dense" else {
        fputs("error: unknown profile '\(profile)' (realistic | dense)\n", stderr)
        exit(2)
    }

    let fileManager = FileManager.default
    for suffix in ["", "-wal", "-shm"] {
        try? fileManager.removeItem(atPath: dbPath + suffix)
    }

    // MARK: Build a synthetic vault through the production write API

    let buildStart = DispatchTime.now().uptimeNanoseconds
    let db = try VaultDatabase(url: URL(fileURLWithPath: dbPath))

    var realized = (
        pending: 0, indexed: 0, lines: 0, withText: 0, withCard: 0,
        cardBody: 0, cardFields: 0,
        discard: 0, keep: 0, review: 0, undecided: 0
    )

    var pendingMetas: [AssetMeta] = []
    func flushMetas() throws {
        guard !pendingMetas.isEmpty else { return }
        try db.register(pendingMetas)
        pendingMetas.removeAll(keepingCapacity: true)
    }

    for index in 0..<totalAssets {
        let id = String(format: "SYN_%05d", index)
        pendingMetas.append(
            AssetMeta(
                id: id,
                filename: String(format: "synthetic_%05d.png", index),
                createdAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 60),
                pixelWidth: 1170,
                pixelHeight: 2532
            )
        )
        if pendingMetas.count == 250 { try flushMetas() }
    }
    try flushMetas()

    for index in 0..<totalAssets {
        let id = String(format: "SYN_%05d", index)
        let plan = plan(for: index, profile: profile)

        switch plan.decision {
        case .discard: realized.discard += 1
        case .keep: realized.keep += 1
        case .review: realized.review += 1
        case nil: realized.undecided += 1
        }

        if plan.isPending {
            realized.pending += 1
            continue
        }

        try db.markIndexing(id)
        if plan.hasText {
            var lines: [
                (text: String, confidence: Float, x: Double, y: Double, width: Double, height: Double)
            ] = []
            lines.reserveCapacity(linesPerTextAsset)
            for line in 0..<linesPerTextAsset {
                lines.append(
                    (
                        text: syntheticLine(asset: index, line: line),
                        confidence: 0.9,
                        x: 20.0,
                        y: Double(line) * 40.0,
                        width: 1090.0,
                        height: 30.0
                    )
                )
            }
            try db.saveOCR(assetID: id, lines: lines, engine: "synthetic", languages: "en")
            realized.lines += linesPerTextAsset
            realized.withText += 1
        }
        try db.markIndexed(
            id,
            usefulnessScore: plan.score,
            usefulnessReason: plan.score < 0.3 ? "lowSignal" : "content"
        )
        realized.indexed += 1

        if plan.hasCard {
            if plan.cardUsesFields {
                // Receipt kind carries its content in `fields_json`, so the
                // decode path in `contentCardCountLocked` is exercised.
                _ = try db.createCard(
                    assetID: id,
                    kind: .receipt,
                    body: "",
                    fields: [
                        "merchant": "\(word(index, 0x51)) \(word(index, 0x52))",
                        "total": "12.34",
                        "currency": "USD"
                    ]
                )
                realized.cardFields += 1
            } else {
                _ = try db.createCard(
                    assetID: id,
                    kind: .quote,
                    body: "\(word(index, 0x61)) \(word(index, 0x62)) \(word(index, 0x63))"
                )
                realized.cardBody += 1
            }
            realized.withCard += 1
        }

        if let decision = plan.decision {
            try db.setDecision(decision, forAsset: id)
        }
    }

    let buildMs = Double(DispatchTime.now().uptimeNanoseconds - buildStart) / 1_000_000.0

    // MARK: Diagnose the eligible population with one unbounded read

    let unboundedStart = DispatchTime.now().uptimeNanoseconds
    let eligible = try db.cleanupCandidates(limit: 100_000)
    let unboundedMs = Double(DispatchTime.now().uptimeNanoseconds - unboundedStart) / 1_000_000.0

    let bothReasons = eligible.filter { $0.reasons.count == 2 }.count
    let markedOnly = eligible.filter { $0.reasons == [.markedNotUseful] }.count
    let savedOnly = eligible.filter { $0.reasons == [.savedInCard] }.count
    let withSnippet = eligible.filter { $0.snippet != nil }.count

    // MARK: Measure the shipped call path

    let cap = Cleanup.candidateLimit
    let measured = try {
        () -> [Double] in
        for _ in 0..<warmupIterations { _ = try db.cleanupCandidates(limit: cap) }
        var samples: [Double] = []
        samples.reserveCapacity(iterations)
        for _ in 0..<iterations {
            let start = DispatchTime.now().uptimeNanoseconds
            _ = try db.cleanupCandidates(limit: cap)
            let end = DispatchTime.now().uptimeNanoseconds
            samples.append(Double(end - start) / 1_000_000.0)
        }
        return samples.sorted()
    }()

    let returned = min(cap, eligible.count)
    let lastCall = try db.cleanupCandidates(limit: cap)

    let p50 = nearestRank(measured, 0.50)
    let p95 = nearestRank(measured, 0.95)
    let maxSample = measured.last ?? 0
    let mean = measured.reduce(0, +) / Double(max(measured.count, 1))
    let countOK = lastCall.count == returned
    let capOK = cap == expectedCandidateLimit
    let latencyOK = p50 <= gateP50Ms && p95 <= gateP95Ms
    let verdict = (latencyOK && countOK && capOK) ? "PASS" : "FAIL"

    print("dataset: assets=\(totalAssets) indexed=\(realized.indexed) pending=\(realized.pending) failed=0 lines=\(realized.lines)")
    print("profile: \(profile)")
    print("mix: text=\(realized.withText) cards=\(realized.withCard) card_body=\(realized.cardBody) card_fields=\(realized.cardFields)")
    print("decisions: discard=\(realized.discard) keep=\(realized.keep) review=\(realized.review) undecided=\(realized.undecided)")
    print("eligible: total=\(eligible.count) both_reasons=\(bothReasons) marked_only=\(markedOnly) saved_only=\(savedOnly) with_snippet=\(withSnippet)")
    print("candidates: cap=\(cap) unbounded_count=\(eligible.count) returned=\(lastCall.count)")
    print(String(format: "build: %.1f ms", buildMs))
    print(String(format: "unbounded_read: %.1f ms (single sample, no percentile)", unboundedMs))
    print(String(format: "method: %d warm-up + %d measured calls of cleanupCandidates(limit: %d); nearest-rank p50/p95",
                 warmupIterations, iterations, cap))
    print(String(format: "p50_ms: %.3f", p50))
    print(String(format: "p95_ms: %.3f", p95))
    print(String(format: "max_ms: %.3f", maxSample))
    print(String(format: "mean_ms: %.3f", mean))
    print(String(format: "gate: p50 <= %.0f ms, p95 <= %.0f ms, returned == min(cap, eligible), cap == %d",
                 gateP50Ms, gateP95Ms, expectedCandidateLimit))
    print("count_matches_eligible: \(countOK)")
    print("cap_matches_production: \(capOK)")
    print("verdict: \(verdict)")

    if let jsonPath {
        let payload: [String: Any] = [
            "harness": "cleanup_latency",
            "phase": 4,
            "measured_path": "VaultDatabase.cleanupCandidates",
            "profile": profile,
            "dataset": [
                "assets": totalAssets,
                "indexed": realized.indexed,
                "pending": realized.pending,
                "failed": 0,
                "ocr_lines": realized.lines,
                "assets_with_text": realized.withText,
                "assets_with_card": realized.withCard,
                "cards_body": realized.cardBody,
                "cards_fields": realized.cardFields,
                "decision_discard": realized.discard,
                "decision_keep": realized.keep,
                "decision_review": realized.review,
                "decision_undecided": realized.undecided,
                "eligible": eligible.count,
                "eligible_both_reasons": bothReasons,
                "eligible_marked_only": markedOnly,
                "eligible_saved_only": savedOnly,
                "eligible_with_snippet": withSnippet
            ],
            "cap": cap,
            "returned": lastCall.count,
            "count_matches_eligible": countOK,
            "cap_matches_production": capOK,
            "warmup": warmupIterations,
            "iterations": iterations,
            "build_ms": buildMs,
            "unbounded_read_ms": unboundedMs,
            "p50_ms": p50,
            "p95_ms": p95,
            "max_ms": maxSample,
            "mean_ms": mean,
            "gate_p50_ms": gateP50Ms,
            "gate_p95_ms": gateP95Ms,
            "budget_owner": "Atlas (provisional, pre-device)",
            "verdict": verdict
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: jsonPath))
        print("json: \(jsonPath)")
    }

    if verdict != "PASS" { exit(1) }
}

do {
    try run()
} catch {
    fputs("error: \(error)\n", stderr)
    exit(1)
}
