// C0 cleanup first-page latency benchmark (Phase 4 reviewed deletion, R1 grid).
//
// Measures the production read the Cleanup screen performs when it opens
// (`CleanupView.loadFirstPage`, `CleanupView.swift:1271` at 717c6a8):
//
//   async let counts = model.loadCleanupCounts()                 // VaultDatabase.cleanupCounts()
//   async let page   = model.loadCleanupPage(filter: .all, after: nil)
//                                                               // VaultDatabase.cleanupPage(limit: 200)
//
// Both calls land on the database's serial queue, so the wall time the user
// sees is the serialized pair, not the faster of the two. That pair is the
// gated measurement; the single-query components are printed as diagnostics.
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
//   iterations     measured first-page calls, default 40, minimum 20
//   profile        realistic (default) | dense (diagnostic upper bound:
//                  every indexed asset carries a card, so both the counts card
//                  decode and the page card decode run over the whole library)
//
// Methodology
//   * The pure asset plan (decision, text, card, score) is the oracle. The
//     expected R1 counts, every filter's expected row set, and the exact
//     expected page order are derived from that plan alone -- no cleanup query
//     text is reused -- and the query output is compared against them.
//     Negative probe classes stay in the plan so the checks cannot be vacuous:
//     zero-content indexed rows (no OCR text, no card) must be absent from All
//     and present in No text to review; rows with content but a NULL score must
//     be present (R1 does not gate on score); card-only and text-only rows must
//     both exist.
//   * One cold first-page pair is timed once and printed as a single sample.
//     Then one full keyset walk of the All filter (all pages, in order) proves
//     the paging contract and the whole eligible population, also as a single
//     sample. The other three filters each get one first-page sample so the
//     chip counts are checked against a real page, not just the counters.
//   * `warmupIterations` unmeasured pairs, then `iterations` measured pairs.
//     Each sample includes the database serial queue hop both AppModel loaders
//     take. Single-query samples of `cleanupCounts()` and `cleanupPage()` are
//     measured separately for the component split.
//   * Nearest-rank p50/p95/p99, max, and mean on sorted samples.
//   * Only the `realistic` profile gates the exit status: pair p50 <= 250 ms,
//     pair p95 <= 500 ms, counts equal to the plan oracle for every field, the
//     first page identical to the plan's newest 200 eligible rows, the full
//     walk identical to the plan order, and the shipped page size still 200
//     (Atlas budget 2026-12-14, pre-device). `dense` prints a PASS/FAIL
//     diagnostic and never changes the exit status. Fewer than 20 iterations
//     refuses to run: a zero-sample run must never report a PASS.
//
// Fidelity limits, stated so nobody over-reads the numbers
//   * macOS host, not iPhone hardware. The vault is also only ~40k OCR lines
//     (device vault: 547,855) and there is no concurrent ingest during the
//     measured calls. Treat a PASS as headroom, never as a device guarantee:
//     an iPhone is expected to exceed these numbers.
//   * The vault is written and read in one process with SQLite's default WAL
//     auto-checkpoint, so pages are hot. Cold start is represented only by the
//     single `first_call` sample, not by the measured percentiles.
//   * The measured calls are `VaultDatabase.cleanupCounts` and
//     `VaultDatabase.cleanupPage` reached through `Task.detached`, the same
//     shape AppModel uses; SwiftUI body work and the selection reconciler are
//     not included.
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

/// The filter the screen opens on (`CleanupView.filter = .all`).
let gatingFilter = CleanupFilter.all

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
    /// Nil models a row the scorer never reached. R1 made this a positive
    /// probe: an indexed row with content is selectable regardless of score, so
    /// a NULL score must never exclude it.
    let score: Double?
}

