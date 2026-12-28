# On-device AI: related-by-meaning search and title suggestions

Status: built in 1.4. Semantic search (PR 47) and title suggestions (PR 49) are merged. Nothing here leaves the device: no network call, no account, no third-party model, no telemetry.

## Goals

1. Find notes by meaning, not only words. Today's text search stays exactly as it is; a "Related by meaning" section follows the exact matches and never replaces or reorders them.
2. Suggest a title for an untitled note, only where the device runs Apple Intelligence. One tap accepts it; otherwise nothing changes.
3. One switch turns both off (Settings ▸ General ▸ "On-device intelligence", on by default, device-local).

## APIs and OS minimums

| Feature | API | Minimum |
|---|---|---|
| Embeddings | `NaturalLanguage` `NLEmbedding.sentenceEmbedding(for:)`, language chosen with `NLLanguageRecognizer` | macOS 26 / iOS 26 (the apps' deployment target, so no `#available` gate) |
| Title suggestions | `FoundationModels` `SystemLanguageModel.default`, `LanguageModelSession.respond(to:generating:)` | macOS 26 / iOS 26 **and** `availability == .available` (Apple Silicon Mac, iPhone 15 Pro or later, iPad with M-series, Apple Intelligence turned on, model downloaded) |

Capability is checked at run time, never by model name: a device without a sentence embedding for a note's language skips that note; a device whose language model is not `.available` never shows a suggestion and shows no placeholder, banner or setting row that promises one. The Apple Watch app is not touched.

NaturalLanguage covers a fixed set of languages (English, German, French, Spanish, Italian, Portuguese, Chinese, Japanese, Korean, Dutch, Russian, Turkish and a few more). A note in another language is not indexed and simply never appears in "Related by meaning". Vectors of different languages are never compared; a note is matched against queries embedded in its own language.

## Index storage

A rebuildable cache, separate from the notes database, so no schema change and no migration:

- File: `<library folder>/SemanticIndex.sqlite` (GRDB, its own file). Deleting it is always safe; the app rebuilds it.
- Table `entry(noteId, stamp, language, vector)`: `stamp` is the note's revision and modified time (milliseconds), `vector` is a unit-length Float32 array. Table `meta` keeps the embedder id (OS major version); a different id drops and rebuilds the index.
- The index is not part of backups, exports, sync or the Spotlight index. It holds numbers derived from note text, never the text.
- Locked notes are never embedded. A note that is locked, trashed or deleted loses its row at the next sync. The note list never shows a row the library query would not show: results are intersected with the scope's own query.

## Indexing

- Runs after launch and after every library change, in a utility-priority task, incrementally: only notes whose stamp changed are embedded; unchanged notes cost one stamp comparison.
- A note is embedded as up to six chunks (title plus the first ~3,000 characters), mean-pooled and normalised.
- Batches of 50 notes are committed, so a quit in the middle loses nothing. The task is cancelled when the setting is turned off or the library closes; turning the setting off deletes the file.
- The CLI and MCP server only read the index; only the app builds it.

## Search

- Exact search first, unchanged. The query text is embedded off the main actor, compared with a dot product (Accelerate) against every vector of the language, and the best notes above a similarity floor that are not already exact matches and are inside the current scope are shown as "Related by meaning" (at most 10).
- Only free-text queries qualify: a query that is only operators (`#tag`, `@title`, date filters) gets no related section.
- Related notes follow at least one exact match. A search with no exact match shows the empty message and no notes (iPhone, iPad and Mac); the app does not ask the index in that case. While a new search runs, the list shows neither the old notes nor the empty message. The command line and MCP server are unchanged and still list related notes on request.
- CLI: `theonotes search <query> --semantic` appends related notes after the exact matches when the index exists, else it fails with a clear message. MCP `search_notes` takes `semantic: true` likewise.

## Performance on a large library

Measured by unit test and estimate for 20,000 notes at 512 dimensions:

- Index memory ~40 MB (Float32); loaded lazily on the first related search, dropped on low memory or when the setting is turned off.
- A query is one embedding (~1 ms) plus 20,000 dot products (~10 ms with vDSP): well inside the 80 ms search debounce.
- First full build is minutes of background work at utility priority and is resumable; later syncs only compare stamps.

## Privacy

- No network access anywhere in this feature; NaturalLanguage and FoundationModels run on the device.
- Prompts for title suggestions are built from the note's own text and sent only to the on-device model. The generated title is shown, never stored, until the person accepts it.
- Locked notes are excluded from both features; their text never reaches the embedder or the language model.
- The setting is device-local (never in `Settings.Snapshot`), so turning it off on one device does not change another.

## Title suggestions (second pull request)

An untitled note is one whose first body line (after YAML front matter) is blank or markup-only, as the note list already treats it. Once it has at least 30 words and the text has held still for two seconds, a one-line banner above the editor offers a title ("Use Title" / "Dismiss"; on iPhone and iPad the same line sits at the top of the note). Nothing is written until the user accepts: then `# Title` goes in as the first body line through the editor's own undoable edit. Dismiss hides it for that note until the text has grown by half. The model sees at most the first 2,000 characters, on device. Locked and read-only notes never get one, and where `availability != .available` or the setting is off, no UI exists at all.

## Not in scope

Chat or rewriting features, cloud models, per-note opt-out, cross-language search, embedding attachments or OCR text.
