import SwiftUI
import UIKit

/// C1 — the capture sheet (spec §9). Prefills the body from stored OCR text,
/// shows the per-kind allowlisted fields, validates before writing, and never
/// copies an image. A save failure keeps every keystroke and offers a retry.
struct CaptureSheet: View {
    let assetID: String
    let onSaved: (CaptureCard) -> Void

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var kind: CardKind = .note
    @State private var title = ""
    @State private var bodyText = ""
    @State private var fields: [String: String] = [:]
    @State private var sourceDate: Date?
    @State private var hasNoText = false
    @State private var loaded = false
    @State private var showErrors = false
    @State private var urlError: String?
    @State private var saveFailed = false
    @State private var pendingKind: CardKind?

    @FocusState private var bodyFocused: Bool

    private var sourceLabel: SourceAppLabel {
        model.sourceLabel(assetID: assetID) ?? .none
    }

    private var trimmedBody: String {
        bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var missingRequired: Bool {
        if kind.requiresBody && trimmedBody.isEmpty { return true }
        for key in kind.requiredFields where value(key).isEmpty { return true }
        if !kind.atLeastOneFields.isEmpty,
           kind.atLeastOneFields.allSatisfy({ value($0).isEmpty }) {
            return true
        }
        return false
    }

    private var canSave: Bool {
        !missingRequired && !model.isDiskTight
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    kindPicker
                    Text("Suggested from this screenshot. You can change it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("capture.suggestedKind")

                    if let pendingKind {
                        kindChangeConfirmation(pendingKind)
                    }

                    titleField
                    bodyEditor

                    ForEach(CardFields.keys(for: kind), id: \.self) { key in
                        fieldEditor(key)
                    }

                    sourceStrip

                    if model.isDiskTight {
                        Text("Storage is nearly full. Free space to save cards.")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }

                    if saveFailed {
                        saveFailureBanner
                    }

                    Text("Cards stay on this iPhone until you export them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("New card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("capture.cancel")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                        .accessibilityIdentifier("capture.save")
                }
            }
        }
        .accessibilityIdentifier("capture.sheet")
        .task { prefill() }
        .onChange(of: kind) { _, _ in
            pruneFields()
            if urlError != nil { urlError = nil }
        }
    }

    // MARK: Kind picker

