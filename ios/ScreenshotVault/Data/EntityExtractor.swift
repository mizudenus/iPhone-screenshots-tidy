import Foundation

/// Kinds of structured values pulled from OCR text. Stored as raw strings in
/// `asset_entity.kind`; never uploaded anywhere.
enum EntityKind: String, CaseIterable {
    case link
    case email
    case phone
    case date
    case amount
}

struct ExtractedEntity: Equatable {
    let kind: EntityKind
    let value: String
    let lineID: Int64
}

/// Pure, on-device entity extraction over stored OCR lines.
///
/// Candidate generation mirrors the Python reference in
/// `benchmarks/usefulness/entities.py`: anchored regexes choose the span for
/// phones and dates, and `NSDataDetector` (local-only, never touches the
/// network) is used for links only. The detector used to generate phone and
/// date candidates too, and its spans — leading words, a trailing clock, bare
/// order numbers — produced the residuals measured in
/// `benchmarks/usefulness/ENTITY-RESIDUALS-2026-12-13.md`. Validators are
/// independent of generation and run on the matched span, so "contains a date"
/// and "contains a phone number" mean what they say.
///
/// Supported grammar is deliberately narrow, matching the reference:
/// - Dates: English month names with a day, optionally a year (`Dec 25`,
///   `December 25, 2026`, `Dec. 25`), or numeric `Y-M-D` / `M-D-Y` / `D-M-Y`
///   with a two- or four-digit year (`2026-12-13`, `12/25/2026`, `25.12.2026`).
///   Day-first month names (`25 Dec 2026`), localized month names, and
///   free-form phrases ("Christmas Day", "next Friday") are out of scope. The
///   year is range-checked 1990–2100 in both paths. Month-name dates check the
///   day as a 1–31 range only, so `Apr 31` / `Feb 30` pass there; numeric dates
///   use full calendar validation in both implementations (pre-existing and
///   parity-neutral).
/// - Phones: a `+` international group (7–15 digits) or a 3–4 / 3 / 4 national
///   group with separators (10–11 digits). 7–9 digit groups without `+` are
///   rejected as order numbers or codes. Four real shapes are not generated at
///   all: the 3-4-4 eleven-digit national-trunk form, `1-800-…`, the 4-3-3
///   grouping, and bare ten-digit runs without separators. A 4-3-4 group with a
///   leading `0` still matches. These gaps are inherited from the reference,
///   which misses the same shapes.
/// - Links, emails, and amounts: unchanged sources — the detector for links, the
///   anchored regexes for emails and amounts.
///
/// The function is deterministic, has no I/O, and is safe to run off the main
/// actor. Values stay on this device.
enum EntityExtractor {
    struct Line {
        let text: String
        let lineID: Int64
    }

    /// Keeps a pathological screenshot from flooding the table.
    static let maxEntitiesPerAsset = 200

    private static let detector: NSDataDetector? = {
        let types: NSTextCheckingResult.CheckingType = [.link]
        return try? NSDataDetector(types: types.rawValue)
    }()

    private static let emailRegex = try? NSRegularExpression(
        pattern: "[A-Z0-9._%+-]+@[A-Z0-9.-]+\\.[A-Z]{2,}",
        options: [.caseInsensitive]
    )

    private static let amountRegex = try? NSRegularExpression(
        pattern: "(?:[$€£¥]|\\b(?:USD|EUR|GBP|CNY|JPY|SGD)\\b)\\s?\\d[\\d,]*(?:\\.\\d{1,2})?",
        options: [.caseInsensitive]
    )

    // MARK: - Candidate generation (mirrors the reference patterns)

    /// The reference `_PHONE` shape: either a `+` international group or a
    /// national 3–4 / 3 / 4 group, with digit/separator guards on both sides.
    private static let phoneRegex = try? NSRegularExpression(
        pattern: "(?<![\\d.\\-/])"
            + "(?:\\+\\d{1,3}[\\s.\\-]?(?:\\(\\d{1,4}\\)[\\s.\\-]?)?\\d(?:[\\d\\s.\\-]{4,16})\\d"
            + "|\\(?\\d{3,4}\\)?[\\s.\\-]\\d{3}[\\s.\\-]\\d{4})"
            + "(?![\\d.\\-/])"
    )

