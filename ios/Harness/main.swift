import Foundation
import SQLite3

// Stage B1 data-layer harness. Runs on macOS against the app's Data sources only
// (no PhotoKit, Vision, SwiftUI). Every fixture is synthetic; output is aggregate
// pass/fail counts plus closed-vocabulary reason names and scores only.
//
// 2026-12-14 (product-owner amendment to C-DEL-2): the per-item "I reviewed
// this" acknowledgement and its retention/clearing helpers were retired. T1
// still shows every selected screenshot's text and saved cards, and Delete is
// gated only on a non-empty, reviewable batch; the acknowledgement checks were
// replaced with `CleanupBatch.isReviewable` gate checks.

var passed = 0
var failures: [String] = []

func check(_ name: String, _ condition: @autoclosure () -> Bool) {
    if condition() {
        passed += 1
    } else {
        failures.append(name)
    }
}

func checkEqual<T: Equatable>(_ name: String, _ actual: T, _ expected: T) {
    check(name, actual == expected)
}

func checkClose(_ name: String, _ actual: Double, _ expected: Double) {
    check(name, abs(actual - expected) <= 1e-9)
}

let tempDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("stageb1-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempDirectory) }
let databaseURL = tempDirectory.appendingPathComponent("harness.sqlite")

let assetA = "synthetic-asset-a"
let assetB = "synthetic-asset-b"
let createdA = Date(timeIntervalSince1970: 1_767_369_600) // synthetic fixed date
let createdB = Date(timeIntervalSince1970: 1_767_455_999)

func register(_ database: VaultDatabase, id: String, created: Date) throws {
    try database.register([
        AssetMeta(
            id: id,
            filename: "synthetic-\(id).png",
            createdAt: created,
            pixelWidth: 1170,
            pixelHeight: 2532
        )
    ])
}

do {
    let database = try VaultDatabase(url: databaseURL)
    try register(database, id: assetA, created: createdA)
    try register(database, id: assetB, created: createdB)
    try database.markIndexed(
        assetA, sourceGuess: "duolingo", sourceConfidence: 0.9,
        usefulnessScore: 0.8, usefulnessReason: "dense text"
    )
    try database.markIndexed(
        assetB, sourceGuess: "chat", sourceConfidence: 0.6,
        usefulnessScore: 0.4, usefulnessReason: "mixed signals"
    )

    // MARK: Source-app bands (Sentinel C-SRC-2)

    checkEqual("band 0.80 likely", SourceAppBand.band(for: 0.80), .likely)
    checkEqual("band 0.95 likely", SourceAppBand.band(for: 0.95), .likely)
    checkEqual("band 0.79 maybe", SourceAppBand.band(for: 0.79), .maybe)
    checkEqual("band 0.50 maybe", SourceAppBand.band(for: 0.50), .maybe)
    checkEqual("band 0.49 none", SourceAppBand.band(for: 0.49), .none)
    checkEqual("band nil none", SourceAppBand.band(for: nil), .none)
    checkEqual(
        "unknown guess hides label",
        SourceAppLabel.effective(guess: "unknown", confidence: 0.3, override: nil),
        .none
    )

    // MARK: Correction category scope caption (Nova §8 ruling)

    checkEqual(
        "scope Duolingo name",
        SourceAppDisplay.categoryName(forGuess: "duolingo"), "Duolingo"
    )
    checkEqual(
        "scope Receipts name",
        SourceAppDisplay.categoryName(forGuess: "receipt"), "Receipts"
    )
    checkEqual(
        "scope Messages name",
        SourceAppDisplay.categoryName(forGuess: "chat"), "Messages"
    )
    checkEqual(
        "scope Settings name",
        SourceAppDisplay.categoryName(forGuess: "settings"), "Settings"
    )
    checkEqual(
        "scope Articles name",
        SourceAppDisplay.categoryName(forGuess: "article"), "Articles"
    )
    check(
        "scope unknown has no category",
        SourceAppDisplay.categoryName(forGuess: "unknown") == nil
    )
    check("scope empty has no category", SourceAppDisplay.categoryName(forGuess: "") == nil)
    check("scope nil has no category", SourceAppDisplay.categoryName(forGuess: nil) == nil)
    checkEqual(
        "scope trims input",
        SourceAppDisplay.categoryName(forGuess: "  receipt "), "Receipts"
    )
    checkEqual(
        "scope caption exact",
        SourceAppDisplay.categoryScopeSentence(category: "Receipts"),
        "Your choice applies to all Receipts screenshots, not just this one."
    )
    checkEqual(
        "scope clears caption exact",
        SourceAppDisplay.categoryScopeClearsSentence(category: "Messages"),
        "Use the guess also clears your choice for all Messages screenshots."
    )
    let chatScope = SourceAppDisplay.categoryScopeSentence(
        category: SourceAppDisplay.categoryName(forGuess: "chat") ?? ""
    )
    check("scope uses display name", chatScope.contains("all Messages screenshots"))
    check("scope avoids internal key", !chatScope.lowercased().contains("chat"))

    // MARK: Source correction survives re-index and retry (C-ENTITY-2/C-SRC-3)

    var label = try database.sourceLabel(assetID: assetA)
    checkEqual("guess label", label.app, "Duolingo")
    checkEqual("guess band", label.band, .likely)
    check("guess not corrected", !label.corrected)

    try database.setSourceOverride(assetA, label: "  SyntheticApp  ")
    label = try database.sourceLabel(assetID: assetA)
    checkEqual("override label", label.app, "SyntheticApp")
    checkEqual("override band", label.band, .none)
    check("override corrected", label.corrected)

    // Re-index with a different heuristic guess must not clobber the correction.
    try database.markIndexed(
        assetA, sourceGuess: "article", sourceConfidence: 0.9,
        usefulnessScore: 0.7, usefulnessReason: "dense text"
    )
    label = try database.sourceLabel(assetID: assetA)
    checkEqual("override survives markIndexed", label.app, "SyntheticApp")
    check("override still corrected", label.corrected)

    // Retry clears OCR/guess but must keep the correction.
    try database.resetForRetry(assetA)
    label = try database.sourceLabel(assetID: assetA)
    checkEqual("override survives resetForRetry", label.app, "SyntheticApp")
    check("override corrected after retry", label.corrected)

    try database.markIndexed(
        assetA, sourceGuess: "receipt", sourceConfidence: 0.7,
        usefulnessScore: 0.6, usefulnessReason: "mixed signals"
    )
    label = try database.sourceLabel(assetID: assetA)
    checkEqual("override survives re-index after retry", label.app, "SyntheticApp")

    try database.clearSourceOverride(assetA)
    label = try database.sourceLabel(assetID: assetA)
    checkEqual("cleared override falls back to guess", label.app, "Receipts")
    checkEqual("cleared override band", label.band, .maybe)
    check("cleared override not corrected", !label.corrected)

    // MARK: Review decisions (label only, never deletion)

    try database.setDecision(.keep, forAsset: assetA)
    let decisionKeep = try database.decision(forAsset: assetA)
    check("decision keep", decisionKeep == .keep)

    try database.markIndexed(assetA, sourceGuess: "receipt", sourceConfidence: 0.7)
    let decisionAfterIndex = try database.decision(forAsset: assetA)
    check("decision survives markIndexed", decisionAfterIndex == .keep)

    try database.resetForRetry(assetA)
    let decisionAfterRetry = try database.decision(forAsset: assetA)
    check("decision survives resetForRetry", decisionAfterRetry == .keep)
    try database.markIndexed(assetA, sourceGuess: "receipt", sourceConfidence: 0.7)

    try database.setDecision(.review, forAsset: assetA)
    let decisionUpserted = try database.decision(forAsset: assetA)
    check("decision upsert", decisionUpserted == .review)

    try database.setDecision(.discard, forAsset: assetB)
    let counts = try database.decisionCounts()
    checkEqual("counts discard", counts.discard, 1)
    checkEqual("counts review", counts.review, 1)
    checkEqual("counts undecided", counts.undecided, 0)
    checkEqual("counts indexed", counts.indexed, 2)

    // MARK: Cards (schema, validation, CRUD)

    let note = try database.createCard(
        assetID: assetA,
        kind: .note,
        title: "  Synthetic title  ",
        body: "  First line\n\n\n\nSecond line  "
    )
    checkEqual("note body normalised", note.body, "First line\n\nSecond line")
    checkEqual("note title trimmed", note.title, "Synthetic title")
    check("note has no fields", note.fields.isEmpty)
    check("note source date", note.sourceDate == createdA)
    checkEqual("note asset", note.assetID, assetA)

    let quote = try database.createCard(
        assetID: assetA,
        kind: .quote,
        body: "A synthetic quoted line.",
        fields: ["attribution": "Synthetic Author", "note": "  "]
    )
    check("quote attribution stored", quote.fields["attribution"] == "Synthetic Author")
    check("quote empty optional dropped", quote.fields["note"] == nil)

    let link = try database.createCard(
        assetID: assetA,
        kind: .link,
        fields: ["url": "example.com/synthetic"]
    )
    check("link url gains scheme", link.fields["url"] == "https://example.com/synthetic")

    do {
        _ = try database.createCard(assetID: assetA, kind: .link, fields: ["url": "ftp://example.com"])
        check("link rejects non-http", false)
    } catch CardError.invalidURL {
        check("link rejects non-http", true)
    }

    do {
        _ = try database.createCard(assetID: assetA, kind: .link)
        check("link requires url", false)
    } catch CardError.missingRequiredFields {
        check("link requires url", true)
    }

    do {
        _ = try database.createCard(assetID: assetA, kind: .note, body: "   ")
        check("note requires body", false)
    } catch CardError.missingRequiredFields {
        check("note requires body", true)
    }

    do {
        _ = try database.createCard(
            assetID: assetA, kind: .note, body: "x", fields: ["phone": "synthetic"]
        )
        check("note rejects unallowed field", false)
    } catch CardError.unallowedField {
        check("note rejects unallowed field", true)
    }

    do {
        _ = try database.createCard(assetID: assetA, kind: .receipt, fields: ["currency": "USD"])
        check("receipt requires one of merchant/total/tracking", false)
    } catch CardError.missingRequiredFields {
        check("receipt requires one of merchant/total/tracking", true)
    }

    let receipt = try database.createCard(
        assetID: assetA,
        kind: .receipt,
        fields: ["merchant": "Synthetic Merchant", "total": "12.34", "currency": "USD"]
    )
    check("receipt merchant", receipt.fields["merchant"] == "Synthetic Merchant")

    do {
        _ = try database.createCard(
            assetID: assetA, kind: .translation, fields: ["sourceText": "synthetic only"]
        )
        check("translation requires both texts", false)
    } catch CardError.missingRequiredFields {
        check("translation requires both texts", true)
    }

    let translation = try database.createCard(
        assetID: assetA,
        kind: .translation,
        fields: ["sourceText": "synthetic source", "translation": "synthetic target"]
    )
    check("translation target stored", translation.fields["translation"] == "synthetic target")

    let assetCards = try database.cards(assetID: assetA)
    checkEqual("cards by asset count", assetCards.count, 5)
    check("cards newest first", assetCards.first?.id == translation.id)
    checkEqual("cards for other asset", try database.cards(assetID: assetB).count, 0)
    checkEqual("recent cards", try database.recentCards(limit: 10).count, 5)

    let updated = try database.updateCard(
        id: note.id,
        title: "Synthetic title",
        body: "Edited synthetic body",
        fields: [:]
    )
    checkEqual("card update body", updated.body, "Edited synthetic body")
    checkEqual("card update keeps created", updated.createdAt, note.createdAt)
    checkEqual("card update keeps source", updated.sourceDate, note.sourceDate)
    checkEqual("card update keeps kind", updated.kind, .note)
    check("card update moves updatedAt", updated.updatedAt >= note.updatedAt)

    do {
        _ = try database.updateCard(id: note.id, title: nil, body: "", fields: [:])
        check("card update validates", false)
    } catch CardError.missingRequiredFields {
        check("card update validates", true)
    }

    // MARK: C1 per-app precedence and card snapshots (Sentinel Ruling 2)

    checkEqual(
        "C1 precedence per-app over override",
        SourceAppLabel.effective(
            guess: "receipt", confidence: 0.7,
            override: "Synthetic Override", appRule: "Synthetic Rule"
        ),
        SourceAppLabel(app: "Synthetic Rule", band: .none, corrected: true, scope: .perApp)
    )
    checkEqual(
        "C1 precedence override over heuristic",
        SourceAppLabel.effective(
            guess: "receipt", confidence: 0.9, override: "Synthetic Override"
        ),
        SourceAppLabel(
            app: "Synthetic Override", band: .none, corrected: true, scope: .perAsset
        )
    )
    checkEqual(
        "C1 heuristic carries display name and band",
        SourceAppLabel.effective(guess: "receipt", confidence: 0.9, override: nil),
        SourceAppLabel(app: "Receipts", band: .likely, corrected: false, scope: .heuristic)
    )
    checkEqual("C1 unknown cannot seed rule", SourceAppLabel.ruleKey(forGuess: "unknown"), nil)
    checkEqual("C1 blank cannot seed rule", SourceAppLabel.ruleKey(forGuess: "  "), nil)
    checkEqual("C1 rule key normalises", SourceAppLabel.ruleKey(forGuess: " Receipt "), "receipt")

    let noteSnapshot = try database.card(id: note.id)?.sourceApp
    checkEqual("C1 card snapshots heuristic label", noteSnapshot?.label, "Receipts")
    checkEqual("C1 card snapshots heuristic scope", noteSnapshot?.scope, .heuristic)
    check("C1 card snapshot not corrected", noteSnapshot?.corrected == false)

    do {
        try database.setAppRule(guess: "unknown", label: "Synthetic Rule")
        check("C1 rule rejects unknown", false)
    } catch {
        check("C1 rule rejects unknown", true)
    }

    try database.setAppRule(guess: "receipt", label: "  Synthetic Receipts  ")
    checkEqual("C1 app rule trims label", try database.appRule(guess: "receipt"), "Synthetic Receipts")
    let perAppLabel = try database.sourceLabel(assetID: assetA)
    checkEqual("C1 app rule wins in DB", perAppLabel.app, "Synthetic Receipts")
    checkEqual("C1 app rule scope", perAppLabel.scope, .perApp)
    check("C1 app rule corrected", perAppLabel.corrected)
    check("C1 app rule has no band", perAppLabel.band == .none)

    try database.setSourceOverride(assetA, label: "Synthetic Override")
    checkEqual(
        "C1 app rule beats override in DB",
        try database.sourceLabel(assetID: assetA).app,
        "Synthetic Receipts"
    )
    checkEqual(
        "C1 saved card not rewritten by rule change",
        try database.card(id: note.id)?.sourceApp?.label,
        "Receipts"
    )

    let resnap = try database.updateCardSourceApp(id: note.id)
    checkEqual("C1 update snapshot label", resnap.sourceApp?.label, "Synthetic Receipts")
    checkEqual("C1 update snapshot scope", resnap.sourceApp?.scope, .perApp)

    try database.clearAppRule(guess: "receipt")
    let overrideLabel = try database.sourceLabel(assetID: assetA)
    checkEqual("C1 cleared rule falls back to override", overrideLabel.app, "Synthetic Override")
    checkEqual("C1 cleared rule scope", overrideLabel.scope, .perAsset)
    let overrideSnap = try database.updateCardSourceApp(id: note.id)
    checkEqual("C1 update snapshot override", overrideSnap.sourceApp?.label, "Synthetic Override")

    try database.clearSourceOverride(assetA)
    let heuristicLabel = try database.sourceLabel(assetID: assetA)
    checkEqual("C1 cleared override falls back to heuristic", heuristicLabel.app, "Receipts")
    checkEqual("C1 heuristic scope restored", heuristicLabel.scope, .heuristic)
    _ = try database.updateCardSourceApp(id: note.id)

    // MARK: C1 review queue read and pure ordering

    let reviewRows = try database.reviewRows()
    checkEqual("C1 review rows count", reviewRows.count, 2)
    checkEqual(
        "C1 review row decision",
        reviewRows.first(where: { $0.assetID == assetA })?.decision,
        .review
    )
    checkEqual(
        "C1 review row band",
        reviewRows.first(where: { $0.assetID == assetB })?.band,
        .look
    )
    check("C1 review rows keep stored reasons", reviewRows.contains { $0.reason == "mixed signals" })

    func syntheticRow(_ id: String, _ score: Double?, _ date: Date?) -> ReviewRow {
        ReviewRow(
            assetID: id, createdAt: date, score: score, reason: nil,
            decision: nil, sourceApp: .none
        )
    }

    let d1 = Date(timeIntervalSince1970: 1_700_000_001)
    let d2 = Date(timeIntervalSince1970: 1_700_000_002)
    let d3 = Date(timeIntervalSince1970: 1_700_000_003)
    let d5 = Date(timeIntervalSince1970: 1_700_000_005)
    let unsortedRows = [
        syntheticRow("r-discard", 0.2, d5),
        syntheticRow("r-likely-old", 0.9, d1),
        syntheticRow("r-likely-new", 0.8, d3),
        syntheticRow("r-unscored", nil, nil),
        syntheticRow("r-look", 0.5, d2),
    ]
    let suggestedOrder = ReviewSorting.sorted(unsortedRows, by: .suggested)
        .map { $0.assetID }
    checkEqual(
        "C1 sort suggested",
        suggestedOrder,
        ["r-likely-old", "r-likely-new", "r-look", "r-discard", "r-unscored"]
    )
    let newestOrder = ReviewSorting.sorted(unsortedRows, by: .newest).map { $0.assetID }
    checkEqual(
        "C1 sort newest",
        newestOrder,
        ["r-discard", "r-likely-new", "r-look", "r-likely-old", "r-unscored"]
    )
    let oldestOrder = ReviewSorting.sorted(unsortedRows, by: .oldest).map { $0.assetID }
    checkEqual(
        "C1 sort oldest",
        oldestOrder,
        ["r-likely-old", "r-look", "r-likely-new", "r-discard", "r-unscored"]
    )
    let candidates = unsortedRows.map(\.cleanupCandidate)
    checkEqual(
        "Grid sort oldest keeps undated tiles first",
        ReviewChipFiltering.ordered(candidates, sort: .oldest).map(\.assetID),
        ["r-unscored", "r-likely-old", "r-look", "r-likely-new", "r-discard"]
    )
    checkEqual(
        "Grid sort suggested matches review ranking",
        ReviewChipFiltering.ordered(candidates, sort: .suggested).map(\.assetID),
        suggestedOrder
    )
    let tied = [syntheticRow("b", nil, d1), syntheticRow("a", nil, d1)]
    checkEqual(
        "Grid sort breaks ties by identifier",
        ReviewChipFiltering.ordered(tied.map(\.cleanupCandidate), sort: .newest).map(\.assetID),
        ["a", "b"]
    )
    checkEqual(
        "C1 band mapping uses scorer thresholds",
        [0.75, 0.74, 0.36, 0.35, 0.34].map { ReviewBand.from(score: $0) },
        [.likely, .look, .look, .notUseful, .notUseful]
    )
    check("C1 unscored has no band", ReviewBand.from(score: nil) == nil)

    let decidedRow = unsortedRows[0].with(decision: .keep)
    checkEqual("C1 decision is a label only", decidedRow.decision, .keep)
    checkEqual("C1 decision keeps identity", decidedRow.assetID, "r-discard")
    checkEqual("C1 decision keeps score", decidedRow.score, 0.2)
    checkEqual("C1 decision keeps date", decidedRow.createdAt, d5)
    checkEqual(
        "C1 reason sentence stays closed-vocabulary",
        ReviewCopy.reasonSentence("looks like a status bar"),
        "Looks like the status bar."
    )
    check(
        "C1 reason sentence degrades safely",
        !ReviewCopy.reasonSentence("synthetic raw text 123").contains("123")
    )
    checkEqual(
        "C1 batch copy is label-only",
        ReviewCopy.batchQuestion(.discard, count: 12),
        "Mark 12 as not useful? This only changes their label. Nothing is deleted."
    )

    // MARK: Relaunch persistence

    let reopened = try VaultDatabase(url: databaseURL)
    let decisionReopened = try reopened.decision(forAsset: assetA)
    check("decision persists across relaunch", decisionReopened == .review)
    let reopenedLabel = try reopened.sourceLabel(assetID: assetA)
    check("override persists across relaunch", reopenedLabel.app == "Receipts")
    checkEqual("cards persist across relaunch", try reopened.recentCards(limit: 10).count, 5)
    let reopenedLink = try reopened.card(id: link.id)
    check("card read by id", reopenedLink?.fields["url"] == "https://example.com/synthetic")

    // MARK: Card delete is card-only

    try reopened.deleteCard(id: quote.id)
    let deletedCard = try reopened.card(id: quote.id)
    check("card delete removes card", deletedCard == nil)
    checkEqual("card delete keeps screenshots", Int(try reopened.stats().total), 2)
    let decisionAfterDelete = try reopened.decision(forAsset: assetA)
    check("card delete keeps decision", decisionAfterDelete == .review)
    checkEqual("card delete keeps other cards", try reopened.recentCards(limit: 10).count, 4)

    // MARK: DEBUG full reindex keeps cards, clears decisions/overrides/rules

    try reopened.setAppRule(guess: "chat", label: "Synthetic Chat")
    checkEqual("C1 app rule persists across relaunch", try reopened.appRule(guess: "chat"), "Synthetic Chat")
    try reopened.resetIndex()
    let clearedDecision = try reopened.decision(forAsset: assetA)
    check("resetIndex clears decision", clearedDecision == nil)
    checkEqual("resetIndex clears override", try reopened.sourceLabel(assetID: assetA), .none)
    checkEqual("resetIndex clears app rules", try reopened.appRule(guess: "chat"), nil)
    checkEqual("resetIndex keeps cards", try reopened.recentCards(limit: 10).count, 4)
} catch {
    failures.append("unexpected error: \(type(of: error))")
}

// MARK: Usefulness scorer parity with benchmarks/usefulness/usefulness.py v1

struct ScorerFixture {
    let name: String
    let inputs: [UsefulnessInput]
    let kinds: Set<EntityKind>
    let score: Double
    let verdict: UsefulnessVerdict
    let reasons: [String]
}

func textInputs(_ texts: [String]) -> [UsefulnessInput] {
    texts.map { UsefulnessInput(text: $0, box: nil) }
}

var denseTexts: [String] = []
var denseInputs: [UsefulnessInput] = []
for index in 0..<16 {
    let text = String(format: "The quick brown fox jumps over the lazy dog %02d", index)
    denseTexts.append(text)
    denseInputs.append(
        UsefulnessInput(
            text: text,
            box: UsefulnessBox(
                x: 0.05,
                y: 0.04 + Double(index) * 0.055,
                width: 0.9,
                height: 0.045
            )
        )
    )
}

let fixtures: [ScorerFixture] = [
    ScorerFixture(
        name: "empty", inputs: [], kinds: [], score: 0.0, verdict: .discard,
        reasons: ["very little text"]
    ),
    ScorerFixture(
        name: "dense-latin", inputs: denseInputs, kinds: [], score: 0.9, verdict: .keep,
        reasons: ["dense text", "multi-line content"]
    ),
    ScorerFixture(
        name: "short-lines", inputs: textInputs(["ok", "no", "hi"]), kinds: [],
        score: 0.324, verdict: .discard,
        reasons: ["very little text", "short lines only", "low text coverage"]
    ),
    ScorerFixture(
        name: "status-bar",
        inputs: textInputs([
            "9:41", "5G", "100%", "Battery", "Charging", "Wi-Fi",
            "Lorem ipsum dolor sit amet", "Consectetur adipiscing elit",
            "Sed do eiusmod tempor", "Incididunt ut labore",
            "Et dolore magna aliqua", "Ut enim ad minim veniam",
        ]),
        kinds: [], score: 0.44, verdict: .review,
        reasons: ["looks like a status bar"]
    ),
    ScorerFixture(
        name: "keyboard-overlay",
        inputs: textInputs([
            "q", "w", "e", "r", "t", "y", "a", "s", "d", "f", "space", "return", "Hi",
        ]),
        kinds: [], score: 0.3147, verdict: .discard,
        reasons: ["short lines only", "low text coverage", "keyboard overlay with little content"]
    ),
    ScorerFixture(
        name: "entities",
        inputs: textInputs([
            "Visit https://example.com/offer now",
            "Write to team@example.com",
            "Call +1 415 555 0134",
            "Ordered on Jan 5 2026",
            "$42.50 total",
        ]),
        kinds: [.link, .email, .phone, .date, .amount],
        score: 0.6581, verdict: .review,
        reasons: [
            "low text coverage", "multi-line content",
            "contains a link", "contains an email address",
        ]
    ),
    ScorerFixture(
        name: "repetition",
        inputs: textInputs(Array(repeating: "Continue", count: 8) + ["Select language", "Get started"]),
        kinds: [], score: 0.3589, verdict: .review,
        reasons: ["low text coverage", "mostly repeated lines", "one line dominates"]
    ),
    ScorerFixture(
        name: "settings-list",
        inputs: textInputs([
            "Settings", "General", "Privacy & Security", "Bluetooth", "Wi-Fi",
            "Display & Brightness", "Battery", "About", "Software Update", "Keyboard",
        ]),
        kinds: [], score: 0.3665, verdict: .review,
        reasons: ["low text coverage", "looks like a status bar", "settings-style list"]
    ),
]

for fixture in fixtures {
    let assessment = UsefulnessScorer.assess(lines: fixture.inputs, entityKinds: fixture.kinds)
    checkClose("parity \(fixture.name) score", assessment.score, fixture.score)
    checkEqual("parity \(fixture.name) verdict", assessment.verdict, fixture.verdict)
    checkEqual("parity \(fixture.name) reasons", assessment.reasons, fixture.reasons)
    check(
        "parity \(fixture.name) vocabulary",
        assessment.reasons.allSatisfy { UsefulnessScorer.reasonVocabulary.contains($0) }
    )
    check(
        "parity \(fixture.name) no text leak",
        assessment.reasons.allSatisfy { reason in
            !reason.contains("@") && !reason.contains(where: { $0.isNumber })
        }
    )
    check(
        "parity \(fixture.name) primary reason",
        assessment.primaryReason == assessment.reasons.first
    )
}

// CJK weighting parity: three CJK glyphs count as six effective characters.
check("cjk effective length", UsefulnessScorer.effectiveLength("翻訳画") == 6)
check("latin effective length", UsefulnessScorer.effectiveLength("ab c") == 3)

// MARK: Export (X0) — pure formatter, synthetic fixtures only
// C-EXPORT-4/7: assertions inspect keys, sizes, and escaped output; no value
// from a real card is ever printed, and no file is written by this harness.

let exportTimeZone = TimeZone(secondsFromGMT: 0)!
// Fixed UTC fixtures: export day, screenshot day, created, updated.
let exportNow = Date(timeIntervalSince1970: 1_797_120_000) // 2026-12-13T00:00:00Z
let exportSourceDay = Date(timeIntervalSince1970: 1_796_256_000) // 2026-12-03T00:00:00Z
let exportCreated = Date(timeIntervalSince1970: 1_796_288_400) // 2026-12-03T09:00:00Z
let exportUpdated = Date(timeIntervalSince1970: 1_797_033_600) // 2026-12-12T00:00:00Z

func makeExportContent(
    kind: CardKind = .receipt,
    title: String? = "Synthetic receipt",
    body: String = "First paragraph.\n\n\nSecond paragraph.",
    fields: [String: String] = ["merchant": "Example Merchant", "total": "12.34", "note": "  "],
    sourceDate: Date? = exportSourceDay,
    sourceApp: CardSourceApp? = CardSourceApp(
        label: "Duolingo", band: .likely, corrected: false, scope: .heuristic
    ),
    createdAt: Date = exportCreated,
    updatedAt: Date = exportUpdated
) -> CardExportContent {
    CardExportContent(
        kind: kind,
        title: title,
        body: body,
        fields: fields,
        sourceDate: sourceDate,
        sourceApp: sourceApp,
        createdAt: createdAt,
        updatedAt: updatedAt
    )
}

do {
    let content = makeExportContent()
    let markdown = try CardExport.document(
        for: content, format: .markdown, exportedAt: exportNow, timeZone: exportTimeZone
    )
    let json = try CardExport.document(
        for: content, format: .json, exportedAt: exportNow, timeZone: exportTimeZone
    )

    // Filename: export date, not the card's date or text (spec §10).
    checkEqual("export md filename", markdown.filename, "screenshot-vault-card-2026-12-13.md")
    checkEqual("export json filename", json.filename, "screenshot-vault-card-2026-12-13.json")
    check(
        "export filename uses export date",
        !markdown.filename.contains("2026-12-03")
    )
    check(
        "export filename has no card text",
        !markdown.filename.lowercased().contains("synthetic")
    )

    // Markdown structure (spec §10.1).
    let md = markdown.text
    check("export md heading", md.hasPrefix("# Synthetic receipt\n"))
    check("export md captured day", md.contains("- Captured from a screenshot on 3 Dec 2026"))
    check("export md source app likely", md.contains("- Source app: Duolingo (likely)"))
    check("export md kind", md.contains("- Kind: Receipt or order"))
    check("export md timestamps", md.contains("- Created: 2026-12-03  ·  Updated: 2026-12-12"))
    check("export md fields heading", md.contains("\n## Fields\n"))
    check("export md field bullet", md.contains("- **Merchant:** Example Merchant"))
    check("export md omits empty field", !md.contains("**Note:**"))
    check("export md keeps paragraph break", md.contains("First paragraph.\n\nSecond paragraph."))
    check(
        "export md footer",
        md.contains(
            "Captured with Screenshot Vault on this iPhone. Exported by you on 13 Dec 2026."
        )
    )
    check("export md ends with newline", md.hasSuffix("\n"))
    // Body escaping: structural lines are escaped, list items are not (Nova §10.1).
    checkEqual(
        "export body escapes thematic break",
        CardExport.escapedBody("---\n===\n# head\n> quote\n``` fence"),
        "\\---\n\\===\n\\# head\n\\> quote\n\\``` fence"
    )
    checkEqual(
        "export body keeps list items",
        CardExport.escapedBody("- item\n1. item\nplain text"),
        "- item\n1. item\nplain text"
    )
    checkEqual("export byte caption one", CardExportDocument(format: .json, filename: "f", text: "x").byteCountText, "1 byte")
    checkEqual("export byte caption many", CardExportDocument(format: .json, filename: "f", text: "xy").byteCountText, "2 bytes")
    check("export md byte count", markdown.byteCount == md.utf8.count)
    check("export md preview three lines", markdown.previewLines.count == 3)
    check("export md preview skips blanks", markdown.previewLines.first == "# Synthetic receipt")

    // JSON structure (spec §10.2).
    let parsed = try JSONSerialization.jsonObject(with: Data(json.text.utf8))
        as? [String: Any]
    check("export json parses", parsed != nil)
    let root = parsed ?? [:]
    checkEqual("export json schema", root["schema"] as? String, "screenshot-vault.card/v1")
    checkEqual("export json kind", root["kind"] as? String, "receipt")
    checkEqual("export json title", root["title"] as? String, "Synthetic receipt")
    checkEqual(
        "export json body keeps breaks",
        root["body"] as? String, "First paragraph.\n\nSecond paragraph."
    )
    let jsonFields = root["fields"] as? [String: String] ?? [:]
    checkEqual("export json field count", jsonFields.count, 2)
    check("export json drops empty field", jsonFields["note"] == nil)
    let source = root["source"] as? [String: Any] ?? [:]
    checkEqual("export json capturedFrom", source["capturedFrom"] as? String, "screenshot")
    checkEqual("export json capturedDate", source["capturedDate"] as? String, "2026-12-03")
    let sourceApp = source["sourceApp"] as? [String: Any] ?? [:]
    checkEqual("export json confidence", sourceApp["confidence"] as? String, "likely")
    checkEqual("export json corrected", sourceApp["corrected"] as? Bool, false)
    checkEqual("export json createdAt", root["createdAt"] as? String, "2026-12-03T09:00:00Z")
    checkEqual("export json updatedAt", root["updatedAt"] as? String, "2026-12-12T00:00:00Z")
    checkEqual("export json exportedAt", root["exportedAt"] as? String, "2026-12-13T00:00:00Z")
    check("export json ends with newline", json.text.hasSuffix("\n"))
    check("export json byte count", json.byteCount == json.text.utf8.count)
    check("export json preview three lines", json.previewLines.count == 3)

    // Allowlist, not denylist (C-EXPORT-4). Forbidden keys are also named so a
    // regression reads clearly.
    let allowedTop: Set<String> = [
        "schema", "kind", "title", "body", "fields", "source",
        "createdAt", "updatedAt", "exportedAt",
    ]
    check("export json top keys allowlisted", Set(root.keys).isSubset(of: allowedTop))
    let allowedSource: Set<String> = ["capturedFrom", "capturedDate", "sourceApp"]
    check("export json source keys allowlisted", Set(source.keys).isSubset(of: allowedSource))
    let allowedSourceApp: Set<String> = ["label", "confidence", "corrected"]
    check(
        "export json sourceApp keys allowlisted",
        Set(sourceApp.keys).isSubset(of: allowedSourceApp)
    )
    check(
        "export json field keys allowlisted",
        Set(jsonFields.keys).isSubset(of: Set(CardFields.order))
    )
    var allKeys: Set<String> = Set(root.keys)
    allKeys.formUnion(source.keys)
    allKeys.formUnion(sourceApp.keys)
    allKeys.formUnion(jsonFields.keys)
    let forbiddenKeys: Set<String> = [
        "id", "asset_id", "assetID", "path", "filename", "score", "bbox",
        "boundingBox", "localIdentifier", "ocrLine", "lineIndex",
    ]
    check("export json no forbidden keys", allKeys.isDisjoint(with: forbiddenKeys))

    // A corrected label is not a guess: confidence "none" + corrected true.
    let corrected = makeExportContent(
        sourceApp: CardSourceApp(label: "Messages", band: .none, corrected: true, scope: .perApp)
    )
    let correctedMD = CardExport.markdown(
        for: corrected, exportedAt: exportNow, timeZone: exportTimeZone
    )
    let correctedJSON = try CardExport.json(
        for: corrected, exportedAt: exportNow, timeZone: exportTimeZone
    )
    check("export md corrected label", correctedMD.contains("- Source app: Messages (set by you)"))
    let correctedParsed = try JSONSerialization.jsonObject(
        with: Data(correctedJSON.utf8)
    ) as? [String: Any]
    let correctedSource = correctedParsed?["source"] as? [String: Any]
    let correctedApp = correctedSource?["sourceApp"] as? [String: Any]
    checkEqual("export json corrected confidence", correctedApp?["confidence"] as? String, "none")
    checkEqual("export json corrected flag", correctedApp?["corrected"] as? Bool, true)

    // No guess and no source date: both lines are omitted, never blank.
    let noApp = makeExportContent(sourceDate: nil, sourceApp: nil)
    let noAppMD = CardExport.markdown(
        for: noApp, exportedAt: exportNow, timeZone: exportTimeZone
    )
    let noAppJSON = try CardExport.json(
        for: noApp, exportedAt: exportNow, timeZone: exportTimeZone
    )
    check("export md omits source line", !noAppMD.contains("Source app:"))
    check("export md date fallback", noAppMD.contains("- Captured from a screenshot\n"))
    let noAppParsed = try JSONSerialization.jsonObject(
        with: Data(noAppJSON.utf8)
    ) as? [String: Any]
    let noAppSource = noAppParsed?["source"] as? [String: Any] ?? [:]
    check("export json omits source app", noAppSource["sourceApp"] == nil)
    check("export json omits captured date", noAppSource["capturedDate"] == nil)

    // Markdown escaping: values are escaped, the body keeps plain italics.
    let escaping = makeExportContent(
        kind: .note,
        title: "A *bold* [link](x) <tag> _under_ & co",
        body: "# Synthetic heading\n\nPlain *emphasis* stays.",
        fields: [:]
    )
    let escapingMD = CardExport.markdown(
        for: escaping, exportedAt: exportNow, timeZone: exportTimeZone
    )
    check(
        "export md escapes specials",
        escapingMD.contains("\\*bold\\*")
            && escapingMD.contains("\\[link\\]")
            && escapingMD.contains("\\<tag\\>")
            && escapingMD.contains("\\_under\\_")
            && escapingMD.contains("\\& co")
    )
    check("export md no raw strong", !escapingMD.contains(" *bold* "))
    check("export md protects body heading", escapingMD.contains("\\# Synthetic heading"))
    check("export md keeps body emphasis text", escapingMD.contains("Plain *emphasis* stays."))

    // A pasted newline inside a field cannot break the Markdown list.
    let multiline = makeExportContent(fields: ["merchant": "Line one\nLine two"])
    let multilineMD = CardExport.markdown(
        for: multiline, exportedAt: exportNow, timeZone: exportTimeZone
    )
    check(
        "export md flattens field newline",
        multilineMD.contains("- **Merchant:** Line one Line two")
    )

    // Heading falls back to the kind label; no fields section when empty.
    let untitled = makeExportContent(kind: .note, title: nil, body: "Body only.", fields: [:])
    let untitledMD = CardExport.markdown(
        for: untitled, exportedAt: exportNow, timeZone: exportTimeZone
    )
    check("export md heading falls back to kind", untitledMD.hasPrefix("# Note\n"))
    check("export md omits fields section", !untitledMD.contains("## Fields"))

    // Empty-card gate (spec §10, CF-19).
    check(
        "export empty whitespace card",
        CardExport.isEmpty(makeExportContent(title: "   ", body: "\n\n", fields: ["merchant": "  "]))
    )
    check(
        "export not empty with body",
        !CardExport.isEmpty(makeExportContent(title: nil, body: "x", fields: [:]))
    )
    check(
        "export not empty with field",
        !CardExport.isEmpty(makeExportContent(title: nil, body: "", fields: ["merchant": "m"]))
    )
    check(
        "export not empty with title",
        !CardExport.isEmpty(makeExportContent(title: "t", body: "", fields: [:]))
    )
} catch {
    check("export documents build", false)
}

// MARK: Export (X1) — batch builder, synthetic fixtures only
// C-EXPORT-12/16/18/20: assertions inspect counts, content-free names, parsed
// key names, byte sizes, and redaction booleans. No card value, title, body, or
// asset id is printed, and no file is written by this harness.

let batchNamePrefix = "screenshot-vault-card-2026-12-13-"

/// Content-free batch shape: prefix, two ASCII digits, one extension, and
/// exactly the six hyphens of the fixed segments (so no UUID or path fits).
func isBatchShaped(_ name: String, extension ext: String) -> Bool {
    let suffix = "." + ext
    guard name.hasPrefix(batchNamePrefix), name.hasSuffix(suffix) else { return false }
    let middle = name.dropFirst(batchNamePrefix.count).dropLast(suffix.count)
    let digits: Set<Character> = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"]
    guard middle.count == 2, middle.allSatisfy({ digits.contains($0) }) else { return false }
    guard name.filter({ $0 == "-" }).count == 6 else { return false }
    let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789.-")
    return name.allSatisfy { allowed.contains($0) }
}

func makeBatchContent(_ index: Int) -> CardExportContent {
    makeExportContent(
        kind: .note,
        title: "SENTINELTITLE\(index)",
        body: "SENTINELBODY\(index)",
        fields: [:]
    )
}

func batchError(
    _ contents: [CardExportContent], _ format: CardExportFormat
) -> CardExportError? {
    do {
        _ = try CardExport.batch(
            for: contents, format: format, exportedAt: exportNow, timeZone: exportTimeZone
        )
        return nil
    } catch let error as CardExportError {
        return error
    } catch {
        return nil
    }
}

do {
    // The UI cap and the builder cap are the same constant (C-EXPORT-17).
    checkEqual("batch cap constant", CardExport.maxBatchCount, 50)
    checkEqual("batch index zero padded", CardExport.paddedSelectionIndex(1), "01")
    checkEqual("batch index two digits", CardExport.paddedSelectionIndex(9), "09")
    checkEqual("batch index ten", CardExport.paddedSelectionIndex(10), "10")
    checkEqual("batch index fifty", CardExport.paddedSelectionIndex(50), "50")

    let contents = (1...3).map(makeBatchContent)
    let md = try CardExport.batch(
        for: contents, format: .markdown, exportedAt: exportNow, timeZone: exportTimeZone
    )
    checkEqual("batch md count", md.count, 3)
    checkEqual("batch md format", md.format, .markdown)
    checkEqual(
        "batch md names in selection order",
        md.documents.map(\.filename),
        ["01", "02", "03"].map { batchNamePrefix + $0 + ".md" }
    )
    checkEqual(
        "batch names unique in batch",
        Set(md.documents.map(\.filename)).count,
        md.count
    )
    check(
        "batch md names shaped",
        md.documents.allSatisfy { isBatchShaped($0.filename, extension: "md") }
    )
    check(
        "batch names carry no card text",
        md.documents.allSatisfy {
            let name = $0.filename.lowercased()
            return !name.contains("sentinel") && !name.contains("synthetic")
                && !name.contains("example")
        }
    )
    check(
        "batch names use export date only",
        md.documents.allSatisfy { !$0.filename.contains("2026-12-03") }
    )
    check(
        "batch names fixed length",
        md.documents.allSatisfy { $0.filename.count == 38 }
    )
    check(
        "batch md keeps selection order in text",
        md.documents[0].text.contains("SENTINELTITLE1")
            && md.documents[1].text.contains("SENTINELTITLE2")
            && !md.documents[0].text.contains("SENTINELTITLE2")
    )
    check("batch md documents nonempty", md.documents.allSatisfy { !$0.text.isEmpty })
    checkEqual(
        "batch md total bytes",
        md.totalByteCount,
        md.documents.reduce(0) { $0 + $1.byteCount }
    )
    checkEqual(
        "batch md total caption",
        md.totalByteCountText,
        md.totalByteCount == 1 ? "1 byte" : "\(md.totalByteCount) bytes"
    )

    let json = try CardExport.batch(
        for: contents, format: .json, exportedAt: exportNow, timeZone: exportTimeZone
    )
    checkEqual("batch json count", json.count, 3)
    checkEqual("batch json format", json.format, .json)
    check(
        "batch json names shaped",
        json.documents.allSatisfy { isBatchShaped($0.filename, extension: "json") }
    )
    checkEqual(
        "batch json names differ only by extension",
        json.documents.map { $0.filename.replacingOccurrences(of: ".json", with: "") },
        md.documents.map { $0.filename.replacingOccurrences(of: ".md", with: "") }
    )
    // Every file must be valid JSON with the reviewed allowlist and no new keys.
    let allowedTop: Set<String> = [
        "schema", "kind", "title", "body", "fields", "source",
        "createdAt", "updatedAt", "exportedAt",
    ]
    let allowedSource: Set<String> = ["capturedFrom", "capturedDate", "sourceApp"]
    let allowedSourceApp: Set<String> = ["label", "confidence", "corrected"]
    let forbiddenKeys: Set<String> = [
        "id", "asset_id", "assetID", "path", "filename", "score", "bbox",
        "boundingBox", "localIdentifier", "ocrLine", "lineIndex",
    ]
    var parsedAll = true
    var schemaAll = true
    var allowlistAll = true
    var forbiddenFree = true
    for document in json.documents {
        guard let root = (try? JSONSerialization.jsonObject(with: document.data))
            as? [String: Any] else {
            parsedAll = false
            continue
        }
        schemaAll = schemaAll && (root["schema"] as? String) == "screenshot-vault.card/v1"
        let source = root["source"] as? [String: Any] ?? [:]
        let sourceApp = source["sourceApp"] as? [String: Any] ?? [:]
        let fields = root["fields"] as? [String: String] ?? [:]
        var keys = Set(root.keys)
        keys.formUnion(source.keys)
        keys.formUnion(sourceApp.keys)
        keys.formUnion(fields.keys)
        allowlistAll = allowlistAll
            && Set(root.keys).isSubset(of: allowedTop)
            && Set(source.keys).isSubset(of: allowedSource)
            && Set(sourceApp.keys).isSubset(of: allowedSourceApp)
        forbiddenFree = forbiddenFree && keys.isDisjoint(with: forbiddenKeys)
    }
    check("batch json every file parses", parsedAll)
    check("batch json every schema", schemaAll)
    check("batch json no new keys", allowlistAll)
    check("batch json no forbidden keys", forbiddenFree)
    checkEqual(
        "batch json total bytes",
        json.totalByteCount,
        json.documents.reduce(0) { $0 + $1.data.count }
    )

    // Identical cards still get unique fixed-width names.
    let duplicates = try CardExport.batch(
        for: [makeBatchContent(1), makeBatchContent(1)],
        format: .markdown,
        exportedAt: exportNow,
        timeZone: exportTimeZone
    )
    checkEqual(
        "batch duplicate cards unique names",
        duplicates.documents.map(\.filename),
        [batchNamePrefix + "01.md", batchNamePrefix + "02.md"]
    )

    // Reversing the selection reverses the numbering, never the names' shape.
    let reversed = try CardExport.batch(
        for: Array(contents.reversed()), format: .markdown, exportedAt: exportNow,
        timeZone: exportTimeZone
    )
    check(
        "batch reservation follows snapshot order",
        reversed.documents[0].text.contains("SENTINELTITLE3")
            && reversed.documents[0].filename == batchNamePrefix + "01.md"
    )

    // X0 single-card naming stays byte-identical: no batch suffix.
    let single = try CardExport.document(
        for: contents[0], format: .markdown, exportedAt: exportNow, timeZone: exportTimeZone
    )
    checkEqual(
        "single filename unchanged",
        single.filename,
        "screenshot-vault-card-2026-12-13.md"
    )
    check("single filename has no batch index", !single.filename.contains("-01"))
    checkEqual("batch does not rename single", CardExport.filename(
        for: .markdown, exportedAt: exportNow, timeZone: exportTimeZone
    ), single.filename)

    // The direct [CardExportDocument] builder is the same in-memory path.
    let directDocuments = try CardExport.documents(
        for: Array(contents.prefix(2)), format: .json, exportedAt: exportNow,
        timeZone: exportTimeZone
    )
    checkEqual("batch documents builder count", directDocuments.count, 2)
    checkEqual(
        "batch documents builder names",
        directDocuments.map(\.filename),
        [batchNamePrefix + "01.json", batchNamePrefix + "02.json"]
    )
    check(
        "batch documents builder json parses",
        directDocuments.allSatisfy {
            (try? JSONSerialization.jsonObject(with: $0.data)) != nil
        }
    )

    // Cap boundary: exactly 50 builds; 51 is rejected before any file exists.
    let atCap = (1...50).map(makeBatchContent)
    let capped = try CardExport.batch(
        for: atCap, format: .markdown, exportedAt: exportNow, timeZone: exportTimeZone
    )
    checkEqual("batch 50 allowed", capped.count, 50)
    checkEqual(
        "batch 50 last name",
        capped.documents.last?.filename,
        batchNamePrefix + "50.md"
    )
    checkEqual(
        "batch 50 first name",
        capped.documents.first?.filename,
        batchNamePrefix + "01.md"
    )
    checkEqual(
        "batch 50 names unique",
        Set(capped.documents.map(\.filename)).count,
        50
    )
    checkEqual("batch 51 rejected", batchError((1...51).map(makeBatchContent), .markdown), .tooManyCards(51))
    checkEqual("batch empty selection rejected", batchError([], .markdown), .noCards)

    // A batch is 2…50 by definition; X0 owns the one-card route, so N=1 is
    // rejected even though the UI routes it to the single-card sheet
    // (C-EXPORT-17). A one-card selection that is also empty still reports the
    // empty card first, so the sheet's existing empty-copy path is unchanged.
    checkEqual(
        "batch one card rejected",
        batchError([makeBatchContent(1)], .markdown),
        .singleCard
    )
    checkEqual(
        "batch one card rejected json",
        batchError([makeBatchContent(1)], .json),
        .singleCard
    )
    checkEqual(
        "batch two contents build two documents",
        try CardExport.documents(
            for: (1...2).map(makeBatchContent), format: .markdown,
            exportedAt: exportNow, timeZone: exportTimeZone
        ).count,
        2
    )
    check("batch 50 still builds", batchError(atCap, .json) == nil)
    checkEqual(
        "batch 51 still rejected json",
        batchError((1...51).map(makeBatchContent), .json),
        .tooManyCards(51)
    )

    // Empty card blocks before preparation (spec §3.1, C-EXPORT-10).
    let empty = makeExportContent(title: "  ", body: "\n\n", fields: ["merchant": " "])
    checkEqual("batch empty card rejected", batchError([empty], .markdown), .emptyCard)
    checkEqual(
        "batch empty card anywhere rejected",
        batchError([makeBatchContent(1), empty, makeBatchContent(3)], .json),
        .emptyCard
    )
    checkEqual(
        "batch empty json rejected",
        batchError([empty], .json),
        .emptyCard
    )
} catch {
    check("batch documents build", false)
}

// MARK: Export (X1) — batch writes are all-or-nothing (C-EXPORT-13, X1-4)
// Exercises the app's own temporary export directory through CardExportFile.
// Output is counts and booleans only: no filename, path, or document text is
// printed, and the full export-prefix sweep runs before and after.

/// Number of `screenshot-vault-card-*` files currently in the export directory.
/// -1 means the directory could not be listed.
func exportPrefixFileCount() -> Int {
    guard let dir = try? CardExportFile.directory(),
          let entries = try? FileManager.default.contentsOfDirectory(
              at: dir, includingPropertiesForKeys: nil
          ) else {
        return -1
    }
    return entries.filter {
        $0.lastPathComponent.hasPrefix(CardExport.filenamePrefix)
    }.count
}

do {
    defer { CardExportFile.removeStaleFiles() }
    CardExportFile.removeStaleFiles()
    checkEqual("export write starts clean", exportPrefixFileCount(), 0)

    let valid = try CardExport.documents(
        for: [makeBatchContent(1), makeBatchContent(2)],
        format: .markdown, exportedAt: exportNow, timeZone: exportTimeZone
    )
    let urls = try CardExportFile.writeBatch(valid)
    checkEqual("export write batch returns every url", urls.count, 2)
    check(
        "export write batch files exist",
        urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
    )
    checkEqual(
        "export write batch names match documents",
        urls.map(\.lastPathComponent),
        valid.map(\.filename)
    )
    checkEqual(
        "export write batch files in export directory",
        urls.filter {
            $0.deletingLastPathComponent().standardizedFileURL
                == (try? CardExportFile.directory())?.standardizedFileURL
        }.count,
        2
    )
    checkEqual("export write batch landed on disk", exportPrefixFileCount(), 2)

    for url in urls { CardExportFile.remove(url) }
    CardExportFile.removeStaleFiles()
    checkEqual("export write cleanup leaves no prefix files", exportPrefixFileCount(), 0)
    check(
        "export write cleanup removed every file",
        urls.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) }
    )

    // The second document's path-like name has a parent directory that does not
    // exist, so its write throws after the first file is already on disk. The
    // error code proves the loop reached that second write; writeBatch must then
    // delete the first file, sweep the prefix, and rethrow.
    let first = valid[0]
    let second = CardExportDocument(
        format: .markdown,
        filename: "screenshot-vault-card-2026-12-13-02/nested.md",
        text: "Synthetic body."
    )
    var failure: NSError?
    do {
        _ = try CardExportFile.writeBatch([first, second])
        failure = nil
    } catch {
        failure = error as NSError
    }
    check("export write batch failure throws", failure != nil)
    checkEqual("export write batch failure domain", failure?.domain, NSCocoaErrorDomain)
    check(
        "export write batch failure is a missing-parent file error",
        failure?.code == NSFileNoSuchFileError
    )
    checkEqual("export write batch failure leaves no prefix files", exportPrefixFileCount(), 0)
} catch {
    check("export write batch scratch directory", false)
}

