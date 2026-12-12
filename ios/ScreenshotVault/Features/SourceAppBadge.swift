import SwiftUI

/// Source-app chip per spec §8. Bands only: ≥ 0.80 "Likely {App}", 0.50–0.79
/// "Maybe {App}" with a dashed border, < 0.50 nothing (the slot keeps its
/// height). A corrected label is a plain "{App}" with a person-check symbol and
/// no confidence word. A raw confidence number is never rendered.
struct SourceAppBadge: View {
    let label: SourceAppLabel
    var onTap: (() -> Void)?

    var body: some View {
        if let app = label.app, label.corrected || label.band != .none {
            Group {
                if let onTap {
                    Button(action: onTap) { chip(app) }
                        .buttonStyle(.plain)
                } else {
                    chip(app)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityIdentifier("sourceapp.badge")
            // The slot keeps its height even when no chip is rendered.
            .frame(minHeight: 22)
        }
    }

    private func chip(_ app: String) -> some View {
        HStack(spacing: 4) {
            if label.corrected {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.caption2)
            }
            Text(chipText(app))
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .foregroundStyle(label.band == .maybe && !label.corrected ? .secondary : .primary)
        .background(
            Capsule().fill(Color(.secondarySystemBackground))
        )
        .overlay {
            if label.band == .maybe && !label.corrected {
                Capsule().strokeBorder(
                    Color.secondary,
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
            }
        }
        .fixedSize()
    }

    private func chipText(_ app: String) -> String {
        if label.corrected { return app }
        switch label.band {
        case .likely: return "Likely \(app)"
        case .maybe: return "Maybe \(app)"
        case .none: return app
        }
    }

    /// Spec §8 VoiceOver copy. Never contains a numeric confidence.
    private var accessibilityLabel: String {
        guard let app = label.app else { return "" }
        let base = label.corrected
            ? "Source app: \(app), set by you."
            : "Source app guess: \(app), \(label.band.confidenceWord)."
        return onTap == nil ? base : base + " Double-tap to change."
    }
}

/// Correction sheet per spec §8 and Sentinel C-SRC-3/C-SRC-5. Every action is
/// on-device only; the chosen label is stored per heuristic category and no
/// app-name list leaves the device.
struct SourceAppCorrectionSheet: View {
    let assetID: String

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var showChooser = false
    @State private var savedNote = false
    @State private var errorMessage: String?

    private var label: SourceAppLabel { model.sourceLabel(assetID: assetID) ?? .none }
    private var canSeedRule: Bool { category != nil }
    /// The heuristic category this correction applies to, as display copy.
    private var category: String? {
        SourceAppDisplay.categoryName(forGuess: model.sourceGuess(assetID: assetID))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Source app")
                            .font(.title2.weight(.semibold))
                        Text("This guess was made on this iPhone. You can change it.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    if label.app != nil {
                        SourceAppBadge(label: label)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityHidden(true)
                        Text(provenanceLine())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let category {
                        categoryScope(categoryName: category)
                    }

                    VStack(spacing: 10) {
                        actionButton("Yes, that's right", id: "sourceapp.confirm") {
                            confirmGuess()
                        }
                        .disabled(!canSeedRule)

                        actionButton("Choose app…", id: "sourceapp.choose") {
                            showChooser = true
                        }
                        .disabled(!canSeedRule)

                        if label.corrected {
                            actionButton("Use the guess", id: "sourceapp.useGuess") {
                                useGuess()
                            }
                        }

                        actionButton("Not now", id: "sourceapp.notNow") {
                            dismiss()
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }

                    if savedNote {
                        Label(
                            category.map { "Saved for all \($0) screenshots." } ?? "Saved.",
                            systemImage: "checkmark.circle"
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("sourceapp.savedNote")
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    } else if !canSeedRule {
                        Text("This screenshot has no source app to correct.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(20)
            }
            .navigationTitle("Source app")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .accessibilityIdentifier("sourceapp.sheet")
        .sheet(isPresented: $showChooser) {
            SourceAppChooser { picked in
                choose(picked)
            }
        }
    }

    private func provenanceLine() -> String {
        switch label.scope {
        case .perApp:
            return category.map { "Set by you for all \($0) screenshots." }
                ?? "Set by you for this category."
        case .perAsset:
            return "Set by you for this screenshot."
        case .heuristic:
            return label.band == .likely
                ? "An automatic guess. You can change it."
                : "A weak automatic guess. You can change it."
        }
    }

    /// Nova §8: the sheet states the category scope with the actions, before a
    /// choice is made, so "this screenshot only" is never implied. The clearing
    /// sentence appears only while Use the guess is offered, because that
    /// action reverts the whole category too.
    private func categoryScope(categoryName: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(SourceAppDisplay.categoryScopeSentence(category: categoryName))
                .foregroundStyle(.primary)
            if label.corrected {
                Text(SourceAppDisplay.categoryScopeClearsSentence(category: categoryName))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 10)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sourceapp.scope")
    }

    private func actionButton(
        _ title: String, id: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier(id)
    }

    private func confirmGuess() {
        errorMessage = nil
        if model.confirmSourceAppGuess(assetID: assetID) {
            savedNote = true
        } else {
            errorMessage = "That choice couldn't be saved. Nothing was changed."
        }
    }

    private func choose(_ app: String) {
        errorMessage = nil
        if model.chooseSourceApp(assetID: assetID, label: app) {
            savedNote = true
        } else {
            errorMessage = "That choice couldn't be saved. Nothing was changed."
        }
    }

    private func useGuess() {
        errorMessage = nil
        if model.useSourceAppGuess(assetID: assetID) {
            savedNote = false
            dismiss()
        } else {
            errorMessage = "That choice couldn't be saved. Nothing was changed."
        }
    }
}

/// Searchable on-device app-name list plus "Other…". There is no public API to
/// enumerate installed apps, so this is a static, local suggestion list; free
/// text is accepted and nothing is transmitted.
private struct SourceAppChooser: View {
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var other = ""

    private static let suggestions = [
        "Messages", "Mail", "Safari", "Notes", "Instagram", "X", "Reddit",
        "YouTube", "Amazon", "Duolingo", "Slack", "Discord", "WhatsApp",
        "Maps", "Photos", "Calendar", "Reminders", "Music", "TikTok", "Shop",
    ]

    private var filtered: [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Self.suggestions }
        return Self.suggestions.filter {
            $0.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Search apps", text: $query)
                        .textInputAutocapitalization(.words)
                        .accessibilityIdentifier("sourceapp.choose.search")
                }
                Section("Apps") {
                    ForEach(filtered, id: \.self) { app in
                        Button(app) { onPick(app); dismiss() }
                    }
                }
                Section("Other…") {
                    HStack {
                        TextField("App name", text: $other)
                            .textInputAutocapitalization(.words)
                            .accessibilityIdentifier("sourceapp.choose.other")
                        Button("Use") {
                            let trimmed = other.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            onPick(trimmed)
                            dismiss()
                        }
                        .disabled(other.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Section {
                    Text("This list stays on this iPhone. Nothing is sent anywhere.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Choose app")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
