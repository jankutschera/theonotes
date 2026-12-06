// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

// @ts-expect-error: this package has no Node types; Playwright runs the file in Node.
import { writeFileSync } from "node:fs";
import { expect, test } from "@playwright/test";
import { imagePNGBase64 } from "./fixtures/image-png";

declare const process: { env: Record<string, string | undefined> };

// C1: the export page hands an e-book writer one note as XML (XMLSerializer), with the page's
// stylesheet and headings. Math and Mermaid arrive as their rendered SVG.

type Page = { xhtml: string; css: string; headings: { level: number; text: string; anchor: string }[] };
type ExportWindow = { baerchenExport: { xhtml(request: unknown): Promise<Page> } };

const TEXT = [
  "# Trip",
  "",
  "## Plan & <pack>",
  "",
  "Inline $E = mc^2$, a [[Second]] link, [[Elsewhere]] and ==marks==.[^1]",
  "",
  "- [x] done",
  "",
  "| A | B |",
  "|:--|--:|",
  "| 1 | 2<br>3 |",
  "",
  "$$",
  "\\int_0^1 x\\,dx",
  "$$",
  "",
  "```mermaid",
  "flowchart LR",
  "  A[Start] --> B{Choice}",
  "```",
  "",
  "![](p.png) [f.pdf](f.pdf)",
  "",
  "[^1]: foot",
  "",
].join("\n");

const request = {
  v: 1,
  noteId: "01990000-0000-7000-8000-000000000001",
  title: "Trip",
  text: TEXT,
  mode: "document",
  theme: {},
  appearance: "light",
  typography: {},
  attachmentSources: { "p.png": `data:image/png;base64,${imagePNGBase64}` },
  wikiLinks: [{ href: "chapter-2.xhtml" }, null],
};

test("a note becomes one well-formed XHTML element with its stylesheet and headings", async ({ page }) => {
  await page.goto("/export.html");
  await page.waitForFunction(() => "baerchenExport" in window);
  const result = await page.evaluate((r) => (window as unknown as ExportWindow).baerchenExport.xhtml(r), request);
  const parsed = await page.evaluate((xml) => {
    const doc = new DOMParser().parseFromString(xml, "application/xml");
    return { error: doc.querySelector("parsererror")?.textContent ?? null, root: doc.documentElement.localName, id: doc.documentElement.getAttribute("id") };
  }, result.xhtml);
  expect(parsed).toEqual({ error: null, root: "main", id: null });
  expect(result.xhtml.startsWith('<main xmlns="http://www.w3.org/1999/xhtml"')).toBe(true);
  expect(result.xhtml).toContain('<svg xmlns="http://www.w3.org/2000/svg"');
  expect(result.xhtml).toContain('src="data:image/svg+xml');
  expect(result.xhtml).toContain('href="chapter-2.xhtml"');
  expect(result.xhtml).toContain('<h2 id="h-2">Plan &amp; &lt;pack&gt;</h2>');
  expect(result.headings.map((h) => h.anchor)).toEqual(["h-1", "h-2"]);
  expect(result.css).toContain(".bc-export");
  expect(result.css).toContain("color-scheme:light");
  // A reader sets the text size and the page width, not the note's typography.
  expect(result.css).toMatch(/body \{ font-size: 1em; \}/);
  // A note that is not in the book is plain text: nothing that looks like a link to tap.
  expect(result.xhtml).toContain('<span class="bc-wikilink">Elsewhere</span>');
  expect(result.css).toContain(".bc-export span.bc-wikilink { color: inherit; text-decoration: none; }");
  if (process.env.EPUB_PAGE_OUT) writeFileSync(process.env.EPUB_PAGE_OUT, JSON.stringify(result));
});

test("the same formula twice does not repeat an id in the chapter", async ({ page }) => {
  await page.goto("/export.html");
  await page.waitForFunction(() => "baerchenExport" in window);
  const twice = { ...request, text: "# Twice\n\n$x$ and $x$, then $$y$$ and $$y$$\n\n```mermaid\nflowchart LR\n  A --> B\n```\n\n```mermaid\nflowchart LR\n  A --> B\n```\n", attachmentSources: {}, wikiLinks: [] };
  const result = await page.evaluate((r) => (window as unknown as ExportWindow).baerchenExport.xhtml(r), twice);
  const check = await page.evaluate((xml) => {
    const doc = new DOMParser().parseFromString(xml, "application/xml");
    const ids = [...doc.querySelectorAll("[id]")].map((e) => e.getAttribute("id")!);
    const dangling = [...doc.querySelectorAll("use")].map((u) => u.getAttribute("xlink:href") ?? u.getAttribute("href") ?? "").filter((h) => h.startsWith("#") && !ids.includes(h.slice(1)));
    return { svgs: doc.querySelectorAll("svg").length, ids: ids.length, unique: new Set(ids).size, dangling };
  }, result.xhtml);
  expect(check.svgs).toBe(4); // diagrams are pictures (data URIs), formulas are inline drawings
  expect(check.ids).toBeGreaterThan(0);
  expect(check.unique).toBe(check.ids);
  expect(check.dangling).toEqual([]);
});
