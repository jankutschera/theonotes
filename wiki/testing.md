# Testing

How to run the checks, how tests are kept away from a real library, and which tests are known to be unreliable. Bugs found by tests: [bugs-and-fixes.md](bugs-and-fixes.md).

## Running them

- `scripts/test-all.sh` runs Swift tests, guards, editor unit and browser tests, the identity checks and `xcodebuild test`. It is long; CI runs only on releases and by hand ([decisions.md](decisions.md)), so run it locally before a pull request. Docs-only changes need only the guards below.
- `xcodebuild test` starts the app as the test host, but under a test it opens no window and no library: `isRunningUnitTests` in `Apps/TheoNotesMac/Sources/TheoNotesApp.swift` skips the startup in `AppDelegate`, the main window is suppressed, the Debug build is the dev identity, and `AppPaths` refuses the real library in a test run (next sections). 2026-12-26 run (PR 63): 1633 tests, one failure under load, `InfoPanelModelTests.testBacklinksAreReadInTheBackgroundOncePerChange`, which waits on a 3 s wall clock and passed alone (22 of 22).
- Under heavy load (load average above 300) a few timing tests fail or time out on a cold start: `web/editor/test/export-render.test.ts` (500k-character budget), `web/editor/test/tables.test.ts` once, and nine e2e specs with 35 s timeouts. They pass on a quiet machine or when rerun alone (2026-12-26 run, `scripts/test-all.sh`).
- If port 5174 is taken by another worktree, set the port variable that `web/editor/playwright.config.ts` documents.
- Guards for a docs change: `python3 -I scripts/check-doc-paths.py wiki/*.md`, `scripts/name-guard.py --check`, `scripts/copy-guard.py`, `scripts/licence-headers.py --check`, and `scripts/oss/scan.py` on a `git archive` copy (inside a worktree it reports the `.git` pointer file).

## Warning: only tests and the dev build are guarded

Which library opens without `--data-dir` depends on the build's identity, which comes from its bundle id (`AppIdentity.swift`):

- A **Debug** app ("Theo Notes Dev") opens its own library folder `Theo Notes Dev`, never the real one.
- A **Production or Release** build started by hand (by double click, `open`, or its executable) **opens the real library** `Theo Notes`, and may sync it. Nothing refuses it: the guards below cover only a test run and a dev build. Never start one for a check; use a Debug build with a temporary folder.
- The **`theonotes` command line** and the MCP server have no bundle id, so they count as production: without `--data-dir` or `THEONOTES_DATA_DIR` they open the real library, whichever app they were built from. Only a test run refuses it (`AutomationLibrary.swift` calls `AppPaths.resolve`). Always pass the data directory.
- Pointing `--data-dir` at the real library is refused for every identity (`isTheRealLibrary`).

## Tests never touch a real library

`Packages/TheoNotesCore/Sources/TheoNotesCore/AppPaths.swift` refuses two things before it looks at, moves or creates anything:

- A test run (XCTest or Swift Testing) that asks for the real library, production or dev, by default or by `--data-dir`: `DataDirectoryError.testMayNotUseRealLibrary`.
- A dev build ("Theo Notes Dev", the Debug configuration) that asks for the production library, by default or by override: `devBuildMayNotUseProductionLibrary`. Tests: `AppPathsTestGuardTests`, `AppPathsDevIdentityTests`.

For a check by hand, build Debug (`scripts/build.sh`) and start it, or the `theonotes` command line, with `--data-dir <temporary folder>` or `THEONOTES_DATA_DIR`. A library opened this way gets `syncPolicy: .localOnly` (`LibraryLaunch`), which stops iCloud and private-server sync. It does **not** stop folder sync: the Mac app starts it unconditionally (`app?.environment.folderSync.start()` in `Apps/TheoNotesMac/Sources/TheoNotesApp.swift`) and it reads its settings from the library's `FolderSync` folder. So never use a copy of a real library that has folder sync turned on, or delete its `FolderSync` folder first; a fresh temporary folder is safe. Never test against an installed Theo Notes.

## State of `scripts/test-all.sh`

Since PR 63 the perf memory test for the largest blob passes (the cause was a real memory bug, see [bugs-and-fixes.md](bugs-and-fixes.md)), and on 2026-12-26 every step of the script passed, on its own or on rerun, apart from the load-sensitive tests named on this page and the four gates below. Four timing gates of the perf pass failed at a load average of 500 to 900 and have **not** been confirmed on a quiet machine: `testPerfSearchOn10kNotes`, `testPerfListAllFieldsJSON10k`, `testPerfOutlineJSON500KB` and `testPerfSearchInJSON500KB`. Until they pass on a quiet Mac, treat a failure of exactly these four under load as unverified, not as a regression, and a pass as the only proof.

## Known unreliable tests

