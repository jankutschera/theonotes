# Bugs and fixes

Check here before debugging: the cause may be known. Each entry gives symptom, cause, fix and test. Newest first (by commit date). How to run the tests: [testing.md](testing.md).

## The related-notes index could still start after its library closed (2026-12-31)

- **Symptom:** an iPhone unit test failed to delete its temporary library; `SemanticIndex.sqlite`, `-wal` and `-shm` were left behind.
- **Cause:** `MobileLibrary` starts the index in an unawaited task when it opens and stopped it in another when it closed, so `closeAfterStopping()` returned while index work could still start or run. The app closes a library that way for a switch to a recovery copy (`TheoNotesIOSApp.swift`).
- **Fix:** `closeAfterStopping()` awaits `SemanticService.shutdown()`, which waits for the running sync and refuses a later `setEnabled(true)`; syncs now run one after another (`SemanticService.swift`, `MobileLibrary.swift`). The Mac app stops the index only when it quits and was not changed.
- **Test:** `SemanticIndexTests.aShutDownServiceStaysOffAndKeepsItsIndexFile`, `shutdownWaitsForASyncThatAnEarlierStopCancelled` (`stop()` keeps its cancelled tasks so that a later `shutdown()` still waits for them), `MobileExplicitWindowRequestTests`.

## A stopped iCloud coordinator still acted on an account event (2027-01-02)

- **Symptom:** `CloudInterruptionTests.anAccountChangeDuringTheFirstRun…` failed now and then in CI (releases 1.4.1 and 1.4.4, PR 99): after the simulated app restart `launch()` answered `.paused` or `.waitingForICloud` instead of `upToDate`.
- **Cause:** a cancelled event listener still receives an event that was already queued, and `CloudSyncCoordinator.handle` did not look at cancellation. In the test the "killed" coordinator handled the queued "the first account is back" event, lifted the fence with its own fence object and moved the generation under the new coordinator (`staleAccountGeneration`, or the new lift gave up). In the app a killed process handles nothing. The smaller product case: an event in flight while sync was switched off could reopen the fence afterwards (nothing was sent: uploads are off).
- **Fix:** `handle` does nothing once its task is cancelled, also after its first wait; `CloudGenerationFence.lift` throws when its caller was cancelled.
- **Tests:** `anAccountEventStillBeingHandledWhenTheCoordinatorStopsChangesNothing` and `anAccountEventQueuedWhenTheCoordinatorStopsIsDropped` (3 of their 4 cases red before). With a temporary delay of 0, 25 or 40 ms in the handler the old test failed 21 of 60 runs before and 0 of 60 after; without the delay it passed 40 of 40 before.
- **Other account:** nothing was sent to it in the failing runs. The fence lifts only when the account signed in is the one the library is bound to, checked again in the same database transaction (`liftAndRehome`).
- **Seen in the broken setup only:** with two live coordinators, sends could stay marked `sending` and the state said up to date with notes unsent until the next launch (`interruptSending` runs only then). The owner lock allows one coordinator per library.

## One file iCloud could not hand over kept a new device out of the sync (2026-12-31)

- **Symptom:** the first sync stayed on "Still waiting for some items from iCloud". All other notes arrived, but nothing written on that device reached the others, and it asked again every 5 seconds without end.
- **Cause:** the gate of the first sync (then `CloudFirstRun.canEnable`) opened only when every fetched version was applied. A note waits for its files (`CloudApplier.downloads`), so one missing or damaged part kept uploads off.
- **Why the gate exists:** a device that sends before it has merged what iCloud holds can send a second copy. A waiting note itself is safe without the gate: `CloudSyncStore.hasPendingRemote` keeps edits and deletions of that note, its attachments and its import references from being sent. Devices with sync already on have always met a missing file this way. What only the gate protects, each found with a failing test or a deliberately broken rule:
  - *Starter notes:* `dropUnpublishedStarters` looked for a note already applied. With every note in iCloud waiting, twelve starter notes were sent. It now also counts waiting notes.
  - *The same note imported on both devices:* `reconcileImport` joins the two only while uploads are off. If the waiting note was imported here too, the gate stays closed until the file is there (the page names the note).
  - *Local files:* `enableUploads` marks every row as to be sent, and a marked file counts as edited when a newer version is applied ("Attachment conflict" note). Notes and files with a waiting version are not marked.
