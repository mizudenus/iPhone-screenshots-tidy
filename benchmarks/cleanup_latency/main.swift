// R2 Review-surface latency benchmark (Phase 4 reviewed deletion, R2 tag chips).
//
// The R2 conformance fix (main 8866bbc, agent/iris 84ba526) moved the Review
// screen off the `reviewRows(5_000)` + `decisionCounts()` snapshot: the shipped
// Review tab is the paged C0 grid and its first paint is the concurrent
// counts + default-chip page pair. This harness now measures that pair, plus
// the Select All walk, and keeps the retired snapshot pair and the R1 cleanup
// pair as labelled secondary samples.
//
//   1. Review first paint (GATED). `ReviewView.loadFirstPage()`
//      (`ios/ScreenshotVault/Features/ReviewView.swift:734-768`, pair at
//      :741-744) issues exactly this concurrent pair, through the AppModel
//      detached loaders (`ios/ScreenshotVault/App/AppModel.swift:517-535`):
//
//        async let countsResult = model.loadReviewSelectionCounts()      // VaultDatabase.swift:1304
//        async let pageResult   = model.loadReviewChipPage(chip: chip, after: nil)
//                                                                         // VaultDatabase.swift:1379, limit Cleanup.pageSize (200)
//
//      `reviewSelectionCounts()` is the chip counts and the caption N; the page
//      is the default chip's (Unreviewed) first 200 tiles. The screen waits for
//      both before it can render, so the pair is gated.
//
//   2. Select mode + Select All walk (GATED). `ReviewView.selectAll()`
//      (`ReviewView.swift:950-1019`, walk call at :996-1003) keeps the exact
//      counts it already holds and then runs `CleanupSelectAll.walk`
//      (`ios/ScreenshotVault/Data/Cleanup.swift:520-574`) over the active chip,
//      reading pages through `AppModel.loadReviewChipPage` ->
//      `VaultDatabase.reviewChipPage(chip:after:limit:)` from `nil` until the
//      50-cap or exhaustion. The gated shape is one counts read, one default-chip
//      first page, and the real `CleanupSelectAll.walk` to the cap with the
//      shipped page reader. It is distinct from first paint because the walk
//      re-reads page 1 and pays the per-page decode again.
//
//   3. Retired first-paint snapshot pair (secondary, never gates).
//      `AppModel.loadReview()` (`AppModel.swift:487-508`):
//
//        let rows   = try database.reviewRows(limit: AppModel.reviewRowsLimit)  // 5,000
//        let counts = try database.decisionCounts()
//
//      Background `loadReview()` calls still use it, but the Review screen's
//      first paint no longer does. Kept for cross-wave comparability.
//
//   4. R1 cleanup pair (secondary, never gates). `cleanupCounts()` +
//      `cleanupPage(.all, nil, 200)`, the pair the R1 grid awaited. The Cleanup
//      screen still issues it; the Review tab does not.
//
// Compiles the production files unchanged; every asset, OCR line, decision,
// card, and score is generated deterministically in process. Nothing reads
// samples/, reports/, Photos, or a real vault, and no identifier, filename, or
// OCR text is printed. Output is aggregate only: counts, latency, verdict.
//
// Usage: cleanup_latency [database-path] [json-output-path] [iterations] [profile]
//   database-path  default $TMPDIR/cleanup_latency.sqlite. Must be under a temp
//                  root ($TMPDIR, /tmp, /var/tmp, /var/folders) and, when a
//                  database already exists there, must carry this harness's
//                  marker sidecar. Anything else is refused: the harness
//                  deletes and rebuilds its target, and a caller-supplied path
//                  could be a copy of a real vault.
//   json-output-path  optional aggregate JSON
//   iterations     measured pairs, default 40, minimum 20
//   profile        realistic (default) | dense | tagdense
//                  dense    = every indexed asset carries a card (card-decode
//                             upper bound)
//                  tagdense = heavy Keep / Needs a look / Not useful mix with
//                             card-only and zero-content rows in every tag
//                             class, so the non-default chips are exercised
//                  Both non-realistic profiles are diagnostic and never gate.
//
// Methodology
//   * The pure asset plan (decision, text, card, score) is the oracle. The
//     expected `decisionCounts` (all indexed rows), the expected
//     `ReviewSelectionCounts` (five content-filtered counts), every chip's
//     expected row list, the expected `reviewRows(limit:)` snapshot, the R1
//     cleanup counts, the exact expected page order, and the expected Select All
//     walk (candidate order, stop reason, page count) are derived from that plan
//     alone -- no query text is reused -- and the measured output is compared
//     against them.
//   * Negative probe classes stay in the plan so the checks cannot be vacuous:
//     zero-content indexed rows (absent from every chip and from the reviewable
//     counts, yet present in `decisionCounts` when tagged), card-only rows, and
//     content-bearing rows with a NULL score (must be included: R1/R2 do not
//     gate on score).
//   * One cold first-paint pair and one cold select walk are timed once and
//     printed as single samples. Every chip is walked to exhaustion once, in
//     shipped order, proving the keyset contract over the whole population.
//   * 3 warm-up pairs, then `iterations` measured pairs of each gated shape.
//     Each sample includes the database serial queue hop the AppModel loaders
//     take. Single-query samples of each component are measured separately.
//   * Nearest-rank p50/p95/p99, max, and mean on sorted samples.
//   * Only the `realistic` profile gates the exit status: first-paint pair and
//     select walk p50 <= 250 ms, p95 <= 500 ms, page size still 200, the pinned
//     review snapshot limit still 5,000, the default chip still Unreviewed, the
//     Select All cap still 50, and every oracle check PASS. Fewer than 20
//     iterations refuses to run: a zero-sample run must never report a PASS.
//
// Fidelity limits, stated so nobody over-reads the numbers
//   * macOS host, not iPhone hardware. The vault is also only ~40k OCR lines
//     (device vault: 547,855) and there is no concurrent ingest during the
//     measured calls. Treat a PASS as headroom, never as a device guarantee:
//     an iPhone is expected to exceed these numbers.
//   * The vault is written and read in one process with SQLite's default WAL
//     auto-checkpoint, so pages are hot. Cold start is represented only by the
//     single cold samples, not by the measured percentiles.
//   * The gated shapes stop at the first chip page. A Select All that has to
//     page past the first 200 tiles is bounded by `CleanupSelectAll.walk`'s own
//     page budget but its later pages are not separately gated here.
//   * The retired snapshot pair still decodes the whole `card` table (the C4-9
//     tolerant path) once per call, so its secondary number scales with card
//     count, not with the 5,000-row limit alone.
//   * Only well-formed rows are written through the production API: `saveOCR`
//     drops whitespace-only lines and `createCard` rejects empty content, so
//     the SQL/Swift whitespace-parity and damaged-card paths are pinned by
//     `ios/Harness/main.swift`, not by this benchmark.

import Foundation

// MARK: - Dataset shape

/// Real device vault at the Phase 1 exit (14,979 assets, 547,855 lines).
/// This harness keeps the asset count and the roughly-40k-line order of
/// magnitude of `benchmarks/latency_1000/`, not the full device line count.
let totalAssets = 14_979
let linesPerTextAsset = 3
let defaultIterations = 40
/// A percentile needs a real sample. Fewer iterations refuse to run instead of
/// reporting an empty sample as a PASS.
let minimumIterations = 20
let warmupIterations = 3
let gateP50Ms = 250.0
let gateP95Ms = 500.0

