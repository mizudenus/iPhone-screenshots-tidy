import CoreGraphics
import Foundation
import Vision

struct RecognizedLine {
    let text: String
    let confidence: Float
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

struct OCRResult {
    let lines: [RecognizedLine]
    let languages: String
}

struct OCRError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct VisionOCR {
    private static let latinLanguages = [
        "en-US", "es-ES", "fr-FR", "de-DE", "it-IT", "pt-BR"
    ]
    private static let chineseLanguages = ["zh-Hans", "en-US"]
    private static let japaneseLanguages = ["ja-JP", "en-US"]

    var customWords = [
        "Duolingo", "streak", "XP", "Lingo", "Quest", "Hearts",
        "Gems", "Super", "Units", "Continue"
    ]

    func recognize(_ image: CGImage) throws -> OCRResult {
        let groups = languagePasses()
        var candidates: [(lines: [RecognizedLine], languages: [String])] = []
        var errors: [String] = []

        for languages in groups {
            do {
                candidates.append((try recognizePass(image, languages: languages), languages))
            } catch {
                errors.append("\(languages.joined(separator: ",")): \(error.localizedDescription)")
            }
        }

        guard !candidates.isEmpty else {
            throw OCRError(
                message: errors.joined(separator: "; ").isEmpty
                    ? "Vision returned no text recognition passes"
                    : errors.joined(separator: "; ")
            )
        }

        var merged: [RecognizedLine] = []
        for candidate in candidates {
            for line in candidate.lines {
                if let index = duplicateIndex(of: line, in: merged) {
                    if line.confidence > merged[index].confidence {
                        merged[index] = line
                    }
                } else {
                    merged.append(line)
                }
            }
        }

        merged.sort {
            if abs($0.y - $1.y) > 0.01 { return $0.y < $1.y }
            return $0.x < $1.x
        }

        let labels = candidates
            .map { $0.languages.joined(separator: ",") }
            .joined(separator: "|")
        return OCRResult(lines: merged, languages: "merged:\(labels)")
    }

    private func recognizePass(
        _ image: CGImage, languages: [String]
    ) throws -> [RecognizedLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.customWords = customWords
        request.recognitionLanguages = languages

        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        try handler.perform([request])

        var lines: [RecognizedLine] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let box = observation.boundingBox
            lines.append(
                RecognizedLine(
                    text: text,
                    confidence: candidate.confidence,
                    x: Double(box.minX),
                    y: Double(1 - box.maxY),
                    width: Double(box.width),
                    height: Double(box.height)
                )
            )
        }
        return lines
    }

    private func languagePasses() -> [[String]] {
        let supported = Set(
            (try? VNRecognizeTextRequest.supportedRecognitionLanguages(
                for: .accurate,
                revision: VNRecognizeTextRequestRevision3
            )) ?? []
        )

        func filter(_ languages: [String]) -> [String] {
            guard !supported.isEmpty else { return languages }
            let filtered = languages.filter { supported.contains($0) }
            return filtered.isEmpty ? languages : filtered
        }

        var passes: [[String]] = []
        for group in [Self.latinLanguages, Self.chineseLanguages, Self.japaneseLanguages] {
            let filtered = filter(group)
            if !passes.contains(filtered) {
                passes.append(filtered)
            }
        }
        return passes
    }

    private func duplicateIndex(
        of line: RecognizedLine, in existing: [RecognizedLine]
    ) -> Int? {
        let target = Self.normalized(line.text)
        guard !target.isEmpty else { return nil }
        for (index, candidate) in existing.enumerated()
        where Self.normalized(candidate.text) == target {
            let dx = (line.x + line.width / 2) - (candidate.x + candidate.width / 2)
            let dy = (line.y + line.height / 2) - (candidate.y + candidate.height / 2)
            if abs(dx) <= 0.02, abs(dy) <= 0.02 {
                return index
            }
        }
        return nil
    }

    private static func normalized(_ text: String) -> String {
        text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: nil
        )
        .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
    }
}
