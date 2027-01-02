# Conventions and checklists

Rules that guards or reviewers enforce, and checklists for changes that touch several files at once.

## Adding an MCP tool

Files that change together (from PR 48, 5e58ab9e, and PR 50, 3afa00fe). Never edit the generated Swift by hand.

1. Source text and schema: a new tool goes into `Fixtures/mcp/extension-tools.json` (name, title, annotations, input schema, and either its own `outputSchema` or `outputSchemaFrom` to share another tool's; `Fixtures/mcp/tool-schemas.json` holds the original 26); its description goes into `Fixtures/mcp/descriptions.json`; `Fixtures/cli/help-prose.json` gets a line when a command line command goes with it. `scripts/gen-automation-sources.py` checks that the extension names match `help-prose.json`.
2. Regenerate: `python3 -I scripts/gen-automation-sources.py` writes `MCPToolCatalog.swift` and `HelpText.swift` in `Packages/TheoNotesCore/Sources/TheoNotesAutomation/Generated/` (check with `--check`).
3. Handler: `Packages/TheoNotesCore/Sources/TheoNotesAutomation/MCP/MCPTools.swift` or `MCPToolsWrite.swift`, and `Packages/TheoNotesCore/Sources/TheoNotesAutomation/Service/AutomationService.swift` if the app logic is new.
4. Count tests: `MCPCatalogTests` (the tool count, 26 schema tools plus 5 extension tools, and the slot count), `MCPProtocolTests` and three places in `MCPEndToEndTests`, plus a test of the tool itself in `MCPToolsTests`.
5. `EXPECTED_TOOLS` in `scripts/mcp-smoke.py`.
6. The count in prose: `integrations/README.md`, `plugins/theonotes/README.md`, `integrations/openclaw/theonotes/SKILL.md`.

Present count: **31 tools** (`MCPToolCatalog.tools.count == 31` in `MCPCatalogTests.swift`, 2026-12-26). Folder sync deliberately has no MCP tool ([decisions.md](decisions.md)).

## Wording rules the guards check

| Rule | Reason | Where |
|---|---|---|
| No user-facing text names a medical condition (apps, command line help, MCP text, website, store text, release notes). Internal names and comments may. | The product is a productivity tool, not a treatment | `scripts/copy-guard.py` (header lists the scanned files), `AGENTS.md` |
| An import source that is a competing notes app is named only in a sentence that also names other import sources, and never first. Applies to README, `docs/**`, release notes, store text and website | The app must not read as if it started from that app's idea | the import-source rule in `scripts/copy-guard.py` (it runs in `scripts/test-all.sh`) |
| The old working title appears only where `scripts/name-guard.json` lists the exact token and file. This includes wiki pages, which are tracked files | Some stored names must keep it so libraries, backups and Shortcuts keep working | `scripts/name-guard.py --check` |
| No secrets, private paths or personal data; no copied text | Public repository | `scripts/oss/scan.py`, `scripts/check-doc-paths.py` |

A wiki page that must mention one of these rules describes it without spelling the forbidden word.

## Dependency updates (editor and Claude extension)

Two pnpm projects have their own lockfile: `web/editor` (bundled into the apps) and `tools/mcpb` (packs the Claude extension at build time; nothing from it ships).

- Dependabot alerts lag behind the registry's advisories. Run `pnpm audit` in both folders too, and read the release notes of the fixed version.
- Take the smallest version without a known hole, in the parent's range where one exists. pnpm has no command that pins a transitive version: add it under `overrides` in `pnpm-workspace.yaml`, install, remove the override, delete the `overrides:` block from the lockfile by hand, install again, then check that every parent range is still met. Removing the override without that step moves the package to the newest version.
- One override stays: `tmp` in `tools/mcpb/pnpm-workspace.yaml` (the reason is in the file).
- What reaches what (2027-01): `dompurify` and `es-toolkit` come only with Mermaid (`web/editor/src/editor/features/mermaid-render.ts`). `glob` and `minimatch` come with `@mathjax/src` through `mj-context-menu` and `rimraf` and are not in the bundle (`Apps/TheoNotesMac/Resources/Acknowledgements.json` lists what is). The build only calls `mcpb pack`; it signs with `openssl`, not with `node-forge` (`scripts/build-mcpb.py`).
- `zod` 3 in `tools/mcpb` has an advisory with no fix in the range `@anthropic-ai/mcpb` 2.1.2 allows. It only validates this repository's own manifest.
- After a change: run `python3 -I scripts/gen-acknowledgements.py`, `python3 -I scripts/tests/test_mcpb.py` and `scripts/test-all.sh` (it builds the editor).
- Do not run `scripts/build-editor.sh` without a target folder to compare builds. It writes into the app's git-ignored resources folder, a project generated after that packs the old files next to the real editor, and the licence check fails with hundreds of unaccounted files. Pass a temporary folder; if it happened, delete the `Editor` folder under `Apps/TheoNotesMac/Resources` and the built app.

## Documents that are not in this repository

Code comments, scripts and some docs point to a written release procedure (a `release` folder under `docs/`) and a project decision log (a `decisions.md` file in the docs folder). Neither is published; do not search for them. What this repository shows of their content is in [releasing.md](releasing.md) and [decisions.md](decisions.md). Likewise `stage2-rename.py` and its test are private ([bugs-and-fixes.md](bugs-and-fixes.md)).

## Design

[DESIGN.md](../DESIGN.md) maps visual roles to code. PR 58 (051160e2) set the direction: keep native components and the existing theme resolver, and check real foreground and background pairs against a 4.5:1 target for normal text (3:1 for large text, controls and focus). The audit with before and after images: [docs/design/2026-12-24-design-audit.md](../docs/design/2026-12-24-design-audit.md).

Empty states use `ContentUnavailableView` with a symbol, a title and one line of guidance on both platforms: the Mac editor placeholder ([EditorPane.swift](../Apps/TheoNotesMac/Sources/Library/EditorPane.swift)) and the empty or no-results note list ([NoteListView.swift](../Apps/TheoNotesMac/Sources/Library/NoteListView.swift)) match iOS since the ui-ux-pro-max review. That review found the skill's design-system output to be web-only; only its pre-delivery checklist helped on native screens ([docs/reports/2026-12-26-ui-ux-pro-max-review.md](../docs/reports/2026-12-26-ui-ux-pro-max-review.md)). Offscreen renders of the Mac panes come from the opt-in `LibrarySnapshotTests` (switched on by the environment variable named in that file's doc comment, filter `-only-testing:'TheoNotesMacTests/LibrarySnapshotTests/renderPanes()'` with the parentheses, or no test runs); a pane rendered on its own needs `.shellPalette(from:)` to show a dark theme.
