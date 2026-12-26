# Testing

How to run the checks, how tests are kept away from a real library, and which tests are known to be unreliable. Bugs found by tests: [bugs-and-fixes.md](bugs-and-fixes.md).

## Running them

- `scripts/test-all.sh` runs Swift tests, guards, editor unit and browser tests, the identity checks and `xcodebuild test`. It is long; CI runs only on releases and by hand ([decisions.md](decisions.md)), so run it locally before a pull request. Docs-only changes need only the guards below.
- `xcodebuild test` starts the app as the test host, so it can open a window and take focus. Run it only on a machine you are not using.
- Under heavy load (load average above 300) a few timing tests fail or time out on a cold start: `web/editor/test/export-render.test.ts` (500k-character budget), `web/editor/test/tables.test.ts` once, and nine e2e specs with 35 s timeouts. They pass on a quiet machine or when rerun alone (2026-12-26 run, `scripts/test-all.sh`).
- If port 5174 is taken by another worktree, set the port variable that `web/editor/playwright.config.ts` documents.
- Guards for a docs change: `python3 -I scripts/check-doc-paths.py wiki/*.md`, `scripts/name-guard.py --check`, `scripts/copy-guard.py`, `scripts/licence-headers.py --check`, and `scripts/oss/scan.py` on a `git archive` copy (inside a worktree it reports the `.git` pointer file).

## Tests never touch a real library

`Packages/TheoNotesCore/Sources/TheoNotesCore/AppPaths.swift` refuses two things before it looks at, moves or creates anything:

- A test run (XCTest or Swift Testing) that asks for the real library, production or dev, by default or by `--data-dir`: `DataDirectoryError.testMayNotUseRealLibrary`.
- A dev build ("Theo Notes Dev", the Debug configuration) that asks for the production library, by default or by override: `devBuildMayNotUseProductionLibrary`. Tests: `AppPathsTestGuardTests`, `AppPathsDevIdentityTests`.

For a check by hand, build Debug (`scripts/build.sh`) and start it, or the `theonotes` command line, with `--data-dir <temporary folder>` or `THEONOTES_DATA_DIR`. A library opened this way is local only and never syncs (`LibraryLaunch`, `syncPolicy: .localOnly`). Never test against an installed Theo Notes.

## Known unreliable tests

- **Quick Open focus timeout.** In the PR 58 run the default Mac suite had one Quick Open focus timeout that passed when the Quick Open suite ran alone (PR 58, "Local verification"). The pull request does not name the test. The only Quick Open test that polls for focus (up to 10 s) is `QuickOpenPanelTests.theFieldTakesFocus` (`Apps/TheoNotesMac/Tests/QuickOpenPanelTests.swift`): probably that one, not confirmed.
- **Memory growth of the largest blob** fails on every run: see "Open issues" in [bugs-and-fixes.md](bugs-and-fixes.md).
- **Opt-in accessibility audit:** with the audit variable on, `AcknowledgementsWindowTests` and `AppLockAccessibilityTests` received empty accessibility trees, also on main at `1688b117`; those two surfaces are unverified (PR 58).
