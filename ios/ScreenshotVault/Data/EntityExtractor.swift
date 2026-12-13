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
/// NSDataDetector is local-only and never touches the network. Emails and
/// amounts use two small anchored regexes because the detector does not return
/// them as their own kinds. The function is deterministic, has no I/O, and is
/// safe to run off the main actor. Values stay on this device.
///
/// The detector is deliberately permissive: it tags a status-bar clock or a
/// weekday as `.date` and a bare digit run as a phone number. Both kinds are
/// therefore validated against the accepted shapes in
/// `benchmarks/usefulness/entities.py` before they are stored, so "contains a
/// date" and "contains a phone number" mean what they say.
enum EntityExtractor {
    struct Line {
        let text: String
        let lineID: Int64
    }

    /// Keeps a pathological screenshot from flooding the table.
    static let maxEntitiesPerAsset = 200

    private static let detector: NSDataDetector? = {
        let types: NSTextCheckingResult.CheckingType = [.link, .phoneNumber, .date]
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

            if let detector {
                for match in detector.matches(in: text, options: [], range: fullRange) {
                    switch match.resultType {
                    case .link:
                        guard let url = match.url else { continue }
                        if url.scheme?.lowercased() == "mailto" {
                            add(.email, url.path, lineID: line.lineID)
                        } else if let scheme = url.scheme?.lowercased(),
                                  ["http", "https"].contains(scheme) {
                            add(.link, url.absoluteString, lineID: line.lineID)
                        }
                    case .phoneNumber:
                        guard let range = Range(match.range, in: text) else { continue }
                        guard let number = validatedPhone(String(text[range])) else { continue }
                        add(.phone, number, lineID: line.lineID)
                    case .date:
                        guard let range = Range(match.range, in: text) else { continue }
                        let raw = String(text[range])
                        // A clock, timestamp, weekday, or relative phrase is
                        // not a date even though the detector tags it as one.
                        guard isCalendarDate(raw) else { continue }
                        add(.date, raw, lineID: line.lineID)
                    default:
                        continue
                    }
                }
            }

            if let emailRegex {
                for match in emailRegex.matches(in: text, options: [], range: fullRange) {
                    if let range = Range(match.range, in: text) {
                        add(.email, String(text[range]), lineID: line.lineID)
                    }
                }
            }

            if let amountRegex {
                for match in amountRegex.matches(in: text, options: [], range: fullRange) {
                    if let range = Range(match.range, in: text) {
                        add(.amount, String(text[range]), lineID: line.lineID)
                    }
                }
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