// MARK: Content export — combined screenshot text + saved cards

do {
    let likely = SourceAppLabel(
        app: "Duolingo", band: .likely, corrected: false, scope: .heuristic
    )
    let corrected = SourceAppLabel(
        app: "Notes * App", band: .none, corrected: true, scope: .perAsset
    )
    let card = CardExportContent(
        kind: .receipt,
        title: "Synthetic receipt",
        body: "Line one\n# not a heading",
        fields: ["merchant": "Example Merchant", "total": "12.34"],
        sourceDate: nil,
        sourceApp: nil,
        createdAt: exportNow,
        updatedAt: exportNow
    )
    let first = ContentExportItem(
        createdAt: exportNow,
        sourceApp: likely,
        ocrLines: ["Synthetic first line", "  ", "# heading-like OCR", "Synthetic last line"],
        cards: [card]
    )
    let second = ContentExportItem(
        createdAt: nil,
        sourceApp: corrected,
        ocrLines: [],
        cards: []
    )
    let doc = try ContentExport.document(
        items: [first, second], exportedAt: exportNow, timeZone: exportTimeZone
    )
    checkEqual(
        "content export filename",
        doc.filename,
        "screenshot-vault-contents-2026-12-13.txt"
    )
    checkEqual(
        "content export text only",
        doc.text,
        "Synthetic first line\n# heading-like OCR\nSynthetic last line\n"
    )
    check("content export omits metadata", !doc.text.contains("Source app"))
    check(
        "content export omits cards",
        !doc.text.contains("Synthetic receipt") && !doc.text.contains("Merchant")
    )
    check(
        "content export omits empty screenshot copy",
        !doc.text.contains("No text was recognized") && !doc.text.contains("No saved cards")
    )
    checkEqual(
        "content export preview lines",
        doc.previewLines,
        ["Synthetic first line", "# heading-like OCR", "Synthetic last line"]
    )
    checkEqual("content export button copy", ContentExportCopy.exportButton(3), "Export 3…")

    let third = ContentExportItem(
        createdAt: exportNow,
        sourceApp: nil,
        ocrLines: ["Synthetic second block", "Synthetic second line"],
        cards: []
    )
    let twoBlocks = try ContentExport.document(
        items: [first, third], exportedAt: exportNow, timeZone: exportTimeZone
    )
    checkEqual(
        "content export blocks separated by blank line",
        twoBlocks.text,
        "Synthetic first line\n# heading-like OCR\nSynthetic last line\n\n"
            + "Synthetic second block\nSynthetic second line\n"
    )

    let long = ContentExportItem(
        createdAt: nil,
        sourceApp: nil,
        ocrLines: (1...8).map { "Synthetic line \($0)" },
        cards: []
    )
    let longDoc = try ContentExport.document(items: [long], exportedAt: exportNow)
    checkEqual("content export preview capped", longDoc.previewLines.count, 6)

    let single = try ContentExport.document(
        items: [first], exportedAt: exportNow, timeZone: exportTimeZone
    )
    checkEqual(
        "content export single item allowed",
        single.text,
        "Synthetic first line\n# heading-like OCR\nSynthetic last line\n"
    )

    // 50 items allowed; 51 rejected before building any text.
    let fifty = (1...50).map { _ in first }
    let capped = try ContentExport.document(
        items: fifty, exportedAt: exportNow, timeZone: exportTimeZone
    )
    checkEqual(
        "content export 50 allowed",
        capped.text.components(separatedBy: "\n\n").count,
        50
    )

    var noItemsRejected = false
    do {
        _ = try ContentExport.document(items: [], exportedAt: exportNow)
    } catch ContentExportError.noItems {
        noItemsRejected = true
    } catch {}
    check("content export zero rejected", noItemsRejected)

    var tooManyRejected = false
    do {
        _ = try ContentExport.document(items: fifty + [first], exportedAt: exportNow)
    } catch ContentExportError.tooManyItems(51) {
        tooManyRejected = true
    } catch {}
    check("content export 51 rejected", tooManyRejected)

    let emptyItem = ContentExportItem(
        createdAt: exportNow, sourceApp: nil, ocrLines: ["   "], cards: []
    )
    var emptyRejected = false
    do {
        _ = try ContentExport.document(items: [emptyItem], exportedAt: exportNow)
    } catch ContentExportError.emptyContent {
        emptyRejected = true
    } catch {}
    check("content export empty content rejected", emptyRejected)
} catch {
    check("content export build", false)
}

/// Number of `screenshot-vault-contents-*` files in the content export directory.
func contentExportPrefixFileCount() -> Int {
    guard let dir = try? ContentExportFile.directory(),
          let entries = try? FileManager.default.contentsOfDirectory(
              at: dir, includingPropertiesForKeys: nil
          ) else {
        return -1
    }
    return entries.filter {
        $0.lastPathComponent.hasPrefix(ContentExport.filenamePrefix)
    }.count
}

do {
    defer { ContentExportFile.removeStaleFiles() }
    ContentExportFile.removeStaleFiles()
    checkEqual("content export write starts clean", contentExportPrefixFileCount(), 0)

    let item = ContentExportItem(
        createdAt: exportNow,
        sourceApp: nil,
        ocrLines: ["Synthetic line"],
        cards: []
    )
    let document = try ContentExport.document(
        items: [item], exportedAt: exportNow, timeZone: exportTimeZone
    )
    let url = try ContentExportFile.write(document)
    check("content export write file exists", FileManager.default.fileExists(atPath: url.path))
    checkEqual("content export write name", url.lastPathComponent, document.filename)
    checkEqual("content export write landed on disk", contentExportPrefixFileCount(), 1)

    // Writing again sweeps the previous file first, so at most one exists.
    let secondURL = try ContentExportFile.write(document)
    checkEqual("content export rewrite keeps one file", contentExportPrefixFileCount(), 1)
    check(
        "content export rewrite swept previous file",
        !FileManager.default.fileExists(atPath: url.path)
            || url.standardizedFileURL == secondURL.standardizedFileURL
    )

    ContentExportFile.remove(secondURL)
    ContentExportFile.removeStaleFiles()
    checkEqual("content export cleanup leaves no prefix files", contentExportPrefixFileCount(), 0)
    check(
        "content export cleanup removed the file",
        !FileManager.default.fileExists(atPath: secondURL.path)
    )

    // A document whose filename escapes the directory fails to write and
    // leaves no prefix files behind.
    let nested = ContentExportDocument(
        filename: "screenshot-vault-contents-2026-12-13/nested.md",
        text: "Synthetic body."
    )
    var writeFailed = false
    do {
        _ = try ContentExportFile.write(nested)
    } catch {
        writeFailed = true
    }
    check("content export nested write throws", writeFailed)
    checkEqual("content export nested write leaves no prefix files", contentExportPrefixFileCount(), 0)
} catch {
    check("content export write scratch directory", false)
}

// MARK: DEBUG -mark-pending evidence hook (forced-failure retry test)

do {
    let scratchURL = tempDirectory.appendingPathComponent("mark-pending.sqlite")
    let scratch = try VaultDatabase(url: scratchURL)
    try register(scratch, id: "synthetic-old", created: createdA)
    try register(scratch, id: "synthetic-new", created: createdB)
    try scratch.markIndexed("synthetic-old", sourceGuess: nil, sourceConfidence: nil,
                            usefulnessScore: nil, usefulnessReason: nil)
    try scratch.markIndexed("synthetic-new", sourceGuess: nil, sourceConfidence: nil,
                            usefulnessScore: nil, usefulnessReason: nil)
    checkEqual("mark-pending zero is a no-op", try scratch.markPendingNewest(limit: 0), 0)
    checkEqual("mark-pending selects newest one", try scratch.markPendingNewest(limit: 1), 1)
    checkEqual("mark-pending newest only", try scratch.pendingIDs(limit: 5), ["synthetic-new"])
    checkEqual("mark-pending saturates at indexed", try scratch.markPendingNewest(limit: 10), 1)
    checkEqual(
        "mark-pending both pending",
        try scratch.pendingIDs(limit: 5),
        ["synthetic-new", "synthetic-old"]
    )
} catch {
    check("mark-pending scratch database", false)
}

// MARK: Entity extraction v3 — reference candidate generation
// Synthetic strings only. The reserved 555 numbers and fixed 2026 dates are
// obvious fixtures, and no extracted value is printed.

func extractedEntities(in text: String) -> [ExtractedEntity] {
    EntityExtractor.extract(from: [EntityExtractor.Line(text: text, lineID: 42)])
}

func hasEntity(_ kind: EntityKind, in text: String) -> Bool {
    extractedEntities(in: text).contains { $0.kind == kind }
}

func entityValues(_ kind: EntityKind, in text: String) -> [String] {
    extractedEntities(in: text).filter { $0.kind == kind }.map(\.value)
}

// Dates: only a match whose text carries a calendar component counts.
check("date rejects time of day", !hasEntity(.date, in: "Status 9:41"))
checkEqual(
    "date stores the span before a clock",
    entityValues(.date, in: "2026-12-13 09:41"),
    ["2026-12-13"]
)
check("date rejects ISO datetime", !hasEntity(.date, in: "2026-12-13T09:41"))
check("date rejects clock with am/pm", !hasEntity(.date, in: "9:41 PM"))
check("date rejects weekday only", !hasEntity(.date, in: "Monday"))
check("date rejects relative word", !hasEntity(.date, in: "today"))
check("date rejects relative duration", !hasEntity(.date, in: "in 5 minutes"))
check("date rejects space-separated numbers", !hasEntity(.date, in: "2026 12 13"))
check("date rejects day-first month", !hasEntity(.date, in: "25 Dec 2026"))
check("date rejects bare month and year", !hasEntity(.date, in: "December 2026"))
check("date rejects impossible numeric date", !hasEntity(.date, in: "2026-13-40"))
check("date rejects yearless numeric", !hasEntity(.date, in: "12/13"))
check("date rejects implausible past year", !hasEntity(.date, in: "1890-12-13"))
check("date rejects implausible future year", !hasEntity(.date, in: "2101-12-13"))
check("date accepts month name", hasEntity(.date, in: "Dec 25"))
check("date accepts month name and year", hasEntity(.date, in: "December 25, 2026"))
check("date accepts month name without comma", hasEntity(.date, in: "Jan 5 2026"))
check("date accepts weekday prefix", hasEntity(.date, in: "Sunday, December 25, 2026"))
check("date accepts numeric Y-M-D", hasEntity(.date, in: "2026-12-13"))
check("date accepts numeric M-D-Y", hasEntity(.date, in: "12/13/2026"))
check("date accepts numeric Y-M-D with dots", hasEntity(.date, in: "2026.12.13"))
check("date accepts two-digit year", hasEntity(.date, in: "12/13/26"))
checkEqual(
    "date keeps matched value (month)",
    entityValues(.date, in: "December 25, 2026"),
    ["December 25, 2026"]
)
checkEqual(
    "date keeps matched value (numeric)",
    entityValues(.date, in: "2026-12-13"),
    ["2026-12-13"]
)
check("date validator accepts calendar shape", EntityExtractor.isCalendarDate("Dec 25"))
check("date validator rejects a clock", !EntityExtractor.isCalendarDate("9:41"))
check("date validator rejects a weekday", !EntityExtractor.isCalendarDate("Monday"))

