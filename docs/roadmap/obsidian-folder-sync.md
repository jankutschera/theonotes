# Folder sync: the library as a plain Markdown folder

Status: built on Mac (merged in PR 46, for the version after 1.3.0), behind a setting that is off by default (Settings ▸ Folder Sync).

## What it is

Theo Notes keeps its notes in one SQLite database. Folder sync mirrors the notes into a folder of plain
`.md` files and reads edits back, so Obsidian (open the folder as a vault) or any text editor can work
on the same notes. It runs both ways and never loses text: when both sides changed, both versions are
kept.

Data safety is the first rule. Every rule below is chosen so that a bug or an odd folder state costs at
most a duplicate note, never a lost one.

## The safety rules

1. **Nothing is hard-deleted.** A note removed on one side goes to the other side's trash: the Theo
   Notes trash for a note, the folder's `.trash/` subfolder (Obsidian's own trash folder) for a file.
2. **A file is only overwritten when it still holds the bytes we wrote last time.** The file is read
   again and its SHA-256 compared right before the atomic replace; any difference makes it a conflict
   instead. The other way round, **a file only replaces its note's text when it is whole**: a changed
   file modified in the last 2 seconds, or one whose size or date changed while it was read, waits for a
   later run (a writer may be in the middle of it). A date in the future (a clock that is off on a share
   or another device) says nothing about a writer, so such a file goes by the read check alone. A file
   that reads as empty (no bytes, blank lines, only its id block) never empties its note; the run warns
   instead, unless the note changed too, in which case the note's text fills the file again. A link
   where a synced file was is not followed and not taken as a delete.
3. **A note is only overwritten at the revision we read** (`updateText(expectedRevision:)`). Typing in
   the app meanwhile makes the write fail; the next run sees the change.
4. **Both changed means keep both.** The file is not touched (it may be open in an editor that would
   save over a rewrite): the note takes the file's text, and the Theo Notes text becomes a new note beside
   it (same title, so its file is `Title 2.md`). Nothing is merged by guesswork.
5. **Large or suspicious changes wait for a yes.** When a run would move more than 25 notes to the
   trash, move more than 25 files to `.trash/`, import more than 200 new files, or trash notes because
   every file it knew is missing (an emptied folder), that part is held back and reported; everything
   else is synced, so the two sides do not drift apart while the question waits. The app asks (Sync
   Anyway); the CLI needs `--yes`. A yes covers what was reported: if the held change has grown since,
   it is held and reported again.
6. **Unreadable is not deleted.** A file that cannot be read, a folder that cannot be listed (no
   permission, at any depth), and a file whose contents are not on this Mac (an iCloud Drive or other
   file provider file that is not downloaded, or an older `.Name.md.icloud` placeholder) count as present
   and unchanged; a run never reads such a file, so it never downloads the vault. When the folder itself
   cannot be listed, the run stops with an error and changes nothing.
7. **Locked notes never leave the database.** They are not written to the folder, and a file whose id
   names a locked note is never imported.
8. **One sync at a time, one library per folder.** A file lock in the library (`FolderSync/run.lock`)
   keeps the app and the CLI from running at once. The first run writes a hidden `.theo-sync.json` into
   the folder naming this library; another library (on another Mac, or a second library on this one)
   refuses that folder until folder sync is turned off where it runs (which removes the file) or the
   file is deleted.
9. **The folder must be a folder of its own.** A folder inside the library folder (or containing it),
   `/`, `/Users`, the home folder, Documents, Desktop, Downloads, the iCloud Drive root, a cloud storage
   provider's root and a disk's root are refused. Inside the folder, subfolders that are git repositories
   of their own and `node_modules` are not read (the vault itself may be a git repository).

## What goes into the folder

- **Which notes:** notes in Notes. Archived, trashed and locked notes are not in the folder; when a
  synced note gets one of those states its file moves to `.trash/`. (Locking: the plaintext copy then
  sits in `.trash/` until the user empties it; the run warns about it.)
- **File names:** the title as a file name (`ExportNaming.stem`, the export rule), `.md`. Equal titles
  get `Title 2.md`, `Title 3.md`. A file is renamed only when the title changes in Theo Notes; a file
  renamed in the folder keeps the user's name (the id in the file ties it to its note); renaming a file
  does not retitle the note, because the title is the note's first line.
- **Folders:** new files go to the top of the folder. Tags are **not** turned into folders: tags stay
  inline (`#tag`, `#a/b`), which Obsidian reads natively, a note with several tags has no single folder,
  and a tag edit would move files around. Files the user moves into subfolders stay there and sync from
  there. Hidden folders (`.obsidian`, `.trash`, `.git`) are never read.
- **The id:** every file starts with YAML front matter holding the note id:

  ```
  ---
  theo-id: 0193b1c2-…
  ---
  # Title
  …
  ```

  When the note text has front matter of its own, `theo-id` becomes its first line instead of a second
  block. Reading a file removes exactly that line (and the block if nothing else is in it), so the note
  text round-trips byte for byte. The id survives renames and moves in Obsidian.
- **Attachments:** a note's files are copied to `Attachments/<note id>/` (only files not already
  there, so a picture changed in the folder is never overwritten), and its links point there
  (`![](photo.jpg)` is written `![](Attachments/<id>/photo.jpg)`); reading a file turns them back.
  Attachment folders of removed notes move to `.trash/` with their note. Not in this version: a
  picture pasted in Obsidian stays a link as written in the note (Theo Notes does not copy it in yet);
  nothing is lost, the file stays in the folder.
- **Wiki links:** Theo Notes writes a heading link `[[Title/Heading]]`, Obsidian `[[Title#Heading]]`.
  Writing turns `/` into `#`, reading turns `#` back into `/`, but only when `Title` is a note title
  and `Title#Heading` is not (so a note called "C#" or "Issue #12" keeps its links). Plain
  `[[Title]]` links need nothing: the file is named after the title.

