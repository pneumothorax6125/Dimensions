# Workspaces by Job Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Gather the scattered printing and strength features into two new workspaces, Strength and Print, reached from the floating workspace button, with Split entered from Print.

**Architecture:** `Workspace` gains `.strength` and `.print`; each gets a toolbar type (like `RenderToolbar`) returned from `ContentView.sections(_:)`. Print reuses what exists (bed, `PrintCheckPanel`, print preview, `PrinterMenu`, Lay on Floor, `openInBambuStudio`). Strength moves the stress test (branch `stress-test`) out of View ▸ Stress Test into the workspace, and the document keeps several named tests instead of one.

**Tech Stack:** Swift 6.2, SwiftUI (macOS 26), Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-19-workspaces-design.md`

**Branch:** `workspaces`, cut from `stress-test` (the stress test is not on main yet). Main checkout, no worktree.

## Global Constraints

- Floating button order, top to bottom: Design, Sketch, Strength, Print, Render, Mold. Split is not in it.
- Names exactly: "Design", "Strength", "Print", "Render", "Mold", "Split".
- Shortcuts: ⌘1 Design, ⌘2 Sketch, ⌘3 Strength, ⌘4 Print, ⌘5 Render, ⌘6 Mold; Split has none.
- Strength and Print are Mac only (`#if os(macOS)`), like Check for Printing; `Workspace.available` on the iPad leaves them out.
- A workspace is a view, not saved and with no undo step (as today). Switching loses no state and no work.
- Shared controls are repeated, not moved: the Filament button opens the same Appearance panel in Print, Strength and Render.
- Existing menus and palette commands keep working; they now go to the workspace where the thing lives.
- File headers: `// Copyright © 2026 pneumothorax6125` and `// SPDX-License-Identifier: GPL-3.0-or-later` on new files.
- Commit as pneumothorax6125, with the session trailer.

## Review Focus

1. Print → Split → Design (or any path through Split, Print and Strength): the timeline comes back exactly when it was open before the first of them, never twice hidden, never stuck hidden. Test in Task 1.
2. A stress run still going when the person leaves Strength: it finishes, and its result is there on coming back. Test in Task 4.
3. Deleting the test that is running: the run stops, and no result is stored under a test that is gone. Test in Task 3.
4. Undo after deleting a test brings the test back (its result does not; it shows as not run). Test in Task 3.
5. Entering Print with an empty part: no bed, no crash, the print check says there is nothing to check. Test in Task 2.

---

### Task 1: The workspace list and the floating button

**Files:**
- Modify: `Sources/Dimensions/Workspace.swift` (cases, `available`, `switchable`, help, `setWorkspace`)
- Modify: `Sources/Dimensions/WorkspaceInfo.swift` (symbol, summary, contents, tint; the iPad SF symbol)
- Modify: `Sources/Dimensions/WorkspaceFab.swift` (use `Workspace.switchable`; while in Split, Print is the highlighted item)
- Modify: `Sources/Dimensions/Ribbon.swift` (`WorkspaceList` uses `switchable`)
- Modify: `Sources/Dimensions/Shortcuts.swift` (digits per Global Constraints)
- Modify: `Sources/Dimensions/SplitStudio.swift` (the timeline flag, generalised), `Sources/Dimensions/SplitViews.swift` (a "Done" section that goes back to Print)
- Modify: `Sources/Dimensions/ContentView.swift` (`sections(_:)`: `.strength` → `StrengthToolbar`, `.print` → `PrintToolbar`; empty placeholders until Tasks 2 and 4)
- Test: `Tests/DimensionsTests/WorkspaceTests.swift` (create), `Tests/DimensionsTests/ShortcutTests.swift`

