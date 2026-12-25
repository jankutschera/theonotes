# Theo Notes design audit · 24 December 2026

**Recommendation.** Keep Theo Teal and the native library. Start with how the eye moves from the list to a page. The app has 18 themes and uses native components extensively. The same preview can still be easy to read in the editor, faint in the list and weaker again when selected. A new kit would leave that problem in place.

### Decisions for Jan · all five changes approved on 25 December

- Soll Petrol die Akzentfarbe bleiben? Ich würde es behalten.
- Lieber mehr Notizen oder größere Titel auf dem Mac? Ich empfehle die größeren Titel.
- Sollen die Ecken dem System folgen? Ich würde nur Vorschaubilder leicht abrunden.
- Passt das Datum rechts neben den Titeln auf dem iPhone? Bei großer Schrift bleibt es unten.

## Changes ranked by visible impact

| Rank | Reading task and evidence | Change and trade-off |
| --- | --- | --- |
| 1 | Find a note on the phone. A leading pin shifts the first title, every date costs a line and the preview is #7F7F7F on white, or 4.00:1. On iPad the selected row adds a grey background. | [MobileNoteRow](../../Apps/TheoNotesIOS/Sources/MobileNoteRow.swift) aligns titles and moves status and dates to the trailing edge. Dates drop below the preview above XL. Empty subtitles take no line. Keep the locked placeholder. Use the primary label at 65% for metadata, full strength with Increase Contrast. Long titles have less space beside dates. |
| 2 | Read and edit on a narrow screen. At 390 CSS px, the left heading and folding controls have a 52 px empty mirror on the right. H1 was only 14% larger than H2. | Keep the left controls, use 16 px on the right through 480 px, gain 36 px of text measure (286 → 322). H1 rises from 1.6 to 1.75 em against 1.4 em H2, including the badge and fold control. Long H1 lines can wrap earlier on desktop. |
| 3 | Scan a Mac list while writing. The selected preview measured 3.72:1 in light and 4.16:1 in dark. The preview and relative date compete with small titles. | [NoteRow](../../Apps/TheoNotesMac/Sources/Library/NoteRow.swift) uses title3 semibold, body previews, 4 pt gaps and 8 pt vertical padding. Inactive selection uses system label for both lines, differentiated by size and weight. Search and inbox controls get 12 pt side insets. Fewer rows fit on short windows. |
| 4 | Follow a note across the dark split view. Black rows visibly interrupt the warm list and page at the last note. | [MobileLibraryView](../../Apps/TheoNotesIOS/Sources/MobileLibraryView.swift) lets the existing list surface show through the unselected notes and Next Up row. Keep native selection and the original actions. |
| 5 | Locate a filter. The Mac sidebar can present twelve fixed destinations as one uninterrupted run. Some destinations use different symbols on mobile. | [SidebarView](../../Apps/TheoNotesMac/Sources/Library/SidebarView.swift) groups destinations, filters and file actions with native sections. The commands still use the same flat order. Align Notes, Today and To Do symbols on mobile. The separate expand button on nested tags grows from 32 to 44 pt. |

## Same note, same hardware

Open either image at full size. The Mac main view includes sidebar, list and editor together. On iPhone the list and open note are separate screens. Settings is a control comparison.

