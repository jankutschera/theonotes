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

## Open issues

- `scripts/test-all.sh` calls `test_stage2_rename.py` in `scripts/tests`, which is not in this repository, so the script stops there. Run the remaining lines one by one.
- `scripts/oss/scan.py` reports the `.git` pointer file when run inside a git worktree. Scan a `git archive` copy instead.
- Review findings that were put off: [codex-backlog.md](../docs/roadmap/codex-backlog.md).

## Stale docs

- `AGENTS.md` says `scripts/oss/scan.py` runs on every pull request. It is a step of `.github/workflows/ci.yml`, which since PR 40 runs only on releases and by hand. Run it locally.
- `docs/roadmap/on-device-ai.md` says 1.4 is in progress with two pull requests to come; both are merged (PR 47, PR 49). It also describes a content hash per note, while `SemanticIndex.swift` stores a stamp of revision and modified time.