    /// The reference `_DATE_MONTH` shape: an English month name, a day, and an
    /// optional year. `Dec 2026` (no day) does not match, as in the reference.
    private static let monthDateCandidateRegex = try? NSRegularExpression(
        pattern: "\\b(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May"
            + "|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?"
            + "|Nov(?:ember)?|Dec(?:ember)?)\\.?\\s+\\d{1,2}(?:,?\\s+\\d{2,4})?\\b",
        options: [.caseInsensitive]
    )

    /// The reference `_DATE_NUMERIC` shape: three numeric parts. No bare clock
    /// can satisfy it, so time-of-day rows cannot come back.
    private static let numericDateCandidateRegex = try? NSRegularExpression(
        pattern: "\\b\\d{1,4}[-/.]\\d{1,2}[-/.]\\d{1,4}\\b"
    )

    // MARK: - Date validation (mirrors `_valid_date`)

    /// Month name + day, optionally year: "Dec 25", "December 25, 2026",
    /// "Jan 5 2026". Day-first shapes are not accepted, matching the reference.
    private static let monthDateRegex = try? NSRegularExpression(
        pattern: "^([A-Za-z]+)\\.?\\s+(\\d{1,2})(?:,?\\s+(\\d{2,4}))?$"
    )

    /// A weekday next to a calendar date is still a calendar date.
    private static let weekdayPrefixRegex = try? NSRegularExpression(
        pattern: "^(?:sunday|monday|tuesday|wednesday|thursday|friday|saturday"
            + "|sun|mon|tues|tue|wed|thurs|thur|thu|fri|sat)\\b[.,]?\\s*",
        options: [.caseInsensitive]
    )

    /// "today", "tonight", "in 5 minutes", "3 days ago": relative, not a date.
    private static let relativeDateRegex = try? NSRegularExpression(
        pattern: "\\b(?:today|tomorrow|yesterday|tonight|now|ago|midnight|noon)\\b"
            + "|\\b\\d+\\s*(?:sec(?:ond)?s?|min(?:ute)?s?|h(?:ou)?rs?|days?|weeks?|months?|years?)\\b",
        options: [.caseInsensitive]
    )

    private static let trailingDatePunctuation = CharacterSet(charactersIn: ".,);]}'\"!?")

    private static let monthNumbers: [String: Int] = [
        "jan": 1, "january": 1, "feb": 2, "february": 2,
        "mar": 3, "march": 3, "apr": 4, "april": 4,
        "may": 5, "jun": 6, "june": 6, "jul": 7, "july": 7,
        "aug": 8, "august": 8, "sep": 9, "sept": 9, "september": 9,
        "oct": 10, "october": 10, "nov": 11, "november": 11,
        "dec": 12, "december": 12,
    ]

    // MARK: - Phone validation (mirrors `_valid_phone`)

    /// `\d{4}[\s.\-]\d{1,2}[\s.\-]\d{1,2}`: a date shape, not a phone number.
    private static let phoneDateShapeRegex = try? NSRegularExpression(
        pattern: "^\\d{4}[\\s.\\-]\\d{1,2}[\\s.\\-]\\d{1,2}$"
    )

    private static let currencySymbols = CharacterSet(charactersIn: "€£¥₹$")
    private static let phoneStructureCharacters =
        CharacterSet(charactersIn: "+-().").union(.whitespacesAndNewlines)

    /// One candidate span on one line, before overlap resolution. `isValid`
    /// mirrors the reference: the span is reserved even when its validator
    /// rejects it, so a lower-priority overlapping candidate cannot sneak in.
    private struct Candidate {
        let kind: EntityKind
        let range: Range<String.Index>
        let value: String
        let isValid: Bool
    }

    /// Reference conflict priority: a longer, higher-priority span wins.
    private static func priority(_ kind: EntityKind) -> Int {
        switch kind {
        case .email: return 0
        case .link: return 1
        case .amount: return 2
        case .phone: return 3
        case .date: return 4
        }
    }

    /// Both reference date shapes, in source order.
    private static func dateMatches(in text: String, range: NSRange) -> [NSTextCheckingResult] {
        var matches: [NSTextCheckingResult] = []
        for regex in [monthDateCandidateRegex, numericDateCandidateRegex] {
            matches += regex?.matches(in: text, options: [], range: range) ?? []
        }
        return matches
    }

