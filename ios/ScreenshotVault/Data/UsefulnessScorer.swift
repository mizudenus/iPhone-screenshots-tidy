import Foundation

/// One OCR line reduced to the signals the scorer reads. Coordinates are
/// normalised to 0…1 with the origin at the top-left, matching
/// `RecognizedLine`. A missing box degrades to the character-count coverage
/// proxy exactly like the Python reference.
struct UsefulnessInput: Equatable {
    let text: String
    let box: UsefulnessBox?
}

struct UsefulnessBox: Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

enum UsefulnessVerdict: String, Equatable {
    case keep
    case review
    case discard
}

struct UsefulnessAssessment: Equatable {
    let score: Double
    let verdict: UsefulnessVerdict
    /// Closed-vocabulary reasons, verdict-explaining order, at most four.
    /// Never contains OCR text.
    let reasons: [String]
    /// Aggregate features only. Safe to keep on device; not part of gate evidence.
    let signals: [String: Double]

    /// The single reason persisted per asset for the Phase 2 review queue.
    var primaryReason: String? { reasons.first }
}

/// Swift port of `benchmarks/usefulness/usefulness.py` (rules v1).
///
/// Pure and deterministic: same lines in, same assessment out. No clock,
/// locale, randomness, I/O, model file, or network. Text is only counted;
/// reasons come from the closed vocabulary below, so a caller can display or
/// persist them without exposing screenshot content. The score only ever
/// affects ordering — it cannot delete, archive, hide, or capture anything.
enum UsefulnessScorer {
    // MARK: Tunables (mirror usefulness.py 1:1)

    static let keepThreshold = 0.75
    static let discardThreshold = 0.35

    static let denseLines = 15.0
    static let solidLines = 8.0
    static let minContentLines = 4.0
    static let shortLines = 3.0

    static let longLine = 16.0
    static let stubLine = 3.5

    static let denseCoverage = 0.20
    static let lowCoverage = 0.035

    static let highRepetition = 0.50
    static let mildRepetition = 0.30
    static let dominantLineShare = 0.45

    static let statusShare = 0.20
    static let keyboardShare = 0.30
    static let settingsShare = 0.30
    static let chromeShare = 0.40

    static let keyboardBandY = 0.60
    static let minContentAboveKeyboard = 4.0

    static let weightVolume = 0.22
    static let weightLength = 0.16
    static let weightCoverage = 0.22
    static let weightEntities = 0.10
    static let weightRepetition = 0.10
    static let weightNoise = 0.20

    static let maxReasons = 4

    // MARK: Closed reason vocabulary

    /// Every reason this scorer can emit. UI copy maps these strings; OCR text is
    /// never interpolated into a reason.
    static let reasonVocabulary: Set<String> = [
        "dense text", "multi-line content", "dense content", "short lines only",
        "very little text", "low text coverage", "mostly repeated lines",
        "repeated lines", "one line dominates", "looks like a status bar",
        "keyboard overlay with little content", "settings-style list",
        "navigation chrome only", "contains a link", "contains an email address",
        "contains a phone number", "contains a date", "contains an amount",
        "mixed signals",
    ]

    private static let positiveReasons: Set<String> = [
        "dense text", "multi-line content", "dense content",
        "contains a link", "contains an email address", "contains a phone number",
        "contains a date", "contains an amount",
    ]

    // MARK: Vocabularies (generic UI words, not user content)

    private static let statusPatterns: [NSRegularExpression] = [
        "^[0-9]{1,2}[:.][0-9]{2}$", // status-bar clock
        "^[0-9]{1,3}\\s?%$", // battery percentage
        "^(?:LTE|5G|4G|3G|EDGE|Wi-?Fi|No SIM|SOS|Search)$",
        "^(?:Battery|Charging|Airplane Mode|Bluetooth|VPN)$",
    ].compactMap {
        try? NSRegularExpression(pattern: $0, options: [.caseInsensitive])
    }

    private static let keyboardTokens: Set<String> = [
        "q", "w", "e", "r", "t", "y", "u", "i", "o", "p",
        "a", "s", "d", "f", "g", "h", "j", "k", "l",
        "z", "x", "c", "v", "b", "n", "m",
        "space", "return", "shift", "delete", "caps", "123", "globe",
        "qwertyuiop", "asdfghjkl", "zxcvbnm",
    ]

    private static let settingsTokens: Set<String> = [
        "settings", "general", "privacy", "privacy & security", "security",
        "notifications", "bluetooth", "wi-fi", "wifi", "cellular", "about",
        "accessibility", "display & brightness", "display", "brightness",
        "sounds & haptics", "sounds", "haptics", "focus", "screen time",
        "storage", "battery", "app store", "icloud", "wallet", "siri & search",
        "password", "passwords", "face id", "touch id", "software update",
        "airplane mode", "personal hotspot", "mobile data", "background app refresh",
        "keyboard", "language & region", "date & time", "location", "tracking",
    ]

