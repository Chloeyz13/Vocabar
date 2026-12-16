import SwiftUI
import Translation

/// Lookup popover, display-only: state lives in the controller-owned LookupSession.
/// The on-device translation and dictionary IPA show the moment they land; the
/// Claude entry replaces the skeleton when it returns (the controller owns that call).
struct TranslationPopoverView: View {
    let session: LookupSession
    let onUpdate: () -> Void
    let onRemove: () -> Void
    let onManualSave: () -> Void
    let onClose: () -> Void

    private let configuration = TranslationSession.Configuration(
        source: Locale.Language(identifier: "en"),
        target: Locale.Language(identifier: "zh-Hans")
    )

    private var ipa: String? { session.enrichment?.ipaOrNil ?? session.dictionaryIPA }

    private var canSave: Bool {
        session.enrichment != nil || (!session.fallbackTranslation.isEmpty && !session.fallbackFailed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SpeakableWordView(text: session.sourceText, pronunciation: ipa)
                .lineLimit(4)
            if let enrichment = session.enrichment {
                enriched(enrichment)
            } else if !session.fallbackTranslation.isEmpty {
                localAnswer
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Looking up…").foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            }
            footer
        }
        .padding(16)
        .frame(width: 300)
        .onExitCommand(perform: onClose)
        .background {
            // Return dismisses the panel in auto-save mode; with auto-save off,
            // Return stays bound to the Save button's .defaultAction.
            if session.autoSave {
                Button("") { onClose() }
                    .keyboardShortcut(.defaultAction)
                    .hidden()
            }
        }
        .task {
            // Dictionary Services' lookup is synchronous; run it off the main actor so it
            // can't make the panel stutter right as it appears.
            session.dictionaryIPA = await Task.detached { [text = session.sourceText] in
                PronunciationService.pronunciation(for: text)
            }.value
            onUpdate()
        }
        .translationTask(configuration) { translator in
            do {
                let response = try await translator.translate(session.sourceText)
                session.fallbackTranslation = response.targetText
            } catch is CancellationError {
                return // a newer lookup replaced the panel; don't scribble on the old session
            } catch {
                session.fallbackTranslation = "Translation unavailable. Check the Chinese language pack in System Settings."
                session.fallbackFailed = true
            }
            onUpdate()
        }
    }

    @ViewBuilder
    private func enriched(_ e: Enrichment) -> some View {
        if !e.partOfSpeech.isEmpty {
            Text(e.partOfSpeech)
                .font(.subheadline).italic()
                .foregroundStyle(.secondary)
        }
        Text(e.translation).font(.title3)
        Divider()
        Text(e.examplesText).font(.callout)
        if !e.usageNote.isEmpty {
            Text("💡 \(e.usageNote)")
                .font(.caption)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private var localAnswer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(session.fallbackTranslation).font(.title3)
            if !session.enrichmentFailed {
                if !session.fallbackFailed {
                    Text("本地词典 · 即时")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                skeleton
            } else {
                Text("⚠︎ Basic lookup — enrichment unavailable (offline or no API key)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach([250, 210, 140], id: \.self) { width in
                RoundedRectangle(cornerRadius: 4)
                    .fill(.quaternary)
                    .frame(width: CGFloat(width), height: 10)
            }
            Text("Claude 正在丰富词条…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    private var savedBadge: String {
        if session.createdNewCard { return "✓ 已存入卡组" }
        return session.updatedExisting ? "✓ 已保存 · 已更新" : "✓ 已保存"
    }

    @ViewBuilder
    private var footer: some View {
        if session.autoSave {
            if session.savedCard != nil {
                HStack {
                    Text(savedBadge)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.green.opacity(0.12), in: Capsule())
                    Spacer()
                    if session.createdNewCard {
                        Button("移除") { onRemove() }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } else {
            HStack {
                Spacer()
                Button("Save to deck") { onManualSave() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
    }
}
