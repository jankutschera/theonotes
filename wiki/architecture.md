# Architecture

Read [docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md) first: it lists the targets, app folders and guards. This page adds how the parts work together. Checked against commit 62e8f8ea.

## The parts

- `Packages/TheoNotesCore` holds the logic. Products: `TheoNotesCore` (library), `TheoNotesAutomation` (command line, MCP, URL actions), `TheoNotesVoice` (voice capture) and the executable `theonotes`. Dependencies are GRDB and ZIPFoundation, pinned exactly in `Packages/TheoNotesCore/Package.swift`.
- `Apps/` holds the Mac, iPhone/iPad and Watch apps with their extensions. `project.yml` generates the Xcode project; Sparkle is a dependency there, not in the package.
- `web/editor` is the CodeMirror 6 editor, bundled into the apps and shown in a WKWebView.

## From a keystroke to a stored note

1. The editor sends each transaction as a change set, not the whole note, and waits for an acknowledgement (`web/editor/src/bridge/client.ts`).
2. The message format is declared twice, in `web/editor/src/bridge/protocol.ts` and `Packages/TheoNotesCore/Sources/TheoNotesCore/Bridge/EditorBridgeProtocol.swift`. `Fixtures/bridge` pins both sides. Positions are UTF-16 code units. A format change needs a version bump on both sides.
3. `NoteStore` saves the text exactly as typed. `NoteIndexer` writes title, tags, links, headings and search rows in the same transaction, so they never lag behind the text (`Packages/TheoNotesCore/Sources/TheoNotesCore/Store/NoteIndexer.swift`). Locked notes get no headings, links, previews or statistics.

## Several processes, one library

- The app, the command line tool and the MCP server open the same SQLite file. The command line tool and MCP server use `AppDatabase.openExisting`, which never creates or migrates a library (`Packages/TheoNotesCore/Sources/TheoNotesCore/Store/Database.swift`).
- A GRDB observation sees only writes of its own connection. `ChangeNotifier` posts a Darwin notification for writes by other processes (`Packages/TheoNotesCore/Sources/TheoNotesCore/Store/ChangeNotifier.swift`). Anything that caches or indexes notes on the Mac must listen to both; see the two examples in [bugs-and-fixes.md](bugs-and-fixes.md).
- Requests to open a note or read the selection go to the running app over a Unix socket (`Packages/TheoNotesCore/Sources/TheoNotesAutomation/IPC/AppSocket.swift`).

## Sync

| Path | State | Code |
|---|---|---|
| iCloud | The shipped sync: private CloudKit database through `CKSyncEngine`, note contents encrypted on the device first | `Packages/TheoNotesCore/Sources/TheoNotesCore/CloudSync/`; only `CloudSync/Live/` talks to the real service |
| Markdown folder | Mac only, off by default, two-way | `Packages/TheoNotesCore/Sources/TheoNotesCore/FolderSync/`, rules in [the design](../docs/roadmap/obsidian-folder-sync.md) |
| Private server | Older client. Setup is offered only where the build setting `THEONOTES_SYNC_SETUP` is `YES` (Debug and Production; `NO` in Release). `config/private-sync.xcconfig` only sets the server host; without it the address is the reserved `https://sync.invalid` | `Packages/TheoNotesCore/Sources/TheoNotesCore/Sync/`, `ReleaseFeatures.swift`, `project.yml`, `scripts/check-identities.sh` |

The private server is hidden in Release because its server is not part of the public source (comment in `ReleaseFeatures.swift`); the code is compiled in either way and the setting only decides whether anything reaches it.

The iCloud code reuses parts of `Sync/` (payloads, merge, attachments), so that folder is not dead code.

### What syncs and what does not

Rows of the `setting` table travel only if their key is on the allowlist inside the capture triggers: `hideMarkdown`, `showNoteCounts`, `autoSortTodos`, `showHeadingLevels`, `autocomplete`, `startNoteTemplate`, `tagPosition`, `noteSort` (`Packages/TheoNotesCore/Sources/TheoNotesCore/Sync/SyncCaptureSchemaV2.swift`). Everything else is per device. Three features after 1.3.0 are per device today; the pull requests list syncing them as not done, and none says it is intended:

- saved searches (setting `savedSearches`, not on the list; PR 50),
- the daily note template (setting `dailyNoteTemplate`, the id of a template note; `Packages/TheoNotesCore/Sources/TheoNotesCore/Templates/DailyNote.swift`, PR 48). It is a separate key from `startNoteTemplate`, the template ⌘N starts from, which is on the list,
- the formatting bar layout (Mac `UserDefaults`, iOS `MobilePreferences`; PR 44).