    /// The reference's phone rule applied to the matched span: the shared
    /// validator plus the 7–9 digit guard. A short digit group without `+` is an
    /// order number or code in a screenshot far more often than a phone, and the
    /// reference cannot generate one at all (its national branch needs 10+
    /// digits, its international branch needs `+`).
    private static func isPhoneCandidate(_ raw: String) -> Bool {
        guard validatedPhone(raw) != nil else { return false }
        return raw.filter(\.isNumber).count >= 10 || raw.contains("+")
    }

    static func extract(from lines: [Line]) -> [ExtractedEntity] {
        var results: [ExtractedEntity] = []
        var seen = Set<String>()

        func add(_ kind: EntityKind, _ raw: String, lineID: Int64) {
            guard results.count < maxEntitiesPerAsset else { return }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            let key = "\(kind.rawValue)|\(value.lowercased())"
            guard seen.insert(key).inserted else { return }
            results.append(ExtractedEntity(kind: kind, value: value, lineID: lineID))
        }

        for line in lines {
            guard results.count < maxEntitiesPerAsset else { break }
            let text = line.text
            guard !text.isEmpty else { continue }
            let fullRange = NSRange(text.startIndex..., in: text)
            var candidates: [Candidate] = []

            if let detector {
                for match in detector.matches(in: text, options: [], range: fullRange) {
                    guard match.resultType == .link,
                          let range = Range(match.range, in: text),
                          let url = match.url,
                          let scheme = url.scheme?.lowercased(),
                          ["http", "https"].contains(scheme) else { continue }
                    candidates.append(
                        Candidate(
                            kind: .link, range: range, value: url.absoluteString, isValid: true
                        )
                    )
                }
            }

            if let phoneRegex {
                for match in phoneRegex.matches(in: text, options: [], range: fullRange) {
                    guard let range = Range(match.range, in: text) else { continue }
                    let raw = String(text[range])
                    candidates.append(
                        Candidate(
                            kind: .phone, range: range, value: raw,
                            isValid: isPhoneCandidate(raw)
                        )
                    )
                }
            }

            for match in dateMatches(in: text, range: fullRange) {
                guard let range = Range(match.range, in: text) else { continue }
                let raw = String(text[range])
                candidates.append(
                    Candidate(kind: .date, range: range, value: raw, isValid: isCalendarDate(raw))
                )
            }

            if let emailRegex {
                for match in emailRegex.matches(in: text, options: [], range: fullRange) {
                    guard let range = Range(match.range, in: text) else { continue }
                    candidates.append(
                        Candidate(
                            kind: .email, range: range, value: String(text[range]), isValid: true
                        )
                    )
                }
            }

            if let amountRegex {
                for match in amountRegex.matches(in: text, options: [], range: fullRange) {
                    guard let range = Range(match.range, in: text) else { continue }
                    candidates.append(
                        Candidate(
                            kind: .amount, range: range, value: String(text[range]), isValid: true
                        )
                    )
                }
            }

            // Reference conflict resolution: earliest span first, then longest,
            // then kind priority. Rejected spans still reserve their range, so a
            // repeated or overlapping match on one line never yields a second
            // row for the same value and keeps the line it came from.
            let ordered = candidates.sorted { left, right in
                if left.range.lowerBound != right.range.lowerBound {
                    return left.range.lowerBound < right.range.lowerBound
                }
                let leftLength = text.distance(
                    from: left.range.lowerBound, to: left.range.upperBound
                )
                let rightLength = text.distance(
                    from: right.range.lowerBound, to: right.range.upperBound
                )
                if leftLength != rightLength { return leftLength > rightLength }
                return priority(left.kind) < priority(right.kind)
            }
            var taken: [Range<String.Index>] = []
            for candidate in ordered {
                guard !taken.contains(where: { $0.overlaps(candidate.range) }) else { continue }
                taken.append(candidate.range)
                guard candidate.isValid else { continue }
                add(candidate.kind, candidate.value, lineID: line.lineID)
            }
        }
        return results
    }

    // MARK: - Validators

