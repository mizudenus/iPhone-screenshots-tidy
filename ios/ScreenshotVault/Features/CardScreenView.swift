import SwiftUI

/// C2 — the card screen (spec §9.5). The card is editable inline; the source
/// strip shows the screenshot date, a thumbnail, and the snapshotted source-app
/// label. The only destructive action deletes this card, never the screenshot.
struct CardScreenView: View {
    let cardID: String

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var card: CaptureCard?
    @State private var title = ""
    @State private var bodyText = ""
    @State private var fields: [String: String] = [:]
    @State private var loadFailed = false
    @State private var saveError = false
    @State private var validationError = false
    @State private var showDeleteConfirm = false
    @State private var showExport = false
    @State private var saveTask: Task<Void, Never>?
    @State private var isLoaded = false

    var body: some View {
        Group {
            if let card {
                content(card)
            } else if loadFailed {
                ContentUnavailableView {
                    Label("Couldn't open this card", systemImage: "rectangle.on.rectangle.slash")
                } description: {
                    Text("Nothing was changed.")
                } actions: {
                    Button("Try Again") { retryLoad() }
                        .buttonStyle(.borderedProminent)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("card.retry")
                }
                .accessibilityIdentifier("card.state.error")
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 14) {
                    // X0 entry (spec §9.5/§10). Disabled for an empty card so
                    // there is nothing to export; no file exists until the
                    // user taps Share… inside the sheet (C-EXPORT-2).
                    Button {
                        persist()
                        showExport = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(!canExport)
                    .accessibilityLabel("Share")
                    .accessibilityIdentifier("card.share")

                    Menu {
                        if let card, model.cardSourceAppDiffers(card) {
                            Button {
                                updateSourceApp()
                            } label: {
                                Label("Update source app", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .accessibilityIdentifier("card.updateSourceApp")
                        }
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("Delete card", systemImage: "trash")
                        }
                        .accessibilityIdentifier("card.delete")
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Card actions")
                }
            }
        }
        .task { load() }
        .onDisappear { persist() }
        .overlay {
            if showDeleteConfirm {
                deleteConfirmation
            }
        }
        .sheet(isPresented: $showExport) {
            if let content = liveContent {
                CardExportSheet(content: content)
            }
        }
        .accessibilityIdentifier("card.screen")
    }

    /// Live editor values, so the export previews match what is on screen and
    /// include an edit that is still inside the debounce window.
    private var liveContent: CardExportContent? {
        guard let card else { return nil }
        return CardExportContent(
            kind: card.kind,
            title: title,
            body: bodyText,
            fields: fields,
            sourceDate: card.sourceDate,
            sourceApp: card.sourceApp,
            createdAt: card.createdAt,
            updatedAt: card.updatedAt
        )
    }

    private var canExport: Bool {
        guard let content = liveContent else { return false }
        return !CardExport.isEmpty(content)
    }

    private var displayTitle: String {
        guard let card else { return "Card" }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? card.kind.label : trimmed
    }

    private func content(_ card: CaptureCard) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if card.kind == .note || card.kind == .link {
                    labelledField("Title", text: $title, identifier: "card.title")
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Card text")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    TextEditor(text: $bodyText)
                        .frame(minHeight: 140)
                        .padding(6)
                        .background(
                            Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                        .onChange(of: bodyText) { _, _ in scheduleSave() }
                        .accessibilityIdentifier("card.body")
                }

                ForEach(CardFields.keys(for: card.kind), id: \.self) { key in
                    labelledField(
                        CardFields.label(key),
                        text: binding(for: key),
                        identifier: "card.field.\(key)"
                    )
                }

                sourceStrip(card)
                timestamps(card)

                if validationError {
                    Text("Add the required text to save this card.")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                if saveError {
                    Text("Couldn't save this card. Nothing was lost.")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                if !canExport {
                    Text("Add something to the card first.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("card.share.empty")
                }

                Text("Stays on this iPhone until you share it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
    }

    private func labelledField(
        _ label: String, text: Binding<String>, identifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField(label, text: text)
                .textFieldStyle(.roundedBorder)
                .onChange(of: text.wrappedValue) { _, _ in scheduleSave() }
                .accessibilityIdentifier(identifier)
        }
    }

    private func sourceStrip(_ card: CaptureCard) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                AssetThumbnail(assetID: card.assetID, size: CGSize(width: 44, height: 60))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(sourceDateText(card))
                        .font(.subheadline)
                    if let snapshot = card.sourceApp {
                        SourceAppBadge(label: snapshotLabel(snapshot))
                        Text(provenance(snapshot))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(stripAccessibility(card))
            .accessibilityIdentifier("card.sourceStrip")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12)
        )
    }

    private func timestamps(_ card: CaptureCard) -> some View {
        HStack(spacing: 16) {
            Text("Created \(shortDate(card.createdAt))")
            Text("Updated \(shortDate(card.updatedAt))")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func sourceDateText(_ card: CaptureCard) -> String {
        guard let date = card.sourceDate else { return "From a screenshot" }
        return "From a screenshot · " + date.formatted(
            .dateTime.day().month(.abbreviated).year()
        )
    }

    private func sourceDateSpoken(_ card: CaptureCard) -> String {
        guard let date = card.sourceDate else { return "Captured from a screenshot." }
        return "Captured from a screenshot on " + date.formatted(
            .dateTime.day().month(.wide).year()
        ) + "."
    }

    private func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    private func snapshotLabel(_ snapshot: CardSourceApp) -> SourceAppLabel {
        SourceAppLabel(
            app: snapshot.label,
            band: snapshot.band,
            corrected: snapshot.corrected,
            scope: snapshot.scope
        )
    }

    private func provenance(_ snapshot: CardSourceApp) -> String {
        guard snapshot.corrected else {
            return snapshot.band == .maybe
                ? "Captured label: a weak guess."
                : "Captured label: an automatic guess."
        }
        switch snapshot.scope {
        // A per-category rule, so the card never implies a per-app scope
        // (Nova §8: corrections apply to every screenshot in the category).
        case .perApp: return "Set by you."
        case .perAsset: return "Set by you."
        case .heuristic: return "Captured label."
        }
    }

    private func stripAccessibility(_ card: CaptureCard) -> String {
        var parts = [sourceDateSpoken(card)]
        if let snapshot = card.sourceApp {
            if snapshot.corrected {
                parts.append("Source app: \(snapshot.label), set by you.")
            } else {
                parts.append(
                    "Source app guess: \(snapshot.label), \(snapshot.band.confidenceWord)."
                )
            }
        }
        return parts.joined(separator: " ")
    }

    private var deleteConfirmation: some View {
        ZStack {
            Color.black.opacity(0.25)
                .ignoresSafeArea()
                .onTapGesture { showDeleteConfirm = false }
            VStack(spacing: 16) {
                Text("Delete this card? The screenshot stays in Photos.")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Button("Cancel") { showDeleteConfirm = false }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                    Button(role: .destructive) {
                        deleteCard()
                    } label: {
                        Text("Delete card")
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
                }
            }
            .padding(20)
            .frame(maxWidth: 320)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 16)
            )
            .padding(24)
            .accessibilityIdentifier("card.delete.confirm")
        }
    }

    // MARK: Data

    private func load() {
        guard !isLoaded else { return }
        isLoaded = true
        guard let loadedCard = model.card(id: cardID) else {
            loadFailed = true
            return
        }
        card = loadedCard
        title = loadedCard.title ?? ""
        bodyText = loadedCard.body
        fields = loadedCard.fields
        #if DEBUG
        // UI-evidence helper: `simctl launch ... -export-preview` opens X0 on
        // top of this real C2 screen. It writes no file; only a tapped Share…
        // ever does.
        if ProcessInfo.processInfo.arguments.contains("-export-preview") {
            DispatchQueue.main.async { showExport = true }
        }
        #endif
    }

    /// CF-20: the card-load failure keeps a retry in place instead of sending
    /// the user back. Nothing is written until the card is open.
    private func retryLoad() {
        isLoaded = false
        loadFailed = false
        load()
    }

    private func binding(for key: String) -> Binding<String> {
        Binding(
            get: { fields[key] ?? "" },
            set: { fields[key] = $0 }
        )
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            persist()
        }
    }

    private func persist() {
        guard isLoaded, let card else { return }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let updated = try model.updateCard(
                id: card.id,
                title: trimmedTitle.isEmpty ? nil : trimmedTitle,
                body: bodyText,
                fields: fields
            )
            self.card = updated
            saveError = false
            validationError = false
        } catch CardError.missingRequiredFields {
            validationError = true
        } catch {
            saveError = true
        }
    }

    private func updateSourceApp() {
        guard let card else { return }
        do {
            self.card = try model.updateCardSourceApp(id: card.id)
        } catch {
            saveError = true
        }
    }

    private func deleteCard() {
        guard let card else { return }
        // Cancel a pending debounce and clear the in-memory card first so the
        // onDisappear persist cannot write to a row that no longer exists.
        saveTask?.cancel()
        do {
            try model.deleteCard(id: card.id)
            self.card = nil
            showDeleteConfirm = false
            dismiss()
        } catch {
            showDeleteConfirm = false
            saveError = true
        }
    }
}
