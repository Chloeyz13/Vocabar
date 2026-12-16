import XCTest
import SwiftData
@testable import TranslationReview

@MainActor
final class LookupPersistenceTests: XCTestCase {
    private var container: ModelContainer!
    private var persistence: LookupPersistence!

    override func setUp() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        container = try ModelContainer(for: Card.self, configurations: config)
        persistence = LookupPersistence(context: container.mainContext)
    }

    private func cards() throws -> [Card] {
        try container.mainContext.fetch(FetchDescriptor<Card>())
    }

    private func enrichment(translation: String = "机缘巧合") -> Enrichment {
        Enrichment(translation: translation, ipa: "/ipa/", partOfSpeech: "n.",
                   examples: [.init(en: "en", zh: "zh")], usageNote: "note")
    }

    private func session(_ text: String = "serendipity", autoSave: Bool = true) -> LookupSession {
        LookupSession(sourceText: text, autoSave: autoSave)
    }

    func testFallbackPersistCreatesCard() throws {
        let s = session()
        s.fallbackTranslation = "机缘"
        s.dictionaryIPA = "/dict/"
        persistence.persist(s)
        let all = try cards()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].translation, "机缘")
        XCTAssertEqual(all[0].pronunciation, "/dict/")
        XCTAssertTrue(s.createdNewCard)
        XCTAssertTrue(s.savedCard === all[0])
    }

    func testEnrichmentPersistUpdatesSameCard() throws {
        let s = session()
        s.fallbackTranslation = "机缘"
        persistence.persist(s)
        s.enrichment = enrichment()
        persistence.persist(s)
        let all = try cards()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].translation, "机缘巧合")
        XCTAssertEqual(all[0].usageNote, "note")
    }

    func testEnrichmentAloneCreatesCard() throws {
        let s = session()
        s.enrichment = enrichment()
        persistence.persist(s)
        let all = try cards()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].translation, "机缘巧合")
        XCTAssertTrue(s.createdNewCard)
    }

    func testFailedFallbackSavesNothing() throws {
        let s = session()
        s.fallbackTranslation = "Translation unavailable. Check the Chinese language pack."
        s.fallbackFailed = true
        persistence.persist(s)
        XCTAssertEqual(try cards().count, 0)
    }

    func testEmptySessionSavesNothing() throws {
        persistence.persist(session())
        XCTAssertEqual(try cards().count, 0)
    }

    func testAutoSaveOffPersistsNothing() throws {
        let s = session(autoSave: false)
        s.fallbackTranslation = "机缘"
        persistence.persist(s)
        XCTAssertEqual(try cards().count, 0)
        persistence.persist(s, force: true)
        XCTAssertEqual(try cards().count, 1)
    }

    func testRepeatPersistCreatesNoDuplicate() throws {
        let s = session()
        s.fallbackTranslation = "机缘"
        persistence.persist(s)
        persistence.persist(s)
        let s2 = session(" SERENDIPITY ")
        s2.enrichment = enrichment()
        persistence.persist(s2)
        let all = try cards()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].translation, "机缘巧合")
        XCTAssertFalse(s2.createdNewCard)
    }

    func testExistingCardKeepsSchedule() throws {
        let existing = Card(sourceText: "serendipity", translation: "机缘巧合", usageNote: "note")
        existing.stage = 2
        let nextReview = existing.nextReviewAt
        container.mainContext.insert(existing)
        try container.mainContext.save()

        let s = session()
        s.fallbackTranslation = "basic"
        persistence.persist(s)
        let all = try cards()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].translation, "机缘巧合") // never downgraded
        XCTAssertEqual(all[0].stage, 2)
        XCTAssertEqual(all[0].nextReviewAt, nextReview)
    }

    func testTwoSessionsBackfillTheirOwnCards() throws {
        let a = session("alpha"), b = session("beta")
        a.fallbackTranslation = "甲"
        b.fallbackTranslation = "乙"
        persistence.persist(a)
        persistence.persist(b)
        a.enrichment = enrichment(translation: "甲-rich")
        b.enrichment = enrichment(translation: "乙-rich")
        persistence.persist(a)
        persistence.persist(b)
        let all = try cards()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all.first { $0.sourceText == "alpha" }?.translation, "甲-rich")
        XCTAssertEqual(all.first { $0.sourceText == "beta" }?.translation, "乙-rich")
    }

    func testRemoveBlocksLaterBackfill() throws {
        let s = session()
        s.fallbackTranslation = "机缘"
        persistence.persist(s)
        persistence.remove(s)
        s.enrichment = enrichment() // in-flight Claude call finishes after 移除
        persistence.persist(s)
        XCTAssertEqual(try cards().count, 0)
        XCTAssertNil(s.savedCard)
    }

    func testManualSavedCardStillGetsBackfill() throws {
        let s = session(autoSave: false)
        s.fallbackTranslation = "机缘"
        persistence.persist(s, force: true) // user pressed Save
        s.enrichment = enrichment()
        persistence.persist(s) // enrichment lands after the panel closed
        let all = try cards()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].translation, "机缘巧合")
    }

    func testDeckDeletedCardIsNotResurrected() throws {
        let s = session()
        s.fallbackTranslation = "机缘"
        persistence.persist(s)
        container.mainContext.delete(try XCTUnwrap(s.savedCard)) // user deletes it in the deck
        try container.mainContext.save()
        s.enrichment = enrichment()
        persistence.persist(s)
        XCTAssertEqual(try cards().count, 0)
    }

    func testRemoveAfterDeckDeleteIsSafeAndClearsSession() throws {
        let s = session()
        s.fallbackTranslation = "机缘"
        persistence.persist(s)
        container.mainContext.delete(try XCTUnwrap(s.savedCard)) // deleted in the deck first
        try container.mainContext.save()
        persistence.remove(s) // 移除 pressed on the stale popover: must not delete again
        XCTAssertEqual(try cards().count, 0)
        XCTAssertNil(s.savedCard)
        XCTAssertTrue(s.removed)
    }

    func testDeckDeleteClearsSessionOnNextPersist() throws {
        let s = session()
        s.fallbackTranslation = "机缘"
        persistence.persist(s)
        container.mainContext.delete(try XCTUnwrap(s.savedCard))
        try container.mainContext.save()
        s.enrichment = enrichment()
        persistence.persist(s)
        XCTAssertNil(s.savedCard) // badge and 移除 disappear
        XCTAssertFalse(s.createdNewCard)
    }

    func testDuplicateWordsUpdateOldestCard() throws {
        let older = Card(sourceText: "serendipity", translation: "旧", now: Date(timeIntervalSince1970: 1000))
        let newer = Card(sourceText: "serendipity", translation: "新", now: Date(timeIntervalSince1970: 2000))
        // Insert newest first so store order disagrees with createdAt order.
        container.mainContext.insert(newer)
        container.mainContext.insert(older)
        try container.mainContext.save()

        let s = session()
        s.enrichment = enrichment()
        persistence.persist(s)
        XCTAssertEqual(older.translation, "机缘巧合")
        XCTAssertEqual(newer.translation, "新")
        XCTAssertTrue(s.savedCard === older)
    }

    func testOfflineReLookupOfEnrichedCardIsSavedNotUpdated() throws {
        let enriched = Card(sourceText: "serendipity", translation: "机缘巧合", usageNote: "note")
        container.mainContext.insert(enriched)
        try container.mainContext.save()

        let s = session()
        s.fallbackTranslation = "基础" // offline: basic translation only
        persistence.persist(s)
        XCTAssertTrue(s.savedCard === enriched)
        XCTAssertEqual(enriched.translation, "机缘巧合") // applyBasic wrote nothing
        XCTAssertFalse(s.updatedExisting) // badge must not claim 已更新
        XCTAssertFalse(s.createdNewCard)
    }

    func testGenuineUpdateOfExistingCardMarksUpdated() throws {
        let existing = Card(sourceText: "serendipity", translation: "旧")
        container.mainContext.insert(existing)
        try container.mainContext.save()

        let s = session()
        s.enrichment = enrichment()
        persistence.persist(s)
        XCTAssertEqual(existing.translation, "机缘巧合")
        XCTAssertTrue(s.updatedExisting)
        XCTAssertFalse(s.createdNewCard)
    }

    func testEnrichmentAfterFailedFallbackStillCreatesCard() throws {
        let s = session() // no Chinese language pack: on-device translate failed
        s.fallbackTranslation = "Translation unavailable. Check the Chinese language pack."
        s.fallbackFailed = true
        persistence.persist(s)
        XCTAssertEqual(try cards().count, 0)

        s.enrichment = enrichment() // API still works
        persistence.persist(s)
        let all = try cards()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].translation, "机缘巧合")
        XCTAssertEqual(all[0].usageNote, "note")
        XCTAssertTrue(s.createdNewCard)
    }

    func testLateDictionaryIPABackfillsPronunciation() throws {
        let s = session()
        s.fallbackTranslation = "机缘"
        persistence.persist(s) // dictionary lookup hasn't returned yet
        XCTAssertNil(try XCTUnwrap(s.savedCard).pronunciation)

        s.dictionaryIPA = "/dict/"
        persistence.persist(s)
        XCTAssertEqual(try XCTUnwrap(s.savedCard).pronunciation, "/dict/")
    }

    func testManualSaveAfterEnrichmentCreatesEnrichedCard() throws {
        let s = session(autoSave: false)
        s.fallbackTranslation = "机缘"
        s.enrichment = enrichment() // enrichment landed before the user pressed Save
        persistence.persist(s) // auto-save off: nothing yet
        XCTAssertEqual(try cards().count, 0)

        persistence.persist(s, force: true) // Save pressed
        let all = try cards()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].translation, "机缘巧合")
        XCTAssertEqual(all[0].usageNote, "note")
        XCTAssertTrue(s.createdNewCard)
    }

    func testRemoveDeletesSavedCard() throws {
        let s = session()
        s.fallbackTranslation = "机缘"
        persistence.persist(s)
        XCTAssertEqual(try cards().count, 1)
        persistence.remove(s)
        XCTAssertEqual(try cards().count, 0)
    }
}