**Interfaces:**
- Produces: `Workspace.strength` (raw "Strength"), `Workspace.print` (raw "Print"); case order `start, design, strength, print, render, mold, split`; `static var switchable: [Workspace]` (= `available` without `.start` and `.split`); `DocumentModel.timelineHiddenByWorkspace: Bool` replacing `timelineHiddenBySplit`; `Workspace.hidesTimeline: Bool` (true for `.split`, `.print`, `.strength`); `struct PrintToolbar`, `struct StrengthToolbar` with `var sections: [ToolSection]`.

Copy (exact):
- help — strength: "Test whether the part holds up: hold some faces, push on others, and see where it is worked hardest"; print: "Get the part ready to print: the bed, its weight, the print check and the hand-off to Bambu Studio"; split: "Cut a part that is too big for the bed into pieces, with connectors (from Print)".
- summary — strength: "See how strong the part is, and where it would break"; print: "Make sure it prints: bed, weight, checks, slicer".
- contents — strength: "Tests · Hold · Push · Run · Filament"; print: "Printer · Filament · Check · Preview · Lay on Floor · Split · Bambu Studio".
- symbol — strength: SF Symbol "dumbbell" (as Render uses an SF Symbol; see `Icon`); print: "printer" (in IconGlyphs).
- tint — strength `Color(red: 0.47, green: 0.33, blue: 0.85)`; print `Color(red: 0.20, green: 0.62, blue: 0.30)`.
- Split's Done button: title "Done", icon "check", help "Back to Print".

- [ ] **Step 1: Write the failing tests.**
  `theFanListsTheWorkspacesInTheOrderOfTheWork`: `Workspace.switchable == [.design, .strength, .print, .render, .mold]` on the Mac.
  `splitIsEnteredFromPrintAndGoesBackThere`: model in `.print`, `setWorkspace(.split)`, then the Done action (`model.leaveSplit()`) → `workspace == .print`.
  `theTimelineComesBackOnceAfterTheFocusedWorkspaces` (Review Focus 1): `showTimeline = true`; Design → Print (`showTimeline == false`) → Split (false) → Strength (false) → Design (`true`). And with `showTimeline = false` at the start, it is still false at the end.
  In `ShortcutTests`: change `order` to `[.workspace(.design), .newSketch, .workspace(.strength), .workspace(.print), .workspace(.render), .workspace(.mold)]` mapped to ⌘1…⌘6, and `Shortcuts.chord(.workspace(.split)) == nil`.
- [ ] **Step 2: Run them.** Run: `swift test --filter "WorkspaceTests|ShortcutTests"`. Expected: FAIL (no `.strength`, `.print`, `leaveSplit`).
- [ ] **Step 3: Implement.** `setWorkspace`: when going from a workspace that does not hide the timeline to one that does, store `timelineHiddenByWorkspace = showTimeline` and hide it; going back to one that does not, restore it if the flag is set and clear the flag (keep the Render rule `panelsHiddenByRender.timeline`). Remove Split's own timeline code. `func leaveSplit()` = `setWorkspace(.print)`. On the iPad, `available` also leaves out `.strength` and `.print`.
- [ ] **Step 4: Run them.** Same command. Expected: PASS. Then `swift test --filter "WorkspaceFab|Split|Mold|Render"` — Expected: PASS (nothing else moved).
- [ ] **Step 5: Commit** `Workspaces: Strength and Print in the floating button, Split entered from Print`.

### Task 2: The Print workspace