- **Rule** (`CloudWaitingFiles.swift`): after three answers from iCloud without the file, uploads go on if only such notes and what belongs to them wait. An answer is: a part is not there, the file is damaged after a second download, or this device has no room. Network, account and server failures never count.
- **Retries:** 5 s, doubled each time, at most an hour (`CloudUnfetchedFiles`, in memory, so a relaunch asks at once). Sync now asks at once. This also covers devices whose sync has long been on; a damaged file was downloaded twice in every cycle before.
- **On the page:** a card names the notes, and the status says "Up to date, except for 1 note" instead of "Everything is up to date." (`CloudSyncCoordinator.waitingNotes`).
- **Tests:** `CloudFirstSyncMissingFileTests` (missing for good, late, damaged, offline, full account, no room, several files, starters, imports, locked note, relaunch, older copy on the device compared with a run where the file was never away, fields sent are the version 1 fields); `CloudFirstSyncProgressTests` and `MobileCloudFirstSyncProgressTests` for the page.
- **Limits:** the page does not say when the cause is a full device. Fake iCloud only; which error the real service gives for a lost file was not observed (`assetNotAvailable` and `assetFileNotFound` are counted as answers).


## A debug command line could open the real library (2026-12-31)

- **Symptom:** a Claude Desktop extension that ran the command line of a Debug build served the real library. The command line has no bundle id, so it counted as production.
- **Fix:** `AppPaths.resolve` (command line and MCP server only) refuses the real library in a Debug build unless `THEONOTES_ALLOW_REAL_LIBRARY=1` is set. A build made before the fix still opens it: rebuild it or switch the extension off. Test: `AppPathsDebugBuildTests`.
- It could read and write, but not migrate: `AppDatabase.openExisting` never changes the schema.

## An installed app stayed old although an update ran (2026-12-31)

- **Symptom:** the installed app was 1.4.0 although 1.4.2 had run, and its command line answered "The library was written by a newer version of Theo Notes".
- **Cause:** a leftover 1.3.0 Release build in a `build/release` folder was started. Sparkle updates the copy that is running, so it replaced that copy with 1.4.2, which migrated the shared library. The installed app was never touched.
- **Fix:** `release-mac.sh` leaves no copy that opens ([releasing.md](releasing.md), "No copy stays behind"). Other Release builds (`scripts/build.sh --release`) still do. Test: `test_release_scripts.sh`.
- **What an older app does with a newer library:** `DatabaseMigrator.migrate` ignores migrations it does not know, so the Mac app opens the library and writes to it. It now says so in one line at the top of the main window, with a button to check for updates (`AppDatabase.isFromNewerVersion`, `NewerVersionNotice`; only builds with this code, so not 1.4.3 or older). The command line and the MCP server refuse. Tests: `NewerLibraryTests`, `NewerVersionNoticeTests`.
- **iPhone and iPad have no line.** Each device keeps one library in the app's own container, and the App Store never installs an older version over a newer one. Only a TestFlight tester can go back to an earlier build ("Previous Builds"), and would meet the case if the data stays (not tried).

## The first iCloud sync of a new device said "Saving a backup first" all the way through (2026-12-31)

