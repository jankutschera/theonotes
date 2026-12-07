---
name: store-assets
description: Turn real app captures into framed App Store screenshots (iPhone 6.9", iPad 13", Mac) with a headline, then check them and the launch copy before upload. Use when asked for store screenshots, App Store images, framed screenshots, or to check screenshots or launch copy before a release.
---

# Store assets

Two scripts. Neither uploads anything.

- `frame.mjs` renders each real capture on a brand background with a headline, at Apple's exact size.
- `check.py` prints one plain line per problem and exits 1 if there is any.

Nothing here is tied to one app: the app name, paths, colours and headlines come from a config file.

## Setup

Run `scripts/bootstrap.sh` once in this repo; `frame.mjs` uses the Playwright pinned in `web/editor`. If Chromium is
missing: `pnpm --dir web/editor exec playwright install chromium`. `check.py` needs only Python 3.

## 1. Captures

Use real screens of the app, at least as large as the target, so nothing is upscaled:

- iPhone: an iPhone 17 Pro Max simulator gives 1320x2868. iPad: an iPad Pro 13-inch simulator gives 2064x2752.
  `xcrun simctl io <udid> screenshot shot.png` takes them headless; `xcrun simctl status_bar <udid> override --time 9:41`
  cleans the status bar. Use your own simulator, not one another session has booted.
- Mac: a Retina window capture 2880 wide or more. That needs the app on screen, so ask the owner first.

## 2. Config

A JSON file; every path is relative to it. Another app (for example Tamala) keeps its own config in its own repo.

```json
{
  "app": "Theo Notes",
  "out": "framed",
  "background": "#1B6573",
  "text": "#FFFFFF",
  "font": "-apple-system, \"SF Pro Display\", system-ui, sans-serif",
  "shots": [
    { "name": "iphone-01-library", "target": "iphone-6.9", "capture": "captures/iphone-library.png", "headline": "All your notes, one calm list" }
  ]
}
```

Targets: `iphone-6.9` (1320x2868), `ipad-13` (2064x2752), `mac` (2880x1800), from Apple's screenshot specifications
(App Store Connect help, "Screenshot specifications", read 2026-12-07). A shot may override `background` and `text`.
Theo Notes uses its accent colour `#1B6573` (`Apps/TheoNotesIOS/Assets.xcassets/AccentColor.colorset`) and the system font.

Headlines: short, plain, about what the screen shows. No health or medical claims. When naming other apps, never name
one alone: list it with several others.

## 3. Render and check

```bash
node tools/store-assets/frame.mjs path/to/store-assets.json
python3 -I tools/store-assets/check.py shots path/to/framed
python3 -I tools/store-assets/check.py copy launch.md --source README.md --source site-copy.md
```

`frame.mjs` also writes `framed/meta/<name>.json` (the measured layout) and `<name>.plate.png` (the background behind
the headline). The checker needs both.

Screenshot checks: exact size for the target, no alpha channel, capture not upscaled, the app UI covers at least 30%
of the canvas, headline contrast against the real pixels behind it (WCAG AA: 3:1 for large text, 4.5:1 otherwise).

Launch copy is Markdown with one `## <field>` section per field, for example `## App Store subtitle`, `## X`,
`## Product Hunt tagline`; `check.py` without arguments lists them. Each section must fit its limit, and every number
in it must appear in one of the `--source` files.

Fix every line `check.py` prints, render again, and check again until it prints `ok`.

## Link previews, Product Hunt and X images

The MIT skill `abdiraimov-otabek/claude-code-og-image-skill` makes 1200x630 link previews, a Product Hunt gallery and
an X header. It is not copied into this repo: it installs its own Playwright copy, its wallpapers carry a licence that
forbids redistributing them on their own (so they cannot ship in a GPL repo), and its Mac window capture needs the app
on screen. Install it in your own skills folder if you need those images, and bring your own captures.

## Test

`python3 -I tools/store-assets/test_check.py` (also part of `scripts/test-all.sh`). A worked example with real captures is in `tools/store-assets/demo/README.md`.