    private static let chromeTokens: Set<String> = [
        "cancel", "done", "back", "next", "skip", "continue", "ok", "close",
        "edit", "share", "delete", "save", "search", "dismiss", "retry", "later",
        "allow", "not now", "got it",
    ]

    private static let entityReasonLabels: [(kind: EntityKind, reason: String)] = [
        (.link, "contains a link"),
        (.email, "contains an email address"),
        (.phone, "contains a phone number"),
        (.date, "contains a date"),
        (.amount, "contains an amount"),
    ]

    // MARK: Assessment

    /// - Parameter entityKinds: distinct validated entity kinds already
    ///   extracted for this asset (see `EntityExtractor`). Only the count moves
    ///   the score; values are never read here.
    static func assess(
        lines: [UsefulnessInput], entityKinds: Set<EntityKind> = []
    ) -> UsefulnessAssessment {
        let content = lines.filter { containsAlphanumeric($0.text) }
        let total = content.count
        let texts = content.map(\.text)

        var chars = 0
        for text in texts { chars += effectiveLength(text) }
        let avgLength = total > 0 ? Double(chars) / Double(total) : 0.0

        var (coverage, boxShare) = coverage(of: content)
        let estimatedCoverage = boxShare < 0.5
        if estimatedCoverage {
            // ~4,000 visible characters is roughly a dense phone screen.
            coverage = min(0.5, Double(chars) / 4000.0)
        }

        var counted: [String: Int] = [:]
        for text in texts {
            let key = strippedEdges(text)
            if !key.isEmpty { counted[key, default: 0] += 1 }
        }
        let unique = counted.count
        let repetition = total > 0 ? 1.0 - Double(unique) / Double(total) : 0.0
        let dominant = counted.isEmpty
            ? 0.0
            : Double(counted.values.max() ?? 0) / Double(total)

        func share(_ value: Int) -> Double {
            total > 0 ? Double(value) / Double(total) : 0.0
        }

        let status = texts.filter(isStatusLine).count
        let settings = texts.filter(isSettingsLine).count
        let chrome = texts.filter(isChromeLine).count
        let keyboard = texts.filter(isKeyboardLine).count

        var aboveKeyboard = 0
        for line in content {
            if let box = line.box, bandCentre(box) > keyboardBandY { continue }
            if !isKeyboardLine(line.text) { aboveKeyboard += 1 }
        }
        let keyboardOverlay = share(keyboard) >= keyboardShare
            && Double(aboveKeyboard) <= minContentAboveKeyboard

        let kindsPresent = entityKinds.count

        let signals: [String: Double] = [
            "line_count": Double(total),
            "avg_line_length": rounded(avgLength, 3),
            "coverage": rounded(coverage, 4),
            "coverage_estimated": estimatedCoverage ? 1.0 : 0.0,
            "repetition_ratio": rounded(repetition, 4),
            "dominant_line_share": rounded(dominant, 4),
            "status_share": rounded(share(status), 4),
            "keyboard_share": rounded(share(keyboard), 4),
            "settings_share": rounded(share(settings), 4),
            "chrome_share": rounded(share(chrome), 4),
            "entity_types": Double(kindsPresent),
            "chars": Double(chars),
        ]

        guard total > 0 else {
            return UsefulnessAssessment(
                score: 0.0,
                verdict: .discard,
                reasons: ["very little text"],
                signals: signals
            )
        }

        let volume = min(1.0, Double(total) / denseLines)
        let length = min(1.0, avgLength / longLine)
        let coverageScore = min(1.0, coverage / denseCoverage)
        let entityScore = min(1.0, Double(kindsPresent) / 3.0)
        let repetitionScore = max(0.0, 1.0 - repetition / highRepetition)
        let noisePenalty = max(
            max(
                min(1.0, share(status) / 0.5),
                min(1.0, share(settings) / 0.5)
            ),
            max(
                keyboardOverlay ? 1.0 : min(1.0, share(keyboard) / 0.6) * 0.4,
                min(1.0, share(chrome) / 0.8) * 0.5
            )
        )
        let noiseScore = 1.0 - noisePenalty
        var score = weightVolume * volume
            + weightLength * length
            + weightCoverage * coverageScore
            + weightEntities * entityScore
            + weightRepetition * repetitionScore
            + weightNoise * noiseScore
        score = max(0.0, min(1.0, rounded(score, 4)))

        var reasons: [String] = []

        if Double(total) >= denseLines {
            reasons.append("dense text")
        } else if Double(total) <= shortLines {
            reasons.append("very little text")
        }

        if avgLength >= longLine && Double(total) >= minContentLines {
            reasons.append("multi-line content")
        } else if avgLength < stubLine {
            reasons.append("short lines only")
        }

        if coverage < lowCoverage { reasons.append("low text coverage") }

        if repetition >= highRepetition {
            reasons.append("mostly repeated lines")
        } else if repetition >= mildRepetition {
            reasons.append("repeated lines")
        }
        if dominant >= dominantLineShare { reasons.append("one line dominates") }

        if share(status) >= statusShare { reasons.append("looks like a status bar") }
        if keyboardOverlay { reasons.append("keyboard overlay with little content") }
        if share(settings) >= settingsShare { reasons.append("settings-style list") }
        if share(chrome) >= chromeShare && Double(total) <= solidLines {
            reasons.append("navigation chrome only")
        }

        for entry in entityReasonLabels where entityKinds.contains(entry.kind) {
            reasons.append(entry.reason)
        }

        let verdict = classify(score)
        if reasons.isEmpty {
            reasons.append(verdict == .keep ? "dense content" : "mixed signals")
        }

        return UsefulnessAssessment(
            score: score,
            verdict: verdict,
            reasons: Array(ordered(reasons, verdict: verdict).prefix(maxReasons)),
            signals: signals
        )
    }