- **Symptom:** on a freshly installed iPad the page showed "Saving a backup first" for more than ten minutes while notes were already arriving.
- **Cause:** the apps' `turnOn()` set one progress text around the whole `CloudSyncCoordinator.enable()`, which covers the backup, the keys, the download and the first upload. The backup itself takes a fraction of a second. The long part was the download, which in 1.4.1 grew with the square of the library size (next entry).
- **Fix:** the coordinator says which step runs (`CloudSyncCoordinator.firstSyncStep` and `firstSyncSteps`): backup, getting notes (with the number arrived so far), waiting for items, sending. Both controllers show that line, also when the sync resumes after a relaunch.
- **Tests:** `CloudFirstSyncStepTests`, `CloudFirstSyncProgressTests` (Mac), `MobileCloudFirstSyncProgressTests` (iPhone and iPad).
- **Timings (fake cloud, debug build, busy machine, no network):** 2,000 notes took 62 s on 1.4.1 and 16 s after PR 87; backup 0.1 s in both.
- **What a new device shows meanwhile:** its twelve starter notes plus what has arrived. The starters are removed when the download has finished (`CloudSyncStore.dropUnpublishedStarters`). Stopping half way keeps what arrived, and the next launch goes on without a second backup.

## Note statistics parsed slowly (2026-12-31)

- **Symptom:** a small harness over the app's parser took 37 s for 20,000 synthetic notes (222 MB), against about 2.5 s for native scanners that do less.
- **Cause:** mostly `NoteStatistics.of`, which the harness used for word counts and which only the Info panel calls (`InfoPanelModel`, `EditorExtrasCommands`, `MobilePanels`); import and folder sync never do. It alone ran 336 billion instructions, `NoteParser.metadata` 57 and `SearchText.fold` 50. Its waste: a Unicode property table lookup for every scalar, `String`s built one scalar at a time (`Chars`, `InlineStripper`), and grapheme breaking to split and count lines.
- **Not a problem:** the import path. `metadata` takes about 0.2 ms per note (4 s for the 20,000) and did not change.
- **Fix:** ASCII and a spelled-out `White_Space` list before the property tables, strings collected as UTF-8 and decoded once, lines split and counted by bytes unless there is a CR or non-ASCII text.
- **Measured** (20,000 notes, instructions retired): statistics 336 to 145 billion, search body 181 to 98, `metadata` 57 to 55, the whole harness 396 to 189 (36.6 s to 17.1 s user time).
- **Tests:** `NoteParserOutputPinTests` pins the output of `metadata`, `searchBody` and `NoteStatistics` for 4,000 seeded notes, checks `Chars.isSpace` against Unicode for every scalar, and has a perf test. Output over the 20,000 notes was identical before and after.

## The selected note row on iPad was hard to read (2026-12-31)

- **Symptom:** on iPad the selected row of the note list had a white title on the teal selection, a near-black preview and date, and a pin mark that could not be seen.
- **Cause:** `MobileNoteRow` draws preview and date in a fixed `Color.primary.opacity(0.65)` (PR 58, `051160e2`), which does not turn light on a selected row as the default text style does, and draws the pin in the tint, which is the selection fill itself. In the default light theme the preview measured about 2.5:1.
- **Fix:** on a selected row (`backgroundProminence == .increased`) title, preview, date and icons use white or black, whichever contrasts more with the theme accent (`MobileNoteRow.selectedTextColor`): the accents of the dark themes are light, so white is wrong there. Search matches get an opaque yellow with black text. Unselected rows are unchanged. The Mac list already uses the system's selection colours (`NoteRow.swift`).
- **Check:** `MobileNoteRowContrastTests` requires at least 4.5:1 for preview and date on the accent of every theme.

## Quick Open sometimes did not put the cursor in its field (2026-12-30)