// Phones: 7–15 digits plus structure, never a bare run or a date/amount shape.
check("phone rejects bare digit run", !hasEntity(.phone, in: "4155550100"))
check("phone rejects all zeros", !hasEntity(.phone, in: "000 000 0000"))
check("phone rejects six digits", !hasEntity(.phone, in: "12 3456"))
check("phone rejects sixteen digits", !hasEntity(.phone, in: "1234 5678 9012 3456"))
check("phone rejects date shape", !hasEntity(.phone, in: "2026 12 13"))
check("phone rejects currency amount", !hasEntity(.phone, in: "$12,345.67"))
check("phone accepts plus prefix", hasEntity(.phone, in: "+1 415 555 0100"))
check("phone accepts parentheses", hasEntity(.phone, in: "(415) 555-0100"))
check("phone accepts dots", hasEntity(.phone, in: "Call 415.555.0100 now"))
// v3 generation: a 7–9 digit group without `+` is an order number or code in a
// screenshot, and the reference cannot generate one either (its national branch
// needs 10+ digits, its international branch needs `+`). The validator is
// unchanged: only which spans reach it moved.
check("phone rejects seven digits without plus", !hasEntity(.phone, in: "555-0100"))
check(
    "phone validator still accepts a structured seven-digit number",
    EntityExtractor.validatedPhone("555-0100") != nil
)
checkEqual(
    "phone keeps matched value",
    entityValues(.phone, in: "+1 415 555 0100"),
    ["+1 415 555 0100"]
)
check(
    "phone validator rejects a bare run",
    EntityExtractor.validatedPhone("4155550100") == nil
)
check(
    "phone validator accepts a structured number",
    EntityExtractor.validatedPhone("(415) 555-0100") != nil
)
// The other kinds keep firing.
check("amount still detected", hasEntity(.amount, in: "$12,345.67"))
check("link still detected", hasEntity(.link, in: "Visit https://example.com/offer now"))
check("email still detected", hasEntity(.email, in: "Write to team@example.com"))

// MARK: Entity extraction v3 — fixture-as-contract with the Python reference
// The 47 synthetic lines from benchmarks/usefulness/probe_lines.json (copied to
// ios/Harness/entity_probe_lines.json) and the literal expected table derived by
// running benchmarks/usefulness/entities.py over those lines are the contract:
// candidate generation must return exactly the reference spans, per line. Every
// string is authored fiction (555-01xx / +44 20 7946 0xxx fiction ranges or
// plainly constructed digit groups). Pass/fail and counts only; no value printed.

struct ProbeLine: Decodable {
    let group: String
    let text: String
}

struct ProbeFixture: Decodable {
    let lines: [ProbeLine]
}

struct ProbeExpectation: Decodable {
    let group: String
    let text: String
    let dates: [String]
    let phones: [String]
}

struct ProbeExpectations: Decodable {
    let lines: [ProbeExpectation]
}

do {
    // The fixtures live next to this source file, so the harness reads them from
    // the checkout it was compiled from rather than from a working directory.
    let fixtureDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

    func decodeFixture<T: Decodable>(_ name: String, as type: T.Type) -> T? {
        let url = fixtureDirectory.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    let fixture = decodeFixture("entity_probe_lines.json", as: ProbeFixture.self)
    let expected = decodeFixture("entity_reference_expected.json", as: ProbeExpectations.self)
    check("probe line fixture loads", fixture != nil)
    check("probe expectation fixture loads", expected != nil)

    if let fixture, let expected {
        checkEqual("probe fixture line count", fixture.lines.count, 47)
        checkEqual("probe expectation line count", expected.lines.count, 47)

        var dateLines = 0
        var phoneLines = 0
        var negativeFalsePositives = 0
        var mismatchedLines = 0
        var clockRows = 0
        var currencyRows = 0
        for (index, line) in fixture.lines.enumerated() where index < expected.lines.count {
            let want = expected.lines[index]
            checkEqual("probe line \(index) text matches the expectation",
                       line.text, want.text)
            let entities = EntityExtractor.extract(
                from: [EntityExtractor.Line(text: line.text, lineID: Int64(index + 1))]
            )
            let dates = entities.filter { $0.kind == .date }.map(\.value)
            let phones = entities.filter { $0.kind == .phone }.map(\.value)
            checkEqual("probe line \(index) dates", dates, want.dates)
            checkEqual("probe line \(index) phones", phones, want.phones)
            if dates != want.dates || phones != want.phones { mismatchedLines += 1 }
            if line.group == "date" && !dates.isEmpty { dateLines += 1 }
            if line.group == "phone" && !phones.isEmpty { phoneLines += 1 }
            if line.group == "negative" && !(dates.isEmpty && phones.isEmpty) {
                negativeFalsePositives += 1
            }
            clockRows += dates.filter { $0.contains(":") }.count
            currencyRows += phones.filter { $0.contains("$") }.count
        }
        checkEqual("probe mismatched lines", mismatchedLines, 0)
        checkEqual("probe date lines with a date", dateLines, 20)
        checkEqual("probe phone lines with a phone", phoneLines, 5)
        checkEqual("probe negative line false positives", negativeFalsePositives, 0)
        checkEqual("probe clock rows", clockRows, 0)
        checkEqual("probe currency rows", currencyRows, 0)
    }
}

// The exact spans the residual memo names: a leading word, a trailing clock, and
// a leading weekday must not be part of the stored date.
checkEqual(
    "date span drops leading words",
    entityValues(.date, in: "Due 2026-12-13"),
    ["2026-12-13"]
)
checkEqual(
    "date span drops a trailing clock",
    entityValues(.date, in: "Dec 25 at 10:30"),
    ["Dec 25"]
)
checkEqual(
    "date span drops a leading weekday",
    entityValues(.date, in: "Fri, Dec 25"),
    ["Dec 25"]
)

// Rejected phone shapes: 7–9 digit order numbers and codes, plus the shapes the
// reference never generates (the 3-4-4 national-trunk form, `1-800-…`, 4-3-3,
// bare ten-digit runs).
let rejectedPhoneShapes: [(String, String)] = [
    ("seven digit order number", "Order 555-0142"),
    ("seven digit grouped code", "PIN 123-45-67"),
    ("eight digit grouped code", "1234 5678"),
    ("nine digit grouped code", "12345-678"),
    ("ten digit national trunk", "020 7946 0958"),
    ("eleven digit toll free", "1-800-555-0100"),
    ("ten digit 4-3-3 grouping", "1234-567-890"),
    ("bare ten digit run", "1234567890"),
]
for (name, text) in rejectedPhoneShapes {
    checkEqual("phone rejects \(name)", entityValues(.phone, in: text), [])
}

// The reference shapes survive: 10, 11, and 12 digits with separators.
checkEqual(
    "phone keeps ten digit national",
    entityValues(.phone, in: "(415) 555-0100"),
    ["(415) 555-0100"]
)
checkEqual(
    "phone keeps eleven digit international",
    entityValues(.phone, in: "+1 415 555 0100"),
    ["+1 415 555 0100"]
)
checkEqual(
    "phone keeps twelve digit international",
    entityValues(.phone, in: "+44 20 7946 0958"),
    ["+44 20 7946 0958"]
)

// MARK: Entity extraction v3 — overlap and duplicate safety

let repeatedDateLine = EntityExtractor.extract(
    from: [EntityExtractor.Line(text: "Fri, Dec 25 — Dec 25", lineID: 4_242)]
)
checkEqual(
    "overlap yields one distinct date row",
    repeatedDateLine.filter { $0.kind == .date }.count,
    1
)
checkEqual(
    "overlap keeps the matched span",
    repeatedDateLine.filter { $0.kind == .date }.map(\.value),
    ["Dec 25"]
)
checkEqual(
    "overlap keeps the line id",
    repeatedDateLine.filter { $0.kind == .date }.map(\.lineID),
    [4_242]
)
checkEqual("overlap adds no other row", repeatedDateLine.count, 1)

let repeatedMonthLine = EntityExtractor.extract(
    from: [EntityExtractor.Line(text: "Dec 25, 2026 — Dec 25, 2026", lineID: 4_243)]
)
checkEqual("overlap yields one distinct month date row", repeatedMonthLine.count, 1)

// A rejected candidate still reserves its span, so an overlapping valid
// candidate cannot be stored. The synthetic 16-digit `+` group fails
// `isPhoneCandidate` (the reference's 15-digit cap) and its span covers the
// numeric date inside it; that date is valid in isolation but is blocked here.
// Only the independent date after "due" survives, with the line id. With
// reservation disabled this line would yield two date rows.
let reservedRejectedSpan = EntityExtractor.extract(
    from: [EntityExtractor.Line(
        text: "+123 2026-12-13 12345 and due 2026-12-14", lineID: 4_244
    )]
)
check(
    "rejected span is over the phone digit cap",
    EntityExtractor.validatedPhone("+123 2026-12-13 12345") == nil
)
check(
    "overlapped date is valid in isolation",
    EntityExtractor.isCalendarDate("2026-12-13")
)
checkEqual("reserved rejected span yields one row", reservedRejectedSpan.count, 1)
checkEqual(
    "reserved span blocks only the overlapped date",
    reservedRejectedSpan.map(\.value),
    ["2026-12-14"]
)
checkEqual(
    "reserved span keeps the line id",
    reservedRejectedSpan.map(\.lineID),
    [4_244]
)

// MARK: v2 entity/score re-derivation (v2 generation, scratch database, synthetic lines)

/// Value-free read of one asset, straight from the scratch file. Used to prove
/// columns the app never displays (ocr_at, override) are untouched. Counts only:
/// entity values are never selected.
struct RescoreSnapshot {
    let state: String
    let ocrAt: Double?
    let sourceGuess: String?
    let sourceOverride: String?
    let entityKinds: [String: Int]
}

func rescoreSnapshot(_ url: URL, assetID: String) -> RescoreSnapshot? {
    var handle: OpaquePointer?
    guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
          let handle else { return nil }
    defer { sqlite3_close(handle) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    func columnText(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let pointer = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: pointer)
    }

    var state = ""
    var ocrAt: Double?
    var sourceGuess: String?
    var sourceOverride: String?
    do {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            handle,
            "SELECT state, ocr_at, source_guess, source_override FROM asset WHERE id = ?",
            -1, &statement, nil
        ) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        _ = assetID.withCString {
            sqlite3_bind_text(statement, 1, $0, -1, transient)
        }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        state = columnText(statement, 0) ?? ""
        if sqlite3_column_type(statement, 1) != SQLITE_NULL {
            ocrAt = sqlite3_column_double(statement, 1)
        }
        sourceGuess = columnText(statement, 2)
        sourceOverride = columnText(statement, 3)
    }

    var kinds: [String: Int] = [:]
    do {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            handle,
            "SELECT kind, COUNT(*) FROM asset_entity WHERE asset_id = ? GROUP BY kind",
            -1, &statement, nil
        ) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        _ = assetID.withCString {
            sqlite3_bind_text(statement, 1, $0, -1, transient)
        }
        while sqlite3_step(statement) == SQLITE_ROW {
            if let kind = columnText(statement, 0) {
                kinds[kind] = Int(sqlite3_column_int(statement, 1))
            }
        }
    }
    return RescoreSnapshot(
        state: state,
        ocrAt: ocrAt,
        sourceGuess: sourceGuess,
        sourceOverride: sourceOverride,
        entityKinds: kinds
    )
}

do {
    let rescoreURL = tempDirectory.appendingPathComponent("rescore.sqlite")
    let rescore = try VaultDatabase(url: rescoreURL)
    let rescored = "synthetic-rescore-a"
    let scored = "synthetic-rescore-b"
    let failed = "synthetic-rescore-failed"
    let pending = "synthetic-rescore-pending"
    try register(rescore, id: rescored, created: createdA)
    try register(rescore, id: scored, created: createdB)
    try register(rescore, id: failed, created: createdA)
    try register(rescore, id: pending, created: createdB)

    let rescoredLines = try rescore.saveOCR(
        assetID: rescored,
        lines: [
            ("Syntheticneedle", 0.9, 0.05, 0.04, 0.90, 0.05),
            ("Dec 25", 0.9, 0.05, 0.10, 0.40, 0.05),
            ("Meet at 9:41", 0.9, 0.05, 0.16, 0.50, 0.05),
            ("Call +1 415 555 0100", 0.9, 0.05, 0.22, 0.60, 0.05),
            ("Total $12.34", 0.9, 0.05, 0.28, 0.40, 0.05),
        ],
        engine: "synthetic",
        languages: "synthetic"
    )
    let staleLine = rescoredLines[2].lineID
    // The pre-fix extractor stored two times of day as dates for this asset.
    try rescore.markIndexed(
        rescored,
        entities: [
            ExtractedEntity(kind: .date, value: "9:41", lineID: staleLine),
            ExtractedEntity(kind: .date, value: "10:42", lineID: staleLine),
        ],
        sourceGuess: "chat",
        sourceConfidence: 0.6,
        usefulnessScore: nil,
        usefulnessReason: nil
    )
    try rescore.setSourceOverride(rescored, label: "Synthetic App")

    _ = try rescore.saveOCR(
        assetID: scored,
        lines: [("Jan 5 2026", 0.9, 0.05, 0.04, 0.40, 0.05)],
        engine: "synthetic",
        languages: "synthetic"
    )
    try rescore.markIndexed(
        scored,
        sourceGuess: "receipt",
        sourceConfidence: 0.9,
        usefulnessScore: 0.9,
        usefulnessReason: "dense text"
    )
    try rescore.markFailed(failed, error: "Synthetic failure.")

    let beforeRescored = rescoreSnapshot(rescoreURL, assetID: rescored)
    check("rescore snapshot reads the asset", beforeRescored != nil)
    checkEqual("rescore seeds two stale date rows", beforeRescored?.entityKinds["date"], 2)
    check("rescore seeds no phone row", beforeRescored?.entityKinds["phone"] == nil)
    let unscoredBefore = try rescore.reviewRow(assetID: rescored)?.score
    check("rescore starts unscored", unscoredBefore == nil)
    checkEqual(
        "rescore done marker absent",
        try rescore.metaValue(EntityRescore.v2Keys.done),
        nil
    )

    let candidates = try rescore.entityRescoreCandidates(
        keys: EntityRescore.v2Keys, limit: 10
    )
    checkEqual("rescore selects indexed assets", candidates, [rescored, scored])
    check("rescore never selects failed", !candidates.contains(failed))
    check("rescore never selects pending", !candidates.contains(pending))
    checkEqual(
        "rescore selection respects limit",
        try rescore.entityRescoreCandidates(keys: EntityRescore.v2Keys, limit: 1),
        [rescored]
    )

    let expectedLines = [
        UsefulnessInput(
            text: "Syntheticneedle",
            box: UsefulnessBox(x: 0.05, y: 0.04, width: 0.90, height: 0.05)
        ),
        UsefulnessInput(
            text: "Dec 25",
            box: UsefulnessBox(x: 0.05, y: 0.10, width: 0.40, height: 0.05)
        ),
        UsefulnessInput(
            text: "Meet at 9:41",
            box: UsefulnessBox(x: 0.05, y: 0.16, width: 0.50, height: 0.05)
        ),
        UsefulnessInput(
            text: "Call +1 415 555 0100",
            box: UsefulnessBox(x: 0.05, y: 0.22, width: 0.60, height: 0.05)
        ),
        UsefulnessInput(
            text: "Total $12.34",
            box: UsefulnessBox(x: 0.05, y: 0.28, width: 0.40, height: 0.05)
        ),
    ]
    let expectedRescored = UsefulnessScorer.assess(
        lines: expectedLines, entityKinds: [.date, .phone, .amount]
    )
    let expectedScored = UsefulnessScorer.assess(
        lines: [
            UsefulnessInput(
                text: "Jan 5 2026",
                box: UsefulnessBox(x: 0.05, y: 0.04, width: 0.40, height: 0.05)
            )
        ],
        entityKinds: [.date]
    )

    let firstBatch = try EntityRescore.runBatch(database: rescore, keys: EntityRescore.v2Keys)
    checkEqual("rescore batch selected", firstBatch.selected, 2)
    checkEqual("rescore batch applied", firstBatch.applied, 2)
    check("rescore batch is not the last", !firstBatch.finished)

    let afterRescored = rescoreSnapshot(rescoreURL, assetID: rescored)
    checkEqual("rescore keeps state indexed", afterRescored?.state, "indexed")
    checkEqual("rescore keeps ocr_at", afterRescored?.ocrAt, beforeRescored?.ocrAt)
    checkEqual("rescore keeps source guess", afterRescored?.sourceGuess, "chat")
    checkEqual("rescore keeps source override", afterRescored?.sourceOverride, "Synthetic App")
    checkEqual("rescore replaces stale date rows", afterRescored?.entityKinds["date"], 1)
    checkEqual("rescore writes the phone row", afterRescored?.entityKinds["phone"], 1)
    checkEqual("rescore writes the amount row", afterRescored?.entityKinds["amount"], 1)
    check("rescore writes no email row", afterRescored?.entityKinds["email"] == nil)

    let rescoredRow = try rescore.reviewRow(assetID: rescored)
    check("rescore stores a score", rescoredRow?.score != nil)
    checkClose(
        "rescore score matches the rules",
        rescoredRow?.score ?? -1,
        expectedRescored.score
    )
    checkEqual("rescore stores the primary reason", rescoredRow?.reason, expectedRescored.primaryReason)
    checkEqual("rescore label stays undecided", try rescore.decision(forAsset: rescored), nil)
    checkEqual(
        "rescore effective override label preserved",
        try rescore.sourceLabel(assetID: rescored).app,
        "Synthetic App"
    )
    checkEqual(
        "rescore leaves FTS rows alone",
        try rescore.search("syntheticneedle").map(\.assetID),
        [rescored]
    )
    checkEqual("rescore leaves OCR line count alone", try rescore.stats().lines, 6)

    let scoredRow = try rescore.reviewRow(assetID: scored)
    checkClose("rescore rebuilds a stale score", scoredRow?.score ?? -1, expectedScored.score)
    checkEqual("rescore rebuilds a stale reason", scoredRow?.reason, expectedScored.primaryReason)

    let lastBatch = try EntityRescore.runBatch(database: rescore, keys: EntityRescore.v2Keys)
    checkEqual("rescore finds nothing on the next batch", lastBatch.selected, 0)
    checkEqual("rescore applies nothing on the next batch", lastBatch.applied, 0)
    check("rescore records the done marker", lastBatch.finished)
    checkEqual(
        "rescore done marker stored",
        try rescore.metaValue(EntityRescore.v2Keys.done),
        "1"
    )
    checkEqual(
        "rescore selects nothing once recorded",
        try rescore.entityRescoreCandidates(keys: EntityRescore.v2Keys, limit: 10),
        []
    )
    checkEqual(
        "rescore cursor stops at the last id",
        try rescore.metaValue(EntityRescore.v2Keys.cursor),
        scored
    )
    let repeatBatch = try EntityRescore.runBatch(database: rescore, keys: EntityRescore.v2Keys)
    checkEqual("rescore pass is idempotent", repeatBatch.selected, 0)
    checkEqual("rescore pass stays at zero applied", repeatBatch.applied, 0)

    // A re-index between reading the lines and writing the rebuild wins.
    let reindexed = "synthetic-rescore-reindexed"
    try register(rescore, id: reindexed, created: createdA)
    _ = try rescore.saveOCR(
        assetID: reindexed,
        lines: [("Jan 1 2026", 0.9, 0.05, 0.04, 0.40, 0.05)],
        engine: "synthetic",
        languages: "synthetic"
    )
    try rescore.markIndexed(
        reindexed, sourceGuess: nil, sourceConfidence: nil,
        usefulnessScore: nil, usefulnessReason: nil
    )
    let staleInput = try rescore.rescoreInput(assetID: reindexed)
    check("rescore reads stored lines", staleInput != nil)
    _ = try rescore.saveOCR(
        assetID: reindexed,
        lines: [("Feb 2 2026", 0.9, 0.05, 0.04, 0.40, 0.05)],
        engine: "synthetic",
        languages: "synthetic"
    )
    try rescore.markIndexed(
        reindexed, sourceGuess: nil, sourceConfidence: nil,
        usefulnessScore: 0.42, usefulnessReason: "mixed signals"
    )
    let staleUpdate = staleInput.map { [EntityRescore.rescore($0)] } ?? []
    let staleResult = try rescore.applyRescore(staleUpdate)
    checkEqual("rescore drops a write after re-index", staleResult.applied, 0)
    checkEqual("rescore counts the guard skip", staleResult.skipped, 1)
    checkEqual("rescore reports no constraint failure", staleResult.failedIDs.isEmpty, true)
    let reindexedRow = try rescore.reviewRow(assetID: reindexed)
    checkClose("rescore keeps the fresh re-index score", reindexedRow?.score ?? -1, 0.42)
    checkEqual("rescore keeps the fresh re-index reason", reindexedRow?.reason, "mixed signals")

    // A retry between reading the lines and writing the rebuild wins too.
    let retried = "synthetic-rescore-retried"
    try register(rescore, id: retried, created: createdB)
    _ = try rescore.saveOCR(
        assetID: retried,
        lines: [("Mar 3 2026", 0.9, 0.05, 0.04, 0.40, 0.05)],
        engine: "synthetic",
        languages: "synthetic"
    )
    try rescore.markIndexed(
        retried, sourceGuess: nil, sourceConfidence: nil,
        usefulnessScore: nil, usefulnessReason: nil
    )
    let retriedInput = try rescore.rescoreInput(assetID: retried)
    try rescore.resetForRetry(retried)
    let retriedUpdate = retriedInput.map { [EntityRescore.rescore($0)] } ?? []
    checkEqual("rescore drops a write after retry", try rescore.applyRescore(retriedUpdate).applied, 0)
    checkEqual(
        "rescore keeps the retried state",
        try rescore.asset(id: retried)?.state,
        .pending
    )
    let retriedRow = try rescore.reviewRow(assetID: retried)
    check("rescore leaves the retried asset unscored", retriedRow?.score == nil)
} catch {
    check("rescore scratch database", false)
}

// MARK: v2 constraint retry (C-REDERIVE-3)
// Synthetic fixtures only. Forces a foreign-key constraint with an entity that
// references a missing ocr_line id, then proves the asset is retried in a
// bounded sweep instead of being hidden behind the cursor.

do {
    let retryURL = tempDirectory.appendingPathComponent("rescore-retry.sqlite")
    let db = try VaultDatabase(url: retryURL)
    let healthy = "synthetic-retry-a"
    let broken = "synthetic-retry-b"
    try register(db, id: healthy, created: createdA)
    try register(db, id: broken, created: createdB)

    _ = try db.saveOCR(
        assetID: healthy,
        lines: [("Dec 25", 0.9, 0.05, 0.04, 0.40, 0.05)],
        engine: "synthetic",
        languages: "synthetic"
    )
    try db.markIndexed(
        healthy, sourceGuess: nil, sourceConfidence: nil,
        usefulnessScore: nil, usefulnessReason: nil
    )
    let brokenLines = try db.saveOCR(
        assetID: broken,
        lines: [("Jan 5 2026", 0.9, 0.05, 0.04, 0.40, 0.05)],
        engine: "synthetic",
        languages: "synthetic"
    )
    let brokenLineID = brokenLines[0].lineID
    try db.markIndexed(
        broken,
        entities: [ExtractedEntity(kind: .date, value: "Jan 5 2026", lineID: brokenLineID)],
        sourceGuess: nil,
        sourceConfidence: nil,
        usefulnessScore: 0.42,
        usefulnessReason: "mixed signals"
    )
    let snapshotBefore = rescoreSnapshot(retryURL, assetID: broken)
    check("retry snapshot reads the asset", snapshotBefore != nil)
    checkEqual("retry seeds one entity row", snapshotBefore?.entityKinds["date"], 1)
    checkClose(
        "retry seeds the stored score",
        try db.reviewRow(assetID: broken)?.score ?? -1,
        0.42
    )

    // A direct write whose entity references a nonexistent ocr_line row.
    let directInput = try db.rescoreInput(assetID: broken)
    check("retry reads stored lines", directInput != nil)
    let directUpdates = directInput.map { input in
        [RescoreUpdate(
            input: input,
            entities: [ExtractedEntity(kind: .date, value: "Jan 5 2026", lineID: 999_999)],
            score: 0.9,
            reason: "dense text"
        )]
    } ?? []
    let directResult = try db.applyRescore(directUpdates)
    checkEqual("retry reports the constraint failure", directResult.failedIDs, [broken])
    checkEqual("retry applies nothing on a constraint", directResult.applied, 0)
    let snapshotAfterDirect = rescoreSnapshot(retryURL, assetID: broken)
    checkEqual(
        "retry keeps entities after a constraint",
        snapshotAfterDirect?.entityKinds,
        snapshotBefore?.entityKinds
    )
    checkClose(
        "retry keeps the score after a constraint",
        try db.reviewRow(assetID: broken)?.score ?? -1,
        0.42
    )

    func brokenPrepare(_ input: RescoreInput) -> RescoreUpdate {
        if input.assetID == broken {
            return RescoreUpdate(
                input: input,
                entities: [ExtractedEntity(kind: .date, value: "Jan 5 2026", lineID: 999_999)],
                score: 0.9,
                reason: "dense text"
            )
        }
        return EntityRescore.rescore(input)
    }

    let forward = try EntityRescore.advance(
        database: db, keys: EntityRescore.v2Keys, prepare: brokenPrepare
    )
    checkEqual("retry forward considers both assets", forward.selected, 2)
    checkEqual("retry forward applies the healthy asset", forward.applied, 1)
    check("retry forward is not finished", !forward.finished)
    let retryListStored = try db.metaValue(EntityRescore.v2Keys.retry)
    check("retry remembers the constraint failure", retryListStored != nil)
    checkEqual(
        "retry cursor advances past the failed asset",
        try db.entityRescoreCandidates(keys: EntityRescore.v2Keys, limit: 10),
        []
    )
    checkClose(
        "retry leaves the failed asset unchanged until swept",
        try db.reviewRow(assetID: broken)?.score ?? -1,
        0.42
    )

    // A relaunch with the leftover retry list sweeps it again.
    let relaunched = try VaultDatabase(url: retryURL)
    let swept = try EntityRescore.runBatch(database: relaunched, keys: EntityRescore.v2Keys)
    checkEqual("retry sweep applies the failed asset", swept.applied, 1)
    checkEqual("retry sweep attempts one id", swept.retries, 1)
    check("retry sweep finishes the pass", swept.finished)
    checkEqual(
        "retry sweep clears the retry list",
        try relaunched.metaValue(EntityRescore.v2Keys.retry),
        "{}"
    )
    checkEqual(
        "retry sweep records the done marker",
        try relaunched.metaValue(EntityRescore.v2Keys.done),
        "1"
    )
    let healedRow = try relaunched.reviewRow(assetID: broken)
    check("retry sweep writes a score", healedRow?.score != nil)
    checkEqual(
        "retry sweep writes the entity",
        rescoreSnapshot(retryURL, assetID: broken)?.entityKinds["date"],
        1
    )
    checkEqual(
        "retry pass is idempotent",
        try EntityRescore.runBatch(database: relaunched, keys: EntityRescore.v2Keys).applied,
        0
    )
} catch {
    check("rescore retry scratch database", false)
}

// MARK: v2 constraint attempt cap (C-REDERIVE-3)
// An asset that fails every write is dropped after the attempt cap, counted
// once, and the pass terminates.

do {
    let capURL = tempDirectory.appendingPathComponent("rescore-cap.sqlite")
    let db = try VaultDatabase(url: capURL)
    let stuck = "synthetic-cap-a"
    try register(db, id: stuck, created: createdA)
    _ = try db.saveOCR(
        assetID: stuck,
        lines: [("Dec 25", 0.9, 0.05, 0.04, 0.40, 0.05)],
        engine: "synthetic",
        languages: "synthetic"
    )
    try db.markIndexed(
        stuck, sourceGuess: nil, sourceConfidence: nil,
        usefulnessScore: nil, usefulnessReason: nil
    )

    func neverApplies(_ input: RescoreInput) -> RescoreUpdate {
        RescoreUpdate(
            input: input,
            entities: [ExtractedEntity(kind: .date, value: "Dec 25", lineID: 999_999)],
            score: 0.9,
            reason: "dense text"
        )
    }

    let first = try EntityRescore.advance(database: db, keys: EntityRescore.v2Keys, prepare: neverApplies)
    checkEqual("cap forward attempts the asset", first.selected, 1)
    checkEqual("cap forward applies nothing", first.applied, 0)
    check("cap after one failure is not finished", !first.finished)

    let second = try EntityRescore.advance(database: db, keys: EntityRescore.v2Keys, prepare: neverApplies)
    checkEqual("cap sweep retries the asset", second.retries, 1)
    checkEqual("cap second attempt applies nothing", second.applied, 0)
    checkEqual("cap second attempt counts no final failure", second.failed, 0)
    check("cap after two failures is not finished", !second.finished)

    let third = try EntityRescore.advance(database: db, keys: EntityRescore.v2Keys, prepare: neverApplies)
    checkEqual("cap third attempt applies nothing", third.applied, 0)
    checkEqual("cap records the final failure", third.failed, 1)
    check("cap stops after the attempt cap", third.finished)
    checkEqual("cap clears the retry list", try db.metaValue(EntityRescore.v2Keys.retry), "{}")
    checkEqual("cap records the done marker", try db.metaValue(EntityRescore.v2Keys.done), "1")
    let stuckRow = try db.reviewRow(assetID: stuck)
    check("cap leaves the asset unscored", stuckRow?.score == nil)
    check(
        "cap leaves the entities untouched",
        rescoreSnapshot(capURL, assetID: stuck)?.entityKinds.isEmpty == true
    )

    let fourth = try EntityRescore.advance(database: db, keys: EntityRescore.v2Keys, prepare: neverApplies)
    checkEqual("cap pass stays idempotent", fourth.applied, 0)
    check("cap pass stays finished", fourth.finished)
} catch {
    check("rescore cap scratch database", false)
}

// MARK: v2 retry sweep is a bounded batch (C-REDERIVE-3/5)
// Five synthetic assets fail their forward write, so all five are queued. A
// sweep with an injected limit of 2 must attempt at most two ids per
// invocation, leave the rest queued untouched, and only finish once the list
// drains. Aggregate counts only; no id or value is printed.

