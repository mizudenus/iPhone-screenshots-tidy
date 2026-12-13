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
//   database-path  default $TMPDIR/cleanup_latency.sqlite. Must be under a temp
//                  root ($TMPDIR, /tmp, /var/tmp, /var/folders) and, when a
//                  database already exists there, must carry this harness's
//                  marker sidecar. Anything else is refused: the harness
//                  deletes and rebuilds its target, and a caller-supplied path
//                  could be a copy of a real vault.
//   json-output-path  optional aggregate JSON
//   iterations     measured calls, default 40, minimum 20
//   profile        realistic (default) | dense (diagnostic upper bound:
//                  every indexed asset carries a card, so the N+1 card read
//                  runs over the whole library)
//
// Methodology
//   * The pure asset plan (decision, text, card, score) is the oracle: the
//     expected eligible population and its two reason classes are derived from
//     that plan alone, never from the query helper, and the query output is
//     compared against them. Negative probe classes (unscored undecided rows
//     with a card, undecided rows with text but no card, discard rows with no
//     content) are generated so the exclusions are not vacuous.
//   * One cold first call (statement prepare plus first page reads) is timed
//     once and reported as a single sample. Then one unbounded diagnostic read
//     (limit 100000) reports the true eligible population, also as a single
//     sample.
//   * `warmupIterations` unmeasured calls, then `iterations` measured calls of
//     `cleanupCandidates(limit: 500)`; each sample includes the database serial
//     queue hop because `AppModel.loadCleanupCandidates()` takes the same hop.
//   * Nearest-rank p50/p95/p99, max, and mean on sorted samples.
//   * Only the `realistic` profile gates the exit status: p50 <= 250 ms, p95 <=
//     500 ms, the returned population must match the plan oracle, and the cap
//     must still be 500 (Atlas provisional budget, pre-device). `dense` prints
//     a PASS/FAIL diagnostic and never changes the exit status (DEV_PLAN
//     10ff808: dense is a diagnostic upper bound, not a gate).
//
// Fidelity limits, stated so nobody over-reads the numbers
//   * macOS host, not iPhone hardware. The vault is also only ~40k OCR lines
//     (device vault: 547,855) and there is no concurrent ingest during the
//     measured calls. Treat a PASS as headroom, never as a device guarantee:
//     an iPhone is expected to exceed these numbers.
//   * The vault is written and read in one process with SQLite's default WAL
//     auto-checkpoint, so pages are hot. Cold start is represented only by the
//     single `first_call` sample, not by the measured percentiles.
//   * The measured call is `VaultDatabase.cleanupCandidates` directly on the
//     database serial queue. It does not include the detached-task hop that
//     `AppModel` adds around the C4-10 row-removal path or any SwiftUI work.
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
/// A percentile needs a real sample. Fewer iterations refuse to run instead of
/// reporting `0 realistic` as a PASS.
let minimumIterations = 20
let warmupIterations = 3
let gateP50Ms = 250.0
let gateP95Ms = 500.0

/// Production cap this benchmark must exercise.
let expectedCandidateLimit = 500

/// Sidecar that proves a database at the target path was built by this harness.
/// Without it, the harness refuses to delete the file family.
let databaseMarkerSuffix = ".cleanup_latency"

/// Deterministic bucket in 0..<100 for one asset and one attribute salt, so each
/// attribute of an asset is independent of the others and of its index.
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
    /// Nil models a row the scorer never reached (a negative class: an
    /// unscored undecided row is never a candidate, even with a card).
    let score: Double?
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

    // Negative probe class: ~3% of undecided assets stay unscored. With a card
    // the query must still exclude them (score IS NOT NULL is part of the SQL
    // predicate and of `CleanupEligibility`), so the oracle has real teeth.
    let isUnscored = decision == nil && percent(index, 0xE7) < 3
    let score: Double? = isUnscored
        ? nil
        : (percent(index, 0xF6) < 20 ? 0.15 : 0.72)

    return AssetPlan(
        decision: decision,
        hasText: percent(index, 0xB2) < 90,
        hasCard: percent(index, 0xC3) < cardRate,
        cardUsesFields: percent(index, 0xD4) < 40,
        isPending: percent(index, 0xE5) < 2,
        score: score
    )
}

// MARK: - Oracle derived from the plan (never from the query)

struct PlanExpectation {
    let eligible: Bool
    let markedNotUseful: Bool
    let savedInCard: Bool
    let hasSnippet: Bool

    static let none = PlanExpectation(
        eligible: false, markedNotUseful: false, savedInCard: false, hasSnippet: false
    )
}

