# ui-ux-pro-max review for Theo Notes · 26 December 2026

**Verdict.** The skill [ui-ux-pro-max](https://github.com/nextlevelbuilder/ui-ux-pro-max-skill) (MIT, read at commit `990fab94`) does not make the Mac and iPhone/iPad apps look clearly better. Most of its output is built for websites. Its SwiftUI list is mostly about code structure. Its useful part for a native app is the pre-delivery checklist in `references/pro-rules.md`. That checklist plus its "empty states" UX row led to four small fixes. Two of them change what you see: the two Mac empty states now look like the iPad ones. Impeccable found the same empty-state gap on its own. PR 58 had already made the bigger visual changes.

## How the review was done

- **Skill.** Cloned into a temporary folder outside the repository, not installed and not committed. Read `SKILL.md`, `data/stacks/swiftui.csv`, the "Liquid Glass" and "Apple Native Experience" rows of `data/styles.csv` and `references/pro-rules.md`. Ran its search with `python3 -I scripts/search.py`: `--design-system "notes app productivity native macOS"`, `--stack swiftui` and `--domain ux "empty state"`.
- **App.** Only the Debug app "Theo Notes Dev", with temporary libraries of made-up notes. Jan's real app and notes were not opened.
- **Screens.** I used the screen for the Mac library in dark mode: the Dev window was captured by window ID with `screencapture -l`. The iPhone and iPad simulators ran the Debug iOS app for the list, editor and search. The before/after images below are offscreen renders from the existing opt-in `LibrarySnapshotTests` (light and dark), so they are not live screen captures.
- **Limits.** The Mac ran at a load average of about 800 during the first half. In the live capture the editor page stayed blank, probably because the web view had not painted yet. The cause is not confirmed. Other agents shared the screen. Jan asked at 18:04 to stop all simulators because the Mac was overloaded, so the iOS screenshot set is incomplete. The iOS changes below do not change what you see, so they have no before/after images.
- **Design skills.** Impeccable critique and audit used its native references (`audit.native.md`, `critique-rubric.md`, `craft-floor.md`). Taste (`design-taste-frontend`) and Hallmark are skills for websites and new web pages. They do not cover native SwiftUI or AppKit screens, so I did not apply them. The PR 58 audit came to the same conclusion.

## Findings

| # | Finding | Source | Screen | Severity | Fix size | Status |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | "No Note Selected" on the Mac was plain grey text. iPad shows a symbol and a next step. | both (uupm UX "Empty States: show helpful message and action"; Impeccable craft floor: every state is designed) | Mac editor | Medium | S | Fixed |
| 2 | An empty Mac note list (empty Trash or scope, a search with no hits) had no symbol. iOS shows one. | both | Mac note list | Medium | S | Fixed |
| 3 | Expanding a tag on iOS animated even with Reduce Motion on. DESIGN.md already requires that motion respects Reduce Motion, but this code did not. | ui-ux-pro-max (`swiftui.csv` #35, pro-rules) | iPhone/iPad sidebar | Low | XS | Fixed |
| 4 | VoiceOver did not say which icon was selected in the Mac tag icon picker, or which template in the iOS template picker. | ui-ux-pro-max (pro-rules: "selected state announced") | Mac tag sheet, iOS template picker | Low (not visible) | XS | Fixed |
| 5 | With no note open, the toolbar still shows Next Up, the type menu ("No type"), Info and Note Actions. | Impeccable | Mac toolbar | Low | — | No change: the controls are disabled (`NoteTypeToolbarMenu` `.disabled(!state.canSetType)`), which is standard Mac behaviour |
| 6 | The floating action strip at the bottom of the iPhone list covers the last rows. | PR 58 open item, seen again | iPhone list | Medium | M | Backlog: needs a layout decision |
| 7 | Search hits use a local yellow, not the theme. | PR 58 open item | Mac and iOS search | Low | S | Backlog |
| 8 | Fixed point sizes instead of Dynamic Type. | ui-ux-pro-max (`swiftui.csv` #43) | Mac and iOS | — | — | No change: the Mac has no Dynamic Type. On iOS the only hit is the keyboard bar icon in a fixed 44 pt cell, on purpose |
| 9 | 8 pt spacing rhythm, 14 different paddings on the Mac. | ui-ux-pro-max (`swiftui.csv` #16, Apple Native style) | Mac | — | — | No change: duplicates the PR 58 inventory and DESIGN.md. Nothing visible to gain |
| 10 | Editor page blank in a live capture under heavy load. | observation | Mac editor | unknown | — | Not verified. Not seen in offscreen renders |

## What the skill added, and what was useless

**Beyond Impeccable and PR 58, the skill added:**
- Findings 3 and 4. Both come from checklist lines in `pro-rules.md` (Reduce Motion, announced selected state). They are real accessibility gaps, and you cannot see either one.
- A second source for the empty-state gap (findings 1 and 2), which Impeccable also found.

**Useless or misleading for a native Apple app:**
- `--design-system` recommended the "Product Demo + Features" landing page pattern, Flat Design, a teal `#0D9488` palette, the Google Font Plus Jakarta Sans, `cursor-pointer` and CSS breakpoints. None of it fits a SwiftUI/AppKit app. Following it would undo the system typography that DESIGN.md requires.
- About 40 of the 50 rows in `swiftui.csv` are code architecture (`@StateObject`, MVVM, ViewInspector), not looks.
- The "Apple Native Experience" and "Liquid Glass" rows only repeat what DESIGN.md already says: system type, semantic colours, SF Symbols, 44 pt targets, glass only on controls.

**How to use it on a native app, if at all:** read `references/pro-rules.md` once as a checklist and run `--stack swiftui` or `--domain ux "<topic>"` as a list of things to grep for. Skip `--design-system`.

## Impeccable critique and audit

**Critique (native rubric).** Theo Notes reads as a calm, native notes app. Hierarchy and type come from the system, and PR 58 fixed the list legibility. The weakest moments are the in-between states. A Mac window with nothing selected used to show a grey sentence in a large empty pane. That made the app look unfinished compared with iPad, where the same state has a symbol and a next step. Both platforms now treat these states the same way.

**Audit (native, 0 to 4 per dimension):**

| Dimension | Score | Note |
| --- | --- | --- |
| Accessibility | 3 | Labels are present. Selected-state traits fixed here (finding 4) |
| Performance | 3 | Not re-measured in this review |
| Appearance and theming | 3 | Light and dark through the theme palette. Search hits use a local yellow (finding 7) |
| Platform conformance | 3 | Empty states now use `ContentUnavailableView`, like iOS (findings 1 and 2) |
| Adaptivity | 3 | The iPhone action strip covers rows (finding 6) |
| **Total** | **15 / 20** | "Good" band (14 to 17) |

## Changes shipped, before and after

Offscreen renders from `LibrarySnapshotTests` with the same sample library, before (main `b7d141b7`) and after.

| State | Before | After |
| --- | --- | --- |
| Mac editor, no note selected · light | ![before](images/2026-12-26-uupm/before/editor-placeholder.png) | ![after](images/2026-12-26-uupm/after/editor-placeholder.png) |
| Mac editor, no note selected · dark | ![before](images/2026-12-26-uupm/before/editor-placeholder-dark.png) | ![after](images/2026-12-26-uupm/after/editor-placeholder-dark.png) |
| Mac note list, empty Trash · light | ![before](images/2026-12-26-uupm/before/note-list-empty.png) | ![after](images/2026-12-26-uupm/after/note-list-empty.png) |
| Mac note list, empty Trash · dark | ![before](images/2026-12-26-uupm/before/note-list-empty-dark.png) | ![after](images/2026-12-26-uupm/after/note-list-empty-dark.png) |
| Mac note list, search without hits · dark | ![before](images/2026-12-26-uupm/before/note-list-noresults-dark.png) | ![after](images/2026-12-26-uupm/after/note-list-noresults-dark.png) |

Not visible, so no images:
- iOS tag expand without animation under Reduce Motion: `withAnimation(reduceMotion ? nil : .default)` in [MobileLibraryView](../../Apps/TheoNotesIOS/Sources/MobileLibraryView.swift).
- The `.isSelected` trait in [TagEditSheet](../../Apps/TheoNotesMac/Sources/Library/TagEditSheet.swift) and [MobilePanels](../../Apps/TheoNotesIOS/Sources/MobilePanels.swift).

Each change can be reverted on its own: every one is a single modifier or view in one file.

## Verification

Run on 27 December 2026 on this branch, after the Mac load had dropped to about 40.

- **Mac:** `xcodebuild … -scheme TheoNotes -configuration Debug test`: 1633 tests in 129 suites passed (`** TEST SUCCEEDED **`). The known Quick Open focus flake did not appear.
- **Mac renders:** the opt-in `LibrarySnapshotTests/renderPanes()` produced the images above. Before: main's `EditorPane.swift` and `NoteListView.swift` checked out temporarily. After: this branch. The dark variants came from a local test edit that was not committed.
- **iOS unit tests** (`TheoNotesIOSTests`, iPhone 17 Pro simulator, iOS 27.0, ad-hoc signed build): 819 of 821 passed.
  - `vanishedExplicitTargetReportsUnavailableButIdenticalRestorationIsSilent` (file permission error 513) and `permanentDeleteClosesEveryProtectedPageAndPreservesRestoredOtherScene` (`.cleanupPending`) failed only inside the full run. Both pass alone on this branch, and `permanentDelete…` also passed in the earlier full run. Neither touches the changed files.
  - An earlier run built with `CODE_SIGNING_ALLOWED=NO` failed 26 keychain tests with `-34018` (no entitlements). That is a fault of the build settings: all of them pass on the signed build.
- **iOS UI tests**, the classes that cover the changed views: `SidebarTapsUITests`, `MobileUITests`, `Wave2IOSUITests`, `Wave13IOSUITests`, `ClutterUITests`, `NativeAccessibilityAuditUITests`. 44 run, 7 skipped, 2 failed: `testPasswordPromptSheetOverEditorKeepsTyping` (UI query timeout) and `testCommandFFocusesSearch` (focus wait). Both passed when rerun alone. The full iOS UI suite was not run: it takes hours on this Mac, and the iOS changes are two one-line modifiers.
- **Not verified on a device:** what Reduce Motion and VoiceOver actually do with the two iOS changes. They are standard SwiftUI modifiers (`withAnimation(nil)`, `.accessibilityAddTraits(.isSelected)`).
- **Checks:** `scripts/copy-guard.py` passed. `scripts/check-doc-paths.py wiki/*.md` passed. `scripts/oss/scan.py` passed on a clean `git archive` of the branch. On the working tree it also walks `build/`.

## Backlog

- iPhone floating action strip covering the last rows (finding 6). It needs a layout decision, so it is not a small win.
- Search hits in the theme accent instead of local yellow (finding 7).
- The editor page blank in a live capture under heavy load (finding 10): check once on a quiet Mac.