- **Symptom:** `QuickOpenPanelTests.theFieldTakesFocus` timed out (10 s) twice in full local runs and once on the GitHub runner, and passed alone. Not load alone: the panel was visible, key and the app active, and the text field existed, yet the panel itself was the first responder, so typed letters had nowhere to go.
- **Cause (product):** `QuickOpenController.focusField` asked for focus once at once and once more on the next run-loop turn. SwiftUI puts the field into the panel only after its own layout, which can come later than that turn, and then nothing asked again; `.onAppear { fieldFocused = true }` did not always cover it. A person pressing ⌘O (the only way in) can hit it when the main thread is busy.
- **Reproduced** with a temporary stress test (show, wait up to 3 s, 40 rounds, debug, load 80 to 100): plain 4 failures, main thread blocked 0.3 s right after show 19, app hidden 2. Another window taking key closes the panel by design (every round "failed", not a bug).
- **Fix:** `focusField` asks again after every update of the panel (`NSWindow.didUpdateNotification`) until the field holds focus, and stops when it does or when the panel closes. The test failure message now says what the panel, app and field looked like.
- **Check:** `QuickOpenPanelTests.theFieldTakesFocusWhenTheMainThreadIsBusyRightAfterShow` (12 rounds, 0.3 s busy main thread each): red before (20 s, rounds that never got focus), green after.

## Pulling a large library from iCloud took time quadratic in the number of notes (2026-12-30)

- **Symptom:** the 5,000-note sync test (`CloudKitCiphertextOnlyTests`) took 781 s and 786 s in two perf passes at different load, pull 756 s against push 20 s. Pull time per note grew with library size: 500 notes 6.4 s, 1,000 notes 19.8 s, 2,000 notes 73.5 s (push 1.7, 3.7, 7.2 s, linear). The same body on v1.4.0 at 1,000 notes: pull 25.0 s, so it is not new (the line dates from the first public commit).
- **Cause:** `CloudReconciler.applyOne` built `lockEnvelopeWaiting` with `store.allRemote().contains { … }`, which reads and decodes every stored remote version (`ck_remote`) once for every record applied. A 5 s `sample` of the running pull put 85 % of the samples under that call (`CloudSyncStore.allRemote`, `remoteVersion`, `decode`).
- **Fix:** `CloudSyncStore.hasKeyBundleWaitingForUnlock()` asks the same question with one `SELECT EXISTS` and decodes nothing. Same answer, no change to what is stored or sent.
- **Check:** `CloudSyncStoreTests.onlyAKeyBundleWaitingForUnlockCountsAsALockEnvelopeWaiting` (red before: no such method); the CloudSync suites pass; after the fix the pull of 1,000 notes takes 5.7 s and of 2,000 notes 11.5 s (linear), and the 5,000-note test passes in 102 s in total.

## iCloud sync looked stuck when the note password was forgotten (PR 76)

- **Symptom:** turning on iCloud sync says "Enter your note password to start syncing" and the screen offered no way on.
- **Cause:** `CloudSyncCoordinator.firstRun` asks for the password while the library has a password envelope. The way out already existed (delete the locked notes, empty Trash, reset the password) but the screen did not point to it.
- **Check:** `CloudForgottenPasswordTests` (fake iCloud, two temporary libraries): after that reset a device turns sync on without a password prompt and no plain note of either device is lost. This held when the other device holds its own locked note, when it deleted its locked note for good first, and when the device was bound before. The other device's locked note stays locked there, or lands in its Trash (still locked) when the resetting device had deleted it. The device takes over the other device's password, so the password has to be reset there too if it is lost.
- **Second cause (found with a replay):** a device that had synced before, whose locked note was edited elsewhere since, then deleted that note and its password: it has no password envelope, so the edited locked note waited for unlock forever (`CloudApplier+Notes.swift`). A waiting item keeps `CloudFirstRun.canEnable` (now `CloudFirstRun.waiting`) false, so uploads stayed off and every other note stayed unsynced, and `CloudSyncCoordinator` reported "note password needed" with nothing to enter. Now such an item no longer blocks the first sync while the library has no password and the state is not reported as a password prompt; the locked note stays waiting in iCloud, unchanged and unopened. Test: `CloudForgottenPasswordTests`.
- **Fix:** the "Note password needed" section on Mac and iPhone/iPad gets "Forgot your password?" with two sentences and a link to the existing reset screen (`CloudSyncSettingsView.swift`, `MobileCloudSyncSettings.swift`, strings in `CloudSyncStrings.swift`, `MobileCloudSyncStrings.swift`). No change to encryption or to what is deleted.