/// The C-DEL-1 eligibility rule applied to one plan record. This is deliberately
/// a second statement of the rule: the query must agree with it on counts, on
/// both reason classes, on snippet coverage, and on every identifier.
func expectation(of plan: AssetPlan) -> PlanExpectation {
    guard !plan.isPending else { return .none }
    switch plan.decision {
    case .keep?, .review?:
        // Keep wins over card linkage; review items are not cleanup candidates.
        return .none
    case .discard?:
        let hasContent = plan.hasText || plan.hasCard
        guard hasContent else { return .none }
        return PlanExpectation(
            eligible: true,
            markedNotUseful: true,
            savedInCard: plan.hasCard && plan.score != nil,
            hasSnippet: plan.hasText
        )
    case nil:
        // An undecided row needs a saved-content card and a score to be
        // eligible; text alone is not enough.
        guard plan.hasCard, plan.score != nil else { return .none }
        return PlanExpectation(
            eligible: true,
            markedNotUseful: false,
            savedInCard: true,
            hasSnippet: plan.hasText
        )
    }
}

struct OracleExpectation {
    var eligibleIDs: Set<String> = []
    var eligible = 0
    var bothReasons = 0
    var markedOnly = 0
    var savedOnly = 0
    var withSnippet = 0
    // Presence counters for the negative probe classes, so the exclusion
    // assertions are known not to be vacuous.
    var unscoredUndecidedWithCard = 0
    var undecidedTextNoCard = 0
    var discardNoContent = 0
}

func expectedOracle(profile: String) -> OracleExpectation {
    var oracle = OracleExpectation()
    oracle.eligibleIDs.reserveCapacity(2_000)
    for index in 0..<totalAssets {
        let plan = plan(for: index, profile: profile)
        let expected = expectation(of: plan)
        if expected.eligible {
            oracle.eligible += 1
            oracle.eligibleIDs.insert(String(format: "SYN_%05d", index))
            if expected.markedNotUseful && expected.savedInCard {
                oracle.bothReasons += 1
            } else if expected.markedNotUseful {
                oracle.markedOnly += 1
            } else if expected.savedInCard {
                oracle.savedOnly += 1
            }
            if expected.hasSnippet { oracle.withSnippet += 1 }
        }
        guard !plan.isPending else { continue }
        if plan.decision == nil {
            if plan.hasCard && plan.score == nil { oracle.unscoredUndecidedWithCard += 1 }
            if plan.hasText && !plan.hasCard { oracle.undecidedTextNoCard += 1 }
        }
        if plan.decision == .discard && !plan.hasText && !plan.hasCard {
            oracle.discardNoContent += 1
        }
    }
    return oracle
}

// MARK: - Synthetic vocabulary

/// Generic words only; they carry no user content.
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

// MARK: - Target-path safety

func resolveForCompare(_ path: String) -> String {
    let url = URL(fileURLWithPath: path)
    let directory = url.deletingLastPathComponent()
        .resolvingSymlinksInPath().standardizedFileURL.path
    let name = url.lastPathComponent
    return directory == "/" ? "/" + name : directory + "/" + name
}

func isInside(_ path: String, _ root: String) -> Bool {
    var normalized = root
    while normalized.count > 1 && normalized.hasSuffix("/") { normalized.removeLast() }
    guard !normalized.isEmpty else { return false }
    if path == normalized { return true }
    let prefix = normalized == "/" ? "/" : normalized + "/"
    return path.hasPrefix(prefix)
}

func temporaryRoots() -> [String] {
    let candidates = [
        NSTemporaryDirectory(),
        "/tmp", "/private/tmp",
        "/var/tmp", "/private/var/tmp",
        "/var/folders", "/private/var/folders",
    ]
    var roots: [String] = []
    for candidate in candidates {
        let resolved = URL(fileURLWithPath: candidate)
            .resolvingSymlinksInPath().standardizedFileURL.path
        if !roots.contains(resolved) { roots.append(resolved) }
    }
    return roots
}

func fileSize(_ path: String) -> Int64 {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
          let size = attributes[.size] as? NSNumber else { return 0 }
    return size.int64Value
}

// MARK: - Run