| Surface | Before | Draft |
| --- | --- | --- |
| Mac · library · light | ![Mac · library, light, before](images/before/mac-light.png) | ![Mac · library, light, after](images/after/mac-light.png) |
| Mac · library · dark | ![Mac · library, dark, before](images/before/mac-dark.png) | ![Mac · library, dark, after](images/after/mac-dark.png) |
| iPhone · list · light | ![iPhone · list, light, before](images/before/phone-light.png) | ![iPhone · list, light, after](images/after/phone-light.png) |
| iPhone · list · dark | ![iPhone · list, dark, before](images/before/phone-dark.png) | ![iPhone · list, dark, after](images/after/phone-dark.png) |
| iPhone · writing · light | ![iPhone · writing, light, before](images/before/reader-light.png) | ![iPhone · writing, light, after](images/after/reader-light.png) |
| iPhone · writing · dark | ![iPhone · writing, dark, before](images/before/reader-dark.png) | ![iPhone · writing, dark, after](images/after/reader-dark.png) |
| iPad · split view · light | ![iPad · split view, light, before](images/before/pad-light.png) | ![iPad · split view, light, after](images/after/pad-light.png) |
| iPad · split view · dark | ![iPad · split view, dark, before](images/before/pad-dark.png) | ![iPad · split view, dark, after](images/after/pad-dark.png) |
| Mac · appearance · light | ![Mac · appearance, light, before](images/before/settings-light.png) | ![Mac · appearance, light, after](images/after/settings-light.png) |
| Mac · appearance · dark | ![Mac · appearance, dark, before](images/before/settings-dark.png) | ![Mac · appearance, dark, after](images/after/settings-dark.png) |

### Capture method

**Live follow-up plan, 25 December.** I will open only the Debug Theo Notes Dev window with the eight synthetic notes in an isolated temporary library, the test windows and fresh iPhone and iPad simulators. Only the Dev window will be captured.

**Original headless comparison, 24 December.** No screen recording, personal library or visible windows. A local Swift Testing harness hosted the real MainWindow in an offscreen NSHostingView with a 1280 × 800 pt frame (1280 × 852 PNG including the top inset), using the existing Reduce Transparency appearance flag. AppKit does not cache the remote web layer. The harness placed WKWebView.takeSnapshot at its own converted frame in that bitmap. SettingsView used the existing offscreen UISnapshot helper at 500 × 610 pt. **Mac capture limitation.** The content bitmap omits the scene toolbar and the system vibrancy compositor. The selected Notes sidebar item renders black and the dark sidebar labels lose contrast in the bitmap. See the live window below for the system fill and labels. Use these images for geometry and the actual list, inactive note selection and page, and do not score sidebar colour from them. On iOS 27, xcrun simctl bootstatus, ui appearance, launch and io screenshot ran against fresh iPhone 17 Pro and 13-inch iPad Pro simulators, each in portrait. The UI-test launch path used isolated libraries. The only capture hooks were local and removed before commit.

<details>
<summary>Exact synthetic note bodies, in descending order</summary>

Each JSON string is one note. The first creation is 21 Dec 2026 at 12:00 UTC, then one day earlier for each note. Pin the first and select it for all editor images. Leave the phone list in Notes.

```json
[
  "# The winter garden\n\nThe first frost arrived before sunrise. Only the rosemary still held its colour.\n\n## Field notes\n\nThe glasshouse faces east. By nine the light reaches the last row of pots.\n\n- [x] Collect the seed heads\n- [ ] Sketch the north wall\n- [ ] Label the cuttings\n\n#garden #journal",
  "Saturday market\nBlood oranges, flat parsley and a loaf of rye. #home",
  "Reading list\nStart with the chapter on coastal paths. #books",
  "Studio lighting\nMove the work table closer to the north window. #studio",
  "A walk by the river\nTwo herons at the bend beyond the old mill. #journal",
  "Seed exchange\nBring envelopes for the sweet peas. #garden",
  "January plans\nLeave the first weekend free for a day in the hills. #home",
  "Print proofs\nCompare the warm and natural papers in daylight. #studio"
]
```

</details>

## Design review

- **Taste.** The website composition and browser gates do not apply to native windows. I used the small-scale scan and hierarchy checks on the images. Before, the Next Up actions compete with the pinned title and the phone date repeats as a third baseline down the whole screen. A single leading title axis and fewer date lines give the list a clearer rhythm. Leave the prominent task actions intact until tested with task-heavy users.
- **Hallmark.** Keep the recognisable teal links, warm graphite page, system typography and functional gutter. The small status marks carry meaning. Remove the empty mirrored gutter at narrow widths. Keep setting swatches next to theme names and let the system own the segmented control. No marketing treatments in the workspace.
- **Impeccable critique.** The return-to-note task starts with identifying a title, then matching it to the open document. Mobile status moved out of that scan path. In the Mac list, stronger selected text supports resuming a note. The sidebar still has many destinations for an eight-note library. Settings has a clear system group for appearance and named icon choices. Leave its layout alone.