## Checking a large blob held it all in memory (PR 63)

- **Symptom:** `testPerfPeakMemoryGrowthStaysUnder64MBForTheLargestBlob` failed in the perf pass every time: the process footprint grew by 255 MiB for the largest blob (251 MiB) against a limit of 64 MiB.
- **Cause:** a real bug, not the measurement. `SyncBlobLocation.verified` in `Packages/TheoNotesCore/Sources/TheoNotesCore/Sync/SyncAttachments.swift` read the file in 64 KiB chunks without an `autoreleasepool`. On a Swift concurrency thread nothing drains the pool, so every chunk stayed alive until the upload step ended. Evidence: footprint prints showed 20 MiB at the start, 272 MiB right after `verified`, and no growth in the part uploads that follow (those loops in `Packages/TheoNotesCore/Sources/TheoNotesCore/CloudSync/CloudBlobCache.swift` already use a pool per chunk). The same pattern was in `SyncAttachmentPreparer.hashFile` and in the fingerprint loop of `SyncMaterializer+Attachments.swift`.
- **Fix:** one `autoreleasepool` per chunk in those three loops.
- **Tests:** `ReadLoopMemoryTests` (128 MiB file, limit 48 MiB; perf pass only, because the footprint is process-wide): red before (124 MiB growth for `verified` and for `hashFile`), green after. The perf test passes again (2.8 s).
- **History:** the test and the unpooled loop both first appear in the initial public commit (`5abfa174`, 2026-11-25) and no later commit touched either, so git history shows no earlier pass. Whether it passed before the history was squashed is not known.
- **Pattern:** a loop that reads a file in chunks on a concurrency thread needs a pool per chunk.
- **Still unconfirmed:** the four timing gates of the perf pass, see [testing.md](testing.md).

## `scripts/test-all.sh` stopped at a missing test (62e8f8ea, PR 60)

- **Symptom:** the script died on the stage 2 rename test (`test_stage2_rename.py` in `scripts/tests`), a file that is not in this repository.
- **Cause:** on purpose, not by accident. The test belongs to the private one-time rename (the `stage2-rename.py` script, also private); `scripts/oss/manifest.json` excludes both from the public export, and `scripts/name-guard.py` lists them as its own files. The call stayed in `test-all.sh`. The name check itself is still covered by `test_name_guard.py` and `name-guard.py --check`. Every other file the script calls exists.
- **Fix:** the call is removed. How to run the script: [testing.md](testing.md).

## `search-in` spent most of its time in one find call per hit (2026-12-29)

- **Symptom.** `testPerfSearchInJSON500KB` (200 ms gate) measured 486 to 803 ms in the debug build. The release command line needed about 270 ms (process included) on the same 500 KB note, still over the gate; `--count` alone took 215 ms.
- **Cause.** `NoteFind.occurrences` called `text.range(of:options:range:)` once per hit; the note has 7,898 hits. A temporary timing in the release build showed the find loop at 600 ms on a loaded Mac, against 20 to 90 ms for parsing the 2,000 headings, under 15 ms for the snippets and under 2 ms for the section lookups. Whether the cost is the per-call bridging of the whole text to `NSString` is the likely reason, not proven separately.
- **Fix.** The text is bridged to `NSString` once and the loop calls `NSString.range(of:options:range:)` (`Packages/TheoNotesCore/Sources/TheoNotesAutomation/Sections/NoteFind.swift`). The output is byte-identical (md5 of the JSON before and after). In release, same moment and load 220 to 340: 516 to 522 ms before, 189 to 250 ms after. Guard: `NoteSectionsTests.manyOccurrencesAfterWideCharactersKeepTheirByteOffsets`; this test also passes on the old code, it guards the UTF-16 to byte mapping.
- **Not a regression.** `list --fields all`, `outline` and `search-in` over their gates in debug at the first public commit `5abfa174` (658, 232, 486 ms) and at `v1.4.0` (805, 326, 804 ms) as well, so those debug gates never fitted this Mac. In a release build `list --fields all --format json` took about 235 ms (gate 500) and `outline` about 86 ms (gate 200). Numbers and how to measure: [testing.md](testing.md).