func run() throws {
    let arguments = CommandLine.arguments
    let databasePath = arguments.count > 1
        ? arguments[1]
        : NSTemporaryDirectory() + "cleanup_latency.sqlite"
    // An empty second positional argument means "no JSON", not "write to the
    // current directory".
    let jsonPath = arguments.count > 2 && !arguments[2].isEmpty ? arguments[2] : nil

    let iterations: Int
    if arguments.count > 3 {
        guard let parsed = Int(arguments[3]) else {
            fputs("error: iterations must be an integer (got '\(arguments[3])')\n", stderr)
            exit(2)
        }
        iterations = parsed
    } else {
        iterations = defaultIterations
    }
    guard iterations >= minimumIterations else {
        fputs(
            "error: iterations must be >= \(minimumIterations) (got \(iterations)); " +
                "a smaller sample cannot support p50/p95/p99 and must not PASS\n",
            stderr
        )
        exit(2)
    }

    let profile = arguments.count > 4 ? arguments[4] : "realistic"
    guard profile == "realistic" || profile == "dense" else {
        fputs("error: unknown profile '\(profile)' (realistic | dense)\n", stderr)
        exit(2)
    }

    // MARK: Refuse to delete a path that is not this harness's own artifact

    let fileManager = FileManager.default
    let resolvedDatabasePath = resolveForCompare(databasePath)
    let roots = temporaryRoots()
    guard roots.contains(where: { isInside(resolvedDatabasePath, $0) }) else {
        fputs(
            "error: refusing to write or delete a database outside the harness temp roots " +
                "($TMPDIR, /tmp, /var/tmp, /var/folders). Pass a path under one of those; " +
                "a caller-supplied path could be a copy of a real vault.\n",
            stderr
        )
        exit(2)
    }

    let markerPath = databasePath + databaseMarkerSuffix
    let walPath = databasePath + "-wal"
    let shmPath = databasePath + "-shm"
    let databaseExists = fileManager.fileExists(atPath: databasePath)
    let shmExists = fileManager.fileExists(atPath: shmPath)
    let walBytes = fileSize(walPath)
    let markerExists = fileManager.fileExists(atPath: markerPath)
    if (databaseExists || shmExists || walBytes > 0) && !markerExists {
        fputs(
            "error: refusing to delete an existing database at the target path: no " +
                "\(databaseMarkerSuffix) marker sidecar. A vault copy looks like this, so " +
                "the harness will not remove it. Pass a fresh path or delete it yourself.\n",
            stderr
        )
        exit(2)
    }

    for suffix in ["", "-wal", "-shm"] {
        try? fileManager.removeItem(atPath: databasePath + suffix)
    }
    try? fileManager.removeItem(atPath: markerPath)
    let parentDirectory = URL(fileURLWithPath: databasePath).deletingLastPathComponent()
    var parentIsDirectory: ObjCBool = false
    if !(fileManager.fileExists(atPath: parentDirectory.path, isDirectory: &parentIsDirectory)
        && parentIsDirectory.boolValue) {
        try fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
    }
    try Data("cleanup_latency harness database; safe to delete\n".utf8)
        .write(to: URL(fileURLWithPath: markerPath))
    // Verified after the write so a marker that cannot be created stops the run
    // before the database is opened (and therefore before anything is deleted).
    guard fileManager.fileExists(atPath: markerPath) else {
        fputs("error: could not write the harness marker beside the database\n", stderr)
        exit(2)
    }

    // MARK: Build a synthetic vault through the production write API

    let buildStart = DispatchTime.now().uptimeNanoseconds
    let db = try VaultDatabase(url: URL(fileURLWithPath: databasePath))

    var realized = (
        pending: 0, indexed: 0, lines: 0, withText: 0, withCard: 0,
        cardBody: 0, cardFields: 0, unscored: 0,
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

        if plan.isPending {
            realized.pending += 1
            continue
        }

        // Decision counts describe indexed rows only; a pending row never gets
        // a decision written and must not inflate the mix.
        switch plan.decision {
        case .discard: realized.discard += 1
        case .keep: realized.keep += 1
        case .review: realized.review += 1
        case nil: realized.undecided += 1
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
            usefulnessReason: plan.score.map { $0 < 0.3 ? "lowSignal" : "content" }
        )
        if plan.score == nil { realized.unscored += 1 }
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

    // MARK: Measure

    let cap = Cleanup.candidateLimit

    // Cold sample: statement prepare plus the first page reads, before any
    // warm-up. Never folded into the percentiles.
    let firstCallStart = DispatchTime.now().uptimeNanoseconds
    _ = try db.cleanupCandidates(limit: cap)
    let firstCallMs = Double(DispatchTime.now().uptimeNanoseconds - firstCallStart) / 1_000_000.0

    let unboundedStart = DispatchTime.now().uptimeNanoseconds
    let eligible = try db.cleanupCandidates(limit: 100_000)
    let unboundedMs = Double(DispatchTime.now().uptimeNanoseconds - unboundedStart) / 1_000_000.0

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

    let lastCall = try db.cleanupCandidates(limit: cap)

    let p50 = nearestRank(measured, 0.50)
    let p95 = nearestRank(measured, 0.95)
    let p99 = nearestRank(measured, 0.99)
    let maxSample = measured.last ?? 0
    let mean = measured.reduce(0, +) / Double(max(measured.count, 1))

    // MARK: Compare the query with the plan oracle

    let oracle = expectedOracle(profile: profile)

    let queryBoth = eligible.filter { $0.reasons.count == 2 }.count
    let queryMarked = eligible.filter { $0.reasons == [.markedNotUseful] }.count
    let querySaved = eligible.filter { $0.reasons == [.savedInCard] }.count
    let querySnippet = eligible.filter { $0.snippet != nil }.count

    let keepReviewRows = eligible.filter {
        $0.decision == .keep || $0.decision == .review
    }.count
    let unscoredUndecidedRows = eligible.filter {
        $0.decision == nil && $0.score == nil
    }.count
    let contentlessRows = eligible.filter {
        $0.lineCount <= 0 && $0.cardCount <= 0
    }.count
    let reasonsInconsistentRows = eligible.filter { candidate in
        let hasMarked = candidate.reasons.contains(.markedNotUseful)
        let hasSaved = candidate.reasons.contains(.savedInCard)
        let expectsMarked = candidate.decision == .discard
        let expectsSaved = candidate.cardCount > 0 && candidate.score != nil
        return candidate.reasons.isEmpty || hasMarked != expectsMarked || hasSaved != expectsSaved
    }.count

    let queryIDs = Set(eligible.map(\.assetID))
    let unexpectedRows = queryIDs.subtracting(oracle.eligibleIDs).count
    let missingRows = oracle.eligibleIDs.subtracting(queryIDs).count

    let expectedReturned = min(cap, oracle.eligible)
    let checks: [(name: String, ok: Bool, detail: String)] = [
        (
            "negative_classes_present",
            oracle.unscoredUndecidedWithCard > 0,
            "unscored_undecided_with_card=\(oracle.unscoredUndecidedWithCard) " +
                "undecided_text_no_card=\(oracle.undecidedTextNoCard) " +
                "discard_no_content=\(oracle.discardNoContent)"
        ),
        (
            "eligible_count_from_plan",
            eligible.count == oracle.eligible,
            "plan=\(oracle.eligible) query=\(eligible.count)"
        ),
        (
            "class_counts_from_plan",
            queryBoth == oracle.bothReasons && queryMarked == oracle.markedOnly
                && querySaved == oracle.savedOnly,
            "plan both/marked/saved=\(oracle.bothReasons)/\(oracle.markedOnly)/\(oracle.savedOnly) " +
                "query=\(queryBoth)/\(queryMarked)/\(querySaved)"
        ),
        (
            "snippet_coverage_from_plan",
            querySnippet == oracle.withSnippet,
            "plan=\(oracle.withSnippet) query=\(querySnippet)"
        ),
        (
            "returned_matches_plan_cap",
            lastCall.count == expectedReturned,
            "expected=\(expectedReturned) returned=\(lastCall.count)"
        ),
        (
            "eligible_ids_match_plan",
            unexpectedRows == 0 && missingRows == 0,
            "unexpected=\(unexpectedRows) missing=\(missingRows)"
        ),
        (
            "no_keep_or_review_rows",
            keepReviewRows == 0,
            "rows=\(keepReviewRows)"
        ),
        (
            "no_unscored_undecided_rows",
            unscoredUndecidedRows == 0,
            "rows=\(unscoredUndecidedRows)"
        ),
        (
            "no_contentless_rows",
            contentlessRows == 0,
            "rows=\(contentlessRows)"
        ),
        (
            "reasons_match_rules",
            reasonsInconsistentRows == 0,
            "rows=\(reasonsInconsistentRows)"
        ),
    ]
    let oracleOK = checks.allSatisfy(\.ok)

    let countOK = lastCall.count == expectedReturned
    let capOK = cap == expectedCandidateLimit
    let latencyOK = p50 <= gateP50Ms && p95 <= gateP95Ms
    let gateOK = latencyOK && countOK && capOK && oracleOK
    let exitGated = profile == "realistic"
    let verdict = gateOK ? "PASS" : "FAIL"

    print("dataset: assets=\(totalAssets) indexed=\(realized.indexed) pending=\(realized.pending) failed=0 lines=\(realized.lines)")
    print("profile: \(profile)\(exitGated ? "" : " (diagnostic only, never gates the exit status)")")
    print("mix: text=\(realized.withText) cards=\(realized.withCard) card_body=\(realized.cardBody) card_fields=\(realized.cardFields) unscored=\(realized.unscored)")
    print("decisions: discard=\(realized.discard) keep=\(realized.keep) review=\(realized.review) undecided=\(realized.undecided) (indexed rows only)")
    print("eligible: total=\(eligible.count) both_reasons=\(queryBoth) marked_only=\(queryMarked) saved_only=\(querySaved) with_snippet=\(querySnippet)")
    print("candidates: cap=\(cap) unbounded_count=\(eligible.count) returned=\(lastCall.count)")
    for check in checks {
        print("oracle[\(check.name)]: \(check.ok ? "PASS" : "FAIL") (\(check.detail))")
    }
    print(String(format: "build: %.1f ms", buildMs))
    print(String(format: "first_call: %.3f ms (single sample, cold prepare, no percentile)", firstCallMs))
    print(String(format: "unbounded_read: %.1f ms (single sample, no percentile)", unboundedMs))
    print(String(format: "method: %d warm-up + %d measured calls of cleanupCandidates(limit: %d); nearest-rank p50/p95/p99",
                 warmupIterations, iterations, cap))
    print(String(format: "p50_ms: %.3f", p50))
    print(String(format: "p95_ms: %.3f", p95))
    print(String(format: "p99_ms: %.3f", p99))
    print(String(format: "max_ms: %.3f", maxSample))
    print(String(format: "mean_ms: %.3f", mean))
    print(String(format: "gate: p50 <= %.0f ms, p95 <= %.0f ms, returned == min(cap, plan_eligible), cap == %d",
                 gateP50Ms, gateP95Ms, expectedCandidateLimit))
    print("count_matches_plan: \(countOK)")
    print("cap_matches_production: \(capOK)")
    print("oracle: \(oracleOK ? "PASS" : "FAIL")")
    if exitGated {
        print("verdict: \(verdict)")
    } else {
        print("verdict: \(verdict) (diagnostic only, never gates the exit status)")
    }

    if let jsonPath {
        let payload: [String: Any] = [
            "harness": "cleanup_latency",
            "phase": 4,
            "measured_path": "VaultDatabase.cleanupCandidates",
            "profile": profile,
            "exit_gated": exitGated,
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
                "assets_unscored": realized.unscored,
                "decision_discard": realized.discard,
                "decision_keep": realized.keep,
                "decision_review": realized.review,
                "decision_undecided": realized.undecided,
                "eligible": eligible.count,
                "eligible_both_reasons": queryBoth,
                "eligible_marked_only": queryMarked,
                "eligible_saved_only": querySaved,
                "eligible_with_snippet": querySnippet
            ],
            "oracle": [
                "plan_eligible": oracle.eligible,
                "plan_both_reasons": oracle.bothReasons,
                "plan_marked_only": oracle.markedOnly,
                "plan_saved_only": oracle.savedOnly,
                "plan_with_snippet": oracle.withSnippet,
                "negative_unscored_undecided_with_card": oracle.unscoredUndecidedWithCard,
                "negative_undecided_text_no_card": oracle.undecidedTextNoCard,
                "negative_discard_no_content": oracle.discardNoContent,
                "unexpected_rows": unexpectedRows,
                "missing_rows": missingRows,
                "checks": Dictionary(uniqueKeysWithValues: checks.map { ($0.name, $0.ok) }),
                "passed": oracleOK
            ],
            "cap": cap,
            "returned": lastCall.count,
            "expected_returned": expectedReturned,
            "count_matches_plan": countOK,
            "cap_matches_production": capOK,
            "warmup": warmupIterations,
            "minimum_iterations": minimumIterations,
            "iterations": iterations,
            "build_ms": buildMs,
            "first_call_ms": firstCallMs,
            "unbounded_read_ms": unboundedMs,
            "p50_ms": p50,
            "p95_ms": p95,
            "p99_ms": p99,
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

    // Only the realistic profile gates the exit status. Dense is a diagnostic
    // upper bound (DEV_PLAN 10ff808) and must never fail a run.
    if exitGated && !gateOK { exit(1) }
}

do {
    try run()
} catch {
    fputs("error: \(error)\n", stderr)
    exit(1)
}
