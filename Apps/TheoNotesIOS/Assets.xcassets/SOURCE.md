# iOS app icon source

`AppIcon.appiconset/AppIcon.png` is the Mac app icon artwork (`docs/brand/app-icon-1024.png`; origin, author and
terms in `docs/brand/PROVENANCE.md`) made opaque for the App Store on 2026-11-09 (an icon with an alpha channel is
rejected at upload): centre crop 780×780 so the artwork fills the square, resize to 1024×1024, flattened onto the
artwork's own edge colour `#FDF7E5`. iOS applies the corner mask; the filled corners lie outside it.

## Alternate app icons (1.3)

`AppIcon-FlatTheo`, `AppIcon-Mark` and `AppIcon-NightGlasses` are the alternates Jan picked (icons 1, 3, 5). Single-size
1024 sets with light (opaque), dark and tinted variants, listed in `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`
(`project.yml`, iOS target). The Mac Dock versions are `Apps/TheoNotesMac/Resources/AppIcon-*.icns` (same names).
Drawn for True Brew Birdie Ltd. (design track, Claude Sonnet 5.5; picked by Jan Kutschera) from the project's own Theo
mark shapes; no third-party art, fonts or image model. GPL-3.0-only as the repo; the Theo name, mark and app icons
stay trademarks of True Brew Birdie Ltd. (`BRANDING.md`).