    @ViewBuilder
    private var kindPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Kind")
                .font(.subheadline.weight(.semibold))
            if dynamicTypeSize >= .accessibility3 {
                VStack(spacing: 6) {
                    ForEach(CardKind.allCases, id: \.rawValue) { option in
                        kindButton(option, fullWidth: true)
                    }
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(CardKind.allCases, id: \.rawValue) { option in
                            kindButton(option, fullWidth: false)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .accessibilityIdentifier("capture.kindPicker")
    }

    private func kindButton(_ option: CardKind, fullWidth: Bool) -> some View {
        let selected = kind == option
        return Button {
            requestKind(option)
        } label: {
            Text(option.label)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    Capsule().fill(
                        selected ? Color.accentColor.opacity(0.15) : Color(.secondarySystemBackground)
                    )
                )
                .overlay(
                    Capsule().strokeBorder(
                        selected ? Color.accentColor : Color.clear, lineWidth: 1
                    )
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("capture.kind.\(option.rawValue)")
        .accessibilityLabel("\(option.label)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func kindChangeConfirmation(_ newKind: CardKind) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Switching to \(newKind.label) will drop a required value you typed.")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Switch anyway") {
                    kind = newKind
                    pendingKind = nil
                }
                .buttonStyle(.borderedProminent)
                .frame(minHeight: 44)
                Button("Keep \(kind.label)") { pendingKind = nil }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .accessibilityIdentifier("capture.kindChange.confirm")
    }

    /// Keeps typed title/body/note across kind changes. A required value that
    /// the new kind cannot store triggers a one-line confirmation instead of a
    /// silent drop.
    private func requestKind(_ newKind: CardKind) {
        guard newKind != kind else { return }
        let currentRequired = Set(kind.requiredFields + kind.atLeastOneFields)
        let lost = currentRequired.subtracting(newKind.allowedFields)
            .contains { !value($0).isEmpty }
        if lost {
            pendingKind = newKind
        } else {
            kind = newKind
            pendingKind = nil
        }
    }

    // MARK: Title and body

    @ViewBuilder
    private var titleField: some View {
        if kind == .note || kind == .link {
            VStack(alignment: .leading, spacing: 6) {
                Text("Title")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("Optional title", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("capture.field.title")
            }
        }
    }

    private var bodyEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Card text")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextEditor(text: $bodyText)
                .frame(minHeight: 160)
                .padding(6)
                .background(
                    Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 10)
                )
                .focused($bodyFocused)
                .onChange(of: bodyText) { _, _ in
                    if !showErrors { markErrors() }
                }
                .accessibilityIdentifier("capture.body")
            if hasNoText {
                Text("No text was read from this screenshot. You can type the card yourself.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("Editable. The screenshot stays in Photos.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if showErrors, let error = bodyError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private var bodyError: String? {
        guard kind.requiresBody, trimmedBody.isEmpty else { return nil }
        switch kind {
        case .note: return "Add some text to save this note."
        case .quote: return "Add some text to save this quote."
        default: return "Add some text to save this card."
        }
    }

    // MARK: Fields

    private func fieldEditor(_ key: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(CardFields.label(key))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField(
                CardFields.isURL(key) ? "https://…" : "",
                text: binding(for: key)
            )
            .textFieldStyle(.roundedBorder)
            .keyboardType(CardFields.isURL(key) ? .URL : .default)
            .textInputAutocapitalization(CardFields.isURL(key) ? .never : .sentences)
            .autocorrectionDisabled(CardFields.isURL(key))
            .onChange(of: fields[key] ?? "") { _, _ in
                if !showErrors { markErrors() }
                if key == "url" { urlError = nil }
            }
            .accessibilityIdentifier("capture.field.\(key)")

            if key == "url", let urlError {
                Text(urlError)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if showErrors, let error = fieldError(key) {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private func fieldError(_ key: String) -> String? {
        switch key {
        case "url" where value("url").isEmpty:
            return "Add a URL to save this link."
        case "sourceText" where value("sourceText").isEmpty:
            return "Add the source text to save this translation."
        case "translation" where value("translation").isEmpty:
            return "Add the translation to save this translation."
        case "merchant" where kind == .receipt
            && kind.atLeastOneFields.allSatisfy({ value($0).isEmpty }):
            return "Add a merchant, total, or order number."
        default:
            return nil
        }
    }

    // MARK: Source strip and failure

    private var sourceStrip: some View {
        HStack(spacing: 10) {
            AssetThumbnail(assetID: assetID, size: CGSize(width: 44, height: 60))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
            Text(sourceDateText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            sourceDate.map { "Captured from a screenshot on \($0.formatted(.dateTime.day().month(.wide).year()))." }
                ?? "Captured from a screenshot."
        )
        .accessibilityIdentifier("capture.sourceStrip")
    }

    private var sourceDateText: String {
        guard let sourceDate else { return "From screenshot" }
        return "From screenshot · " + sourceDate.formatted(
            .dateTime.day().month(.abbreviated).year()
        )
    }

    private var saveFailureBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Couldn't save this card. Nothing was lost.")
                .font(.footnote)
                .foregroundStyle(.red)
            Button("Try Again") { save() }
                .buttonStyle(.bordered)
                .frame(minHeight: 44)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .accessibilityIdentifier("capture.state.error")
    }

    // MARK: Actions

    private func prefill() {
        guard !loaded else { return }
        loaded = true
        sourceDate = model.asset(id: assetID)?.createdAt
        let lines = model.lines(for: assetID)
        hasNoText = lines.isEmpty
        bodyText = CardSuggestion.prefillBody(
            from: lines.map { CardSuggestion.SourceLine(text: $0.text, confidence: $0.confidence) }
        )
        kind = CardSuggestion.suggestedKind(for: lines.map(\.text))
        Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            bodyFocused = true
        }
    }

    private func value(_ key: String) -> String {
        (fields[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func binding(for key: String) -> Binding<String> {
        Binding(
            get: { fields[key] ?? "" },
            set: { fields[key] = $0 }
        )
    }

    private func pruneFields() {
        let allowed = kind.allowedFields
        fields = fields.filter { allowed.contains($0.key) }
        if !kind.requiredFields.contains("url") { urlError = nil }
    }

    private func markErrors() {
        showErrors = true
        if let error = bodyError ?? firstFieldError() {
            UIAccessibility.post(notification: .announcement, argument: error)
        }
    }

    private func firstFieldError() -> String? {
        for key in CardFields.keys(for: kind) {
            if let error = fieldError(key) { return error }
        }
        return nil
    }

    private func save() {
        showErrors = true
        saveFailed = false
        urlError = nil
        guard canSave else { return }
        do {
            let card = try model.createCard(
                assetID: assetID,
                kind: kind,
                title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : title,
                body: bodyText,
                fields: fields
            )
            onSaved(card)
            UIAccessibility.post(
                notification: .announcement,
                argument: "Card saved. The screenshot is still in Photos."
            )
            dismiss()
        } catch let error as CardError {
            switch error {
            case .invalidURL:
                urlError = error.errorDescription
                UIAccessibility.post(notification: .announcement, argument: urlError)
            default:
                saveFailed = true
            }
        } catch {
            saveFailed = true
        }
    }
}