do {
    let batchURL = tempDirectory.appendingPathComponent("rescore-batch.sqlite")
    let db = try VaultDatabase(url: batchURL)
    let batchIDs = (0..<5).map { "synthetic-batch-\($0)" }
    for (offset, id) in batchIDs.enumerated() {
        try register(db, id: id, created: offset.isMultiple(of: 2) ? createdA : createdB)
        _ = try db.saveOCR(
            assetID: id,
            lines: [("Dec 25", 0.9, 0.05, 0.04, 0.40, 0.05)],
            engine: "synthetic",
            languages: "synthetic"
        )
        try db.markIndexed(
            id, sourceGuess: nil, sourceConfidence: nil,
            usefulnessScore: nil, usefulnessReason: nil
        )
    }

    func forceConstraint(_ input: RescoreInput) -> RescoreUpdate {
        RescoreUpdate(
            input: input,
            entities: [ExtractedEntity(kind: .date, value: "Dec 25", lineID: 999_999)],
            score: 0.9,
            reason: "dense text"
        )
    }

    let forwardBatch = try EntityRescore.advance(database: db, keys: EntityRescore.v2Keys, prepare: forceConstraint)
    checkEqual("batch forward considers every asset", forwardBatch.selected, 5)
    checkEqual("batch forward applies nothing", forwardBatch.applied, 0)
    check("batch forward is not finished", !forwardBatch.finished)

    func queuedRetries() throws -> Int {
        guard let raw = try db.metaValue(EntityRescore.v2Keys.retry),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: Int].self, from: data) else {
            return -1
        }
        return decoded.count
    }

    let firstSweep = try EntityRescore.advance(
        database: db, limit: 2, keys: EntityRescore.v2Keys, prepare: EntityRescore.rescore
    )
    checkEqual("batch first sweep attempts the limit", firstSweep.retries, 2)
    checkEqual("batch first sweep applies the limit", firstSweep.applied, 2)
    checkEqual("batch first sweep leaves the rest queued", try queuedRetries(), 3)
    check("batch first sweep is not finished", !firstSweep.finished)

    let secondSweep = try EntityRescore.advance(
        database: db, limit: 2, keys: EntityRescore.v2Keys, prepare: EntityRescore.rescore
    )
    checkEqual("batch second sweep attempts the limit", secondSweep.retries, 2)
    checkEqual("batch second sweep applies the limit", secondSweep.applied, 2)
    checkEqual("batch second sweep leaves one queued", try queuedRetries(), 1)
    check("batch second sweep is not finished", !secondSweep.finished)

    let thirdSweep = try EntityRescore.advance(
        database: db, limit: 2, keys: EntityRescore.v2Keys, prepare: EntityRescore.rescore
    )
    checkEqual("batch third sweep attempts the remainder", thirdSweep.retries, 1)
    checkEqual("batch third sweep applies the remainder", thirdSweep.applied, 1)
    checkEqual("batch third sweep clears the queue", try queuedRetries(), 0)
    check("batch third sweep finishes the pass", thirdSweep.finished)
    checkEqual(
        "batch records the done marker after the last sweep",
        try db.metaValue(EntityRescore.v2Keys.done),
        "1"
    )
    checkEqual(
        "batch sweeps applied every asset",
        firstSweep.applied + secondSweep.applied + thirdSweep.applied,
        5
    )
    var scoredEveryAsset = 0
    for id in batchIDs {
        if try db.reviewRow(assetID: id)?.score != nil { scoredEveryAsset += 1 }
    }
    checkEqual("batch sweep scores every asset", scoredEveryAsset, 5)
} catch {
    check("rescore batch scratch database", false)
}

// MARK: v3 key isolation (versioned re-derivation)
// A completed v2 pass must not hide the stale rows v3 exists to rewrite, and v3
// must never reset, rewrite, or delete the v2 record. Scratch database,
// synthetic lines, counts and booleans only.

do {
    checkEqual("v2 done key pinned", EntityRescore.v2Keys.done, "entities_rescored_v2")
    checkEqual(
        "v2 cursor key pinned",
        EntityRescore.v2Keys.cursor,
        "entities_rescored_v2_cursor"
    )
    checkEqual("v2 retry key pinned", EntityRescore.v2Keys.retry, "entities_rescored_v2_retry")
    checkEqual("v3 done key pinned", EntityRescore.v3Keys.done, "entities_rescored_v3")
    checkEqual(
        "v3 cursor key pinned",
        EntityRescore.v3Keys.cursor,
        "entities_rescored_v3_cursor"
    )
    checkEqual("v3 retry key pinned", EntityRescore.v3Keys.retry, "entities_rescored_v3_retry")
    checkEqual("active generation is v3", EntityRescore.activeKeys, EntityRescore.v3Keys)

    let versionURL = tempDirectory.appendingPathComponent("rescore-version.sqlite")
    let db = try VaultDatabase(url: versionURL)
    let versionA = "synthetic-version-a"
    let versionB = "synthetic-version-b"
    try register(db, id: versionA, created: createdA)
    try register(db, id: versionB, created: createdB)
    for id in [versionA, versionB] {
        let lines = try db.saveOCR(
            assetID: id,
            lines: [
                ("Due 2026-12-13", 0.9, 0.05, 0.04, 0.90, 0.05),
                ("Status 9:41", 0.9, 0.05, 0.10, 0.40, 0.05),
            ],
            engine: "synthetic",
            languages: "synthetic"
        )
        // What the v2 pass stored for these lines: two detector spans, one of
        // them a clock that v3 generation cannot produce.
        try db.markIndexed(
            id,
            entities: [
                ExtractedEntity(kind: .date, value: "Due 2026-12-13", lineID: lines[0].lineID),
                ExtractedEntity(kind: .date, value: "9:41", lineID: lines[1].lineID),
            ],
            sourceGuess: nil,
            sourceConfidence: nil,
            usefulnessScore: nil,
            usefulnessReason: nil
        )
    }
    checkEqual(
        "version fixture seeds two stale date rows",
        rescoreSnapshot(versionURL, assetID: versionA)?.entityKinds["date"],
        2
    )

    // A completed v2 pass: done marker, cursor at the last id, drained retry list.
    try db.setMetaValue(EntityRescore.v2Keys.done, "1")
    try db.setMetaValue(EntityRescore.v2Keys.cursor, versionB)
    try db.setMetaValue(EntityRescore.v2Keys.retry, "{}")

    checkEqual(
        "v2 done marker does not short-circuit v3",
        try db.entityRescoreCandidates(limit: 10),
        [versionA, versionB]
    )
    checkEqual(
        "v3 selection ignores the v2 marker",
        try db.entityRescoreCandidates(keys: EntityRescore.v3Keys, limit: 10),
        [versionA, versionB]
    )

    let v3Forward = try EntityRescore.runBatch(database: db)
    checkEqual("v3 forward selects both assets", v3Forward.selected, 2)
    checkEqual("v3 forward applies both assets", v3Forward.applied, 2)
    let v3Sweep = try EntityRescore.runBatch(database: db)
    check("v3 records its done marker", v3Sweep.finished)
    checkEqual("v3 done marker stored", try db.metaValue(EntityRescore.v3Keys.done), "1")
    checkEqual(
        "v3 cursor stops at the last id",
        try db.metaValue(EntityRescore.v3Keys.cursor),
        versionB
    )
    checkEqual("v3 retry list drained", try db.metaValue(EntityRescore.v3Keys.retry), "{}")
    checkEqual(
        "v3 rewrites the stale rows with one date",
        rescoreSnapshot(versionURL, assetID: versionA)?.entityKinds["date"],
        1
    )

    // The v2 record is readable and untouched after the v3 pass.
    checkEqual("v3 leaves the v2 done marker", try db.metaValue(EntityRescore.v2Keys.done), "1")
    checkEqual("v3 leaves the v2 cursor", try db.metaValue(EntityRescore.v2Keys.cursor), versionB)
    checkEqual("v3 leaves the v2 retry list", try db.metaValue(EntityRescore.v2Keys.retry), "{}")
    checkEqual(
        "v2 marker still short-circuits v2",
        try db.entityRescoreCandidates(keys: EntityRescore.v2Keys, limit: 10),
        []
    )

    // Re-running the completed v3 pass is a no-op.
    let v3Repeat = try EntityRescore.runBatch(database: db)
    checkEqual("v3 pass is idempotent", v3Repeat.selected, 0)
    checkEqual("v3 pass stays at zero applied", v3Repeat.applied, 0)
    check("v3 pass stays finished", v3Repeat.finished)
    checkEqual(
        "v3 rerun leaves the v3 cursor",
        try db.metaValue(EntityRescore.v3Keys.cursor),
        versionB
    )
} catch {
    check("rescore version scratch database", false)
}

// MARK: Phase 4 cleanup helpers (raw reads; counts only)

/// Per-table row counts for one asset id, straight from the scratch file. Used
/// by the cleanup checks to prove row removal and that cards survive. Counts
/// only: no text, no identifier is returned.
func cleanupRowCounts(_ url: URL, assetID: String) -> [String: Int]? {
    var handle: OpaquePointer?
    guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
          let handle else { return nil }
    defer { sqlite3_close(handle) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    let queries: [(String, String)] = [
        ("asset", "SELECT COUNT(*) FROM asset WHERE id = ?"),
        ("ocr_line", "SELECT COUNT(*) FROM ocr_line WHERE asset_id = ?"),
        ("card", "SELECT COUNT(*) FROM card WHERE asset_id = ?"),
        ("asset_entity", "SELECT COUNT(*) FROM asset_entity WHERE asset_id = ?"),
        ("asset_decision", "SELECT COUNT(*) FROM asset_decision WHERE asset_id = ?"),
        ("search_fts", "SELECT COUNT(*) FROM search_fts WHERE asset_id = ?"),
        ("search_trigram", "SELECT COUNT(*) FROM search_trigram WHERE asset_id = ?"),
    ]
    var counts: [String: Int] = [:]
    for (name, sql) in queries {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { return nil }
        _ = assetID.withCString {
            sqlite3_bind_text(statement, 1, $0, -1, transient)
        }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            sqlite3_finalize(statement)
            return nil
        }
        counts[name] = Int(sqlite3_column_int(statement, 0))
        sqlite3_finalize(statement)
    }
    return counts
}