- **Quick Open focus timeout.** In the PR 58 run the default Mac suite had one Quick Open focus timeout that passed when the Quick Open suite ran alone (PR 58, "Local verification"). The pull request does not name the test. The only Quick Open test that polls for focus (up to 10 s) is `QuickOpenPanelTests.theFieldTakesFocus` (`Apps/TheoNotesMac/Tests/QuickOpenPanelTests.swift`): probably that one, not confirmed.
- **Opt-in accessibility audit:** with the audit variable on, `AcknowledgementsWindowTests` and `AppLockAccessibilityTests` received empty accessibility trees, also on main at `1688b117`; those two surfaces are unverified (PR 58).

## AI access tests

`swift test --filter AIAccess` runs the key, reconcile, transport and inbox tests in a few seconds once built; they use in-memory libraries, a fake service and a `URLProtocol` stub, never the network. `AIAccessSettingsModelTests` covers the screens' logic (approval, number, key change, hidden state) on a fake clock; `AIAccessSchedulerTests` (fake clock and fake sync gate; they pass repeatedly on an overloaded Mac), `AIAccessHostTests` (Mac app tests) pins the hidden state of a build without the switch. `python3 -I scripts/check-no-ai-access-outside-mac.py` fails when a non-Mac target compiles AI access. `AIAccessSubscriptionTests` covers the subscription states, the pasted key, the daily check and the key source. A whole-filter run hung without CPU use (2026-12-27, run 2 of 20; `sample` showed every thread idle, so a continuation was never resumed). Cause: the test clock moved time before the waiting task had registered its sleep, and `settle()` was only yields; now `settle()` adds a short real sleep and `VirtualClock.advance` first waits for a waiter (`AIAccessSchedulerTests.swift`). After that, 20 of 20 runs of `swift test --filter AIAccess` passed (136 tests each). Measured once on a made-up library of 10,000 notes with All notes, on a Mac at about 0% idle (numbers are inflated): the save watcher's aggregate query 1.6 ms, one run with nothing changed 2.5 s, the first run (10,000 uploads) 21 s; the reconciler is not main-actor. Proposal, not built: skip a foreground run when the watcher's stamp and the scope version are unchanged, or cache per-note versions. The three main-actor suites are `.serialized`: run in parallel with the others they hung without CPU use (lost wake-ups), run alone or serialized they pass in about a second. A debug build reads `THEONOTES_AI_ACCESS_DEVICE_KEY_SUFFIX`: another suffix is another own key, so a second launch with its own library acts as a second Mac of the same person (same synced subscription key, other account). `AIAccessContractTests` runs the real transport against a real test deployment and is skipped unless `AI_ACCESS_CONTRACT_URL` holds its base address (optional `AI_ACCESS_CONTRACT_SEED`, base64 of 32 bytes, names a prepared account when the deployment only serves subscribed accounts); it needs the network and a made-up account that it deletes at the end (it also empties the account first, so a prepared account may hold leftovers); it also reads the subscription state and checks that a made-up key is refused with `invalid_key`. The test waits up to two minutes for a new connection to show in the list (it showed after about 18 seconds until the service read the list from its own table; now at once). `Fixtures/ai-access/vectors-v1.json` is rewritten by `AI_ACCESS_WRITE_VECTORS=1 swift test --filter AIAccessKeysTests`; any other implementation must still pass against the old file. On an overloaded Mac build with `nice -n 15 swift test --jobs 2` and a scratch path outside `/tmp` (a cleaner removed a build folder there mid-build, 2026-12-26).

AI access screens and the screen reader (2026-12-27, `AIAccessViews.swift`): checked by reading the live accessibility tree of the dev build through the Accessibility API (a small Swift script over `AXUIElement`; titles, descriptions, placeholders, roles, enabled state), never with VoiceOver on, so no speech was heard. A hosted offscreen window shows no SwiftUI elements to walk (see `AccessibilityAuditTests`), so `AIAccessScreensTests` pins the behaviour instead: warnings are announced (`AIAccessAnnouncer`), Escape cancels the approval, the code and number are spoken one character at a time. With Orca computer use, `hotkey` needs a modifier; send a single key such as Escape with `press-key`.

## Settings tabs fit the window

`scripts/check-settings-tabs.sh <App.app> <tab count>` opens Settings in a built app (temporary `--data-dir`, Accessibility API) and fails when a tab is missing from the toolbar or lies outside the window. Public build: 9 tabs; Sync build: 10. Reason and numbers: [bugs-and-fixes.md](bugs-and-fixes.md).

- Import From pickers on iPhone and iPad: `ImportPickerUITests` (opt-in, `TEST_RUNNER_BAERCHEN_LOCAL_FILES_IMPORT=1`) opens the Bear and Evernote pickers on a simulator with `ImportSample.bear2bk` and `ImportTravel.enex` copied into Files ▸ On My iPhone (the `group.com.apple.FileProvider.LocalStorage` app group, `File Provider Storage`) and checks the file is enabled and the options step opens. 2026-12-28: both pass on the iPhone simulator (PR 77).
