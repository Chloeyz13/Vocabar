# Instant Answer + Auto-Save Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show the on-device translation instantly in the lookup popover, auto-save every lookup, and backfill the saved card when the Claude enrichment arrives after the panel closed.

**Architecture:** Lookup state moves out of `TranslationPopoverView` into a controller-owned `@Observable LookupSession`; the Claude call becomes a controller-started `Task` that survives panel close and writes through a small `LookupPersistence` type. Write rules ("never downgrade", dedupe by word) live on `Card` as pure, testable methods.

**Tech Stack:** Swift / SwiftUI / SwiftData (existing Swift Package), XCTest. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-09-instant-answer-autosave-design.md`

## Global Constraints

- No schema change to `Card`; `stage` / `nextReviewAt` / `createdAt` are never touched by lookup writes.
- UserDefaults key `autoSaveLookups`, default `true`; read once per lookup, at hotkey time.
- Badge copy exactly: `✓ 已存入卡组` (new card), `✓ 已保存 · 已更新` (updated card); remove action `移除`.
- Skeleton caption: `Claude 正在丰富词条…`; local-answer caption: `本地词典 · 即时`.
- The on-device failure string ("Translation unavailable…") is never written to a card (gate on `fallbackFailed`).
- Logging via existing `plog`, commits without trailers, subject ≤ ~50 chars.

## Review Focus

Spec-implied failure modes, each pinned to a test in the owning task:

1. Apple translation fails → failure string must not be auto-saved (Task 2, `testFailedFallbackSavesNothing`).
2. Enrichment lands before the on-device fallback → late fallback must not downgrade the card (Task 1, `testBasicWriteNeverOverwritesEnrichedCard`).
3. Second hotkey lookup while the first's enrichment is in flight → first enrichment backfills its own card, not the new session's (Task 2, `testTwoSessionsBackfillTheirOwnCards`).
4. Same word persisted twice (fallback then enrichment, or repeat lookup) → one card, not two (Task 2, `testRepeatPersistCreatesNoDuplicate`).
5. Auto-save off → closing early saves nothing, Save button still works (Task 2, `testAutoSaveOffPersistsNothing` + manual check in Task 3).

---

### Task 1: Card write rules + word matching

**Files:**
- Modify: `Sources/TranslationReview/Card.swift`
- Test: `Tests/TranslationReviewTests/CardUpdateTests.swift` (create)

**Interfaces:**
- Produces (on `Card`):
  - `var isEnriched: Bool` — true when any of `partOfSpeech`, `examples`, `usageNote` is non-nil
  - `func applyBasic(translation: String, ipa: String?)` — no-op on an enriched card; otherwise sets `translation`, and `pronunciation` only if currently nil
  - `func apply(_ enrichment: Enrichment, dictionaryIPA: String?)` — always overwrites `translation`, `partOfSpeech`, `examples` (via `examplesText`), `usageNote`; empty strings become nil; `pronunciation = enrichment.ipaOrNil ?? existing ?? dictionaryIPA`
  - `static func match(in cards: [Card], text: String) -> Card?` — case-insensitive, whitespace-trimmed compare on `sourceText`
- Consumes: existing `Enrichment` struct (memberwise init via `@testable import`).

- [ ] **Step 1: Write the failing tests** in `CardUpdateTests.swift` (plain XCTest, no container needed — `Card` is constructible directly):

```swift
func testBasicWriteFillsUnenrichedCard()        // applyBasic sets translation; sets pronunciation when nil
func testBasicWriteKeepsExistingPronunciation() // applyBasic with ipa does not replace a non-nil pronunciation
func testBasicWriteNeverOverwritesEnrichedCard() // card with usageNote set: applyBasic changes nothing
func testEnrichmentOverwritesEverything()       // apply(_:dictionaryIPA:) replaces all content fields; empty partOfSpeech/usageNote/ipa become nil
func testEnrichmentIPAFallsBackToDictionary()   // enrichment.ipa == "" and card.pronunciation == nil → dictionaryIPA used
func testMatchIsCaseInsensitiveAndTrimmed()     // match finds "Serendipity " for "serendipity"; returns nil when absent
func testWritesLeaveScheduleAlone()             // stage / nextReviewAt / createdAt unchanged by both apply methods
```

- [ ] **Step 2: Run to verify they fail**

Run: `swift test --filter CardUpdateTests`
Expected: compile failure / FAIL (methods don't exist)

- [ ] **Step 3: Implement the four members on `Card`** in `Card.swift`

- [ ] **Step 4: Run to verify they pass**

Run: `swift test --filter CardUpdateTests`
Expected: PASS (and full `swift test` still green)

- [ ] **Step 5: Commit** — `git commit -m "Add card write rules and word matching"`

---

### Task 2: LookupSession + LookupPersistence

**Files:**
- Create: `Sources/TranslationReview/LookupSession.swift`
- Test: `Tests/TranslationReviewTests/LookupPersistenceTests.swift` (create)

**Interfaces:**
- Produces:

```swift
@MainActor @Observable
final class LookupSession {
    let sourceText: String
    let autoSave: Bool            // snapshot of the setting at lookup time
    var enrichment: Enrichment?
    var enrichmentFailed = false
    var fallbackTranslation = ""
    var fallbackFailed = false
    var dictionaryIPA: String?
    var savedCard: Card?          // set by persistence
    var createdNewCard = false    // gates the 移除 action
    init(sourceText: String, autoSave: Bool)
}

