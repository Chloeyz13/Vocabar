# Instant answer + auto-save (lookup UX)

Date: 2026-12-09 · Status: approved by owner
Visual proposal: https://claude.ai/artifact/Mp7s44bCvpxjpAeymeFoCM

## Intent

Two lookup-flow fixes for Vocabar (menu bar translation app, single user,
native Chinese speaker learning English):

1. The popover currently shows a spinner for 2–4 s while the Claude
   enrichment call runs. The owner wants an instant answer first.
2. The owner saves every word they look up anyway; pressing Save each time
   is friction. Lookups should auto-save, and an enrichment that arrives
   after the panel is closed should still land in the saved card.

## Goals

- Show the on-device (Apple Translation) result and system-dictionary IPA
  the moment they arrive (~0.3 s), with a skeleton where the rich entry
  will go; swap the Claude entry in when it returns.
- Auto-save each lookup as a Card without a button press; update that card
  in place when enrichment arrives, whether or not the panel is still open.
- A menu toggle "Auto-save lookups" (default on); off restores today's
  Save-button behavior.

## Non-goals / anti-goals

- No change to the review scheduler, notifications, or storage paths.
- No local dictionary dependency beyond what macOS ships (Translation
  framework + Dictionary Services already in the app).
- Anti-goal: polluting the deck with junk — a lookup that produces no
  translation must not save anything.

## Current state (verified in code)

- `TranslationPopoverView` already runs three parallel tasks: Claude
  enrichment, Apple on-device translation (`.translationTask`), and
  Dictionary Services IPA. The latter two are only *shown* when
  enrichment fails.
- Enrichment runs in a view `.task`, so it dies with the view; save is
  button-only via `onSave` → `TranslationPanelController.save`.
- `Card`'s enrichment fields (`partOfSpeech`, `examples`, `usageNote`,
  `pronunciation`) are already optional — no schema change needed.
- Auto-save + toggle was already agreed in the Nov 5 product design;
  this doc adds the instant-answer and backfill pieces.

## Approaches considered

1. **Keep enrichment in the view; rely on the hidden panel's task
   surviving.** Rejected: `orderOut` only hides the panel, and the next
   lookup replaces it, cancelling the task — backfill would be racy.
2. **Move enrichment (and saving) into `TranslationPanelController`,
   view becomes display-only.** Chosen: the controller owns the Card and
   a detached enrichment Task keyed to it; panel close can't cancel it.
3. **A separate background queue/store for pending enrichments.**
   Rejected: over-built for one in-flight lookup at a time.

## Decisions

- UI timeline: word + IPA immediately; on-device translation with a
  "本地词典 · 即时" caption as soon as it lands; three-bar skeleton +
  "Claude 正在丰富词条…" below; Claude entry replaces both when it
  arrives. Enrichment failure leaves the local answer (roughly today's
  fallback view).
- Auto-save fires when the **first translation arrives** (on-device or
  enrichment, whichever is first), not on hotkey press. No translation →
  nothing saved.
- The Save button row becomes a "✓ 已存入卡组 / 已保存 · 已更新" badge.
  A "移除" action (deletes the card and closes) appears only when the
  lookup *created* a new card; a lookup that updated a pre-existing card
  shows the badge with no remove action, so one click can never destroy
  an old card's review history. (Builder-check call.)
- Re-looking-up a word already in the deck (case-insensitive match on
  `sourceText`) updates that card's content in place — no duplicate, and
  `stage` / `nextReviewAt` are untouched.
- Writes never downgrade: a basic on-device translation is written only
  when it creates a card or fills one that has no enrichment yet; it
  never overwrites an enriched card's fields. A Claude result always
  overwrites content fields. An offline re-lookup of an enriched word
  therefore leaves the card untouched. (Builder-check call.)
- When the panel closes before enrichment returns, the controller task
  completes and writes the enrichment into the saved card (backfill).
- Closed before *anything* was shown or saved (sub-~0.3 s dismiss): the
  word is still captured — the controller's enrichment task creates and
  saves the card when the response arrives. Owner's decision 2026-12-09:
  never lose a looked-up word; unwanted ones get deleted from the deck.
  Mock: deck row shows "基础翻译 · Claude 补全中…" until then (nice to
  have; plain row is acceptable).
- Toggle: "Auto-save lookups" in the menu dropdown, `UserDefaults`-backed,
  default on. Off = today's behavior (Save button, no auto-save, and no
  backfill since nothing was saved).

## Left to the builder

- Exact SwiftUI state plumbing between controller and view (e.g. an
  observable lookup-session object).
- Skeleton styling details; whether the deck shows a "补全中" indicator.
- How the 移除 action communicates deletion (direct context delete is fine).
- Test coverage shape, consistent with existing XCTest suite.
