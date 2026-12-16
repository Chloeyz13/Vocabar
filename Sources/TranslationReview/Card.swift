import Foundation
import SwiftData

@Model
final class Card {
    var id: UUID
    var sourceText: String
    var translation: String
    var pronunciation: String?
    // Claude enrichment, all optional: old cards backfill lazily on first review reveal.
    var partOfSpeech: String?
    var examples: String?
    var usageNote: String?
    var createdAt: Date
    var stage: Int
    var nextReviewAt: Date

    init(sourceText: String, translation: String, pronunciation: String? = nil,
         partOfSpeech: String? = nil, examples: String? = nil, usageNote: String? = nil,
         now: Date = .now) {
        self.id = UUID()
        self.sourceText = sourceText
        self.translation = translation
        self.pronunciation = pronunciation
        self.partOfSpeech = partOfSpeech
        self.examples = examples
        self.usageNote = usageNote
        self.createdAt = now
        let schedule = ReviewScheduler.initial(now: now)
        self.stage = schedule.stage
        self.nextReviewAt = schedule.nextReviewAt
    }

    /// A card counts as enriched once any Claude-provided field is present.
    var isEnriched: Bool {
        partOfSpeech != nil || examples != nil || usageNote != nil
    }

    /// On-device translation write: never downgrades an enriched card.
    /// Returns whether it wrote anything, so callers can report "updated" honestly.
    @discardableResult
    func applyBasic(translation: String, ipa: String?) -> Bool {
        guard !isEnriched else { return false }
        self.translation = translation
        if pronunciation == nil { pronunciation = ipa }
        return true
    }

    /// Claude enrichment write: always overwrites content fields; schedule untouched.
    func apply(_ enrichment: Enrichment, dictionaryIPA: String?) {
        translation = enrichment.translation
        partOfSpeech = enrichment.partOfSpeech.isEmpty ? nil : enrichment.partOfSpeech
        examples = enrichment.examplesText
        usageNote = enrichment.usageNote.isEmpty ? nil : enrichment.usageNote
        pronunciation = enrichment.ipaOrNil ?? pronunciation ?? dictionaryIPA
    }

    /// Finds the card for a looked-up word: case-insensitive, whitespace-trimmed.
    static func match(in cards: [Card], text: String) -> Card? {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cards.first {
            $0.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == needle
        }
    }

    func isDue(at now: Date = .now) -> Bool {
        stage < ReviewScheduler.graduatedStage && nextReviewAt <= now
    }

    func review(_ grade: ReviewGrade, now: Date = .now) {
        let schedule = ReviewScheduler.review(stage: stage, grade: grade, now: now)
        stage = schedule.stage
        nextReviewAt = schedule.nextReviewAt
    }
}
