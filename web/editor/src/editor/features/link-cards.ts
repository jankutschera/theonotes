// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import { type EditorState, type Extension, Facet, StateEffect, StateField, type TransactionSpec } from "@codemirror/state";
import { Decoration, type DecorationSet, EditorView, ViewPlugin, type ViewUpdate, WidgetType } from "@codemirror/view";
import { isolateHistory } from "@codemirror/commands";
import { ensureSyntaxTree, syntaxTree } from "@codemirror/language";
import type { LinkPreviewData, LinkPreviewMode } from "../../bridge/protocol";
import { afterComposition } from "../composition";
import { linkHandlers } from "./links";
import { codeAt, lineInCode } from "./lists";
import { htmlToMarkdown, httpURL, selectionInCode, selectionInTable } from "./paste";
import { linkPreviewsSetting } from "./settings";

// Link previews and title on paste (1.3 C9), both behind the `linkPreviews` setting, off by
// default. A page is asked for only when a bare URL is pasted (`paste`) or Refresh Preview is
// chosen (`refresh`); showing a note only reads the host's cache (`cache`). The host enforces the
// switch and the locked-note rule again.
//
// Title on paste: the URL goes in at once; if the title arrives while that text is still as pasted,
// it becomes `[Title](url)` as its own undo step. Card: a view-only block widget under a line that
// holds nothing but the link.

export type LinkPreviewBridge = (url: string, mode: LinkPreviewMode) => Promise<LinkPreviewData | null>;

export const linkPreviewBridge = Facet.define<LinkPreviewBridge, LinkPreviewBridge | null>({
  combine: (values) => values[0] ?? null,
});

// MARK: - Title on paste

type PendingTitle = { id: number; from: number; to: number; url: string };

const addPending = StateEffect.define<PendingTitle>();
const dropPending = StateEffect.define<number>();

const pendingTitles = StateField.define<readonly PendingTitle[]>({
  create: () => [],
  update(pending, tr) {
    let next = pending;
    // Text typed at either end stays outside the range; whether it still is the URL is checked later.
    if (tr.docChanged && next.length) next = next.map((p) => ({ ...p, from: tr.changes.mapPos(p.from, 1), to: tr.changes.mapPos(p.to, -1) }));
    for (const effect of tr.effects) {
      if (effect.is(addPending)) next = [...next, effect.value];
      else if (effect.is(dropPending)) next = next.filter((p) => p.id !== effect.value);
    }
    return next;
  },
});

let pasteSeq = 0;

/** The part of an EditorView title on paste needs. */
export type PasteView = Pick<EditorView, "state" | "composing" | "contentDOM"> & { dispatch(spec: TransactionSpec): void };