### Impeccable native audit

Scores are a reviewer’s assessment out of four for each dimension. They are not user research or accessibility certification.

| Area | Draft | Reason and remaining check |
| --- | ---: | --- |
| Accessibility | 3 | Clearer metadata, labelled pin, larger nested-tag control, preserved preview redaction. Check real VoiceOver traversal and selected text with different system accents. |
| Performance | 3 | No new framework or image decode work. Exercise long lists and attachments on an older phone. |
| Appearance | 3 | Shared title scale and warm surfaces. The headless bitmap cannot show Mac sidebar vibrancy. |
| Platform conventions | 3 | Native sections, settings and selection. The custom floating toolbar overlaps content while scrolling. |
| Adaptivity | 3 | Reflow on narrow editors and larger text. Exercise split multitasking, long translated dates and every status icon together. |

Headless visual review covered both modes of each pair. The editor had WebKit tests. Mac sidebar controls and the mobile tag tree also had a source review. A nested tag is outside this fixture. Additional coverage could include focus traversal with Reduce Motion and Increase Contrast.

### Impeccable follow-up · 25 December

Taste and Hallmark are web skills and do not cover native SwiftUI screens. The native review uses Impeccable’s hierarchy, readability, control and accessibility checks. On the embedded web editor, I also checked the heading hierarchy and spacing against the phone and desktop captures.

| Screen | Critique | Audit |
| --- | --- | --- |
| Mac list | The title now leads even when the preview and date use the same ink. The shorter viewport fits fewer notes. | Inactive selected preview measures 11.60:1 in light and 7.35:1 in dark. The locked row suppresses its preview and thumbnail. |
| Mac sidebar | The gaps separate Notes and Inbox from filters and file actions. Notes has a grey selection, teal icon and bold label. The counters are quieter than the destination names. | The live window shows dark labels on light and light labels on dark. The toolbar appears in both. The focus test passed from the sidebar to the list. |
| iPhone list | The title column stays aligned under Next Up, even for the pinned note. The floating shortcuts still cross a preview while scrolling. | Standard-size dates share the title row. Larger sizes move the date below. Preview contrast is 7.00:1 and 7.83:1 on the two default surfaces. |
| Editor | The page title stands out from Field notes. At phone width the first paragraph has more room without displacing the fold controls. | The 1.75 em title and 1.4 em section use the same scale in both modes. At 480 px and below the right inset is 16 px. WebKit coverage checks the heading and gutter geometry. |
| iPad dark split | The last row flows into the warm list surface. The selected row remains distinct from both its neighbours and the editor. | The selected preview measures 5.85:1. The native selection fill is preserved by applying the clear background only to unselected rows. |

#### Compact sidebar · 25 December

On the iPhone 17 Pro simulator, the extra section pushed Trash under the floating Library Options menu. The empty library tap worked on main and failed here. Reducing section gaps alone still left the menu over the bottom rows with a tag present. In compact width, Library Options now sits in the leading navigation bar opposite Workspaces. The inline title and native compact section spacing leave more room for destinations. Regular widths keep their original toolbar placement.

The light and dark simulator captures of the separate one-tag test fixture show Archive and Trash clear of controls. All five SidebarTapsUITests passed on the phone, as did the menu and workspace test. The tagged round trip from Trash to Notes to the editor also passed in dark mode. The phone runs these tap tests in portrait, including the cases named Landscape.

#### Live Mac window · 25 December

| Light | Dark |
| --- | --- |
| [![Light Mac window with Notes selected and the toolbar visible](images/mac-live-light.png)](images/mac-live-light.png) | [![Dark Mac window with a readable sidebar and the same note open](images/mac-live-dark.png)](images/mac-live-dark.png) |

