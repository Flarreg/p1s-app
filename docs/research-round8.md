# Research for round 8 (2026-12-22)

Everything read and measured before the round 8 fixes, organised by the
reviewer's 10 categories, then subcategory, then sub-part. Each sub-part has:
what the sources say, what PrintDeck does today (from the code or the round 7
screenshots), and a candidate fix. Nothing in the candidate lists is built
until the research is finished (the user's rule, 2026-12-22 12:25 PM PT).
"Applied" marks fixes made before that rule.

Contents
1. Visual design
2. Layout and consistency
3. Navigation
4. Wording and clarity
5. Feedback and motion
6. Alerts and safety
7. Empty and error states
8. Accessibility and dark mode
9. Speed (measurement, profile results, every screen and flow)
10. Overall polish
Appendix: source list

## 1. Visual design

### 1.1 Typography

#### 1.1.1 Size and the type scale
- HIG Typography: iPadOS default text 17 pt, minimum 11 pt; use the built-in
  text styles (they bring Dynamic Type); keep hierarchy when sizes change.
- HIG Accessibility: same table; support enlargement to 200%.
- WWDC25 *Get to know the new design system* (356): type is bolder and
  left-aligned in iOS 26, notably in alerts and onboarding.
- PrintDeck today: `.caption` 81 uses, `.caption2` 6, `.footnote` 64,
  `.subheadline` 87, `.headline` 27. 15 fixed `font(.system(size:))` that don't
  scale with Dynamic Type.
- Candidate: audit the 87 caption/caption2 uses; anything people must read
  (values, warnings, labels) moves to footnote or subheadline; keep caption for
  true metadata. Replace fixed sizes with text styles where the text is
  reading text (large decorative numbers can stay fixed).

#### 1.1.2 Weight
- HIG Typography: prefer Regular, Medium, Semibold, Bold; avoid Ultralight,
  Thin, Light, especially small.
- PrintDeck today: two `.light` weights, both at 34-44 pt (Playground,
  CAD empty glyphs). Acceptable at that size.

#### 1.1.3 Hierarchy and emphasis
- HIG: adjust weight, size and colour for emphasis; minimise typefaces.
- Candidate: check every screen has one clear title, one level of section
  headers, body, and secondary text, and nothing else (round 7 noted the
  Queue title and SD card title inconsistencies; large titles everywhere was
  applied in c9ccc08).

#### 1.1.4 Numbers
- HIG/Apple practice: monospaced digits for values that change (temperatures,
  percentages, times) so they don't jitter.
- PrintDeck today: `.monospacedDigit()` used on camera strip and HUD; check
  Dashboard heaters, fans, Controls readouts, Queue times.

#### 1.1.5 Truncation and large text
- HIG Typography: keep truncation minimal at large sizes; stack inline items
  when text grows; fewer columns at accessibility sizes.
- Candidate: run the tour once at an accessibility text size (AX3) to find
  clipping (tests can pass `-UIPreferredContentSizeCategoryName`).

### 1.2 Color

#### 1.2.1 Semantic colours
- HIG Color and Dark Mode: use system/semantic colours; never redefine their
  meaning (don't use separator as text, secondary label as background).
- PrintDeck today: almost all colours are semantic. Hard-coded: the gate's
  deep red (0.62, 0.05, 0.06) on step 3, the critical red in CriticalAlerts,
  CAD default body grey. Intentional.

#### 1.2.2 One meaning per colour
- HIG Color: don't use the same colour to mean different things; if the
  accent marks interactive items, don't use it for plain text.
- PrintDeck today: Explore site names were accent blue but were rows, not
  links (changed to primary in an earlier commit today, before the research
  rule). Candidate: audit `.foregroundStyle(.tint)` and `.appAccent` uses on
  non-interactive text.

#### 1.2.3 Colour on glass and controls
- HIG Color (Liquid Glass) and WWDC25 *Meet Liquid Glass* (219): tint only the
  primary action; when everything is tinted nothing stands out; use the
  built-in tint, not solid fills.
- Candidate: list every `borderedProminent`/`primaryActionStyle` per screen;
  more than one prominent button on a screen is a flag.

#### 1.2.4 Status colours (red, orange, green)
- HIG Accessibility: never colour alone; pair with an icon or text.
- PrintDeck today: alerts use icons with colour; humidity uses words
  (Dry/Damp/Wet). Check the connection dot in the sidebar footer (green dot
  plus "Demo printer" text: OK).

### 1.3 Symbols (SF Symbols)

#### 1.3.1 Weight and scale with text
- HIG SF Symbols: symbols match the font weight of adjacent text; use
  small/medium/large scale for emphasis rather than odd point sizes.
- Candidate: find symbols given fixed `.system(size:)` next to text.

#### 1.3.2 Outline vs fill
- HIG: outline in toolbars and lists; fill for selection and emphasis
  (tab bars, swipe actions).
- PrintDeck today: sidebar uses outline icons and the selected row tints the
  icon. Light toolbar button: lightbulb/lightbulb.fill for state. OK.

#### 1.3.3 Rendering modes
- HIG: check the rendering mode reads at its size; hierarchical for depth,
  palette for two colours.

#### 1.3.4 Animations
- HIG SF Symbols: use judiciously, with a clear purpose; bounce once for an
  action; pulse/variable colour for ongoing activity.
- PrintDeck today: sidebar icon bounce on tap (user asked for it), light bulb
  replace transition, spinning symbol for refresh. OK.

### 1.4 Glass and materials

#### 1.4.1 Where glass goes
- HIG Materials, WWDC25 219: Liquid Glass only for the controls/navigation
  layer floating over content; never in the content layer; use sparingly on
  custom controls.
- PrintDeck today: 26 `glassSurface` uses, all floating over content (camera
  HUD, live badge, undo pill, banner, drop target, model sheet overlays,
  import progress, CAD and sketch toolbars). Content cards use opaque grouped
  backgrounds. OK.

#### 1.4.2 Glass on glass, grouping
- WWDC25 219: don't stack glass on glass; group nearby glass controls
  (GlassEffectContainer) so they share one backdrop.
- Apple docs *Improving your app's rendering efficiency*: combine glass in a
  GlassEffectContainer, but don't group distant elements.
- Candidate: the model sheet's top row (mode picker + hint + controls) and the
  camera's HUD are each several separate glass surfaces; group them.

#### 1.4.3 Clear vs regular, dimming
- HIG Materials: clear glass only over media, with a 35% dark dimming layer if
  the media is bright; never mix clear and regular.
- PrintDeck today: camera HUD uses regular glass with a black 0.2 tint over the
  camera picture. Acceptable.

#### 1.4.4 Bars
- WWDC25 356: no custom backgrounds or borders on bars; group bar items by
  function; keep text buttons in their own containers; primary action tinted
  and separate; secondary actions into a menu when crowded.
- Candidate: check toolbars on Library (5 items), CAD, Queue (picker + Edit +
  Clear finished) against this.

#### 1.4.5 Scroll edge effect
- WWDC25 356: soft is the default on iOS/iPadOS; hard is "mostly for macOS"
  (interactive text, pinned table headers); one effect per view.
- WWDC25 219: hard style when extra separation is needed, e.g. column headers
  pinned under a toolbar.
- PrintDeck today: `screenBackground()` applies `.hard` to every screen top
  edge (crispTopEdge), and the sidebar uses hard top and bottom. Added in
  round 4 because titles overlapped scrolled content.
- Candidate: go back to soft on content screens (system default) and fix the
  overlap that motivated hard at its cause; keep hard only where a pinned
  header sits under the bar. Needs a before/after screenshot check.

### 1.5 Shape and corners

#### 1.5.1 Concentric corners
- WWDC25 356: three shape types (fixed, capsule, concentric); nested shapes
  concentric (inner radius = outer radius minus padding); watch for pinched or
  flared corners.
- PrintDeck today: tokens cardRadius 20, tileRadius 14, innerRadius 10, plus
  14 other hard-coded radii (12 x12, 10 x10, 8 x6, 14 x5, 6 x3, 16 x3, 7, 3, 9,
  5, 4, 2, 18, 13). Critical detail cards use 14 inside a card of 18.
- Candidate: map every radius to a token; nested ones computed as parent
  minus padding (e.g. card 20 with 16 padding: inner 4 is too small, so use
  fixed 10 tokens deliberately).

### 1.6 Spacing and density

#### 1.6.1 Spacing scale
- HIG Layout and Accessibility: consistent spacing; about 12 pt around bezeled
  controls, 24 pt around borderless ones.
- PrintDeck today: DS.spacing 16; many ad-hoc paddings. Candidate: list the
  padding values in use and fold them into a 4/8/12/16/20/24 scale.

### 1.7 Imagery (thumbnails, 3D, camera)

#### 1.7.1 Thumbnails
- HIG Dark Mode: soften white image backgrounds in dark mode.
- PrintDeck today: model thumbnails often have white or light backgrounds
  (slicer renders) on dark tiles. Candidate: slight dim or a tile background
  that matches; check screenshots.

#### 1.7.2 3D viewer look
- Round 7 noted CAD grid alpha raised to 0.4. Check the model viewer's plate
  and lighting in light and dark.

### 1.8 "Not AI-looking" (the user's standing rule)
- Signals of the AI/vibecoded look, from the user's past feedback and the
  design sessions: gradients and glows on content, everything tinted, badges
  and pills everywhere, cards inside cards, emoji, centred everything,
  decorative glass. Native look = system components, semantic colours, left
  alignment, restraint.
- Candidate: one pass over every screenshot for these specific signals.

## 2. Layout and consistency

Screens checked: the round 7 screenshots (170, /tmp/full10), landscape and
portrait, light and dark.

### 2.1 Page structure

#### 2.1.1 Titles
- HIG Toolbars: a useful title per view, under 15 characters; iOS large title
  that collapses on scroll.
- PrintDeck today: Dashboard, Controls, Device, Explore, Library and Settings
  have large titles. **Print queue and SD card show small inline titles**
  (round 7 screenshots): the queue when it's empty (the List is hidden behind
  the empty state, so there's nothing for the large title to sit on), SD card
  always. CAD uses the document name, which is right for a document.
- Candidate: make Print queue and SD card large like the rest (give the empty
  state a scrolling container, check FilesView's list style).

#### 2.1.2 Order of content
- HIG Layout: most important content top and leading; progressive disclosure.
- PrintDeck today: Dashboard leads with job state and Start a print, then
  Camera, Filament, Conditions, Printer. Device leads with AMS. Reasonable.

#### 2.1.3 Columns and widths
- HIG Layout: size classes, not orientation; readable widths.
- PrintDeck today: Dashboard two columns in landscape, one in portrait; Controls
  two independent columns >= 800 pt; Device single column full width
  (rows stretch to 690 pt in landscape; long rows like "Switch to a matching
  spool when one runs out" read fine). SD card list stretches full width.

### 2.2 Components

#### 2.2.1 Buttons and prominence
- HIG Buttons: one or two prominent buttons per view; same size for a set of
  choices, style (not size) for the preferred one; press state on custom
  buttons; an activity indicator inside a button for slow actions.
- HIG Color / WWDC25 219: tint only the primary action.
- PrintDeck today: **Controls has the most tint on screen**: Home all axes
  (prominent), four blue +/- heater buttons, five blue preset chips, Jog pad
  link, plus blue slider fills. Dashboard: Start a print (prominent) plus blue
  "Start" text link in the Camera header. Library: toolbar icons tinted blue.
- Candidate: Controls keeps one prominent action; heater steppers and presets
  become neutral bordered controls; check other screens the same way.

#### 2.2.2 Toolbars
- HIG Toolbars: at most three groups; keep text-labelled actions apart from
  symbol actions (side by side they read as one control); symbols except for
  Edit-like actions; one prominent primary on the trailing side; no circled
  symbols in bars; standard Back/Close.
- PrintDeck today: Library groups sort, favourite, "Select" (text) and import
  in one glass group (text mixed with symbols). CAD's top bar groups "…",
  share and "Print" (text) together. Queue: segmented Queue/History at
  trailing. Camera: three symbols.
- Candidate: split text actions into their own group (Library Select, CAD
  Print); check each toolbar has <= 3 groups.

#### 2.2.3 Lists and rows
- HIG Lists and tables: succinct row text; disclosure chevron for drill-in,
  info button only for more info; selection feedback; grouped style for
  settings-like lists.
- PrintDeck today: SD card rows end with an outlined "…" circle button per
  row; Settings uses coloured icon tiles like the system Settings app.
- Candidate: SD card row actions in a context menu and swipe actions, with the
  "…" kept only if discoverability needs it (borderless `ellipsis`).

#### 2.2.4 Sheets
- HIG Sheets: Cancel leading, Done trailing; pair Done with Cancel or Back (a
  sheet with only Done implies you must complete it); one sheet at a time;
  page or form styles on iPad; support swipe to dismiss; for complex tasks use
  full screen.
- PrintDeck today: Model sheet has Done only (it's a viewer, so Close fits
  better); filament editor Cancel/Save; gate is a stepped flow with its own
  buttons; slot editor now sized to its rows.
- Candidate: viewer sheets use the standard Close button (x) rather than
  "Done"; editing sheets keep Cancel/Save.

#### 2.2.5 Segmented controls, steppers, sliders, toggles
Sources: HIG Segmented controls, Sliders, Steppers, Toggles (all read today).

Segmented controls (17 in the app)
- Rules: about 5 to 7 segments at most on a wide screen; equal widths; text or
  symbols, never both in one control; nouns for labels; one control is either
  all selection or all actions; for switching closely related subviews only.
  Whole separate areas belong in the sidebar or tab bar.
- Queue/History (RootView 443): 2 noun segments, fixed 260 pt. Fits the rules.
- Controls jog step (0.1 / 1 / 10 / 50 mm) and print speed (4 modes): fit.
- Model sheet Model/Layers: fits.
- Print a file, Plate picker (PrintView 233): one segment per plate with no
  cap. A 3MF can hold 10+ plates, past the 7 limit, and "Plate 1"... labels
  get cut. Candidate: segmented up to 5 plates, a menu picker above that.
- CAD inspector has 4 segmented controls; check each for text/symbol mixing in
  the review screenshots.

Sliders (21)
- Rules: minimum on the leading side; pair with the exact value (a text field
  or stepper) when the range is wide; live feedback while dragging.
- Controls fan slider (0-100, step 10) shows its value beside it. Layer slider
  in Layer preview has a layer number readout. Playground sliders: check each
  shows its value (lithophane width, levels, detail have labels; "detail"
  0...1 has no unit).
- Candidate: wherever a slider has no value readout, add one in monospaced
  digits (see 1.1.4).

Steppers (11)
- Rules: the value it changes must be obvious; pair with a text field when big
  jumps are likely.
- Maintenance base hours steps 10 in 0...20,000: 2,000 taps to the top.
  Candidate: a number field beside it. Library "Copies" 1...50 is fine.

Toggles (77)
- Rules: switches only in list rows; outside lists use a toggle button
  (Library "Favourites only" already uses .toggleStyle(.button)); state must be
  visible without colour alone (the system switch does that).
- Dashboard Light and Timelapse, Controls Chamber light: inside panel rows, so
  they fit.
- Bug found while reading: the Dashboard Light toggle has the accessibility
  hint "Opens Device, where the nozzle is set." (DashboardView ~394), copied
  from the nozzle row. VoiceOver reads the wrong thing. Fix in the bug sweep.

### 2.3 Shape, spacing and alignment consistency
- See 1.5 (14 ad-hoc corner radii) and 1.6 (ad-hoc paddings).
- Section header style: Dashboard and Device use the grouped-list header look
  ("Camera", "Filament", "Conditions", "Printer") with the same inset. Device's
  "AMS 1" header puts humidity on the trailing side; Dashboard puts it inside
  the card. Candidate: one place for the humidity reading.
- Small caption labels ("Slot 1", "XY", "Z", preset temperatures) are at
  caption size and low contrast; see 1.1.1.

### 2.4 Orientation and size
- HIG Layout and WWDC25 208: decide by size class; layout changes must not lose
  state; sidebars can collapse in narrow widths.
- PrintDeck today: portrait keeps the sidebar visible beside a 430 pt detail
  column (the Dashboard still fits in one column). Model sheet: preview is
  40% height in portrait (changed today). Camera portrait uses reading tiles
  (changed today).
- Candidate: test Split View / Slide Over widths (compact) once.

## 3. Navigation

Sources read for this section: HIG The menu bar (iPadOS part), HIG Sidebars
(change log June 2026), HIG Modality, HIG Sheets (change log March 2026),
HIG Segmented controls (iOS note on subviews vs tab bars), WWDC25 208
"Elevate the design of your iPad app" (menu bar part), NN/g "Navigation: You
Are Here", Superhuman "How to build a remarkable command palette". Earlier:
WWDC24 10147 "Elevate your tab and sidebar experience in iPadOS", HIG Tab bars.

### 3.1 Top-level structure

#### 3.1.1 Sidebar vs tab bar
- HIG Sidebars: consider a tab bar first; use a sidebar when there are many
  areas. No more than two levels; short group titles; let people hide it
  (edge swipe) and customise it; never hide it by default.
- WWDC25 208: sidebar suits apps with many sub-views (Mail, Music).
- PrintDeck: 10 sidebar rows in 3 groups (Printer, Models, Printing) plus the
  Settings gear. Two levels at most. Order and hiding can be changed in
  Settings > Sidebar, and the start screen can be chosen. This matches the
  rules; a tab bar would not fit 10 areas.
- The CAD screen used to hide the sidebar by itself; that was removed
  (sidebar stays as the person left it, which HIG asks for).

#### 3.1.2 "You are here"
- NN/g: the current item must stand out (colour and offset together help
  people with colour-vision differences); page titles name the place; no dead
  ends on empty or error pages; multi-step tasks show the step.
- PrintDeck: the selected sidebar row uses the system highlight. Detail pages
  now use large titles matching the row label (changed in round 7), except
  Queue when empty and SD card, which show small titles (see 2.1.1).
- Print gate shows "Step 1 of 3" style steps (meets the multi-step rule).
- Candidate: the two small titles become large like every other page.

#### 3.1.3 Sidebar footer
- HIG (macOS part): avoid key actions at the very bottom of a sidebar because
  a window edge can hide it. On iPad the window can also be resized in iPadOS
  26 windowing, so the bottom can be clipped in small windows.
- PrintDeck: connection status and the Settings gear sit at the sidebar
  bottom. Settings is also ⌘, and in the palette, so nothing is lost if the
  footer is clipped. Keep, but check a small window once.

### 3.2 Menu bar and keyboard

#### 3.2.1 What the HIG and WWDC25 208 ask for on iPad
- Menus follow the Mac order: app menu, File, Edit, Format, View, custom
  menus, Window, Help. Custom menus sit between View and Window.
- View menu: add each top-level area (tab) with a key shortcut, plus Show or
  Hide Sidebar.
- App menu > Settings is reserved for the app's page in iPadOS Settings; an
  in-app settings screen goes as a separate item just below it.
- Never hide menu items by context; dim (disable) them so the menu stays
  predictable. Order custom items by how often they are used; group them; put
  rarer ones in submenus; add symbols.
- Every command people might look for should be in the menu bar, even if it
  is elsewhere too (Full Keyboard Access depends on it).

#### 3.2.2 PrintDeck today (P1SApp.swift .commands)
- Edit: Undo/Redo with the action's name ("Undo Rename"); on CAD it uses the
  design history. Good.
- Printer: Refresh status ⌘R, Turn light on/off ⌘L, Pause/Resume ⇧⌘P,
  Skip parts…. Pause and Resume swap in place; the HIG allows a title that
  shows state (like Show/Hide Toolbar).
- Go: Search everything… ⌘K, Settings ⌘,, Open a model file… ⇧⌘O, then the
  sidebar areas ⌘1 to ⌘9.
- Gaps against 3.2.1:
  1. Areas live in a custom "Go" menu, not the View menu. Candidate: move the
     area list into View (CommandGroup(before: .sidebar)) and add
     SidebarCommands() for Show/Hide Sidebar; keep Go only if something is
     left for it (or rename to File for Open a model file).
  2. Settings ⌘, sits in Go. Candidate: CommandGroup(after: .appSettings)
     with "PrintDeck Settings…" ⌘,.
  3. Open a model file is a File-menu item by convention (File > Open…).
     Candidate: CommandGroup(replacing: .newItem) or after .newItem with
     "Open a Model File…" ⇧⌘O → plain ⌘O, the standard shortcut.
  4. Only 9 of 10 areas get ⌘ digits (the 10th has none). Acceptable; the
     palette covers it.
  5. Camera full screen, Controls jog, Library import, CAD export, Queue
     start/clear have no menu entries. Candidate: add the frequent ones,
     dimmed when unavailable, with symbols.
- 48 keyboard shortcuts exist across the app (grep of .keyboardShortcut).
  Check for clashes with system ones (⌘H, ⌘Tab, ⌘Space, ⌘⇧3/4 reserved).

### 3.3 Command palette (⌘K, "Search everything")

#### 3.3.1 Practice (Superhuman, VS Code UX guidelines)
- Rank by match quality; boost common commands; keep some commands always
  below others.
- Aliases: match on other words people use, and show why a result matched.
- Show each command's shortcut so the palette teaches it.
- Recency: recently used commands first.
- Empty query: a deliberate starting list of the most useful commands, and
  hide rare ones until typed; cut the last row so people see the list scrolls.
- One shortcut opens it from anywhere; no mouse needed.

#### 3.3.2 PrintDeck today (CommandPalette.swift)
- Score: every word must match; title prefix 30, word prefix 20, inside 8;
  ties by enabled, then kind (action, screen, settings, model). Hidden
  keywords field exists (aliases). Shortcuts shown on rows. Disabled rows
  dimmed with a VoiceOver hint. Esc closes. Max height 420.
- Gaps:
  1. No recency or use count. Candidate: keep the last 5 run item ids in
     UserDefaults and boost them (+15) and list them first when empty.
  2. The matched alias is not shown, so a hit by keyword looks random.
     Candidate: subtitle "matches 'heat'" when only a keyword matched.
  3. Empty list ends cleanly, so it doesn't hint at more. Minor.
  4. "Nothing matches" offers nothing next. Candidate: "Search Explore for
     …" as the one row, which opens Explore with the query.
  5. Wording mismatch: palette says "Import a model file", menu says "Open a
     model file…", Library says "Import". One verb everywhere (see 4).

### 3.4 Modals: sheets, full screen, popovers

#### 3.4.1 Rules (HIG Modality and Sheets)
- Use a modal only when it clearly helps; keep it short; avoid an "app inside
  the app" with its own hierarchy.
- One sheet at a time from the main view; close the first before showing
  another.
- Always an obvious way out: Cancel/Close on the leading edge, Done on the
  trailing edge. Done alone is wrong: pair it with Cancel (or Back in steps).
  Never Back, Cancel and Done together.
- Swipe down to dismiss; if there are unsaved changes, ask before closing.
- iPad: prefer form or page sheet sizes.
- Full screen for media, camera and complex multistep editing.

#### 3.4.2 PrintDeck today (32 sheets, covers and popovers)
- Full screen: Playground, camera full screen, model full screen, Remote
  control, Explore site browser, CAD sketch and drawing, detection scan. All
  match "media or complex task".
- Viewer sheets with Done only: Model file details (ModelPreview 506, 531),
  Playground runner, Remote control, Filament helpers, Dashboard follow-a-job,
  CAD drawing sheets, Print 3D preview, Library 426, Site browser. These show
  things rather than edit them. On iOS 26 the system "close" role draws an x
  button for this case. Candidate: Button(role: .close) on iOS 26 (with the
  Done fallback for iOS 17-18), placed leading, for view-only sheets.
- Editing sheets with Cancel + Done: Device target editor, Spool editor, CAD
  parameters, Explore settings, Detection pair, Skip parts. None ask before a
  swipe throws away edits (only ReadyToPrint and the print gate block
  swiping). Candidate: .interactiveDismissDisabled(hasChanges) plus a
  "Discard changes?" confirmation on Cancel when edited.
- Sheet over sheet: Library model sheet > snapshot sheet / full-screen model;
  Print a file > 3D sheet; CAD drawing (full screen) > export share sheet.
  The full-screen-from-sheet case is allowed (media). The share sheet is the
  system one and fine. The model sheet's snapshot sheet stacks a second sheet.
  Candidate: show the snapshot as a popover from its button.
- Share sheets are presented as .sheet(ShareSheet) in CAD (3 places). On iPad
  the system share view should come from the button as a popover; ShareLink
  does that. Candidate: ShareLink where the file exists up front; otherwise
  present UIActivityViewController with a popover source.

### 3.5 Back, undo and state

#### 3.5.1 Rules
- WWDC25 208: layout changes must not lose state; return to where people were.
- HIG Undo and redo: undo for anything that changes content; name the action.

#### 3.5.2 PrintDeck today
- Undo covers favourites, renames, removals and the queue, with names; CAD has
  its own history. Library removals wait for undo before deleting.
- The app reopens on the chosen start screen, not the last screen. That is a
  setting the user chose, so it stays.
- Each area keeps its own scroll position while the app runs? Not checked:
  candidate to test switching away and back on Library and Settings.

### 3.6 Navigation candidates, ranked
1. View menu with areas + Show/Hide Sidebar; Settings under the app menu;
   File > Open (small code change, big "native" gain).
2. Ask before a swipe throws away edits in the 6 editing sheets.
3. Close (x) on view-only sheets on iOS 26.
4. Palette recency and "matched by" subtitle.
5. Share as a popover from the button in CAD.
6. Large titles on Queue (empty) and SD card.
7. Plate picker as a menu past 5 plates.

## 4. Wording and clarity

Sources: HIG Writing (change log Dec 2025), HIG Buttons (content), NN/g "UI
Copy: UX Guidelines for Command Names and Keyboard Shortcuts", HIG Alerts
(wording part, used again in 6), Apple Style Guide (referenced by the HIG for
capitalisation). NN/g error-message guidelines (alertbox 2001) was rate
limited by the fetch service; its points are covered by HIG Writing's error
section. The user's own rule: text should sound like a person, not like Apple
boilerplate; clear labels; warnings before risky actions.

Method: a script pulled 1,464 literal UI strings from every Swift file
(Text, Button, Label, Toggle, Section, titles, alerts, toasts, hints, help)
and checked them against the rules below.

### 4.1 Voice and tone

#### 4.1.1 Rules
- One voice; tone changes with the moment (serious for faults, light for
  success). Plain words, no jargon, no "we", no "oops", no "please" filler.
- Possessives sparingly; never switch between "my" and "your".
#### 4.1.2 Audit
- "we/us/our": 0. "oops/sorry": 0. "please": 0. "click": 0. "!": 0. Good.
- "my" vs "your" switch: the button says "Pair with my PC" and the sheet it
  opens is titled "Pair with your PC" (DetectionSettings 152 and 313).
  Candidate: "Pair with a PC" for both.
- "your" appears 28 times, mostly in explanations where it reads naturally
  ("Connect your P1S"). Keep.

### 4.2 Labels and verbs

#### 4.2.1 Rules
- Buttons start with a verb; add the object when the verb alone is unclear
  ("Delete design", not "Delete"); 2 to 4 words; the same action uses the same
  words everywhere (NN/g, HIG Writing).
- Ellipsis only when more input follows (HIG Menus).
- Avoid "OK" in a dialog that does something; name the action.

#### 4.2.2 Audit
- Same action, three names: Library empty state "Add a file", Library toolbar
  "Import a model file" (⌘O), palette "Import a model file", Go menu "Open a
  model file…" (⇧⌘O, which opens Print a file instead). Two shortcuts and
  three verbs for near-identical actions. Candidate:
  - "Add to library…" (⌘O) wherever a file goes into the Library;
  - "Print a file…" (⇧⌘O) for the one-off print path (it already is the
    screen's title).
- "Add to queue" (Library) vs "Add to print queue" (Print a file).
  Candidate: "Add to queue" in both; the screen is "Print queue".
- Remove vs Delete: "Remove from library", "Remove" (queue) take an item out
  of a list (undoable); "Delete" (SD card, history, CAD, macros) destroys.
  That matches the convention; keep, but Controls macro "Delete" and History
  "Delete" lack an object in their confirmations. Candidate: "Delete macro",
  "Delete print".
- Clear: Settings uses "Clear print history", History uses "Clear history";
  both fine but should match. Candidate: "Clear history" in both.
- "OK" buttons: 3 (DetectionSettings 90, CadInspector 599 and 618). They only
  close an information alert, which the HIG allows; still, a named button
  reads better ("Got it" is cute; "Close" is plain). Low priority.
- Ellipsis: "Print…" in Library (opens settings first), "Import STEP…",
  "Skip parts…": correct. "Search everything…" correct.

### 4.3 Capitalisation and spelling

#### 4.3.1 Rules
- Pick sentence case or title case per element type and stick to it.
#### 4.3.2 Audit
- Buttons, labels, titles, sections: sentence case throughout. The one title
  case phrase, "Low Power Mode", is Apple's proper name for the feature.
- US spelling: "canceled", "color", "favorite", "gray" everywhere; no British
  forms in UI text (comments use British spelling, which users never see).

### 4.4 Messages, errors and toasts

#### 4.4.1 Rules (HIG Writing, Alerts)
- Say what happened and what to do; place it near the problem; no blame.
- No robotic text ("Invalid name"); give the fix ("Use only letters").
- Avoid raw system errors; translate them.
#### 4.4.2 Audit
- Rust errors are written as plain sentences ("there's no microSD card in the
  printer", "the slice server didn't send back a sliced 3MF"); describe()
  capitalises the first letter.
- 39 Rust errors append a raw system error ({e}), and 16 Swift places show
  error.localizedDescription. Those can surface text like "The request timed
  out." or "A server with the specified hostname could not be found." or
  worse, a Rust io error ("Connection refused (os error 61)").
  Candidate: a small mapper for the common cases (offline, timed out, host
  not found, refused, TLS) into one plain sentence with a next step
  ("Check that the printer is on and on the same Wi-Fi"), keeping the raw
  text only in Diagnostics.
- Jargon that reaches users: "that file isn't on Thingiverse's API", "not a
  Thingiverse id", "unknown site". Candidate: "Thingiverse doesn't offer this
  file for download", "This link isn't a Thingiverse model".
- Several Rust messages begin lower-case and are shown after a colon
  ("Couldn't read x: couldn't read the download: ..."), producing doubled
  "couldn't". Candidate: avoid nesting; show the innermost reason only.

### 4.5 Settings text
- HIG: say what a setting does when on; people infer off. Link straight to a
  setting rather than describing where it is.
- Settings footers mostly follow this ("Forces an alert to a level without
  touching your maintenance log"). Alerts that tell people to go to Settings
  should carry a button that opens the page; check AlertCenter and the
  Dashboard cards in the review.

### 4.6 Wording candidates, ranked
1. One verb and one shortcut for adding files; "Print a file…" for printing.
2. Plain-language mapper for network and file errors.
3. "Pair with a PC" in both places.
4. Objects on bare "Delete" buttons; matching "Clear history".
5. Thingiverse wording.
6. Named buttons instead of "OK".

## 5. Feedback and motion

Sources: HIG Motion (change log Sept 2025, Liquid Glass), HIG Feedback, HIG
Playing haptics (change log May 2024), HIG Loading (June 2025), HIG Progress
indicators, WWDC23 10158 "Animate with springs", plus WWDC24 10145/10151 and
WWDC23 10078 listed by HIG Motion. Earlier in section 9: Apple
"Understanding hitches" (motion must hold the frame budget).

### 5.1 Motion

#### 5.1.1 Rules
- Motion only with a purpose; never the only carrier of information.
- Brief and precise feedback motion; avoid adding motion to interactions that
  happen often (system controls already animate).
- Let people interrupt: never make them wait for an animation.
- Springs: pick the duration first; bounce 0 by default, about 0.15 for a
  little life, over 0.4 is too much for UI. Springs keep velocity when
  retargeted, so interruptions stay smooth (WWDC23 10158).
- Reduce Motion: replace moves and scales with fades; stop loops.

#### 5.1.2 PrintDeck today
- Two app springs: dsSpring (response 0.32, damping 0.86, about bounce 0.14)
  and dsPop (0.25, 0.9, nearly no bounce). Both inside the advised range.
- Counts: 21 withAnimation, 64 implicit .animation, 44 .transition,
  25 contentTransition (number rolls), 7 symbolEffect, 1 phaseAnimator (the
  connecting dot's ring, which already stops under Reduce Motion).
- The sidebar row fade that stuttered (0.15 s ease on every switch) was
  removed in this round; it was motion on the most frequent interaction.
- Reduce Motion: MotionPreference combines the system switch, the app's own
  Motion setting and Low Power Mode, but only 4 places read it. The banner
  slides in from the top (.move(edge: .top)) and 40+ other transitions
  ignore it. Candidate: one helper, e.g. .dsTransition(.move(edge: .top)),
  that returns .opacity when motion is reduced, used for every custom
  transition; and implicit .animation calls keyed on the same preference.
- Implicit .animation on fast-changing values: check that no .animation
  watches live printer numbers (temperatures arrive every second); number
  text should use contentTransition(.numericText()) only, which is cheap.

### 5.2 Feedback after actions

#### 5.2.1 Rules
- Match the channel to the importance: passive status inline, alerts only
  for critical things; confirm big tasks, stay quiet for routine success;
  explain when a command can't run.
- Give feedback in more than one way (text, colour, sound, haptics,
  VoiceOver) so it reaches everyone.

#### 5.2.2 PrintDeck today
- Inline command status (CommandStatus): Sending…, "Printer confirmed at
  3:41:07 PM", "Sent, not confirmed by the printer yet", "Refused: …". This
  is the strongest part of the app's feedback and matches "status near the
  item".
- Banner (toast) at the top for results, with Undo when an edit can be
  undone; success banners can be turned off; duration is a setting.
- Gaps:
  1. VoiceOver never hears the banner. There are 0 accessibility
     announcements in the app. Candidate: post
     AccessibilityNotification.Announcement(banner.text) when a banner
     appears (high priority for errors).
  2. An auto-hiding banner with an Undo button is hard to reach with
     VoiceOver or Switch Control before it goes (WCAG 2.2.1 Timing
     Adjustable). Candidate: keep the banner up while VoiceOver or Switch
     Control is running, until dismissed.
  3. Disabled buttons don't say why. HIG Feedback: show why a command can't
     run. Many menu items and buttons are disabled when not connected or no
     job is active. Candidate: .help() text and an accessibility hint on the
     common disabled buttons ("Connect to the printer first").

### 5.3 Haptics

- HIG: haptics complement, never replace; use system patterns for their
  meanings; make them optional.
- Hardware: iPads have no Taptic Engine. Only Apple Pencil Pro and some
  trackpads can play haptics on certain iPad models. The user's iPad 10th gen
  plays none, so the app's 5 sensoryFeedback uses (banner success/error and
  others) do nothing there. That is harmless, but the app has a Haptics
  setting that does nothing on that iPad. Candidate: hide the Haptics row
  when CHHapticEngine.capabilitiesForHardware().supportsHaptics is false.
- Consequence: every success and error must be readable on screen and by
  VoiceOver (see 5.2.2 gap 1); a sound is the only other channel.

### 5.4 Loading and progress

#### 5.4.1 Rules
- Show something at once (placeholders); let people do other things while
  loading; prefer determinate progress and keep it moving and honest; don't
  morph a spinner into a bar; avoid vague labels like "Loading"; allow
  Cancel when safe; tell people if cancelling loses work.
- Refresh controls: update automatically; a title only if it adds value
  (for example "Updated 2 min ago").

#### 5.4.2 PrintDeck today
- 40 ProgressView uses. ShellFirst shows each screen's frame first and fills
  it, which meets "show something at once".
- Slicing, downloading and sending a print: check each shows determinate
  progress where the size is known (downloads and uploads have byte counts).
  Candidate: determinate bars for Explore downloads and SD uploads with a
  Cancel button; the slice step stays indeterminate with a plain label
  ("Slicing plate 1").
- Search the strings for "Loading": candidate to replace with what is
  loading ("Getting models from Printables").

### 5.5 Feedback and motion candidates, ranked
1. Announce banners to VoiceOver; keep them up while VoiceOver runs.
2. One Reduce-Motion-aware transition helper for all custom transitions.
3. Hints on disabled buttons saying why.
4. Determinate progress with Cancel for downloads and uploads.
5. Hide the Haptics setting on iPads without haptics.

## 6. Alerts and safety

Sources: HIG Alerts (Feb 2024), HIG Action sheets, HIG Feedback (warn only
for unexpected, irreversible loss), HIG Modality (confirm before closing with
unsaved work), NN/g "Confirmation Dialogs Can Prevent User Errors (If Not
Overused)", Smashing Magazine "How To Manage Dangerous Actions In User
Interfaces" (Sept 2024). The user's own rules: warnings before risky actions;
the waits before a forced print are 3 seconds each and each popup is more
serious than the last ("like GitHub's final chance").

### 6.1 When to interrupt

#### 6.1.1 Rules
- Alerts sparingly, only for critical, actionable things; not for
  information alone; never at launch.
- No alert for common, undoable actions even when destructive; do alert for
  rare, irreversible ones.
- Match the friction to the risk: inline guard for small slips, a dialog for
  serious or irreversible ones, a deliberate extra step (type the name, hold)
  for the rare and severe. Overused friction becomes a reflex and stops
  protecting (NN/g).
- Prefer undo to confirmation where the action can be reversed.

#### 6.1.2 PrintDeck audit (31 dialogs, 52 destructive buttons)
- Well matched:
  - Stop print: dialog, "The job is canceled and can't be resumed", button
    "Stop print" (a setting can turn the dialog off; it defaults on).
  - Print gate when the printer has a fault: three steps, 3-second waits,
    each step more serious, then hold to override (the user's design).
  - Clear history, Reset settings, Delete crash reports, Unpair, Forget
    printer, Delete from SD card: dialogs with counts in the button
    ("Clear 42 prints"), as NN/g asks.
  - Remove from library and Remove from queue: no dialog, undo in the
    banner. That is the advised pattern.
  - Heating past a safe temperature: dialog naming the heater and the value.
- Problems:
  1. CAD "Delete design" (CadView 480): one tap in a menu deletes the design
     file from disk at once (CadStore.deleteDocument removes the file), with
     no dialog and no undo. This is the worst case in the app: rare,
     irreversible, and easy to hit. Candidate: a dialog "Delete "Bracket
     v2"? This can't be undone." with "Delete design" / Cancel, or move the
     file to a hidden trash and offer Undo in the banner.
  2. History single "Delete" (swipe and context menu, HistoryView 152, 209):
     no dialog and no undo. Small loss, but permanent. Candidate: undo via
     the shared UndoHistory like Library removals.
  3. Controls macro "Delete" and Playground "Clear" drawing: no undo.
     Candidate: undo (both are cheap to keep in memory).
  4. Explore has three alerts in a row on one path ("Print this model?",
     "Check before printing", "Is the build plate clear?"). Each is useful
     alone; together they train people to tap through. Candidate: fold them
     into the one Ready-to-print sheet that already exists, with the checks
     listed in it.

### 6.2 Alert content

#### 6.2.1 Rules
- Title says what happened or what will happen, specifically; no "Error";
  at most two lines; message only if it adds something; don't explain the
  buttons.
- Buttons: 1-2 words, a verb tied to the title ("Delete", "Clear"), "Cancel"
  for cancel, never Yes/No, OK only for pure information. Destructive style
  only when the result is destructive. Esc and ⌘. cancel.
- Action sheet (confirmationDialog) for choices about an action the person
  started; on iPad it shows as a popover from the button.

#### 6.2.2 PrintDeck audit
- Titles name the thing: "Stop this print?", "Heat the nozzle to 572°F?",
  "Tell the printer a 0.4 mm hardened steel nozzle is fitted?". Good.
- "Is the build plate clear?" with "The plate is clear, start next" is long
  (6 words) but it states exactly what the person promises; keep.
- "Skip 2 Parts" in Skip parts uses a capital P while "Skip part" doesn't
  (SkipPartsView 31, 38). Candidate: "Skip 2 parts".
- "Notifications are off for P1S" uses the bundle's display name "P1S"; the
  user calls the app PrintDeck. The display name is a product decision for the
  user; note only.
- Three "OK"-only alerts are informational; allowed.

### 6.3 Printer safety (physical risk)

- What can hurt the printer or a person: heating while a fault is active,
  moving the head into a part, printing on a plate that isn't clear, wrong
  nozzle settings, running raw G-code macros.
- Current guards: fault card on Dashboard and a sidebar badge; the three-step
  gate; heat confirmations above set limits; Home asks first; plate-clear
  question before the queue starts the next print; macros ask "Run "name"?"
  with a red "Run it".
- Emergency stop has only been tried on the demo printer (must be said in the
  final report).
- Candidate: the macro dialog shows the first lines of the G-code, so people
  see what they are about to send, not only its name.

### 6.4 Alerts and safety candidates, ranked
1. Confirm or make undoable the CAD design delete (data loss today).
2. Undo for single history deletes, macro deletes, Playground clear.
3. One Ready-to-print sheet instead of three Explore alerts in a row.
4. Show the macro's G-code in its run dialog.
5. "Skip 2 parts" capitalisation.

## 7. Empty and error states

Sources: HIG Writing ("Provide clear next steps on any blank screens";
"Write clear error messages"), HIG Loading, HIG Alerts (don't alert at launch,
show cached data and a quiet label instead), Apple SwiftUI
ContentUnavailableView (search variant), Toptal "Empty State UX Design" (four
kinds: first use, cleared, error, no results), NN/g "Designing Empty States in
Complex Applications" (fetch limited twice by the fetch service; not read,
covered by the other sources).

### 7.1 Kinds and rules
- First use: say what the place is for and give one or two actions.
- Cleared by the person: confirm, no dead end.
- No results: say why nothing matched and what to try; announce it to
  VoiceOver.
- Error: what happened, why, what to do; a retry or a fix button next to the
  message; announce it.
- Loading: show the layout first (skeletons/placeholders), never a blank or
  a spinner that can run forever.

### 7.2 PrintDeck audit (18 ContentUnavailableViews)
- First use, good: Library "No saved models yet" + "Add a file"; Queue "The
  queue is empty" + "Open the library"; History "No prints yet" with when
  prints show up; Timelapse explains how to make one; Print a file explains
  which files work.
- No results: Library and Explore use ContentUnavailableView.search with the
  query. Good. Palette "Nothing matches" (see 3.3.2).
- Explore loading uses 8 skeleton cards; SD card shows "Reading the SD
  card…"; Dashboard waiting shows "Waiting for the printer's first report."
- Problems:
  1. Dashboard connection failure says "See the sidebar for how to fix it."
     HIG: give the fix where the problem is. For a wrong access code or a
     changed certificate the fix is in Settings; Try again alone can't fix
     it. Candidate: the action matches the cause: "Enter the access code"
     (wrong code), "Check the printer" (certificate changed, opens the trust
     step), "Try again" (closed).
  2. Camera waits for the first frame with only a spinner and no time limit.
     If the camera never answers (LAN-only liveview off, port blocked), it
     spins forever. Candidate: after about 8 s, "No picture from the camera
     yet" with the likely reason and Try again.
  3. Timelapse "Can't read the SD card" and "Can't open this timelapse" have
     no retry button (SD card screen does, via InlineError). Candidate: the
     same InlineError with Try again.
  4. SD card empty: "SD card is empty" with no description. Candidate: say
     what lands there ("Prints you send from PrintDeck and timelapses are
     saved here").
  5. No empty or error state is announced to VoiceOver (see 5.2.2).
  6. Many screens without a printer connection still show their controls
     disabled. Disabled controls with no reason (see 5.2.2 gap 3).

### 7.3 Offline and slow network
- Explore needs the internet; the printer needs the LAN. These fail
  separately. Candidate: Explore's error names the internet ("Can't reach
  Printables. Check the iPad's internet connection.") and Dashboard names the
  printer, so people know which one is down (ties to 4.4.2 error mapper).
- Cached status at launch: the app saves the last status (saveStatusCache),
  shows it while reconnecting and labels it with SavedStatusNote on the
  Dashboard. HIG Alerts recommends exactly this. Already done.

### 7.4 Candidates, ranked
1. Fix buttons on the Dashboard connection failure that match the cause.
2. Camera first-frame timeout with a reason and retry.
3. Retry on the Timelapse errors; description on the empty SD card.
4. (Cached status label: already done.)
5. Explore errors that name the internet.

## 8. Accessibility and dark mode

Sources: HIG Accessibility (change log June 2025), HIG VoiceOver (new page
March 2025), HIG Dark Mode, HIG Typography (Dynamic Type), HIG Color, WCAG 2.2
(1.4.3 contrast, 2.2.1 timing, 2.4.6 headings), Apple Accessibility Inspector
values (WCAG AA). Contrast figures below were computed with the WCAG formula
from Apple's published system colour values.

### 8.1 Text size

#### 8.1.1 Rules
- Support at least 200% text enlargement; default 17 pt, minimum 11 pt.
- Thin weights need larger sizes.
#### 8.1.2 PrintDeck audit
- Text uses text styles almost everywhere; 15 fixed .system(size:) fonts
  remain (see 1.1). Fixed sizes don't grow with Dynamic Type. Candidate:
  @ScaledMetric or a text style for each, except the big temperature digits
  which can use a relative style.
- Settings > Appearance > Text size: Automatic follows iPadOS (all sizes,
  including accessibility sizes); the app's own choices stop at xxxLarge,
  which is below 200%. Fine because Automatic is the default.
- Never tested at accessibility sizes. Candidate research run: one UI test
  pass at AX3 (accessibilityExtraExtraExtraLarge) with screenshots of the 10
  screens, to find clipped and overlapping text before the review sees it.

### 8.2 Contrast

#### 8.2.1 Rules
- WCAG AA: 4.5:1 for text up to 17 pt; 3:1 for 18 pt+ or bold. HIG Dark
  Mode: aim for 7:1 with custom colours in small text. Check both modes, and
  with Increase Contrast and Reduce Transparency on.
#### 8.2.2 Measured (system colours, WCAG formula)
| Pair | Ratio | AA small text |
|---|---|---|
| Dark: secondary label on black | 6.36 | pass |
| Dark: secondary on grouped card #1C1C1E | 5.95 | pass |
| Dark: secondary on #2C2C2E | 5.27 | pass |
| Dark: tertiary label on #1C1C1E | 2.48 | fail |
| Light: secondary label on white | 3.44 | fail (small) |
| Light: secondary on #F2F2F7 | 3.30 | fail (small) |
| Light: tertiary on white | 1.73 | fail |
| Light: system orange text on white | 2.20 | fail |
| Light: system green text on white | 2.22 | fail |
| Light: system blue on white | 4.02 | fail (small) |
| Dark: system blue on #1C1C1E | 4.66 | pass |
| Dark: system orange on #1C1C1E | 8.28 | pass |
| White on print-gate red | 8.34 | pass |
| White on critical-popup red | 7.00 | pass |

- So dark mode (the default and the user's choice) passes for secondary
  text; light mode fails for small secondary text, orange and green text.
  The reviewer grades light separately and takes the weaker mode, so this
  caps "Accessibility and dark mode" by the light result.
- App uses: 14 tertiary-label texts (fail in both modes for real text), 15
  orange texts (warnings like "Sent, not confirmed by the printer yet",
  SD card missing), 4 green texts.
- Candidates:
  1. Tertiary only for decoration and placeholders; real text secondary.
  2. Status text in light mode uses darker variants (orange about #B25000,
     green about #1E7B34, both above 4.5:1 on white) through one status
     colour set in DesignSystem; dark mode keeps the system colours.
  3. Small secondary text in light mode: the system value is what Apple's
     own apps use, so keep it, but don't use it below footnote size and
     honour Increase Contrast (colorSchemeContrast is read 0 times today;
     system colours switch by themselves, custom ones don't).

### 8.3 VoiceOver

#### 8.3.1 Rules
- Labels for every key element; describe meaningful images; hide
  decoration; group related elements; titles and headings for navigation;
  tell VoiceOver about changes; support the rotor.
#### 8.3.2 PrintDeck audit
- 87 labels, 20 hints, 25 hidden, 25 combined groups, 10 values, 4 custom
  actions. Icon-only buttons without a label: 2 (sidebar footer RootView
  606, SD card refresh FilesView 93).
- Headings: 0 header traits. Panel titles ("Temperatures", "Speed and
  light"...) are plain text, so the rotor can't jump by heading. Candidate:
  .accessibilityAddTraits(.isHeader) on Panel and section titles.
- Changes: 0 announcements (see 5.2.2 and 7.2): banners, command results and
  empty/error states are silent.
- Wrong hint: Dashboard Light toggle says it opens Device (see 2.2.5).
- Camera: the live picture needs a label ("Live camera, printing layer 12
  of 240") and the readings tiles should group label+value (check).
- 3D model views: need a label naming the model and a hint for the gestures,
  plus button alternatives to pinch/rotate (View-from menu exists).

### 8.4 Motor and keyboard

- Targets 44x44 pt (minimum 28); spacing about 12 pt between bezelled
  controls. Candidate check: small icon buttons in the CAD tool strip and
  the jog pad.
- Alternatives to gestures: swipe actions on rows also exist in context
  menus (Library, History, SD card): good.
- Keyboard: 48 shortcuts and menus (see 3.2). The sidebar's collection view
  has focus turned off (round 7) to stop the focus engine's work and the
  stray focus ring. That costs arrow-key navigation of the sidebar with a
  hardware keyboard and may hurt Full Keyboard Access. Profile 2 runs with
  the hardware keyboard disconnected in the simulator; if it shows the focus
  cost gone, the focus change is only covering for the test machine and
  should be reverted.
- Timing: banners auto-hide (see 5.2.2); the print gate's 3-second waits are
  deliberate safety friction the user asked for, and they never act on their
  own, so they don't break 2.2.1.

### 8.5 Dark mode

- HIG: avoid an app-only appearance switch; the user explicitly asked for
  dark as the default, so the System/Light/Dark setting stays (their choice
  beats the guideline).
- Base vs elevated backgrounds: sheets and popovers get elevated colours only
  when they use system backgrounds. The critical sheet's bottom bar uses
  systemBackground (fine). Custom fills in the 3D viewers use fixed greys per
  scheme (ModelViewer 0.09/0.93, CadViewport 0.12/0.92): acceptable for a
  canvas.
- White-background thumbnails from model sites glow in dark mode. Candidate:
  dim thumbnails slightly (brightness -0.05 or a 4% black overlay) in dark
  mode, as the HIG suggests.
- Test with Increase Contrast and Reduce Transparency on (both), once each.

### 8.6 Candidates, ranked
1. Status colours that pass in light mode; tertiary only for decoration.
2. Header traits on panel titles; labels on the 2 icon buttons; fix the
   wrong hint.
3. VoiceOver announcements (shared with 5.2.2).
4. AX3 screenshot run to find clipped text.
5. Dim white thumbnails in dark mode.
6. Decide the sidebar focus change from Profile 2.

## 9. Speed

### 9.0 How the numbers are measured, and what inflates them

- The self tour (`-UITestSelfTour`) switches screens by itself three times and
  opens a model twice; FrameWatch records the longest frame in the 1.2 s after
  each switch (`frames.<tag>.worst_ms`) and, since a555a53, how soon the first
  frame came (`first_ms`).
- These run in the iOS simulator on a shared GitHub Mac, under XCTest. Apple's
  WWDC26 Power and Performance lab: profile on a physical device, because the
  simulator runs on the Mac's hardware and timings differ.
- XCTest turns on accessibility automation: in the profile, accessibility work
  (`UIAccessibility`, `XCTAnimationDidStop` logging, element snapshots) took
  100-455 ms of main-thread time per screen switch. People who don't use
  VoiceOver never pay this.
- UIKit's keyboard focus system: in the first profile, `UIFocusSystem
  updateFocusIfNeeded` (a search of the whole screen for something to focus)
  took 586 ms in the CAD switch alone. Apple forum reports tie this to a
  hardware keyboard being connected (forums 725306, 780494). The test
  simulator now runs without one (scripts/test-ios.sh).

### 9.1 Profile 1 (2026-12-22, build a555a53, symbolicated)

Main-thread busy time per screen switch, under the profiler:

| Screen | Busy ms | Biggest parts |
|---|---|---|
| Camera (first) | ~1350 | layout 393, accessibility 365, sheet 282, XCTest 201, sidebar list update 155 |
| Controls | 685 | commit 196, layout 123 |
| Device | 541 | commit 343, cell sizing 81 |
| Explore | 406 | commit 178, search bar 32 |
| Library | 319 | commit 153 |
| CAD | 1464 | focus search 586, accessibility 455, nav bar 163, split view transition 90 |
| Print queue | 1024 | split view transition 306, nav bar 139, commit 580 |
| SD card | 724 | commit 488, layout 270 |
| Settings | 285 | |
| Dashboard | 529 | |

Findings:
1. **CAD hid the sidebar with an animation** (`columns = .detailOnly` in a
   spring). `_UISplitViewControllerAdaptiveImpl _prepareTransitionToLayout`
   re-laid out the whole app every frame of the animation, on entering CAD and
   again on leaving it. Print queue follows CAD in the tour, which is why it was
   slow on every visit. **Applied**: CAD no longer hides the sidebar. Apple's
   HIG (Sidebars): "Avoid hiding the sidebar by default to ensure that it
   remains discoverable."
2. **Camera's longest stall** started 936 ms after the tap, when the first
   frame arrived: the toolbar gained a ShareLink, so the whole navigation bar
   was rebuilt (toolbar bridge, glass) on that frame. **Applied**: the share
   button is always there and disabled until a picture shows.
3. **The sidebar list** re-diffs on every switch
   (`UICollectionViewListCoordinatorBase.performUpdates` then a forced
   `layoutBelowIfNeeded`): 15-35 ms per switch, 155 on the first. Two rows
   change (`current`). Small; left as is.
4. **Commit and layout of each new screen** is the rest: SwiftUI layout
   (`_UIHostingView.layoutSubviews`, `StackLayout`, `_FlexFrameLayout`) and
   collection view cell creation for Forms.

### 9.2 Launch

#### 9.2.1 Research
- WWDC22 Link fast: launch time before main is spent loading dylibs,
  fixups and running static initializers; fewer dylibs, no work in static
  initializers.
- OCCT tracker issue 26551: since OCCT 6.5 every library initializes all of
  its type descriptors (Standard_Type) at load time through global
  variables; a change to create them on first use was merged, then found
  unsafe on some compilers (issue 27016). So OCCT still does real work at
  load time, per toolkit.
- Apple DTS (forums 130502): dlopen of an embedded, signed framework is not
  prohibited on iOS; a bare dylib can't ship; libraries opened with dlopen
  are not in the launch closure, so they load slower when opened, but only
  then.
- Case study (besthub, iPhone 6 Plus / iOS 12): 13 static SDKs moved to
  dynamic frameworks, 10 loaded lazily with dlopen: launch about 12% faster
  (about 817 ms saved). Pitfalls: framework deployment target, unique
  bundle ids, symbol clashes with -all_load.
#### 9.2.2 PrintDeck
- libOCCT.a (all TK toolkits merged by scripts/build-occt.sh) is linked
  statically (-lOCCT), so every OCCT static initializer runs before main on
  every launch, though only CAD needs it. Earlier measurement: 1.4-2.6 s
  before main in the simulator.
- Candidate (big, risky): wrap OCCT plus the C++ CAD kernel in an embedded
  dynamic framework and dlopen it the first time CAD opens, with a short
  "Getting CAD ready" state on that first open. Needs the CAD bridge to call
  through function pointers or an ObjC class looked up at runtime. Measure
  first: one profile run with launch-to-first-frame split into pre-main and
  post-main (xctrace App Launch template) to prove OCCT is the cost.
- Smaller candidate: check -dead_strip keeps unused TK toolkits out.

### 9.3 Switching screens

#### 9.3.1 Research
- Forum 721169: NavigationSplitView detail rebuilt on every selection;
  .id(selection) forces a full rebuild; keeping screens alive avoids it.
- WWDC26 group lab: toggling with opacity keeps a view; an `if` recreates it.
- HIG and WWDC25 208: switching should keep state.
#### 9.3.2 PrintDeck
- detailColumn applies .id(router.section), so every switch tears down the
  old screen and builds the new one from nothing, including its Form cells
  (Profile 1: commit 150-580 ms per screen, cell sizing 81 on Device).
- ShellFirst draws the title frame first, then the content 20 ms later. It
  hides the cost from the first frame but not from the total.
- Candidate: keep the last 3 visited screens alive in a ZStack and switch by
  opacity and hit-testing (with .accessibilityHidden on hidden ones),
  bounded to protect the 4 GB iPad 10th gen. Expected: return visits near
  zero commit cost. Risk: hidden screens still receive @Observable updates
  (live printer status every second), so each kept screen must stop its own
  timers and camera when hidden.
- Candidate: Forms with many rows (Device, Settings, SD card) become
  List/LazyVStack sections where possible; check SD card (commit 488 ms).

### 9.4 Sheets and the model viewer
- Forum 661910: sheets slow when the presenter animates; a context menu on
  every grid item adds cost. The model sheet already delays the 3D viewer
  350 ms; ShapeCache keeps 4 shapes (64 MB).
- Profile 1 model open: second open faster (cache hit). Candidate: start
  the shape parse on press-down (or on hover/long-press preview) so it is
  half done when the sheet appears.

### 9.5 3D (SceneKit)
- WWDC22 Power down: the fastest animation on screen sets the display rate;
  SceneKit views here use 30 fps in Low Power, 60 otherwise, and
  rendersContinuously only while moving (PrintPathViewer switches it off
  after a delay). Good.
- iPad 10th gen (A14): 60 Hz panel, so 60 fps is the ceiling; 120 Hz work
  does not apply.
- Candidate: cap the triangle count shown in the library preview (decimate
  above about 300k triangles) so big STLs don't stall the first render.

### 9.6 Images
- Applied this round: preparingForDisplay() for thumbnails and camera frames
  (decode off the main thread, juniperphoton write-up; WWDC18).
- Cache: 48 MB / 400 images NSCache; library thumbnails prefetched after
  launch (24).
- Candidate: Explore results thumbnails use the same decoder? Check that
  remote images go through ImageDecoder (AsyncImage decodes on the main
  thread at commit).

### 9.7 Camera
- Applied: frames redraw only the picture view (hasCameraImage split), the
  toolbar stays fixed, decode drops frames rather than queueing.
- Remaining: the first-frame timeout (7.2) and the 936 ms first-frame stall
  should be re-measured in Profile 2.

### 9.8 CAD
- Applied: no sidebar hide/show animation (was 90 ms plus 306 ms on leaving).
- Remaining: CAD's 455 ms accessibility and 586 ms focus were test-machine
  costs; Profile 2 will show what is left.

### 9.9 Explore (web views)
- SiteBrowser keeps one spare WKWebView warmed. WKWebView process launch is
  100-300 ms on first use; the spare covers it.

### 9.10 Memory and energy
- Caches are bounded (ShapeCache 4/64 MB, LayerPreview 2/96 MB, images
  48 MB) and NSCache empties on memory warnings; the comments note NSCache
  releases slowly, and the code clears caches on warning explicitly.
- Glass blur is the heaviest render cost; it turns solid with Reduce
  Transparency, the app's Solid setting, or Low Power Mode.

### 9.11 Speed candidates, ranked (pending Profile 2)
1. Keep the last 3 screens alive instead of .id rebuilds (biggest expected
   win on every switch).
2. Measure pre-main split; if OCCT dominates, load it lazily as a framework.
3. SD card and Device: lighter row containers.
4. Start model parsing on press.
5. Decimate huge meshes for previews.

### 9.x Sources read so far (being sorted into the sections above and below)

#### Apple: SwiftUI performance
- *Understanding and improving SwiftUI performance* (Xcode docs). Long view
  bodies and too-frequent updates cause hitches; do expensive work async and
  cache it; avoid work in init/body/onAppear; layout readers (GeometryReader,
  ScrollViewReader) re-run on layout changes; don't store closures in views
  (call a builder closure in init). PrintDeck: ShellFirst stores a builder
  closure; ScrollViewReader wraps the sidebar.
- WWDC23 *Demystify SwiftUI performance*. Narrow dependencies; no synchronous
  work in init/body; List gathers all IDs up front; keep a constant number of
  views per ForEach element (no `if` inside ForEach, no AnyView); filter in the
  model. PrintDeck: sidebar `ForEach(rows)` is filtered before; queue uses a
  stored array.
- WWDC25 *Optimize SwiftUI performance with Instruments* (session 306, via a
  write-up). SwiftUI instrument lanes; cause-and-effect graph; cache formatters;
  granular dependencies; environment changes notify every reader.
- WWDC26 *SwiftUI group lab* (8006). Extract subviews as View structs, not
  computed @ViewBuilder properties (a computed property is inlined into the
  parent's body and gets no separate invalidation); prefer `.opacity(cond ? 1 :
  0)` over `if` for toggling (an `if` recreates the view); avoid GeometryReader;
  `drawingGroup()` flattens dense graphics; heavy work off the main actor, then
  one state update. PrintDeck: RootView's sidebar, detailColumn and presented
  are computed properties (split for the compiler); making them structs would
  also scope updates.
- WWDC26 *Power and performance lab* (8003). Limit redraws with @Observable;
  predictable row sizes; AnyView only with evidence; right-size images;
  profile release builds on device.
- WWDC26 *Profile, fix, and verify* (268). Release builds; signposts around
  suspect code; low CPU during a hang means blocking (I/O, locks); Top
  Functions; replace existentials in hot paths; `@concurrent` for work that
  inherited the main actor (their example: thumbnail rendering); move file I/O
  off the main thread.

#### Apple: hitches and rendering
- Tech talk *Explore UI animation hitches and the render loop* (10855). Commit
  hitch = app's commit misses the frame deadline; layout and custom drawing run
  in commit.
- Tech talk *Find and fix hitches in the commit phase* (10856). Keep views
  lightweight; reuse views rather than add/remove; hide with `isHidden` instead
  of removing; avoid `layoutIfNeeded`; shallow hierarchies; images not yet
  decoded are decoded in the commit's prepare step, and images in a format the
  GPU can't use are copied.
- Tech talk *Demystify and eliminate hitches in the render phase* (10857).
  Offscreen passes: shadows without a path, masks, rounded-corner masks, and
  visual effects (blur, vibrancy). Fix with shadowPath, cornerRadius +
  cornerCurve instead of masks, fewer effect views.
- Liquid Glass write-up (juniperphoton): each glass effect has its own backdrop
  layer needing offscreen textures; group glass in a GlassEffectContainer to
  share one. PrintDeck: interactive glass was already removed (cc8e8b3);
  floating HUDs on Camera and model sheet each use their own glass.

#### Apple: images
- WWDC18 *Image and graphics best practices*. Downsample with ImageIO thumbnail
  at display size; decode off the main thread on a serial queue; prefetch.
  PrintDeck: ImageDecoder already downsamples with
  `CGImageSourceCreateThumbnailAtIndex`.
- Image decoding timing write-up (juniperphoton): images can still be decoded in
  the Core Animation commit on the main thread; `preparingForDisplay()` moves
  it off; `kCGImageSourceShouldCacheImmediately` alone doesn't. **Applied**:
  ImageDecoder now returns `preparingForDisplay()` images (camera frames and
  thumbnails).

#### Apple: launch, battery
- WWDC22 *Link fast* (110362). Fewer dylibs; no work in static initializers;
  chained fixups. PrintDeck: OCCT is the suspect for pre-main time (earlier
  measurement: 1.4-2.6 s before main in the simulator).
- WWDC22 *Power down* (10083). Dark backgrounds save up to 70% display power
  on OLED (iPad 10th gen is LCD, so less here); the highest-frame-rate
  animation on screen sets the display rate; set `preferredFrameRateRange` on
  display links. PrintDeck: SceneKit views use 30/60 fps and don't render
  continuously.

#### Engineering write-ups and forums
- Airbnb, *Understanding and improving SwiftUI performance*. `@Equatable` views,
  split large bodies into structs, a lint rule for body complexity; 15% fewer
  scroll hitches on Search.
- Forum: `.sheet` takes seconds (661910). The presenting view animates behind
  the sheet; a context menu on every grid item added cost; fullScreenCover
  avoids the scaling. PrintDeck: every library tile has a contextMenu and a
  zoom source.
- Forum: Swift Charts slow navigation (710597). Defer heavy subviews with a
  state flag set on appear. PrintDeck: same idea as ShellFirst and the model
  sheet's 350 ms viewer delay.
- Forum: toolbar items appear late after a push (794154). Toolbar changes are
  expensive with Liquid Glass. Supports keeping toolbars stable (Camera fix).
- Forum: NavigationSplitView rebuilds detail views (721169). `.id(section)`
  rebuilds the whole screen on every switch; keeping screens alive avoids it.
- List vs LazyVStack (fatbobman): List is collection-view backed and chooses
  only needed rows; LazyVStack builds every row before a jump target.
- SwiftUI vs UIKit in iOS 26 benchmark: List hitched more than
  UICollectionView in a heavy feed; Ice Cubes saw fewer hitches after building
  with the iOS 26 SDK.

#### Apple HIG for the other categories (sorted into sections 1-8)
- Accessibility: contrast 4.5:1 up to 17 pt, 3:1 for 18 pt or bold; default
  control size 44x44 pt, minimum 28x28; about 12 pt padding around bezeled
  controls, 24 pt around borderless; support text enlargement to 200%; keyboard
  navigation with Full Keyboard Access; Reduce Motion: tighten springs, replace
  slides with fades, avoid animating blurs.
- Dark Mode: semantic colors; at least 4.5:1, aim for 7:1 for custom colors
  and small text; base vs elevated backgrounds (sheets use elevated); soften
  white image backgrounds.
- Layout: order by importance, align and indent to show hierarchy, group with
  space or containers, progressive disclosure; use the scroll edge effect
  instead of a solid band behind controls; size classes, not orientation.
- Color: one meaning per color (don't use the accent for non-interactive
  text); color glass sparingly, only for the primary action.
- Writing: verbs on buttons; consistent capitalization per element type; no
  "we" in errors; clear next steps on empty screens; errors say how to fix;
  settings descriptions say what "on" does.
- Alerts: sparingly, only actionable; not at launch; title says what happened;
  specific button titles (not OK); Cancel for the safe way out; don't make
  Cancel the default.
- Motion: purposeful, brief, cancellable; avoid motion on frequent
  interactions; never the only signal.
- Feedback: status in context, alerts only for critical info, confirm only
  significant tasks, say why a command can't run.
- Sidebars: let people customize; disclosure groups; no more than two levels;
  don't hide by default; icon colors with a purpose.

## 10. Overall polish

Polish is the sum of the other nine plus the absence of small faults. The
reviewer's "Overall polish" score has followed the lowest of the others in
every round so far (rounds 1-7). Sources: everything above; HIG Designing for
iPadOS; WWDC25 356 "Get to know the new design system"; WWDC25 208; the
user's own rules (native, not AI-looking, no clutter, clear words, warnings
before risk, fast on iPad 10th gen).

### 10.1 What reads as "native" on iPadOS 26
- Standard menus (View with areas and sidebar toggle; Settings under the app
  menu; File > Open) — see 3.2.
- System dismiss buttons (Close x for view-only sheets) — see 3.4.
- Soft scroll edges by default on iPad (WWDC25 356) — see 1.4.5.
- Large titles everywhere at the top level — see 2.1.1.
- Share from the button as a popover — see 3.4.2.

### 10.2 Small faults found while researching (bug-sweep list)
1. Dashboard Light toggle's VoiceOver hint is the nozzle row's text.
2. "Skip 2 Parts" capital P.
3. "Pair with my PC" vs "Pair with your PC".
4. Library ⌘O and the menu's ⇧⌘O do near-identical things.
5. CAD design delete with no confirmation or undo (data loss).
6. 2 icon-only buttons without labels (sidebar footer, SD card refresh).
7. Timelapse errors without retry.
8. Camera spinner with no time limit.
9. Haptics setting on a device with no haptics.

### 10.3 Top 15 for round 8 across all categories (draft order)
1. CAD delete: confirm or undo. (Safety)
2. Keep the last 3 screens alive. (Speed)
3. Light-mode status colours and no tertiary text. (Accessibility)
4. VoiceOver announcements for banners, errors, results. (Feedback/A11y)
5. View menu, app-menu Settings, File > Open. (Navigation)
6. Dashboard connection failure: fix buttons that match the cause. (Errors)
7. Camera first-frame timeout. (Errors)
8. Reduce-Motion-aware transition helper. (Motion)
9. Ask before swipe-dismissing edited sheets. (Navigation/Safety)
10. One verb and one shortcut for adding files. (Wording)
11. Plain-language network error mapper. (Wording/Errors)
12. Header traits; fix the wrong hint; label 2 icons. (A11y)
13. Close (x) on view-only sheets. (Navigation/Polish)
14. Undo for history, macro and drawing deletes. (Safety)
15. Explore's three alerts folded into the Ready-to-print sheet. (Alerts)
Plus the small faults in 10.2 and Profile 2's findings.

Next: the deep pass (user's ask on 2026-12-22, "go 10x deeper then
everything so far combined"). Each section gets a "Deep pass" part below
with more sources per sub-part, screen-by-screen audits and measurements.

