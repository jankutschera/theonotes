// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import { expect, test, type Page } from "@playwright/test";

// What the hosts are told while the user types and reads (`completionState`, `currentHeading`), the
// table column alignment from the cell menu, and the image resize snap. Screens for the design
// review land in test-results/design/.

type Sent = { type: string; [key: string]: unknown };
type Hooks = {
  debugInsert(text: string): void;
  debugText(): string;
  debugView(): { dispatch(spec: unknown): void; scrollDOM: HTMLElement };
  mock: { sent: Sent[]; deliver(msg: unknown): void };
};

const sent = (page: Page, type: string) =>
  page.evaluate((t) => (window as unknown as { __baerchen: Hooks }).__baerchen.mock.sent.filter((m) => m.type === t), type);
const last = async (page: Page, type: string) => (await sent(page, type)).at(-1);

async function openWith(page: Page, doc: string, caret = doc.length) {
  await page.goto("/index.html?mock");
  const content = page.locator(".cm-content");
  await expect(content).toHaveAttribute("contenteditable", "true");
  await content.click();
  await page.evaluate(([d, c]) => {
    const hooks = (window as unknown as { __baerchen: Hooks }).__baerchen;
    hooks.debugInsert(d as string);
    hooks.debugView().dispatch({ selection: { anchor: c as number }, scrollIntoView: true });
  }, [doc, caret] as const);
  return content;
}

test("typing a tag or wiki link is reported, and its end", async ({ page }) => {
  await openWith(page, "note ");
  await expect.poll(() => last(page, "completionState")).toEqual({ type: "completionState", noteId: "mock-note" });
  await page.keyboard.type("#wo");
  await expect.poll(() => last(page, "completionState")).toMatchObject({ kind: "tag" });
  await page.keyboard.type(" [[Pl");
  await expect.poll(() => last(page, "completionState")).toMatchObject({ kind: "wikiLink" });
  await page.keyboard.type("an]] ");
  await expect.poll(async () => (await last(page, "completionState"))!.kind).toBeUndefined();
});

test("the current heading follows the caret while it is on screen, else the top line", async ({ page }) => {
  const doc = ["# One", ...Array(60).fill("text"), "## Two", ...Array(60).fill("text"), "## Three", ...Array(60).fill("text")].join("\n");
  await openWith(page, doc, 0);
  await expect.poll(() => last(page, "currentHeading")).toMatchObject({ index: 0 });
  // Scrolled to the bottom, the caret at the top is off screen.
  await page.evaluate(() => {
    const { scrollDOM } = (window as unknown as { __baerchen: Hooks }).__baerchen.debugView();
    scrollDOM.scrollTop = scrollDOM.scrollHeight;
  });
  await expect.poll(() => last(page, "currentHeading")).toMatchObject({ index: 2 });
  await page.evaluate((at) => (window as unknown as { __baerchen: Hooks }).__baerchen.debugView()
    .dispatch({ selection: { anchor: at }, scrollIntoView: true }), doc.indexOf("## Two") + 3);
  await expect.poll(() => last(page, "currentHeading")).toMatchObject({ index: 1 });
});

test("the cell menu carries the alignment and Align Column changes the grid", async ({ page }) => {
  const doc = "Prices\n| Item | Price |\n|---|---|\n| Apples | 3 |\n| Kiwis | 12 |\nend";
  const content = await openWith(page, doc, 0);
  const cell = content.locator('.bc-cell[data-row="1"][data-column="1"]');
  await cell.hover();
  await cell.locator(".bc-cell-menu").click();
  const menu = (await last(page, "tableMenu"))!;
  expect(menu.alignment).toBeUndefined();
  await page.evaluate((menuId) => (window as unknown as { __baerchen: Hooks }).__baerchen.mock
    .deliver({ type: "applyCommand", name: "tableAlignColumn", args: { alignment: "right", menuId } }), menu.menuId as string);
  await expect.poll(() => cell.evaluate((el) => getComputedStyle(el).textAlign)).toBe("right");
  await cell.hover();
  await cell.locator(".bc-cell-menu").click();
  expect((await last(page, "tableMenu"))!.alignment).toBe("right");
  // One ⋯ glyph, and not on top of the right-aligned value.
  const button = cell.locator(".bc-cell-menu");
  expect(await button.evaluate((el) => getComputedStyle(el, "::after").content)).toBe("none");
  expect((await button.boundingBox())!.x - (await cell.boundingBox())!.x).toBeLessThan(4);
  await page.screenshot({ path: "test-results/design/edt-w1-table-aligned.png" });
});

for (const scheme of ["light", "dark"] as const) {
  test(`dragging an image's corner snaps to half the line and says so (${scheme})`, async ({ page }) => {
    await page.emulateMedia({ colorScheme: scheme });
    const content = await openWith(page, "A photo\n![](photo.png)\nand more text under it.", 0);
    if (scheme === "dark") {
      await page.evaluate(() => (window as unknown as { __baerchen: Hooks }).__baerchen.mock.deliver({
        type: "setSettings", appearance: "dark",
        theme: { "--bc-color-bg": "#1c1c1e", "--bc-color-text": "#f2f2f7", "--bc-color-popup-bg": "#2c2c2e", "--bc-color-popup-text": "#f2f2f7" },
      }));
    }
    const image = content.locator("img.cm-bc-attachment-img");
    // The mock host serves no bytes: stand in a picture of known size.
    await image.evaluate(async (img: HTMLImageElement) => {
      const canvas = document.createElement("canvas");
      canvas.width = 1200;
      canvas.height = 700;
      const g = canvas.getContext("2d")!;
      const sky = g.createLinearGradient(0, 0, 0, 700);
      sky.addColorStop(0, "#7fb2e5");
      sky.addColorStop(1, "#f4e3c1");
      g.fillStyle = sky;
      g.fillRect(0, 0, 1200, 700);
      img.src = canvas.toDataURL();
      await img.decode();
    });
    await image.hover();
    const handle = content.locator(".cm-bc-attachment-resize");
    const box = (await handle.boundingBox())!;
    const picture = (await image.boundingBox())!;
    const line = await content.locator(".cm-line").first().evaluate((el) => {
      const style = getComputedStyle(el);
      return el.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight);
    });
    const x = box.x + box.width / 2;
    const y = box.y + box.height / 2;
    await page.mouse.move(x, y);
    await page.mouse.down();
    // Five pixels off half the line: snaps.
    await page.mouse.move(x - (picture.width - line / 2) + 5, y);
    const readout = content.locator(".cm-bc-attachment-size");
    await expect(readout).toHaveText("50%");
    await page.screenshot({ path: `test-results/design/edt-w1-image-snap-${scheme}.png` });
    // With Option held the width is free.
    await page.keyboard.down("Alt");
    await page.mouse.move(x - (picture.width - line / 2) + 6, y);
    await expect(readout).toHaveText(/ px$/);
    await page.keyboard.up("Alt");
    await page.mouse.move(x - (picture.width - line / 2) + 4, y);
    await page.mouse.up();
    await expect(readout).toHaveCount(0);
    const width = await page.evaluate(() => /"width":"(\d+)"/.exec((window as unknown as { __baerchen: Hooks }).__baerchen.debugText())?.[1]);
    expect(Number(width)).toBe(Math.round(line / 2));
  });
}
