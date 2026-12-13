// Synthetic probe for the entity-residual memo (2026-12-13).
//
// Runs the *real* iOS validators (ios/ScreenshotVault/Data/EntityExtractor.swift,
// read-only, compiled for macOS) and the system NSDataDetector over a fixed set
// of synthetic lines from `probe_lines.json`. It reports, per candidate, which
// side rejected it and whether the rejection is caused by the detector's match
// range swallowing the words before the value.
//
// Build + run (repository root):
//   swiftc -O ios/ScreenshotVault/Data/EntityExtractor.swift \
//     benchmarks/usefulness/probe_detector.swift -o /tmp/probe_detector
//   /tmp/probe_detector benchmarks/usefulness/probe_lines.json
//
// Emits one JSON object per line on stdout. Only the synthetic inputs above are
// ever echoed; nothing is read from the vault, Photos, or any OCR output.

import Foundation

struct Probe: Decodable { let group: String; let text: String }
struct Lines: Decodable { let lines: [Probe] }

func trimmedWords(_ text: String) -> [String] {
    // Every suffix that starts at a whitespace boundary, longest first.
    var out: [String] = [text]
    var current = text
    while let space = current.firstIndex(where: { $0 == " " }) {
        current = String(current[current.index(after: space)...])
            .trimmingCharacters(in: .whitespaces)
        if !current.isEmpty { out.append(current) }
    }
    return out
}

/// True when the full match fails but some suffix starting at a word boundary
/// passes — i.e. the detector's range includes leading prose.
func leadingProse(_ raw: String, _ validator: (String) -> Bool) -> Bool {
    if validator(raw) { return false }
    return trimmedWords(raw).dropFirst().contains(where: validator)
}

func jsonEscape(_ text: String) -> String {
    var out = ""
    for scalar in text.unicodeScalars {
        switch scalar {
        case "\"": out += "\\\""
        case "\\": out += "\\\\"
        default:
            if scalar.value < 0x20 { out += " " } else { out.unicodeScalars.append(scalar) }
        }
    }
    return out
}

@main
struct ProbeMain {
    static func main() {
    let path = CommandLine.arguments.count > 1
        ? CommandLine.arguments[1]
        : "benchmarks/usefulness/probe_lines.json"
    guard let data = FileManager.default.contents(atPath: path),
          let probes = try? JSONDecoder().decode(Lines.self, from: data) else {
        FileHandle.standardError.write(Data("cannot read \(path)\n".utf8))
        exit(2)
    }

    let types: NSTextCheckingResult.CheckingType = [.link, .phoneNumber, .date]
    let detector = try? NSDataDetector(types: types.rawValue)
    let dateOK: (String) -> Bool = { EntityExtractor.isCalendarDate($0) }
    let phoneOK: (String) -> Bool = { EntityExtractor.validatedPhone($0) != nil }

    // Simulation of the proposed candidate-generation rule: the reference
    // regexes run over the line, gated by the *existing* validators. Used only
    // to measure the recommendation; the port does not do this yet.
    let monthName = "Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|"
        + "Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|"
        + "Dec(?:ember)?"
    let simDatePatterns = [
        try? NSRegularExpression(
            pattern: "\\b(?:\(monthName))\\.?\\s+\\d{1,2}(?:,?\\s+\\d{2,4})?\\b",
            options: [.caseInsensitive]
        ),
        try? NSRegularExpression(pattern: "\\b\\d{1,4}[-/.]\\d{1,2}[-/.]\\d{1,4}\\b"),
    ]
    let simPhonePattern = try? NSRegularExpression(
        pattern: "(?<![\\d.\\-/])(?:\\+\\d{1,3}[\\s.\\-]?(?:\\(\\d{1,4}\\)[\\s.\\-]?)?"
            + "\\d(?:[\\d\\s.\\-]{4,16})\\d|\\(?\\d{3,4}\\)?[\\s.\\-]\\d{3}[\\s.\\-]\\d{4})"
            + "(?![\\d.\\-/])"
    )

    for (index, probe) in probes.lines.enumerated() {
        let text = probe.text
        let full = NSRange(text.startIndex..., in: text)
        var dateRaw: [String] = []
        var dateOk: [Bool] = []
        var dateProse: [Bool] = []
        var phoneRaw: [String] = []
        var phoneOk: [Bool] = []
        var phoneProse: [Bool] = []

        for match in detector?.matches(in: text, options: [], range: full) ?? [] {
            guard let range = Range(match.range, in: text) else { continue }
            let raw = String(text[range])
            switch match.resultType {
            case .date:
                dateRaw.append(raw)
                dateOk.append(dateOK(raw))
                dateProse.append(leadingProse(raw, dateOK))
            case .phoneNumber:
                phoneRaw.append(raw)
                phoneOk.append(phoneOK(raw))
                phoneProse.append(leadingProse(raw, phoneOK))
            default:
                continue
            }
        }

        var simDate: [String] = []
        for pattern in simDatePatterns {
            for match in pattern?.matches(in: text, options: [], range: full) ?? [] {
                guard let range = Range(match.range, in: text) else { continue }
                let raw = String(text[range])
                if dateOK(raw), !simDate.contains(raw) { simDate.append(raw) }
            }
        }
        var simPhone: [String] = []
        for match in simPhonePattern?.matches(in: text, options: [], range: full) ?? [] {
            guard let range = Range(match.range, in: text) else { continue }
            let raw = String(text[range])
            if phoneOK(raw), !simPhone.contains(raw) { simPhone.append(raw) }
        }

        let entities = EntityExtractor.extract(
            from: [EntityExtractor.Line(text: text, lineID: Int64(index))]
        )
        let port = entities.map { "\($0.kind.rawValue):\($0.value)" }

        func array(_ values: [String]) -> String {
            "[" + values.map { "\"\(jsonEscape($0))\"" }.joined(separator: ",") + "]"
        }
        func booleans(_ values: [Bool]) -> String {
            "[" + values.map { $0 ? "true" : "false" }.joined(separator: ",") + "]"
        }

        let line = "{\"i\":\(index),\"group\":\"\(probe.group)\",\"text\":\"\(jsonEscape(text))\","
            + "\"det_date_raw\":\(array(dateRaw)),\"det_date_ok\":\(booleans(dateOk)),"
            + "\"det_date_leading_prose\":\(booleans(dateProse)),"
            + "\"det_phone_raw\":\(array(phoneRaw)),\"det_phone_ok\":\(booleans(phoneOk)),"
            + "\"det_phone_leading_prose\":\(booleans(phoneProse)),\"port\":\(array(port)),"
            + "\"sim_date\":\(array(simDate)),\"sim_phone\":\(array(simPhone))}"
        print(line)
    }
    }
}