/// Production page size this benchmark must exercise (`Cleanup.pageSize`).
let expectedPageSize = 200
/// Production Select All cap (`Cleanup.maxSelectionCount`). The gated walk must
/// stop at it, so a silent cap change cannot look like a pass.
let expectedSelectAllCap = 50
/// Production review snapshot limit (`AppModel.reviewRowsLimit`). AppModel is a
/// SwiftUI/PhotoKit file and cannot be linked here, so the constant is pinned:
/// a change there must change this harness (the check fails loudly if the
/// measured snapshot length no longer matches the plan). The pair itself is a
/// secondary diagnostic now; the Review screen's first paint no longer reads it.
let expectedReviewRowsLimit = 5_000

/// The chip Select All pages (`ReviewChip.default` == `.unreviewed`).
let gatingChip = ReviewChip.default

/// Sidecar that proves a database at the target path was built by this harness.
/// Without it, the harness refuses to delete the file family.
let databaseMarkerSuffix = ".cleanup_latency"

/// Strictly increasing creation dates keep the shipped total order
/// `(created_at DESC, id ASC)` equal to "newest index first", so the oracle can
/// state the expected page order without sorting anything at measurement time.
func createdAtRaw(_ index: Int) -> Double {
    1_700_000_000 + Double(index) * 60
}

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
    /// Nil models a row the scorer never reached. R1/R2 made this a positive
    /// probe: an indexed row with content is selectable regardless of score, so
    /// a NULL score must never exclude it.
    let score: Double?
}