## Typing lag in the Mac editor (1688b117, PR 57)

- **Symptom:** typed characters kept appearing for many seconds after fast input.
- **Cause:** two together. The Mac was overloaded (load average 425 to 538 in the test run), and the app used about 11.9 ms of main-thread time per character (Debug build). The editor itself needs under 1 ms. Two avoidable parts: the note actions menu read the database twice on every rebuild, and each rebuild made `CopyAsMenuPlacement` scan the whole main menu.
- **Fix:** `LibraryModel.noteActionFacts` answers from the scope and a cache; `CopyAsMenuPlacement` reacts only to main-menu submenus.
- **Tests:** `typingDoesNotReadTheDatabaseForTheNoteActions` (80 reads before, 0 after), `menusOutsideTheMainMenuDoNotRescanIt`.
- **Still open:** the time per character after the fix was not measured, and most of the SwiftUI toolbar cost remains.
- **Source:** [the investigation](../docs/investigations/2026-12-21-typing-lag.md). Its first sections predate the test run; where they differ, "Verdict", "Night run, 2026-12-24" and "Fix" are current.

## A search without a match listed unrelated notes under "No matching notes" (PR 75)

- **Symptom:** on iPhone and iPad (1.4.0) a word found in no note showed weakly related notes from "Related by meaning" with the empty message laid over them, unreadable.
- **Cause:** the iPhone and iPad list showed the empty message when the exact results were empty, while the related section still filled the list (the similarity floor is 0.2, so many words reach some notes). The Mac list merges related notes into its items, so it showed them without any message.
- **Fix:** `SemanticService.relatedItems` returns nothing when no exact match is excluded (`SemanticService.swift`), once for both apps. The command line and MCP server query the index directly and are unchanged. The iPhone and iPad empty message is hidden while a search is pending (`MobileSceneLibraryObservation.isSearchPending`) and while undo or recovery rows sit in the same list (`showsEmptyState` in `MobileLibraryView.swift`). Text: "No notes found", "Try another word, or clear the search."
- **Tests:** `noRelatedNotesWhenTheSearchHasNoExactMatch`, `resultsArePendingWhileASearchRunsSoTheListShowsNoEmptyMessage`.
- **Pattern:** an overlay laid over a list covers every row of that list; show it only when nothing else is in the list.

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

## Settings tabs iCloud, Privacy and Advanced could not be clicked (1.4.0, PR 74)

