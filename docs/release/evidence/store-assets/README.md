# Store assets demo (2026-12-07)

Rendered with `tools/store-assets/frame.mjs store-assets.json` and checked with `tools/store-assets/check.py`.
Nothing here was uploaded.

| Shot | Capture | Check |
|---|---|---|
| `framed/iphone-01-library.png` | `captures/iphone-library.png`, iPhone 17 Pro Max simulator, 1320x2868, Debug build 1.3.0 | ok |
| `framed/ipad-01-library.png` | `captures/ipad-library.png`, iPad Pro 13-inch simulator, 2064x2752, Debug build 1.3.0 | ok |
| `framed/iphone-02-recipe.png` | `docs/readme/iphone-recipe.png`, 552x1200 | fails: upscaled 1.98x |
| `framed/mac-01-note.png` | `docs/readme/mac-note-dark.png`, 1440x900 | fails: upscaled 1.37x |

The two failures are expected: the README images are too small for store sizes, so the checker flags them.
Before upload they need new captures:

- iPhone note screen: a 1320x2868 simulator capture with a note open.
- Mac: a Retina window capture, 2880 wide or more. That needs the Mac app on screen, so it was not taken here.
- The simulator captures come from the Debug build, whose iPad status bar reads "Theo Notes Dev". Release captures
  should come from a Release build.

Checker output for the shots:

```
iphone-02-recipe.png: capture upscaled 1.98x (552x1200 source), will look soft; use a larger capture
mac-01-note.png: capture upscaled 1.37x (1440x900 source), will look soft; use a larger capture
```

Launch copy `launch-demo.md`, checked against `README.md` and `release-notes/1.3.0.md`:

```
docs/release/evidence/store-assets/launch-demo.md: 'app store promotional text' number 1.3 is in no source (README.md, 1.3.0.md)
docs/release/evidence/store-assets/launch-demo.md: 'x' number 1.3 is in no source (README.md, 1.3.0.md)
```

The version number is only in the release notes' file name, not in their text, so it needs a source that states it
(for example the site's download page) before the copy goes out.
