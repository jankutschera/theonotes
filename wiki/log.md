# Wiki log

One line per change, newest last: `- date | added, changed or tidied | page | what | source`. Never rewrite old lines.

- 2026-12-26 | added | architecture.md | first version | `docs/ARCHITECTURE.md`, `docs/roadmap/`, code at 051160e2
- 2026-12-26 | added | decisions.md | first version | `docs/`, `CONTRIBUTING.md`, commit messages up to 051160e2
- 2026-12-26 | added | bugs-and-fixes.md | first version, with open issues and stale docs | `docs/investigations/2026-12-21-typing-lag.md`, fix commits up to 051160e2
- 2026-12-26 | changed | bugs-and-fixes.md | `test-all.sh` missing-test entry, open issue and stale docs closed; AGENTS.md and on-device-ai.md corrected | `scripts/oss/manifest.json`, `scripts/test-all.sh`, `SemanticIndex.swift`, `.github/workflows/ci.yml`
- 2026-12-26 | changed | architecture.md | private-server sync condition corrected (build setting, not a config file); added what syncs and what stays per device; checked against 62e8f8ea | `ReleaseFeatures.swift`, `project.yml`, `SyncCaptureSchemaV2.swift`
- 2026-12-26 | changed | bugs-and-fixes.md | newest-first order; folder sync faults M1 and M2; sketch check; stale docs corrected; running advice moved out | PR 46 comments, PR 43, `FolderSyncSafetyTests.swift`
- 2026-12-26 | changed | decisions.md | 1.4 feature decisions; one Mac per folder | PR 44, 45, 49, 50, `FolderSync.swift`
- 2026-12-26 | added | testing.md | running tests, test library safety, flaky tests | `AppPaths.swift`, `scripts/test-all.sh`, PR 58
- 2026-12-26 | added | releasing.md | Mac and iOS release path, proof, traps | `scripts/release-mac.sh`, `scripts/release-ios.sh`, PR 35
- 2026-12-26 | added | conventions.md | new MCP tool checklist, guarded wording, unpublished documents, DESIGN.md | PR 48, 50, 58, `scripts/copy-guard.py`, `scripts/name-guard.py`
- 2026-12-26 | changed | index.md | six pages, questions each answers | all pages above
- 2026-12-26 | changed | docs/ARCHITECTURE.md, docs/roadmap/obsidian-folder-sync.md | private-server sentence and folder sync status corrected | `ReleaseFeatures.swift`, PR 46
- 2026-12-26 | changed | architecture.md, testing.md, releasing.md, bugs-and-fixes.md | sync migration scope, per-device wording, library warning for Release builds and the command line, test-all cannot pass, proof and pointers | `AppPaths.swift`, `AppIdentity.swift`, `SyncCaptureSchemaV2.swift`, PR 62 review
- 2026-12-26 | changed | architecture.md | all copies of the settings allowlist named, not only the capture triggers | `Packages/TheoNotesCore/Sources/TheoNotesCore/Sync/SyncPayload.swift`, `Packages/TheoNotesCore/Sources/TheoNotesCore/Sync/SyncQueue.swift`, `Packages/TheoNotesCore/Sources/TheoNotesCore/CloudSync/CloudFirstRun.swift`, `LibraryBackup.swift`, PR 62 review
- 2026-12-26 | changed | testing.md, architecture.md | `--data-dir` stops iCloud and private-server sync, not folder sync | `Apps/TheoNotesMac/Sources/TheoNotesApp.swift`, `FolderSyncController.swift`, PR 62 review
- 2026-12-26 | changed | bugs-and-fixes.md, testing.md | blob verification memory bug (PR 63); test-all state and `xcodebuild test` host facts; memory issue closed | `Packages/TheoNotesCore/Sources/TheoNotesCore/Sync/SyncAttachments.swift`, `ReadLoopMemoryTests.swift`, `TheoNotesApp.swift`
- 2026-12-26 | changed | releasing.md | upload of the Claude extension; tag the build commit when main moved | release 1.4.0, PR 61, tag `v1.4.0`
- 2026-12-26 | added | architecture.md, decisions.md, testing.md | AI access core: keys, reconcile, transport, inbox; migrations v22, v23 | PR 65, `docs/ai-access-protocol.md`
- 2026-12-26 | changed | testing.md | contract test of the transport against a real deployment (env-gated); time fields are Unix seconds; key change retries on `inbox_not_empty` | PR 65, `Packages/TheoNotesCore/Tests/TheoNotesCoreTests/AIAccessContractTests.swift`
- 2026-12-26 | changed | architecture.md, decisions.md, testing.md | AI access screens, approval link and build switch (hidden until launch) | PR for Task 12, `Packages/TheoNotesCore/Sources/TheoNotesCore/AIAccess/AIAccessSettingsModel.swift`
- 2026-12-26 | changed | decisions.md, testing.md | inbox apply: note change and applied marker in one transaction; contract test ran the whole path on a test deployment | `Packages/TheoNotesCore/Sources/TheoNotesCore/AIAccess/AIAccessInbox.swift`
- 2026-12-26 | changed | architecture.md, decisions.md, testing.md | AI access scheduler: triggers, pull gate, no run without subscription | PR for Task 13, `Packages/TheoNotesCore/Sources/TheoNotesCore/AIAccess/AIAccessScheduler.swift`
- 2026-12-26 | changed | architecture.md, decisions.md, testing.md | AI access screens are Mac only; guard proves no other target compiles them | `scripts/check-no-ai-access-outside-mac.py`
- 2026-12-26 | changed | architecture.md, testing.md | subscription key calls (`redeem`, `subscription`), strict ISO date decoding, contract test step | `Packages/TheoNotesCore/Sources/TheoNotesCore/AIAccess/AIAccessHTTPTransport.swift`, `docs/ai-access-protocol.md`
- 2026-12-26 | changed | architecture.md, decisions.md, testing.md | AI access: multi-word tags, own key without iCloud sync, subscription key field and states, epoch reload, window close cancels | PR 68, `AIAccessSettingsModel.swift`, `AIAccessSecrets.swift`
- 2026-12-26 | changed | architecture.md | settings actions use the iCloud gate; save watcher sees lock, trash, delete and CLI writes | PR 68 Codex round 1, `AIAccessScheduler.swift`
- 2026-12-27 | changed | architecture.md, testing.md | real-app test against the staging service: connections list refreshes on activation and after finish; Allow label no longer wraps; one flaky hang noted | PR 68, `AIAccessSettingsModel.swift`, `AIAccessViews.swift`
- 2026-12-27 | changed | architecture.md | Codex round 2: a save during a save-triggered run gets its own run; a key change keeps the scope another device saved; a skipped run (key changed elsewhere) reloads the epoch | PR 68, `AIAccessScheduler.swift`, `AIAccessSettingsModel.swift`
- 2026-12-27 | changed | architecture.md, decisions.md, testing.md, crypto-labels.md | round 3 of review: stored key bound only by a button, own key only on first opening of the settings and not with AI access off, watcher only while on, single finish, no retry after another device turned it off, measured 10k notes | PR 68, `AIAccessKeySource`, `AIAccessHost`, `AIAccessSettingsModel`
- 2026-12-27 | changed | architecture.md | Codex round 3: a key change that failed while rewriting the scope is finished on the next refresh | PR 68, `AIAccessSettingsModel.swift`
- 2026-12-27 | changed | architecture.md | Codex round 3: an approval answer for a cancelled or replaced request is dropped | PR 68, `AIAccessSettingsModel.swift`
- 2026-12-27 | changed | architecture.md | Codex round 3: a scope draft keeps the version it was made on across an epoch reload, so another device's scope shows as a conflict | PR 68, `AIAccessSettingsModel.swift`
- 2026-12-27 | changed | architecture.md, decisions.md | AI access follow-up: sync gate follows the sync switch (or uploads on, for older libraries), removal-only run when no pull comes, one pending run after a Save Choice wait, key source waits for the sync key | `AIAccessScheduler.swift`, `AIAccessReconciler.swift`, `AIAccessSettingsModel.swift`, `AIAccessSecrets.swift`
- 2026-12-27 | changed | conventions.md | empty states use ContentUnavailableView on both platforms; ui-ux-pro-max verdict; how to render Mac panes offscreen | `EditorPane.swift`, `NoteListView.swift`, `LibrarySnapshotTests.swift`, docs/reports/2026-12-26-ui-ux-pro-max-review.md
- 2026-12-27 | changed | testing.md | AI access screens checked for screen readers through the live accessibility tree; warnings announced, Escape, key field name, code label, warning contrast | `AIAccessViews.swift`, `AIAccessScreensTests.swift`
- 2026-12-27 | changed | decisions.md | iPhone and iPad rating prompt: when it may ask, what is stored, what never counts | `RatingPromptPolicy.swift`, `MobileRatingPrompt.swift`, `MobileLibraryView.swift`
<<<<<<< HEAD
- 2026-12-28 | changed | bugs-and-fixes.md | a search without an exact match shows the empty message and no related notes; empty message hidden while a search runs or other rows are in the list | PR 75, `SemanticService.swift`, `MobileLibraryView.swift`, `NoteListView.swift`
||||||| a748f07f
=======
- 2026-12-28 | changed | bugs-and-fixes.md, testing.md | Settings window now wide enough for every tab (iCloud, Privacy, Advanced were greyed out in the » menu in 1.4.0); version 1.4.1 (14) | PR 74, `SettingsView.swift`, `scripts/check-settings-tabs.sh`
>>>>>>> origin/main