- **Cause:** `SettingsView` was fixed at 500 points wide. Folder Sync (PR 46) made the public build 9 tabs; only 6 fit, so iCloud, Privacy and Advanced landed in the toolbar's » overflow menu, where macOS shows them greyed out (`menuFormRepresentation.isEnabled == false`, no action). The 1.3.0 public build had 8 tabs at the same width; from the tab widths measured below, Advanced probably already overflowed there (not checked on a 1.3.0 build).
- **Fix:** `SettingsView.width(tabs:)` gives 90 points per tab, at least 500 (810 for the public build, 900 with Sync). A tab is 55 to 75 points wide in the toolbar.
- **Check:** a plain hosted window has no tab toolbar (only the app's `Settings` scene gets one, and unit tests run without a library model), so `scripts/check-settings-tabs.sh <App.app> <tab count>` launches a built app with a temporary `--data-dir`, opens Settings through the menu and reads the toolbar through the Accessibility API. Before the fix at 500: `FAIL: 6 tabs found, 10 expected` (Debug build with Sync). After: `OK: all 10 tabs are visible`. It needs a screen and Accessibility access, so it is not part of `scripts/test-all.sh`; run it when a tab is added.

## Sketches took a full page of empty space (ce1a9c74, PR 43)

- **Cause:** a sketch is stored as a picture of the whole canvas, and the editor and exports used it as is.
- **Fix:** `trimSketch` in the editor and `SketchTrim` in the package crop to the ink. TextBundle and Markdown exports keep the original.
- **Tests:** `SketchTrimTests`, `web/editor/test/attachments.test.ts`. The pull request itself did not check the running app. The maintainers checked it on 2026-12-13 with a test library: iPhone and iPad simulators with drawn strokes, and the Mac note window and PDF export. The Mac case used a prepared sketch, not one drawn by hand. Print was not checked.

## Release script stopped at the bundle check (f125c2d7, PR 35)

- **Cause:** new files in the app bundle were missing from `scripts/acknowledgements-config.json`. CI never builds the signed bundle, so only a real release run shows this.
- **Pattern:** when a change adds files to the app bundle, update that file too.

## Tests that failed only on CI

- **Cleanup lock tests (PR 100, 2027-01-02):** the test itself took `.privacy-cleanup.lock` with one non-waiting attempt right after releasing it. A child spawned by another suite holds a copy of the descriptor until it execs. Test setups now wait like the product does. With two threads spawning children, 500 runs of both tests recorded 177 issues before and 0 after.
- **Blocked thread pool (c2f904a0, PR 2):** a test waited on a semaphore inside `Task.detached` and starved the shared pool on a small runner. Use a plain `Thread` for work that blocks.
- **Text recognition (55575b75):** Vision fails on GitHub's macOS virtual machines, so those tests are skipped where a probe image cannot be read.

- **AI access tests, release runs v1.4.1 and v1.4.2 (2026-12-30):** two failed in "Swift tests" and passed on the author's Mac.
  - `AIAccessSubscriptionTests.everyStateHasItsLine`: the line shows a date in the local calendar day, the fixture instant (9 April, 21:20 UTC) fell on another day in UTC (runner) than in the Mac's zone. Fixture moved to 10:30 UTC (the same day from UTC-10 to UTC+13); passes with `TZ=UTC`, `Pacific/Auckland`, `America/Los_Angeles`. The product is right: a person sees the day in their own zone, and the instant is the same.
  - `AIAccessSaveWatcher` (`AIAccessScheduler.swift`) dropped its first value as "the library as it is now". That value is read on a background queue; a lock, trash or delete made before that read is part of it, so the change was never reported (found with a file-backed `DatabasePool` and a busy queue: old code never reported it, in 30 s). Now the library is read when the watcher is created and only a first value equal to that state is dropped (`aLockMadeBeforeTheWatchersFirstReadIsStillASave`). The fixed 300 ms "has started" sleep in the lock/trash/delete test is gone. The in-memory test library is a `DatabaseQueue`, which never shows this, only a pool does.
  - `CloudInterruptionTests.anAccountChangeDuringTheFirstRunUploadsNothing…` failed in the v1.4.1 run at line 169: a different cause, found on 2027-01-02 (next entry but one).

## Open issues

- `scripts/oss/scan.py` reports the `.git` pointer file when run inside a git worktree. Scan a `git archive` copy instead.
- A signed build started with `--data-dir` would remove the installed app's pending reminders, because both share one notification store (read in `MacNotificationScheduler.sweepAndReadBack`, not tried). How to start one safely: [testing.md](testing.md).
- Review findings that were put off: [codex-backlog.md](../docs/roadmap/codex-backlog.md).

## Stale docs

None known. Corrected on 2026-12-26: the `scan.py` sentence in `AGENTS.md`, the status and content hash in `docs/roadmap/on-device-ai.md`, the status line of `docs/roadmap/obsidian-folder-sync.md` (it still said "design for review" after PR 46 was merged), and the private-server sentence in `docs/ARCHITECTURE.md`.
