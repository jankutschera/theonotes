// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import { expect, test, type Page } from "@playwright/test";

// Link previews (C9): off by default, title on paste, the card under a lone link, Refresh Preview.
// Screens for the design review land in test-results/design/.

type Sent = { type: string; [key: string]: unknown };
type Hooks = {
  debugText(): string;
  debugInsert(text: string): void;
  debugUndo(): void;
  debugView(): { dispatch(spec: unknown): void };
  mock: { sent: Sent[]; linkPreviews: Record<string, unknown>; deliver(msg: unknown): void };
};

const URL_A = "https://example.org/field-notes";

const asked = (page: Page) =>
  page.evaluate(() => (window as unknown as { __baerchen: Hooks }).__baerchen.mock.sent.filter((m) => m.type === "requestLinkPreview"));
const text = (page: Page) => page.evaluate(() => (window as unknown as { __baerchen: Hooks }).__baerchen.debugText());

/** A teal square, drawn in the page, as the host's PNG thumbnail. */
async function open(page: Page, settings: Record<string, unknown> | null, doc = "# Reading\n\n") {
  await page.goto("/index.html?mock");
  const content = page.locator(".cm-content");
  await expect(content).toHaveAttribute("contenteditable", "true");
  await content.click();
  await page.evaluate(([d, s, url]) => {
    const canvas = document.createElement("canvas");
    canvas.width = canvas.height = 112;
    const context = canvas.getContext("2d")!;
    context.fillStyle = "#1b6573";
    context.fillRect(0, 0, 112, 112);
    context.fillStyle = "#f2e9d8";
    context.fillRect(24, 30, 64, 8);
    context.fillRect(24, 52, 64, 8);
    context.fillRect(24, 74, 40, 8);
    const hooks = (window as unknown as { __baerchen: Hooks }).__baerchen;
    hooks.mock.linkPreviews[url as string] = {
      title: "Field notes from a long walk along the northern coast, with maps",
      summary: "Three days, two ferries and one very patient notebook. What to pack, where the path floods and which café is open before eight.",
      image: canvas.toDataURL("image/png").split(",")[1],
    };
    if (s) hooks.mock.deliver({ type: "setSettings", ...(s as object) });
    hooks.debugInsert(d as string);
  }, [doc, settings, URL_A] as const);
  return content;
}

const paste = (page: Page, value: string) =>
  page.evaluate((v) => {
    const data = new DataTransfer();
    data.setData("text/plain", v);
    document.querySelector(".cm-content")!.dispatchEvent(new ClipboardEvent("paste", { clipboardData: data, bubbles: true, cancelable: true }));
  }, value);

test("off by default: pasting a link asks for nothing and shows no card", async ({ page }) => {
  await open(page, null);
  await paste(page, URL_A);
  await expect.poll(() => text(page)).toBe(`# Reading\n\n${URL_A}`);
  await page.waitForTimeout(200);
  expect(await asked(page)).toEqual([]);
  await expect(page.locator(".cm-bc-linkcard")).toHaveCount(0);
});

for (const appearance of ["light", "dark"] as const) {
  test(`pasting titles the link and shows its card (${appearance})`, async ({ page }, info) => {
    const content = await open(page, {
      linkPreviews: true, appearance,
      ...(appearance === "dark" && {
        theme: {
          "--bc-color-bg": "#1c1c1e", "--bc-color-text": "#e8e8ea", "--bc-color-secondary": "#a1a1a8",
          "--bc-color-table-border": "#48484c", "--bc-color-link": "#82c9d4", "--bc-color-accent": "#82c9d4",
        },
      }),
    });
    if (appearance === "dark") await page.evaluate(() => { document.body.style.background = "#1c1c1e"; });
    await paste(page, URL_A);
    await expect.poll(() => text(page)).toContain("[Field notes from");
    await page.keyboard.press("End");
    await page.keyboard.type("\n\nNext paragraph keeps its place.");
    const card = page.locator(".cm-bc-linkcard");
    await expect(card).toHaveCount(1);
    await expect(card.locator("img")).toHaveJSProperty("complete", true);
    // The card stays with its link when text is typed after it.
    const next = page.locator(".cm-line", { hasText: "Next paragraph" });
    await expect.poll(async () => (await card.boundingBox())!.y < (await next.boundingBox())!.y).toBe(true);
    await page.screenshot({ path: `test-results/design/link-card-${appearance}-${info.project.name}.png` });
    // The note's text is the Markdown, never the card's words.
    await expect.poll(() => text(page)).toBe(
      `# Reading\n\n[Field notes from a long walk along the northern coast, with maps](${URL_A})\n\nNext paragraph keeps its place.`,
    );
    await expect(content).toBeVisible();
    await card.getByRole("button", { name: "Refresh Preview" }).click();
    await expect.poll(async () => (await asked(page)).at(-1)).toMatchObject({ mode: "refresh", url: URL_A });
  });
}

test("narrow screen: the card stays inside the text column", async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 640 });
  await open(page, { linkPreviews: true }, `# Reading\n\n${URL_A}\n\nmore`);
  const card = page.locator(".cm-bc-linkcard");
  await expect(card).toHaveCount(1);
  const box = (await card.boundingBox())!;
  expect(box.x + box.width).toBeLessThanOrEqual(320);
  // The words keep most of a narrow card.
  expect((await card.locator(".cm-bc-linkcard-words").boundingBox())!.width).toBeGreaterThan(box.width / 2);
  await expect(card.locator(".cm-bc-linkcard-image")).toHaveCSS("width", "40px");
  await page.screenshot({ path: "test-results/design/link-card-narrow.png" });
});

test("a click on the card opens the link without moving the caret", async ({ page }) => {
  await open(page, { linkPreviews: true }, `# Reading\n\n${URL_A}\n\nmore`);
  await page.locator(".cm-bc-linkcard-open").click();
  await expect
    .poll(() => page.evaluate(() => (window as unknown as { __baerchen: Hooks }).__baerchen.mock.sent.filter((m) => m.type === "openLink")))
    .toEqual([{ type: "openLink", noteId: "mock-note", kind: "url", target: URL_A, newWindow: false }]);
  await page.keyboard.type("!");
  await expect.poll(() => text(page)).toBe(`# Reading\n\n${URL_A}\n\nmore!`);
});
