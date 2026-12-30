# Decisions

Choices that shape the code, with the reason and the source. The project's full decision log is not published ([docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md), "Names you will meet"), so this page holds only what this repository shows. Add a decision here when it is made; do not guess a reason that no source gives.

## Data

| Decision | Why | Source |
|---|---|---|
| The Markdown source is the exact string the user typed | Everything else (titles, tags, links, search) is derived and can be rebuilt | `AGENTS.md`, `docs/ARCHITECTURE.md` |
| Some stored names keep the old working title | Renaming them breaks existing libraries, backups, links or Shortcuts | `docs/ARCHITECTURE.md`, `scripts/name-guard.json` |
| Twelve crypto labels are frozen | They are inputs to encrypted data; two of them would fail silently and create duplicates | `docs/crypto-labels.md` |
| The semantic index is its own file, outside backups, exports and sync | It is a rebuildable cache, so it needs no schema change or migration | `docs/roadmap/on-device-ai.md` |
| Sketches are trimmed only for display and in exports | The stored picture stays whole, so it can be edited again | ce1a9c74 (PR 43) |
| A daily note is found by its title, without a new column | No schema change; the cost is that a renamed daily note is created again | 5e58ab9e (PR 48) |

## Features after 1.3.0

| Decision | Why | Source |
|---|---|---|
| Title suggestions: only for a note with no title (first body line blank or markup only) and at least 30 words, only where Apple's on-device model is available and On-Device Intelligence is on, and the text must rest 2 s first. Otherwise no UI at all, so a missing banner is not a bug | Nothing is written before the person taps Use Title; no model, no network | `Packages/TheoNotesCore/Sources/TheoNotesCore/Intelligence/TitleSuggestion.swift` (`minimumWords`, the availability check), PR 49 |
| A saved search is a sidebar button that fills the search field, not a new sidebar scope | No change to the `SidebarScope` switches, sidebar counts or selection; the result is the normal search view. The list is JSON in the `setting` table (`savedSearches`), so no schema change | PR 50 (3afa00fe), `Packages/TheoNotesCore/Sources/TheoNotesCore/Search/SavedSearches.swift` |
| `ToolbarLayout` stores only the deviation from the default control list | A control added in a later version appears at its default place; unknown ids are ignored; the empty layout is today's bar | `Packages/TheoNotesCore/Sources/TheoNotesCore/Store/ToolbarLayout.swift`, PR 44 |
| Copy Wiki Link is disabled when the link would not open exactly that note: untitled, in the Trash, a newer note has the same title, or the title contains `[`, `]` or `|` | `WikiLinkResolver` is the one resolution rule; the builder checks that the link parses back and resolves to this note (`NoteStore.wikiLink(noteId:heading:)`) | PR 45 (d1e63703) |
| iPhone and iPad ask for an App Store rating with Apple's own prompt (`requestReview`) only after a calm moment: edits on at least 4 calendar days on this device, the first at least 7 days back, once per app version and not within 120 days of the last ask. Mac never asks (it ships outside the App Store). A missing prompt is not a bug: Apple decides whether it shows | Only the person's own typing counts (the editor's accepted `changes`; iCloud and imports never reach it). The decision is one pure state (`RatingPromptState`: first day, last day, day count, asked version and date) kept in this device's `UserDefaults` (`ratingPromptState`, covered by the privacy manifest's CA92.1), never synced or sent. The ask is considered when the person leaves an edited note (back to the list, or to another note on iPad), one second later and only if no sheet, error, App Lock, library operation or software keyboard is up and no typing went on during that second. No own question, reward or button. Off in `--ui-testing` launches | `RatingPromptPolicy.swift`, `MobileRatingPrompt.swift`, `MobileLibraryView.offerRatingPrompt`, `RatingPromptPolicyTests`, `MobileRatingPromptTests` |

## Folder sync

The rules are in [obsidian-folder-sync.md](../docs/roadmap/obsidian-folder-sync.md) (b315e521, PR 46). The ones that explain most of the code:

- A bug may cost a duplicate note, never a lost one: nothing is hard-deleted, and when both sides changed, both versions stay.
- Large or suspicious changes wait for a yes.
- Locked notes never leave the database.
- No MCP tool for it: a sync can import many files at once, which should be a deliberate act.
- One Mac (one library) per folder: a hidden `.theo-sync.json` names the owner; another library gets `FolderSyncError.otherOwner` (`Packages/TheoNotesCore/Sources/TheoNotesCore/FolderSync/FolderSync.swift`). Turning sync off removes the marker.
- Missing or empty input is never a delete: see [bugs-and-fixes.md](bugs-and-fixes.md).

## Mac updates

- Sparkle 2 instead of an own installer. Feed and disk image are both signed, and only `Release` builds update themselves (e959f422, PR 9).
- `release-notes/<version>.md` is the one source for a version's notes (`docs/ARCHITECTURE.md`, "Updates of the Mac app").

## AI access from anywhere

- One shared scope per account, not per device, so two devices cannot delete each other's copy. A device that cannot read the scope does nothing. Source: `AIAccessReconciler.swift`, PR 65.
- The key K never reaches the service before the person has typed the number shown in the app into the browser that started the connection; `finish` is the only request that carries it. Source: `docs/ai-access-protocol.md`.
- A note created from an inbox item has an id and dates derived from the item: sync compares whole payloads, so two devices that write the same note with their own clocks would produce a conflict copy. Source: `AIAccessInbox.swift`, `AIAccessInboxTests`.
- The feature ships hidden: a build switch, not a runtime check, decides whether anyone sees it, so a release from main can happen before it goes on sale. The device asks the service for the subscription (`GET /v1/licence`); no payment path exists in the app. Source: `AIAccessAvailability.swift`, `project.yml`, PR for the screens.
- The AI copy is never made from a library that is behind its own sync: with iCloud sync on the run waits for a completed pull (Review Focus of the plan: an old device must not upload an old version over a newer one); with no pull the run only removes notes from the copy, never uploads; after the person switches iCloud sync off the library counts as having no sync (the kept binding does not decide), and the sync key stays in use; with the private-server sync it does nothing, because that pull is not observed. Source: `AIAccessScheduler.swift`, `AIAccessSchedulerTests`.
- The first version is Mac only: no iPhone, iPad or Watch target compiles AI access (no settings, link handling, upload or background task). Shared code stays in the core package. The finished iPhone screens are kept off main on a branch. Source: `scripts/check-no-ai-access-outside-mac.py`.
- The key change waits up to about 150 seconds for notes AI apps wrote; the screen shows progress and Cancel, and cancelling changes nothing. Source: `AIAccessSettingsModel.changeKey`.
- Local tables `ai_copy_known` (v22) and `ai_inbox_applied` (v23) are device-local and not synced. An inbox item's note change and its `ai_inbox_applied` marker commit in one `NoteStore.write` transaction (`AIAccessInbox.applyOne`), so a stop cannot leave a change without its marker; the append reads, merges and writes inside that transaction.

## Import sources on iPhone and iPad

The iOS Library Options ▸ Import From menu lists every source that can work from a file, in the Mac's order and words: Bear, Apple Notes Export, Evernote, Notion, Obsidian Vault, Drafts, Day One. The first four reuse core importers (`FileImporter` for Bear backups, Evernote and Notion; `AppleNotesExportImporter`); nothing new was written. The Mac's **Apple Notes…** (Apple Events) and **Pull from Bear** (`bearcli`) are left out: iOS apps cannot read another app's data or run a command line tool. The Bear entry takes a `.bear2bk` backup or exported TextBundle/TextPack/`.bearnote`/Markdown. Bear and Evernote offer any file in the picker: the app declares neither extension, so a typed filter might grey out the right file (to be confirmed in the simulator); a file type the importer does not read is reported (a Markdown or text file is imported as a note). Source: `MobileImportOptionsSheet.swift`, `MobileLibrary.importNotes`, tests in `MobileWave4IOSTests.swift`.

## Project

| Decision | Why | Source |
|---|---|---|
| CI runs only on releases and when started by hand; the CLA check still runs on pull requests | The GitHub Actions budget is $0, so run `scripts/test-all.sh` locally | f3b18f5c (PR 40), 2469f428 (PR 41) |
| Clean room: only interface facts are taken from other notes apps | Nothing in the app may come from another app itself | `CONTRIBUTING.md`, "Clean-room rules" |
| Outside contributions need a signed CLA | Apple's store terms do not fit third-party code under the GPL alone | `CONTRIBUTING.md`, `CLA.md` |
| Dependencies are pinned exactly and must be compatible with GPL-3.0 | Rule for every new dependency | `AGENTS.md`, `docs/legal/licence-compatibility.md` |
- A tag typed in the sharing field may have several words, so only commas, semicolons and line breaks separate tags; splitting at spaces would have excluded "my" and "private" instead of "my private". Source: `AIAccessSettingsModel.tags(from:)`, `AIAccessReconcilerTests`.
- A Mac without iCloud sync makes its own key when the settings are first opened, never at launch; a device with AI access on stays on its own key when sync is turned on later, until AI access is turned off and on again; with AI access off the sync key wins and an unused own key is removed (otherwise each Mac would end in its own account); while the sync key has not arrived yet with sync on, nothing is returned and the Mac waits, even if an unused own key exists.
- A stored subscription key is bound to an account only by a button: Macs of one person without iCloud sync share the key item but not the account, and an automatic bind would move the subscription back and forth. Source: `AIAccessKeySource`, `docs/crypto-labels.md`.
- A key change on another device (`epoch_mismatch`) makes the screen reload scope and epoch itself and try once more; only a second failure shows a message. Source: `AIAccessSettingsModel.recovering`.

## Starter note 7 has a third text
The bundled note 7 names the Import From entries of iPhone and iPad. v1 and v2 stay frozen (`Resources/starter-v1-*.md`, `starter-v2-*.md`); `CloudStarterBase.shippedPayloads` appends the bundled text by itself, so no third resource set is needed for this change. Note id and stamps are unchanged, and libraries that already hold v2 keep it. Bear is listed after other sources (the Bear rule of `scripts/copy-guard.py`).
- Before the next change of a bundled text, freeze the released texts as `starter-v3-*.md` and add them to `shippedPayloads`; `theFirstShippedStarterTextsAreFrozen` fails until then.
- Known limit: released builds do not know the new text. If such a build changed note 7 before its first sync and syncs after a new build uploaded it, an edit or a trashing ends as two notes (nothing lost) and a permanent deletion comes back. Pinned by `CloudStarterVersionMatrixTests.theLimitWhenAReleasedBuildChangedNoteSevenAndSyncsAfterThisBuild`.

Source: `getting-started-7-import-export-and-back-up.md`, `CloudStarterBase.swift`, `CloudStarterVersionMatrixTests`.
