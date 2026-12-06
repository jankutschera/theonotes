// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import { describe, expect, test } from "vitest";
import { undo } from "@codemirror/commands";
import { EditorSelection, type TransactionSpec } from "@codemirror/state";
import type { LinkPreviewData, LinkPreviewMode } from "../src/bridge/protocol";
import { escapeTitle, pasteLink, standaloneURL } from "../src/editor/features/link-cards";
import { settingsTransaction } from "../src/editor/features/settings";
import { loadedState } from "../src/editor/setup";

const URL_A = "https://example.org/a";

function editor(doc: string, opts: { on?: boolean; readOnly?: boolean; anchor?: number; head?: number } = {}) {
  const asked: [string, LinkPreviewMode][] = [];
  const waiting: ((data: LinkPreviewData | null) => void)[] = [];
  const carried = {
    linkPreviews: (url: string, mode: LinkPreviewMode) => {
      asked.push([url, mode]);
      return new Promise<LinkPreviewData | null>((resolve) => waiting.push(resolve));
    },
  };
  let state = loadedState({ noteId: "n", text: doc, readOnly: !!opts.readOnly }, carried);
  const view = {
    get state() { return state; },
    composing: false,
    contentDOM: null as never,
    dispatch: (spec: TransactionSpec) => void (state = state.update(spec).state),
  };
  const set = (linkPreviews: boolean) => { const spec = settingsTransaction(state, { linkPreviews }); if (spec) view.dispatch(spec); };
  set(opts.on ?? true);
  view.dispatch({ selection: EditorSelection.single(opts.anchor ?? doc.length, opts.head ?? opts.anchor ?? doc.length) });
  const answer = async (data: LinkPreviewData | null) => {
    waiting.shift()!(data);
    await Promise.resolve();
  };
  return {
    view, asked, answer, set,
    type: (text: string) => view.dispatch({ ...state.replaceSelection(text), userEvent: "input.type" }),
    undo: () => undo({ state, dispatch: (tr) => void (state = tr.state) }),
    reload: (text: string) => void (state = loadedState({ noteId: "m", text, readOnly: false }, carried)),
    text: () => state.doc.toString(),
  };
}

describe("title on paste", () => {
  test("the URL goes in at once and becomes a titled link; one undo gives the bare URL back", async () => {
    const e = editor("see\n");
    expect(pasteLink(e.view, { text: URL_A })).toBe(true);
    expect(e.text()).toBe(`see\n${URL_A}`);
    expect(e.asked).toEqual([[URL_A, "paste"]]);
    await e.answer({ title: "A [page] about #tea" });
    expect(e.text()).toBe(`see\n[A \\[page\\] about \\#tea](${URL_A})`);
    expect(e.view.state.selection.main.head).toBe(e.view.state.doc.length);
    e.undo();
    expect(e.text()).toBe(`see\n${URL_A}`);
    e.undo();
    expect(e.text()).toBe("see\n");
  });

  test("text typed after the URL stays; parentheses are encoded in the destination", async () => {
    const e = editor("");
    pasteLink(e.view, { text: "https://example.org/a_(b)" });
    e.type(" and more");
    await e.answer({ title: "B" });
    expect(e.text()).toBe("[B](https://example.org/a_%28b%29) and more");
    expect(e.view.state.selection.main.head).toBe(e.view.state.doc.length);
  });

  test("a changed URL, a reloaded note, no title or a switch turned off leave the text alone", async () => {
    const edited = editor("");
    pasteLink(edited.view, { text: URL_A });
    edited.type("/more");
    await edited.answer({ title: "A" });
    expect(edited.text()).toBe(`${URL_A}/more`);

    const reloaded = editor("");
    pasteLink(reloaded.view, { text: URL_A });
    reloaded.reload(URL_A);
    await reloaded.answer({ title: "A" });
    expect(reloaded.text()).toBe(URL_A);

    const untitled = editor("");
    pasteLink(untitled.view, { text: URL_A });
    await untitled.answer(null);
    expect(untitled.text()).toBe(URL_A);

    const off = editor("");
    pasteLink(off.view, { text: URL_A });
    off.set(false);
    await off.answer({ title: "A" });
    expect(off.text()).toBe(URL_A);
  });

  test("a trailing newline is pasted as it came", async () => {
    const e = editor("");
    pasteLink(e.view, { text: `${URL_A}\r\n` });
    await e.answer({ title: "A" });
    expect(e.text()).toBe(`[A](${URL_A})\n`);
  });

  test.each([
    ["off", "", { on: false }, URL_A],
    ["read-only", "", { readOnly: true }, URL_A],
    ["a selection", "word", { anchor: 0, head: 4 }, URL_A],
    ["inside a link", "[a]()", { anchor: 4 }, URL_A],
    ["in code", "```\n\n```", { anchor: 4 }, URL_A],
    ["in a table cell", "| a |\n| - |\n|  |", { anchor: 14 }, URL_A],
    ["more than a URL", "", {}, `${URL_A} and text`],
    ["no web address", "", {}, "file:///etc/hosts"],
  ])("not taken over, and nothing asked: %s", (_name, doc, opts, text) => {
    const e = editor(doc, opts);
    expect(pasteLink(e.view, { text })).toBe(false);
    expect(e.asked).toEqual([]);
  });

  test("rich text that only repeats the link is the URL; a titled rich link is smart paste's", () => {
    expect(pasteLink(editor("").view, { text: URL_A, html: `<a href="${URL_A}">${URL_A}</a>` })).toBe(true);
    expect(pasteLink(editor("").view, { text: URL_A, html: `<a href="${URL_A}">The page</a>` })).toBe(false);
  });

  test("escapes only what Markdown would read", () => {
    expect(escapeTitle("C# tips - 100% [new] a_b $5 ==x== #tag")).toBe("C# tips - 100% \\[new\\] a\\_b \\$5 \\=\\=x\\=\\= \\#tag");
  });
});

describe("a line holding only a link", () => {
  test.each([
    [URL_A, URL_A],
    [`  <${URL_A}>  `, URL_A],
    [`[A \\] title](${URL_A})`, URL_A],
    [`see ${URL_A}`, null],
    [`- ${URL_A}`, null],
    [`    ${URL_A}`, null],
    [`![i](${URL_A})`, null],
  ])("%s", (line, url) => expect(standaloneURL(line)).toBe(url));
});