I launched the Debug Theo Notes Dev executable with an explicit temporary `--data-dir` for each appearance. Both used the eight notes above. The dates advanced by one day. I captured each 1594 × 985 window by its process and window ID with `screencapture -l`. The black selection and missing toolbar in the offscreen Mac images did not reproduce. The original comparison remains at its original size for layout review.

I read the accessibility tree of each Dev window. All eight rows exposed title, modification date and preview. The first label included “The winter garden, pinned, modified 4 days ago”. Notes and Inbox both exposed their count of eight. The toolbar named Hide Sidebar, New Note, Next Up, Note type, Info and Note Actions. The opt-in Mac accessibility tests passed for the main window and Settings. Separate label tests verified that locked notes omit their contents. The opt-in tests for Acknowledgements and App Lock returned empty accessibility trees on this branch and on main. Those windows remain unverified.

On a fresh 13-inch iPad Pro simulator, both opt-in NativeAccessibilityAuditUITests passed for selected rows. XCTest found the title, subtitle and nonempty date, verified the selected state and ran the contrast audit. The locked fixture exposed “Locked note” and hid the confidential text. I did not test spoken output or rotor order.

## Inventory at 1688b117

Theo already has a palette and some strong conventions. The missing piece is a short contract for how they meet on screen. The public checkout has CLAUDE.md pointing to AGENTS.md. Neither LESSONS.md nor docs/decisions.md was present. I used the tracked project instructions and the implementation.

Counted matches in 154 Mac and 90 iOS Swift files under Apps/TheoNotes{Mac,IOS}/Sources with git ls-tree and git show at the revision above, excluding whole-line // comments. These are **259 numeric style literals** in the categories below. Zeros count. This is a bounded count of call sites, including good uses. It excludes dimensions, indirect constants, shorthand swatches, modifiers outside the patterns, assets, test code and CSS.

| Pattern | Mac | iOS | Total |
| --- | ---: | ---: | ---: |
| Numeric .padding with optional edge | 66 | 14 | 80 |
| Numeric spacing argument | 102 | 48 | 150 |
| Numeric cornerRadius argument or modifier | 11 | 6 | 17 |
| Numeric .system(size), systemFont or monospacedSystemFont | 6 | 1 | 7 |
| Numeric Color, NSColor or UIColor constructors | 0 | 5 | 5 |

There are also 122 / 74 .font calls, one explicit Color.orange and one .shadow call per app. Mac has 14 different literal paddings and 10 stack spacings. iOS has seven and eight. The main inconsistency is local decisions about density and status placement.

- [ThemeCatalog](../../Packages/TheoNotesCore/Sources/TheoNotesCore/Appearance/ThemeCatalog.swift), ThemeResolver and 18 theme resources define nine shell and 64 editor keys per theme. [ShellPalette](../../Apps/TheoNotesMac/Sources/Appearance/ShellPalette.swift) maps to Mac chrome. [MobileSurface](../../Apps/TheoNotesIOS/Sources/MobileEditorChrome.swift) handles warm dark layers. The mobile library resolves tint at the root while search matches still use local yellow. Audit that overlay separately before reusing it on another theme.
- TypographySettings and MobilePreferences set reading preferences. Native views choose text roles. [CodeMirror typography](../../web/editor/src/editor/features/typography.ts) owns heading, gutter and paragraph geometry. Spacing and radius live mostly at the use site in the two row views, sidebar, search, formatting and preferences.
- Prefer List, Section and Label for browsing and grouped Form, Picker, Toggle and Slider for settings. Keep the Mac NSSearchField bridge for Escape, Down and focus requests. Keep separate tag expansion on touch because DisclosureGroup previously consumed a parent selection. The custom floating action strip duplicates part of a toolbar and can obscure a row while scrolling. Prototype a system bottom toolbar with the same drag and swipe actions before replacing it. Keep tag and selection behavior intact.

### Working tokens

