# iOS app icon source

`AppIcon.appiconset/AppIcon.png` is the Mac app icon artwork (`docs/brand/app-icon-1024.png`; origin, author and
terms in `docs/brand/PROVENANCE.md`) made opaque for the App Store on 2026-11-09 (an icon with an alpha channel is
rejected at upload): centre crop 780×780 so the artwork fills the square, resize to 1024×1024, flattened onto the
artwork's own edge colour `#FDF7E5`. iOS applies the corner mask; the filled corners lie outside it.

## App icon picker previews

`IconPreview-Theo` (the main icon, from `AppIcon.png`), `IconPreview-FlatTheo`, `IconPreview-Mark` and `IconPreview-NightGlasses` are the light 1024 px icons of the three
alternate app icons (design track, wave 2: `docs/release/evidence/1.3/des-w2/`, source `src/build.py`, author Claude
for True Brew Birdie Ltd., picked by Jan Kutschera), resized to 360 px with `sips -Z 360`. They exist because the
system gives no way to load an app icon set as an image; Settings ▸ Themes ▸ App Icon shows them. The icons are
GPL-3.0-only files as the repo; the Theo name, mark and app icons stay trademarks of True Brew Birdie Ltd.

## Alternate app icons (1.3)

`AppIcon-FlatTheo`, `AppIcon-Mark` and `AppIcon-NightGlasses` are the alternates Jan picked (icons 1, 3, 5). Single-size
1024 sets with light (opaque), dark and tinted variants, listed in `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`
(`project.yml`, iOS target). The Mac Dock versions are `Apps/TheoNotesMac/Resources/AppIcon-*.icns` (same names).
Drawn for True Brew Birdie Ltd. (design track, Claude Sonnet 5.5; picked by Jan Kutschera) from the project's own Theo
mark shapes; no third-party art, fonts or image model. GPL-3.0-only as the repo; the Theo name, mark and app icons
stay trademarks of True Brew Birdie Ltd. (`BRANDING.md`).