func plan(for index: Int, profile: String) -> AssetPlan {
    let decisionBucket = percent(index, 0xA1)
    let decision: ReviewDecision?
    if decisionBucket < 10 {
        decision = .discard           // 10% marked not useful
    } else if decisionBucket < 22 {
        decision = .keep              // 12% keep (badge, not excluded)
    } else if decisionBucket < 25 {
        decision = .review            // 3% review
    } else {
        decision = nil                // 75% undecided
    }

    // Card rate depends on the decision so every badge class exists in the mix.
    let cardRate: UInt64
    if profile == "dense" {
        // Upper bound: the card decode runs for every indexed asset.
        cardRate = 100
    } else {
        switch decision {
        case .discard: cardRate = 40
        case .keep: cardRate = 15
        case .review: cardRate = 5
        case nil: cardRate = 6
        }
    }

    // ~3% of undecided assets stay unscored. With content they must still be
    // candidates (R1), so a regression that reintroduces `score IS NOT NULL`
    // into the predicate shows up as missing rows.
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

/// The R1 reviewable-content rule applied to one plan record, stated a second
/// time on purpose: the queries must agree with this statement on counts, on
/// every filter's row set, on the page order, and on every row's fields.
struct PlanExpectation {
    let indexed: Bool
    /// Indexed with non-whitespace OCR text or a non-empty card (R1-1).
    let hasContent: Bool
    let hasCardContent: Bool
    let inAll: Bool
    let inNotUseful: Bool
    let inCard: Bool
    let inNoContent: Bool
}

func expectation(of plan: AssetPlan) -> PlanExpectation {
    let indexed = !plan.isPending
    let hasCardContent = indexed && plan.hasCard
    let hasContent = indexed && (plan.hasText || hasCardContent)
    return PlanExpectation(
        indexed: indexed,
        hasContent: hasContent,
        hasCardContent: hasCardContent,
        inAll: hasContent,
        inNotUseful: hasContent && plan.decision == .discard,
        inCard: hasCardContent,
        inNoContent: indexed && !hasContent
    )
}

/// Expected values for every shipped counter, every filter's population, the
/// exact page order, and the probe classes. Filled from `plans` only.
struct OracleExpectation {
    var indexed = 0
    var ready = 0
    var savedCards = 0
    var notUseful = 0
    var notUsefulCards = 0
    var inCard = 0
    var inCardKept = 0
    var kept = 0
    var noContent = 0
    var allIDs: [String] = []
    var notUsefulIDs: [String] = []
    var inCardIDs: [String] = []
    var noContentIDs: [String] = []
    // Probe-class presence, so the exclusion/inclusion checks are not vacuous.
    var textOnly = 0
    var cardOnly = 0
    var textAndCard = 0
    var unscoredWithContent = 0
    var zeroContent = 0
    var outcomeIndex: [String: Int] = [:]
}

func expectedOracle(plans: [AssetPlan]) -> OracleExpectation {
    var oracle = OracleExpectation()
    oracle.allIDs.reserveCapacity(plans.count)
    oracle.outcomeIndex.reserveCapacity(plans.count)
    // Newest first, exactly the shipped `ORDER BY created_at DESC, id`.
    for index in stride(from: plans.count - 1, through: 0, by: -1) {
        let id = String(format: "SYN_%05d", index)
        oracle.outcomeIndex[id] = index
        let plan = plans[index]
        let expected = expectation(of: plan)
        guard expected.indexed else { continue }
        oracle.indexed += 1
        if expected.hasContent { oracle.ready += 1 }
        if expected.hasCardContent {
            oracle.savedCards += 1
            oracle.inCard += 1
            oracle.inCardIDs.append(id)
            if plan.decision == .discard { oracle.notUsefulCards += 1 }
            if plan.decision == .keep { oracle.inCardKept += 1 }
        }
        if expected.inAll {
            oracle.allIDs.append(id)
            if expected.hasCardContent {
                oracle.textAndCard += plan.hasText ? 1 : 0
            } else {
                oracle.textOnly += 1
            }
            if expected.hasCardContent && !plan.hasText { oracle.cardOnly += 1 }
            if plan.score == nil { oracle.unscoredWithContent += 1 }
            if plan.decision == .discard { oracle.notUseful += 1 }
            if plan.decision == .keep { oracle.kept += 1 }
        }
        if expected.inNotUseful { oracle.notUsefulIDs.append(id) }
        if expected.inNoContent {
            oracle.noContent += 1
            oracle.noContentIDs.append(id)
        }
    }
    oracle.zeroContent = oracle.noContent
    return oracle
}

func planGridCounts(_ oracle: OracleExpectation) -> CleanupGridCounts {
    var counts = CleanupGridCounts()
    counts.indexed = oracle.indexed
    counts.ready = oracle.ready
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

/// The exact wall time of `CleanupView.loadFirstPage`: counts and first page
/// started concurrently, both serialized on the database queue. The pair is the
/// gated number because that is what the user waits for.
func measureFirstPage(
    _ db: VaultDatabase, filter: CleanupFilter, limit: Int
) async throws -> (counts: CleanupGridCounts, page: CleanupPage, ms: Double) {
    let start = DispatchTime.now().uptimeNanoseconds
    async let countsResult = Task.detached(priority: .userInitiated) {
        try db.cleanupCounts()
    }
    async let pageResult = Task.detached(priority: .userInitiated) {
        try db.cleanupPage(filter: filter, after: nil, limit: limit)
    }
    let counts = try await countsResult.value
    let page = try await pageResult.value
    let end = DispatchTime.now().uptimeNanoseconds
    return (counts, page, Double(end - start) / 1_000_000.0)
}

func measureCounts(_ db: VaultDatabase) throws -> (counts: CleanupGridCounts, ms: Double) {
    let start = DispatchTime.now().uptimeNanoseconds
    let counts = try db.cleanupCounts()
    let end = DispatchTime.now().uptimeNanoseconds
    return (counts, Double(end - start) / 1_000_000.0)
}

func measurePage(
    _ db: VaultDatabase, filter: CleanupFilter, limit: Int
) throws -> (page: CleanupPage, ms: Double) {
    let start = DispatchTime.now().uptimeNanoseconds
    let page = try db.cleanupPage(filter: filter, after: nil, limit: limit)
    let end = DispatchTime.now().uptimeNanoseconds
    return (page, Double(end - start) / 1_000_000.0)
}

/// Keyset walk of one filter to exhaustion. Proves the paging contract (no
/// duplicate, no gap, cursor always the last returned row) over the whole
/// population, not just the first page.
struct WalkResult {
    var ids: [String] = []
    var pages = 0
    var cursorErrors = 0
    var hasMoreAtEnd = true
    var duplicateIDs = 0
    var ms = 0.0
}

func walkAllPages(
    _ db: VaultDatabase, filter: CleanupFilter, limit: Int
) throws -> WalkResult {
    var result = WalkResult()
    var cursor: CleanupPageCursor? = nil
    var hasMore = true
    var seen = Set<String>()
    let start = DispatchTime.now().uptimeNanoseconds
    while hasMore {
        let page = try db.cleanupPage(filter: filter, after: cursor, limit: limit)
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
}

func check(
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

    // Cold sample: first page plus counts before any warm-up. Never folded into
    // the percentiles.
    let cold = try await measureFirstPage(db, filter: gatingFilter, limit: pageSize)

    // Full keyset walk of the gated filter: paging contract and population.
    let walk = try walkAllPages(db, filter: gatingFilter, limit: pageSize)

    // The other chips get one first-page sample each (diagnostic timing), which
    // also exercises the skip-and-fill path those filters need.
    var filterSamples: [(filter: CleanupFilter, ms: Double, page: CleanupPage)] = []
    for filter in [CleanupFilter.notUseful, .inCard, .noContent] {
        let sample = try measurePage(db, filter: filter, limit: pageSize)
        filterSamples.append((filter, sample.ms, sample.page))
    }

    // Warm-ups, then the measured first-page pairs.
    for _ in 0..<warmupIterations {
        _ = try await measureFirstPage(db, filter: gatingFilter, limit: pageSize)
    }
    var pairSamples: [Double] = []
    pairSamples.reserveCapacity(iterations)
    var lastCounts = CleanupGridCounts()
    var lastPage = CleanupPage(candidates: [], nextCursor: nil, hasMore: false)
    for _ in 0..<iterations {
        let measured = try await measureFirstPage(db, filter: gatingFilter, limit: pageSize)
        pairSamples.append(measured.ms)
        lastCounts = measured.counts
        lastPage = measured.page
    }
    guard pairSamples.count == iterations, !pairSamples.isEmpty else {
        fputs("error: measured sample count \(pairSamples.count) != \(iterations); refusing to report\n", stderr)
        exit(2)
    }
    let pairSorted = pairSamples.sorted()

    // Component split: the same queries measured alone. Diagnostics only; the
    // pair above is the gated number because both loaders run on the UI path.
    var countsSamples: [Double] = []
    countsSamples.reserveCapacity(iterations)
    for _ in 0..<iterations {
        countsSamples.append(try measureCounts(db).ms)
    }
    var pageSamples: [Double] = []
    pageSamples.reserveCapacity(iterations)
    for _ in 0..<iterations {
        pageSamples.append(try measurePage(db, filter: gatingFilter, limit: pageSize).ms)
    }
    let countsSorted = countsSamples.sorted()
    let pageSorted = pageSamples.sorted()

    let p50 = nearestRank(pairSorted, 0.50)
    let p95 = nearestRank(pairSorted, 0.95)
    let p99 = nearestRank(pairSorted, 0.99)
    let maxSample = pairSorted.last ?? 0
    let mean = pairSorted.reduce(0, +) / Double(max(pairSorted.count, 1))

    // MARK: Compare counts with the plan oracle

    let countFields: [(String, Int, Int)] = [
        ("indexed", expectedCounts.indexed, lastCounts.indexed),
        ("ready", expectedCounts.ready, lastCounts.ready),
        ("savedCards", expectedCounts.savedCards, lastCounts.savedCards),
        ("notUseful", expectedCounts.notUseful, lastCounts.notUseful),
        ("notUsefulCards", expectedCounts.notUsefulCards, lastCounts.notUsefulCards),
        ("inCard", expectedCounts.inCard, lastCounts.inCard),
        ("inCardKept", expectedCounts.inCardKept, lastCounts.inCardKept),
        ("kept", expectedCounts.kept, lastCounts.kept),
        ("noContent", expectedCounts.noContent, lastCounts.noContent),
    ]
    let countsBad = countFields.filter { $0.1 != $0.2 }
    let countsOK = countsBad.isEmpty
    let countsDetail = countsBad.isEmpty
        ? countFields.map { "\($0.0)=\($0.2)" }.joined(separator: " ")
        : countsBad.map { "\($0.0) plan=\($0.1) query=\($0.2)" }.joined(separator: "; ")

    let filterTotals: [(CleanupFilter, Int)] = [
        (.all, oracle.allIDs.count),
        (.notUseful, oracle.notUsefulIDs.count),
        (.inCard, oracle.inCardIDs.count),
        (.noContent, oracle.noContentIDs.count),
    ]
    let totalsBad = filterTotals.filter { lastCounts.total(for: $0.0) != $0.1 }
    let totalsOK = totalsBad.isEmpty
    let totalsDetail = totalsBad.isEmpty
        ? filterTotals.map { "\($0.0.rawValue)=\(lastCounts.total(for: $0.0))" }.joined(separator: " ")
        : totalsBad.map {
            "\($0.0.rawValue) plan=\($0.1) query=\(lastCounts.total(for: $0.0))"
        }.joined(separator: "; ")

    // MARK: Compare the pages with the plan oracle

    let allPage = check(
        page: lastPage,
        expectedIDs: oracle.allIDs,
        plans: plans,
        outcomeIndex: oracle.outcomeIndex,
        pageSize: pageSize
    )
    var filterChecks: [(filter: CleanupFilter, check: PageCheck)] = []
    for (filter, _, page) in filterSamples {
        let ids: [String]
        switch filter {
        case .notUseful: ids = oracle.notUsefulIDs
        case .inCard: ids = oracle.inCardIDs
        case .noContent: ids = oracle.noContentIDs
        case .all: ids = oracle.allIDs
        }
        filterChecks.append(
            (
                filter,
                check(
                    page: page,
                    expectedIDs: ids,
                    plans: plans,
                    outcomeIndex: oracle.outcomeIndex,
                    pageSize: pageSize
                )
            )
        )
    }
    let filterPagesOK = filterChecks.allSatisfy(\.check.ok)
    let filterPagesDetail = filterChecks.map {
        "\($0.filter.rawValue) returned=\($0.check.returned)/\($0.check.expectedCount) " +
            "order=\($0.check.orderMismatches) fields=\($0.check.fieldMismatches) " +
            "foreign=\($0.check.foreignRows) cursor=\($0.check.cursorMismatches)"
    }.joined(separator: " | ")

    let walkOrderOK = walk.ids == oracle.allIDs
    let walkOK = walkOrderOK && walk.cursorErrors == 0 && walk.duplicateIDs == 0
        && !walk.hasMoreAtEnd

    let contentlessReturned = lastPage.candidates.filter { !$0.hasContent }.count
    let unscoredReturned = walk.ids.filter { id in
        guard let index = oracle.outcomeIndex[id] else { return false }
        return plans[index].score == nil
    }.count

    let probeZeroOK = profile == "dense" ? true : oracle.zeroContent > 0
    let probeDetail = "zero_content=\(oracle.zeroContent) text_only=\(oracle.textOnly) " +
        "card_only=\(oracle.cardOnly) text_and_card=\(oracle.textAndCard) " +
        "unscored_with_content=\(oracle.unscoredWithContent)"
        + (profile == "dense" ? " (zero_content is n/a for dense: every indexed row has a card)" : "")

    let checks: [(name: String, ok: Bool, detail: String)] = [
        (
            "page_size_matches_production",
            pageSize == expectedPageSize,
            "Cleanup.pageSize=\(pageSize) expected=\(expectedPageSize)"
        ),
        (
            "counts_match_plan",
            countsOK,
            countsDetail
        ),
        (
            "filter_totals_match_plan",
            totalsOK,
            totalsDetail
        ),
        (
            "first_page_matches_plan",
            allPage.ok,
            "returned=\(allPage.returned)/\(allPage.expectedCount) " +
                "order=\(allPage.orderMismatches) fields=\(allPage.fieldMismatches) " +
                "foreign=\(allPage.foreignRows) cursor=\(allPage.cursorMismatches) " +
                "has_more_ok=\(allPage.hasMoreOK)"
        ),
        (
            "no_contentless_rows_in_all",
            contentlessReturned == 0,
            "rows=\(contentlessReturned)"
        ),
        (
            "full_walk_matches_plan_order",
            walkOK,
            "pages=\(walk.pages) rows=\(walk.ids.count) plan=\(oracle.allIDs.count) " +
                "order_ok=\(walkOrderOK) duplicates=\(walk.duplicateIDs) " +
                "cursor_errors=\(walk.cursorErrors) has_more_at_end=\(walk.hasMoreAtEnd)"
        ),
        (
            "filter_pages_match_plan",
            filterPagesOK,
            filterPagesDetail
        ),
        (
            "probe_classes_present",
            probeZeroOK,
            probeDetail
        ),
        (
            "unscored_rows_included",
            unscoredReturned == oracle.unscoredWithContent,
            "walk=\(unscoredReturned) plan=\(oracle.unscoredWithContent)"
        ),
        (
            "iterations_floor",
            iterations >= minimumIterations && pairSamples.count == iterations,
            "iterations=\(iterations) samples=\(pairSamples.count) floor=\(minimumIterations)"
        ),
    ]
    let oracleOK = checks.allSatisfy(\.ok)

    let countOK = allPage.returned == allPage.expectedCount
    let pageSizeOK = pageSize == expectedPageSize
    let latencyOK = p50 <= gateP50Ms && p95 <= gateP95Ms
    let gateOK = latencyOK && countOK && pageSizeOK && oracleOK
    let exitGated = profile == "realistic"
    let verdict = gateOK ? "PASS" : "FAIL"

    let gatedPageDetail = "first_page: 200-row page of VaultDatabase.cleanupPage(filter: .all, after: nil)"
    print("dataset: assets=\(totalAssets) indexed=\(realized.indexed) pending=\(realized.pending) failed=0 lines=\(realized.lines)")
    print("profile: \(profile)\(exitGated ? "" : " (diagnostic only, never gates the exit status)")")
    print("mix: text=\(realized.withText) cards=\(realized.withCard) card_body=\(realized.cardBody) card_fields=\(realized.cardFields) unscored=\(realized.unscored)")
    print("decisions: discard=\(realized.discard) keep=\(realized.keep) review=\(realized.review) undecided=\(realized.undecided) (indexed rows only)")
    print("counts: indexed=\(lastCounts.indexed) ready=\(lastCounts.ready) saved_cards=\(lastCounts.savedCards) not_useful=\(lastCounts.notUseful) in_card=\(lastCounts.inCard) kept=\(lastCounts.kept) no_content=\(lastCounts.noContent)")
    print("eligible: total=\(oracle.allIDs.count) text_only=\(oracle.textOnly) card_only=\(oracle.cardOnly) both=\(oracle.textAndCard) not_useful=\(oracle.notUsefulIDs.count) in_card=\(oracle.inCardIDs.count) no_content=\(oracle.noContentIDs.count)")
    print("candidates: page_size=\(pageSize) gated_filter=\(gatingFilter.rawValue) returned=\(lastPage.candidates.count) has_more=\(lastPage.hasMore)")
    print(gatedPageDetail)
    for check in checks {
        print("oracle[\(check.name)]: \(check.ok ? "PASS" : "FAIL") (\(check.detail))")
    }
    print(String(format: "build: %.1f ms", buildMs))
    print(String(format: "first_call: %.3f ms (single sample, cold prepare, no percentile)", cold.ms))
    print(String(format: "full_walk: %.1f ms (single sample, %d pages, no percentile)", walk.ms, walk.pages))
    print(String(format: "components (p50/p95): counts %.3f/%.3f ms, page %.3f/%.3f ms",
                 nearestRank(countsSorted, 0.50), nearestRank(countsSorted, 0.95),
                 nearestRank(pageSorted, 0.50), nearestRank(pageSorted, 0.95)))
    print(String(format: "method: %d warm-up + %d measured first-page pairs (counts + page, UI shape); nearest-rank p50/p95/p99",
                 warmupIterations, iterations))
    print(String(format: "p50_ms: %.3f", p50))
    print(String(format: "p95_ms: %.3f", p95))
    print(String(format: "p99_ms: %.3f", p99))
    print(String(format: "max_ms: %.3f", maxSample))
    print(String(format: "mean_ms: %.3f", mean))
    print(String(format: "gate: p50 <= %.0f ms, p95 <= %.0f ms, first page == min(page_size, plan_eligible), page_size == %d",
                 gateP50Ms, gateP95Ms, expectedPageSize))
    print("count_matches_plan: \(countOK)")
    print("page_size_matches_production: \(pageSizeOK)")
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
            "wave": "R1",
            "measured_path": "VaultDatabase.cleanupCounts + VaultDatabase.cleanupPage(.all, pageSize)",
            "profile": profile,
            "exit_gated": exitGated,
            "filter": gatingFilter.rawValue,
            "page_size": pageSize,
            "expected_page_size": expectedPageSize,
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
            "counts": [
                "indexed": lastCounts.indexed,
                "ready": lastCounts.ready,
                "saved_cards": lastCounts.savedCards,
                "not_useful": lastCounts.notUseful,
                "not_useful_cards": lastCounts.notUsefulCards,
                "in_card": lastCounts.inCard,
                "in_card_kept": lastCounts.inCardKept,
                "kept": lastCounts.kept,
                "no_content": lastCounts.noContent,
            ],
            "plan_counts": [
                "indexed": expectedCounts.indexed,
                "ready": expectedCounts.ready,
                "saved_cards": expectedCounts.savedCards,
                "not_useful": expectedCounts.notUseful,
                "not_useful_cards": expectedCounts.notUsefulCards,
                "in_card": expectedCounts.inCard,
                "in_card_kept": expectedCounts.inCardKept,
                "kept": expectedCounts.kept,
                "no_content": expectedCounts.noContent,
            ],
            "eligible": [
                "all": oracle.allIDs.count,
                "text_only": oracle.textOnly,
                "card_only": oracle.cardOnly,
                "both": oracle.textAndCard,
                "not_useful": oracle.notUsefulIDs.count,
                "in_card": oracle.inCardIDs.count,
                "no_content": oracle.noContentIDs.count,
                "unscored_with_content": oracle.unscoredWithContent,
            ],
            "returned": lastPage.candidates.count,
            "expected_returned": allPage.expectedCount,
            "count_matches_plan": countOK,
            "page_size_matches_production": pageSizeOK,
            "walk": [
                "pages": walk.pages,
                "rows": walk.ids.count,
                "plan_rows": oracle.allIDs.count,
                "order_ok": walkOrderOK,
                "duplicates": walk.duplicateIDs,
                "cursor_errors": walk.cursorErrors,
                "has_more_at_end": walk.hasMoreAtEnd,
                "walk_ms": walk.ms,
            ],
            "oracle": [
                "checks": Dictionary(uniqueKeysWithValues: checks.map { ($0.name, $0.ok) }),
                "passed": oracleOK,
                "probe_classes": [
                    "zero_content": oracle.zeroContent,
                    "text_only": oracle.textOnly,
                    "card_only": oracle.cardOnly,
                    "text_and_card": oracle.textAndCard,
                    "unscored_with_content": oracle.unscoredWithContent,
                ],
            ],
            "warmup": warmupIterations,
            "minimum_iterations": minimumIterations,
            "iterations": iterations,
            "build_ms": buildMs,
            "first_call_ms": cold.ms,
            "components_ms": [
                "counts_p50": nearestRank(countsSorted, 0.50),
                "counts_p95": nearestRank(countsSorted, 0.95),
                "page_p50": nearestRank(pageSorted, 0.50),
                "page_p95": nearestRank(pageSorted, 0.95),
            ],
            "p50_ms": p50,
            "p95_ms": p95,
            "p99_ms": p99,
            "max_ms": maxSample,
            "mean_ms": mean,
            "gate_p50_ms": gateP50Ms,
            "gate_p95_ms": gateP95Ms,
            "budget_owner": "Atlas (2026-12-14, pre-device)",
            "verdict": verdict
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: jsonPath))
        print("json: \(jsonPath)")
    }

    // Only the realistic profile gates the exit status. Dense is a diagnostic
    // upper bound and must never fail a run.
    if exitGated && !gateOK { exit(1) }
}

do {
    try await run()
} catch {
    fputs("error: \(error)\n", stderr)
    exit(1)
}
