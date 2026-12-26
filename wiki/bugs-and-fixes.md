# Bugs and fixes

Check here before debugging: the cause may be known. Each entry gives symptom, cause, fix and test. Newest first (by commit date). How to run the tests: [testing.md](testing.md).

## `scripts/test-all.sh` stopped at a missing test (62e8f8ea, PR 60)

- **Symptom:** the script died on the stage 2 rename test (`test_stage2_rename.py` in `scripts/tests`), a file that is not in this repository.
- **Cause:** on purpose, not by accident. The test belongs to the private one-time rename (the `stage2-rename.py` script, also private); `scripts/oss/manifest.json` excludes both from the public export, and `scripts/name-guard.py` lists them as its own files. The call stayed in `test-all.sh`. The name check itself is still covered by `test_name_guard.py` and `name-guard.py --check`. Every other file the script calls exists.
- **Fix:** the call is removed. How to run the script: [testing.md](testing.md).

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

## Folder sync could lose notes (b315e521, PR 46, found before the merge)

A second reviewer found two serious faults in the first version. Both read "could not read" as "deleted" or "emptied". Pattern: **missing or empty input is not a delete.**

- **M1, an unreadable folder counted as deleted.** The scan had no error handler, so a folder it could not list (`chmod 000`, or a vault root the process has no access to) yielded no files, and every known file under it became "gone": its note went to the trash. The guard text even said "Run again with --yes". **Rule:** a path that cannot be read is unavailable, never missing. Every known file below an unlistable folder is left alone with a warning; a folder root that cannot be listed stops the run (`FolderSyncError.folderUnreadable`). **Test:** `anUnreadablePathIsNeverADelete` (9 permission cases, with and without allowing large changes).
- **M2, an emptied or half-written file emptied its note.** A known file that read as empty (0 bytes, blank lines, or only its id block) counted as "changed" and set the note text to nothing, which iCloud sync would then send to every device. **Rule:** a blank file never touches the note, and a file younger than 2 seconds, or changing while read, waits for a later run (`deferred` in the report). **Tests:** `anEmptiedFileNeverEmptiesItsNote`, `aFileBeingWrittenWaits`. Known limit: a partial file left untouched for the settle time is taken as the person's edit; the note's earlier text stays in its history.
- **One Mac per folder:** a second library on the folder is refused (`otherOwner`, hidden `.theo-sync.json`), also on a dry run; test `oneLibraryPerFolder`.
- Also fixed in that PR: a rename onto a freed name kept the wrong identity (the id in the file decides, `aRenameOntoAFreedNameKeepsTheNote`); state is kept per folder (`switchingFoldersAndBackKeepsEachFoldersState`); a confirmation covers only what was shown (`aConfirmationCoversOnlyWhatWasShown`); a file dated in the future never held a run back (`aSkewedFileDateNeverHoldsAFileBack`).
- **Source:** the review and the author's reply in the comments of pull request 46; rules in [obsidian-folder-sync.md](../docs/roadmap/obsidian-folder-sync.md); tests in `Packages/TheoNotesCore/Tests/TheoNotesCoreTests/FolderSyncSafetyTests.swift` and `FolderSyncTests.swift`.
- **Not verified in that PR:** the live file-event filter, online-only (iCloud, Dropbox) files, two real Macs, the screen.

## Sketches took a full page of empty space (ce1a9c74, PR 43)

- **Cause:** a sketch is stored as a picture of the whole canvas, and the editor and exports used it as is.
- **Fix:** `trimSketch` in the editor and `SketchTrim` in the package crop to the ink. TextBundle and Markdown exports keep the original.
- **Tests:** `SketchTrimTests`, `web/editor/test/attachments.test.ts`. The pull request itself did not check the running app. The maintainers checked it on 2026-12-13 with a test library: iPhone and iPad simulators with drawn strokes, and the Mac note window and PDF export. The Mac case used a prepared sketch, not one drawn by hand. Print was not checked. (The 2026-12-13 check has no public record; it was reported to the wiki's author.)

## Release script stopped at the bundle check (f125c2d7, PR 35)

- **Cause:** new files in the app bundle were missing from `scripts/acknowledgements-config.json`. CI never builds the signed bundle, so only a real release run shows this.
- **Pattern:** when a change adds files to the app bundle, update that file too.

## Tests that failed only on CI

- **Blocked thread pool (c2f904a0, PR 2):** a test waited on a semaphore inside `Task.detached` and starved the shared pool on a small runner. Use a plain `Thread` for work that blocks.
- **Text recognition (55575b75):** Vision fails on GitHub's macOS virtual machines, so those tests are skipped where a probe image cannot be read.

## Open issues

- `testPerfPeakMemoryGrowthStaysUnder64MBForTheLargestBlob` (`CloudKitBlobTransferTests.swift`) fails every time in the perf pass of `scripts/test-all.sh`: peak footprint grew by 255 MiB against a 64 MiB limit (seen 2026-12-26 on 859b0028 plus this fix, twice, also when run alone). Not investigated.
- `scripts/oss/scan.py` reports the `.git` pointer file when run inside a git worktree. Scan a `git archive` copy instead.
- Review findings that were put off: [codex-backlog.md](../docs/roadmap/codex-backlog.md).

## Stale docs

None known. Corrected on 2026-12-26: the `scan.py` sentence in `AGENTS.md`, the status and content hash in `docs/roadmap/on-device-ai.md`, the status line of `docs/roadmap/obsidian-folder-sync.md` (it still said "design for review" after PR 46 was merged), and the private-server sentence in `docs/ARCHITECTURE.md`.