[DESIGN.md](../../DESIGN.md) is the build brief. Defaults are Theo Teal / Theo Dark. Use the theme files as the executable source.

| Role | Light | Dark | Contrast on the default page |
| --- | --- | --- | --- |
| Page | #FFFFFF | #252220 | — |
| Body | #2B2B2B | #E5E1DC | 14.16 / 12.15 |
| Secondary | #6A6A6A | #B6B2AE | 5.41 / 7.50 |
| Interactive text | #1B6573 | #82C9D4 | 6.65 / 8.47 |

Ratios use linearised sRGB luminance and (lighter + 0.05) / (darker + 0.05). Dark Mac control fill #2B7A89 gives 4.94 with white and 3.20 on graphite. Reserve it for filled controls. These numbers describe solid theme pairs only. Native selection, translucency, high contrast and other themes need their own checks.

Use platform labels, semibold title3 / headline, body / subheadline previews and caption metadata. Use 4, 8, 12, 16, 24 and 32 pt steps. Native control corners, 6 pt thumbnail masks, 8 pt formatting highlights, flat pages, system sheets and popovers. Keep motion local, at most 180 ms and immediate with Reduce Motion.

## What the videos change here

I read both supplied summaries and full transcripts. [Watch This Before You Design Anything](https://www.youtube.com/watch?v=rXAUswb1pyM) separates a written foundation from individual jobs such as keyboard search, drawers and notifications. The useful instruction for each change is “Read DESIGN.md, name the platform control and token roles, keep the same content and compare both appearances.” Inspect the real dependency before adopting it. A toast may acknowledge a completed action. A sync problem needs persistent text and a recovery action. No new motion or blur earns its cost in the writing loop.

[Five UI Libraries](https://www.youtube.com/watch?v=K8Fwli2qd9A) compares inbox, files and dashboard examples in five kits and two appearances. The presenter likes the consistent coss navigation and stronger Align dark treatment, flags faint daisyUI text and HeroUI rounding, and reads Ant as formal. These are judgments about generated examples. They do not isolate the library from the prompt or prove which kit works for a note. Repeat the test on a real reading task, keeping the note, device and selection fixed.

**Apple.** SwiftUI and AppKit already supply the component library. Follow [Apple’s dark mode guidance](https://developer.apple.com/design/human-interface-guidelines/dark-mode) and native selection, menus, sheet, search, sidebar and form conventions. The one web surface shared today is the CodeMirror document in WKWebView. Give it the same semantic colours and a single heading scale. Leave React out of the native shell.

### Windows and Android proposal

Use the agreed [Tauri 2 frontend boundary](https://v2.tauri.app/start/frontend/) with React, **Base UI directly**, and CSS custom properties mapped from the same resolved theme keys. Keep the document in CodeMirror. Start with one vertical slice of this fixture. Use a [Combobox](https://base-ui.com/react/components/combobox) for keyboard search, [Drawer](https://base-ui.com/react/components/drawer) for narrow navigation and [Toast](https://base-ui.com/react/components/toast) for transient confirmations. Check Tab, Escape, focus return and high contrast on Windows, Back, soft keyboard, TalkBack and edge gestures on Android. Keep the active note visible as the layout changes. Pin exact versions and record licences and notices before adoption. This draft installs nothing.

Repository check on 24 December 2026. Activity signals alone do not guarantee support.

| Candidate | Evidence and decision |
| --- | --- |
| [Tauri](https://github.com/tauri-apps/tauri) | MIT or Apache-2.0, repository pushed 24 Dec. Keep stable v2. |
| [React](https://github.com/facebook/react) | MIT, [19.3.1 release](https://github.com/react/react/releases/tag/v19.3.1) on 14 Oct, repository pushed 24 Dec. |
| [Base UI](https://github.com/mui/base-ui) | MIT, [1.10.0 release](https://github.com/mui/base-ui/releases/tag/v1.10.0) on 18 Dec. The three jobs above share one primitive library. |
| [shadcn/ui](https://github.com/shadcn-ui/ui) | MIT, [CLI release](https://github.com/shadcn-ui/ui/releases) on 4 Dec. Useful examples. Copying a second layer of component styles would add another theme mapping to maintain. |
| [Vaul](https://github.com/emilkowalski/vaul#readme) | MIT, author explicitly marks it unmaintained. Exclude even if the repository shows recent activity. |
| [cmdk](https://github.com/dip/cmdk) and [Sonner](https://github.com/emilkowalski/sonner) | Both MIT. [cmdk 1.1.1](https://github.com/dip/cmdk/releases) dates to March 2025, [Sonner 2.0.8](https://github.com/emilkowalski/sonner/releases) to August 2026. Reconsider only if keyboard ranking or feedback needs exceed the primitives. |

### Website handoff

[theonotes.app](https://theonotes.app/) already uses theme-aware CSS with light-dark colours. The library picture uses a light capture while the rich editor and search examples use dark captures of other content. The App Marketing bot could pair the same library note across appearances with a theme-aware picture source. Preserve the text alternative, then check the mobile crop and colour contrast in both modes. Read-only HTML and CSS inspection, no site changes.

## Verification

I sampled the backgrounds and most frequent text pixels in preview crops of the full PNGs. Ratios are approximate because the renders include antialiasing and platform colour management. These are checks of the default rendered state. They do not cover every glyph, surface or theme.

| Preview sample · pixel region x/y, width × height | Light, before → draft | Dark, before → draft |
| --- | --- | --- |
| iPhone · unselected, 70/1285, 930 × 65 | 4.00 → 7.00 | 5.32 → 7.83 |
| iPad · selected, 80/700, 520 × 48 | 3.65 → 5.90 | 4.19 → 5.85 |
| Mac · selected, list inactive, 237/142, 263 × 12 | 3.72 → 11.60 | 4.16 → 7.35 |

On the iPhone simulator with Accessibility Large, the pinned title and multiline preview stayed readable. The existing floating strip still covers text passing underneath. Move the strip into a safe area in a separate interaction test. Check the swipe and drag shortcuts before making that change.

On 24 December I ran the project checks in parts to keep windows off the desktop.

- Core reported passing runs of 88, 2,953 and 591 Swift Testing cases, plus three XCTest cases. Opt-in integration checks kept their normal skips. The serial performance pass is tracked separately from these functional results.
- Editor typecheck and 1,283 unit tests passed. Playwright passed 291 cases, including performance. The 18 opt-in theme gallery exports were skipped. The new title and width tests failed on the original sizes. I reviewed the updated typography and table snapshots, including an older red link baseline that now shows the existing teal theme. The hidden URL test preserves the original text measure and also compares short and long destinations with identical link icons at 420 px.
- Mac Debug build and 39 tests passed across NoteListAccessibilityTests, NoteTypeSidebarTests, SettingsAppearanceTests and four focused ShellPaletteTests. The iOS simulator build passed. The first iPad review caught the transparent row hiding native selection. I limited that background to unselected notes and checked the selected row again in both modes.
- Source, licence, documentation, release dry runs, copy and name checks passed. The extension test passed its assertions after I stopped a stalled Spotlight subprocess for its dummy bundle ID. Its missing-app lookup remains unverified on this machine. The project runner references scripts/tests/test_stage2_rename.py, absent at the base revision. I continued with the remaining checks separately.

I reproduced the four outstanding performance failures in an independent checkout of main at `1688b117` on 25 December. Peak growth reached 255 MiB against 64 MiB. Listing 10,000 full records took 684 ms against 500 ms. Outline and search within 500 KB took 284 and 712 ms against 200 ms each. Both branches have identical core source. The timing runs had different machine loads and only establish that the same thresholds failed.

The original headless pass excluded tests that present windows. The 25 December follow-up includes the hosted suites. I did not run a physical device, interactive VoiceOver or end-to-end sync session. No changes to sync, storage, database, signing, dependencies or website.