/// Inserts a card row the way a legacy or damaged vault could hold one:
/// `createCard` validation drops empty values, so the cleanup content rule is
/// exercised through raw rows. Synthetic ids only; no card value is printed.
@discardableResult
func insertRawCard(
    _ url: URL,
    assetID: String,
    cardID: String,
    body: String,
    fieldsJSON: String,
    kind: String = "note",
    createdAt: Int64 = 1
) -> Bool {
    var handle: OpaquePointer?
    guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
          let handle else { return false }
    defer { sqlite3_close(handle) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    let sql = """
    INSERT INTO card (id, asset_id, kind, title, body, fields_json, created_at, updated_at)
    VALUES (?, ?, ?, NULL, ?, ?, ?, ?)
    """
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
          let statement else { return false }
    defer { sqlite3_finalize(statement) }
    _ = cardID.withCString { sqlite3_bind_text(statement, 1, $0, -1, transient) }
    _ = assetID.withCString { sqlite3_bind_text(statement, 2, $0, -1, transient) }
    _ = kind.withCString { sqlite3_bind_text(statement, 3, $0, -1, transient) }
    _ = body.withCString { sqlite3_bind_text(statement, 4, $0, -1, transient) }
    _ = fieldsJSON.withCString { sqlite3_bind_text(statement, 5, $0, -1, transient) }
    sqlite3_bind_int64(statement, 6, createdAt)
    sqlite3_bind_int64(statement, 7, createdAt)
    return sqlite3_step(statement) == SQLITE_DONE
}

/// The empty-card shape a damaged vault could hold: no body, `{}` fields.
@discardableResult
func insertLegacyEmptyCard(_ url: URL, assetID: String) -> Bool {
    insertRawCard(
        url,
        assetID: assetID,
        cardID: "synthetic-legacy-empty-card",
        body: "",
        fieldsJSON: "{}"
    )
}

/// Recording fake for the ordered cleanup run (C4-1/C4-3/C4-4/C4-8). It counts
/// side effects and records fixed event names only; no identifier, OCR text, or
/// card value is ever printed.
final class CleanupRunRecorder {
    var events: [String] = []
    var markerWrites = 0
    var deleteCalls = 0
    var deletedIDs: [String] = []
    var rowRemovalCalls = 0
    var removedIDs: [String] = []
    var clearCalls = 0
    var markerPresent = false
    var accessGranted = true
    var verifyPasses = true
    var presenceCalls = 0
    var presenceBefore: [String: Bool] = [:]
    var presenceAfter: [String: Bool]?
    var deleteOutcome: CleanupDeleteOutcome = .deleted
    var rowRemoval = CleanupRowRemoval()
    var clearSucceeds = true

    func environment() -> CleanupRunEnvironment {
        CleanupRunEnvironment(
            accessGranted: {
                self.events.append("access")
                return self.accessGranted
            },
            markerExists: {
                self.events.append("marker")
                return self.markerPresent
            },
            verifySnapshot: {
                self.events.append("verify")
                return self.verifyPasses
            },
            writeMarker: { _ in
                self.events.append("write")
                self.markerWrites += 1
                self.markerPresent = true
            },
            presence: { _ in
                self.events.append("presence")
                self.presenceCalls += 1
                if self.presenceCalls == 1 { return self.presenceBefore }
                return self.presenceAfter
            },
            delete: { identifiers in
                self.events.append("delete")
                self.deleteCalls += 1
                self.deletedIDs = identifiers
                return self.deleteOutcome
            },
            removeRows: { identifiers in
                self.events.append("remove")
                self.rowRemovalCalls += 1
                self.removedIDs = identifiers
                return self.rowRemoval
            },
            clearMarker: {
                self.events.append("clear")
                self.clearCalls += 1
                if self.clearSucceeds { self.markerPresent = false }
                return !self.markerPresent
            }
        )
    }
}

// MARK: Phase 4 cleanup (C-DEL-1…7)
// Synthetic fixtures only. Proves eligibility, the candidate query, the review
// snapshot, the interrupted-batch marker, PhotoKit-result classification,
// aggregate counts, fixed copy, and row removal (asset + FTS in one
// transaction; cards survive). No PhotoKit call, no network path, no real data.

// R1 content rule: eligibility is reviewable content only. Decision and score
// never grant or deny; a damaged card is content-free; OCR wins independently.
check("content: non-whitespace OCR text counts",
      CleanupContent.hasReviewableContent(lines: ["Synthetic line"], cards: []))
check("content: whitespace-only OCR text does not count",
      !CleanupContent.hasReviewableContent(lines: [" \n\t "], cards: []))
check("content: an empty OCR list is zero content",
      !CleanupContent.hasReviewableContent(lines: [], cards: []))
check("content: empty/whitespace lines alone are zero content",
      !CleanupContent.hasReviewableContent(lines: ["", "   "], cards: []))
check("content: a non-empty saved card counts with no OCR",
      CleanupContent.hasReviewableContent(
        lines: [], cards: [syntheticCard(body: "Synthetic body", fields: [:])]
      ))
check("content: OCR counts beside a whitespace-only card",
      CleanupContent.hasReviewableContent(
        lines: ["Synthetic line"],
        cards: [syntheticCard(body: "  ", fields: [:])]
      ))
check("content: decision is not part of the rule", {
    let kept = CleanupCandidate(
        assetID: "synthetic-content-kept", createdAt: nil, score: 0.9,
        decision: .keep, lineCount: 1, cardCount: 0,
        hasOCRText: true, hasCardContent: false)
    let review = CleanupCandidate(
        assetID: "synthetic-content-review", createdAt: nil, score: 0.5,
        decision: .review, lineCount: 1, cardCount: 0,
        hasOCRText: true, hasCardContent: false)
    let unlabeled = CleanupCandidate(
        assetID: "synthetic-content-none", createdAt: nil, score: nil,
        decision: nil, lineCount: 0, cardCount: 1,
        hasOCRText: false, hasCardContent: true)
    return kept.hasContent && review.hasContent && unlabeled.hasContent
}())
check("content: zero-content decisions are still zero-content", {
    for decision in [ReviewDecision.discard, .review, .keep, nil] {
        let candidate = CleanupCandidate(
            assetID: "synthetic-content-zero", createdAt: nil, score: 0.9,
            decision: decision, lineCount: 0, cardCount: 0,
            hasOCRText: false, hasCardContent: false)
        if candidate.hasContent || candidate.isSelectable { return false }
    }
    return true
}())
check("content: an OCR line and a damaged card stay eligible via OCR",
      CleanupContent.hasReviewableContent(
        lines: ["Synthetic line"],
        cards: [syntheticCard(body: "  ", fields: ["merchant": " "])]
      ))

// Card content guard (spec §3.2): body or a non-empty field, nothing else.
func syntheticCard(body: String, fields: [String: String]) -> CaptureCard {
    CaptureCard(
        id: "synthetic-cleanup-card",
        assetID: "synthetic-cleanup-card-asset",
        kind: .note,
        title: nil,
        body: body,
        fields: fields,
        sourceDate: nil,
        sourceApp: nil,
        createdAt: Date(timeIntervalSince1970: 0),
        updatedAt: Date(timeIntervalSince1970: 0)
    )
}
check(
    "card content: body counts",
    Cleanup.cardHasContent(syntheticCard(body: "Synthetic body", fields: [:]))
)
check(
    "card content: a field counts",
    Cleanup.cardHasContent(syntheticCard(body: "", fields: ["merchant": "Example"]))
)
check(
    "card content: whitespace body and empty field do not",
    !Cleanup.cardHasContent(syntheticCard(body: "   \n", fields: ["merchant": " "]))
)

do {
    let cleanupURL = tempDirectory.appendingPathComponent("cleanup.sqlite")
    let db = try VaultDatabase(url: cleanupURL)

    let cNC = "synthetic-cleanup-nc"          // class A: discard + text
    let cKeep = "synthetic-cleanup-keep"      // keep: excluded
    let cReview = "synthetic-cleanup-review"  // review: excluded
    let cUnscored = "synthetic-cleanup-unscored" // card, no score: held
    let cClassB = "synthetic-cleanup-classb"  // class B
    let cBoth = "synthetic-cleanup-both"      // classes A and B
    let cDiscardCard = "synthetic-cleanup-discardcard" // A and B, no text
    let cEmptyCard = "synthetic-cleanup-emptycard" // empty card: excluded
    let cNoContent = "synthetic-cleanup-nocontent" // excluded
    let cPending = "synthetic-cleanup-pending" // not indexed: excluded
    let cRemove = "synthetic-cleanup-remove"  // row-removal fixture
    // C4-6 parity fixtures: raw cards a damaged vault could hold.
    let cFieldEmpty = "synthetic-cleanup-fieldempty"     // "" field value: no content
    let cWhitespaceBody = "synthetic-cleanup-wsbody"     // whitespace body: no content
    let cFieldValue = "synthetic-cleanup-fieldvalue"     // whitespace body + real field
    // C4-9 fixtures: rows that will not decode. Registered and indexed before
    // the baseline read, damaged cards inserted after it, so none may disturb
    // the valid candidate list.
    let cDamagedCard = "synthetic-cleanup-damaged-card"   // malformed fields_json
    let cBadKindCard = "synthetic-cleanup-badkind-card"   // unknown kind
    let cBadDateCard = "synthetic-cleanup-baddate-card"   // unreadable timestamp
    let cReadablePlusDamaged = "synthetic-cleanup-readable-damaged" // 1 good, 1 damaged

    let base = Date(timeIntervalSince1970: 1_767_369_600)
    func day(_ offset: Int) -> Date { base.addingTimeInterval(Double(offset) * 3_600) }

    for (id, offset) in [
        (cNC, 0), (cKeep, 1), (cReview, 2), (cUnscored, 3), (cClassB, 4),
        (cBoth, 5), (cDiscardCard, 6), (cEmptyCard, 7), (cNoContent, 8),
        (cRemove, 10), (cFieldEmpty, 12), (cWhitespaceBody, 13), (cFieldValue, -1),
        (cDamagedCard, 20), (cBadKindCard, 21), (cBadDateCard, 22),
        (cReadablePlusDamaged, -2),
    ] {
        try register(db, id: id, created: day(offset))
    }
    try register(db, id: cPending, created: day(9))

    let ncLines = try db.saveOCR(
        assetID: cNC,
        lines: [
            ("Synthetic cleanup alpha line", 0.9, 0.05, 0.04, 0.90, 0.05),
            ("Synthetic cleanup beta line", 0.9, 0.05, 0.10, 0.90, 0.05),
            ("Synthetic cleanup gamma line", 0.9, 0.05, 0.16, 0.90, 0.05),
        ],
        engine: "synthetic",
        languages: "synthetic"
    )
    checkEqual("cleanup fixture stores three lines", ncLines.count, 3)
    for id in [cKeep, cReview, cBoth] {
        _ = try db.saveOCR(
            assetID: id,
            lines: [("Synthetic cleanup \(id) line", 0.9, 0.05, 0.04, 0.90, 0.05)],
            engine: "synthetic",
            languages: "synthetic"
        )
    }
    _ = try db.saveOCR(
        assetID: cRemove,
        lines: [
            ("Synthetic cleanup remove line", 0.9, 0.05, 0.04, 0.90, 0.05),
            ("zzzcleanuptoken synthetic unique line", 0.9, 0.05, 0.10, 0.90, 0.05),
        ],
        engine: "synthetic",
        languages: "synthetic"
    )

    try db.markIndexed(cNC, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: 0.2, usefulnessReason: "mixed signals")
    try db.markIndexed(cKeep, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: 0.9, usefulnessReason: "dense text")
    try db.markIndexed(cReview, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: 0.5, usefulnessReason: "mixed signals")
    try db.markIndexed(cUnscored, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: nil, usefulnessReason: nil)
    try db.markIndexed(cClassB, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: 0.7, usefulnessReason: "dense text")
    try db.markIndexed(cBoth, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: 0.8, usefulnessReason: "dense text")
    try db.markIndexed(cDiscardCard, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: 0.6, usefulnessReason: "mixed signals")
    try db.markIndexed(cEmptyCard, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: 0.5, usefulnessReason: "mixed signals")
    try db.markIndexed(cNoContent, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: 0.4, usefulnessReason: "mixed signals")
    try db.markIndexed(cRemove, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: 0.3, usefulnessReason: "mixed signals")
    try db.markIndexed(cFieldEmpty, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: 0.5, usefulnessReason: "mixed signals")
    try db.markIndexed(cWhitespaceBody, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: 0.5, usefulnessReason: "mixed signals")
    try db.markIndexed(cFieldValue, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: 0.55, usefulnessReason: "mixed signals")
    try db.markIndexed(cDamagedCard, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: 0.5, usefulnessReason: "mixed signals")
    try db.markIndexed(cBadKindCard, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: 0.5, usefulnessReason: "mixed signals")
    try db.markIndexed(cBadDateCard, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: 0.5, usefulnessReason: "mixed signals")
    try db.markIndexed(cReadablePlusDamaged, sourceGuess: nil, sourceConfidence: nil,
                       usefulnessScore: 0.5, usefulnessReason: "mixed signals")

    try db.setDecision(.discard, forAsset: cNC)
    try db.setDecision(.keep, forAsset: cKeep)
    try db.setDecision(.review, forAsset: cReview)
    try db.setDecision(.discard, forAsset: cBoth)
    try db.setDecision(.discard, forAsset: cDiscardCard)
    try db.setDecision(.discard, forAsset: cNoContent)
    try db.setDecision(.discard, forAsset: cPending)
    try db.setDecision(.keep, forAsset: cRemove)
    try db.setDecision(.discard, forAsset: cFieldEmpty)
    try db.setDecision(.discard, forAsset: cWhitespaceBody)
    try db.setDecision(.discard, forAsset: cFieldValue)
    try db.setDecision(.discard, forAsset: cBadKindCard)
    try db.setDecision(.discard, forAsset: cBadDateCard)

    _ = try db.createCard(assetID: cKeep, kind: .note, body: "Synthetic keep body")
    _ = try db.createCard(assetID: cUnscored, kind: .note, body: "Synthetic unscored body")
    _ = try db.createCard(assetID: cClassB, kind: .note, body: "Synthetic class B body")
    _ = try db.createCard(assetID: cBoth, kind: .note, body: "Synthetic both card body")
    _ = try db.createCard(assetID: cDiscardCard, kind: .quote, body: "Synthetic discard card body")
    _ = try db.createCard(assetID: cRemove, kind: .note, body: "Synthetic remove card body")
    check(
        "cleanup fixture writes a legacy empty card",
        insertLegacyEmptyCard(cleanupURL, assetID: cEmptyCard)
    )
    // C4-6: cards SQL must not over-count. An empty-valued field object and a
    // whitespace-only body are card rows without content.
    check(
        "cleanup fixture writes an empty-valued field card",
        insertRawCard(
            cleanupURL, assetID: cFieldEmpty, cardID: "synthetic-cleanup-fieldempty-card",
            body: "", fieldsJSON: #"{"merchant":""}"#
        )
    )
    check(
        "cleanup fixture writes a whitespace-body card",
        insertRawCard(
            cleanupURL, assetID: cWhitespaceBody, cardID: "synthetic-cleanup-wsbody-card",
            body: " \n\t ", fieldsJSON: "{}"
        )
    )
    check(
        "cleanup fixture writes a field-valued card with a whitespace body",
        insertRawCard(
            cleanupURL, assetID: cFieldValue, cardID: "synthetic-cleanup-fieldvalue-card",
            body: "  \n ", fieldsJSON: #"{"merchant":"Example"}"#
        )
    )

    // R1 candidate query + exact counts. Every reviewable decision class is
    // eligible; decision/score never gate. No-content rows are excluded and
    // counted separately.
    let countsBefore = try db.cleanupCounts()
    checkEqual("cleanup counts: indexed", countsBefore.indexed, 17)
    checkEqual("cleanup counts: ready", countsBefore.ready, 9)
    checkEqual("cleanup counts: saved-card screenshots", countsBefore.savedCards, 7)
    checkEqual("cleanup counts: not useful", countsBefore.notUseful, 4)
    checkEqual("cleanup counts: not useful with cards", countsBefore.notUsefulCards, 3)
    checkEqual("cleanup counts: in a card", countsBefore.inCard, 7)
    checkEqual("cleanup counts: in a card and kept", countsBefore.inCardKept, 2)
    checkEqual("cleanup counts: kept", countsBefore.kept, 2)
    checkEqual("cleanup counts: no content", countsBefore.noContent, 8)
    checkEqual(
        "cleanup counts: ready and no-content partition indexed",
        countsBefore.ready + countsBefore.noContent, countsBefore.indexed
    )
    checkEqual(
        "cleanup counts: filter totals",
        [countsBefore.total(for: .all), countsBefore.total(for: .notUseful),
         countsBefore.total(for: .inCard), countsBefore.total(for: .noContent)],
        [9, 4, 7, 8]
    )
    checkEqual(
        "cleanup counts: eligible non-Kept per filter",
        [countsBefore.eligibleNonKept(for: .all),
         countsBefore.eligibleNonKept(for: .notUseful),
         countsBefore.eligibleNonKept(for: .inCard),
         countsBefore.eligibleNonKept(for: .noContent)],
        [7, 4, 5, 8]
    )

    let firstPage = try db.cleanupPage(filter: .all, after: nil, limit: 200)
    let candidates = firstPage.candidates
    checkEqual("cleanup page: exact ready count", candidates.count, countsBefore.ready)
    check(
        "cleanup page: first page reports no more at limit 200",
        !firstPage.hasMore
    )
    checkEqual(
        "cleanup page: newest first with local-id tie-break",
        candidates.map(\.assetID),
        [cRemove, cDiscardCard, cBoth, cClassB, cUnscored, cReview, cKeep, cNC,
         cFieldValue]
    )
    check(
        "cleanup page: every returned row has reviewable content",
        candidates.allSatisfy(\.hasContent)
    )
    let byCandidate = Dictionary(uniqueKeysWithValues: candidates.map { ($0.assetID, $0) })
    checkEqual(
        "cleanup candidate: keep with text is eligible and Kept",
        byCandidate[cKeep]?.isKept, true
    )
    checkEqual(
        "cleanup candidate: review with text is eligible",
        byCandidate[cReview]?.decision, .review
    )
    checkEqual(
        "cleanup candidate: scoreless card is eligible",
        byCandidate[cUnscored]?.decision, nil
    )
    checkEqual(
        "cleanup candidate: discard text reasons",
        byCandidate[cNC]?.reasons, [.markedNotUseful]
    )
    checkEqual(
        "cleanup candidate: both-reason asset",
        byCandidate[cBoth]?.reasons, [.markedNotUseful, .savedInCard]
    )
    checkEqual(
        "cleanup candidate: card-only reasons",
        byCandidate[cClassB]?.reasons, [.savedInCard]
    )
    checkEqual("cleanup candidate: text line count", byCandidate[cNC]?.lineCount, 3)
    checkEqual("cleanup candidate: card count", byCandidate[cClassB]?.cardCount, 1)
    checkEqual(
        "cleanup candidate: content flags agree with the text rule",
        byCandidate[cNC]?.hasOCRText, true
    )
    checkEqual(
        "cleanup candidate: card flag agrees with the card rule",
        byCandidate[cClassB]?.hasCardContent, true
    )
    check(
        "cleanup candidate: no content row is excluded",
        !candidates.contains { $0.assetID == cNoContent || $0.assetID == cEmptyCard }
    )
    check(
        "cleanup candidate: unindexed row is excluded",
        !candidates.contains { $0.assetID == cPending }
    )
    check(
        "cleanup candidate: whitespace-only rows are zero-content",
        !candidates.contains {
            $0.assetID == cWhitespaceBody || $0.assetID == cFieldEmpty
        }
    )
    checkEqual(
        "cleanup candidate: a real field value counts under a whitespace body",
        byCandidate[cFieldValue]?.cardCount, 1
    )
    checkEqual(
        "cleanup candidate: field-valued card reason set",
        byCandidate[cFieldValue]?.reasons, [.markedNotUseful, .savedInCard]
    )
    var cardCountParity = true
    for candidate in candidates {
        let liveCount = try db.readableCards(assetID: candidate.assetID)
            .filter(Cleanup.cardHasContent).count
        if liveCount != candidate.cardCount { cardCountParity = false }
    }
    check(
        "cleanup page: every card count matches the Swift content rule",
        cardCountParity
    )

    // Filter-specific pages. The SQL total and the paged row set agree.
    let notUsefulPage = try db.cleanupPage(filter: .notUseful, after: nil, limit: 200)
    checkEqual(
        "cleanup page: Not useful filter rows",
        notUsefulPage.candidates.map(\.assetID),
        [cDiscardCard, cBoth, cNC, cFieldValue]
    )
    checkEqual(
        "cleanup page: Not useful count agrees",
        notUsefulPage.candidates.count, countsBefore.notUseful
    )
    let inCardPage = try db.cleanupPage(filter: .inCard, after: nil, limit: 200)
    checkEqual(
        "cleanup page: In a card filter rows",
        inCardPage.candidates.map(\.assetID),
        [cRemove, cDiscardCard, cBoth, cClassB, cUnscored, cKeep, cFieldValue]
    )
    checkEqual(
        "cleanup page: In a card count agrees",
        inCardPage.candidates.count, countsBefore.inCard
    )
    let noContentPage = try db.cleanupPage(filter: .noContent, after: nil, limit: 200)
    checkEqual(
        "cleanup page: No text filter count agrees",
        noContentPage.candidates.count, countsBefore.noContent
    )
    check(
        "cleanup page: No text rows are all zero-content",
        noContentPage.candidates.allSatisfy { !$0.hasContent && !$0.isSelectable }
    )
    check(
        "cleanup page: No text rows include the no-content decisions",
        noContentPage.candidates.contains { $0.assetID == cNoContent }
            && noContentPage.candidates.contains { $0.assetID == cNoContent }
    )

    // Keyset paging, page size, cursor, and equal-date tie-break.
    let pageA = try db.cleanupPage(filter: .all, after: nil, limit: 4)
    checkEqual(
        "cleanup paging: first page newest four",
        pageA.candidates.map(\.assetID),
        [cRemove, cDiscardCard, cBoth, cClassB]
    )
    check("cleanup paging: first page has more", pageA.hasMore)
    check("cleanup paging: first page has a cursor", pageA.nextCursor != nil)
    let pageB = try db.cleanupPage(filter: .all, after: pageA.nextCursor, limit: 4)
    checkEqual(
        "cleanup paging: second page continues without overlap",
        pageB.candidates.map(\.assetID),
        [cUnscored, cReview, cKeep, cNC]
    )
    check("cleanup paging: second page has more", pageB.hasMore)
    let pageC = try db.cleanupPage(filter: .all, after: pageB.nextCursor, limit: 4)
    checkEqual(
        "cleanup paging: final page holds the remainder",
        pageC.candidates.map(\.assetID), [cFieldValue]
    )
    check("cleanup paging: final page reports no more", !pageC.hasMore)
    check("cleanup paging: final page has no cursor", pageC.nextCursor == nil)
    checkEqual(
        "cleanup paging: concatenated pages equal the full order",
        pageA.candidates.map(\.assetID) + pageB.candidates.map(\.assetID)
            + pageC.candidates.map(\.assetID),
        candidates.map(\.assetID)
    )
    let limited = try db.cleanupPage(filter: .all, after: nil, limit: 2)
    checkEqual("cleanup page: limit is honoured", limited.candidates.count, 2)
    checkEqual(
        "cleanup page: limit keeps the newest eligible rows",
        limited.candidates.map(\.assetID), [cRemove, cDiscardCard]
    )
    let capped = try db.cleanupPage(filter: .all, after: nil, limit: 999)
    checkEqual(
        "cleanup page: limit clamps to the page size",
        capped.candidates.count, countsBefore.ready
    )

    // Review snapshot (C-DEL-2).
    let ncCandidate = byCandidate[cNC]!
    let ncLinesStored = try db.lines(assetID: cNC)
    let ncCardsStored = try db.cards(assetID: cNC)
    let ncItem = CleanupBatchRules.make(
        candidate: ncCandidate, lines: ncLinesStored, cards: ncCardsStored
    )
    check("snapshot: eligible candidate snapshots", ncItem != nil)
    checkEqual("snapshot: full OCR lines kept", ncItem?.ocrLines.count, 3)
    checkEqual("snapshot: item card count", ncItem?.cardCount, 0)
    check(
        "snapshot: current when nothing changed",
        ncItem.map {
            CleanupBatchRules.isCurrent(
                $0, candidate: ncCandidate, lines: ncLinesStored, cards: ncCardsStored
            )
        } ?? false
    )
    check(
        "snapshot: stale when a line changes",
        ncItem.map {
            CleanupBatchRules.isCurrent(
                $0, candidate: ncCandidate, lines: Array(ncLinesStored.dropLast()),
                cards: ncCardsStored
            )
        } == false
    )
    check(
        "snapshot: stale when the candidate is gone",
        ncItem.map {
            CleanupBatchRules.isCurrent($0, candidate: nil, lines: ncLinesStored,
                                        cards: ncCardsStored)
        } == false
    )
    check(
        "snapshot: stale when a card appears",
        ncItem.map {
            CleanupBatchRules.isCurrent(
                $0, candidate: ncCandidate, lines: ncLinesStored,
                cards: [syntheticCard(body: "Synthetic late card", fields: [:])]
            )
        } == false
    )
    let zeroContentItem = CleanupBatchRules.make(
        candidate: CleanupCandidate(
            assetID: "synthetic-cleanup-nothing",
            createdAt: nil,
            score: 0.5,
            decision: .discard,
            lineCount: 0,
            cardCount: 0,
            hasOCRText: false,
            hasCardContent: false
        ),
        lines: [],
        cards: [syntheticCard(body: "", fields: [:])]
    )
    check(
        "snapshot: a legacy zero-content row can be shown but not deleted",
        zeroContentItem != nil
            && !CleanupBatchRules.hasReviewableContent(zeroContentItem!)
            && !CleanupBatch(items: [zeroContentItem!]).isReviewable
    )
    let classBItem = try byCandidate[cClassB].flatMap {
        CleanupBatchRules.make(
            candidate: $0,
            lines: try db.lines(assetID: cClassB),
            cards: try db.cards(assetID: cClassB)
        )
    }
    check("snapshot: card-only asset reviewable", classBItem != nil)
    checkEqual("snapshot: card-only has no OCR lines", classBItem?.ocrLines.count, 0)

    // C4-9: one damaged card must not abort the C0 read. A row that cannot
    // decode is content-free for counting and review — never an outage, never
    // eligibility through card content, never a trap.
    check(
        "C4-9 fixture writes a malformed fields_json card",
        insertRawCard(
            cleanupURL, assetID: cDamagedCard,
            cardID: "synthetic-cleanup-damaged-card-row",
            body: "Synthetic damaged body",
            fieldsJSON: #"{"merchant":"Example""#  // truncated JSON, not decodable
        )
    )
    check(
        "C4-9 fixture writes an unknown-kind card",
        insertRawCard(
            cleanupURL, assetID: cBadKindCard,
            cardID: "synthetic-cleanup-badkind-card-row",
            body: "Synthetic unknown-kind body",
            fieldsJSON: "{}",
            kind: "synthetic-unknown-kind"
        )
    )
    check(
        "C4-9 fixture writes an unreadable-date card",
        insertRawCard(
            cleanupURL, assetID: cBadDateCard,
            cardID: "synthetic-cleanup-baddate-card-row",
            body: "Synthetic bad-date body",
            fieldsJSON: "{}",
            createdAt: 0
        )
    )
    // The same damage on a text asset that stays eligible for its OCR lines,
    // and a readable card sharing an asset with a damaged one.
    check(
        "C4-9 fixture writes a malformed card on a text asset",
        insertRawCard(
            cleanupURL, assetID: cNC,
            cardID: "synthetic-cleanup-nc-damaged-card",
            body: "Synthetic damaged body",
            fieldsJSON: "not json"
        )
    )
    _ = try db.createCard(
        assetID: cReadablePlusDamaged, kind: .note, body: "Synthetic readable body"
    )
    check(
        "C4-9 fixture writes a damaged card beside a readable one",
        insertRawCard(
            cleanupURL, assetID: cReadablePlusDamaged,
            cardID: "synthetic-cleanup-readable-damaged-row",
            body: "Synthetic damaged body",
            fieldsJSON: #"{"amount":42}"#
        )
    )

    let damagedCandidates = try db.cleanupPage(
        filter: .all, after: nil, limit: 200
    ).candidates
    checkEqual(
        "C4-9: the candidate read succeeds with damaged cards present",
        damagedCandidates.map(\.assetID),
        candidates.map(\.assetID) + [cReadablePlusDamaged]
    )
    checkEqual(
        "C4-9: valid candidates keep their counts",
        damagedCandidates.filter { $0.assetID != cReadablePlusDamaged }.map(\.cardCount),
        candidates.map(\.cardCount)
    )
    check(
        "C4-9: a malformed-card-only asset is not eligible",
        !damagedCandidates.contains { $0.assetID == cDamagedCard }
    )
    check(
        "C4-9: an unknown-kind-only asset is not eligible",
        !damagedCandidates.contains { $0.assetID == cBadKindCard }
    )
    check(
        "C4-9: an unreadable-date-only asset is not eligible",
        !damagedCandidates.contains { $0.assetID == cBadDateCard }
    )
    let damagedByCandidate = Dictionary(
        uniqueKeysWithValues: damagedCandidates.map { ($0.assetID, $0) }
    )
    checkEqual(
        "C4-9: a damaged card on a text asset still yields a text candidate",
        damagedByCandidate[cNC]?.reasons, [.markedNotUseful]
    )
    checkEqual(
        "C4-9: the damaged card adds no candidate card count",
        damagedByCandidate[cNC]?.cardCount, 0
    )
    checkEqual(
        "C4-9: the damaged card leaves the OCR line count",
        damagedByCandidate[cNC]?.lineCount, 3
    )
    checkEqual(
        "C4-9: a readable card beside a damaged one still counts",
        damagedByCandidate[cReadablePlusDamaged]?.cardCount, 1
    )
    checkEqual(
        "C4-9: the readable-plus-damaged asset reasons",
        damagedByCandidate[cReadablePlusDamaged]?.reasons, [.savedInCard]
    )

    let ncCardsAfterDamage = try db.readableCards(assetID: cNC)
    checkEqual("C4-9: review content drops the damaged card", ncCardsAfterDamage.count, 0)
    let ncLinesAfterDamage = try db.lines(assetID: cNC)
    checkEqual("C4-9: review content keeps every OCR line", ncLinesAfterDamage.count, 3)
    let ncItemAfterDamage = damagedByCandidate[cNC].flatMap {
        CleanupBatchRules.make(
            candidate: $0, lines: ncLinesAfterDamage, cards: ncCardsAfterDamage
        )
    }
    check("C4-9: a text asset with a damaged card is reviewable", ncItemAfterDamage != nil)
    checkEqual(
        "C4-9: the snapshot shows zero cards for a damaged card",
        ncItemAfterDamage?.cards.count, 0
    )
    check(
        "C4-9: the candidate and snapshot agree with a damaged card",
        ncItemAfterDamage.map {
            CleanupBatchRules.isCurrent(
                $0, candidate: damagedByCandidate[cNC],
                lines: ncLinesAfterDamage, cards: ncCardsAfterDamage
            )
        } ?? false
    )
    let readableBesideDamaged = try db.readableCards(assetID: cReadablePlusDamaged)
    checkEqual(
        "C4-9: the damaged row is skipped beside the readable one",
        readableBesideDamaged.filter(Cleanup.cardHasContent).count, 1
    )
    var damagedStrictReadThrew = false
    do { _ = try db.cards(assetID: cNC) } catch { damagedStrictReadThrew = true }
    check("C4-9: the strict card read still surfaces a damaged row", damagedStrictReadThrew)
    var damagedParity = true
    for candidate in damagedCandidates {
        let readableContent = try db.readableCards(assetID: candidate.assetID)
            .filter(Cleanup.cardHasContent).count
        if readableContent != candidate.cardCount { damagedParity = false }
    }
    check(
        "C4-9: every candidate count matches the readable-card content rule",
        damagedParity
    )
    let countsAfterDamage = try db.cleanupCounts()
    checkEqual(
        "C4-9: counts equal the readable candidate set",
        countsAfterDamage.ready, damagedCandidates.count
    )
    checkEqual(
        "C4-9: the readable-plus-damaged asset becomes ready by its card",
        countsAfterDamage.ready, countsBefore.ready + 1
    )
    checkEqual(
        "C4-9: no-content count drops by the same one",
        countsAfterDamage.noContent, countsBefore.noContent - 1
    )
    checkEqual(
        "C4-9: damaged-only rows stay in the no-content count",
        countsAfterDamage.noContent,
        countsBefore.noContent - 1
    )
    let damagedReady = try db.cleanupPage(filter: .all, after: nil, limit: 200)
        .candidates
    check(
        "C4-9: damaged-only candidates stay out of every reviewable filter",
        damagedReady.allSatisfy { $0.hasContent }
    )

    // Delete gate after the 2026-12-14 product-owner amendment (C-DEL-2): T1
    // no longer asks for a per-item acknowledgement. The one gate is a
    // non-empty, reviewable batch, so pin `CleanupBatch.isReviewable` at the
    // model level. The pre-confirm re-verification that runs inside the
    // orchestrator is unchanged and still checked below.
    if let ncItem, let classBItem {
        check(
            "gate: a one-item reviewable batch may delete",
            CleanupBatch(items: [ncItem]).isReviewable
        )
        check(
            "gate: an N-item reviewable batch may delete",
            CleanupBatch(items: [ncItem, classBItem]).isReviewable
        )
        check(
            "gate: an empty batch may not delete",
            !CleanupBatch(items: []).isReviewable
        )
        let noContentItem = CleanupBatchItem(
            assetID: "synthetic-cleanup-gate-no-content",
            decision: nil,
            reasons: [],
            lineCount: 0,
            cardCount: 0,
            ocrLines: [],
            cards: []
        )
        check(
            "gate: one no-content item blocks the whole batch",
            !CleanupBatch(items: [ncItem, noContentItem]).isReviewable
        )
    }

    // C4-7: no trapping uniquing anywhere on the deletion path.
    let duplicateIndex = CleanupBatchRules.byIdentifier([ncCandidate, ncCandidate])
    checkEqual("uniquing: a duplicate identifier does not trap", duplicateIndex.count, 1)
    check(
        "uniquing: the first candidate wins",
        duplicateIndex[ncCandidate.assetID] == ncCandidate
    )
    let emptyIndex = CleanupBatchRules.byIdentifier([])
    check("uniquing: an empty read is an empty index", emptyIndex.isEmpty)
    if let ncItem {
        let uniqueBatch = CleanupBatch(items: [ncItem])
        let duplicatedBatch = CleanupBatch(items: [ncItem, ncItem])
        check("uniquing: a unique batch is well formed", uniqueBatch.isWellFormed)
        check(
            "uniquing: a duplicated batch is not well formed",
            !duplicatedBatch.hasUniqueIdentifiers && !duplicatedBatch.isWellFormed
        )
    }

    // Selection cap (C-DEL-1): 50 is allowed, 51 is not, no Select All.
    if let item = ncItem {
        let fifty = CleanupBatch(items: Array(repeating: item, count: 50))
        let fiftyOne = CleanupBatch(items: Array(repeating: item, count: 51))
        checkEqual("selection cap allows 50", Cleanup.maxSelectionCount, 50)
        check("selection cap accepts 50", fifty.isWithinCap)
        check("selection cap rejects 51", !fiftyOne.isWithinCap)
        checkEqual("batch identifiers follow the items", fifty.identifiers.count, 50)
    }

    // Interrupted-batch marker (C-DEL-6): identifiers only, protected file.
    let marker = CleanupMarker(identifiers: ["synthetic-marker-a", "synthetic-marker-b"])
    let markerData = try marker.encoded()
    checkEqual("marker round-trips", try CleanupMarker.decode(markerData), marker)
    check(
        "marker rejects an empty identifier list",
        (try? CleanupMarker.decode(Data(#"{"version":1,"identifiers":[]}"#.utf8))) == nil
    )
    check(
        "marker rejects an unknown version",
        (try? CleanupMarker.decode(Data(#"{"version":2,"identifiers":["a"]}"#.utf8))) == nil
    )
    check(
        "marker rejects a non-string payload",
        (try? CleanupMarker.decode(Data(#"{"version":1,"identifiers":[1]}"#.utf8))) == nil
    )
    check(
        "marker rejects junk",
        (try? CleanupMarker.decode(Data("not json".utf8))) == nil
    )

    let markerURL = tempDirectory
        .appendingPathComponent("cleanup-marker", isDirectory: true)
        .appendingPathComponent("cleanup-pending.json")
    let markerFile = CleanupMarkerFile(url: markerURL)
    check("marker file starts absent", !markerFile.exists)
    try markerFile.save(marker)
    check("marker file exists after save", markerFile.exists)
    checkEqual("marker file loads what was saved", try markerFile.load(), marker)
    let markerValues = try markerURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
    checkEqual("marker file excluded from backup", markerValues.isExcludedFromBackup, true)
    markerFile.clear()
    check("marker file clears", !markerFile.exists)
    let afterClear = try markerFile.load()
    check("marker load after clear is nil", afterClear == nil)
    try Data("not json".utf8).write(to: markerURL)
    check(
        "marker load reports an unreadable file",
        (try? markerFile.load()) == nil
    )
    markerFile.clear()
    check(
        "marker save fails when the path is not writable",
        (try? CleanupMarkerFile(url: URL(fileURLWithPath: "/dev/null/cleanup.json"))
            .save(marker)) == nil
    )

    // C4-3: a failed clear must not report the marker gone. Removing write
    // permission on the marker's parent directory makes the delete fail; the
    // file stays and the permission is restored so temp cleanup still works.
    let blockedParentURL = tempDirectory.appendingPathComponent(
        "cleanup-marker-blocked", isDirectory: true
    )
    try FileManager.default.createDirectory(
        at: blockedParentURL, withIntermediateDirectories: true
    )
    let blockedMarkerURL = blockedParentURL.appendingPathComponent("cleanup-marker.json")
    try Data("synthetic".utf8).write(to: blockedMarkerURL)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o555], ofItemAtPath: blockedParentURL.path
    )
    let blockedMarkerFile = CleanupMarkerFile(url: blockedMarkerURL)
    check("marker: a failed clear reports not cleared", blockedMarkerFile.clear() == false)
    check("marker: a failed clear leaves the marker in place", blockedMarkerFile.exists)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: blockedParentURL.path
    )
    check("marker: a successful clear reports cleared", markerFile.clear())
    check("marker: an already-absent clear reports cleared", markerFile.clear())

    // Result classification (C-DEL-3): one bucket per confirmed identifier and
    // counts that always sum to the selection.
    let confirmed = ["synthetic-result-a", "synthetic-result-b", "synthetic-result-c"]
    let allMoved = CleanupDeletion.classify(
        confirmed: confirmed, alreadyGone: [], presentAfter: [], requestFailed: false
    )
    checkEqual("classify: all moved", CleanupCounts(allMoved), {
        var counts = CleanupCounts(); counts.moved = 3; return counts
    }())
    checkEqual("classify: one bucket per identifier", allMoved.count, confirmed.count)
    let allStayed = CleanupDeletion.classify(
        confirmed: confirmed, alreadyGone: [],
        presentAfter: Set(confirmed), requestFailed: false
    )
    checkEqual("classify: all stayed", CleanupCounts(allStayed), {
        var counts = CleanupCounts(); counts.stayed = 3; return counts
    }())
    let goneBefore = CleanupDeletion.classify(
        confirmed: confirmed, alreadyGone: [confirmed[0]],
        presentAfter: [confirmed[1], confirmed[2]], requestFailed: false
    )
    checkEqual("classify: already gone is not moved", goneBefore[confirmed[0]], .alreadyGone)
    checkEqual("classify: gone-before counts", CleanupCounts(goneBefore), {
        var counts = CleanupCounts(); counts.alreadyGone = 1; counts.stayed = 2; return counts
    }())
    let failedRequest = CleanupDeletion.classify(
        confirmed: confirmed, alreadyGone: [confirmed[0]],
        presentAfter: [confirmed[1]], requestFailed: true
    )
    checkEqual(
        "classify: a failed request claims nothing moved",
        failedRequest[confirmed[2]], .unverified
    )
    checkEqual("classify: a failed request keeps present items stayed", failedRequest[confirmed[1]], .stayed)
    let noRefetch = CleanupDeletion.classify(
        confirmed: confirmed, alreadyGone: [],
        presentAfter: nil, requestFailed: false
    )
    checkEqual("classify: no re-fetch means unverified", CleanupCounts(noRefetch), {
        var counts = CleanupCounts(); counts.unverified = 3; return counts
    }())
    for buckets in [allMoved, allStayed, goneBefore, failedRequest, noRefetch] {
        check("classify: counts sum to the selection", CleanupCounts(buckets).total == 3)
    }
    checkEqual(
        "removable: only confirmed-absent identifiers",
        CleanupDeletion.removableIdentifiers(
            confirmed: confirmed, alreadyGone: [], presentAfter: [confirmed[0]]
        ),
        [confirmed[1], confirmed[2]]
    )
    checkEqual(
        "removable: no re-fetch removes only already-gone",
        CleanupDeletion.removableIdentifiers(
            confirmed: confirmed, alreadyGone: [confirmed[2]], presentAfter: nil
        ),
        [confirmed[2]]
    )

    // C4-8: `.unverified` is a claim bucket, not a row-retention bucket.
    let failedAbsent = CleanupDeletion.classify(
        confirmed: confirmed, alreadyGone: [], presentAfter: [], requestFailed: true
    )
    check(
        "C4-8: a failed request plus absence claims no success",
        failedAbsent.values.allSatisfy { $0 == .unverified }
    )
    checkEqual(
        "C4-8: a failed request plus absence still removes the rows",
        CleanupDeletion.removableIdentifiers(
            confirmed: confirmed, alreadyGone: [], presentAfter: []
        ),
        confirmed
    )
    let noFetchRemovable = CleanupDeletion.removableIdentifiers(
        confirmed: confirmed, alreadyGone: [confirmed[2]], presentAfter: nil
    )
    checkEqual("C4-8: a failed after-fetch removes only already-gone rows",
               noFetchRemovable, [confirmed[2]])
    check(
        "C4-8: a failed after-fetch keeps every row that is not already gone",
        !noFetchRemovable.contains(confirmed[0]) && !noFetchRemovable.contains(confirmed[1])
    )

    // C4-1: the reviewed snapshot is re-checked after the confirmation alert and
    // before any mutation. A stale snapshot writes no marker, makes no PhotoKit
    // call, and removes no row.
    if let ncItem, let classBItem {
        let reviewedBatch = CleanupBatch(items: [ncItem])

        let staleLineRun = CleanupRunRecorder()
        staleLineRun.verifyPasses = CleanupBatchRules.isCurrent(
            ncItem,
            candidate: ncCandidate,
            lines: Array(ncLinesStored.dropLast()),
            cards: ncCardsStored
        )
        let staleLineSummary = await CleanupDeletion.run(
            batch: reviewedBatch, env: staleLineRun.environment()
        )
        check("run: a changed OCR line is a stale review", staleLineSummary.reviewStale)
        checkEqual(
            "run: a stale review stops before any mutation",
            staleLineRun.events, ["access", "marker", "verify"]
        )
        check("run: a stale review writes no marker", staleLineRun.markerWrites == 0)
        check("run: a stale review makes no PhotoKit call", staleLineRun.deleteCalls == 0)
        check("run: a stale review removes no rows", staleLineRun.rowRemovalCalls == 0)
        check("run: a stale review clears no marker", staleLineRun.clearCalls == 0)
        checkEqual(
            "run: a stale review points at the changed list",
            CleanupCopy.result(staleLineSummary).title,
            CleanupCopy.listChangedNotice
        )

        // A saved card that changes between the alert and the run is stale too.
        if let liveCard = try db.cards(assetID: cClassB).first {
            _ = try db.updateCard(
                id: liveCard.id,
                title: nil,
                body: "Synthetic mutated card body",
                fields: liveCard.fields
            )
            let cardRun = CleanupRunRecorder()
            cardRun.verifyPasses = CleanupBatchRules.isCurrent(
                classBItem,
                candidate: try db.cleanupPage(
                    filter: .all, after: nil, limit: 200
                ).candidates.first { $0.assetID == cClassB },
                lines: try db.lines(assetID: cClassB),
                cards: try db.cards(assetID: cClassB)
            )
            let staleCardSummary = await CleanupDeletion.run(
                batch: CleanupBatch(items: [classBItem]), env: cardRun.environment()
            )
            check("run: a changed saved card is a stale review", staleCardSummary.reviewStale)
            check("run: a changed saved card writes no marker", cardRun.markerWrites == 0)
            check("run: a changed saved card makes no PhotoKit call", cardRun.deleteCalls == 0)
            check("run: a changed saved card removes no rows", cardRun.rowRemovalCalls == 0)
        }

        // The ordered happy path: access, marker guard, verify, marker write,
        // presence, one delete, re-fetch, row removal, clear.
        let happyRun = CleanupRunRecorder()
        happyRun.presenceBefore = [ncItem.assetID: true]
        happyRun.presenceAfter = [ncItem.assetID: false]
        let happySummary = await CleanupDeletion.run(
            batch: reviewedBatch, env: happyRun.environment()
        )
        checkEqual(
            "run: the ordered steps run once each",
            happyRun.events,
            ["access", "marker", "verify", "write", "presence", "delete",
             "presence", "remove", "clear"]
        )
        checkEqual("run: the happy path claims one move", happySummary.counts.moved, 1)
        checkEqual("run: the happy path deletes exactly the reviewed ids",
                   happyRun.deletedIDs, [ncItem.assetID])
        checkEqual("run: the happy path removes exactly the absent ids",
                   happyRun.removedIDs, [ncItem.assetID])
        check("run: the happy path clears the marker", happyRun.clearCalls == 1)
        check("run: the happy path leaves no marker pending", !happyRun.markerPresent)
        check(
            "run: the happy path reports no failure",
            !happySummary.reviewStale && !happySummary.markerBlocked
                && !happySummary.markerClearFailed && !happySummary.requestFailed
                && !happySummary.indexUpdateFailed && !happySummary.accessDenied
        )

        // A marker left by an earlier batch blocks the run before verification.
        let markerBlockedRun = CleanupRunRecorder()
        markerBlockedRun.markerPresent = true
        let markerBlockedSummary = await CleanupDeletion.run(
            batch: reviewedBatch, env: markerBlockedRun.environment()
        )
        check("run: a pending marker blocks a new batch", markerBlockedSummary.markerBlocked)
        checkEqual(
            "run: the blocked batch stops before verify",
            markerBlockedRun.events, ["access", "marker"]
        )
        check("run: the blocked batch makes no PhotoKit call", markerBlockedRun.deleteCalls == 0)
        let blockedCopy = CleanupCopy.result(markerBlockedSummary)
        checkEqual("run: the blocked title is the interrupted copy",
                   blockedCopy.title, CleanupCopy.blockedInterruptedTitle)
        checkEqual("run: the blocked body is the interrupted copy",
                   blockedCopy.body, CleanupCopy.blockedInterruptedBody)

        // C4-3: a failed marker clear keeps the flow blocked, never "cleared".
        let clearFailRun = CleanupRunRecorder()
        clearFailRun.presenceBefore = [ncItem.assetID: true]
        clearFailRun.presenceAfter = [ncItem.assetID: false]
        clearFailRun.clearSucceeds = false
        let clearFailSummary = await CleanupDeletion.run(
            batch: reviewedBatch, env: clearFailRun.environment()
        )
        check("run: a failed clear keeps the marker present", clearFailRun.markerPresent)
        check("run: a failed clear is reported as blocked", clearFailSummary.markerClearFailed)
        checkEqual(
            "run: a failed clear never reports the marker gone",
            CleanupCopy.result(clearFailSummary).title,
            CleanupCopy.blockedInterruptedTitle
        )

        // C4-8 at the run level: a failed request plus a successful after-fetch
        // that reports absence still removes that asset's rows.
        let failedRequestRun = CleanupRunRecorder()
        failedRequestRun.presenceBefore = [ncItem.assetID: true]
        failedRequestRun.presenceAfter = [ncItem.assetID: false]
        failedRequestRun.deleteOutcome = .failed
        let failedRequestSummary = await CleanupDeletion.run(
            batch: reviewedBatch, env: failedRequestRun.environment()
        )
        check("run: a failed request claims nothing moved", failedRequestSummary.counts.moved == 0)
        checkEqual("run: a failed request is unverified", failedRequestSummary.counts.unverified, 1)
        checkEqual("run: a failed request still removes the absent rows",
                   failedRequestRun.removedIDs, [ncItem.assetID])
        check("run: a failed request still clears the marker", failedRequestRun.clearCalls == 1)

        // A failed after-fetch removes only already-gone rows and keeps the marker.
        let noFetchRun = CleanupRunRecorder()
        noFetchRun.presenceBefore = [ncItem.assetID: false]
        noFetchRun.presenceAfter = nil
        let noFetchSummary = await CleanupDeletion.run(
            batch: reviewedBatch, env: noFetchRun.environment()
        )
        checkEqual("run: a failed after-fetch claims nothing unverified",
                   noFetchSummary.counts.unverified, 0)
        checkEqual("run: a failed after-fetch counts the already-gone asset",
                   noFetchSummary.counts.alreadyGone, 1)
        checkEqual("run: a failed after-fetch removes only already-gone rows",
                   noFetchRun.removedIDs, [ncItem.assetID])
        check("run: a failed after-fetch keeps the marker", noFetchRun.clearCalls == 0)
        check("run: a failed after-fetch makes no PhotoKit call", noFetchRun.deleteCalls == 0)

        // C4-7: a duplicated snapshot never reaches the adapter.
        let duplicatedRun = CleanupRunRecorder()
        let duplicatedSummary = await CleanupDeletion.run(
            batch: CleanupBatch(items: [ncItem, ncItem]), env: duplicatedRun.environment()
        )
        checkEqual("uniquing: a duplicated snapshot runs nothing", duplicatedRun.events, [])
        check(
            "uniquing: a duplicated snapshot reports no mutation",
            !duplicatedSummary.reviewStale && duplicatedSummary.counts.total == 0
        )

        // C4-9 defense in depth: a well-formed snapshot with nothing to review
        // (no lines, no readable cards) never reaches a mutation gate either.
        let unreviewableItem = CleanupBatchItem(
            assetID: ncItem.assetID,
            decision: .discard,
            reasons: [.markedNotUseful],
            lineCount: 0,
            cardCount: 0,
            ocrLines: [],
            cards: []
        )
        let unreviewableBatch = CleanupBatch(items: [unreviewableItem])
        check(
            "run: an unreviewable snapshot is well formed but not reviewable",
            unreviewableBatch.isWellFormed && !unreviewableBatch.isReviewable
        )
        let unreviewableRun = CleanupRunRecorder()
        let unreviewableSummary = await CleanupDeletion.run(
            batch: unreviewableBatch, env: unreviewableRun.environment()
        )
        checkEqual("run: an unreviewable snapshot stops before any gate",
                   unreviewableRun.events, [])
        check(
            "run: an unreviewable snapshot reports no mutation",
            !unreviewableSummary.reviewStale && unreviewableSummary.counts.total == 0
                && !unreviewableSummary.markerBlocked
                && !unreviewableSummary.indexUpdateFailed
        )
    }

    // Marker-scoped reconciliation plan (C-DEL-6).
    let plan = CleanupReconcilePlan(
        identifiers: confirmed,
        presence: [confirmed[0]: false, confirmed[1]: true, confirmed[2]: false]
    )
    checkEqual("reconcile: absent partition", plan.absent, [confirmed[0], confirmed[2]])
    checkEqual("reconcile: stayed partition", plan.stayed, [confirmed[1]])
    checkEqual("reconcile: nothing unverified", plan.unverified, [])
    check("reconcile: resolved plan is terminal", plan.isTerminal)
    let unresolvedPlan = CleanupReconcilePlan(identifiers: confirmed, presence: nil)
    checkEqual("reconcile: no access leaves everything unverified", unresolvedPlan.unverified.count, 3)
    check("reconcile: unverified plan keeps the marker", !unresolvedPlan.isTerminal)

    // C4-4: the clear decision is pure and keeps the marker on any doubt. A nil
    // database never clears a marker that still has absent identifiers.
    check(
        "reconcile decision: a nil database keeps the marker",
        !CleanupMarkerDecision.clearAfterReconcile(
            plan: plan, databaseAvailable: false, removal: nil
        )
    )
    check(
        "reconcile decision: a nil removal keeps the marker",
        !CleanupMarkerDecision.clearAfterReconcile(
            plan: plan, databaseAvailable: true, removal: nil
        )
    )
    check(
        "reconcile decision: a complete removal clears",
        CleanupMarkerDecision.clearAfterReconcile(
            plan: plan, databaseAvailable: true,
            removal: CleanupRowRemoval(removed: 2, failedIDs: [])
        )
    )
    check(
        "reconcile decision: an incomplete removal keeps the marker",
        !CleanupMarkerDecision.clearAfterReconcile(
            plan: plan, databaseAvailable: true,
            removal: CleanupRowRemoval(removed: 1, failedIDs: [confirmed[0]])
        )
    )
    check(
        "reconcile decision: an unresolved plan keeps the marker",
        !CleanupMarkerDecision.clearAfterReconcile(
            plan: unresolvedPlan, databaseAvailable: true,
            removal: CleanupRowRemoval()
        )
    )
    let stayedOnlyPlan = CleanupReconcilePlan(
        identifiers: confirmed,
        presence: [confirmed[0]: true, confirmed[1]: true, confirmed[2]: true]
    )
    check(
        "reconcile decision: nothing absent clears without a database",
        CleanupMarkerDecision.clearAfterReconcile(
            plan: stayedOnlyPlan, databaseAvailable: false, removal: nil
        )
    )
    check(
        "run decision: no after-fetch keeps the marker",
        !CleanupMarkerDecision.clearAfterRun(presentAfterKnown: false, removalComplete: true)
    )
    check(
        "run decision: an incomplete removal keeps the marker",
        !CleanupMarkerDecision.clearAfterRun(presentAfterKnown: true, removalComplete: false)
    )
    check(
        "run decision: a known after-fetch and complete removal clears",
        CleanupMarkerDecision.clearAfterRun(presentAfterKnown: true, removalComplete: true)
    )

    // Fixed copy (C-DEL-4): exact alert body, no retention day count anywhere.
    let bodyLines = CleanupCopy.confirmBody.split(separator: "\n").map(String.init)
    checkEqual("copy: confirmation body has three lines", bodyLines.count, 3)
    checkEqual(
        "copy: confirmation line one",
        bodyLines.first,
        "They'll move to Recently Deleted in Photos."
    )
    checkEqual(
        "copy: confirmation line two",
        bodyLines.count > 1 ? bodyLines[1] : nil,
        "You can restore them there for a limited time."
    )
    checkEqual(
        "copy: confirmation line three",
        bodyLines.count > 2 ? bodyLines[2] : nil,
        "Cards and their text stay in this app. Thumbnails may disappear."
    )
    checkEqual("copy: confirmation title", CleanupCopy.confirmTitle(3), "Delete 3 screenshots?")
    checkEqual("copy: singular confirmation title", CleanupCopy.confirmTitle(1), "Delete 1 screenshot?")
    checkEqual("copy: confirmation action", CleanupCopy.confirmAction(3), "Delete 3 Screenshots")
    checkEqual("copy: singular confirmation action", CleanupCopy.confirmAction(1), "Delete 1 Screenshot")
    checkEqual("copy: footer review button", CleanupCopy.reviewButton(4), "Review 4…")
    checkEqual("copy: delete button", CleanupCopy.deleteButton(2), "Delete 2 screenshots…")
    checkEqual(
        "copy: saved cards stays line",
        CleanupCopy.savedCardsStays(2),
        "Saved cards: 2. Their text stays in this app. Thumbnails may disappear."
    )
    checkEqual(
        "copy: count caption",
        CleanupCopy.countCaption(ready: 7, cards: 3),
        "7 ready to review · 3 saved cards"
    )
    let copyStrings = [
        CleanupCopy.header, CleanupCopy.sectionDiscardCaption,
        CleanupCopy.sectionCardsCaption, CleanupCopy.footer, CleanupCopy.confirmBody,
        CleanupCopy.restoreSentence, CleanupCopy.unverified,
        CleanupCopy.indexUpdateFailedTitle, CleanupCopy.indexUpdateFailedBody,
        CleanupCopy.emptyBody, CleanupCopy.failedBody, CleanupCopy.blockedAccessBody,
        CleanupCopy.blockedScanBody, CleanupCopy.savedCardsStays(1),
        CleanupCopy.capNotice, CleanupCopy.listChangedNotice,
    ]
    let forbiddenCopy = ["30", "permanent", "forever", "expunge", "Synthetic"]
    var copyClean = true
    for text in copyStrings {
        let lower = text.lowercased()
        if lower.contains("days") || lower.contains(" day") { copyClean = false }
        for word in forbiddenCopy where lower.contains(word.lowercased()) {
            copyClean = false
        }
    }
    check("copy: no day count, purge, or fixture text in fixed copy", copyClean)

    // C4-5: exact approved Recently Deleted copy. Forbidden-word scans cannot
    // catch a paraphrase, so these compare the whole string.
    checkEqual(
        "copy: footer is exactly the approved explanation",
        CleanupCopy.footer,
        "Photos keeps deleted items in Recently Deleted. Open Recently Deleted in Photos to restore them."
    )
    checkEqual("copy: the screen footer is the same string",
               CleanupCopy.screenFooter, CleanupCopy.footer)
    checkEqual(
        "copy: index-failure body is exactly the approved explanation",
        CleanupCopy.indexUpdateFailedBody,
        "Photos keeps deleted items in Recently Deleted. Open Recently Deleted in Photos to restore them."
    )
    checkEqual(
        "copy: confirmation body is exactly the approved alert",
        CleanupCopy.confirmBody,
        """
        They'll move to Recently Deleted in Photos.
        You can restore them there for a limited time.
        Cards and their text stay in this app. Thumbnails may disappear.
        """
    )
    checkEqual(
        "copy: restore sentence is exact",
        CleanupCopy.restoreSentence,
        "Cards and their text are still here. To restore a screenshot, open Recently Deleted in Photos."
    )
    checkEqual(
        "copy: unverified status is the approved status string",
        CleanupCopy.unverified,
        "Photos reported the request completed. Check Recently Deleted in Photos to confirm."
    )

    var movedSummary = CleanupRunSummary(selected: 2)
    movedSummary.counts.moved = 2
    let movedCopy = CleanupCopy.result(movedSummary)
    checkEqual("result: all moved title", movedCopy.title, "2 moved to Recently Deleted.")
    checkEqual("result: all moved body", movedCopy.body, CleanupCopy.restoreSentence)
    check("result: all moved offers no retry", !movedCopy.retryStayed && !movedCopy.retryIndex)

    var partialSummary = CleanupRunSummary(selected: 3)
    partialSummary.counts.moved = 2
    partialSummary.counts.stayed = 1
    let partialCopy = CleanupCopy.result(partialSummary)
    checkEqual(
        "result: partial title",
        partialCopy.title,
        "2 of 3 moved to Recently Deleted. 1 stayed in Photos."
    )
    check("result: partial offers Try Again", partialCopy.retryStayed)

    var noneSummary = CleanupRunSummary(selected: 3)
    noneSummary.counts.stayed = 3
    let noneCopy = CleanupCopy.result(noneSummary)
    checkEqual("result: none moved title", noneCopy.title, "Nothing was deleted.")
    check("result: none moved offers Try Again", noneCopy.retryStayed)

    var goneSummary = CleanupRunSummary(selected: 2)
    goneSummary.counts.alreadyGone = 2
    checkEqual(
        "result: all already gone title",
        CleanupCopy.result(goneSummary).title,
        "None moved. 2 were already gone."
    )

    var mixedGoneSummary = CleanupRunSummary(selected: 3)
    mixedGoneSummary.counts.moved = 2
    mixedGoneSummary.counts.alreadyGone = 1
    checkEqual(
        "result: moved plus already gone title",
        CleanupCopy.result(mixedGoneSummary).title,
        "2 moved to Recently Deleted. 1 were already gone from Photos."
    )

    var indexSummary = CleanupRunSummary(selected: 2)
    indexSummary.counts.moved = 2
    indexSummary.indexUpdateFailed = true
    let indexCopy = CleanupCopy.result(indexSummary)
    checkEqual("result: index failure title", indexCopy.title, CleanupCopy.indexUpdateFailedTitle)
    checkEqual(
        "result: index failure body is the approved explanation alone",
        indexCopy.body,
        "Photos keeps deleted items in Recently Deleted. Open Recently Deleted in Photos to restore them."
    )
    check("result: index failure offers the index retry only", indexCopy.retryIndex && !indexCopy.retryStayed)

    var deniedSummary = CleanupRunSummary(selected: 1)
    deniedSummary.accessDenied = true
    let deniedCopy = CleanupCopy.result(deniedSummary)
    checkEqual("result: access changed title", deniedCopy.title, CleanupCopy.accessChangedTitle)
    check("result: access changed offers no retry", !deniedCopy.retryStayed && !deniedCopy.retryIndex)

    var markerFailSummary = CleanupRunSummary(selected: 1)
    markerFailSummary.markerWriteFailed = true
    checkEqual(
        "result: marker failure title",
        CleanupCopy.result(markerFailSummary).title,
        CleanupCopy.markerFailedTitle
    )

    var requestFailSummary = CleanupRunSummary(selected: 2)
    requestFailSummary.requestFailed = true
    requestFailSummary.counts.stayed = 2
    let requestFailCopy = CleanupCopy.result(requestFailSummary)
    checkEqual(
        "result: request failure title",
        requestFailCopy.title,
        "Photos couldn't delete these screenshots."
    )
    check(
        "result: request failure claims nothing deleted",
        requestFailCopy.body == "Your screenshots are still in Photos."
    )

    var unverifiedSummary = CleanupRunSummary(selected: 2)
    unverifiedSummary.counts.unverified = 2
    checkEqual("result: unverified title", CleanupCopy.result(unverifiedSummary).title, CleanupCopy.unverified)

    // Row removal (C-DEL-7): asset + FTS rows in one transaction, cards and
    // other assets untouched, orphan card still readable and never an error.
    let removeBefore = cleanupRowCounts(cleanupURL, assetID: cRemove)
    checkEqual("removal fixture has an asset row", removeBefore?["asset"], 1)
    checkEqual("removal fixture has OCR lines", removeBefore?["ocr_line"], 2)
    checkEqual("removal fixture has card rows", removeBefore?["card"], 1)
    checkEqual("removal fixture has decision rows", removeBefore?["asset_decision"], 1)
    check("removal fixture has FTS rows", (removeBefore?["search_fts"] ?? 0) > 0)
    check("removal fixture has trigram rows", (removeBefore?["search_trigram"] ?? 0) > 0)
    checkEqual(
        "removal fixture is searchable",
        try db.search("zzzcleanuptoken").count,
        1
    )
    let classBBefore = cleanupRowCounts(cleanupURL, assetID: cClassB)
    let indexedBefore = try db.stats().indexed
    let removal = db.removeDeletedAssets([cRemove])
    checkEqual("removal reports one asset", removal.removed, 1)
    checkEqual("removal reports no failures", removal.failedIDs, [])
    check("removal is complete", removal.isComplete)
    let removeAfter = cleanupRowCounts(cleanupURL, assetID: cRemove)
    checkEqual("removal deletes the asset row", removeAfter?["asset"], 0)
    checkEqual("removal cascades OCR lines", removeAfter?["ocr_line"], 0)
    checkEqual("removal cascades decisions", removeAfter?["asset_decision"], 0)
    checkEqual("removal cascades entities", removeAfter?["asset_entity"], 0)
    checkEqual("removal deletes FTS rows", removeAfter?["search_fts"], 0)
    checkEqual("removal deletes trigram rows", removeAfter?["search_trigram"], 0)
    checkEqual("removal keeps the saved card", removeAfter?["card"], 1)
    checkEqual("removal leaves the search index clean", try db.search("zzzcleanuptoken").count, 0)
    checkEqual(
        "removal leaves other assets' rows untouched",
        cleanupRowCounts(cleanupURL, assetID: cClassB),
        classBBefore
    )
    checkEqual("removal drops one indexed asset", try db.stats().indexed, indexedBefore - 1)
    checkEqual("removal leaves the orphan card readable", try db.cards(assetID: cRemove).count, 1)
    let removeReviewRow = try db.reviewRow(assetID: cRemove)
    check("removal leaves no review row", removeReviewRow == nil)
    let removeLines = try db.lines(assetID: cRemove)
    check("removal leaves no OCR lines", removeLines.isEmpty)
    let repeatRemoval = db.removeDeletedAssets([cRemove])
    checkEqual("removal is idempotent", repeatRemoval.removed, 0)
    check("removal stays complete when repeated", repeatRemoval.isComplete)
    let unknownRemoval = db.removeDeletedAssets(["synthetic-cleanup-not-there"])
    checkEqual("removal of an unknown id removes nothing", unknownRemoval.removed, 0)
    check("removal of an unknown id reports no failure", unknownRemoval.failedIDs == [])
    checkEqual(
        "removal does not change the candidate set",
        try db.cleanupPage(filter: .all, after: nil, limit: 200)
            .candidates.map(\.assetID),
        [cDiscardCard, cBoth, cClassB, cUnscored, cReview, cKeep, cNC,
         cFieldValue, cReadablePlusDamaged]
    )
} catch {
    check("cleanup scratch database", false)
}

// MARK: R1 selection, paging, and damaged-card contracts (D9–D13)

// Pure selection fixture. Content is the only eligibility input; decision and
// score are labels. Nothing here reads PhotoKit, SQLite, or the marker.
func syntheticSelectionCandidate(
    _ id: String,
    decision: ReviewDecision? = nil,
    ocr: Bool = true,
    card: Bool = false
) -> CleanupCandidate {
    CleanupCandidate(
        assetID: id,
        createdAt: nil,
        score: decision == nil ? nil : 0.5,
        decision: decision,
        lineCount: ocr ? 1 : 0,
        cardCount: card ? 1 : 0,
        hasOCRText: ocr,
        hasCardContent: card
    )
}

do {
    // D9.1: empty, one, 49, 50, 51.
    var selection = CleanupSelection()
    let zeroChange = selection.selectAll(
        [], filter: .all, exactFilterCount: 0, exactFilterKeptCount: 0
    )
    check("D9: Select All on zero candidates changes nothing", !zeroChange.changed)
    check("D9: Select All on zero candidates gives no notice", zeroChange.noticeText == nil)
    checkEqual(
        "D9: zero candidates stay Select All",
        selection.middleActionTitle(filterCount: 0, filterKeptCount: 0),
        CleanupCopy.selectAll
    )

    let one = [syntheticSelectionCandidate("d9-one")]
    let oneChange = selection.selectAll(
        one, filter: .all, exactFilterCount: 1, exactFilterKeptCount: 0
    )
    checkEqual("D9: one candidate is selected", selection.count, 1)
    check("D9: one candidate is complete", selection.isComplete(
        filterCount: 1, filterKeptCount: 0
    ))
    check("D9: one candidate raises no cap notice", oneChange.noticeText == nil)
    checkEqual(
        "D9: a complete selection offers Deselect All",
        selection.middleActionTitle(filterCount: 1, filterKeptCount: 0),
        CleanupCopy.deselectAll
    )

    let fortyNine = (0..<49).map { syntheticSelectionCandidate("d9-49-\($0)") }
    selection = CleanupSelection()
    _ = selection.selectAll(
        fortyNine, filter: .all, exactFilterCount: 49, exactFilterKeptCount: 0
    )
    checkEqual("D9: 49 candidates are selected", selection.count, 49)
    check("D9: 49 candidates are complete", selection.isComplete(
        filterCount: 49, filterKeptCount: 0
    ))

    let fifty = (0..<50).map { syntheticSelectionCandidate("d9-50-\($0)") }
    selection = CleanupSelection()
    let fiftyChange = selection.selectAll(
        fifty, filter: .all, exactFilterCount: 50, exactFilterKeptCount: 0
    )
    checkEqual("D9: 50 candidates are selected", selection.count, 50)
    check("D9: 50 is allowed without a cap notice", fiftyChange.noticeText == nil)
    check("D9: 50 candidates are complete", selection.isComplete(
        filterCount: 50, filterKeptCount: 0
    ))

    let fiftyOne = (0..<51).map { syntheticSelectionCandidate("d9-51-\($0)") }
    selection = CleanupSelection()
    let fiftyOneChange = selection.selectAll(
        fiftyOne, filter: .all, exactFilterCount: 51, exactFilterKeptCount: 0
    )
    checkEqual("D9: Select All caps at 50", selection.count, 50)
    checkEqual("D9: 51 candidates show the cap notice", fiftyOneChange.notices, [.cap])
    checkEqual(
        "D9: 51 candidates show the exact cap copy",
        fiftyOneChange.noticeText, CleanupCopy.capNotice
    )
    check("D9: 51 candidates stay incomplete", !selection.isComplete(
        filterCount: 51, filterKeptCount: 0
    ))
    checkEqual(
        "D9: 51 candidates stay Select All",
        selection.middleActionTitle(filterCount: 51, filterKeptCount: 0),
        CleanupCopy.selectAll
    )
    let repeatChange = selection.selectAll(
        fiftyOne, filter: .all, exactFilterCount: 51, exactFilterKeptCount: 0
    )
    check("D9: a repeated Select All adds nothing", repeatChange.added.isEmpty)
    checkEqual(
        "D9: each attempt refuses with the cap notice once",
        repeatChange.notices, [.cap]
    )

    // 50 allowed, the 51st explicit check refused.
    selection = CleanupSelection()
    _ = selection.selectAll(
        fifty, filter: .all, exactFilterCount: 50, exactFilterKeptCount: 0
    )
    let fiftyFirst = selection.toggle(
        syntheticSelectionCandidate("d9-explicit-51")
    )
    check("D9: the 51st checkmark is refused", fiftyFirst.refused)
    checkEqual("D9: the 51st refusal shows the cap notice", fiftyFirst.notices, [.cap])
    checkEqual("D9: the 51st refusal leaves 50 selected", selection.count, 50)

    // D9.2/D9.3: Kept tiles are never added in bulk but explicit taps work.
    let kept = [
        syntheticSelectionCandidate("d9-kept-a", decision: .keep),
        syntheticSelectionCandidate("d9-kept-b", decision: .keep),
        syntheticSelectionCandidate("d9-normal-a", decision: .discard),
        syntheticSelectionCandidate("d9-normal-b", decision: .review),
        syntheticSelectionCandidate("d9-normal-c", card: true),
    ]
    selection = CleanupSelection()
    let mixedChange = selection.selectAll(
        kept, filter: .all, exactFilterCount: 5, exactFilterKeptCount: 2
    )
    checkEqual("D9: Kept tiles are skipped in bulk", selection.selectedKeptCount, 0)
    checkEqual("D9: all non-Kept eligible tiles are selected", selection.count, 3)
    checkEqual("D9: skipped Kept tiles show their notice", mixedChange.notices, [.keptSkipped])
    checkEqual(
        "D9: skipped Kept tiles show the exact copy",
        mixedChange.noticeText, CleanupCopy.keptNotice
    )
    check("D9: the non-Kept set is complete", selection.isComplete(
        filterCount: 5, filterKeptCount: 2
    ))
    selection = CleanupSelection()
    let explicitKept = selection.toggle(kept[0])
    check("D9: an explicit Kept tap is allowed", explicitKept.changed)
    checkEqual("D9: an explicit Kept tap checks the tile", selection.count, 1)
    checkEqual("D9: an explicit Kept selection counts as Kept", selection.selectedKeptCount, 1)
    _ = selection.toggle(kept[0])
    checkEqual("D9: unchecking a Kept tile removes it", selection.count, 0)

    // Kept selections consume cap room.
    selection = CleanupSelection()
    _ = selection.toggle(syntheticSelectionCandidate("d9-room-kept", decision: .keep))
    let many = (0..<60).map { syntheticSelectionCandidate("d9-room-\($0)") }
    let roomChange = selection.selectAll(
        many, filter: .all, exactFilterCount: 62, exactFilterKeptCount: 2
    )
    checkEqual("D9: existing Kept selection consumes cap room", selection.count, 50)
    checkEqual("D9: Kept room leaves 49 non-Kept selections",
               selection.selectedNonKeptCount, 49)
    checkEqual(
        "D9: cap plus Kept notices are both shown once",
        roomChange.notices, [.cap, .keptSkipped]
    )
    checkEqual(
        "D9: combined notices keep the shipped order",
        roomChange.noticeText,
        CleanupCopy.capNotice + "\n" + CleanupCopy.keptNotice
    )

    // No-content mixed with reviewable candidates.
    let zero = syntheticSelectionCandidate("d9-zero", ocr: false, card: false)
    let content = syntheticSelectionCandidate("d9-content")
    selection = CleanupSelection()
    let zeroToggle = selection.toggle(zero)
    check("D9: a no-content tile cannot be toggled", !zeroToggle.changed)
    checkEqual("D9: a no-content toggle selects nothing", selection.count, 0)
    let mixedContent = selection.selectAll(
        [zero, content, zero], filter: .all, exactFilterCount: 1,
        exactFilterKeptCount: 0
    )
    checkEqual("D9: no-content entries in the page are skipped",
               selection.count, 1)
    check("D9: the reviewable entry is the one selected",
          selection.contains(content.assetID))
    check("D9: a skipped no-content entry is not called a cap",
          mixedContent.notices.isEmpty)

    // D9.4: every filter selects only its exact set.
    let d = syntheticSelectionCandidate("d9-filter-d", decision: .discard)
    let r = syntheticSelectionCandidate("d9-filter-r", decision: .review)
    let n = syntheticSelectionCandidate("d9-filter-n", card: true)
    let k = syntheticSelectionCandidate("d9-filter-k", decision: .keep)
    let z = syntheticSelectionCandidate("d9-filter-z", ocr: false, card: false)
    selection = CleanupSelection()
    _ = selection.selectAll(
        [d, r, n, k], filter: .all, exactFilterCount: 4, exactFilterKeptCount: 1
    )
    checkEqual("D9: All selects discard/review/card, never Kept",
               selection.identifiers, Set([d.assetID, r.assetID, n.assetID]))
    selection = CleanupSelection()
    _ = selection.selectAll(
        [d, r, n, k], filter: .notUseful, exactFilterCount: 1,
        exactFilterKeptCount: 0
    )
    checkEqual("D9: Not useful selects only discard",
               selection.identifiers, Set([d.assetID]))
    selection = CleanupSelection()
    _ = selection.selectAll(
        [d, r, n, k], filter: .inCard, exactFilterCount: 1,
        exactFilterKeptCount: 0
    )
    checkEqual("D9: In a card selects only card content",
               selection.identifiers, Set([n.assetID]))
    selection = CleanupSelection()
    _ = selection.selectAll(
        [z], filter: .noContent, exactFilterCount: 1, exactFilterKeptCount: 0
    )
    check("D9: No text filter selects nothing", selection.isEmpty)
    check("D9: No text filter is never complete", !selection.isComplete(
        filterCount: 1, filterKeptCount: 0
    ))

    // D9.5: filter change clears the selection.
    selection = CleanupSelection()
    _ = selection.selectAll(
        [d, r], filter: .all, exactFilterCount: 2, exactFilterKeptCount: 0
    )
    selection.clear()
    check("D9: filter change clearing removes every selection", selection.isEmpty)

    // D9.6: later pages never grow the selection silently.
    let p1 = [syntheticSelectionCandidate("d9-page-1"),
              syntheticSelectionCandidate("d9-page-2"),
              syntheticSelectionCandidate("d9-page-3")]
    let p2 = [syntheticSelectionCandidate("d9-page-4"),
              syntheticSelectionCandidate("d9-page-5")]
    selection = CleanupSelection()
    _ = selection.selectAll(
        p1, filter: .all, exactFilterCount: 5, exactFilterKeptCount: 0
    )
    let later = selection.reconcile(loaded: p2)
    checkEqual("D9: a later page adds no selections", selection.count, 3)
    check("D9: a later page reports no list change", !later.changed)

    // D9.7: a changed selected tile is unchecked.
    selection = CleanupSelection()
    _ = selection.selectAll(
        [d, r], filter: .all, exactFilterCount: 2, exactFilterKeptCount: 0
    )
    let changed = syntheticSelectionCandidate(
        d.assetID, decision: .keep, ocr: true
    )
    let reconcileChange = selection.reconcile(loaded: [changed])
    check("D9: a changed selected tile reports a list change", reconcileChange.changed)
    check("D9: a changed selected tile is unchecked",
          !selection.contains(d.assetID))
    checkEqual("D9: the other selected tile survives", selection.count, 1)
    checkEqual(
        "D9: the list-changed copy is exact",
        CleanupCopy.listChangedNotice,
        "This list changed. Review the screenshots again."
    )

    // D9.8: completeness and Deselect All include explicit Kept selections.
    selection = CleanupSelection()
    _ = selection.selectAll(
        kept, filter: .all, exactFilterCount: 5, exactFilterKeptCount: 2
    )
    _ = selection.toggle(kept[0])
    check("D9: Kept plus every non-Kept is complete", selection.isComplete(
        filterCount: 5, filterKeptCount: 2
    ))
    checkEqual(
        "D9: a complete mixed selection offers Deselect All",
        selection.middleActionTitle(filterCount: 5, filterKeptCount: 2),
        CleanupCopy.deselectAll
    )
    let cleared = selection.deselectAll()
    check("D9: Deselect All removes everything", selection.isEmpty)
    check("D9: Deselect All clears Kept selections too",
          !selection.contains(kept[0].assetID))
    check("D9: Deselect All is non-destructive and reports the change",
          cleared.changed && cleared.removed.count == 4)
}

// D9.9 (Sentinel O-1): Select All pages through the whole filter in shipped
// order, so a Kept-dense first page cannot under-fill while claiming the cap,
// and the notice always names what stopped the fill. Synthetic pages only; the
// walk is pure and in-memory, exactly as shipped.
do {
    func syntheticPage(
        _ candidates: [CleanupCandidate], cursor: String, hasMore: Bool
    ) -> CleanupPage {
        CleanupPage(
            candidates: candidates,
            nextCursor: hasMore
                ? CleanupPageCursor(createdAtRaw: 0, assetID: cursor)
                : nil,
            hasMore: hasMore
        )
    }

    let keptDenseFirstPage = (0..<150).map {
        syntheticSelectionCandidate("d9-o1-a-kept-\($0)", decision: .keep)
    } + (0..<50).map {
        syntheticSelectionCandidate("d9-o1-a-zero-\($0)", ocr: false, card: false)
    }
    let eligibleSecondPage = (0..<60).map {
        syntheticSelectionCandidate("d9-o1-b-\($0)")
    }
    let eligibleThirdPage = (0..<10).map {
        syntheticSelectionCandidate("d9-o1-c-\($0)")
    }
    let pages = [
        syntheticPage(keptDenseFirstPage, cursor: "d9-o1-cursor-1", hasMore: true),
        syntheticPage(eligibleSecondPage, cursor: "d9-o1-cursor-2", hasMore: true),
        syntheticPage(eligibleThirdPage, cursor: "d9-o1-cursor-3", hasMore: false),
    ]
    var pageIndex = 0
    let pagedWalk = await CleanupSelectAll.walk(
        filter: .all,
        exactFilterCount: 220,
        room: Cleanup.maxSelectionCount,
        alreadySelected: []
    ) { _ in
        guard pageIndex < pages.count else { return nil }
        defer { pageIndex += 1 }
        return pages[pageIndex]
    }
    checkEqual("D9: O-1 walk reaches the cap past a Kept-dense first page",
               pagedWalk.candidates.count, 50)
    checkEqual("D9: O-1 walk reports the cap, not exhaustion",
               pagedWalk.stop, .cap)
    checkEqual("D9: O-1 walk reads only the pages it needs", pagedWalk.pagesRead, 2)
    check("D9: O-1 walk never offers a Kept tile",
          pagedWalk.candidates.allSatisfy { !$0.isKept })
    check("D9: O-1 walk never offers a zero-content tile",
          pagedWalk.candidates.allSatisfy { $0.hasContent })
    checkEqual("D9: O-1 walk offers no duplicate tile",
               Set(pagedWalk.candidates.map(\.assetID)).count,
               pagedWalk.candidates.count)

    var pagedSelection = CleanupSelection()
    let pagedChange = pagedSelection.selectAll(
        pagedWalk.candidates, filter: .all,
        exactFilterCount: 220, exactFilterKeptCount: 150
    )
    checkEqual("D9: O-1 paged Select All fills exactly 50", pagedSelection.count, 50)
    checkEqual("D9: O-1 paged Select All selects no Kept tile",
               pagedSelection.selectedKeptCount, 0)
    checkEqual("D9: O-1 reaches the cap exactly once", pagedChange.notices,
               [.cap, .keptSkipped])
    check("D9: O-1 the cap-limited set stays incomplete", !pagedSelection.isComplete(
        filterCount: 220, filterKeptCount: 150
    ))

    // Exhaustion: every eligible tile fits, so the notice never claims a cap.
    let exhaustFirstPage = (0..<190).map {
        syntheticSelectionCandidate("d9-o1-e-kept-\($0)", decision: .keep)
    } + (0..<10).map {
        syntheticSelectionCandidate("d9-o1-e-zero-\($0)", ocr: false, card: false)
    }
    let exhaustSecondPage = (0..<30).map {
        syntheticSelectionCandidate("d9-o1-e-\($0)")
    }
    let exhaustPages = [
        syntheticPage(exhaustFirstPage, cursor: "d9-o1-e-1", hasMore: true),
        syntheticPage(exhaustSecondPage, cursor: "d9-o1-e-2", hasMore: false),
    ]
    var exhaustIndex = 0
    let exhaustedWalk = await CleanupSelectAll.walk(
        filter: .all,
        exactFilterCount: 220,
        room: Cleanup.maxSelectionCount,
        alreadySelected: []
    ) { _ in
        guard exhaustIndex < exhaustPages.count else { return nil }
        defer { exhaustIndex += 1 }
        return exhaustPages[exhaustIndex]
    }
    checkEqual("D9: O-1 an exhausted filter offers every eligible tile",
               exhaustedWalk.candidates.count, 30)
    checkEqual("D9: O-1 an exhausted filter reports exhaustion",
               exhaustedWalk.stop, .exhausted)
    var exhaustiveSelection = CleanupSelection()
    let exhaustiveChange = exhaustiveSelection.selectAll(
        exhaustedWalk.candidates, filter: .all,
        exactFilterCount: 220, exactFilterKeptCount: 190
    )
    check("D9: O-1 exhaustion is never labeled a cap",
          !exhaustiveChange.notices.contains(.cap))
    checkEqual("D9: O-1 exhaustion still reports skipped Kept tiles",
               exhaustiveChange.notices, [.keptSkipped])
    check("D9: O-1 the exhausted set is complete", exhaustiveSelection.isComplete(
        filterCount: 220, filterKeptCount: 190
    ))
    checkEqual(
        "D9: O-1 the exhausted set offers Deselect All",
        exhaustiveSelection.middleActionTitle(filterCount: 220, filterKeptCount: 190),
        CleanupCopy.deselectAll
    )

    // An existing explicit Kept selection keeps its cap room; the walk fills 49.
    var roomSelection = CleanupSelection()
    let keptRoomTile = syntheticSelectionCandidate(
        "d9-o1-room-kept", decision: .keep
    )
    _ = roomSelection.toggle(keptRoomTile)
    let roomPages = [
        syntheticPage((0..<60).map {
            syntheticSelectionCandidate("d9-o1-room-\($0)")
        }, cursor: "d9-o1-room-1", hasMore: false)
    ]
    var roomIndex = 0
    let roomWalk = await CleanupSelectAll.walk(
        filter: .all,
        exactFilterCount: 61,
        room: Cleanup.maxSelectionCount - roomSelection.count,
        alreadySelected: roomSelection.identifiers
    ) { _ in
        guard roomIndex < roomPages.count else { return nil }
        defer { roomIndex += 1 }
        return roomPages[roomIndex]
    }
    checkEqual("D9: O-1 an existing Kept selection keeps its cap room",
               roomWalk.candidates.count, 49)
    _ = roomSelection.selectAll(
        roomWalk.candidates, filter: .all,
        exactFilterCount: 61, exactFilterKeptCount: 1
    )
    checkEqual("D9: O-1 the paged fill never exceeds the cap",
               roomSelection.count, 50)
    checkEqual("D9: O-1 the Kept tile stays selected",
               roomSelection.selectedKeptCount, 1)
    check("D9: O-1 the walk never re-offers an existing selection",
          !roomWalk.candidates.contains { $0.assetID == keptRoomTile.assetID })

    // Bounded loop: a cursor that never advances stalls instead of spinning.
    let stickyPage = syntheticPage(
        (0..<5).map { syntheticSelectionCandidate("d9-o1-stick-\($0)") },
        cursor: "d9-o1-sticky", hasMore: true
    )
    let stalledWalk = await CleanupSelectAll.walk(
        filter: .all,
        exactFilterCount: 2000,
        room: Cleanup.maxSelectionCount,
        alreadySelected: []
    ) { cursor in
        guard let cursor else { return stickyPage }
        return CleanupPage(
            candidates: stickyPage.candidates,
            nextCursor: cursor,
            hasMore: true
        )
    }
    checkEqual("D9: O-1 a non-advancing cursor stalls", stalledWalk.stop, .stalled)
    check("D9: O-1 a stalled walk stays bounded", stalledWalk.pagesRead <= 2)

    // Page budget: only Kept tiles and more pages forever still terminates.
    var budgetCalls = 0
    let budgetWalk = await CleanupSelectAll.walk(
        filter: .all,
        exactFilterCount: 220,
        room: Cleanup.maxSelectionCount,
        alreadySelected: []
    ) { cursor in
        budgetCalls += 1
        let marker = "d9-o1-budget-\(budgetCalls)"
        return CleanupPage(
            candidates: (0..<5).map {
                syntheticSelectionCandidate("\(marker)-\($0)", decision: .keep)
            },
            nextCursor: CleanupPageCursor(createdAtRaw: 0, assetID: marker),
            hasMore: true
        )
    }
    checkEqual("D9: O-1 the page budget bounds the walk", budgetWalk.stop, .stalled)
    checkEqual(
        "D9: O-1 the page budget follows the exact count",
        budgetWalk.pagesRead,
        (220 + Cleanup.pageSize - 1) / Cleanup.pageSize + 1
    )
    check("D9: O-1 the budgeted walk reads nothing oversized",
          budgetWalk.candidates.isEmpty)

    // .noContent never reads and never selects; a full cap never reads either.
    var noContentCalls = 0
    let noContentWalk = await CleanupSelectAll.walk(
        filter: .noContent, exactFilterCount: 12,
        room: Cleanup.maxSelectionCount, alreadySelected: []
    ) { _ in
        noContentCalls += 1
        return nil
    }
    checkEqual("D9: O-1 the No text filter reads no page", noContentCalls, 0)
    check("D9: O-1 the No text filter selects nothing",
          noContentWalk.candidates.isEmpty)
    var fullCapCalls = 0
    let fullCapWalk = await CleanupSelectAll.walk(
        filter: .all, exactFilterCount: 12, room: 0, alreadySelected: []
    ) { _ in
        fullCapCalls += 1
        return nil
    }
    checkEqual("D9: O-1 a full cap reads no page", fullCapCalls, 0)
    checkEqual("D9: O-1 a full cap reports the cap", fullCapWalk.stop, .cap)

    // A short fill (stale counts, or an exhausted filter) never claims the cap.
    var shortSelection = CleanupSelection()
    let shortChange = shortSelection.selectAll(
        (0..<30).map { syntheticSelectionCandidate("d9-o1-short-\($0)") },
        filter: .all, exactFilterCount: 80, exactFilterKeptCount: 0
    )
    check("D9: O-1 a short fill is not labeled a cap", shortChange.notices.isEmpty)
    checkEqual("D9: O-1 a short fill keeps every tile it found",
               shortSelection.count, 30)
}

// D10: keyset order on equal dates uses the local identifier, pages never
// overlap, and a failed/empty page never looks like a complete read.
do {
    let equalURL = tempDirectory.appendingPathComponent("cleanup-equal-dates.sqlite")
    let equalDB = try VaultDatabase(url: equalURL)
    let equalDate = Date(timeIntervalSince1970: 1_767_369_600)
    let equalIDs = ["synthetic-equal-c", "synthetic-equal-a", "synthetic-equal-e",
                    "synthetic-equal-b", "synthetic-equal-d"]
    for id in equalIDs {
        try register(equalDB, id: id, created: equalDate)
        _ = try equalDB.saveOCR(
            assetID: id,
            lines: [("Synthetic equal-date line", 0.9, 0.05, 0.04, 0.90, 0.05)],
            engine: "synthetic",
            languages: "synthetic"
        )
        try equalDB.markIndexed(id, sourceGuess: nil, sourceConfidence: nil,
                                usefulnessScore: 0.5, usefulnessReason: "mixed signals")
    }
    let equalCounts = try equalDB.cleanupCounts()
    checkEqual("D10: equal-date counts are exact", equalCounts.ready, 5)
    let equalPageA = try equalDB.cleanupPage(filter: .all, after: nil, limit: 2)
    let equalPageB = try equalDB.cleanupPage(
        filter: .all, after: equalPageA.nextCursor, limit: 2
    )
    let equalPageC = try equalDB.cleanupPage(
        filter: .all, after: equalPageB.nextCursor, limit: 2
    )
    checkEqual(
        "D10: equal dates order by local identifier",
        equalPageA.candidates.map(\.assetID),
        ["synthetic-equal-a", "synthetic-equal-b"]
    )
    checkEqual(
        "D10: equal-date pages continue",
        equalPageB.candidates.map(\.assetID),
        ["synthetic-equal-c", "synthetic-equal-d"]
    )
    checkEqual(
        "D10: equal-date final page holds the remainder",
        equalPageC.candidates.map(\.assetID), ["synthetic-equal-e"]
    )
    check("D10: equal-date final page reports no more", !equalPageC.hasMore)
    checkEqual(
        "D10: equal-date pages never overlap",
        Set(equalPageA.candidates.map(\.assetID)).intersection(
            equalPageB.candidates.map(\.assetID)
        ).count,
        0
    )
    checkEqual(
        "D10: equal-date pages preserve the count",
        equalPageA.candidates.count + equalPageB.candidates.count
            + equalPageC.candidates.count,
        equalCounts.ready
    )
    // A filtered page with no matches is a valid empty page, not a failure.
    let emptyFilterPage = try equalDB.cleanupPage(
        filter: .notUseful, after: nil, limit: 2
    )
    check("D10: an empty filter page is an empty page, not nil",
          emptyFilterPage.candidates.isEmpty && !emptyFilterPage.hasMore)
} catch {
    check("D10 equal-date scratch database", false)
}

// D12: exact shipped R1 copy and count grammar.
checkEqual(
    "D12: cap notice is exact",
    CleanupCopy.capNotice,
    "You can review up to 50 screenshots at a time."
)
checkEqual(
    "D12: skipped-Kept notice is exact",
    CleanupCopy.keptNotice,
    "Kept screenshots aren't selected in bulk. Tap one to review it."
)
checkEqual(
    "D12: selected title follows Photos",
    CleanupCopy.selectedTitle(3), "3 Selected"
)
checkEqual(
    "D12: selected count is lower-case for VoiceOver",
    CleanupCopy.selectionCount(1), "1 selected"
)
checkEqual(
    "D12: count caption plural grammar",
    CleanupCopy.countCaption(ready: 1, cards: 1),
    "1 ready to review · 1 saved card"
)
checkEqual(
    "D12: no-content caption singular",
    CleanupCopy.noContentCaption(1), "1 has no text to review."
)
checkEqual(
    "D12: no-content caption plural",
    CleanupCopy.noContentCaption(2), "2 have no text to review."
)
checkEqual(
    "D12: no-content filter caption is exact",
    CleanupCopy.noContentFilterCaption,
    "These have no text, so they can't be deleted here."
)
checkEqual(
    "D12: browse footer is exact",
    CleanupCopy.browseFooterLine,
    "Nothing is deleted until you confirm."
)
checkEqual(
    "D12: empty state copy",
    CleanupCopy.emptyBody,
    "Index your screenshots in the Library first. Nothing is deleted automatically."
)
checkEqual(
    "D12: filtered-empty copy",
    CleanupCopy.emptyFilterBody,
    "Nothing matches this filter. Nothing was deleted."
)
checkEqual(
    "D12: no-content empty copy",
    CleanupCopy.emptyNoContentBody,
    "Your screenshots have no text to review, so none can be deleted here."
)
checkEqual(
    "D12: Kept review line is exact",
    CleanupCopy.keptStatusLine,
    "You marked this Keep. Deleting it removes it anyway."
)

// MARK: R2 §3.7 C0 tile VoiceOver (browse, select, no-content)

// The shared grid tile's spoken parts are built in `CleanupCopy` so this
// wording — not a copy of it — is pinned here. Browse: "{date}. {tag}.
// {Saved card.} Double-tap to review." Select: the same, then "{Checked | Not
// checked}. Double-tap to toggle." A zero-content tile announces the
// no-content sentence and is never a control.
let tileDate = "14 Dec 2026"
let tileCases: [(ReviewDecision?, String)] = [
    (nil, "Unreviewed"),
    (.review, "Needs a look"),
    (.discard, "Not useful"),
    (.keep, "Kept"),
]
for (decision, tag) in tileCases {
    checkEqual(
        "§3.7: browse tile is date, tag, then nothing else (\(tag))",
        CleanupCopy.tileLabel(date: tileDate, decision: decision, hasCard: false, hasContent: true),
        "14 Dec 2026. \(tag)."
    )
}
checkEqual(
    "§3.7: a saved card reads 'Saved card.'",
    CleanupCopy.tileLabel(date: tileDate, decision: .keep, hasCard: true, hasContent: true),
    "14 Dec 2026. Kept. Saved card."
)
checkEqual(
    "§3.7: 'Card.' is not the tile wording",
    CleanupCopy.tileLabel(date: tileDate, decision: nil, hasCard: true, hasContent: true),
    "14 Dec 2026. Unreviewed. Saved card."
)
checkEqual(
    "§3.7: select tile announces Checked",
    CleanupCopy.tileValue(selectMode: true, selected: true, hasContent: true), "Checked"
)
checkEqual(
    "§3.7: select tile announces Not checked",
    CleanupCopy.tileValue(selectMode: true, selected: false, hasContent: true), "Not checked"
)
checkEqual(
    "§3.7: browse tile carries no state value",
    CleanupCopy.tileValue(selectMode: false, selected: false, hasContent: true), ""
)
checkEqual(
    "§3.7: browse tile carries no state value when checked",
    CleanupCopy.tileValue(selectMode: false, selected: true, hasContent: true), ""
)
checkEqual(
    "§3.7: browse hint is the review action",
    CleanupCopy.tileHint(selectMode: false, hasContent: true), "Double-tap to review."
)
checkEqual(
    "§3.7: select hint is the toggle action",
    CleanupCopy.tileHint(selectMode: true, hasContent: true), "Double-tap to toggle."
)
checkEqual(
    "§3.7: select-mode spoken order (label, value, hint)",
    [
        CleanupCopy.tileLabel(date: tileDate, decision: .keep, hasCard: true, hasContent: true),
        CleanupCopy.tileValue(selectMode: true, selected: false, hasContent: true) + ".",
        CleanupCopy.tileHint(selectMode: true, hasContent: true),
    ].joined(separator: " "),
    "14 Dec 2026. Kept. Saved card. Not checked. Double-tap to toggle."
)
checkEqual(
    "§3.7: no-content tile is the exact sentence after the date",
    CleanupCopy.tileLabel(date: tileDate, decision: nil, hasCard: false, hasContent: false),
    "14 Dec 2026. No text to review. Not available."
)
checkEqual(
    "§3.7: no-content label ignores a tag",
    CleanupCopy.tileLabel(date: tileDate, decision: .keep, hasCard: true, hasContent: false),
    "14 Dec 2026. No text to review. Not available."
)
checkEqual(
    "§3.7: no-content tile has no value",
    CleanupCopy.tileValue(selectMode: true, selected: true, hasContent: false), ""
)
checkEqual(
    "§3.7: no-content tile has no hint",
    CleanupCopy.tileHint(selectMode: true, hasContent: false), ""
)
checkEqual(
    "§3.7: no-content tile has no hint in browse",
    CleanupCopy.tileHint(selectMode: false, hasContent: false), ""
)
checkEqual(
    "§3.7: checkmark overlay label never repeats the date or tag",
    CleanupCopy.selectOverlayLabel, "Screenshot"
)
checkEqual(
    "§3.7: checkmark value uses the Checked vocabulary",
    CleanupCopy.checkedValue, "Checked"
)
checkEqual(
    "§3.7: checkmark unchecked value uses the Checked vocabulary",
    CleanupCopy.notCheckedValue, "Not checked"
)
check(
    "§3.7: 'Reviewable' is retired from every tile string",
    !tileCases.contains { entry in
        CleanupCopy.tileLabel(
            date: tileDate, decision: entry.0, hasCard: true, hasContent: true
        ).contains("Reviewable")
    }
)
check(
    "§3.7: Kept is never said twice on one tile",
    tileCases.allSatisfy { entry in
        CleanupCopy.tileLabel(
            date: tileDate, decision: entry.0, hasCard: true, hasContent: true
        ).components(separatedBy: "Kept").count - 1
            == (entry.0 == .keep ? 1 : 0)
    }
)
check(
    "§3.7: the retired select-mode hint wording is gone",
    CleanupCopy.tileHint(selectMode: true, hasContent: true) != "Double-tap to select or deselect."
)

// MARK: R2 tag chips, per-chip Select All, and Cleanup as a selection action
// (F6.12–F6.15)

// Pure model first: titles, the tag predicate, exact chip copy, and the row
// content rule. No PhotoKit, SQLite, or marker is involved here.
do {
    checkEqual("R2: five chips in order", ReviewChip.allCases,
               [.all, .unreviewed, .keep, .review, .notUseful])
    checkEqual("R2: the default chip is Unreviewed", ReviewChip.default, .unreviewed)
    checkEqual("R2: All title", ReviewChip.all.title, "All")
    checkEqual("R2: Unreviewed title", ReviewChip.unreviewed.title, "Unreviewed")
    checkEqual("R2: Keep title", ReviewChip.keep.title, "Keep")
    checkEqual("R2: Needs a look title", ReviewChip.review.title, "Needs a look")
    checkEqual("R2: Not useful title", ReviewChip.notUseful.title, "Not useful")
    checkEqual("R2: chip label carries the exact count",
               ReviewCopy.chipLabel(ReviewChip.unreviewed.title, count: 12),
               "Unreviewed 12")
    checkEqual("R2: cleanup action carries the count",
               ReviewCopy.cleanupAction(3), "Review 3…")
    // R2 spec §3.7: the tag chips are the C0 filter row and carry the shipped
    // `cleanup.filter.*` identifiers. The earlier `review.chip.*` names are
    // retired here; nothing in the app or the harness asserts them any more.
    checkEqual(
        "R2: chip identifiers are the C0 filter identifiers",
        ReviewChip.allCases.map(\.identifier),
        [
            "cleanup.filter.all", "cleanup.filter.unreviewed", "cleanup.filter.keep",
            "cleanup.filter.needsalook", "cleanup.filter.notuseful",
        ]
    )
    check("R2: the retired review.chip.* prefix is gone",
          ReviewChip.allCases.allSatisfy { !$0.identifier.hasPrefix("review.chip") })
    checkEqual(
        "R2: chip VoiceOver names the label, the filter role, and the count",
        ReviewCopy.chipVoiceOver("Keep", count: 37, selected: false),
        "Keep, filter, 37 screenshots"
    )
    checkEqual(
        "R2: the active chip announces selected",
        ReviewCopy.chipVoiceOver("Unreviewed", count: 0, selected: true),
        "Unreviewed, filter, 0 screenshots, selected"
    )

    for chip in ReviewChip.allCases {
        let tag: ReviewDecision? = switch chip {
        case .all, .unreviewed: nil
        case .keep: .keep
        case .review: .review
        case .notUseful: .discard
        }
        check("R2: \(chip.rawValue) includes its own tag", chip.includes(tag))
    }
    check("R2: All includes a decision", ReviewChip.all.includes(.keep))
    check("R2: All includes no decision", ReviewChip.all.includes(nil))
    check("R2: Unreviewed excludes Keep", !ReviewChip.unreviewed.includes(.keep))
    check("R2: Keep excludes Review", !ReviewChip.keep.includes(.review))
    check("R2: Needs a look excludes discard", !ReviewChip.review.includes(.discard))
    check("R2: Not useful excludes review", !ReviewChip.notUseful.includes(.review))

    // R2 F4: chip labels come from the content-filtered counts, so the four tag
    // counts partition the reviewable library and equal the caption's N. A
    // zero-content row appears in no chip and only in the caption entry.
    let selectionTotals = ReviewSelectionCounts(
        reviewable: 20, reviewableUnreviewed: 11, reviewableKeep: 4,
        reviewableReview: 3, reviewableNotUseful: 2, savedCards: 6, noContent: 7
    )
    let counts = ReviewChipCounts(review: selectionTotals)
    checkEqual("R2: All count is the reviewable total", counts.count(for: .all), 20)
    checkEqual("R2: Unreviewed count is reviewable and untagged",
               counts.count(for: .unreviewed), 11)
    checkEqual("R2: Keep count", counts.count(for: .keep), 4)
    checkEqual("R2: Needs a look count", counts.count(for: .review), 3)
    checkEqual("R2: Not useful count", counts.count(for: .notUseful), 2)
    checkEqual("R2: the four tag counts sum to All",
               counts.count(for: .unreviewed) + counts.count(for: .keep)
                 + counts.count(for: .review) + counts.count(for: .notUseful),
               counts.count(for: .all))
    check("R2: the counts struct reports the partition", selectionTotals.tagsSumToAll)
    checkEqual("R2: indexed is reviewable plus zero-content",
               selectionTotals.indexed, 27)
    checkEqual("R2: the caption's N is exactly the All chip",
               CleanupCopy.countCaption(
                   ready: counts.count(for: .all), cards: selectionTotals.savedCards
               ),
               "20 ready to review · 6 saved cards")
    checkEqual("R2: the no-content caption is the zero-content remainder",
               CleanupCopy.noContentCaption(selectionTotals.noContent),
               "7 have no text to review.")

    // R2 F2: one badge label per stored state. "Not labeled" is retired.
    checkEqual("R2: Keep badge", CleanupCopy.decisionLabel(.keep), "Kept")
    checkEqual("R2: Needs a look badge", CleanupCopy.decisionLabel(.review),
               "Needs a look")
    checkEqual("R2: Not useful badge", CleanupCopy.decisionLabel(.discard),
               "Not useful")
    checkEqual("R2: unset decision reads Unreviewed",
               CleanupCopy.decisionLabel(nil), "Unreviewed")
    check("R2: 'Not labeled' is retired",
          ([ReviewDecision.keep, .review, .discard, nil] as [ReviewDecision?])
            .allSatisfy { CleanupCopy.decisionLabel($0) != "Not labeled" })

    // Exact reviewable counts: the label count may include zero-content rows,
    // the Select All count never does.
    let visible = ReviewSelectionCounts(
        reviewable: 7, reviewableUnreviewed: 3, reviewableKeep: 2,
        reviewableReview: 1, reviewableNotUseful: 1
    )
    checkEqual("R2: All reviewable", visible.reviewable(for: .all), 7)
    checkEqual("R2: Unreviewed reviewable", visible.reviewable(for: .unreviewed), 3)
    checkEqual("R2: All Kept rows", visible.kept(for: .all), 2)
    checkEqual("R2: Unreviewed has no Kept rows", visible.kept(for: .unreviewed), 0)
    checkEqual("R2: All eligible non-Kept", visible.eligibleNonKept(for: .all), 5)
    checkEqual("R2: Keep chip eligible non-Kept",
               visible.eligibleNonKept(for: .keep), 0)
    checkEqual("R2: Needs a look eligible non-Kept",
               visible.eligibleNonKept(for: .review), 1)

    // F6.15 cleanup action: enabled only with at least one selection.
    check("R2: cleanup action is disabled at zero", !ReviewCleanupAction.isEnabled(0))
    check("R2: cleanup action is enabled at one", ReviewCleanupAction.isEnabled(1))
    check("R2: cleanup action is enabled at the cap",
          ReviewCleanupAction.isEnabled(Cleanup.maxSelectionCount))
    checkEqual("R2: cleanup action title at zero",
               ReviewCleanupAction.title(0), "Review 0…")
    checkEqual("R2: cleanup action title at N",
               ReviewCleanupAction.title(50), "Review 50…")

    // A chip change clears the selection only in select mode, and says so with
    // the existing list-changed notice.
    checkEqual("R2: chip change in select mode shows the list-changed notice",
               ReviewChipChange.notice(wasSelecting: true),
               CleanupCopy.listChangedNotice)
    check("R2: chip change outside select mode is silent",
          ReviewChipChange.notice(wasSelecting: false) == nil)
    checkEqual("R2: list-changed copy is unchanged",
               CleanupCopy.listChangedNotice,
               "This list changed. Review the screenshots again.")

    // The reviewable rule is content only; a zero-content row is listed but
    // never selectable.
    let ocrRow = ReviewRow(
        assetID: "r2-row-ocr", createdAt: nil, score: 0.5, reason: "dense text",
        decision: nil, sourceApp: .none, ocrLineCount: 4, hasOCRText: true,
        cardCount: 0
    )
    let cardRow = ReviewRow(
        assetID: "r2-row-card", createdAt: nil, score: 0.5, reason: "contains a link",
        decision: nil, sourceApp: .none, ocrLineCount: 0, hasOCRText: false,
        cardCount: 2
    )
    let zeroRow = ReviewRow(
        assetID: "r2-row-zero", createdAt: nil, score: 0.5,
        reason: "looks like a status bar", decision: nil, sourceApp: .none,
        ocrLineCount: 0, hasOCRText: false, cardCount: 0
    )
    check("R2: OCR text is reviewable", ocrRow.isReviewable)
    check("R2: card content is reviewable", cardRow.isReviewable)
    check("R2: zero content is not reviewable", !zeroRow.isReviewable)
    check("R2: a review row maps to the same R1 candidate",
          ocrRow.cleanupCandidate.hasContent
            && cardRow.cleanupCandidate.hasContent
            && !zeroRow.cleanupCandidate.hasContent)
    checkEqual("R2: the R1 candidate keeps the card count",
               cardRow.cleanupCandidate.cardCount, 2)
    checkEqual("R2: the default sort is newest", ReviewSort.default, .newest)

    // Chip membership: a reviewable row belongs to exactly its tag's chip, and a
    // zero-content row belongs to none (R2 F4).
    let sample = [ocrRow, cardRow, zeroRow,
                  ocrRow.with(decision: .keep),
                  ocrRow.with(decision: .review),
                  ocrRow.with(decision: .discard)]
    checkEqual("R2: All keeps every reviewable row",
               ReviewChipFiltering.rows(sample, chip: .all).count, 5)
    checkEqual("R2: Unreviewed keeps only reviewable untagged rows",
               ReviewChipFiltering.rows(sample, chip: .unreviewed).count, 2)
    check("R2: no chip contains the zero-content row",
          ReviewChip.allCases.allSatisfy { chip in
              !ReviewChipFiltering.rows(sample, chip: chip)
                  .contains { $0.assetID == zeroRow.assetID }
          })
    checkEqual("R2: Keep keeps only keep rows",
               ReviewChipFiltering.rows(sample, chip: .keep).map(\.assetID),
               [ocrRow.assetID])
    checkEqual("R2: Needs a look keeps only review rows",
               ReviewChipFiltering.rows(sample, chip: .review).count, 1)
    checkEqual("R2: Not useful keeps only discard rows",
               ReviewChipFiltering.rows(sample, chip: .notUseful).count, 1)
    check("R2: a current snapshot excludes the old chip",
          !ReviewChipFiltering.rows(
              [ocrRow.with(decision: .keep)], chip: .unreviewed
          ).contains { $0.assetID == ocrRow.assetID })
    check("R2: a current snapshot includes the new chip",
          ReviewChipFiltering.rows(
              [ocrRow.with(decision: .keep)], chip: .keep
          ).contains { $0.assetID == ocrRow.assetID })
}

// Per-chip Select All over the R1 machinery: same cap, same Kept rule, same
// notices, and a failed or stalled walk never changes the selection.
do {
    func chipCandidate(
        _ id: String, decision: ReviewDecision? = nil,
        ocr: Bool = true, card: Bool = false
    ) -> CleanupCandidate {
        syntheticSelectionCandidate(id, decision: decision, ocr: ocr, card: card)
    }
    func page(
        _ candidates: [CleanupCandidate], cursor: String?, hasMore: Bool
    ) -> CleanupPage {
        CleanupPage(
            candidates: candidates,
            nextCursor: cursor.map { CleanupPageCursor(createdAtRaw: 0, assetID: $0) },
            hasMore: hasMore
        )
    }

    // Unreviewed chip: three reviewable and one zero-content row on one page.
    let untagged = [
        chipCandidate("r2-cs-a"), chipCandidate("r2-cs-b"),
        chipCandidate("r2-cs-c", card: true),
        chipCandidate("r2-cs-zero", ocr: false),
    ]
    let untaggedCounts = ReviewSelectionCounts(
        reviewable: 3, reviewableUnreviewed: 3, reviewableKeep: 0,
        reviewableReview: 0, reviewableNotUseful: 0
    )
    let untaggedWalk = await CleanupSelectAll.walk(
        exactFilterCount: 3,
        room: Cleanup.maxSelectionCount,
        alreadySelected: [],
        scope: { ReviewChip.unreviewed.includes($0.decision) }
    ) { _ in page(untagged, cursor: nil, hasMore: false) }
    checkEqual("R2: Unreviewed walk takes every eligible row",
               untaggedWalk.candidates.count, 3)
    checkEqual("R2: Unreviewed walk reads one page", untaggedWalk.pagesRead, 1)
    checkEqual("R2: Unreviewed walk ends exhausted", untaggedWalk.stop, .exhausted)
    check("R2: Unreviewed walk never takes the zero-content row",
          untaggedWalk.candidates.allSatisfy { $0.hasContent })

    var chipSelection = CleanupSelection()
    let untaggedChange = ReviewChipSelectAll.apply(
        plan: untaggedWalk, chip: .unreviewed, counts: untaggedCounts,
        selection: &chipSelection
    )
    checkEqual("R2: per-chip Select All selects the exact rows", chipSelection.count, 3)
    check("R2: an exhausted chip raises no cap notice", untaggedChange.notices.isEmpty)
    check("R2: a complete chip is complete", chipSelection.isComplete(
        filterCount: 3, filterKeptCount: 0
    ))
    checkEqual("R2: a complete chip offers Deselect All",
               ReviewChipSelectAll.title(
                   chip: .unreviewed, counts: untaggedCounts, selection: chipSelection
               ), CleanupCopy.deselectAll)
    check("R2: a complete chip keeps Select All enabled",
          ReviewChipSelectAll.isEnabled(
              chip: .unreviewed, counts: untaggedCounts, selection: chipSelection
          ))
    _ = chipSelection.deselectAll()
    check("R2: Deselect All clears the chip selection", chipSelection.isEmpty)

    // Keep chip: nothing is bulk-selected, but the Kept rule is explained.
    let keptPlan = CleanupSelectAll.Plan(
        candidates: [], stop: .exhausted, pagesRead: 1
    )
    let keepCounts = ReviewSelectionCounts(
        reviewable: 2, reviewableUnreviewed: 0, reviewableKeep: 2,
        reviewableReview: 0, reviewableNotUseful: 0
    )
    let keptChange = ReviewChipSelectAll.apply(
        plan: keptPlan, chip: .keep, counts: keepCounts, selection: &chipSelection
    )
    check("R2: the Keep chip selects nothing in bulk", chipSelection.isEmpty)
    checkEqual("R2: the Keep chip explains the Kept rule",
               keptChange.notices, [.keptSkipped])
    checkEqual("R2: the Keep chip uses the existing Kept copy",
               keptChange.noticeText, CleanupCopy.keptNotice)
    check("R2: the Keep chip keeps Select All enabled to explain",
          ReviewChipSelectAll.isEnabled(
              chip: .keep, counts: keepCounts, selection: chipSelection
          ))
    check("R2: an empty chip disables Select All",
          !ReviewChipSelectAll.isEnabled(
              chip: .notUseful,
              counts: ReviewSelectionCounts(),
              selection: CleanupSelection()
          ))
    checkEqual("R2: an empty chip still reads Select All",
               ReviewChipSelectAll.title(
                   chip: .notUseful, counts: ReviewSelectionCounts(),
                   selection: CleanupSelection()
               ), CleanupCopy.selectAll)

    // Not useful chip: only the discard rows, newest-first from the reader.
    let discardRows = [
        chipCandidate("r2-cs-d1", decision: .discard),
        chipCandidate("r2-cs-d2", decision: .discard),
        chipCandidate("r2-cs-keep", decision: .keep),
    ]
    var discardSelection = CleanupSelection()
    let discardWalk = await CleanupSelectAll.walk(
        exactFilterCount: 2,
        room: Cleanup.maxSelectionCount,
        alreadySelected: [],
        scope: { ReviewChip.notUseful.includes($0.decision) }
    ) { _ in page(discardRows, cursor: nil, hasMore: false) }
    _ = ReviewChipSelectAll.apply(
        plan: discardWalk, chip: .notUseful,
        counts: ReviewSelectionCounts(
            reviewable: 3, reviewableUnreviewed: 0, reviewableKeep: 1,
            reviewableReview: 0, reviewableNotUseful: 2
        ),
        selection: &discardSelection
    )
    checkEqual("R2: Not useful selects only discard rows",
               discardSelection.identifiers, ["r2-cs-d1", "r2-cs-d2"])

    // 50-cap per chip: 51 eligible untagged rows, the click caps and says so.
    let fiftyOne = (0..<51).map { chipCandidate("r2-cs-cap-\($0)") }
    let capWalk = await CleanupSelectAll.walk(
        exactFilterCount: 51,
        room: Cleanup.maxSelectionCount,
        alreadySelected: [],
        scope: { ReviewChip.unreviewed.includes($0.decision) }
    ) { _ in page(fiftyOne, cursor: nil, hasMore: false) }
    checkEqual("R2: the per-chip walk stops at the cap", capWalk.candidates.count, 50)
    checkEqual("R2: the per-chip walk reports the cap", capWalk.stop, .cap)
    let capCounts = ReviewSelectionCounts(
        reviewable: 51, reviewableUnreviewed: 51, reviewableKeep: 0,
        reviewableReview: 0, reviewableNotUseful: 0
    )
    var capSelection = CleanupSelection()
    let capChange = ReviewChipSelectAll.apply(
        plan: capWalk, chip: .unreviewed, counts: capCounts,
        selection: &capSelection
    )
    checkEqual("R2: per-chip Select All caps at 50", capSelection.count, 50)
    checkEqual("R2: the cap notice is shown once", capChange.notices, [.cap])
    checkEqual("R2: the cap notice is the existing copy",
               capChange.noticeText, CleanupCopy.capNotice)
    check("R2: a capped chip stays incomplete", !capSelection.isComplete(
        filterCount: 51, filterKeptCount: 0
    ))
    let fiftyFirst = capSelection.toggle(chipCandidate("r2-cs-cap-extra"))
    check("R2: the 51st manual check is refused", fiftyFirst.refused)
    checkEqual("R2: the 51st refusal shows the cap notice",
               fiftyFirst.notices, [.cap])
    checkEqual("R2: the 51st refusal leaves 50 selected", capSelection.count, 50)
    let repeatChange = ReviewChipSelectAll.apply(
        plan: capWalk, chip: .unreviewed, counts: capCounts,
        selection: &capSelection
    )
    checkEqual("R2: a repeated per-chip Select All adds nothing",
               repeatChange.notices, [.cap])
    checkEqual("R2: a full chip still reads Select All",
               ReviewChipSelectAll.title(
                   chip: .unreviewed, counts: capCounts, selection: capSelection
               ), CleanupCopy.selectAll)

    // A failed or stalled walk applies nothing and keeps the selection.
    var stableSelection = CleanupSelection()
    _ = stableSelection.toggle(chipCandidate("r2-cs-stable"))
    let failedPlan = CleanupSelectAll.Plan(stop: .failed)
    let failedChange = ReviewChipSelectAll.apply(
        plan: failedPlan, chip: .unreviewed, counts: capCounts,
        selection: &stableSelection
    )
    check("R2: a failed walk applies nothing", !failedChange.changed)
    checkEqual("R2: a failed walk keeps the selection", stableSelection.count, 1)
    let stalledPlan = CleanupSelectAll.Plan(stop: .stalled)
    let stalledChange = ReviewChipSelectAll.apply(
        plan: stalledPlan, chip: .unreviewed, counts: capCounts,
        selection: &stableSelection
    )
    check("R2: a stalled walk applies nothing", !stalledChange.changed)
    checkEqual("R2: a stalled walk keeps the selection", stableSelection.count, 1)
}

// Real vault: exact chip counts, chip paging with no stale row, the reviewable
// selection counts, and consistency after a tag change.
do {
    let chipURL = tempDirectory.appendingPathComponent("review-chips.sqlite")
    let chipDB = try VaultDatabase(url: chipURL)
    let chipBase = Date(timeIntervalSince1970: 1_767_369_600)
    let ids = ["r2-db-a", "r2-db-b", "r2-db-c", "r2-db-d",
               "r2-db-e", "r2-db-f", "r2-db-g", "r2-db-h"]
    for (offset, id) in ids.enumerated() {
        try register(
            chipDB, id: id, created: chipBase.addingTimeInterval(-Double(offset) * 60)
        )
    }
    for id in ["r2-db-a", "r2-db-b", "r2-db-e", "r2-db-f", "r2-db-g", "r2-db-h"] {
        _ = try chipDB.saveOCR(
            assetID: id,
            lines: [("Synthetic chip line", 0.9, 0.05, 0.04, 0.90, 0.05)],
            engine: "synthetic",
            languages: "synthetic"
        )
    }
    for (offset, id) in ids.enumerated() {
        try chipDB.markIndexed(
            id, sourceGuess: nil, sourceConfidence: nil,
            usefulnessScore: 0.5 - Double(offset) * 0.01,
            usefulnessReason: "mixed signals"
        )
    }
    check(
        "R2: a card-only screenshot is seeded",
        insertRawCard(
            chipURL, assetID: "r2-db-c", cardID: "r2-db-c-card",
            body: "Synthetic card body", fieldsJSON: "{}"
        )
    )
    try chipDB.setDecision(.keep, forAsset: "r2-db-e")
    try chipDB.setDecision(.review, forAsset: "r2-db-f")
    try chipDB.setDecision(.discard, forAsset: "r2-db-g")
    try chipDB.setDecision(.discard, forAsset: "r2-db-h")

    let stored = try chipDB.decisionCounts()
    checkEqual("R2: stored Keep count", stored.keep, 1)
    checkEqual("R2: stored Needs a look count", stored.review, 1)
    checkEqual("R2: stored Not useful count", stored.discard, 2)
    checkEqual("R2: stored Unreviewed count", stored.undecided, 4)

    // R2 F4: the chip labels are the content-filtered counts, so the zero-content
    // row is in no chip and the four tag counts sum to All.
    let selectionCounts = try chipDB.reviewSelectionCounts()
    checkEqual("R2: exact reviewable total", selectionCounts.reviewable, 7)
    checkEqual("R2: exact unreviewed reviewable",
               selectionCounts.reviewableUnreviewed, 3)
    checkEqual("R2: exact Kept reviewable", selectionCounts.reviewableKeep, 1)
    checkEqual("R2: exact Needs a look reviewable",
               selectionCounts.reviewableReview, 1)
    checkEqual("R2: exact Not useful reviewable",
               selectionCounts.reviewableNotUseful, 2)
    checkEqual("R2: exact saved-cards count for the caption",
               selectionCounts.savedCards, 1)
    checkEqual("R2: exact zero-content remainder", selectionCounts.noContent, 1)
    check("R2: the real four tag counts sum to All",
          selectionCounts.tagsSumToAll)
    checkEqual("R2: the real caption's N is the All chip",
               CleanupCopy.countCaption(
                   ready: selectionCounts.reviewable,
                   cards: selectionCounts.savedCards
               ),
               "7 ready to review · 1 saved card")
    checkEqual("R2: the real zero-content caption",
               CleanupCopy.noContentCaption(selectionCounts.noContent),
               "1 has no text to review.")
    let chips = ReviewChipCounts(review: selectionCounts)
    checkEqual("R2: All chip count is the reviewable total",
               chips.count(for: .all), 7)
    checkEqual("R2: Unreviewed chip count", chips.count(for: .unreviewed), 3)
    checkEqual("R2: Keep chip count", chips.count(for: .keep), 1)
    checkEqual("R2: Needs a look chip count", chips.count(for: .review), 1)
    checkEqual("R2: Not useful chip count", chips.count(for: .notUseful), 2)
    check("R2: the zero-content row is counted once and chipped never",
          selectionCounts.indexed == 8)
    check("R2: a zero-content row is not selectable",
          selectionCounts.eligibleNonKept(for: .unreviewed) == 3)

    let allPage = try chipDB.reviewChipPage(chip: .all)
    checkEqual("R2: All chip page holds every reviewable row",
               allPage.candidates.count, 7)
    check("R2: All chip page hides the zero-content row",
          !allPage.candidates.contains { $0.assetID == "r2-db-d" })
    check("R2: All chip page is exhausted", !allPage.hasMore)
    let unreviewedPage = try chipDB.reviewChipPage(chip: .unreviewed)
    checkEqual("R2: Unreviewed chip page holds three rows",
               unreviewedPage.candidates.count, 3)
    checkEqual("R2: Unreviewed chip page is newest-first",
               unreviewedPage.candidates.map(\.assetID),
               ["r2-db-a", "r2-db-b", "r2-db-c"])
    check("R2: the card-only row carries its card count",
          unreviewedPage.candidates.first { $0.assetID == "r2-db-c" }?.cardCount == 1)
    let keepPage = try chipDB.reviewChipPage(chip: .keep)
    checkEqual("R2: Keep chip page holds the Kept row",
               keepPage.candidates.map(\.assetID), ["r2-db-e"])
    let reviewPage = try chipDB.reviewChipPage(chip: .review)
    checkEqual("R2: Needs a look chip page holds the review row",
               reviewPage.candidates.map(\.assetID), ["r2-db-f"])
    let notUsefulPage = try chipDB.reviewChipPage(chip: .notUseful)
    checkEqual("R2: Not useful chip page holds both discard rows",
               notUsefulPage.candidates.map(\.assetID), ["r2-db-g", "r2-db-h"])

    // Keyset paging inside one chip: no overlap, no gap, no stale row.
    let pageOne = try chipDB.reviewChipPage(chip: .unreviewed, limit: 2)
    checkEqual("R2: chip page one", pageOne.candidates.map(\.assetID),
               ["r2-db-a", "r2-db-b"])
    checkEqual("R2: chip page one continues", pageOne.hasMore, true)
    let pageTwo = try chipDB.reviewChipPage(
        chip: .unreviewed, after: pageOne.nextCursor, limit: 2
    )
    checkEqual("R2: chip page two", pageTwo.candidates.map(\.assetID), ["r2-db-c"])
    checkEqual("R2: chip page two ends", pageTwo.hasMore, false)
    check("R2: a finished chip page returns no cursor", pageTwo.nextCursor == nil)

    // A tag change is reflected by both the counts and the next chip page; a
    // row can never linger in the chip it just left.
    let reviewRows = try chipDB.reviewRows()
    checkEqual("R2: review snapshot covers every indexed row", reviewRows.count, 8)
    check("R2: review snapshot marks OCR content",
          reviewRows.first { $0.assetID == "r2-db-a" }?.isReviewable == true)
    check("R2: review snapshot marks card-only content",
          reviewRows.first { $0.assetID == "r2-db-c" }?.isReviewable == true)
    check("R2: review snapshot marks the zero-content row",
          reviewRows.first { $0.assetID == "r2-db-d" }?.isReviewable == false)
    check("R2: chip membership keeps the zero-content row out of every chip",
          ReviewChip.allCases.allSatisfy { chip in
              !ReviewChipFiltering.rows(reviewRows, chip: chip)
                  .contains { $0.assetID == "r2-db-d" }
          })
    checkEqual("R2: All membership equals the reviewable count",
               ReviewChipFiltering.rows(reviewRows, chip: .all).count, 7)
    let noContentPage = try chipDB.cleanupPage(filter: .noContent)
    checkEqual("R2: the no-content group page holds only the zero-content row",
               noContentPage.candidates.map(\.assetID), ["r2-db-d"])
    var unreviewedSelection = CleanupSelection()
    unreviewedSelection.replaceSelection(
        unreviewedPage.candidates.filter { $0.assetID != "r2-db-c" }
    )
    try chipDB.setDecision(.keep, forAsset: "r2-db-a")
    let retagged = try chipDB.reviewRows()
    let reconcileChange = unreviewedSelection.reconcile(
        loaded: retagged.map(\.cleanupCandidate)
    )
    check("R2: a retagged selected row is unchecked", reconcileChange.changed)
    check("R2: a retagged row leaves the selection",
          !unreviewedSelection.contains("r2-db-a"))
    checkEqual("R2: the rest of the selection survives",
               unreviewedSelection.count, 1)
    let retaggedCounts = try chipDB.decisionCounts()
    checkEqual("R2: Unreviewed count drops after a tag change",
               retaggedCounts.undecided, 3)
    checkEqual("R2: Keep count rises after a tag change", retaggedCounts.keep, 2)
    let refreshedUnreviewed = try chipDB.reviewChipPage(chip: .unreviewed)
    check("R2: no stale row in the chip after a tag change",
          !refreshedUnreviewed.candidates.contains { $0.assetID == "r2-db-a" })
    let refreshedKeep = try chipDB.reviewChipPage(chip: .keep)
    check("R2: the retagged row appears in its new chip",
          refreshedKeep.candidates.contains { $0.assetID == "r2-db-a" })
    let refreshedSelectionCounts = try chipDB.reviewSelectionCounts()
    checkEqual("R2: exact unreviewed count follows the tag change",
               refreshedSelectionCounts.reviewableUnreviewed, 2)
    checkEqual("R2: exact Kept count follows the tag change",
               refreshedSelectionCounts.reviewableKeep, 2)
    check("R2: the partition holds after a tag change",
          refreshedSelectionCounts.tagsSumToAll)

    // Undo of a tag change restores both chips and counts.
    try chipDB.clearDecision(forAsset: "r2-db-a")
    let revertedCounts = try chipDB.decisionCounts()
    checkEqual("R2: clearing a tag returns the row to Unreviewed",
               revertedCounts.undecided, 4)
    let revertedPage = try chipDB.reviewChipPage(chip: .unreviewed)
    check("R2: the row returns to the Unreviewed chip",
          revertedPage.candidates.contains { $0.assetID == "r2-db-a" })

    // Cleanup seeding: every selected identifier resolves to a live reviewable
    // candidate, and a zero-content identifier is refused rather than dropped.
    for id in ["r2-db-a", "r2-db-b", "r2-db-c"] {
        let candidate = try chipDB.cleanupCandidate(assetID: id)
        check("R2: a seeded identifier resolves to a live candidate",
              candidate?.assetID == id && candidate?.hasContent == true)
    }
    let zeroContentSeed = try chipDB.cleanupCandidate(assetID: "r2-db-d")
    check("R2: a zero-content identifier is never a seedable candidate",
          zeroContentSeed == nil)
    let vanishedSeed = try chipDB.cleanupCandidate(assetID: "r2-db-missing")
    check("R2: a vanished seeded identifier resolves to nil", vanishedSeed == nil)

    // The per-chip walk driven by the real database reader fills the chip in
    // shipped order without reading past the end.
    var realSelection = CleanupSelection()
    let realWalk = await CleanupSelectAll.walk(
        exactFilterCount: try chipDB.reviewSelectionCounts()
            .reviewable(for: .unreviewed),
        room: Cleanup.maxSelectionCount,
        alreadySelected: [],
        scope: { ReviewChip.unreviewed.includes($0.decision) }
    ) { cursor in
        try? chipDB.reviewChipPage(chip: .unreviewed, after: cursor)
    }
    checkEqual("R2: the real walk reads the Unreviewed chip in one page",
               realWalk.pagesRead, 1)
    let realChange = ReviewChipSelectAll.apply(
        plan: realWalk, chip: .unreviewed,
        counts: try chipDB.reviewSelectionCounts(), selection: &realSelection
    )
    checkEqual("R2: the real walk selects exactly the chip",
               realSelection.identifiers, ["r2-db-a", "r2-db-b", "r2-db-c"])
    check("R2: the real walk raises no cap notice", realChange.notices.isEmpty)
}

// MARK: v2 re-derivation cost (synthetic; aggregate timing only)

// C-REDERIVE-5a: the pass-specific byte floor, tested at its boundary. Strictly
// below 512 MB pauses; the floor itself and 1 GB may write.
check("rescore floor pauses at 0 bytes", EntityRescore.isDiskTight(freeBytes: 0))
check(
    "rescore floor pauses one byte below the floor",
    EntityRescore.isDiskTight(freeBytes: 511_999_999)
)
check(
    "rescore floor allows exactly the floor",
    !EntityRescore.isDiskTight(freeBytes: 512_000_000)
)
check("rescore floor allows 1 GB", !EntityRescore.isDiskTight(freeBytes: 1_000_000_000))

let rescoreTimingLines = [
    "9:41", "Synthetic heading", "Dec 25", "Call +1 415 555 0100",
    "$12.34 total", "Synthetic closing line",
]
let rescoreTimingStart = CFAbsoluteTimeGetCurrent()
var rescoreTimingEntities = 0
for index in 0..<1_000 {
    let input = RescoreInput(
        assetID: "synthetic-timing-\(index)",
        ocrAt: nil,
        lines: rescoreTimingLines.enumerated().map { offset, text in
            RescoreLine(
                lineID: Int64(offset + 1),
                text: text,
                box: UsefulnessBox(
                    x: 0.05,
                    y: 0.04 + Double(offset) * 0.12,
                    width: 0.90,
                    height: 0.08
                )
            )
        }
    )
    rescoreTimingEntities += EntityRescore.rescore(input).entities.count
}
let rescoreTimingMs = (CFAbsoluteTimeGetCurrent() - rescoreTimingStart) * 1000
check("rescore timing exercises entities", rescoreTimingEntities > 0)
print(String(
    format: "rescore cost: %.1f ms per 1,000 synthetic assets (extract + score, no I/O)",
    rescoreTimingMs
))

// MARK: - Search-results selection rules (wireframe "Use case 01")

func searchCandidate(
    _ id: String,
    decision: ReviewDecision? = nil,
    hasOCRText: Bool = true
) -> CleanupCandidate {
    CleanupCandidate(
        assetID: id,
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        score: nil,
        decision: decision,
        lineCount: hasOCRText ? 3 : 0,
        cardCount: 0,
        hasOCRText: hasOCRText,
        hasCardContent: false
    )
}

checkEqual(
    "search header plural",
    SearchCopy.header(count: 24, query: "duolingo"),
    "24 results for “duolingo”"
)
checkEqual("search header singular", SearchCopy.header(count: 1, query: "x"), "1 result for “x”")
checkEqual("search header capped", SearchCopy.header(count: 50, query: "q"), "50+ results for “q”")
checkEqual("search selected-of copy", SearchCopy.selectedOf(4, total: 24), "4 selected of 24")
checkEqual("search selected-of capped", SearchCopy.selectedOf(4, total: 50), "4 selected of 50+")
checkEqual("search position copy", SearchCopy.position(index: 1, total: 24), "02 / 24")
checkEqual("search counter copy", SearchCopy.counter(index: 1, total: 24), "2 of 24")
checkEqual("search status unreviewed", SearchCopy.statusPrimary(nil), "Unreviewed")
checkEqual("search status checked", SearchCopy.statusPrimary(.keep), "Checked")
checkEqual("search status not useful", SearchCopy.statusPrimary(.discard), "Not useful")
checkEqual("search status flagged", SearchCopy.statusFlag(.review), "Flagged")
checkEqual("search status not flagged", SearchCopy.statusFlag(.keep), "Not flagged")
checkEqual("search card title fallback", SearchCopy.cardTitle(sourceApp: nil), "Screenshot")
checkEqual("search card title label", SearchCopy.cardTitle(sourceApp: "Duolingo"), "Duolingo")
checkEqual("search line copy singular", SearchCopy.lineText(1), "1 line")
checkEqual("search card meta no date", SearchCopy.cardMeta(date: nil, lineCount: 12), "12 lines")
checkEqual("search export action copy", SearchCopy.exportAction, "Export content")
checkEqual("search delete action copy", SearchCopy.deleteAction, "Delete")
checkEqual("search select-all copy", SearchCopy.selectAll, "Select all")
checkEqual("search clear-all copy", SearchCopy.clearAll, "Clear all")

let searchHitsFixture = [
    SearchHit(assetID: "s1", createdAt: Date(timeIntervalSince1970: 100), snippet: "synthetic", matchCount: 1),
    SearchHit(assetID: "s2", createdAt: nil, snippet: "synthetic two", matchCount: 2),
    SearchHit(assetID: "s1", createdAt: Date(timeIntervalSince1970: 100), snippet: "dup", matchCount: 1),
]
let s1Detail = SearchResultDetail(
    candidate: searchCandidate("s1"), sourceApp: "Duolingo", indexed: true
)
let s2Zero = SearchResultDetail(
    candidate: searchCandidate("s2", hasOCRText: false), sourceApp: nil, indexed: true
)
let searchOrdered = SearchSelectionRules.candidates(
    hits: searchHitsFixture, details: ["s1": s1Detail, "s2": s2Zero]
)
checkEqual("search candidates dedupe", searchOrdered.map(\.assetID), ["s1"])
let searchMissing = SearchSelectionRules.candidates(hits: [searchHitsFixture[1]], details: [:])
checkEqual("search hit without detail is selectable", searchMissing.map(\.assetID), ["s2"])
check("search fallback candidate has OCR content", searchMissing.first?.hasContent == true)

checkEqual("search select-mode title zero", SearchCopy.selectionTitle(0), "Select")
checkEqual("search select-mode title count", SearchCopy.selectionTitle(4), "4 selected")
checkEqual("search filters chip idle", SearchCopy.filtersChip(activeCount: 0), "Filters")
checkEqual("search filters chip active", SearchCopy.filtersChip(activeCount: 1), "Filters · 1")
checkEqual("search card date nil", SearchCopy.cardDate(nil), "No date")
checkEqual("search card caption no date", SearchCopy.cardCaption(sourceApp: "Duolingo", date: nil), "Duolingo")
checkEqual("search card caption fallback", SearchCopy.cardCaption(sourceApp: nil, date: nil), "Screenshot")
check("search card caption with date", SearchCopy.cardCaption(sourceApp: "Duolingo", date: Date()).hasPrefix("Duolingo · "))
checkEqual("search chips screenshots copy", SearchCopy.chipsScreenshots, "Screenshots")
checkEqual("search chips newest copy", SearchCopy.chipsNewest, "Newest first")
checkEqual("search chips oldest copy", SearchCopy.chipsOldest, "Oldest first")
checkEqual("manual check confirm copy", SearchCopy.confirm, "Mark as checked")

let s3Detail = SearchResultDetail(
    candidate: searchCandidate("s3"), sourceApp: "Notes", indexed: true
)
let searchSortHits = [
    SearchHit(assetID: "s1", createdAt: Date(timeIntervalSince1970: 100), snippet: "a", matchCount: 1),
    SearchHit(assetID: "s2", createdAt: nil, snippet: "b", matchCount: 1),
    SearchHit(assetID: "s3", createdAt: Date(timeIntervalSince1970: 200), snippet: "c", matchCount: 1),
]
let searchSortDetails = ["s1": s1Detail, "s2": s2Zero, "s3": s3Detail]
checkEqual(
    "search sort newest first",
    SearchSelectionRules.orderedHits(
        searchSortHits, details: searchSortDetails, newestFirst: true, sourceApp: nil
    ).map(\.assetID),
    ["s3", "s1", "s2"]
)
checkEqual(
    "search sort oldest first",
    SearchSelectionRules.orderedHits(
        searchSortHits, details: searchSortDetails, newestFirst: false, sourceApp: nil
    ).map(\.assetID),
    ["s1", "s3", "s2"]
)
checkEqual(
    "search source filter matches",
    SearchSelectionRules.orderedHits(
        searchSortHits, details: searchSortDetails, newestFirst: true, sourceApp: "Notes"
    ).map(\.assetID),
    ["s3"]
)
checkEqual(
    "search source filter no matches",
    SearchSelectionRules.orderedHits(
        searchSortHits, details: searchSortDetails, newestFirst: true, sourceApp: "Missing"
    ).map(\.assetID),
    []
)
checkEqual(
    "search available sources sorted",
    SearchSelectionRules.availableSources(hits: searchSortHits, details: searchSortDetails),
    ["Duolingo", "Notes"]
)

let searchMany = (1...60).map { searchCandidate(String(format: "r%02d", $0)) }
var searchSel = CleanupSelection()
let searchSelChange = SearchSelectionRules.selectAll(selection: &searchSel, ordered: searchMany)
checkEqual("search select all caps at 50", searchSel.count, 50)
check("search select all cap notice", searchSelChange.notices.contains(.cap))
checkEqual(
    "search select all order",
    SearchSelectionRules.selectedIDs(selection: searchSel, ordered: searchMany).first,
    "r01"
)
checkEqual(
    "search select all title before",
    SearchSelectionRules.middleTitle(selection: CleanupSelection(), ordered: searchMany),
    "Select all"
)
let searchSmall = (1...3).map { searchCandidate("small-\($0)") }
var searchSmallSel = CleanupSelection()
let searchSmallChange = SearchSelectionRules.selectAll(
    selection: &searchSmallSel, ordered: searchSmall
)
check("search select all small no notice", searchSmallChange.notices.isEmpty)
checkEqual(
    "search select all completes",
    SearchSelectionRules.middleTitle(selection: searchSmallSel, ordered: searchSmall),
    "Clear all"
)
var searchSmallCleared = searchSmallSel
_ = searchSmallCleared.deselectAll()
checkEqual(
    "search clear all title reverts",
    SearchSelectionRules.middleTitle(selection: searchSmallCleared, ordered: searchSmall),
    "Select all"
)

let searchWithKept = [
    searchCandidate("k1", decision: .keep),
    searchCandidate("k2"),
    searchCandidate("k3"),
]
var searchKeptSel = CleanupSelection()
let searchKeptChange = SearchSelectionRules.selectAll(
    selection: &searchKeptSel, ordered: searchWithKept
)
check(
    "search select all skips kept",
    !searchKeptSel.contains("k1") && searchKeptSel.contains("k2") && searchKeptSel.contains("k3")
)
check("search select all kept notice", searchKeptChange.notices.contains(.keptSkipped))
checkEqual(
    "search select all kept complete",
    SearchSelectionRules.middleTitle(selection: searchKeptSel, ordered: searchWithKept),
    "Clear all"
)
var searchAllKeptSel = CleanupSelection()
let searchAllKeptChange = SearchSelectionRules.selectAll(
    selection: &searchAllKeptSel, ordered: [searchCandidate("k1", decision: .keep)]
)
check("search select all all-kept adds nothing", searchAllKeptSel.isEmpty)
check("search select all all-kept explains", searchAllKeptChange.notices.contains(.keptSkipped))

check(
    "search single selection nil at zero",
    SearchSelectionRules.singleSelectionID(CleanupSelection()) == nil
)
var searchOneSel = CleanupSelection()
_ = searchOneSel.toggle(searchCandidate("one"))
checkEqual("search single selection id", SearchSelectionRules.singleSelectionID(searchOneSel), "one")
_ = searchOneSel.toggle(searchCandidate("two"))
check(
    "search single selection nil at two",
    SearchSelectionRules.singleSelectionID(searchOneSel) == nil
)

let sweepOrder = [
    searchCandidate("t1", decision: .keep),
    searchCandidate("t2"),
    searchCandidate("t3"),
    searchCandidate("t4"),
]
checkEqual("search sweep mode adds", SearchSelectionRules.sweepMode(startSelected: false), .add)
checkEqual("search sweep mode removes", SearchSelectionRules.sweepMode(startSelected: true), .remove)
var sweepSel = CleanupSelection()
let sweepAdd = SearchSelectionRules.sweep(
    selection: &sweepSel, ordered: sweepOrder, mode: .add, visiting: ["t1", "t2", "t3"]
)
check(
    "search sweep adds visited",
    sweepSel.contains("t2") && sweepSel.contains("t3") && !sweepSel.contains("t4")
)
check(
    "search sweep add skips kept",
    !sweepSel.contains("t1") && sweepAdd.notices.contains(.keptSkipped)
)
var sweepBack = sweepSel
let sweepRemove = SearchSelectionRules.sweep(
    selection: &sweepBack, ordered: sweepOrder, mode: .remove, visiting: ["t2"]
)
check(
    "search sweep removes visited",
    !sweepBack.contains("t2") && sweepBack.contains("t3") && sweepRemove.changed
)
var sweepFull = CleanupSelection()
_ = SearchSelectionRules.selectAll(selection: &sweepFull, ordered: searchMany)
let sweepCap = SearchSelectionRules.sweep(
    selection: &sweepFull, ordered: searchMany, mode: .add, visiting: ["r60"]
)
check("search sweep respects cap", sweepFull.count == 50 && !sweepFull.contains("r60"))
check("search sweep cap notice", sweepCap.notices.contains(.cap))

let sweepFrames: [String: CGRect] = [
    "g1": CGRect(x: 0, y: 0, width: 100, height: 100),
    "g2": CGRect(x: 110, y: 0, width: 100, height: 100),
    "g3": CGRect(x: 220, y: 0, width: 100, height: 100),
    "g4": CGRect(x: 110, y: 120, width: 100, height: 100),
]
checkEqual(
    "search sweep path hits row",
    SearchSelectionRules.tileIDs(
        alongFrom: CGPoint(x: 20, y: 40),
        to: CGPoint(x: 250, y: 40),
        frames: sweepFrames,
        ordered: ["g1", "g2", "g3", "g4"]
    ),
    ["g1", "g2", "g3"]
)
check(
    "search sweep path gap empty",
    SearchSelectionRules.tileIDs(
        alongFrom: CGPoint(x: 20, y: 110),
        to: CGPoint(x: 90, y: 110),
        frames: sweepFrames,
        ordered: ["g1", "g2"]
    ).isEmpty
)
checkEqual(
    "search sweep path crosses down",
    SearchSelectionRules.tileIDs(
        alongFrom: CGPoint(x: 150, y: 50),
        to: CGPoint(x: 150, y: 170),
        frames: sweepFrames,
        ordered: ["g2", "g4"]
    ),
    ["g2", "g4"]
)

checkEqual("search pager next", SearchSelectionRules.step(from: 1, by: 1, total: 24), 2)
checkEqual("search pager wraps forward", SearchSelectionRules.step(from: 23, by: 1, total: 24), 0)
checkEqual("search pager wraps back", SearchSelectionRules.step(from: 0, by: -1, total: 24), 23)
check("search pager single result nil", SearchSelectionRules.step(from: 0, by: 1, total: 1) == nil)

checkEqual(
    "manual flag sets review",
    SearchSelectionRules.nextDecision(current: nil, action: .flag),
    .review
)
check("manual flag toggles off", SearchSelectionRules.nextDecision(current: .review, action: .flag) == nil)
checkEqual(
    "manual confirm sets keep",
    SearchSelectionRules.nextDecision(current: nil, action: .confirm),
    .keep
)
checkEqual(
    "manual confirm replaces flag",
    SearchSelectionRules.nextDecision(current: .review, action: .confirm),
    .keep
)
check("manual confirm toggles off", SearchSelectionRules.nextDecision(current: .keep, action: .confirm) == nil)
checkEqual(
    "manual flag replaces keep",
    SearchSelectionRules.nextDecision(current: .keep, action: .flag),
    .review
)

// Recent searches cache (top 5, editable). Pure rules, synthetic queries only.
checkEqual(
    "recent record trims and adds",
    RecentSearches.recording("  duolingo  ", into: []),
    ["duolingo"]
)
checkEqual(
    "recent record moves duplicate to front",
    RecentSearches.recording("streak", into: ["duolingo", "streak", "x"]),
    ["streak", "duolingo", "x"]
)
checkEqual(
    "recent record dedupes case-insensitively",
    RecentSearches.recording("Duolingo", into: ["duolingo", "streak"]),
    ["Duolingo", "streak"]
)
checkEqual(
    "recent record ignores blank",
    RecentSearches.recording("   ", into: ["duolingo"]),
    ["duolingo"]
)
checkEqual(
    "recent record caps at five newest",
    RecentSearches.recording("six", into: ["five", "four", "three", "two", "one"]),
    ["six", "five", "four", "three", "two"]
)
checkEqual(
    "recent apply edit trims, drops blanks and dupes, caps five",
    RecentSearches.applyEdit([" a ", "", "A", "b", "c", "d", "e", "f"]),
    ["a", "b", "c", "d", "e"]
)
checkEqual(
    "recent apply edit allows empty list",
    RecentSearches.applyEdit(["   ", ""]),
    []
)
checkEqual(
    "recent remove is case-insensitive",
    RecentSearches.removing("DUOLINGO", from: ["duolingo", "streak"]),
    ["streak"]
)
checkEqual(
    "recent remove last leaves empty",
    RecentSearches.removing("duolingo", from: ["duolingo"]),
    []
)
checkEqual("recent copy title", RecentSearchesCopy.title, "Recent searches")
checkEqual("recent copy edit", RecentSearchesCopy.edit, "Edit")

print("Stage B1 + C1 + C2 + v2/v3 harness: \(passed) checks passed, \(failures.count) failed")

for failure in failures {
    print("FAIL: \(failure)")
}
if !failures.isEmpty {
    exit(1)
}
print("HARNESS PASS")
