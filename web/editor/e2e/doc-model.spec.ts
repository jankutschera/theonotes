// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

// @ts-expect-error: this package has no Node types; Playwright runs the file in Node.
import { readFileSync, writeFileSync } from "node:fs";
import { expect, test } from "@playwright/test";
import { imagePNGBase64 } from "./fixtures/image-png";

declare const process: { env: Record<string, string | undefined> };

// B4: the export page turns a rendered note into the document model both apps write Word files
// from. The fixture is also what the Swift writer's golden test reads (DocxWriterTests.swift).

type ExportWindow = { baerchenExport: { docModel(request: unknown): Promise<{ blocks: unknown[] }> } };

const FIXTURE = new URL("../../../Fixtures/export/doc-model.json", import.meta.url);
const PNG = `data:image/png;base64,${imagePNGBase64}`;

const TEXT = [
  "# Heading **one**",
  "",
  "Plain *it* ~~gone~~ ~under~ `x < y` ==marked== and a [link](https://example.com/?a=1&b=2).",
  "second line[^1]",
  "",
  "- fruit",
  "    - apples",
  "- [x] done",
  "",
  "3. three",
  "4. four",
  "",
  "> quoted",
  "",
  "| Name | Qty |",
  "|:-----|----:|",
  "| Tea  | 2<br>3 |",
  "",
  "```",
  "let x  = 1",
  "  y",
  "```",
  "",
  "---",
  "",
  '![](p.png)<!-- {"width":120} --> ![](gone.png)',
  "",
  "[^1]: foot",
  "",
].join("\n");

const request = (text: string) => ({
  v: 1,
  noteId: "01990000-0000-7000-8000-000000000001",
  title: "Fixture",
  text,
  mode: "richText",
  theme: {},
  appearance: "light",
  typography: { fontSize: 17, lineWidth: 680 },
  attachmentSources: { "p.png": PNG },
  wikiLinks: [],
});

test("a rendered note becomes the document model of the fixture", async ({ page }) => {
  await page.goto("/export.html");
  await page.waitForFunction(() => "baerchenExport" in window);
  const model = await page.evaluate((r) => {
    const api = (window as unknown as ExportWindow).baerchenExport;
    return api.docModel(r);
  }, request(TEXT));
  if (process.env.UPDATE_FIXTURES) writeFileSync(FIXTURE, JSON.stringify(model, null, 2) + "\n");
  expect(model).toEqual(JSON.parse(readFileSync(FIXTURE, "utf8")));
});
