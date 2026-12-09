import XCTest
@testable import TranslationReview

final class CardUpdateTests: XCTestCase {
    private func enrichment(
        translation: String = "机缘巧合",
        ipa: String = "/ˌserənˈdɪpəti/",
        partOfSpeech: String = "n.",
        usageNote: String = "褒义书面词"
    ) -> Enrichment {
        Enrichment(
            translation: translation,
            ipa: ipa,
            partOfSpeech: partOfSpeech,
            examples: [.init(en: "Pure serendipity.", zh: "纯属巧合。")],
            usageNote: usageNote
        )
    }

    func testBasicWriteFillsUnenrichedCard() {
        let card = Card(sourceText: "serendipity", translation: "old")
        card.applyBasic(translation: "机缘", ipa: "/ipa/")
        XCTAssertEqual(card.translation, "机缘")
        XCTAssertEqual(card.pronunciation, "/ipa/")
    }

    func testBasicWriteKeepsExistingPronunciation() {
        let card = Card(sourceText: "serendipity", translation: "old", pronunciation: "/kept/")
        card.applyBasic(translation: "机缘", ipa: "/new/")
        XCTAssertEqual(card.pronunciation, "/kept/")
    }

    func testBasicWriteNeverOverwritesEnrichedCard() {
        let card = Card(sourceText: "serendipity", translation: "机缘巧合",
                        pronunciation: "/kept/", usageNote: "note")
        card.applyBasic(translation: "basic", ipa: "/new/")
        XCTAssertEqual(card.translation, "机缘巧合")
        XCTAssertEqual(card.pronunciation, "/kept/")
        XCTAssertEqual(card.usageNote, "note")
    }

    func testEnrichmentOverwritesEverything() {
        let card = Card(sourceText: "serendipity", translation: "basic",
                        pronunciation: "/old/", partOfSpeech: "v.",
                        examples: "old examples", usageNote: "old note")
        let e = enrichment(translation: "机缘巧合", ipa: "/new/", partOfSpeech: "", usageNote: "")
        card.apply(e, dictionaryIPA: nil)
        XCTAssertEqual(card.translation, "机缘巧合")
        XCTAssertEqual(card.pronunciation, "/new/")
        XCTAssertNil(card.partOfSpeech)
        XCTAssertNil(card.usageNote)
        XCTAssertEqual(card.examples, e.examplesText)
    }

    func testEnrichmentIPAFallsBackToDictionary() {
        let card = Card(sourceText: "serendipity", translation: "basic")
        card.apply(enrichment(ipa: ""), dictionaryIPA: "/dict/")
        XCTAssertEqual(card.pronunciation, "/dict/")
    }

    func testMatchIsCaseInsensitiveAndTrimmed() {
        let cards = [Card(sourceText: "serendipity", translation: "x"),
                     Card(sourceText: "other", translation: "y")]
        XCTAssertTrue(Card.match(in: cards, text: " Serendipity ") === cards[0])
        XCTAssertNil(Card.match(in: cards, text: "absent"))
    }

    func testWritesLeaveScheduleAlone() {
        let card = Card(sourceText: "serendipity", translation: "old")
        card.stage = 2
        let nextReview = card.nextReviewAt
        let created = card.createdAt
        card.applyBasic(translation: "机缘", ipa: nil)
        card.apply(enrichment(), dictionaryIPA: nil)
        XCTAssertEqual(card.stage, 2)
        XCTAssertEqual(card.nextReviewAt, nextReview)
        XCTAssertEqual(card.createdAt, created)
    }
}
