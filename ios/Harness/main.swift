import Foundation

// Stage B1 data-layer harness. Runs on macOS against the app's Data sources only
// (no PhotoKit, Vision, SwiftUI). Every fixture is synthetic; output is aggregate
// pass/fail counts plus closed-vocabulary reason names and scores only.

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

print("Stage B1 + C1 harness: \(passed) checks passed, \(failures.count) failed")
for failure in failures {
    print("FAIL: \(failure)")
}
if !failures.isEmpty {
    exit(1)
}
print("HARNESS PASS")
