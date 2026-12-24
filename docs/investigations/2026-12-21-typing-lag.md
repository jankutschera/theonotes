# Typing lag on 2026-12-21 (Mac editor, Theo Notes 1.3.0 build 12)

## Question
Typed characters kept appearing in the Mac editor for many seconds after fast input (about 17:37:35-17:37:40 local, EET). Is the cause Theo Notes, the input route, or system load?

## Verdict
**Two causes together: an overloaded Mac (system load) and a real per-keystroke main-thread cost in Theo Notes. Confidence: medium-high for the mechanism, medium for the split. The input tool is not required to reproduce it.**
- The Mac was saturated by other work (load average 425-530 on 10 cores, about 8 cores busy in a 40 s profile, WindowServer and other agents' Swift test and build processes at the top), so a main thread that needs 12 ms per key gets about 38% of a core.
- Theo Notes itself spends about **12 ms of main-thread CPU per typed character** (Debug build, measured below), mostly SwiftUI toolbar and menu rebuilds and synchronous database reads. On a quiet Mac that is a few seconds of lag for a 450-character burst; under this load it was 14-30 s.
- Skydive was **not running** during the night run (it had been running on 21.12.), and the lag still reproduced. So Skydive is not needed for the effect; its constant screen capture only adds to the load. Whether it raised the 21.12. load by itself is not shown.
- No fix is shipped in this PR: the cause is a design cost in the SwiftUI toolbar (see "Next version"), and the optimized-build and menu-bar comparisons could not be run (Mac screen locked at about 02:28).

## What was measured (all read-only; Jan's library and the installed app were not touched)

| Evidence | Result |
|---|---|
| Load average at 17:41 | **377 / 301 / 208** (1/5/15 min) on 10 cores, 157 runnable processes, 1587 processes, 14k threads. Normal is below 10. |
| Top CPU now | WindowServer 73%, **Skydive 50% (running 2 d 18 h)**, coreaudiod 33%, Chrome helper 12%. |
| `Skydive.app` | `~/.codex/skydive/Skydive.app`, bundle `com.openai.sky.dive` (OpenAI/Codex). Whether this is the tool Jan calls "Skydive text commands" is inferred from the name only. |
| Skydive log, 17:37:00-17:39:00 | 3140 log lines. A ScreenCaptureKit screenshot **every ~0.55 s (about 18 per 10 s), without a break**, plus an event tap and accessibility "UIIntelligence" collectors across app views. |
| Theo Notes CPU report `Theo Notes_2026-12-21-173923...cpu_resource.diag` (in `/Library/Logs/DiagnosticReports`) | Process started 17:37:02 and was frontmost. 90 CPU-s in 124 s (73% average). Memory 30 MB to 154 MB. |
| Where the Theo Notes main thread spent time | 16 of 23 samples in `-[NSStatusItem _updateReplicants]` (menu bar icon snapshot redraw, run from a timer). **No sample in editor, text storage, search, sync or Markdown code.** The editor itself runs in a WebKit WebContent process, which has no report. |
| Editor per-keystroke cost, headless (CodeMirror state with Theo Notes' real extension set, one transaction per character, 450 characters) | 103 chars: **0.13 ms**; 21k chars: **0.69 ms**; 328k chars: **0.82 ms**. One bulk insert of the same text: about 0.3-1 ms. Does not include DOM layout or the bridge round trip. |
| Per-keystroke work in `web/editor/src/bridge/client.ts` | `queueChanges` sends the change set (not the whole note) once per transaction and waits for an ack from Swift. Linear in typed characters, not in note length. |
| Memory | 48% free, 24 GB compressed, 291k pageouts total. Not conclusive. |

## Reasoning
1. The editor's own work per character is sub-millisecond even for a 330k-character note, so a delay of many seconds does not come from per-keystroke whole-document work.
2. The machine was heavily overloaded. Load average 377 means input events, WindowServer redraws and the WebContent process all wait for CPU. The Orca composer was also slow at the same time, which an app-specific bug would not explain.
3. Skydive is a standing load: a screen capture about twice a second plus accessibility traversal, at 50% CPU, next to a WindowServer at 73%. It is also the most likely sender of the fast synthetic input, which arrives as a burst of events through the same overloaded path.
4. Theo Notes did burn CPU in that window, but on the menu bar item redraw, not on typing. That is worth fixing or at least understanding (below), but it does not explain characters arriving late in the editor.

## Not checked
- WebContent CPU and event delivery timing during the burst (no sample exists; needs a live run).
- Whether Skydive's input goes through key events, paste or accessibility value setting. No log shows the typed text.
- Why the status item redraw ran so often. Could be a normal AppKit response to screen capture or load, or a SwiftUI re-evaluation of `MenuBarExtra` (`Apps/TheoNotesMac/Sources/TheoNotesApp.swift` (line 46)). Unknown.
- Bridge ack round trip under load (only the editor side was benchmarked).

## What goes into the next version
1. **Nothing is required for typing speed**: no whole-document work per keystroke exists to remove.
2. Cheap, low-risk candidate: add a hang/latency signal so this question is answerable next time (log a timing for bridge `changes` round trips above a threshold, kept local). Not built, since it was not asked for.
3. Investigate the menu bar item redraw cost on a Dev build (below). If it re-renders on a timer without a reason, fix it and add a test.
4. Advice for Jan: quit or pause Skydive, then repeat the same fast input. If the lag is gone, the cause is confirmed.

## Night run (only if step 4 does not settle it)
Allowed window 02:00-07:00 EET, Dev build, temporary library, every window closed by 06:45. About 40 minutes:
1. Build Dev, start with a temporary library, create a 300-line note.
2. Send 450 characters through synthetic key events (a) with Skydive running and (b) with it quit; record the time until the last character is visible, via `xctrace` Time Profiler on Theo Notes and its WebContent process.
3. Sample the menu bar item for 2 minutes with the Show in menu bar setting on and off, and compare CPU.
4. Compare the results with the table above.

Not done now because the Mac is Jan's work machine outside that window.


## Night run, 2026-12-24 (02:05-02:35 EET)
Setup: Dev build (`scripts/build.sh`, Debug, "Theo Notes Dev"), temporary library `/tmp/nightrun/lib` through the data-dir environment variable (the same as `--data-dir`). The installed app and Jan's library were not opened. Synthetic input: 450 characters as key events posted to the app process, all posted within 64-85 ms (a burst faster than Skydive's text commands are known to be, which is untested).

| Measurement | Result |
|---|---|
| Load average during the runs | 1 min: 425-538; Skydive not running |
| Last visible change after the last event was posted (run 1, window captures every ~2 s because `screencapture` itself was slow under load) | about **+30 s**; first visible change +2.9 s; all 450 characters present at the end |
| Run 2, Time Profiler (all processes, 40 s): Theo Notes main thread keeps processing the posted events | from t=9 s to t=23 s, **14 s**, using 5333 ms of CPU = **11.9 ms per character** |
| Whole system in that profile | 320,916 samples in 40 s = about 8.0 of 10 cores busy; top: `swiftpm-testing-helper` (another job) 9.2%, WindowServer 7.2% |
| Theo Notes main-thread samples that include... | SwiftUI view-graph update 36%; toolbar `updateMenuFormRepresentation` 21%; view layout 18%; `NoteActionsToolbarMenu.body` to `NoteActions.entries(for:)` 13% (785 samples, synchronous GRDB reads: `isArchived`, `wikiLinkText`); `CopyAsMenuPlacement` menu observer 13% (774 samples) |
| Menu bar item (`NSStatusItem`) in this profile | 131 of 5333 ms (2.5%): not the cause here, unlike in the installed 1.3.0 report of 21.12. |
| App CPU while typing (1 s `ps` samples) | app up to 74%, WebContent up to 32%: neither was pegged; the CPU contention was elsewhere |
| Editor-only cost per keystroke (headless, section above) | 0.13-0.82 ms: the editor is not the cost |

### What could not be done (BLOCKED, next action: Jan unlocks the Mac in a night slot)
- Optimized build comparison (built: `build/DerivedDataOpt`, `-O`, Dev identity) to see how much of the 11.9 ms is Debug overhead.
- "Show in menu bar" on/off idle CPU (can be switched without writing defaults: `-Capture.showInMenuBar NO` as a launch argument).
- Skydive on vs off. Skydive was not running; I did not start it, as instructed.
The screen locked at about 02:28 (`CGSSessionScreenIsLocked` true, frontmost process `loginwindow`); synthetic input and an occluded web view would not give valid numbers, and I did not try to unlock it. Re-run command: `/tmp/nightrun/run_case.sh <label> <app> [args]` (scripts are not in the repo; the logic is: launch with a temp library, create a note, post 450 key events, read process CPU time before and after).

### Slips during the run (disclosed)
- A `System Events` keystroke (Cmd+N) sent at 02:12 while Google Chrome was frontmost may have opened one new Chrome window. Nothing else was typed outside the Dev app.
- One key event was sent to PID 1 (a smoke test with the wrong target); it has no effect on launchd.
- Preview was opened to look at a screenshot and quit again; a second, accidental Preview launch (an AppleScript query) was killed.

## Fix (2026-12-24, headless, same branch)
Method: systematic-debugging for the cause (profile above: the main thread rebuilds the "..." menu per key, with two synchronous database reads, and every rebuild posts menu notifications that rescan the main menu), then tdd, one slice at a time.

**Slice 1: no database reads for the note actions menu while typing.**
- Cause: `NoteActions.entries(for: MainWindowState)` called `model.isArchived(id)` and `model.wikiLinkText(noteId:)` (two `store` reads) on every evaluation of `NoteActionsToolbarMenu.body`, which runs whenever `model.items` changes (each save while typing).
- Fix (`LibraryModel.noteActionFacts(for:listed:)`, `NoteActionsMenu.swift`): a listed note is archived exactly when the scope is Archive (every scope lists one location, see `LibraryQueries`), so no read; whether Copy Wiki Link is available is cached by note id, title, scope and whether another note with the same title outranks this one (the most recently modified wins; that rival is observed through `WikiLinkResolver.observeRival`, off the main thread) and read again when one of those changes. Typing does not flip the ranking after the first save, so it stays free of reads. A note outside the list is read every time, as before. The menu entries and their order are unchanged (existing `noteActionsStructureAndAvailability` still passes). The observation only sees this process's writes, so `LibraryModel.refresh()` (the path the cross-process notifier takes for the CLI and MCP) reads the rival again and rebuilds the menu when it changed (test `copyWikiLinkFollowsAnotherProcessesWrites`).
- Test `typingDoesNotReadTheDatabaseForTheNoteActions` (`MacShellWave2Tests`): 20 saves of body text plus `refresh()` plus building the menu twice per save; counts `LibraryModel.noteActionDatabaseReads`.
- Red (fix removed, test kept): `reads while typing: 80` (4 per key: 2 reads x 2 builds), test failed. Green: 0 reads. Second test `copyWikiLinkFollowsTheTitleAndTheListAfterTheMenuWasCached`: an untitled note disables Copy Wiki Link, a new title enables it again (cache invalidation).

**Slice 2: other menus no longer make `CopyAsMenuPlacement` rescan the main menu.**
- Cause: its observer reacted to NSMenu add/change/remove notifications from any menu, including the toolbar "..." menu rebuilt per key, and scanned every main-menu submenu each time (774 samples above).
- Fix (`CopyAsCommands.swift`): react only when the notifying menu is a main-menu submenu.
- Test `menusOutsideTheMainMenuDoNotRescanIt` (`CopyAsTests`): 40 notifications from a stray menu. Red: scans grew (test failed, the other 19 CopyAs tests passed); green: 0 scans. The existing `editMenuHasCopyAsRightAfterCopy` still passes.

**Mac test suite (headless `xcodebuild test`, Debug, `-derivedDataPath build/DerivedData`):** 1631 tests in 129 suites passed (TEST SUCCEEDED), including the three new ones.

**Before / after, what is measured and what is not**
| | Before | After | How |
|---|---|---|---|
| Database reads for the "..." menu, 20 typed characters | 80 | 0 | test counter |
| Main-menu scans caused by 40 foreign menu notifications | more than 0 (test failed; exact count not printed) | 0 | test counter |
| Main-thread CPU per typed character in the running app | 11.9 ms (Debug, load 425-538) | **not measured** | needs the GUI night run |
Not verified: that the 11.9 ms drops, and by how much. The profile put the two causes at about 13% each (inclusive samples, overlapping), so most of the cost (SwiftUI view-graph update 36%, toolbar `updateMenuFormRepresentation` 21%, layout 18%) is still there: the toolbar still re-evaluates `NoteActionsToolbarMenu.body` and builds the entries per key, now without the database. Building the entries only when the menu opens would need an `NSMenu`-delegate based menu instead of the SwiftUI `Menu`; not done, as it changes how the toolbar item is built.

## Remaining next steps
1. Re-run the night measurement (Debug and optimized build, same 450-character burst) on this branch and fill in the "after" row above. Done when per-character main-thread CPU is compared with 11.9 ms.
2. If the toolbar still dominates, stop `NoteActionsToolbarMenu.body` from re-evaluating per `model.items` change (menu built on open through an `NSMenu` delegate).
3. The earlier idea of logging bridge round-trip times stays optional; the profile shows the bridge is not where the time goes.
