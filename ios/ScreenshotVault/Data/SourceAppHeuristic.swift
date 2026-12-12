import Foundation

/// Source-app categories guessed from OCR text alone. The guess is advisory:
/// Phase 2 UI will show it with its confidence and let the user correct it.
enum SourceAppGuess: String, CaseIterable {
    case duolingo
    case receipt
    case article
    case chat
    case settings
    case unknown
}

struct SourceAppConfidence: Equatable {
    let guess: SourceAppGuess
    let confidence: Double
}

/// Pure, offline source-app heuristic v1 over OCR lines.
///
/// Scores a fixed phrase list per category plus a few structural signals
/// (line length, currency glyphs). No network, no model file, no image access;
/// it reads only the text the vault already stored. Deterministic for a given
/// input, so it is unit-testable and safe to run off the main actor.
enum SourceAppHeuristic {
    private struct Rule {
        let guess: SourceAppGuess
        let phrases: [String]
    }

    private static let rules: [Rule] = [
        Rule(guess: .duolingo, phrases: [
            "duolingo", "streak", "lingot", "xp", "hearts", "league", "quest",
            "lesson complete", "super duolingo", "chest", "gems", "streak freeze",
        ]),
        Rule(guess: .receipt, phrases: [
            "subtotal", "total", "tax", "receipt", "order", "amount due",
            "change due", "visa", "mastercard", "thank you for your purchase",
            "invoice", "qty",
        ]),
        Rule(guess: .chat, phrases: [
            "typing", "delivered", "sent", "message", "today", "yesterday",
            "active now", "read receipt", "reply",
        ]),
        Rule(guess: .settings, phrases: [
            "settings", "wi-fi", "bluetooth", "notifications", "cellular",
            "battery", "general", "privacy & security", "screen time",
            "app store", "focus",
        ]),
        Rule(guess: .article, phrases: [
            "published", "minutes read", "subscribe", "author", "editor",
            "newsletter", "opinion",
        ]),
    ]

    static func guess(from lineTexts: [String]) -> SourceAppConfidence {
        let text = lineTexts.joined(separator: "\n")
        let lowered = text.lowercased()
        let tokens = Set(lowered.split { !$0.isLetter && !$0.isNumber }.map(String.init))

        var scores: [SourceAppGuess: Double] = [:]
        for rule in rules {
            var hits = 0
            for phrase in rule.phrases {
                if phrase.contains(" ") {
                    if lowered.contains(phrase) { hits += 1 }
                } else if tokens.contains(phrase) {
                    hits += 1
                }
            }
            // Cap per category so a repeated word cannot dominate everything.
            scores[rule.guess] = Double(min(hits, 3)) * 2
        }

        let wordCounts = lineTexts.map { line in
            line.split(whereSeparator: { $0.isWhitespace }).count
        }
        let nonEmpty = wordCounts.filter { $0 > 0 }
        if nonEmpty.count >= 3 {
            let average = Double(nonEmpty.reduce(0, +)) / Double(nonEmpty.count)
            if average >= 10 {
                scores[.article, default: 0] += 2
            } else if average <= 4 {
                scores[.chat, default: 0] += 1
            }
        }
        if lowered.contains(where: { "$€£¥".contains($0) }) {
            scores[.receipt, default: 0] += 1.5
        }

        // Fixed declaration order keeps tie-breaking deterministic.
        let order: [SourceAppGuess] = [.duolingo, .receipt, .chat, .settings, .article]
        var best = order[0]
        var bestScore = 0.0
        var secondScore = 0.0
        for candidate in order {
            let score = scores[candidate, default: 0]
            if score > bestScore {
                secondScore = bestScore
                bestScore = score
                best = candidate
            } else if score > secondScore {
                secondScore = score
            }
        }

        guard bestScore >= 2 else {
            return SourceAppConfidence(guess: .unknown, confidence: bestScore > 0 ? 0.3 : 0)
        }
        let confidence = min(0.95, bestScore / (bestScore + secondScore))
        return SourceAppConfidence(
            guess: best,
            confidence: (confidence * 100).rounded() / 100
        )
    }
}