/** The page's title as link text: Markdown in it stays text, and a `#word` in it makes no tag. */
export function escapeTitle(title: string): string {
  return title
    .replace(/[\\[\]*_`~<$]/g, "\\$&")
    .replace(/==/g, "\\=\\=")
    .replace(/(^|\s)#(?=\S)/g, "$1\\#");
}

/** The bare URL a paste would put into the note, or null when it pastes something else. */
function pastedURL(data: { text?: string; html?: string }): { raw: string; url: string } | null {
  const raw = data.text?.trim() ?? "";
  const url = httpURL(raw);
  if (!url) return null;
  if (data.html) {
    // Rich flavours that only repeat the link are the bare URL; anything more is smart paste's.
    const markdown = htmlToMarkdown(data.html).replace(/\\(?=[_*])/g, "");
    if (markdown && ![raw, url, `<${raw}>`, `[${raw}](${url})`].includes(markdown) && /\]\(|!\[/.test(markdown)) return null;
  }
  return { raw, url };
}

/**
 * Handles the paste of a single URL at a caret when previews are on: inserts it and asks for its
 * title. False: not this paste; the other handlers and the default paste apply.
 */
export function pasteLink(view: PasteView, data: { text?: string; html?: string }): boolean {
  const { state } = view;
  const ask = state.facet(linkPreviewBridge);
  const main = state.selection.main;
  if (!ask || !state.facet(linkPreviewsSetting) || state.readOnly || !main.empty || state.selection.ranges.length !== 1) return false;
  const pasted = pastedURL(data);
  if (!pasted || selectionInCode(state) || selectionInTable(state) !== "none") return false;
  const line = state.doc.lineAt(main.from);
  // Inside other text (a link destination, an attribute) the URL stays as it is.
  if (!/(^|\s)$/.test(state.sliceDoc(line.from, main.from)) || !/^(\s|$)/.test(state.sliceDoc(main.from, line.to))) return false;
  const text = data.text!.replace(/\r\n?/g, "\n");
  const from = main.from + text.indexOf(pasted.raw);
  const pending = { id: ++pasteSeq, from, to: from + pasted.raw.length, url: pasted.raw };
  view.dispatch({
    ...state.replaceSelection(text),
    effects: addPending.of(pending),
    annotations: isolateHistory.of("full"),
    scrollIntoView: true,
    userEvent: "input.paste",
  });
  void ask(pasted.url, "paste").then((preview) => applyTitle(view, pending.id, pasted.url, preview));
  return true;
}

function applyTitle(view: PasteView, id: number, url: string, preview: LinkPreviewData | null): void {
  // A note loaded meanwhile has its own state without this paste.
  const pending = view.state.field(pendingTitles, false)?.find((p) => p.id === id);
  if (!pending) return;
  if (view.composing) {
    view.contentDOM.addEventListener("compositionend", () => afterComposition(() => applyTitle(view, id, url, preview)), { once: true });
    return;
  }
  const { state } = view;
  const { from, to } = pending;
  const line = state.doc.lineAt(from);
  const untouched =
    state.sliceDoc(from, to) === pending.url &&
    /(^|\s)$/.test(state.sliceDoc(line.from, from)) &&
    /^(\s|$)/.test(state.sliceDoc(to, line.to)) &&
    !codeAt(ensureSyntaxTree(state, to, 50) ?? syntaxTree(state), from);
  const known = preview ? setPreview.of({ url, preview }) : null;
  if (!preview || !untouched || state.readOnly || !state.facet(linkPreviewsSetting)) {
    view.dispatch({ effects: [dropPending.of(id), ...(known ? [known] : [])] });
    return;
  }
  const insert = `[${escapeTitle(preview.title)}](${url})`;
  const changes = state.changes({ from, to, insert });
  const { main } = state.selection;
  view.dispatch({
    changes,
    // A caret right after the URL stays right after the link.
    ...(main.empty && main.head === to && { selection: { anchor: from + insert.length } }),
    effects: [dropPending.of(id), known!],
    annotations: isolateHistory.of("full"),
    userEvent: "input.linkTitle",
  });
}

// MARK: - Cards

const setPreview = StateEffect.define<{ url: string; preview: LinkPreviewData | null }>();

/** What the host answered for each URL of this loaded note (null: nothing to show). */
const knownPreviews = StateField.define<ReadonlyMap<string, LinkPreviewData | null>>({
  create: () => new Map(),
  update(known, tr) {
    if (tr.startState.facet(linkPreviewsSetting) && !tr.state.facet(linkPreviewsSetting)) return new Map();
    let next: Map<string, LinkPreviewData | null> | null = null;
    for (const effect of tr.effects) {
      if (effect.is(setPreview)) (next ??= new Map(known)).set(effect.value.url, effect.value.preview);
    }
    return next ?? known;
  },
});

const ALONE = /^ {0,3}(?:(https?:\/\/\S+)|<(https?:\/\/[^\s<>]+)>|\[(?:\\.|[^\\\]])*\]\((https?:\/\/[^\s()]+)\))[ \t]*$/i;

/** The URL a line holds and nothing else (bare, `<url>` or `[title](url)`), or null. */
export function standaloneURL(line: string): string | null {
  const match = ALONE.exec(line);
  return match ? httpURL(match[1] ?? match[2] ?? match[3]) : null;
}

class CardWidget extends WidgetType {
  constructor(
    readonly url: string,
    readonly preview: LinkPreviewData,
  ) {
    super();
  }

  override eq(other: CardWidget): boolean {
    return other.url === this.url && other.preview === this.preview;
  }

  override get estimatedHeight(): number {
    return 76;
  }

  override toDOM(view: EditorView): HTMLElement {
    const el = (tag: string, className: string, text?: string) => {
      const node = document.createElement(tag);
      node.className = className;
      if (text !== undefined) node.textContent = text;
      return node;
    };
    const root = el("div", "cm-bc-linkcard");
    root.contentEditable = "false";
    const host = new URL(this.url).host.replace(/^www\./, "");

    const open = el("button", "cm-bc-linkcard-open") as HTMLButtonElement;
    open.type = "button";
    open.setAttribute("aria-label", `Open link: ${this.preview.title}, ${host}`);
    if (this.preview.image) {
      const image = el("img", "cm-bc-linkcard-image") as HTMLImageElement;
      image.src = `data:image/png;base64,${this.preview.image}`;
      image.alt = "";
      open.append(image);
    }
    const words = el("span", "cm-bc-linkcard-words");
    words.append(el("span", "cm-bc-linkcard-title", this.preview.title));
    if (this.preview.summary) words.append(el("span", "cm-bc-linkcard-summary", this.preview.summary));
    words.append(el("span", "cm-bc-linkcard-host", host));
    open.append(words);
    open.addEventListener("click", () => view.state.facet(linkHandlers).openLink?.({ kind: "url", target: this.url, newWindow: false }));

    const refresh = el("button", "cm-bc-linkcard-refresh", "↻") as HTMLButtonElement;
    refresh.type = "button";
    refresh.title = "Refresh Preview";
    refresh.setAttribute("aria-label", "Refresh Preview");
    refresh.addEventListener("click", () => {
      const ask = view.state.facet(linkPreviewBridge);
      if (!ask) return;
      refresh.disabled = true;
      const { url } = this;
      void ask(url, "refresh").then((preview) => {
        refresh.disabled = false;
        if (preview) view.dispatch({ effects: setPreview.of({ url, preview }) });
      });
    });
    root.append(open, refresh);
    // The caret and the editor's focus stay where they are.
    root.addEventListener("mousedown", (event) => event.preventDefault());
    return root;
  }

  override ignoreEvent(): boolean {
    return true;
  }
}

type Card = { at: number; url: string; preview: LinkPreviewData };

const setCards = StateEffect.define<readonly Card[]>();

const cardDecorations = StateField.define<DecorationSet>({
  create: () => Decoration.none,
  update(cards, tr) {
    for (const effect of tr.effects) {
      if (effect.is(setCards)) {
        return Decoration.set(effect.value.map((c) => Decoration.widget({ widget: new CardWidget(c.url, c.preview), block: true, side: 1 }).range(c.at)), true);
      }
    }
    return cards.map(tr.changes);
  },
  provide: (field) => EditorView.decorations.from(field),
});

/** The standalone links of the visible lines. */
function visibleLinks(view: EditorView): { at: number; url: string }[] {
  const { state } = view;
  const found: { at: number; url: string }[] = [];
  for (const range of view.visibleRanges) {
    for (let pos = range.from; pos <= range.to; ) {
      const line = state.doc.lineAt(pos);
      const url = line.length <= 4200 ? standaloneURL(line.text) : null;
      if (url && !lineInCode(state, line)) found.push({ at: line.to, url });
      pos = line.to + 1;
    }
  }
  return found;
}

/** Whether exactly these cards are placed. Edits move a placed card, so positions count too. */
function placedAs(state: EditorState, cards: readonly Card[]): boolean {
  const placed = state.field(cardDecorations);
  if (placed.size !== cards.length) return false;
  let i = 0;
  for (const it = placed.iter(); it.value; it.next(), i++) {
    const widget = it.value.spec.widget as CardWidget;
    if (it.from !== cards[i]!.at || widget.url !== cards[i]!.url || widget.preview !== cards[i]!.preview) return false;
  }
  return true;
}

/** Finds the visible links, asks the cache about new ones and keeps the cards in step. */
const cardScanner = ViewPlugin.fromClass(
  class {
    private asked = new Set<string>();
    private scheduled = false;
    private gone = false;

    constructor(readonly view: EditorView) {
      this.schedule();
    }

    update(update: ViewUpdate): void {
      const on = update.state.facet(linkPreviewsSetting);
      if (on !== update.startState.facet(linkPreviewsSetting)) this.asked.clear();
      else if (!on) return;
      this.schedule();
    }

    destroy(): void {
      this.gone = true;
    }

    private schedule(): void {
      if (this.scheduled) return;
      this.scheduled = true;
      queueMicrotask(() => this.scan());
    }

    private scan(): void {
      this.scheduled = false;
      const { view } = this;
      if (this.gone || view.composing) return;
      const { state } = view;
      const ask = state.facet(linkPreviewBridge);
      const known = state.field(knownPreviews);
      const cards: Card[] = [];
      if (ask && state.facet(linkPreviewsSetting)) {
        for (const { at, url } of visibleLinks(view)) {
          const preview = known.get(url);
          if (preview) cards.push({ at, url, preview });
          else if (preview === undefined && !this.asked.has(url) && !pendingFor(state, url)) {
            this.asked.add(url);
            void ask(url, "cache").then((found) => {
              if (!this.gone && !view.state.field(knownPreviews).get(url)) view.dispatch({ effects: setPreview.of({ url, preview: found }) });
            });
          }
        }
      }
      if (!placedAs(state, cards)) view.dispatch({ effects: setCards.of(cards) });
    }
  },
);

/** A pasted URL still waiting for its page: the cache has nothing to add yet. */
const pendingFor = (state: EditorState, url: string) => state.field(pendingTitles).some((p) => httpURL(p.url) === url);

const cardTheme = EditorView.baseTheme({
  ".cm-bc-linkcard": {
    display: "flex",
    alignItems: "flex-start",
    gap: "4px",
    boxSizing: "border-box",
    // In the text column: `.cm-line` has 6px at each side.
    width: "calc(100% - 12px)",
    maxWidth: "32em",
    // A long word in the title never widens the text column; the narrow rules below ask this width.
    containerType: "inline-size",
    margin: "4px 6px 8px",
    border: "1px solid var(--bc-color-table-border)",
    borderRadius: "8px",
    overflow: "hidden",
    whiteSpace: "normal",
    userSelect: "none",
    WebkitUserSelect: "none",
  },
  ".cm-bc-linkcard button": { font: "inherit", color: "inherit", background: "none", border: "0", cursor: "pointer" },
  ".cm-bc-linkcard .cm-bc-linkcard-open": { display: "flex", flex: "1", minWidth: "0", gap: "12px", padding: "10px 0 10px 10px", textAlign: "start" },
  ".cm-bc-linkcard-image": { flex: "none", width: "56px", height: "56px", objectFit: "cover", borderRadius: "4px" },
  ".cm-bc-linkcard-words": { display: "flex", flexDirection: "column", minWidth: "0", gap: "2px", fontSize: "0.85em", lineHeight: "1.35" },
  ".cm-bc-linkcard-title, .cm-bc-linkcard-summary": { overflow: "hidden", display: "-webkit-box", WebkitBoxOrient: "vertical", WebkitLineClamp: "2" },
  ".cm-bc-linkcard-title": { fontWeight: "600" },
  ".cm-bc-linkcard-summary, .cm-bc-linkcard-host": { color: "var(--bc-color-secondary)" },
  ".cm-bc-linkcard-host": { overflow: "hidden", whiteSpace: "nowrap", textOverflow: "ellipsis" },
  ".cm-bc-linkcard .cm-bc-linkcard-refresh": { flex: "none", width: "32px", height: "32px", margin: "2px", padding: "0", borderRadius: "6px", color: "var(--bc-color-secondary)" },
  ".cm-bc-linkcard button:focus-visible": { outline: "2px solid var(--bc-color-accent)", outlineOffset: "-2px" },
  ".cm-bc-linkcard .cm-bc-linkcard-refresh:disabled": { opacity: "0.4", cursor: "default" },
  "@container (max-width: 20em)": {
    ".cm-bc-linkcard .cm-bc-linkcard-open": { gap: "8px" },
    ".cm-bc-linkcard-image": { width: "40px", height: "40px" },
  },
  "@media (pointer: coarse)": { ".cm-bc-linkcard .cm-bc-linkcard-refresh": { width: "44px", height: "44px", margin: "0" } },
});

export const linkCards: Extension = [
  pendingTitles,
  knownPreviews,
  cardDecorations,
  cardScanner,
  cardTheme,
  EditorView.domEventHandlers({
    paste(event, view) {
      const data = event.clipboardData;
      if (!data || data.files.length > 0) return false;
      if (!pasteLink(view, { text: data.getData("text/plain"), html: data.getData("text/html") })) return false;
      event.preventDefault();
      return true;
    },
  }),
];