func plan(for index: Int, profile: String) -> AssetPlan {
    let decisionBucket = percent(index, 0xA1)
    let decision: ReviewDecision?
    if profile == "tagdense" {
        // Every tag class carries a large population, including Keep and Not
        // useful, so their chips page and walk like the default chip.
        if decisionBucket < 30 {
            decision = .discard
        } else if decisionBucket < 60 {
            decision = .keep
        } else if decisionBucket < 80 {
            decision = .review
        } else {
            decision = nil
        }
    } else {
        if decisionBucket < 10 {
            decision = .discard     // 10% marked not useful
        } else if decisionBucket < 22 {
            decision = .keep        // 12% keep (badge, not excluded)
        } else if decisionBucket < 25 {
            decision = .review      // 3% review
        } else {
            decision = nil          // 75% undecided
        }
    }

    // Card rate depends on the decision in `realistic` so every badge class
    // exists in the mix. `dense` and `tagdense` use fixed rates.
    let cardRate: UInt64
    if profile == "dense" {
        // Upper bound: the card decode runs for every indexed asset.
        cardRate = 100
    } else if profile == "tagdense" {
        cardRate = 25
    } else {
        switch decision {
        case .discard: cardRate = 40
        case .keep: cardRate = 15
        case .review: cardRate = 5
        case nil: cardRate = 6
        }
    }

    // ~3% of undecided assets stay unscored in `realistic` (the R1 mix); in
    // `tagdense` every tag class carries unscored rows so the tag chips prove
    // the same rule.
    let isUnscored: Bool
    if profile == "tagdense" {
        isUnscored = percent(index, 0xE7) < 6
    } else {
        isUnscored = decision == nil && percent(index, 0xE7) < 3
    }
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

/// The one reviewable-content rule (R1-1), applied to one plan record: indexed
/// with non-whitespace OCR text or a non-empty card. Stated here a second time
/// on purpose; the queries must agree with this statement on counts, on every
/// chip's row set, on the review snapshot, and on every row's fields.
struct PlanExpectation {
    let indexed: Bool
    let hasContent: Bool
    let hasCardContent: Bool
}

func expectation(of plan: AssetPlan) -> PlanExpectation {
    let indexed = !plan.isPending
    let hasCardContent = indexed && plan.hasCard
    let hasContent = indexed && (plan.hasText || hasCardContent)
    return PlanExpectation(
        indexed: indexed,
        hasContent: hasContent,
        hasCardContent: hasCardContent
    )
}

/// Expected values for `decisionCounts`, `ReviewSelectionCounts`, every chip's
/// population and order, the review snapshot, the R1 secondary counts, and the
/// probe classes. Filled from `plans` only.
struct Oracle {
    // decisionCounts(): every indexed row, content or not.
    var indexed = 0
    var keep = 0
    var review = 0
    var discard = 0
    var undecided = 0
    // reviewSelectionCounts(): content-filtered per-chip counts.
    var reviewable = 0
    var reviewableUnreviewed = 0
    var reviewableKeep = 0
    var reviewableReview = 0
    var reviewableNotUseful = 0
    // Per chip, newest first, in the shipped order.
    var chipIDs: [String: [String]] = [:]
    var chipCardOnly: [String: Int] = [:]
    // reviewRows(limit: 5,000) snapshot, newest first.
    var reviewRowIDs: [String] = []
    var outcomeIndex: [String: Int] = [:]
    // Probe classes, so exclusion/inclusion checks are not vacuous.
    var textOnly = 0
    var cardOnly = 0
    var textAndCard = 0
    var unscoredWithContent = 0
    var zeroContent = 0
    var zeroContentWithDecision = 0
    // R1 secondary oracle (cleanupCounts / cleanupPage(.all)).
    var savedCards = 0
    var notUsefulCards = 0
    var inCard = 0
    var inCardKept = 0
    var notUseful = 0
    var kept = 0
    var noContent = 0
    var allIDs: [String] = []
}

func expectedOracle(plans: [AssetPlan]) -> Oracle {
    var oracle = Oracle()
    oracle.allIDs.reserveCapacity(plans.count)
    oracle.outcomeIndex.reserveCapacity(plans.count)
    for chip in ReviewChip.allCases {
        oracle.chipIDs[chip.rawValue] = []
        oracle.chipCardOnly[chip.rawValue] = 0
    }
    // Newest first, exactly the shipped `ORDER BY created_at DESC, id`.
    for index in stride(from: plans.count - 1, through: 0, by: -1) {
        let id = String(format: "SYN_%05d", index)
        let plan = plans[index]
        oracle.outcomeIndex[id] = index
        let expected = expectation(of: plan)
        guard expected.indexed else { continue }

        oracle.indexed += 1
        switch plan.decision {
        case .keep: oracle.keep += 1
        case .review: oracle.review += 1
        case .discard: oracle.discard += 1
        case nil: oracle.undecided += 1
        }

        // R1 secondary: CleanupGridCounts.
        if expected.hasCardContent {
            oracle.savedCards += 1
            oracle.inCard += 1
            if plan.decision == .discard { oracle.notUsefulCards += 1 }
            if plan.decision == .keep { oracle.inCardKept += 1 }
        }

        if expected.hasContent {
            // R1 secondary: eligible population and per-tag totals.
            oracle.allIDs.append(id)
            if plan.decision == .discard { oracle.notUseful += 1 }
            if plan.decision == .keep { oracle.kept += 1 }

            // R2: reviewable counts and every chip's ordered population.
            oracle.reviewable += 1
            switch plan.decision {
            case .keep: oracle.reviewableKeep += 1
            case .review: oracle.reviewableReview += 1
            case .discard: oracle.reviewableNotUseful += 1
            case nil: oracle.reviewableUnreviewed += 1
            }
            for chip in ReviewChip.allCases where chip.includes(plan.decision) {
                oracle.chipIDs[chip.rawValue]?.append(id)
                if expected.hasCardContent && !plan.hasText {
                    oracle.chipCardOnly[chip.rawValue, default: 0] += 1
                }
            }

            if expected.hasCardContent && !plan.hasText {
                oracle.cardOnly += 1
            } else if expected.hasCardContent {
                oracle.textAndCard += 1
            } else {
                oracle.textOnly += 1
            }
            if plan.score == nil { oracle.unscoredWithContent += 1 }
        } else {
            oracle.zeroContent += 1
            if plan.decision != nil { oracle.zeroContentWithDecision += 1 }
        }

        // R2: the reviewRows snapshot is the newest `expectedReviewRowsLimit`
        // indexed rows. A chip decision must never hide a row from the
        // snapshot; only `state = 'indexed'` and the limit decide membership.
        if oracle.reviewRowIDs.count < expectedReviewRowsLimit {
            oracle.reviewRowIDs.append(id)
        }
    }
    oracle.noContent = max(0, oracle.indexed - oracle.reviewable)
    return oracle
}

/// Expected result of `CleanupSelectAll.walk` over one chip, derived from the
/// plan's ordered population alone: candidate order, stop reason, and pages
/// read. Simulates the shipped walk contract (read `pageSize` consecutive
/// eligible tiles, skip already-selected and Kept tiles, stop at the cap, at
/// exhaustion, or at the defensive page budget) rather than restating a query.
struct SelectWalkExpectation {
    var ids: [String] = []
    var stop: CleanupSelectAll.Stop = .exhausted
    var pages = 0
}

func expectedSelectWalk(
    orderedIDs: [String],
    plans: [AssetPlan],
    outcomeIndex: [String: Int],
    room: Int,
    pageSize: Int,
    maxPages: Int
) -> SelectWalkExpectation {
    var result = SelectWalkExpectation()
    guard room > 0 else {
        result.stop = .cap
        return result
    }
    var offset = 0
    while result.ids.count < room && result.pages < maxPages {
        result.pages += 1
        let end = min(offset + pageSize, orderedIDs.count)
        guard offset < end else {
            result.stop = .exhausted
            return result
        }
        for id in orderedIDs[offset..<end] {
            guard result.ids.count < room else { break }
            guard let index = outcomeIndex[id], plans[index].decision != .keep else { continue }
            result.ids.append(id)
        }
        offset = end
        if result.ids.count >= room {
            result.stop = .cap
            return result
        }
        if offset >= orderedIDs.count {
            result.stop = .exhausted
            return result
        }
    }
    result.stop = result.ids.count >= room ? .cap : .stalled
    return result
}

func planGridCounts(_ oracle: Oracle) -> CleanupGridCounts {
    var counts = CleanupGridCounts()
    counts.indexed = oracle.indexed
    counts.ready = oracle.reviewable
    counts.savedCards = oracle.savedCards
    counts.notUseful = oracle.notUseful
    counts.notUsefulCards = oracle.notUsefulCards
    counts.inCard = oracle.inCard
    counts.inCardKept = oracle.inCardKept
    counts.kept = oracle.kept
    counts.noContent = oracle.noContent
    return counts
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

// MARK: - Measurement helpers

/// The exact wall time of `ReviewView.loadFirstPage()` (ReviewView.swift:741-744):
/// one concurrent counts read and one default-chip first page, both hopping the
/// database serial queue through AppModel's detached loaders. This is the
/// shipped Review first paint.
func measureReviewFirstPaint(
    _ db: VaultDatabase, chip: ReviewChip, limit: Int
) async throws -> (counts: ReviewSelectionCounts, page: CleanupPage, ms: Double) {
    let start = DispatchTime.now().uptimeNanoseconds
    async let countsResult = Task.detached(priority: .userInitiated) {
        try db.reviewSelectionCounts()
    }
    async let pageResult = Task.detached(priority: .userInitiated) {
        try db.reviewChipPage(chip: chip, after: nil, limit: limit)
    }
    let counts = try await countsResult.value
    let page = try await pageResult.value
    let end = DispatchTime.now().uptimeNanoseconds
    return (counts, page, Double(end - start) / 1_000_000.0)
}

/// The R2 Select All walk: the exact counts, one default-chip first page, then
/// the shipped `CleanupSelectAll.walk` (Cleanup.swift:520-574) through the same
/// per-page reader `ReviewView.selectAll()` uses (`ReviewView.swift:996-1003`),
/// bounded by `Cleanup.maxSelectionCount`. The walk re-reads page 1 from `nil`,
/// exactly as the shipped action does, so the sample pays that decode again.
func measureReviewSelectWalk(
    _ db: VaultDatabase, chip: ReviewChip, limit: Int
) async throws -> (counts: ReviewSelectionCounts, plan: CleanupSelectAll.Plan, ms: Double) {
    let start = DispatchTime.now().uptimeNanoseconds
    let counts = try await Task.detached(priority: .userInitiated) {
        try db.reviewSelectionCounts()
    }.value
    _ = try await Task.detached(priority: .userInitiated) {
        try db.reviewChipPage(chip: chip, after: nil, limit: limit)
    }.value
    let plan = await CleanupSelectAll.walk(
        exactFilterCount: counts.reviewable(for: chip),
        room: Cleanup.maxSelectionCount,
        alreadySelected: [],
        scope: { chip.includes($0.decision) }
    ) { cursor in
        await Task.detached(priority: .userInitiated) {
            try? db.reviewChipPage(chip: chip, after: cursor, limit: limit)
        }.value
    }
    let end = DispatchTime.now().uptimeNanoseconds
    return (counts, plan, Double(end - start) / 1_000_000.0)
}

/// The retired Review first paint (`AppModel.loadReview()`, AppModel.swift:487-508):
/// one detached task that reads the review snapshot and then the decision
/// counts. Background `loadReview()` calls still issue it; the Review screen's
/// first paint no longer does, so this pair is a secondary diagnostic.
func measureReviewSnapshotPair(
    _ db: VaultDatabase, limit: Int
) async throws -> (rows: [ReviewRow], counts: VaultDatabase.ReviewQueueCounts, ms: Double) {
    let start = DispatchTime.now().uptimeNanoseconds
    let result: (rows: [ReviewRow], counts: VaultDatabase.ReviewQueueCounts) =
        try await Task.detached(priority: .userInitiated) {
            let rows = try db.reviewRows(limit: limit)
            let counts = try db.decisionCounts()
            return (rows, counts)
        }.value
    let end = DispatchTime.now().uptimeNanoseconds
    return (result.rows, result.counts, Double(end - start) / 1_000_000.0)
}

/// R1 secondary pair, unchanged from the R1 harness.
func measureCleanupPair(
    _ db: VaultDatabase, limit: Int
) async throws -> (counts: CleanupGridCounts, page: CleanupPage, ms: Double) {
    let start = DispatchTime.now().uptimeNanoseconds
    async let countsResult = Task.detached(priority: .userInitiated) {
        try db.cleanupCounts()
    }
    async let pageResult = Task.detached(priority: .userInitiated) {
        try db.cleanupPage(filter: .all, after: nil, limit: limit)
    }
    let counts = try await countsResult.value
    let page = try await pageResult.value
    let end = DispatchTime.now().uptimeNanoseconds
    return (counts, page, Double(end - start) / 1_000_000.0)
}

struct PageCheck {
    var returned = 0
    var expectedCount = 0
    var orderMismatches = 0
    var fieldMismatches = 0
    var foreignRows = 0
    var cursorMismatches = 0
    var hasMoreOK = false

    var ok: Bool {
        returned == expectedCount && orderMismatches == 0 && fieldMismatches == 0
            && foreignRows == 0 && cursorMismatches == 0 && hasMoreOK
    }

    var detail: String {
        "returned=\(returned)/\(expectedCount) order=\(orderMismatches) " +
            "fields=\(fieldMismatches) foreign=\(foreignRows) cursor=\(cursorMismatches) " +
            "has_more_ok=\(hasMoreOK)"
    }
}

/// Field-by-field comparison of one returned row against its plan.
func rowMismatches(
    candidate: CleanupCandidate,
    plan: AssetPlan,
    expected: PlanExpectation,
    index: Int
) -> [String] {
    var problems: [String] = []
    let expectedCreatedAt = createdAtRaw(index)
    guard let createdAt = candidate.createdAt,
          createdAt.timeIntervalSince1970 == expectedCreatedAt else {
        return ["createdAt"]
    }
    if candidate.decision != plan.decision { problems.append("decision") }
    if candidate.score != plan.score { problems.append("score") }
    if candidate.lineCount != (plan.hasText ? linesPerTextAsset : 0) {
        problems.append("lineCount")
    }
    if candidate.cardCount != (expected.hasCardContent ? 1 : 0) {
        problems.append("cardCount")
    }
    if candidate.hasOCRText != plan.hasText { problems.append("hasOCRText") }
    if candidate.hasCardContent != expected.hasCardContent {
        problems.append("hasCardContent")
    }
    if candidate.hasContent != expected.hasContent { problems.append("hasContent") }
    return problems
}

/// Compares one page with the plan's expected order and per-row fields.
func checkPage(
    page: CleanupPage,
    expectedIDs: [String],
    plans: [AssetPlan],
    outcomeIndex: [String: Int],
    pageSize: Int
) -> PageCheck {
    var result = PageCheck()
    let expectedSlice = Array(expectedIDs.prefix(pageSize))
    result.returned = page.candidates.count
    result.expectedCount = expectedSlice.count

    let returnedIDs = page.candidates.map(\.assetID)
    if returnedIDs != expectedSlice {
        result.orderMismatches = zip(returnedIDs, expectedSlice)
            .filter { $0.0 != $0.1 }.count
            + abs(returnedIDs.count - expectedSlice.count)
    }
    let expectedSet = Set(expectedIDs)
    var localFieldMismatches = 0
    for candidate in page.candidates {
        guard expectedSet.contains(candidate.assetID),
              let index = outcomeIndex[candidate.assetID] else {
            result.foreignRows += 1
            continue
        }
        let plan = plans[index]
        if !rowMismatches(
            candidate: candidate,
            plan: plan,
            expected: expectation(of: plan),
            index: index
        ).isEmpty {
            localFieldMismatches += 1
        }
    }
    result.fieldMismatches = localFieldMismatches

    let shouldHaveMore = expectedIDs.count > pageSize
    if page.hasMore != shouldHaveMore {
        result.cursorMismatches += 1
    }
    if shouldHaveMore {
        guard let cursor = page.nextCursor else {
            result.cursorMismatches += 1
            return result
        }
        let lastID = expectedSlice.last
        if cursor.assetID != lastID { result.cursorMismatches += 1 }
        if let lastID, let index = outcomeIndex[lastID],
           cursor.createdAtRaw != createdAtRaw(index) {
            result.cursorMismatches += 1
        }
    } else if page.nextCursor != nil {
        result.cursorMismatches += 1
    }
    result.hasMoreOK = page.hasMore == shouldHaveMore
    return result
}

/// Expected `reviewRows` snapshot row, constructed from the plan only.
func expectedReviewRow(id: String, plan: AssetPlan, index: Int) -> ReviewRow {
    ReviewRow(
        assetID: id,
        createdAt: Date(timeIntervalSince1970: createdAtRaw(index)),
        score: plan.score,
        reason: plan.score.map { $0 < 0.3 ? "lowSignal" : "content" },
        decision: plan.decision,
        sourceApp: SourceAppLabel.effective(
            guess: nil, confidence: nil, override: nil, appRule: nil
        ),
        ocrLineCount: plan.hasText ? linesPerTextAsset : 0,
        hasOCRText: plan.hasText,
        cardCount: plan.hasCard ? 1 : 0
    )
}

struct RowsCheck {
    var returned = 0
    var expectedCount = 0
    var orderMismatches = 0
    var fieldMismatches = 0
    var ok: Bool {
        returned == expectedCount && orderMismatches == 0 && fieldMismatches == 0
    }
}

/// Compares the review snapshot with the plan: identity, order, and every field.
func checkReviewRows(
    _ rows: [ReviewRow], expectedIDs: [String], plans: [AssetPlan], outcomeIndex: [String: Int]
) -> RowsCheck {
    var result = RowsCheck()
    result.returned = rows.count
    result.expectedCount = expectedIDs.count
    let returnedIDs = rows.map(\.assetID)
    if returnedIDs != expectedIDs {
        result.orderMismatches = zip(returnedIDs, expectedIDs)
            .filter { $0.0 != $0.1 }.count
            + abs(returnedIDs.count - expectedIDs.count)
    }
    var localFieldMismatches = 0
    for row in rows {
        guard let index = outcomeIndex[row.assetID] else {
            localFieldMismatches += 1
            continue
        }
        if row != expectedReviewRow(id: row.assetID, plan: plans[index], index: index) {
            localFieldMismatches += 1
        }
    }
    result.fieldMismatches = localFieldMismatches
    return result
}

/// Keyset walk of one population to exhaustion. Proves the paging contract (no
/// duplicate, no gap, cursor always the last returned row) over the whole set.
struct WalkResult {
    var ids: [String] = []
    var pages = 0
    var cursorErrors = 0
    var hasMoreAtEnd = true
    var duplicateIDs = 0
    var ms = 0.0
}

func walkPages(
    limit: Int, fetch: (CleanupPageCursor?) throws -> CleanupPage
) throws -> WalkResult {
    var result = WalkResult()
    var cursor: CleanupPageCursor? = nil
    var hasMore = true
    var seen = Set<String>()
    let start = DispatchTime.now().uptimeNanoseconds
    while hasMore {
        let page = try fetch(cursor)
        result.pages += 1
        for candidate in page.candidates {
            if !seen.insert(candidate.assetID).inserted { result.duplicateIDs += 1 }
        }
        result.ids.append(contentsOf: page.candidates.map(\.assetID))
        if page.hasMore {
            guard let next = page.nextCursor else {
                result.cursorErrors += 1
                break
            }
            if next.assetID != page.candidates.last?.assetID { result.cursorErrors += 1 }
            if next.createdAtRaw != page.candidates.last?.createdAt?.timeIntervalSince1970 {
                result.cursorErrors += 1
            }
            cursor = next
        }
        hasMore = page.hasMore
        if result.pages > 2_000 { break }
    }
    let end = DispatchTime.now().uptimeNanoseconds
    result.ms = Double(end - start) / 1_000_000.0
    result.hasMoreAtEnd = hasMore
    return result
}

// MARK: - Run

func run() async throws {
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
    guard profile == "realistic" || profile == "dense" || profile == "tagdense" else {
        fputs("error: unknown profile '\(profile)' (realistic | dense | tagdense)\n", stderr)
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
    var isDirectory: ObjCBool = false
    if fileManager.fileExists(atPath: databasePath, isDirectory: &isDirectory),
       isDirectory.boolValue {
        fputs("error: the target path is a directory; refusing to touch it\n", stderr)
        exit(2)
    }

    let markerPath = databasePath + databaseMarkerSuffix
    let walPath = databasePath + "-wal"
    let shmPath = databasePath + "-shm"
    let journalPath = databasePath + "-journal"
    let databaseExists = fileManager.fileExists(atPath: databasePath)
    let shmExists = fileManager.fileExists(atPath: shmPath)
    let journalExists = fileManager.fileExists(atPath: journalPath)
    let walBytes = fileSize(walPath)
    let markerExists = fileManager.fileExists(atPath: markerPath)
    if (databaseExists || shmExists || journalExists || walBytes > 0) && !markerExists {
        fputs(
            "error: refusing to delete an existing database at the target path: no " +
                "\(databaseMarkerSuffix) marker sidecar. A vault copy looks like this, so " +
                "the harness will not remove it. Pass a fresh path or delete it yourself.\n",
            stderr
        )
        exit(2)
    }

    for suffix in ["", "-wal", "-shm", "-journal"] {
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

    let plans = (0..<totalAssets).map { plan(for: $0, profile: profile) }
    let oracle = expectedOracle(plans: plans)
    let expectedCounts = planGridCounts(oracle)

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
        pendingMetas.append(
            AssetMeta(
                id: String(format: "SYN_%05d", index),
                filename: String(format: "synthetic_%05d.png", index),
                createdAt: Date(timeIntervalSince1970: createdAtRaw(index)),
                pixelWidth: 1170,
                pixelHeight: 2532
            )
        )
        if pendingMetas.count == 250 { try flushMetas() }
    }
    try flushMetas()

    for index in 0..<totalAssets {
        let id = String(format: "SYN_%05d", index)
        let plan = plans[index]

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
                // decode path in `contentCardAssetsLocked` is exercised.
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

    let pageSize = Cleanup.pageSize
    let reviewRowsLimit = expectedReviewRowsLimit

    // Cold samples, never folded into the percentiles.
    let coldFirstPaint = try await measureReviewFirstPaint(db, chip: gatingChip, limit: pageSize)
    let coldSelect = try await measureReviewSelectWalk(db, chip: gatingChip, limit: pageSize)

    // One timed first page per chip (the non-default chips also exercise the
    // skip-and-fill path), and a full walk of each chip's population.
    var chipSamples: [(chip: ReviewChip, ms: Double, page: CleanupPage, check: PageCheck)] = []
    var chipWalks: [(chip: ReviewChip, walk: WalkResult, orderOK: Bool)] = []
    for chip in ReviewChip.allCases {
        let start = DispatchTime.now().uptimeNanoseconds
        let page = try db.reviewChipPage(chip: chip, after: nil, limit: pageSize)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
        let check = checkPage(
            page: page,
            expectedIDs: oracle.chipIDs[chip.rawValue] ?? [],
            plans: plans,
            outcomeIndex: oracle.outcomeIndex,
            pageSize: pageSize
        )
        chipSamples.append((chip, ms, page, check))

        let walk = try walkPages(limit: pageSize) { cursor in
            try db.reviewChipPage(chip: chip, after: cursor, limit: pageSize)
        }
        let orderOK = walk.ids == (oracle.chipIDs[chip.rawValue] ?? [])
        chipWalks.append((chip, walk, orderOK))
    }

    // Warm-ups, then the measured gated shapes.
    for _ in 0..<warmupIterations {
        _ = try await measureReviewFirstPaint(db, chip: gatingChip, limit: pageSize)
        _ = try await measureReviewSelectWalk(db, chip: gatingChip, limit: pageSize)
    }
    var firstPaintSamples: [Double] = []
    var selectSamples: [Double] = []
    firstPaintSamples.reserveCapacity(iterations)
    selectSamples.reserveCapacity(iterations)
    var lastSelection = ReviewSelectionCounts()
    var lastFirstPaintPage = CleanupPage(candidates: [], nextCursor: nil, hasMore: false)
    var lastSelectPlan = CleanupSelectAll.Plan()
    for _ in 0..<iterations {
        let firstPaint = try await measureReviewFirstPaint(db, chip: gatingChip, limit: pageSize)
        firstPaintSamples.append(firstPaint.ms)
        lastSelection = firstPaint.counts
        lastFirstPaintPage = firstPaint.page

        let select = try await measureReviewSelectWalk(db, chip: gatingChip, limit: pageSize)
        selectSamples.append(select.ms)
        lastSelectPlan = select.plan
    }
    guard firstPaintSamples.count == iterations, selectSamples.count == iterations else {
        fputs("error: measured sample count != \(iterations); refusing to report\n", stderr)
        exit(2)
    }

    // Retired first-paint snapshot pair, secondary and never gated: background
    // `AppModel.loadReview()` still issues it.
    var snapshotSamples: [Double] = []
    var lastRows: [ReviewRow] = []
    var lastDecision = VaultDatabase.ReviewQueueCounts()
    for _ in 0..<iterations {
        let sample = try await measureReviewSnapshotPair(db, limit: reviewRowsLimit)
        snapshotSamples.append(sample.ms)
        lastRows = sample.rows
        lastDecision = sample.counts
    }

    // Component split: the same queries measured alone. Diagnostics only; the
    // pairs/walk above are the gated numbers because that is what the screen
    // awaits. `reviewRows` and `decisionCounts` belong to the retired snapshot
    // pair, so they are diagnostic like it.
    var rowsSamples: [Double] = []
    var decisionSamples: [Double] = []
    var selectionSamples: [Double] = []
    var chipPageSamples: [Double] = []
    for _ in 0..<iterations {
        var start = DispatchTime.now().uptimeNanoseconds
        _ = try db.reviewRows(limit: reviewRowsLimit)
        rowsSamples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0)

        start = DispatchTime.now().uptimeNanoseconds
        _ = try db.decisionCounts()
        decisionSamples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0)

        start = DispatchTime.now().uptimeNanoseconds
        _ = try db.reviewSelectionCounts()
        selectionSamples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0)

        start = DispatchTime.now().uptimeNanoseconds
        _ = try db.reviewChipPage(chip: gatingChip, after: nil, limit: pageSize)
        chipPageSamples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0)
    }
    // R1 secondary pair, labelled and never gating.
    var cleanupSamples: [Double] = []
    var lastCleanupCounts = CleanupGridCounts()
    var lastCleanupPage = CleanupPage(candidates: [], nextCursor: nil, hasMore: false)
    for _ in 0..<iterations {
        let sample = try await measureCleanupPair(db, limit: pageSize)
        cleanupSamples.append(sample.ms)
        lastCleanupCounts = sample.counts
        lastCleanupPage = sample.page
    }

    let firstPaintSorted = firstPaintSamples.sorted()
    let selectSorted = selectSamples.sorted()
    let snapshotSorted = snapshotSamples.sorted()
    let cleanupSorted = cleanupSamples.sorted()

    func percentiles(_ sorted: [Double]) -> (p50: Double, p95: Double, p99: Double, max: Double, mean: Double) {
        (
            nearestRank(sorted, 0.50),
            nearestRank(sorted, 0.95),
            nearestRank(sorted, 0.99),
            sorted.last ?? 0,
            sorted.reduce(0, +) / Double(max(sorted.count, 1))
        )
    }
    let fp = percentiles(firstPaintSorted)
    let sp = percentiles(selectSorted)
    let snapshotP = percentiles(snapshotSorted)
    let cleanupP = percentiles(cleanupSorted)

    // MARK: Compare counts with the plan oracle

    let decisionFields: [(String, Int, Int)] = [
        ("keep", oracle.keep, lastDecision.keep),
        ("review", oracle.review, lastDecision.review),
        ("discard", oracle.discard, lastDecision.discard),
        ("undecided", oracle.undecided, lastDecision.undecided),
        ("indexed", oracle.indexed, lastDecision.indexed),
    ]
    let decisionBad = decisionFields.filter { $0.1 != $0.2 }
    let decisionOK = decisionBad.isEmpty
    let decisionDetail = decisionBad.isEmpty
        ? decisionFields.map { "\($0.0)=\($0.2)" }.joined(separator: " ")
        : decisionBad.map { "\($0.0) plan=\($0.1) query=\($0.2)" }.joined(separator: "; ")

    let selectionFields: [(String, Int, Int)] = [
        ("reviewable", oracle.reviewable, lastSelection.reviewable),
        ("unreviewed", oracle.reviewableUnreviewed, lastSelection.reviewableUnreviewed),
        ("keep", oracle.reviewableKeep, lastSelection.reviewableKeep),
        ("review", oracle.reviewableReview, lastSelection.reviewableReview),
        ("notUseful", oracle.reviewableNotUseful, lastSelection.reviewableNotUseful),
    ]
    let selectionBad = selectionFields.filter { $0.1 != $0.2 }
    let selectionOK = selectionBad.isEmpty
    let selectionDetail = selectionBad.isEmpty
        ? selectionFields.map { "\($0.0)=\($0.2)" }.joined(separator: " ")
        : selectionBad.map { "\($0.0) plan=\($0.1) query=\($0.2)" }.joined(separator: "; ")

    // The two R2 counters answer different questions: decisionCounts includes
    // tagged rows with no reviewable content, reviewSelectionCounts never does.
    let exclusionOK = lastDecision.indexed - lastSelection.reviewable == oracle.zeroContent
    let exclusionDetail = "decision_indexed=\(lastDecision.indexed) " +
        "selection_reviewable=\(lastSelection.reviewable) " +
        "plan_zero_content=\(oracle.zeroContent)"

    // MARK: Compare the gated pages, the Select All walk, and the retired
    // snapshot pair with the plan oracle

    let rowsCheck = checkReviewRows(
        lastRows,
        expectedIDs: oracle.reviewRowIDs,
        plans: plans,
        outcomeIndex: oracle.outcomeIndex
    )
    let defaultChipCheck = checkPage(
        page: lastFirstPaintPage,
        expectedIDs: oracle.chipIDs[gatingChip.rawValue] ?? [],
        plans: plans,
        outcomeIndex: oracle.outcomeIndex,
        pageSize: pageSize
    )
    let walkExpectation = expectedSelectWalk(
        orderedIDs: oracle.chipIDs[gatingChip.rawValue] ?? [],
        plans: plans,
        outcomeIndex: oracle.outcomeIndex,
        room: Cleanup.maxSelectionCount,
        pageSize: pageSize,
        maxPages: CleanupSelectAll.maxPages
    )
    let walkIDs = lastSelectPlan.candidates.map(\.assetID)
    let walkKeptOrContentless = lastSelectPlan.candidates.filter { $0.isKept || !$0.hasContent }.count
    let walkOrderOK = walkIDs == walkExpectation.ids
    let walkStopOK = lastSelectPlan.stop == walkExpectation.stop
    let walkPagesOK = lastSelectPlan.pagesRead == walkExpectation.pages
    let walkOK = walkOrderOK && walkStopOK && walkPagesOK && walkKeptOrContentless == 0
    let walkDetail = "stop=\(lastSelectPlan.stop)/\(walkExpectation.stop) " +
        "pages=\(lastSelectPlan.pagesRead)/\(walkExpectation.pages) " +
        "candidates=\(walkIDs.count)/\(walkExpectation.ids.count) " +
        "order_ok=\(walkOrderOK) kept_or_contentless=\(walkKeptOrContentless) cap=\(Cleanup.maxSelectionCount)"
    let chipPagesOK = chipSamples.allSatisfy(\.check.ok)
    let chipPagesDetail = chipSamples.map {
        "\($0.chip.rawValue) [\($0.check.detail)]"
    }.joined(separator: " | ")
    let chipWalkOrderOK = chipWalks.allSatisfy(\.orderOK)
    let chipWalkOK = chipWalkOrderOK && chipWalks.allSatisfy {
        $0.walk.cursorErrors == 0 && $0.walk.duplicateIDs == 0 && !$0.walk.hasMoreAtEnd
    }
    let chipWalksDetail = chipWalks.map {
        "\($0.chip.rawValue) rows=\($0.walk.ids.count)/\(oracle.chipIDs[$0.chip.rawValue]?.count ?? 0) " +
            "pages=\($0.walk.pages) order_ok=\($0.orderOK) duplicates=\($0.walk.duplicateIDs) " +
            "cursor_errors=\($0.walk.cursorErrors) has_more_at_end=\($0.walk.hasMoreAtEnd)"
    }.joined(separator: " | ")

    // MARK: R1 secondary checks (counts + one page only; the walk lives in R1)

    let cleanupFields: [(String, Int, Int)] = [
        ("indexed", expectedCounts.indexed, lastCleanupCounts.indexed),
        ("ready", expectedCounts.ready, lastCleanupCounts.ready),
        ("savedCards", expectedCounts.savedCards, lastCleanupCounts.savedCards),
        ("notUseful", expectedCounts.notUseful, lastCleanupCounts.notUseful),
        ("notUsefulCards", expectedCounts.notUsefulCards, lastCleanupCounts.notUsefulCards),
        ("inCard", expectedCounts.inCard, lastCleanupCounts.inCard),
        ("inCardKept", expectedCounts.inCardKept, lastCleanupCounts.inCardKept),
        ("kept", expectedCounts.kept, lastCleanupCounts.kept),
        ("noContent", expectedCounts.noContent, lastCleanupCounts.noContent),
    ]
    let cleanupBad = cleanupFields.filter { $0.1 != $0.2 }
    let cleanupOK = cleanupBad.isEmpty
    let cleanupDetail = cleanupBad.isEmpty
        ? "all 9 R1 fields match"
        : cleanupBad.map { "\($0.0) plan=\($0.1) query=\($0.2)" }.joined(separator: "; ")
    let cleanupPageCheck = checkPage(
        page: lastCleanupPage,
        expectedIDs: oracle.allIDs,
        plans: plans,
        outcomeIndex: oracle.outcomeIndex,
        pageSize: pageSize
    )

    // MARK: Probe classes and production constants

    let productionOK = pageSize == expectedPageSize
        && reviewRowsLimit == expectedReviewRowsLimit
        && ReviewChip.default == .unreviewed
        && Cleanup.maxSelectionCount == expectedSelectAllCap
    let productionDetail = "page_size=\(pageSize)/\(expectedPageSize) " +
        "review_rows_limit=\(reviewRowsLimit)/\(expectedReviewRowsLimit) " +
        "default_chip=\(ReviewChip.default.rawValue) " +
        "select_all_cap=\(Cleanup.maxSelectionCount)/\(expectedSelectAllCap)"

    var probeRequired: [(String, Int)] = [
        ("card_only", oracle.cardOnly),
        ("text_and_card", oracle.textAndCard),
        ("unscored_with_content", oracle.unscoredWithContent),
    ]
    // `dense` gives every indexed asset a card, so by construction no text-only
    // and no zero-content row can exist. Both classes are reported but not
    // required there; the diagnostic is about cost, not about that mix.
    if profile != "dense" {
        probeRequired.append(("text_only", oracle.textOnly))
        probeRequired.append(("zero_content", oracle.zeroContent))
        probeRequired.append(("zero_content_with_decision", oracle.zeroContentWithDecision))
    }
    if profile == "tagdense" {
        probeRequired.append(("keep_chip_card_only", oracle.chipCardOnly[ReviewChip.keep.rawValue] ?? 0))
        probeRequired.append(
            ("not_useful_chip_card_only", oracle.chipCardOnly[ReviewChip.notUseful.rawValue] ?? 0)
        )
    }
    let probesOK = probeRequired.allSatisfy { $0.1 > 0 }
    let probeDetail = probeRequired.map { "\($0.0)=\($0.1)" }.joined(separator: " ") +
        " chip_card_only[keep=\(oracle.chipCardOnly[ReviewChip.keep.rawValue] ?? 0) " +
        "not_useful=\(oracle.chipCardOnly[ReviewChip.notUseful.rawValue] ?? 0) " +
        "unreviewed=\(oracle.chipCardOnly[ReviewChip.unreviewed.rawValue] ?? 0)]"

    let checks: [(name: String, ok: Bool, detail: String)] = [
        ("production_constants", productionOK, productionDetail),
        ("decision_counts_match_plan", decisionOK, decisionDetail),
        ("selection_counts_match_plan", selectionOK, selectionDetail),
        ("selection_counts_exclude_contentless", exclusionOK, exclusionDetail),
        (
            "review_rows_match_plan",
            rowsCheck.ok,
            "returned=\(rowsCheck.returned)/\(rowsCheck.expectedCount) " +
                "order=\(rowsCheck.orderMismatches) fields=\(rowsCheck.fieldMismatches)"
        ),
        ("default_chip_page_matches_plan", defaultChipCheck.ok, "\(gatingChip.rawValue) [\(defaultChipCheck.detail)]"),
        ("select_all_walk_matches_plan", walkOK, walkDetail),
        ("chip_pages_match_plan", chipPagesOK, chipPagesDetail),
        ("chip_walks_match_plan", chipWalkOK, chipWalksDetail),
        ("r1_cleanup_counts_match_plan", cleanupOK, cleanupDetail),
        ("r1_cleanup_page_matches_plan", cleanupPageCheck.ok, "[\(cleanupPageCheck.detail)]"),
        ("probe_classes_present", probesOK, probeDetail),
        (
            "iterations_floor",
            iterations >= minimumIterations && firstPaintSamples.count == iterations
                && selectSamples.count == iterations,
            "iterations=\(iterations) first_paint=\(firstPaintSamples.count) " +
                "select_walk=\(selectSamples.count) floor=\(minimumIterations)"
        ),
    ]
    let oracleOK = checks.allSatisfy(\.ok)

    let latencyOK = fp.p50 <= gateP50Ms && fp.p95 <= gateP95Ms
        && sp.p50 <= gateP50Ms && sp.p95 <= gateP95Ms
    let gateOK = latencyOK && oracleOK
    let exitGated = profile == "realistic"
    let verdict = gateOK ? "PASS" : "FAIL"

    let chipTotals = ReviewChip.allCases.map {
        "\($0.rawValue)=\(oracle.chipIDs[$0.rawValue]?.count ?? 0)"
    }.joined(separator: " ")

    print("dataset: assets=\(totalAssets) indexed=\(realized.indexed) pending=\(realized.pending) failed=0 lines=\(realized.lines)")
    print("profile: \(profile)\(exitGated ? "" : " (diagnostic only, never gates the exit status)")")
    print("mix: text=\(realized.withText) cards=\(realized.withCard) card_body=\(realized.cardBody) card_fields=\(realized.cardFields) unscored=\(realized.unscored)")
    print("decisions: discard=\(realized.discard) keep=\(realized.keep) review=\(realized.review) undecided=\(realized.undecided) (indexed rows only)")
    print("r2_decision_counts: indexed=\(lastDecision.indexed) keep=\(lastDecision.keep) review=\(lastDecision.review) discard=\(lastDecision.discard) undecided=\(lastDecision.undecided)")
    print("r2_selection_counts: reviewable=\(lastSelection.reviewable) unreviewed=\(lastSelection.reviewableUnreviewed) keep=\(lastSelection.reviewableKeep) review=\(lastSelection.reviewableReview) not_useful=\(lastSelection.reviewableNotUseful)")
    print("eligible: \(chipTotals) review_rows=\(oracle.reviewRowIDs.count) text_only=\(oracle.textOnly) card_only=\(oracle.cardOnly) both=\(oracle.textAndCard) zero_content=\(oracle.zeroContent)")
    print("review_rows_secondary: returned=\(lastRows.count) expected=\(rowsCheck.expectedCount) limit=\(reviewRowsLimit)")
    print("default_chip_page: chip=\(gatingChip.rawValue) page_size=\(pageSize) returned=\(lastFirstPaintPage.candidates.count)/\(defaultChipCheck.expectedCount) has_more=\(lastFirstPaintPage.hasMore)")
    print("select_walk: chip=\(gatingChip.rawValue) stop=\(lastSelectPlan.stop) candidates=\(walkIDs.count) pages=\(lastSelectPlan.pagesRead) cap=\(Cleanup.maxSelectionCount)")
    print("first_call: first_paint \(String(format: "%.3f", coldFirstPaint.ms)) ms, select_walk \(String(format: "%.3f", coldSelect.ms)) ms (single samples, cold prepare)")
    for check in checks {
        print("oracle[\(check.name)]: \(check.ok ? "PASS" : "FAIL") (\(check.detail))")
    }
    print(String(format: "build: %.1f ms", buildMs))
    print(String(format: "components p50/p95/p99 (ms): reviewRows %.3f/%.3f/%.3f  decisionCounts %.3f/%.3f/%.3f  selectionCounts %.3f/%.3f/%.3f  chipPage %.3f/%.3f/%.3f",
                 nearestRank(rowsSamples.sorted(), 0.50), nearestRank(rowsSamples.sorted(), 0.95), nearestRank(rowsSamples.sorted(), 0.99),
                 nearestRank(decisionSamples.sorted(), 0.50), nearestRank(decisionSamples.sorted(), 0.95), nearestRank(decisionSamples.sorted(), 0.99),
                 nearestRank(selectionSamples.sorted(), 0.50), nearestRank(selectionSamples.sorted(), 0.95), nearestRank(selectionSamples.sorted(), 0.99),
                 nearestRank(chipPageSamples.sorted(), 0.50), nearestRank(chipPageSamples.sorted(), 0.95), nearestRank(chipPageSamples.sorted(), 0.99)))
    print(String(format: "review_first_paint: p50 %.3f p95 %.3f p99 %.3f max %.3f mean %.3f ms",
                 fp.p50, fp.p95, fp.p99, fp.max, fp.mean))
    print(String(format: "review_select_walk: p50 %.3f p95 %.3f p99 %.3f max %.3f mean %.3f ms",
                 sp.p50, sp.p95, sp.p99, sp.max, sp.mean))
    print(String(format: "review_snapshot_pair_secondary: p50 %.3f p95 %.3f p99 %.3f ms (not gated)",
                 snapshotP.p50, snapshotP.p95, snapshotP.p99))
    print(String(format: "r1_cleanup_pair_secondary: p50 %.3f p95 %.3f p99 %.3f ms (not gated)",
                 cleanupP.p50, cleanupP.p95, cleanupP.p99))
    print(String(format: "method: %d warm-up + %d measured pairs per gated shape; nearest-rank p50/p95/p99",
                 warmupIterations, iterations))
    print(String(format: "gate: first_paint and select_walk p50 <= %.0f ms, p95 <= %.0f ms, all oracle checks PASS", gateP50Ms, gateP95Ms))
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
            "wave": "R2",
            "measured_paths": [
                "first_paint": "ReviewView.loadFirstPage: reviewSelectionCounts() + reviewChipPage(.unreviewed, after: nil, limit: 200), concurrent",
                "select_walk": "ReviewView.selectAll: reviewSelectionCounts() + reviewChipPage(.unreviewed, after: nil) + CleanupSelectAll.walk to the 50-cap",
                "secondary_review_snapshot": "AppModel.loadReview: reviewRows(limit: 5000) + decisionCounts()",
                "secondary_r1": "VaultDatabase.cleanupCounts() + VaultDatabase.cleanupPage(.all, limit: 200)",
            ],
            "profile": profile,
            "exit_gated": exitGated,
            "chip": gatingChip.rawValue,
            "page_size": pageSize,
            "expected_page_size": expectedPageSize,
            "review_rows_limit": reviewRowsLimit,
            "expected_review_rows_limit": expectedReviewRowsLimit,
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
            ],
            "decision_counts": [
                "indexed": lastDecision.indexed,
                "keep": lastDecision.keep,
                "review": lastDecision.review,
                "discard": lastDecision.discard,
                "undecided": lastDecision.undecided,
            ],
            "selection_counts": [
                "reviewable": lastSelection.reviewable,
                "unreviewed": lastSelection.reviewableUnreviewed,
                "keep": lastSelection.reviewableKeep,
                "review": lastSelection.reviewableReview,
                "not_useful": lastSelection.reviewableNotUseful,
            ],
            "plan_decision_counts": [
                "indexed": oracle.indexed,
                "keep": oracle.keep,
                "review": oracle.review,
                "discard": oracle.discard,
                "undecided": oracle.undecided,
            ],
            "plan_selection_counts": [
                "reviewable": oracle.reviewable,
                "unreviewed": oracle.reviewableUnreviewed,
                "keep": oracle.reviewableKeep,
                "review": oracle.reviewableReview,
                "not_useful": oracle.reviewableNotUseful,
            ],
            "eligible": [
                "chip_all": oracle.chipIDs[ReviewChip.all.rawValue]?.count ?? 0,
                "chip_unreviewed": oracle.chipIDs[ReviewChip.unreviewed.rawValue]?.count ?? 0,
                "chip_keep": oracle.chipIDs[ReviewChip.keep.rawValue]?.count ?? 0,
                "chip_review": oracle.chipIDs[ReviewChip.review.rawValue]?.count ?? 0,
                "chip_not_useful": oracle.chipIDs[ReviewChip.notUseful.rawValue]?.count ?? 0,
                "review_rows": oracle.reviewRowIDs.count,
                "text_only": oracle.textOnly,
                "card_only": oracle.cardOnly,
                "both": oracle.textAndCard,
                "unscored_with_content": oracle.unscoredWithContent,
                "zero_content": oracle.zeroContent,
                "zero_content_with_decision": oracle.zeroContentWithDecision,
            ],
            "review_rows_returned": lastRows.count,
            "default_chip_page_returned": lastFirstPaintPage.candidates.count,
            "select_walk_plan": [
                "chip": gatingChip.rawValue,
                "cap": Cleanup.maxSelectionCount,
                "expected_cap": expectedSelectAllCap,
                "stop": "\(lastSelectPlan.stop)",
                "expected_stop": "\(walkExpectation.stop)",
                "candidates": walkIDs.count,
                "expected_candidates": walkExpectation.ids.count,
                "pages_read": lastSelectPlan.pagesRead,
                "expected_pages_read": walkExpectation.pages,
                "order_matches_plan": walkOrderOK,
                "kept_or_contentless": walkKeptOrContentless,
            ],
            "oracle": [
                "checks": Dictionary(uniqueKeysWithValues: checks.map { ($0.name, $0.ok) }),
                "passed": oracleOK,
            ],
            "r1_secondary": [
                "counts_match_plan": cleanupOK,
                "page_matches_plan": cleanupPageCheck.ok,
                "p50_ms": cleanupP.p50,
                "p95_ms": cleanupP.p95,
                "p99_ms": cleanupP.p99,
            ],
            "warmup": warmupIterations,
            "minimum_iterations": minimumIterations,
            "iterations": iterations,
            "build_ms": buildMs,
            "first_call_ms": [
                "first_paint": coldFirstPaint.ms,
                "select_walk": coldSelect.ms,
            ],
            "components_ms": [
                "review_rows_p50": nearestRank(rowsSamples.sorted(), 0.50),
                "review_rows_p95": nearestRank(rowsSamples.sorted(), 0.95),
                "decision_counts_p50": nearestRank(decisionSamples.sorted(), 0.50),
                "decision_counts_p95": nearestRank(decisionSamples.sorted(), 0.95),
                "selection_counts_p50": nearestRank(selectionSamples.sorted(), 0.50),
                "selection_counts_p95": nearestRank(selectionSamples.sorted(), 0.95),
                "chip_page_p50": nearestRank(chipPageSamples.sorted(), 0.50),
                "chip_page_p95": nearestRank(chipPageSamples.sorted(), 0.95),
            ],
            "first_paint": [
                "p50_ms": fp.p50, "p95_ms": fp.p95, "p99_ms": fp.p99,
                "max_ms": fp.max, "mean_ms": fp.mean,
            ],
            "select_walk": [
                "p50_ms": sp.p50, "p95_ms": sp.p95, "p99_ms": sp.p99,
                "max_ms": sp.max, "mean_ms": sp.mean,
            ],
            "secondary_review_snapshot": [
                "p50_ms": snapshotP.p50, "p95_ms": snapshotP.p95,
                "p99_ms": snapshotP.p99, "max_ms": snapshotP.max,
            ],
            "gate_p50_ms": gateP50Ms,
            "gate_p95_ms": gateP95Ms,
            "budget_owner": "Atlas (2026-12-14, pre-device)",
            "verdict": verdict,
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: jsonPath))
        print("json: \(jsonPath)")
    }

    // Only the realistic profile gates the exit status. Dense and tagdense are
    // diagnostics and must never fail a run.
    if exitGated && !gateOK { exit(1) }
}

do {
    try await run()
} catch {
    fputs("error: \(error)\n", stderr)
    exit(1)
}
