// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

// Render framed store screenshots: real captures + a headline on a brand background, in Apple's exact sizes.
// Usage: node tools/store-assets/frame.mjs <config.json>
// Writes <out>/<name>.png plus <out>/meta/<name>.json (measured layout) and <out>/meta/<name>.plate.png (the pixels
// behind the headline, without the text) for check.py. Playwright comes from web/editor (run scripts/bootstrap.sh).
import { createRequire } from "node:module";
import { readFileSync, mkdirSync, writeFileSync } from "node:fs";
import { dirname, resolve, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const require = createRequire(join(here, "../../web/editor/package.json"));
const { chromium } = require("@playwright/test");

// Apple screenshot specifications (developer.apple.com/help/app-store-connect/reference/app-information/
// screenshot-specifications, read 2026-12-07): iPhone 6.9" large display 1320x2868, iPad 13" 2064x2752, Mac 2880x1800.
export const TARGETS = {
  "iphone-6.9": { width: 1320, height: 2868, bezel: 22, radius: 120, font: 96 },
  "ipad-13": { width: 2064, height: 2752, bezel: 26, radius: 70, font: 104 },
  "mac": { width: 2880, height: 1800, bezel: 0, radius: 24, font: 92 },
};

const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);

function page(shot, target, cfg, captureUrl) {
  const bg = shot.background ?? cfg.background ?? "#1B6573";
  const fg = shot.text ?? cfg.text ?? "#FFFFFF";
  const font = cfg.font ?? '-apple-system, "SF Pro Display", system-ui, sans-serif';
  const pad = Math.round(target.width * 0.07);
  return `<!doctype html><meta charset="utf-8"><style>
html,body{margin:0;width:${target.width}px;height:${target.height}px;overflow:hidden;background:${bg}}
body{display:flex;flex-direction:column;align-items:center;box-sizing:border-box;padding:${pad}px ${pad}px ${Math.round(pad * 0.6)}px}
h1{margin:0 0 ${Math.round(pad * 0.7)}px;font:700 ${target.font}px/1.12 ${font};color:${fg};text-align:center;letter-spacing:-0.01em;max-width:92%;text-wrap:balance}
#box{flex:1;min-height:0;width:100%;display:flex;align-items:flex-start;justify-content:center}
#dev{background:#0B0B0C;padding:${target.bezel}px;border-radius:${target.radius}px;box-shadow:0 30px 90px rgba(0,0,0,.35);line-height:0}
#dev img{border-radius:${Math.max(target.radius - target.bezel, 12)}px;display:block}
</style><h1>${esc(shot.headline)}</h1><div id="box"><div id="dev"><img src="${captureUrl}"></div></div>`;
}

export async function frame(configPath) {
  const cfg = JSON.parse(readFileSync(configPath, "utf8"));
  const base = dirname(resolve(configPath));
  const out = resolve(base, cfg.out ?? "store-assets");
  mkdirSync(join(out, "meta"), { recursive: true });
  const browser = await chromium.launch();
  try {
    for (const shot of cfg.shots) {
      const target = TARGETS[shot.target];
      if (!target) throw new Error(`${shot.name}: unknown target "${shot.target}" (use ${Object.keys(TARGETS).join(", ")})`);
      const p = await browser.newPage({ viewport: { width: target.width, height: target.height }, deviceScaleFactor: 1 });
      await p.setContent(page(shot, target, cfg, "data:image/png;base64," + readFileSync(resolve(base, shot.capture)).toString("base64")));
      const geo = await p.evaluate(async (bezel) => {
        const img = document.querySelector("img"), box = document.getElementById("box");
        await img.decode();
        const b = box.getBoundingClientRect();
        const scale = Math.min((b.width - 2 * bezel) / img.naturalWidth, (b.height - 2 * bezel) / img.naturalHeight);
        img.style.width = img.naturalWidth * scale + "px";
        img.style.height = img.naturalHeight * scale + "px";
        const r = img.getBoundingClientRect(), h = document.querySelector("h1").getBoundingClientRect();
        const style = getComputedStyle(document.querySelector("h1"));
        // Any CSS colour syntax to 8-bit sRGB + alpha, as the browser paints it.
        const ctx = Object.assign(document.createElement("canvas"), { width: 1, height: 1 }).getContext("2d");
        ctx.fillStyle = style.color; ctx.fillRect(0, 0, 1, 1);
        const [cr, cg, cb, ca] = ctx.getImageData(0, 0, 1, 1).data;
        return {
          capture: { x: r.x, y: r.y, width: r.width, height: r.height, naturalWidth: img.naturalWidth, naturalHeight: img.naturalHeight, scale },
          headline: { x: h.x, y: h.y, width: h.width, height: h.height, color: `rgba(${cr}, ${cg}, ${cb}, ${(ca / 255).toFixed(3)})`, fontSize: parseFloat(style.fontSize), fontWeight: Number(style.fontWeight) },
        };
      }, target.bezel);
      const file = join(out, `${shot.name}.png`);
      await p.screenshot({ path: file, type: "png" });
      await p.addStyleTag({ content: "h1{color:transparent!important}" });
      const h = geo.headline;
      await p.screenshot({ path: join(out, "meta", `${shot.name}.plate.png`), clip: { x: Math.floor(h.x), y: Math.floor(h.y), width: Math.ceil(h.width), height: Math.ceil(h.height) } });
      writeFileSync(join(out, "meta", `${shot.name}.json`), JSON.stringify({ target: shot.target, width: target.width, height: target.height, ...geo }, null, 2) + "\n");
      await p.close();
      console.log(file);
    }
  } finally {
    await browser.close();
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  if (process.argv.length !== 3) { console.error("usage: node tools/store-assets/frame.mjs <config.json>"); process.exit(2); }
  await frame(process.argv[2]);
}