**Files:**
- Create: `Sources/Dimensions/PrintToolbar.swift` (replaces Task 1's placeholder)
- Modify: `Sources/Dimensions/PrinterBed.swift`, `Sources/Dimensions/DocumentModel.swift` (bed shown in Print; `toggleAppearance()`; Print opens the print check), `Sources/Dimensions/DesignTools.swift` (`run(_:)` keeps Print for Lay on Floor), `Sources/Dimensions/RenderToolbar.swift` (uses `toggleAppearance()`), `Sources/Dimensions/ContentView.swift` (status bar in Print), `Sources/Dimensions/DocumentPanels.swift` (print check shown in Print)
- Test: `Tests/DimensionsTests/PrintWorkspaceTests.swift` (create)

**Interfaces:**
- Consumes: `Workspace.print`, `PrintToolbar` (Task 1); `PrinterMenu(model:)` (SplitViews.swift); `setPrintPreview(_:)`; `openInBambuStudio()`; `exportWithDialog()`; `run(.layOnFloor)`; `filamentGrams()`, `PrintCheckPanel.gramsText`, `PrintCheckPanel.costText`.
- Produces: `DocumentModel.printerBedShown: Bool` (= `showPrinterBed || workspace == .print`), read wherever `showPrinterBed` is read for drawing (PrinterBed.swift:54, DocumentModel.swift:2456); `func toggleAppearance()` (today's `toggleAppearanceInRender`, renamed, used by Render, Print, Strength); `@ObservationIgnored var printCheckOpenedByPrint: Bool`.

Toolbar sections, in order (exact titles): "Printer" (`PrinterMenu`), "Filament" (button "Filament", icon "palette", help "The filament each body is printed in: its colour, and how strong and heavy it is" → `toggleAppearance()`), "Check" (button "Check", icon "list-checks", active `showPrintCheck`, help "What is likely to go wrong when printed"), "Preview" (button "Layers", icon "layers", active `printPreview`, help "Show the part as printed, layer by layer"), "Arrange" (button "Lay on Floor", the tool's own icon and help), "Split" (button "Split", icon "puzzle", help "Cut a part that is too big for the bed into pieces" → `setWorkspace(.split)`), "Send" (button "Bambu Studio", icon "send", help "Open the part in Bambu Studio to slice and print"; button "Export", icon "download" → `exportWithDialog()`). Icons not in IconGlyphs are added from lucide-static 0.460.0 (ISC, already credited), as the existing glyphs are.

Status bar in Print (replacing the "rebuilt in" text there): "About 42 g of PLA Basic, €0.84" (same pieces as `PrintCheckPanel`'s line), or "Nothing to print yet" when there is no shown body.

- [ ] **Step 1: Write the failing tests.**
  `inPrintTheBedIsAlwaysDrawn`: box part, `showPrinterBed == false`; `setWorkspace(.print)` → `sketchOverlay().bed.count == 4`; back to Design → `0`, and `showPrinterBed` is still false.
  `printOpensTheCheckAndClosesOnlyWhatItOpened`: entering Print sets `showPrintCheck`; leaving clears it. With `showPrintCheck = true` before entering, it stays true after leaving.
  `layOnFloorStaysInPrint`: in Print, `run(.layOnFloor)` → `workspace == .print`, `pendingTool == .layOnFloor`.
  `theFilamentButtonOpensTheColours`: `toggleAppearance()` → `showInspector && showAppearance`; again → closed.
  `anEmptyPartHasNothingToPrint` (Review Focus 5): empty document, `setWorkspace(.print)` → `sketchOverlay().bed.isEmpty`, and `PrintToolbar.statusText(model) == "Nothing to print yet"`.
- [ ] **Step 2: Run them.** Run: `swift test --filter PrintWorkspaceTests`. Expected: FAIL.
- [ ] **Step 3: Implement.** `run(_:)` calls `ensureDesignWorkspace()` except for `.layOnFloor` while in Print. `static func statusText(_ model: DocumentModel) -> String` on `PrintToolbar`, used by the status bar.
- [ ] **Step 4: Run them.** Expected: PASS. Then `swift test --filter "PrinterBed|PrintCheck|Render"`. Expected: PASS.
- [ ] **Step 5: Commit** `Workspaces: Print — the bed, the weight, the print check, layers, Lay on Floor, Split and Bambu Studio in one place`.

### Task 3: Several named strength tests

**Files:**
- Modify: `Sources/CADCore/StressSetup.swift` (`id`, `name`), `Sources/CADCore/Document.swift` (`stress` → `stressTests`)
- Modify: `Sources/Dimensions/StressPanel.swift` (the model extension), `Sources/Dimensions/DocumentModel.swift` (stored state), `Sources/Dimensions/StressView.swift` (`stressOverlay()` for the active test)
- Test: `Tests/CADCoreTests/StressSetupTests.swift`, `Tests/DimensionsTests/StressPanelTests.swift`, `Tests/DimensionsTests/StressViewTests.swift` (follow the renames)

**Interfaces:**
- Consumes: the stress test as built on `stress-test` (`StressSetup`, `StressRun.run`, `StressOutcome`).
- Produces:
  - `StressSetup.id: String` (default `UUID().uuidString`), `StressSetup.name: String` (default "Test 1").
  - `CADDocument.stressTests: [StressSetup]`, coding key `stressTests`, written only when not empty, cleared by `ignoringPresentation`. The `stress` key goes (never shipped: no migration).
  - On `DocumentModel`: `activeStressTestID: String?`; `var activeStressTest: StressSetup?` (the one with that id, else the first); `stressOutcomes: [String: StressOutcome]`; `stressRanOn: [String: (body: ObjectIdentifier, setup: StressSetup)]`; `var stressOutcome: StressOutcome?` (the active test's, computed); `func stressStale(_ id: String) -> Bool` and `var stressStale: Bool` (the active one); `func newStressTest()`; `func renameStressTest(_ id: String, to name: String)`; `func duplicateStressTest(_ id: String)`; `func deleteStressTest(_ id: String)`; `func runAllStressTests()`; `var weakestStressTest: String?`.
  - `holdSelectedFaces()` / `pushOnSelectedFaces(...)` act on the active test, making "Test 1" if there is none. `clearStressTest()` is replaced by `deleteStressTest`.

Rules: a new test is named "Test N", the smallest N not taken; a duplicate is "<name> copy" and becomes active. Each test is on one body; faces of another body give "This test is on <body name>. Make a new test for that body." `weakestStressTest` is the fresh (not stale) test with the lowest `min(margin, layerMargin)`; nil when fewer than two are fresh. `runAllStressTests()` runs the tests one after another in one task (one `stressTask`), `stressProgress` across all of them.

- [ ] **Step 1: Write the failing tests.**
  CADCore: `severalTestsAreSavedWithTheDocument` (two setups round-trip in order, names and ids kept); `aDocumentWithoutTestsWritesNoKey` (encoded JSON has no "stressTests").
  Dimensions: `aNewTestTakesTheNextFreeName` (Test 1, Test 2; delete Test 1; new → "Test 1"); `holdAndPushGoToTheActiveTest` (two tests, second active; hold → only the second's `held` changes); `aFaceOfAnotherBodyIsRefused` (message exactly as above, with the body's name "Box2"); `runAllFindsTheWeakest` (bar part: "1 kg" and "5 kg" tests on the same faces; after `runAllStressTests()` and awaiting `stressTask`, `weakestStressTest` is the 5 kg one's id); `deletingTheRunningTestStopsIt` (Review Focus 3: run, delete at once, await → `stressOutcomes[id] == nil`, `!stressRunning`); `undoBringsADeletedTestBack` (Review Focus 4: delete, `undo()` → test back with its name, `stressOutcomes[id] == nil`).
  Existing tests that used `document.stress` move to `document.stressTests` / `activeStressTest`.
- [ ] **Step 2: Run them.** Run: `swift test --filter "StressSetupTests|StressPanelTests|StressViewTests"`. Expected: FAIL (no `stressTests`).
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them.** Expected: PASS. Then `swift test --filter "StressRunTests|CADStressTests"`. Expected: PASS.
- [ ] **Step 5: Commit** `Strength: several named tests on a part, run together, the weakest pointed out`.

### Task 4: The Strength workspace

**Files:**
- Create: `Sources/Dimensions/StrengthToolbar.swift` (replaces Task 1's placeholder)
- Modify: `Sources/Dimensions/StressPanel.swift` (the panel becomes the workspace's: test list on top), `Sources/Dimensions/DocumentPanels.swift` (shown when `workspace == .strength`, not `showStressTest`), `Sources/Dimensions/StressView.swift` (colours only in Strength), `Sources/Dimensions/Workspace.swift` (`setWorkspace` re-runs on entering), `Sources/Dimensions/ContentView.swift` (status bar), `Sources/Dimensions/DimensionsApp.swift` and `Sources/Dimensions/CommandPalette.swift` (View ▸ Stress Test → "Strength", going to the workspace), `Sources/Dimensions/DocumentModel.swift` (remove `showStressTest`)
- Test: `Tests/DimensionsTests/StrengthWorkspaceTests.swift` (create), `Tests/DimensionsTests/StressPanelTests.swift`, `Tests/DimensionsTests/StressViewTests.swift`

**Interfaces:**
- Consumes: Task 3's test API; `toggleAppearance()` (Task 2); `StressPanel.marginLines`, `StressPanel.message(for:)`.
- Produces: `StrengthToolbar.statusText(_ model: DocumentModel) -> String`.

Toolbar sections, in order (exact titles): "Test" (a menu showing the active test's name, listing the tests, then "New Test", "Duplicate", "Rename…", "Delete"), "Setup" (button "Hold", icon "lock", help "Hold the picked faces: where it is screwed, glued or clamped"; button "Push", icon "arrow-down-to-line", help "Push on the picked faces with the weight in the panel"), "Run" (button "Run", icon "play", or "Stop", icon "square", while running; button "Run All", icon "list-restart"), "View" (button "Bend", icon "move-down", active `showStressBend`, help "Show the bend, exaggerated so it can be seen"; button "Filament", as in Print).

Panel, top to bottom: the tests, each a row with its name and its verdict ("Comfortable" / "Tight" / "May break" / "Not run yet" / "Changed, run again"), the weakest marked "Weakest"; then the active test's steps, weight, detail and result as today. The panel is open whenever Strength is (no close button).

Status bar in Strength: "<test name>: safety margin 3.4×, Comfortable", or "<test name>: not run yet", or "Hold a face and push on another to start" when there are no tests.

Re-run rule: on entering Strength, every test that was run before and is now stale runs again (`runAllStressTests` over those only). The colours show only in Strength (`stressOverlay()` returns nil elsewhere).

- [ ] **Step 1: Write the failing tests.**
  `theColoursShowOnlyInStrength`: bar part, a run in Strength → `stressOverlay() != nil`; `setWorkspace(.design)` → nil; back → not nil.
  `comingBackAfterAChangeRunsAgain`: run in Strength; go to Design; lengthen the box; settle; `setWorkspace(.strength)` → `stressRunning`; await → `!stressStale`.
  `aRunGoingWhenLeavingFinishes` (Review Focus 2): `runStressTest()`; `setWorkspace(.print)` at once; await `stressTask` → `stressOutcome != nil`; back in Strength the overlay is there.
  `theStatusSaysTheMargin`: after a run, `StrengthToolbar.statusText(model)` starts with "Test 1: safety margin " and ends with "×, Comfortable" (1 kg on the PLA bar); before any test, "Hold a face and push on another to start".
  `theMenuItemGoesToStrength`: the palette's "Strength" command → `workspace == .strength`.
  Existing tests that set `showStressTest = true` use `setWorkspace(.strength)` instead.
- [ ] **Step 2: Run them.** Run: `swift test --filter "StrengthWorkspaceTests|StressPanelTests|StressViewTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them.** Expected: PASS. Then the whole suite once: `swift test 2>&1 | tail -5`. Expected: PASS (the known Bambu timing flake, `goingBackToTheRenderViewDoesNotSliceAgain`, may need a rerun alone).
- [ ] **Step 5: Commit** `Strength: its own workspace — tests, hold, push, run, the heat map and the margin`.

**The plan ends here.** The last check is the user's: open a part, go Design → Strength → Print → Render with the floating button, and say whether each place has what he reaches for.
