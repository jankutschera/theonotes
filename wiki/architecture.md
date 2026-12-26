# Architecture

Read [docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md) first: it lists the targets, app folders and guards. This page adds how the parts work together. Checked against commit 051160e2.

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
| Private server | Older client; never offered without a private config file | `Packages/TheoNotesCore/Sources/TheoNotesCore/Sync/` |

The iCloud code reuses parts of `Sync/` (payloads, merge, attachments), so that folder is not dead code.

## On-device intelligence

"Related by meaning" uses a separate cache file, `SemanticIndex.sqlite`, in the library folder. Deleting it is safe. Only the app builds it; the command line tool and MCP server read it. Title suggestions appear only where Apple's on-device model is available. Code: `Packages/TheoNotesCore/Sources/TheoNotesCore/Intelligence/`. Plan: [on-device-ai.md](../docs/roadmap/on-device-ai.md).

## Where to look first

| Task | Start at |
|---|---|
| Change a screen | [DESIGN.md](../DESIGN.md) |
| Command line or MCP text and schemas | `Fixtures/cli`, `Fixtures/mcp`, then `scripts/gen-automation-sources.py`; never edit the generated Swift |
| Backups | [docs/backup-format.md](../docs/backup-format.md) |
| Encryption or stored names | [docs/crypto-labels.md](../docs/crypto-labels.md) |
| Release of the Mac app | `scripts/release-mac.sh`, `release-notes/` |
