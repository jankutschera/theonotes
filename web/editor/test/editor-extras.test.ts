// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import { describe, expect, test } from "vitest";
import { EditorSelection, EditorState, type TransactionSpec } from "@codemirror/state";
import { markdown } from "@codemirror/lang-markdown";
import { bearMarkdown } from "../src/editor/dialect";
import { runCommand } from "../src/editor/features/commands";

function insertFrontMatter(doc: string, caret = doc.length, readOnly = false) {
  let state = EditorState.create({
    doc,
    selection: EditorSelection.cursor(caret),
    extensions: [markdown({ base: bearMarkdown }), EditorState.readOnly.of(readOnly)],
  });
  const ran = runCommand({ get state() { return state; }, dispatch: (tr) => (state = state.update(tr as TransactionSpec).state) }, "insertFrontMatter");
  return { ran, text: state.doc.toString(), caret: state.selection.main.head };
}

describe("Insert Front Matter", () => {
  test("an empty block goes on line 1 with the caret inside", () => {
    expect(insertFrontMatter("# Title\nbody")).toEqual({ ran: true, text: "---\n\n---\n# Title\nbody", caret: 4 });
    expect(insertFrontMatter("")).toEqual({ ran: true, text: "---\n\n---", caret: 4 });
  });

  test("a note with front matter only gets the caret in it", () => {
    expect(insertFrontMatter("---\na: 1\n---\nbody")).toEqual({ ran: true, text: "---\na: 1\n---\nbody", caret: 8 });
  });

  test("nothing in a read-only note", () => {
    expect(insertFrontMatter("x", 1, true)).toMatchObject({ ran: false, text: "x" });
  });
});
