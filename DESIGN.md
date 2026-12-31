# Theo Notes interface

Read this before changing a screen. The writing surface gets the strongest title. A person returning to a note should recognise the sidebar destination, scan straight down the titles and pick up the same sentence in the editor. Keep controls where platform users expect them.

## Colour roles

The executable source is [ThemeCatalog](Packages/TheoNotesCore/Sources/TheoNotesCore/Appearance/ThemeCatalog.swift) and its [theme files](Packages/TheoNotesCore/Sources/TheoNotesCore/Resources). Resolve through ThemeResolver once per appearance. The table records the defaults. Never paste its hex values into views.

| Shell role | Theo Teal · light | Theo Dark · dark | Use |
| --- | --- | --- | --- |
| background | #FFFFFF | #252220 | page and Mac list |
| text | #2B2B2B | #E5E1DC | title and body |
| secondary-text | #6A6A6A | #B6B2AE | excerpts and dates |
| accent | #1B6573 | #82C9D4 | interactive text, pinned state |
| on-accent | #FFFFFF | #252220 | foreground on opaque theme accent |
| selection | #E3EFF1 | #263A3C | theme selection only |
| selection-text | #2B2B2B | #E5E1DC | its foreground |
| separator | #E2DED7 | #4A4640 | decorative hairline |
| search-highlight | #FFD60A73 | #FFD60A4D | match overlay on the page |

- Mac views read ShellPalette. Use native selection and paired text. Use labelColor for both text roles on inactive selection and alternateSelectedControlTextColor when focused. Underline matches over selection. Keep system sidebar material except for opaque themes and Reduce Transparency. Native filled controls use paired AccentColor and OnAccentColor assets. Dark Mac control fill #2B7A89 supports white glyphs. Never use it for small text on graphite.
- iPhone and iPad use system labels, backgrounds and materials with resolved theme tint. MobileSurface owns default dark sidebar #191715, list #1F1C1A and detail #252220. Other themes retain system chrome. MobileNoteRow.metadata uses primary at 65% on the native list, full strength with Increase Contrast. Unselected rows let the list surface show through. Keep the system background for the selected note. On that accent fill, title, preview, date and icons use white or black, whichever contrasts more with the accent (`MobileNoteRow.selectedTextColor`); search matches sit on opaque yellow with black text. The editor takes the resolved editor tokens via the bridge. Keep the fallback in [theme.ts](web/editor/src/editor/theme.ts) covered by the theme parity test.
- Check actual foreground and background pairs after compositing. Target 4.5:1 for normal text and 3:1 for large text, controls and focus indicators. Check selected, disabled, increased contrast and custom themes separately. Include a symbol or text for every state indicated by colour.

## Type and layout

Use the system face and semantic text styles in chrome. Follow Dynamic Type, including multiline titles at accessibility sizes. Preserve custom editor fonts, zoom, relative dates on Mac, preview preferences, lock redaction and search highlighting. Status symbols trail the title. On mobile, keep dates trailing through XL, then move them below the preview.

| Role | Mac | iPhone and iPad |
| --- | --- | --- |
| Sidebar destination | system Label | system Label |
| Note title | title3 semibold | headline |
| Preview | body | subheadline |
| Date and type | caption | caption |
| Default writing size / leading | 16 / 1.6 | 17 / 1.65 |
| Paragraph gap / indent | 0.4 em / 0 | 0.5 em / 0 |

Default writing measure is 720 CSS pixels maximum. Mirror the 52 px control gutter on wide pages. At widths up to 480 px keep the controls and use a 16 px right inset. Use [TypographySettings](Packages/TheoNotesCore/Sources/TheoNotesCore/Appearance/TypographySettings.swift) and [MobilePreferences](Apps/TheoNotesIOS/Sources/MobilePreferences.swift) for user settings. Use H1–H6 ratios of 1.75, 1.4, 1.25, 1.1, 1 and 1 relative to body size. Set heading scale once in [typography.ts](web/editor/src/editor/features/typography.ts) for the line, badge and fold control. Never alter the Markdown to create visual space.

| Space | Points | Use |
| --- | ---: | --- |
| tight | 4 | title to preview, related glyphs |
| small | 8 | row breathing room, related actions |
| medium | 12 | content to accessory, search inset |
| regular | 16 | pane content inset |
| section | 24 | independent groups |
| page | 32 | editor top inset at default zoom |

Use platform list insets, window margins, safe areas and control sizes first. Native controls own their radius. Use 6 pt on thumbnail masks and 8 pt on active formatting backgrounds. Flat list and page at rest, system material for toolbars, system elevation for popovers and sheets. Avoid per-row shadows.

## Interaction contract

| Intent | Component and constraint |
| --- | --- |
| Browse | NavigationSplitView, List, Section, Label and badge. Preserve focus, selection, keyboard movement and drag targets. Collapse to the content column on compact screens. |
| Find | Mac NSSearchField bridge for Escape, Down and focus requests. Mobile searchable. Use existing Quick Open for keyboard commands. |
| Write | CodeMirror inside WKWebView. Keep heading controls reachable and aligned. Preserve selection, caret and keyboard clearance. |
| Change preferences | Settings, TabView, grouped Form, Picker, Toggle and Slider. Keep palette swatches adjacent to text names. |
| Act and recover | Button, Menu, context menu, swipe actions and confirmationDialog or alert for destructive actions. Keep recovery visible until resolved. Use SF Symbols with accessible names. |

Use system transitions. No entrance sequence, bouncing dates or decorative scroll motion. For a local change, use one short transition up to 180 ms, immediate with Reduce Motion. Give custom touch targets 44 × 44 pt and keep the edge swipe clear.

For review, compare the same notes and selection in light and dark on all three devices. Check a long title, an empty or locked note, search hits, large text, keyboard navigation, VoiceOver and Reduce Motion. Run the project tests and inspect the screenshots before updating visual baselines.