## How a run decides

A run reads the folder (every `.md`, recursively, hidden folders skipped), the notes, and the state of
the last run for this folder (`FolderSync/state-<folder hash>.json` in the library: per note id the file
path, the SHA-256 of the file and of the note text at the last sync, and the title). Each folder has its
own state, so switching to another folder and back continues where it stopped. A file is matched to its
note by the id inside it first: a file renamed onto the name another deleted file had stays its own note. It compares each side **only with its own
last state**, never with the other side, so a link or attachment rewrite cannot look like a change and
two runs in a row reach a fixed point (the second does nothing: loop protection by construction).

| Note (vs. last run) | File (vs. last run) | Action |
|---|---|---|
| unchanged | unchanged | nothing (a moved file: remember the new path) |
| unchanged | changed | write the file's text into the note |
| changed | unchanged | write the note into the file (rename if the title changed) |
| changed | changed | same text (line endings aside): remember; else **conflict**: keep both |
| unchanged | gone | note to Theo Notes trash |
| changed | gone | write the file again (the edit wins over the delete) |
| trashed, archived, locked or gone | unchanged | file to `.trash/` |
| trashed, archived, locked or gone | changed | file kept; its text becomes a new note (not for locked notes: skipped with a warning) |
| new in Notes | – | new file |
| – | new file (no id, unknown id, or a copy of another file's id) | new note; its id is written into the file |
| – | file with the id of a note in Notes the state does not know (state lost, first run on an old folder) | same text: remember; else conflict |

Empty files are skipped (Obsidian creates `Untitled.md` empty before you type). The plan is made first,
checked against the limits of rule 5, then carried out; the state is saved at the end. A crash midway
can only cause one extra conflict copy or a duplicate on the next run, never a loss: every step leaves
both sides holding the text.

## When it runs (Mac)

- After the setting is turned on, at launch, when the app becomes active, and on **Sync Now**.
- **Folder watcher:** an FSEvents stream on the folder (file-level events, 1 s latency); events for
  Markdown files and folders start a run 2 s after the last one, so a burst of saves is one run. Hidden
  items (`.obsidian/workspace.json`, which Obsidian writes on every pane change), `.trash/`, attachments
  and other files are ignored. A run that left a file waiting (rule 2) runs again a few seconds later,
  at most five times in a row; after that the next change or activation tries again.
- **Library changes:** the app's change notifications (also edits from the CLI, MCP and iCloud) start a
  run the same way.
- A run never starts while one is running; events that arrive during a run start one more run
  afterwards. Our own writes cause FSEvents, the next run finds nothing to do, and it stops there.

## iCloud

- **Theo Notes iCloud sync** is unaffected: a note changed on the iPhone arrives in the database and is
  written to the folder like any other change.
- **One Mac per folder.** The setting and the state are per Mac (in the library folder, not synced).
  Two Macs syncing the same folder (for example a vault in iCloud Drive or Dropbox) and the same library
  would each export every note and create duplicates, so the folder's `.theo-sync.json` (rule 8) makes
  the second Mac refuse. To move to another Mac, turn folder sync off on the first.
- **Folder in iCloud Drive** (Obsidian's iCloud vault): files that are not downloaded count as unchanged
  (rule 6) and are not read, so an evicted file never deletes a note and a run never downloads the
  vault.

## Turning it on and off (Mac)

Settings ▸ Folder Sync: **Sync with a folder** (off), **Choose Folder…**, the folder's path, **Sync
Now**, and a status line (last run, counts, warnings). Turning it on with a folder that already has
Markdown files shows how many files will be imported, that each gets a `theo-id` line, and how many
notes will be written into the folder; the user confirms. Turning it off stops the watcher, removes the
folder's `.theo-sync.json` and keeps the files and the state as they are, so turning it on again
continues where it stopped. Choosing a different folder starts that folder's own state.

CLI: `theonotes sync-folder status` prints the folder, whether it is on, the last run and what a run
would do now (a dry run). `theonotes sync-folder run [--yes]` runs once; it works with the app closed,
and when the setting is off it refuses. Not in MCP: a sync can import many files at once, which should
be a deliberate act, not an agent's side effect.

## iPhone and iPad

Not in this version. iOS apps are sandboxed: the app can only reach a folder the user picks in the
Files picker (a security-scoped bookmark), and it gets no file events in the background. A later
version could offer **Sync Now** and a sync when the app comes to the front, using the same core
(`FolderSync` is in TheoNotesCore and has no Mac-only code apart from the watcher), with an Obsidian
vault in iCloud Drive. Until then, the Mac keeps the folder current and Obsidian's own sync carries it to
the phone.

## Not in this version

- Pictures added in Obsidian are not copied into Theo Notes (see Attachments).
- Tags to folders, and folders to tags.
- Obsidian path links (`[[folder/Name]]`) are left as written.
- Front matter `tags:` are not turned into Theo Notes tags (the text keeps them).
- MCP tools.

## Code

- `Packages/TheoNotesCore/Sources/TheoNotesCore/FolderSync/`: `FolderSyncFormat` (file text to note
  text and back), `FolderSyncState` (config, state and lock files), `FolderSync` (scan, plan, carry out).
- `Apps/TheoNotesMac/Sources/Sync/FolderSyncController.swift`: watcher, scheduling, settings model.
- `Packages/TheoNotesCore/Sources/TheoNotesAutomation/Commands/FolderSyncCommands.swift`: the CLI.
- Tests: `FolderSyncFormatTests`, `FolderSyncTests` (temporary folders and libraries only).

No database schema change: config and state are JSON files in the library folder.