    static func classify(_ score: Double) -> UsefulnessVerdict {
        if score >= keepThreshold { return .keep }
        if score <= discardThreshold { return .discard }
        return .review
    }

    // MARK: Signal helpers

    private static func containsAlphanumeric(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            CharacterSet.alphanumerics.contains($0)
        }
    }

    /// Visible characters with CJK/kana/hangul weighted twice, so a three-glyph
    /// CJK line is content rather than a three-character stub.
    static func effectiveLength(_ text: String) -> Int {
        var total = 0
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace { continue }
            if isCJK(scalar) {
                total += 2
            } else if CharacterSet.alphanumerics.contains(scalar) {
                total += 1
            }
        }
        return total
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF:
            return true
        default:
            return false
        }
    }

    private static func strippedEdges(_ text: String) -> String {
        let kept = text.filter { character in
            character.isLetter || character.isNumber || character == "_"
                || character.isWhitespace
        }
        return kept.lowercased()
    }

    private static func bandCentre(_ box: UsefulnessBox) -> Double {
        box.y + box.height / 2.0
    }

    private static func coverage(
        of lines: [UsefulnessInput]
    ) -> (coverage: Double, boxShare: Double) {
        guard !lines.isEmpty else { return (0.0, 0.0) }
        var area = 0.0
        var withBox = 0
        for line in lines {
            guard let box = line.box else { continue }
            withBox += 1
            area += max(0.0, min(1.0, box.width)) * max(0.0, min(1.0, box.height))
        }
        return (min(1.0, area), Double(withBox) / Double(lines.count))
    }

    static func isKeyboardLine(_ text: String) -> Bool {
        let key = normalised(text)
        if keyboardTokens.contains(key) { return true }
        // Single Latin letters are keyboard keys; single CJK glyphs are content.
        return key.count == 1 && key.unicodeScalars.allSatisfy(\.isASCII)
            && key.unicodeScalars.allSatisfy(CharacterSet.letters.contains)
    }

    static func isStatusLine(_ text: String) -> Bool {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return false }
        let range = NSRange(key.startIndex..., in: key)
        return statusPatterns.contains { $0.firstMatch(in: key, range: range) != nil }
    }

    static func isSettingsLine(_ text: String) -> Bool {
        let key = normalised(text)
        if settingsTokens.contains(key) { return true }
        let stripped = key
            .trimmingCharacters(in: CharacterSet(charactersIn: ">›"))
            .trimmingCharacters(in: .whitespaces)
        return settingsTokens.contains(stripped)
    }

    static func isChromeLine(_ text: String) -> Bool {
        chromeTokens.contains(normalised(text))
    }

    private static func normalised(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .lowercased()
    }

    // MARK: Ordering

    private static func ordered(_ reasons: [String], verdict: UsefulnessVerdict) -> [String] {
        var seen: [String] = []
        for reason in reasons where !seen.contains(reason) {
            seen.append(reason)
        }
        if verdict == .keep {
            return seen.filter { positiveReasons.contains($0) }
                + seen.filter { !positiveReasons.contains($0) }
        }
        return seen.filter { !positiveReasons.contains($0) }
            + seen.filter { positiveReasons.contains($0) }
    }

    private static func rounded(_ value: Double, _ places: Int) -> Double {
        let scale = pow(10.0, Double(places))
        return (value * scale).rounded() / scale
    }
}
