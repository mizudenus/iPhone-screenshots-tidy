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
                        guard let number = match.phoneNumber else { continue }
                        let digits = number.filter(\.isNumber)
                        guard digits.count >= 7 else { continue }
                        add(.phone, number, lineID: line.lineID)
                    case .date:
                        if let range = Range(match.range, in: text) {
                            add(.date, String(text[range]), lineID: line.lineID)
                        }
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
}