Saved searches and the daily note template are `setting` rows, so they could be synced by adding their keys to every copy of the allowlist, not only the capture triggers (a new trigger migration): `SyncPayloadCodec.portableSettings` and the value check in `SyncSettingPayload.validate()` (`Packages/TheoNotesCore/Sources/TheoNotesCore/Sync/SyncPayload.swift`, uploads are rejected without them), the initial enumeration in `Packages/TheoNotesCore/Sources/TheoNotesCore/Sync/SyncQueue.swift` and `Packages/TheoNotesCore/Sources/TheoNotesCore/CloudSync/CloudFirstRun.swift`, and the backup export and restore, which use `portableSettings` too. The formatting bar layout would first have to move into the `setting` table. Library folders opened with `--data-dir` get no iCloud or private-server sync, but folder sync still runs if the copied library has it on (see [testing.md](testing.md)).

## AI access from anywhere

Code that lets an AI app read the notes a person shares and add notes, also when every device is off. Hidden unless the build says so (see Screens). Wire protocol, keys and error codes: `docs/ai-access-protocol.md`; shared test data: `Fixtures/ai-access/vectors-v1.json`.

- Keys and sealed rows: `Packages/TheoNotesCore/Sources/TheoNotesCore/AIAccess/AIAccessKeys.swift` and `AIAccessPayload.swift`. K, the signing key and the account id come from the library seed by HKDF; labels are `ProtocolLabels.ai*`. A note is cut to fit one sealed note (`AIAccessNote.fitted()`: 1,000,000 bytes of text, then until the JSON payload is at most 1,399,984 bytes).
- `AIAccessReconciler`: reads the account's one shared scope first and does nothing at all if it cannot; uploads notes whose version differs; deletes a copy entry only for a note this device knows (local but out of scope, locked or in Trash, or in the local table `ai_copy_known` and gone). A stale scope version makes the service refuse and the run restarts once.
- `AIAccessHTTPTransport`: signed requests (message includes the host), error mapping; `finish` derives K inside the call.
- `AIAccessInbox`: applies AI writes exactly once with several devices online: the service leases an item, a created note takes its id and its dates from the item, an append carries its base text. `ai_inbox_applied` is a same-device fast path. Key change applies all waiting items first.
- Screens (Mac only, Settings > Automation; not part of the iOS app yet): `AIAccessSettingsModel` holds every decision of the toggle, scope, connections, key change and the approval flow; `Apps/TheoNotesMac/Sources/AIAccess/AIAccessViews.swift` holds the SwiftUI views; `AIAccessHost` makes the model on first use; keys come from `AIAccessKeySource`: with AI access on, the own key of this device if there is one; with it off, the iCloud sync key whenever it is here (an unused own key is then removed); while sync is on and its key has not arrived it waits and makes none; without sync it makes a random 32-byte key once, when the settings are first opened (`AIAccessKeychainItem.deviceKey()`, never overwritten). A launch or foreground trigger with AI access off does nothing at all (no key, model, watcher or request: `AIAccessHost.trigger`), and a model made with the own key while AI access is off is made again once the sync key is here. The save watcher runs only while AI access is on (`AIAccessHost.startWatcher`). Opening the settings always refreshes the model; the settings also read the connections again when the app comes to the front, and after a number is finished the model looks again a few times (the service may list a new connection some seconds after `finish`). The Allow picker's label sits above it, because beside it the narrow window wrapped the word letter by letter. `theonotes://ai-approve?code=` opens `AIAccessWindow`, which shows the 8-character code before Approve; closing it by any means (also the red button) cancels the approval and the next link opens a fresh window. The service answers client, host, start time and the number in one call, so the number screen, after Approve, is where they are shown. The host does nothing at launch while AI access is off (no key, no model, no watcher, no request); the settings form calls `prepare` when it first opens (`AutomationSettingsView.swift`), the model's `onTurnedOn` starts the save watcher, and `drop` stops it. A key change that stopped after the service raised the epoch is finished when settings open again: `adoptAndRepair` seals the scope under the current epoch.
- Scheduler (`AIAccessScheduler`, `AIAccessSaveWatcher`): runs at launch, when the app comes to the front, 30 seconds after the last save (any note write in the library, also locking, trashing and deleting, and writes of the CLI and MCP server through the `ChangeNotifier`; the run itself uploads only what is in scope). Each run applies the inbox before it reconciles. With iCloud sync on (`AIAccessICloudGate` reads the controller's state) it waits up to 5 minutes for a completed pull (a launch needs one finished after it; a foreground run accepts one from the last minute), and gives up without a full run if none comes: then it only takes notes out of the copy (locked, trashed, deleted, out of scope; `AIAccessReconciler.run(uploads: false)`) and uploads nothing. The wait ends at once in states where no pull will come until the person acts (signed out, restricted, account changed, recovery key, zone removed, paused). The gate counts iCloud sync as on only while the person's sync switch is on or uploads are on (older libraries have only the latter), not while the account binding is kept (`AIAccessICloudGate(library:)`); with the private-server sync it never runs. It asks nothing of the service in a build without the switch, with AI access off or without an active subscription. A trigger during a run asks for one more run after it, and a save during a save-triggered run is waited for by the same timer. A run that reports `epochMismatch` (the key was changed on another device) reloads scope and epoch like a thrown one; a key change seals the scope the service holds, not the model's copy.
- Hidden until launch: the build setting `THEONOTES_AI_ACCESS` (Info.plist `THEONOTES_AIAccessAvailable`) is YES only in the Debug (dev identity) build, pinned in `scripts/check-identities.sh`. `scripts/check-no-ai-access-outside-mac.py` (in `test-all.sh`) fails if any target but the Mac app and its tests compiles AI access. Without the switch there are no settings, no model, no request, and `ai-approve` is passed on like any unknown link (`AIAccessAvailability`, `AIAccessHostTests`). The service address is the constant `AIAccessAvailability.serviceURL`; only the dev identity reads `THEONOTES_AI_ACCESS_URL`. The subscription state is the service's (`GET /v1/licence`); no payment path exists in the app.
- Subscription key: `AIAccessHTTPTransport.redeem(key:)` (`POST /v1/licence`) and `subscription()` (`GET /v1/licence`) return `AIAccessSubscription` (state, optional `until`, `deleteAfter`). The dates are ISO 8601 text on the wire (not Unix seconds like the other time fields); an unknown state or a date of another type throws `server(status: 200)`, never "ended". 429, 5xx and network failures keep their own errors so the app keeps its last state. The key never goes into an error or log. Source: `AIAccessHTTPTransport.swift`, `docs/ai-access-protocol.md`.
- Tests use `AIAccessFakeServer.swift` (scope versions, size caps) and a fake inbox with leases, not the real service. Source: PR 65.

## On-device intelligence

"Related by meaning" uses a separate cache file, `SemanticIndex.sqlite`, in the library folder. Deleting it is safe. Only the app builds it; the command line tool and MCP server read it. Title suggestions appear only where Apple's on-device model is available. Code: `Packages/TheoNotesCore/Sources/TheoNotesCore/Intelligence/`. Plan: [on-device-ai.md](../docs/roadmap/on-device-ai.md).

## Where to look first

| Task | Start at |
|---|---|
| Change a screen | [DESIGN.md](../DESIGN.md) |
| Command line or MCP text and schemas | `Fixtures/cli`, `Fixtures/mcp`, then `scripts/gen-automation-sources.py`; never edit the generated Swift |
| Backups | [docs/backup-format.md](../docs/backup-format.md) |
| Encryption or stored names | [docs/crypto-labels.md](../docs/crypto-labels.md) |
| Release of the apps | [releasing.md](releasing.md) |
| Run tests, avoid touching a real library | [testing.md](testing.md) |
| Add an MCP tool, wording guards, unpublished documents | [conventions.md](conventions.md) |
- Subscription in the app (`AIAccessSettingsModel`): the last answer is kept in the device-local setting `aiAccessLicence` (state and dates, never the key), asked again whenever the settings open, at most once a day otherwise (scheduler), and at once after a 402. A failed check (network, 429, 5xx) keeps the last state and shows "Can't check right now." The pasted key (all whitespace removed) goes to `redeem(key:)`, then to the iCloud-synced Keychain item `AIAccessKeychainItem.subscriptionKey()`; a stored key is never bound on its own (another Mac of the person may be using it): with no subscription and a stored key the settings offer "Use my subscription on this Mac" (`useStoredKey`, same path and error texts as the key field), because the service allows only a few moves a month. A key that cannot be stored leaves the old one in place and says so. `pollApproval` has one in-flight guard, so the poll and the app coming to the front never send `finish` twice for a code. After a reload that finds no scope (another device turned AI access off) a retry is not made. One notification when the state first becomes ended, only where notifications are already allowed (`AIAccessHost.tellThatItEnded`; no new permission). Source: PR 68.
- Settings actions that upload (turn on, save the choice, key change) go through the same iCloud gate as a scheduled run (`AIAccessSettingsModel.syncNow`, wait up to 60 seconds for a pull from the last minute); after the 60 seconds they remove what must leave the copy at once and keep one pending run that uploads when a pull completes, or at once when the sync was switched off meanwhile (an hour at most); with a private-server sync they upload nothing and say so. Source: PR 68, Codex round 1.
