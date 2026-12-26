# Bugs and fixes

Check here before debugging: the cause may be known. Each entry gives symptom, cause, fix and test. Newest first.

## Typing lag in the Mac editor (1688b117, PR 57)

- **Symptom:** typed characters kept appearing for many seconds after fast input.
- **Cause:** two together. The Mac was overloaded (load average 425 to 538 in the test run), and the app used about 11.9 ms of main-thread time per character (Debug build). The editor itself needs under 1 ms. Two avoidable parts: the note actions menu read the database twice on every rebuild, and each rebuild made `CopyAsMenuPlacement` scan the whole main menu.
- **Fix:** `LibraryModel.noteActionFacts` answers from the scope and a cache; `CopyAsMenuPlacement` reacts only to main-menu submenus.
- **Tests:** `typingDoesNotReadTheDatabaseForTheNoteActions` (80 reads before, 0 after), `menusOutsideTheMainMenuDoNotRescanIt`.
- **Still open:** the time per character after the fix was not measured, and most of the SwiftUI toolbar cost remains.
- **Source:** [the investigation](../docs/investigations/2026-12-21-typing-lag.md). Its first sections predate the test run; where they differ, "Verdict", "Night run, 2026-12-24" and "Fix" are current.

## Notes written by the command line or MCP missing from related search (fa0dcf4e, PR 52)

- **Cause:** `SemanticService` observed only its own database connection, so other processes' writes were indexed at the next launch.
- **Fix:** it also listens to `ChangeNotifier`.
- **Test:** `serviceIndexesANoteAnotherConnectionWritesWithoutARestart`.
- **Pattern:** the cache added for the typing lag had to handle the same case (`copyWikiLinkFollowsAnotherProcessesWrites`). Test every new cache with a write from a second connection.

## "Related by meaning" never showed anything (b432259b, PR 51)

- **Cause:** the similarity floor was 0.45, but Apple's embedding scores clearly related short notes at 0.2 to 0.35 and unrelated ones near 0.1. Only the made-up test embedder passed the floor.
- **Fix:** `SemanticIndex.defaultFloor` is 0.2.
- **Test:** `SemanticRealEmbedderTests` runs the real model.
- **Pattern:** check a threshold against the real model, not only a stand-in.

## `Package.resolved` changed on every build (ced435d0, PR 53)

- **Cause:** a stale Sparkle pin in `Packages/TheoNotesCore/Package.resolved`; the package does not depend on Sparkle.
- **Fix:** the file is committed as `swift package resolve` writes it.

## Sketches took a full page of empty space (ce1a9c74, PR 43)

- **Cause:** a sketch is stored as a picture of the whole canvas, and the editor and exports used it as is.
- **Fix:** `trimSketch` in the editor and `SketchTrim` in the package crop to the ink. TextBundle and Markdown exports keep the original.
- **Tests:** `SketchTrimTests`, `web/editor/test/attachments.test.ts`. The result in the running app, PDF and print was not checked in that pull request.

## Release script stopped at the bundle check (f125c2d7, PR 35)

- **Cause:** new files in the app bundle were missing from `scripts/acknowledgements-config.json`. CI never builds the signed bundle, so only a real release run shows this.
- **Pattern:** when a change adds files to the app bundle, update that file too.

## Tests that failed only on CI

- **Blocked thread pool (c2f904a0, PR 2):** a test waited on a semaphore inside `Task.detached` and starved the shared pool on a small runner. Use a plain `Thread` for work that blocks.
- **Text recognition (55575b75):** Vision fails on GitHub's macOS virtual machines, so those tests are skipped where a probe image cannot be read.

## Checking a large blob held it all in memory

- **Symptom:** `testPerfPeakMemoryGrowthStaysUnder64MBForTheLargestBlob` failed in the perf pass every time: the process footprint grew by 255 MiB for the largest blob (251 MiB) against a limit of 64 MiB.
- **Cause:** a real bug, not the measurement. `SyncBlobLocation.verified` in `Packages/TheoNotesCore/Sources/TheoNotesCore/Sync/SyncAttachments.swift` read the file in 64 KiB chunks without an `autoreleasepool`. On a Swift concurrency thread nothing drains the pool, so every chunk stayed alive until the upload step ended. Evidence: footprint prints showed 20 MiB at the start, 272 MiB right after `verified`, and no growth in the part uploads that follow (those loops in `CloudBlobCache.swift` already use a pool per chunk). The same pattern was in `SyncAttachmentPreparer.hashFile` and in the fingerprint loop of `SyncMaterializer+Attachments.swift`.
- **Fix:** one `autoreleasepool` per chunk in those three loops.
- **Tests:** `ReadLoopMemoryTests` (128 MiB file, limit 48 MiB; perf pass only, because the footprint is process-wide): red before (124 MiB growth for `verified` and for `hashFile`), green after. The perf test passes again (2.8 s).
- **History:** the repository has one commit, so there is no earlier pass to compare. The perf test was never green in the public history.
- **Pattern:** a loop that reads a file in chunks on a concurrency thread needs a pool per chunk.

## `scripts/test-all.sh` stopped at a missing test

- **Symptom:** the script died on the stage 2 rename test (`test_stage2_rename.py` in `scripts/tests`), a file that is not in this repository.
- **Cause:** on purpose, not by accident. The test belongs to the private one-time rename (the `stage2-rename.py` script, also private); `scripts/oss/manifest.json` excludes both from the public export, and `scripts/name-guard.py` lists them as its own files. The call stayed in `test-all.sh`. The name check itself is still covered by `test_name_guard.py` and `name-guard.py --check`, which remain in the script. Every other file the script calls exists.
- **Fix:** the call is removed.
- **Running it:** `xcodebuild test` starts the app as the test host, so it can open a window and take focus; the test host opens no window and no library under test (`isRunningUnitTests` in `TheoNotesApp.swift`, and `AppPaths` refuses the real library in a test run). It ran green on 2026-12-26 except `InfoPanelModelTests.testBacklinksAreReadInTheBackgroundOncePerChange`, which waits on a 3 s wall clock and passed alone. Under heavy load (load average above 300) a few timing tests fail or time out on a cold start: `web/editor/test/export-render.test.ts` (500k-character budget), `web/editor/test/tables.test.ts` once, and nine e2e specs with 35 s timeouts. They pass on a quiet machine or when rerun alone. If port 5174 is taken by another worktree, set the port variable that `web/editor/playwright.config.ts` documents.

## Open issues

- `scripts/oss/scan.py` reports the `.git` pointer file when run inside a git worktree. Scan a `git archive` copy instead.
- Review findings that were put off: [codex-backlog.md](../docs/roadmap/codex-backlog.md).

## Stale docs

None known. The two stale statements found on 2026-12-26 (the `scan.py` sentence in `AGENTS.md`, and the status and content hash in `docs/roadmap/on-device-ai.md`) are corrected.