@MainActor
struct LookupPersistence {
    let context: ModelContext
    func persist(_ session: LookupSession, force: Bool = false)  // force = manual Save button
    func remove(_ session: LookupSession)                        // deletes savedCard, saves context
}
```

- `persist` rules (the spec's decisions, in order):
  1. `guard session.autoSave || force else { return }`
  2. Pick content: enrichment if present; else fallback if non-empty and `!fallbackFailed`; else return (saves nothing).
  3. Target card: `session.savedCard ?? Card.match(in: fetchAll, text: sourceText)`; if none, create one (and set `createdNewCard = true`).
  4. Write via Task 1's `apply…` methods; insert if new; `try context.save()` with `rollback()` on error (mirror `TranslationPanelController.save`).
  5. Set `session.savedCard`.
- Consumes: Task 1's `Card` methods.

- [ ] **Step 1: Write the failing tests** using an in-memory container (`ModelConfiguration(isStoredInMemoryOnly: true)`), `@MainActor` test methods:

```swift
func testFallbackPersistCreatesCard()           // fallback set → persist → one card with basic translation, createdNewCard true
func testEnrichmentPersistUpdatesSameCard()     // persist fallback, then set enrichment, persist again → same card, enriched, still one card
func testEnrichmentAloneCreatesCard()           // closed-early case: no fallback, enrichment set → persist creates the card
func testFailedFallbackSavesNothing()           // fallbackFailed=true, no enrichment → persist → zero cards
func testEmptySessionSavesNothing()             // nothing arrived yet → persist → zero cards
func testAutoSaveOffPersistsNothing()           // autoSave=false → persist → zero cards; persist(force:true) → one card
func testRepeatPersistCreatesNoDuplicate()      // two persists, then a second session for "SERENDIPITY " → still one card, updated in place
func testExistingCardKeepsSchedule()            // pre-insert enriched card with stage=2; re-lookup session persists fallback → card untouched (never-downgrade), stage still 2
func testTwoSessionsBackfillTheirOwnCards()     // sessions for "alpha"/"beta", enrichment arrives on each → each card gets its own entry
func testRemoveDeletesSavedCard()               // persist then remove → zero cards
```

- [ ] **Step 2: Run to verify they fail** — `swift test --filter LookupPersistenceTests` → compile failure / FAIL

- [ ] **Step 3: Implement `LookupSession.swift`** per the interfaces above

- [ ] **Step 4: Run to verify they pass** — `swift test` → all green

- [ ] **Step 5: Commit** — `git commit -m "Add lookup session and persistence rules"`

---

### Task 3: Controller + popover rework

**Files:**
- Modify: `Sources/TranslationReview/TranslationPanelController.swift`
- Modify: `Sources/TranslationReview/TranslationPopoverView.swift`

**Interfaces:**
- Consumes: Task 2's `LookupSession` / `LookupPersistence`.
- Produces: `TranslationPopoverView(session:onUpdate:onRemove:onManualSave:onClose:)` — closures provided by the controller.

- [ ] **Step 1: Rework `TranslationPanelController.show(_:)`**
  - Build `LookupSession(sourceText: text, autoSave: UserDefaults.standard.object(forKey: "autoSaveLookups") as? Bool ?? true)` and a `LookupPersistence(context: container.mainContext)`.
  - Start the enrichment task in the controller (NOT stored, NOT cancelled by later lookups — each captures its own session):

```swift
Task { @MainActor in
    do { session.enrichment = try await EnrichmentService.enrich(text) }
    catch { plog("enrichment failed: \(error)"); session.enrichmentFailed = true }
    persistence.persist(session)
}
```

  - Closures passed to the view: `onUpdate` → `persistence.persist(session)`; `onRemove` → `persistence.remove(session)` then close panel; `onManualSave` → `persistence.persist(session, force: true)` then close panel; `onClose` unchanged. Delete the old `save(_ card:)` path.

- [ ] **Step 2: Rework `TranslationPopoverView`**
  - Replace local `@State` with the passed `session` (`@Bindable` not needed; it only reads + writes plain fields). The view's `.task`s now write into the session: dictionary IPA → `session.dictionaryIPA`; `.translationTask` → `session.fallbackTranslation` / `session.fallbackFailed`, then call `onUpdate()`. The enrichment `.task` is gone (controller owns it).
  - Body states: enrichment present → enriched layout (existing `enriched(_:)`); else fallback translation present → local answer (`.title3`) + caption `本地词典 · 即时` + three skeleton bars (`RoundedRectangle`, `quaternary` fill) + caption `Claude 正在丰富词条…` while `!enrichmentFailed`; enrichment failed → local answer + existing ⚠︎ caption; nothing yet → existing spinner row.
  - Footer: `session.autoSave` → badge (`✓ 已存入卡组` when `createdNewCard`, `✓ 已保存 · 已更新` when updated; nothing while `savedCard == nil`) plus `移除` button only when `createdNewCard`; `!session.autoSave` → today's "Save to deck" button calling `onManualSave()`, disabled until any translation is present.

- [ ] **Step 3: Build and test** — `swift build && swift test` → green

- [ ] **Step 4: Manual verification** (dev build, hotkey ⌥⌘T):
  - Lookup shows word + local translation within ~0.5 s, skeleton below, badge appears, enriched entry swaps in, badge flips to 已更新 on a repeat lookup.
  - Close the panel during the skeleton; reopen deck → card appears/updates a few seconds later (backfill).
  - `移除` deletes the new card and closes the panel.

- [ ] **Step 5: Commit** — `git commit -m "Show local answer instantly and auto-save lookups"`

---

### Task 4: Menu toggle

**Files:**
- Modify: `Sources/TranslationReview/StatusItemController.swift:108-127` (`showMenu`)

**Interfaces:** none new — copies the existing `Auto-pronounce` pattern.

- [ ] **Step 1: Add the menu item** "Auto-save lookups" directly under Auto-pronounce: same `NSMenuItem` + `.state` pattern, key `autoSaveLookups`, default `true`, `@objc func toggleAutoSaveLookups()` mirroring `toggleAutoPronounce`.

- [ ] **Step 2: Build + manual check** — `swift build`; toggle off → popover shows the Save button again; toggle on → badge flow.

- [ ] **Step 3: Commit** — `git commit -m "Add auto-save lookups menu toggle"`

---

**Skipped (YAGNI, per spec):** deck "补全中" pending indicator (spec: plain row acceptable; SwiftData `@Query` already refreshes the row on backfill); any queue/store for pending enrichments beyond the fire-and-forget task.