    /// True only when the matched text carries a calendar component: a month
    /// name with a day, or a numeric year-month-day / month-day-year with a
    /// plausible year (1990–2100). Times of day (any `:`), weekdays, and
    /// relative phrases are rejected. The stored value stays the matched
    /// substring; nothing is canonicalised.
    static func isCalendarDate(_ raw: String) -> Bool {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last,
              last.unicodeScalars.allSatisfy(trailingDatePunctuation.contains) {
            text.removeLast()
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }

        // Status-bar clocks and message timestamps: "9:41", "2026-12-13 09:41".
        guard !text.contains(":") else { return false }

        if let relativeDateRegex,
           relativeDateRegex.firstMatch(
               in: text, range: NSRange(text.startIndex..., in: text)
           ) != nil {
            return false
        }

        var candidate = text
        if let weekdayPrefixRegex,
           let match = weekdayPrefixRegex.firstMatch(
               in: candidate, range: NSRange(candidate.startIndex..., in: candidate)
           ),
           let range = Range(match.range, in: candidate) {
            candidate = String(candidate[range.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // A bare weekday leaves nothing behind.
        guard !candidate.isEmpty else { return false }

        return isMonthNamedDate(candidate) || isNumericDate(candidate)
    }

    private static func isMonthNamedDate(_ text: String) -> Bool {
        guard let monthDateRegex else { return false }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = monthDateRegex.firstMatch(in: text, range: range),
              match.range == range else { return false }

        func group(_ index: Int) -> String? {
            let groupRange = match.range(at: index)
            guard groupRange.location != NSNotFound,
                  let swiftRange = Range(groupRange, in: text) else { return nil }
            return String(text[swiftRange])
        }

        guard let name = group(1)?.lowercased(),
              monthNumbers[name] != nil,
              let dayText = group(2),
              let day = Int(dayText),
              (1...31).contains(day) else {
            return false
        }
        if let yearText = group(3) {
            guard var year = Int(yearText) else { return false }
            if yearText.count == 2 { year += 2000 }
            guard (1990...2100).contains(year) else { return false }
        }
        return true
    }

    private static func isNumericDate(_ text: String) -> Bool {
        let parts = text.components(separatedBy: CharacterSet(charactersIn: "-/."))
        guard parts.count == 3 else { return false }
        let first = parts[0]
        let second = parts[1]
        let third = parts[2]

        let year: Int
        let rest: (String, String)
        if first.count == 4 {
            guard let value = Int(first) else { return false }
            year = value
            rest = (second, third)
        } else if third.count == 4 {
            guard let value = Int(third) else { return false }
            year = value
            rest = (first, second)
        } else if third.count == 2 {
            guard let value = Int(third) else { return false }
            year = 2000 + value
            rest = (first, second)
        } else {
            return false
        }

        guard (1990...2100).contains(year),
              let leading = Int(rest.0),
              let trailing = Int(rest.1) else {
            return false
        }
        let (month, day) = leading <= 12 ? (leading, trailing) : (trailing, leading)
        return isRealDate(year: year, month: month, day: day)
    }

    private static func isRealDate(year: Int, month: Int, day: Int) -> Bool {
        guard (1...12).contains(month), day >= 1 else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        guard let firstOfMonth = calendar.date(
            from: DateComponents(year: year, month: month, day: 1)
        ), let days = calendar.range(of: .day, in: .month, for: firstOfMonth) else {
            return false
        }
        return day <= days.count
    }

    /// Mirrors `_valid_phone`: 7–15 digits, at least one structure character
    /// (`+ - ( ) .` or whitespace), not all zeros, and neither a date shape nor
    /// a currency amount. Bare digit runs are not phone numbers in screenshots.
    /// Returns the matched text unchanged, or nil when it is not a phone.
    static func validatedPhone(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let digits = text.filter(\.isNumber)
        guard (7...15).contains(digits.count) else { return nil }
        guard digits.contains(where: { $0 != "0" }) else { return nil }
        guard text.rangeOfCharacter(from: phoneStructureCharacters) != nil else { return nil }

        if let phoneDateShapeRegex,
           phoneDateShapeRegex.firstMatch(
               in: text, range: NSRange(text.startIndex..., in: text)
           ) != nil {
            return nil
        }
        guard text.rangeOfCharacter(from: currencySymbols) == nil else { return nil }
        return text
    }
}
