import Foundation
import Observation
import SwiftData

/// State of one lookup, owned by the panel controller so it outlives the popover.
/// The view displays it; LookupPersistence writes it into the deck.
@MainActor @Observable
final class LookupSession {
    let sourceText: String
    let autoSave: Bool // snapshot of the setting at lookup time
    var enrichment: Enrichment?
    var enrichmentFailed = false
    var fallbackTranslation = ""
    var fallbackFailed = false
    var dictionaryIPA: String?
    var savedCard: Card?
    var createdNewCard = false // gates the 移除 action
    var updatedExisting = false // a persist actually wrote into a pre-existing card
    var removed = false        // 移除 pressed: later backfill must not resurrect the card

    init(sourceText: String, autoSave: Bool) {
        self.sourceText = sourceText
        self.autoSave = autoSave
    }
}

/// Writes a lookup session into the deck per the design rules:
/// auto-save on first translation, dedupe by word, never downgrade, backfill.
/// Safe to call repeatedly as results arrive.
@MainActor
struct LookupPersistence {
    let context: ModelContext

    func persist(_ session: LookupSession, force: Bool = false) {
        guard !session.removed else { return }
        // savedCard != nil: a manually saved card still gets its enrichment backfilled.
        guard session.autoSave || force || session.savedCard != nil else { return }
        let hasFallback = !session.fallbackTranslation.isEmpty && !session.fallbackFailed
        guard session.enrichment != nil || hasFallback else { return }

        guard let all = fetchAll() else { return } // transient fetch error: try again next result
        let card: Card
        var insertedNew = false
        if let saved = session.savedCard {
            // isDeleted is only true before the deleting save flushes; check the store.
            guard all.contains(where: { $0 === saved }) else { markDeckDeleted(session); return }
            card = saved
        } else if let existing = Card.match(in: all, text: session.sourceText) {
            card = existing
        } else {
            card = Card(sourceText: session.sourceText,
                        translation: session.enrichment?.translation ?? session.fallbackTranslation,
                        pronunciation: session.dictionaryIPA)
            context.insert(card)
            insertedNew = true
        }

        let wrote: Bool
        if let enrichment = session.enrichment {
            card.apply(enrichment, dictionaryIPA: session.dictionaryIPA)
            wrote = true
        } else {
            wrote = card.applyBasic(translation: session.fallbackTranslation, ipa: session.dictionaryIPA)
        }

        do {
            try context.save()
            // Session mutations only after the save sticks, so a rollback leaves it untouched.
            session.savedCard = card
            if insertedNew { session.createdNewCard = true }
            if wrote && !insertedNew { session.updatedExisting = true }
        } catch {
            plog("failed to save lookup: \(error)")
            context.rollback()
        }
    }

    func remove(_ session: LookupSession) {
        guard let card = session.savedCard else { return }
        guard let all = fetchAll() else { return } // transient fetch error: don't claim deletion
        guard all.contains(where: { $0 === card }) else { markDeckDeleted(session); return }
        context.delete(card)
        do {
            try context.save()
            session.savedCard = nil
            session.createdNewCard = false
            session.removed = true
        } catch {
            plog("failed to remove card: \(error)")
            context.rollback()
        }
    }

    /// The user deleted the card in the deck: deletion sticks, and the popover's
    /// saved badge / 移除 action go away.
    private func markDeckDeleted(_ session: LookupSession) {
        session.savedCard = nil
        session.createdNewCard = false
        session.removed = true
    }

    /// nil means the fetch itself failed — callers must do nothing, not treat it as an empty deck.
    private func fetchAll() -> [Card]? {
        // Sorted so Card.match is deterministic with duplicate words: oldest wins.
        try? context.fetch(FetchDescriptor<Card>(sortBy: [SortDescriptor(\.createdAt)]))
    }
}
