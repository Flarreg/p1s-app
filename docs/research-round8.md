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
- (Corrected in the deep pass: a suspected wrong VoiceOver hint on the
  Dashboard Light toggle was a misreading of two excerpts printed together;
  the hint belongs to the Nozzle size row, where it is right.)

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
  4. (Corrected in the deep pass.) Explore's three alerts are alternatives,
     not a chain, with the defaults: "Print this model?" only when the
     person turns on Ask first (off by default); "Check before printing"
     only when they turn off the preview (on by default, the preview lists
     warnings instead). Default path: Print, the Ready-to-print sheet, and
     the plate question only when the printer still thinks a print is on
     the plate. Fine as it is.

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
- (Corrected in the deep pass: the macro dialog already shows the full
  G-code, "Sends this to the printer as it is: ...", ControlsView 621.)

### 6.4 Alerts and safety candidates, ranked
1. Confirm or make undoable the CAD design delete (data loss today).
2. Undo for single history deletes, macro deletes, Playground clear.
3. (Withdrawn, see 6.1.2 item 4.)
4. (Withdrawn: the run dialog already shows the G-code.)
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
  actions. Icon-only buttons without a label: 1, the SD card refresh
  (FilesView 93). (Corrected in the deep pass: the sidebar footer button is
  the Settings gear, which has a label.)
- Headings: 0 header traits. Panel titles ("Temperatures", "Speed and
  light"...) are plain text, so the rotor can't jump by heading. Candidate:
  .accessibilityAddTraits(.isHeader) on Panel and section titles.
- Changes: 0 announcements (see 5.2.2 and 7.2): banners, command results and
  empty/error states are silent.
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
2. Header traits on panel titles; a label on the SD card refresh.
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
1. (Withdrawn: the Light toggle hint was a misreading, see 2.2.5.)
2. "Skip 2 Parts" capital P.
3. "Pair with my PC" vs "Pair with your PC".
4. Library ⌘O and the menu's ⇧⌘O do near-identical things.
5. CAD design delete with no confirmation or undo (data loss).
6. 1 icon-only button without a label (SD card refresh).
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
12. Header traits; label the SD card refresh. (A11y)
13. Close (x) on view-only sheets. (Navigation/Polish)
14. Undo for history, macro and drawing deletes. (Safety)
15. (Withdrawn: Explore's alerts are alternatives, see 6.1.2.)
Plus the small faults in 10.2 and Profile 2's findings.

Next: the deep pass (user's ask on 2026-12-22, "go 10x deeper then
everything so far combined"). Each section gets a "Deep pass" part below
with more sources per sub-part, screen-by-screen audits and measurements.


---

# Deep pass (started 2026-12-22, user: "go 10x deeper then eveyrhting so far combined")

Method for this pass:
- D1 Measure: pixels of the latest screenshots (dark screens build d5b1116,
  light tour d5b1116), contrast sampling, fresh screenshots of the current
  build once runners free up, Profile 2, an AX3 text-size run, a launch split.
- D2 Read every view file in full, screen by screen, and record each finding
  with file:line, the category it hurts, and a candidate fix.
- D3 More sources for each sub-part where the first pass had one or none.
- Corrections to the first pass are marked "Corrected".

## D1 Measurements so far

### D1.1 Screenshot sources
- ui-results branches are overwritten per run. Available now: 22 dark
  screens (screen-dark, build d5b1116, before round 7's fixes) and 125 light
  tour shots (tour-full, build d5b1116, 67 states x orientations). tour-dark
  and main hold no images (runs were cancelled by runner capacity).
- Screenshots are JPEG at 1400x973 for a 2360x1640 screen (about 0.59x),
  so thin text is blurred: pixel contrast reads lower than real. Use them to
  find where dim text is, and the WCAG table in 8.2.2 for the real ratio.

### D1.2 Things seen in the dark screenshots
- A grey quarter-circle in the bottom-right corner of every screen is the
  iPadOS 26 window resize handle, not an app element. (Tell the reviewer so
  it is not graded as a stray spinner.)
- Camera (d5b1116): the sidebar row has a blue keyboard focus ring; round 7
  turned sidebar focus off. Fresh shots needed to confirm.
- Camera readings strip ("State", "Nozzle", "Bed", "Chamber") labels are
  caption-size grey over a dark card: smallest text on the screen.
- Dashboard AMS: material name, then "85%" or the spool name ("PETG HF") in
  caption grey under it; "Empty" in secondary. "Heater off" in secondary
  beside the value. "Speed 100% Standard": percent dimmer than the word.

## D2 Screen-by-screen audit

### D2.1 Dashboard (DashboardView.swift, 811 lines, read in full)
Speed
- body reads model.status at the top (line 32) and passes the whole
  StatusSnapshot by value to JobHeader, ConditionsPanel, FilamentPanel,
  PrinterPanel. Every printer report (about 1 per second while connected)
  re-runs DashboardView.body and every panel body, even when only one
  number changed. Perf counters dashboard.body, job.body, conditions.body,
  filament.body exist; read their rates from the next perf JSON.
  Apple (forums 806786, WWDC25 306): move fast-changing reads into small
  child views so only they update. Candidate: each panel reads the fields
  it shows from the model itself (or gets an Equatable slice), and the
  dashboard body reads only hasData/jobActive.
- .id(unit) (line 54) rebuilds the content when the unit changes: rare, fine.
Accessibility
- TrayView (line 679) sets its own accessibilityLabel, which replaces the
  combined children, so VoiceOver never hears the remaining percent or the
  spool name ("Slot 1, PLA, in use" but not "85% left"). Candidate: include
  remaining/name in the label.
- JobHeader separators Text("·") (lines 227, 234) are read aloud inside a
  .contain group. Candidate: accessibilityHidden on the dots.
- Humidity text turns orange at level 2 or below (line 613); SD "Missing"
  uses an orange tint (line 754): both fail contrast in light mode (8.2.2).
Navigation
- Every row in "Needs attention" goes to Device (line 569) whatever the
  alert is about (humidity, maintenance due, nozzle). Candidate: open the
  exact place (Maintenance list, AMS slot, nozzle row) and scroll to it.
Feedback
- Haptics on job state changes (line 63): no-op on iPad 10th gen (5.3).
Errors
- Camera panel while waiting for the first frame: spinner with no limit
  (line 710), same as the Camera screen (7.2).
- WaitingView "See the sidebar for how to fix it." (line 186) (7.2).
Wording
- "Takes three confirmations until the problem above is fixed" (line 249):
  matches the round 7 single safety sentence. Good.
- Heat confirmation message (line 400) names the user's own warning point.
  Good.

### D2.2 Camera (CameraView.swift, 319 lines, read in full)
Speed
- CameraShareButton (line 217) reads model.cameraImage in its body to build
  the ShareLink item, so this toolbar item re-runs on every camera frame
  (up to the stream rate). Round 7 kept the button from appearing late, but
  it still changes every frame, and toolbar changes are expensive under
  Liquid Glass (forums 794154). Candidate: a Transferable that fetches the
  latest frame when sharing starts (ShareLink(item: CameraSnapshot(model)))
  and reads only hasCameraImage for .disabled, so the bar never changes
  while frames arrive.
- The body reads model.status for the HUD and readings, so the whole screen
  body re-runs on each printer report (about 1 s). The picture itself is
  isolated (CameraFrame). Candidate: HUD and readings as child views that
  read the model themselves.
Accessibility
- Light button (line 86) has the label "Chamber light" but no value, so
  VoiceOver doesn't say whether it is on. Candidate: accessibilityValue
  "On"/"Off".
- Full screen zoom is pinch and double tap only (lines 249-257). Candidate:
  accessibilityAdjustableAction to zoom in/out, and a zoom menu or +/-
  buttons for people who can't pinch (HIG: offer alternatives to gestures).
- HUD slides in from the bottom (line 58) whatever Reduce Motion says (5.1.2).
Navigation
- Full screen uses a filled "Done" button top right (line 266). It only
  views, so the iOS 26 Close (x) fits better (3.4.2); keep Esc (it has
  .cancelAction already).
Wording
- Off state says "Camera is off" here (line 24) and "Camera off" on the
  Dashboard (DashboardView 721). Candidate: one phrase.
Errors
- Spinner with no time limit when the stream starts but no frame arrives
  (line 33) (7.2).

### D2.3 Controls (ControlsView.swift, 660 lines, read in full)
Layout and controls
- Heater - and + buttons have 32x28 pt labels in a bordered style
  (lines 247, 253); the HIG default target is 44x44 (minimum 28). Candidate:
  44 pt tall.
- Heater setpoint moves in 5 °C steps (lines 247-253) but shows °F by
  default (the user's unit): each tap jumps 9 °F to odd values (428, 437,
  446 °F). 0 to 482 °F (250 °C) is 50 taps. HIG Steppers: pair with a field
  for large changes. Candidate: steps of 10 °F in °F mode, tap the value to
  type one, and keep the preset chips as the quick path.
- Macro buttons are 32 pt tall (line 558). Candidate: 44.
- Macro delete is only in a long-press menu (line 566), with no undo (6.1.2).
Wording
- Fan names differ by screen: Controls says "Part cooling", "Auxiliary",
  "Chamber"; the Dashboard says "Part fan", "Aux fan", "Chamber fan".
  Candidate: "Part fan", "Aux fan", "Chamber fan" everywhere.
- Good: every control has a plain reason when it can't be used ("Home
  first, so the printer knows where the toolhead is.", "Heat the nozzle to
  at least 338°F first. It reads 77°F.", "Speed can be changed while
  printing."). The not-connected line at the top explains disabled panels.
  This answers 5.2.2 gap 3 for Controls; the gap remains elsewhere.
Accessibility
- G-code warning is orange footnote text (line 579): fails light contrast.
- Preset chip second line uses primary at 62% opacity (line 202): about the
  secondary-label level; dark passes, light borderline. Use .secondary.
- Jog buttons have full spoken labels ("Back, Y+, 10 millimeters"). Good.
Safety
- Run macro: dialog shows the G-code and warns when a print is running.
  Send in the console: no dialog, only the orange warning above the field;
  the console can be switched off in Settings. Acceptable for an expert
  tool; candidate: confirm only commands that move or heat (G0/G1/G28,
  M104/M109/M140/M190) while a print runs.
Speed
- ControlsView.body reads model.status and passes it down, so all six
  panels re-run on every report, same pattern as the Dashboard (D2.1).

### D1.3 Profile 2 (run 51160340791, build 4848fad: CAD no longer hides the sidebar; camera toolbar fixed; images prepared off the main thread)
The recording attaches after launch and catches the last tour pass, two
model opens and part of a repeat pass. The hardware-keyboard change
(752339f) was not in this build.

Frame metrics from the self tour (worst frame in the 1.2 s after a switch):
| Screen | Profile 1 first visit | Profile 2 worst of 3 |
|---|---|---|
| Camera | 1378 | 392 |
| CAD | 980 | 355 |
| Library | 696 | 606 |
| Print queue | 670 | 237 |
| Controls | n/a | 490 |
| Device | n/a | 423 |
| Explore | n/a | 586 |
| SD card | n/a | 276 |
| Settings | n/a | 371 |
| Dashboard | n/a | 321 |
- All screens together: worst-frame p50 276 ms, p95 586, max 606 (31
  switches); first frame p50 101 ms, p95 264.
- Model sheet: first open worst frame 1358 ms, second 635 ms.

Main-thread busy time per segment (profiler samples = ms):
- Screen switches now 220-455 ms each (Profile 1: 285-1464). No split view
  transition anywhere; CAD 434 (was 1464).
- Focus search fell to 3-45 ms per switch (was 586 in CAD) even without the
  keyboard change, so most of it came with the split view animation.
  Decision for 8.4: revert allowsFocus = false on the sidebar after the
  keyboard-less run confirms; arrow-key and Full Keyboard Access navigation
  are worth more than 30 ms.
- Accessibility + XCTest: 28-224 ms per switch, up to 550 ms per sheet. Test
  machine only.
- libMainThreadChecker appears in leaves: the test run has the Main Thread
  Checker on, which adds cost to every Objective-C call. Another test-only
  inflation.
- Sidebar list re-diff (UICollectionViewListCoordinatorBase.performUpdates)
  shows up in every segment: 15-60 ms per switch and 168 ms during the first
  model open, when nothing in the sidebar changed. RootView.sidebar is a
  computed property, so it is part of RootView.body; any RootView
  invalidation (router.section, a presented sheet flag, banner) re-diffs
  the whole List. WWDC26 8006: extract subviews as View structs so they get
  their own invalidation. Candidate: Sidebar as its own struct that reads
  only router.section, the visible sections and the two badges.
- Model sheet first open (6.44-8.87 s, 1591 ms): hosting layout 897, sheet
  presentation 363, accessibility/XCTest 553, sidebar re-diff 171. Leaves
  are dominated by swift_conformsToProtocolMaybeInstantiateSuperclasses
  (91 ms) and metadata cache lookups: first-time protocol conformance
  checks for the sheet's many view types. Second open is 635 ms. Candidate:
  warm the sheet's view types once after launch (build ModelDetail offscreen
  for a sample model while idle), and cut view-type variety in ModelDetail
  (ViewThatFits, safeAreaInset, options builder).
- Navigation bar hide on CAD (navBarHide 88 ms): CAD uses ShellFirst(title:
  nil) and hides the bar; switching to and from a screen without a bar
  re-lays out the bar each time. Candidate: keep a bar on CAD (inline title
  "CAD" with its own toolbar) so the bar never hides.
- Perf.summary.getter runs on the main thread during the tour (test-only
  perf export). Make sure it runs only when the test asks.

Launch (from Perf marks, same run, includes profiler attach and XCTest):
| Mark | ms after process start |
|---|---|
| before main | 1807 |
| models created (printer, library, explore) | 1827-1833 |
| scene body | 3812 |
| root body | 4107 |
| dashboard body | 4435 |
| sidebar appear | 5032 |
| first status (demo) | 7755 |
- Two gaps: 1.8 s before main (static initializers, dylibs: OCCT suspect,
  9.2) and 2.0 s between the models being created and the first scene body.
  The second gap is new information: something between App.init and the
  first WindowGroup body takes 2 s. Found by reading P1SApp.init: with
  -UITestSeed the init calls library.seedForUITests() after the "explore"
  mark, which builds the demo and test sample prints and writes them into
  the library on the main thread. So most of this gap is the test's own
  seeding, not what a person sees. Candidate for honest numbers: add a
  launch mark after seeding and report scene-body time from that mark; and
  a launch recording (xctrace --launch) without -UITestSeed for the real
  path. Pre-main 1.8 s stays the real launch question (OCCT, 9.2).

### D2.4 Device (DeviceView.swift, 703 lines, read in full)
Errors and feedback
- The whole Form is disabled when not connected (line 48) with no line
  saying why; Controls shows "Not connected to the printer. Controls show
  again once it reports." Candidate: the same line at the top of Device.
- Firmware page error (line 668) shows the message with no Try again;
  pull-to-refresh works but is hidden. Candidate: a Try again button.
Wording
- Slot menu item "Load into the Nozzle" (line 260) has a capital N; every
  other label is sentence case. Candidate: "Load into the nozzle".
- Plain explanations under each calibration step and nozzle material
  ("Hardened steel is for abrasive filaments like carbon fiber...") are
  strong; Print options footer says honestly that the P1S doesn't report
  these back.
Layout
- AMS slot tiles draw their own background (secondary at 8%, radius 10,
  line 282) inside a Form row: an ad-hoc radius and fill (1.5). Candidate:
  DS.inner radius and tertiarySystemFill like other tiles.
- Filament editor nozzle range steppers move 5 °C (9 °F) per tap (lines
  397-398), same as Controls (D2.3).
Accessibility
- AMS header humidity turns orange with "Dry the desiccant." (line 191):
  light-mode contrast (8.2.2).
- Slot tiles combine into one spoken label with material, range and amount
  left (line 288). Good, and better than the Dashboard tiles (D2.1).
Speed
- Device is one Form with 6-8 sections; Profile 1 showed commit 343 ms and
  cell sizing 81 ms on entering it; Profile 2 worst frame 340-423 ms.
  Form rows are self-sizing collection view cells; long explanatory rows
  (calibration) measure text each time. Keep-alive (9.3.2) is the main
  lever; secondary: move the calibration explanations into the footer or a
  disclosure so fewer rows measure multi-line text on entry.

### D2.5 Explore (ExploreView.swift, 461 lines, read in full)
Safety
- Corrected 6.1.2: with the defaults (preview on, ask first off), Print on a
  card downloads, slices and opens the Ready-to-print sheet; nothing reaches
  the printer without a second press there. Good.
Layout and visual
- Explore settings as a sheet (line 366) uses AmbientBackground. With the
  default plain background it is the grouped background; with the "tinted"
  option it adds an accent gradient from the top. The user rejects the AI
  look; a coloured gradient behind a settings form is one of its markers.
  Candidate: drop the tinted option, or keep it off sheets.
- Model cards: picture, name, creator and likes, small capsule Print: the
  App Store pattern the user asked for. Good.
Wording
- Section header "PC server (p1s-server)" (line 415) and "Slicer token":
  the program's file name is jargon to anyone but the user, but the user
  runs it and knows it by that name. Keep, but explain once in the footer
  (it does: "Run p1s-server on your PC or Steam Deck...").
- "Search “x” on more sites" heading changes with the query: clear.
Navigation
- The same Explore settings form saves as you go inside Settings
  (embedded, line 361) and has Cancel/Save as a sheet (lines 370-372). Two
  behaviours for one form; HIG allows both, but a sheet that loses typed
  tokens on swipe-down should ask first (3.4.2).
Errors
- Address error shows in red text (line 405): system red on white is about
  3.6:1 (below 4.5 for small text) in light mode. Candidate: red only on an
  icon, text in primary; or the darker accessible red.
- Search error uses InlineError with retry. Good. No-results uses the
  system search empty state. Good.
Speed
- prewarmBrowser 1 s after the tab draws (line 58): keeps the first site
  open fast. Explore worst frame 586 ms in Profile 2 (first visit with
  results grid and 12 site rows). LazyVGrid with RemoteThumbnail; check the
  thumbnails decode off the main thread (next item).

### D2.6 Library (LibraryView.swift, 528 lines, read in full)
Speed
- ModelDetail's Print… button reads the whole model file on the main
  thread when tapped (line 513, library.data(for:) calls modelBytes
  synchronously), then switches screens. A 20-50 MB 3MF stalls that tap.
  Candidate: read off the main actor (Task.detached) and switch when done,
  with the button showing progress.
- Every tile checks whether the library mixes file types by scanning all
  models (line 330: library.models.contains(where:) inside each tile's
  overlay). That is n x n string work on every grid render: 100 models =
  10,000 checks. Candidate: compute "mixed types" once in LibraryModel when
  models change.
- Each tile has a context menu and a zoom source (lines 48-50); forum
  661910 found per-item context menus add cost when a sheet presents.
  Keep (they are the right UI) but measure after the sheet warm-up idea.
- Perf hooks in the tap handler (line 42) are guarded by Perf.enabled
  (only with -UITestPerf), so no cost for real users.
Accessibility
- Tiles open with onTapGesture plus the button trait (lines 41-45).
  VoiceOver double-tap works; Full Keyboard Access and a hardware keyboard
  can't activate a tap gesture. Candidate: a Button with a plain style.
- Favourite star is system yellow (line 353): 1.51:1 on the light tile, under
  the 3:1 WCAG 1.4.11 minimum for meaningful graphics (dark: 12:1, fine).
  Candidate: orange-yellow with an outline in light mode, or the star in
  the meta line as text ("Favorite").
Navigation
- Model sheet: "Done" only (line 426); it holds options but nothing is
  saved by Done, so it acts as Close (3.4.2).
Wording
- Selection bar: "1 selected" / "3 selected", "Favorite"/"Unfavorite",
  "Add to queue", "Remove": short verb labels. Good.

### D1.4 More contrast numbers (WCAG formula, Apple's published colours)
| Pair | Ratio |
|---|---|
| System yellow FFCC00 on white | 1.51 |
| System red FF3B30 on white (text) | 3.55 |
| Increase Contrast red D70015 on white | 5.38 |
| Increase Contrast orange C93400 on white | 5.28 |
| Increase Contrast green 248A3D on white | 4.40 |
| Increase Contrast blue 0040DD on white | 7.56 |
| Yellow FFD60A on #1C1C1E (dark) | 12.05 |
| White on system blue 0A84FF (dark prominent button) | 3.65 |
| White on system blue 007AFF (light prominent button) | 4.02 |
- Prominent button labels are semibold body (17 pt bold counts as large),
  so 3:1 applies and both pass.
- The Increase Contrast variants are what iOS swaps in when that setting is
  on; using them for status text in light mode by default (8.2.2 candidate
  2) gives 4.4-5.4:1. Green 4.40 is just under 4.5 for small text, so status
  text in green should be at least 17 pt semibold or use a darker green
  (about 1E7B34).

### D2.7 3D preview (ModelPreview.swift, 539 lines, read in full)
Visual and speed
- Up to four separate glass surfaces float over the 3D view at once: the
  Model/Layers picker (line 264), the size label (280), the build-volume
  warning (287) and the control capsule (325), plus the hint (160). Each
  glass element has its own backdrop pass (juniperphoton Liquid Glass
  write-up; HIG Materials: avoid glass on glass, group controls).
  Candidate: wrap the overlay in one GlassEffectContainer (iOS 26) so
  neighbouring glass shares a pass, and draw the size label as plain text
  with a shadow instead of glass.
- The viewer is created 350 ms after the sheet starts (line 130), showing
  the saved picture first: good practice, keeps GPU setup out of the slide.
Navigation
- Share is two steps: the share icon makes a picture, opens a second sheet
  (SnapshotSheet, line 136) over the model sheet, and its own Share button
  opens the share view. Sheet over sheet (HIG Sheets). Candidate: make the
  picture and open the share view as a popover from the same button.
- Full-screen preview and snapshot sheets use "Done"; the snapshot puts it
  on the leading side (line 531), the others on the trailing side. One
  rule: Close (x) leading for view-only sheets (3.4.2).
Accessibility
- The 3D view has a label, its size as the value and a hint (lines
  202-204); the View-from menu offers fixed angles and Reset, so turning has
  a non-gesture path. Zoom has none. Candidate: Zoom in / Zoom out items in
  the View-from menu.
- "Bigger than the 256 mm build volume" in orange (line 285) on glass:
  light-mode contrast (8.2.2).
Wording
- Fallbacks explain plainly: "This file holds only the print instructions,
  so there's no 3D shape to show." Good.

### D2.8 Print queue (QueueView.swift 168) and History (HistoryView.swift 315), read in full
Wording
- History's Show menu lists "All, Finished, Failed, Cancelled" because the
  titles come from rawValue.capitalized (HistoryView line 21) and the case
  is spelled "cancelled". Everywhere else (PrintHistory.Outcome.title, the
  empty state) says "Canceled" (US). Bug: one British spelling in the UI.
  Candidate: use the Outcome titles.
- Summary details "Where the start was seen" and "Cancels not counted"
  (lines 229-231) are clipped phrases; "Only prints the app saw start" and
  "Canceled prints aren't counted" read as plain sentences.
Safety and feedback
- Single history Delete (swipe, menu) has no undo (6.1.2). Clear history
  asks first by default (setting on).
- History "Print again" reads the file on the main thread like Library's
  Print… (D2.6).
Navigation and gestures
- Queue: Remove and Try again exist only as swipe actions (lines 17-24); SD
  card puts the same actions "in plain sight" in a ⋯ menu (FilesView 38).
  HIG Accessibility: offer alternatives to gestures. Candidate: a context
  menu on queue rows with Try again and Remove (and the ⋯ menu like SD card).
- Reordering needs Edit mode (EditButton); drag in place works on iPad with
  a long press too. Fine.
Accessibility
- Done (green checkmark) and failed (orange triangle) icons in light mode:
  system green and orange are 2.2:1 on white, under 3:1 for meaningful
  graphics (WCAG 1.4.11). Icon shapes differ, so colour isn't the only cue;
  still, the darker variants pass.
- History rows combine into "name, outcome, duration". Good.
Layout
- History becomes a sortable Table in regular width (line 161), a grouped
  list in compact: the Files/Mail pattern. Good.

### D2.9 SD card (FilesView.swift 207, read in full)
- Folders are listed (folder icon) but tapping one does nothing and they
  have no menu (lines 21-36): a dead end. Candidate: open folders as a
  pushed list, or leave them out.
- Leading swipe "Save to library" is tinted yellow (line 70): white label on
  system yellow is about 1.5:1. Candidate: indigo or orange.
- Refresh toolbar button has no label (line 93); add "Refresh" (8.3.2).
- Empty card: "SD card is empty" with no description (7.2).
- Print again asks first, checks the printer isn't busy and goes through
  the fault gate (AlertCenter.clearToPrint), then opens the Dashboard. Good.
- Delete asks first by default (Settings > Safety); can't delete a file
  that is printing. Good.

### D2.10 Root, sidebar and footer (RootView.swift, 876 lines; body, sidebar, footer, banner read in full)
Speed
- RootView.body is `presented`, a computed property that holds the split
  view, the sidebar (also computed) and all overlays. Any change RootView
  reads (router.section, showPalette, showPlayground, showOpenFile,
  showSkipParts, model.isConfigured, model.settings, sidebar prefs) re-runs
  the whole body and re-diffs the sidebar List (Profile 2: 15-171 ms per
  event, D1.3). Candidate: Sidebar, Detail and Overlays as separate View
  structs, each reading only its own inputs. The file's own comment already
  keeps model.status out of RootView; this goes one step further.
- ScreenPrewarm builds Controls, Device, Print queue, Settings and CAD once,
  hidden, after launch (line 192); ViewerWarmup builds the 3D programs at
  2 s. Good ideas; the model sheet (1.4 s first open) is not prewarmed and
  should join (D1.3).
- Drop handler reads the dropped file on the main thread (line 294); the
  comment explains why (temporary copy). A large file stalls the drop.
  Candidate: copy the file to a temporary URL synchronously (fast), then
  read it off the main actor.
Safety and security
- "Trust the printer again" in the sidebar footer (line ~650) accepts a
  changed printer certificate with one tap. A changed certificate can mean
  a reset printer or someone in the middle of the connection. Candidate: a
  confirmation that says when it is expected (printer reset or replaced,
  firmware update) and what it means otherwise, ideally with the new and
  old fingerprints' first characters.
Errors
- Wrong access code: the footer says where to read the code on the printer,
  and the Dashboard says "See the sidebar", but neither has a button to
  type the new code. Candidate: "Enter the access code" opening Settings >
  Printer with the field focused (ties 7.2 item 1).
- "No update for 25 s. The status may be out of date." with Check now: good,
  but orange caption text (light contrast).
Navigation
- Playground sits in the sidebar's Printer group as a button that opens a
  full-screen page (line 64), while every other row is a place. HIG
  Sidebars: rows are areas. Candidate: keep it as a row but make it look
  like the others' selection-free action (an arrow.up.forward accessory),
  or move it to Controls' More menu only (it is also there).
- History is a tab of Print queue and its row stays selected (line 326):
  matches the App Store pattern. Fine.
Accessibility
- .focusEffectDisabled() on the sidebar (line 97) plus allowsFocus = false
  (round 7): see 8.4 decision.

### D2.11 CAD (CadView.swift 765, main view, toolbar, overlays, document menu read)
Safety
- "Delete design" sits in the title menu (tap the design name, line 478),
  below New, Duplicate, Rename and Open, and deletes the file with no
  confirmation or undo (CadStore.deleteDocument removes it from disk).
  Confirms 6.1.2 item 1 as the top fix.
Accessibility
- View bar buttons show one word under the icon but VoiceOver and Voice
  Control use a different name: "Fit" is labelled "Reset view" (line 279).
  WCAG 2.5.3 Label in Name: the spoken name must contain the visible
  words, or "Tap Fit" in Voice Control does nothing. Others pass by
  containing the word ("View angle", "Hide edges", "Show grid"). Candidate:
  label "Fit" as "Fit view" or show "Reset".
- View bar icons use a fixed 15 pt symbol and caption text (line 298)
  that don't scale with Dynamic Type; targets 48x42 (just under 44).
Feedback
- CAD has its own toast (store.message, capsule, auto-hides after 4 s,
  line 215) separate from the app banner (BannerView): two message styles
  and positions in one app, and the CAD one is not announced either.
  Candidate: CAD messages through the app banner.
Speed
- Profile 2 still shows 88 ms of navigation bar hide/show on entering CAD.
  ShellFirst(title: nil) draws a bare background with no title for the
  first frame, then CadView sets an inline title, so the bar goes from
  large (previous screen) to none to inline. Candidate: ShellFirst with the
  design name and inline mode so the bar changes once.
Layout
- Toolbar mixes a text "Print" with icon menus (2.2.2); the empty part card
  ("Empty part. Draw a sketch on the ground plane, then extrude it into a
  solid." + Start a sketch) is a good first-use state.

### D2.12 Print a file (PrintView.swift 468, read in full)
Speed
- Parsing the 3MF (model.preview, Rust) runs on the main thread: on load
  (line 151), on every plate change (166) and whenever the AMS count
  changes (rematch, 174, called from onChange of status.ams.count). A
  multi-plate 3MF of tens of MB re-parses on each plate tap. The file picker
  also reads the file on the main thread (74). Candidate: parse once off
  the main actor into a per-plate cache; plate taps read the cache.
Feedback
- Upload shows a determinate ring and percent (good), but has no Cancel
  (HIG Progress indicators: let people stop when it's safe). Candidate:
  Cancel during upload (before the print command is sent).
Accessibility
- "Choose tray" in red text (line 383) and the red footer (251): light
  contrast (D1.4 red 3.55). The Print button's reason line explains why it
  is disabled ("Choose a tray for every filament."). Good.
Safety
- Confirmation names the plate and time ("Print plate 2 (1 h 20 min)?")
  and asks to check the plate; then the fault gate (clearToPrint). Good.

### D2.13 Settings (SettingsView.swift 1558; structure, groups, pages, search read; PC server page read)
Navigation (information architecture)
- Path to a setting: Settings, then one of 4 groups, then one of 23 pages,
  then sometimes a sub-page (Saved printers > Add a printer; Demo printer >
  Try the alerts; Diagnostics > report). Every setting costs one more tap
  than iPadOS Settings, whose first page lists all pages in sections.
  Search (with "in: page" and typo tolerance) offsets it. Candidate to
  weigh: list all 23 pages in titled sections on the first page and drop
  the group level (the round 6 regroup made groups; ask before changing).
- The PC server appears twice: "PC server" (pair with a QR code, pinned
  certificate, health, unpair) and "Explore and slicer" (a raw "Computer
  address" and "Slicer token" under the header "PC server (p1s-server)").
  Pairing fills the slicer address by itself (useForSlicing), so the raw
  fields are a second, weaker way in. Candidate: Explore and slicer shows
  "Slicing on <paired PC name>" with a link to the PC server page, and
  keeps the manual address only under an "Enter address by hand" disclosure.
Wording
- Group and page titles are plain ("Print defaults", "Warnings and
  safety", "Alerts and banners"). Good. "Pair with my PC" vs the sheet
  title "Pair with your PC" (4.1.2).
- Setup steps show the exact commands (makepkg -si, systemctl --user enable
  --now p1s-server, p1s-server pair) with copy buttons: right for the user,
  who runs Arch.
Visual
- 23 page icons in about 15 colours, iPadOS Settings style. Colours repeat
  without meaning (green for Printer connection and Filament; red for
  Warnings and Alerts; orange for Units, Library and Failure detection).
  That is Apple's own pattern, so it reads native; keep.
Feedback
- PC server status uses green and orange text (light contrast, D1.4).

### D1.5 Fixed font sizes, re-counted
- 15 `.font(.system(size:))` uses: 13 are SF Symbols (icons in empty
  states, the gate, the CAD tool strip, the site browser) and 1 is a perf
  probe; the Settings header icon and the icon tiles too. No body text uses
  a fixed size. (Refines 1.1: the fixed sizes are icons; the text scale
  finding stands for caption and caption2 use, not fixed text.) Icons in
  text rows should still scale (Image with .font(.title2) or
  @ScaledMetric) so they keep up with text at large sizes.

### D2.14 First run and printer connection (SetupView.swift 262, read in full)
Layout
- First run shows the navigation title "Welcome" and, under it, a large
  "Connect your P1S" heading with an icon (lines 37-44): two titles at the
  top. Candidate: title "Connect your P1S" in the bar (large) and drop the
  in-form heading, or no bar title.
- The primary action "Connect" is a plain text button in its own Form
  section (line 106). On a first-run form it is the one thing to do.
  Candidate: a prominent full-width button pinned at the bottom
  (safeAreaInset), like Print a file and the model sheet.
- "How to get these details" (Developer Mode steps) is a closed disclosure
  under the heading: good progressive disclosure, and it warns that
  Developer Mode turns off Bambu Handy and cloud printing.
Security
- "Trust the printer's certificate again" (line 125) has no confirmation,
  same as the sidebar footer (D2.10). Candidate: the same confirmation.
Errors
- Port validation gives a fixable message ("The MQTT port must be a number
  from 1 to 65535."). The error row is red text (light contrast).
Wording
- "This app talks to the printer directly on your home network. No Bambu
  account or cloud is involved." Plain and reassuring.

### D2.15 Alerts presented from the root while a sheet is open (suspected bugs, to verify)
Reading CriticalAlerts.swift, PrintGateSheet.swift, AlertCenter.swift,
ReadyToPrintView.swift and ExploreModel together:
1. Print gate behind a sheet. Explore's Ready-to-print sheet (presented by
   ExploreView) has Print, which calls explore.send, then
   library.printNow, then AlertCenter.clearToPrint(). When a serious or
   critical alert stands, clearToPrint sets AlertCenter.gate and waits on a
   continuation for the answer. The gate sheet is presented by
   PrintGatePresenter, a background of RootView. RootView's window is
   already presenting the Ready-to-print sheet, and UIKit allows one
   presentation per presenter: SwiftUI normally logs "already presenting"
   and shows nothing. Then the continuation never resumes, the Print button
   stays in its sending state, and interactiveDismissDisabled(sending)
   (ReadyToPrintView line 53) stops the sheet from being swiped away. The
   person would be stuck until they force-quit. The UI tests reach the gate
   through Print a file, which is not a sheet, so this path is untested.
   Candidate: verify with a UI test (demo printer with a serious condition,
   Explore import, Print in the sheet). Fix options: present the gate from
   the topmost presenter (a UIKit helper that finds the top view
   controller), or have the sheet dismiss itself before asking, or show the
   gate inside the sheet that asked.
2. Critical popup behind a sheet. CriticalAlertPresenter marks an alert as
   shown (shown.formUnion) before presenting its sheet. If a sheet is open
   at that moment (model sheet, settings sheet, any editor), the popup can
   fail to present the same way, and because the alert is already marked
   shown it never pops up later. The red Dashboard card and the sidebar
   badge still show it, so it is not invisible, but the "gets in the way on
   purpose" popup is lost. Candidate: mark shown only once the sheet
   appears (onAppear inside CriticalAlertSheet), or present from the top
   view controller, and verify with a test that opens the model sheet and
   then triggers a demo critical condition.
3. Watch alert (WatchViews.swift line 15, failure detection finding) is
   presented the same way from a background view: same risk while a sheet
   is open. A spaghetti warning that never appears is a real-world miss.
These go to the top of the bug sweep list, after verification.
Sources for D2.15: Apple forums 725965 (SwiftUI logs "Attempt to present
... which is already presenting" and the new sheet fails; later sheets can
fail too), 762087 (a global sheet presented while another sheet shows fails
to appear; the workaround dismisses or suppresses the other sheet first).
Both support the suspicion; a UI test on the demo printer will settle it.

### D2.16 Skip parts (SkipPartsView 309) and Playground (PlaygroundView 693), skimmed for labels, states and safety
- Skip parts: plain reasons for every empty and error state ("This print
  file doesn't name its parts, so they can't be skipped one by one. Files
  sliced in Bambu Studio or OrcaSlicer name them."), Try again, a confirm
  that says it can't be undone, parts spoken by name with Selected/Skipped
  values. Only fault: "Skip 2 Parts" capital P (6.2.2).
- Playground: every tool says why it can't run (not connected, a print is
  loaded, home first, with a Home now button) and what the printer will do
  ("The bed lowers 5 mm, then the nozzle..."). Drawing has Undo stroke;
  Clear has no undo. Done is on the trailing side and also stops a running
  tool (line 103): that is a real action, so Done is right here.

### D2.17 AI-look markers, app-wide scan
- Gradients: 3 uses. The optional tinted background (DesignSystem 371,
  off by default), the speed colour ramp legend in the layer preview (data,
  fine) and an edge fade in the CAD tool strip (scroll hint, fine).
- Glass: 27 uses, all on floating overlays (camera HUD, viewer controls,
  banner, selection bar, CAD panels), none on lists or content: matches the
  HIG Materials rule.
- Shadow: one custom shadow, on the command palette (radius 24, 18%
  black). System popovers draw their own; a palette is not a system
  popover, so a shadow is needed, but 24/18% is heavier than Spotlight's.
  Candidate: radius 16, 12%.
- No emoji, no sparkle icons in content (the Playground sidebar row uses
  "sparkles", the system symbol for creative tools), no gradient text, no
  glowing borders. The app reads native on this axis; the risk is only the
  tinted background option.

### D5 tool: Xcode's automated accessibility audit
- XCUIApplication.performAccessibilityAudit() (Xcode 15+, WWDC23 session
  10035 "Perform accessibility audits for your app") checks the current
  screen for contrast, element detection, hit region size, Dynamic Type
  clipping and unsupported Dynamic Type, missing descriptions and
  traits. It fails the test with one issue per problem, and takes a
  handler to ignore known false positives.
- Plan: add one audit test that visits every sidebar screen and the main
  sheets in light and dark, and run it in the D5 run. It gives a count per
  screen instead of my reading of screenshots, and it covers contrast and
  text clipping at large sizes, the two weakest sub-parts found so far.
- Do not add the test to the normal suite yet: research only. It goes in
  the round 8 build list as a measuring tool.

### D2.18 Timelapses (TimelapseView.swift 293, read list, player and loading)
Speed
- After downloading a clip (50-200 MB by the file's own comment), load()
  writes it to the cache with data.write(options: .atomic) on the main
  actor (a View's async method runs there). A 200 MB write on the iPad 10th
  gen's storage is on the order of a few hundred ms, enough to freeze the
  screen right as the clip appears. Candidate: write in a detached task,
  or have the Rust side download straight to the file.
- The whole clip is held in memory as Data (up to 200 MB) while playing.
  The cached copy is memory-mapped (.mappedIfSafe), which is cheap; the
  freshly downloaded one is not. Candidate: after writing, reopen the file
  mapped and drop the downloaded Data.
- Playback paces itself with Task.sleep(1/fps) plus decode time, so it
  runs slow and drifts; fine for a timelapse, note only.
Feedback
- Download shows an indeterminate "Downloading 143 MB…" spinner with no
  percent and no Cancel. Leaving the screen cancels the SwiftUI task, but
  nothing says so. Candidate: a determinate bar if the FTP download can
  report progress, plus "Leaving this screen stops the download."
Wording and layout
- Rows and the player's title show the raw file name
  ("video_2025-12-20_10-30-00.avi" style). Candidate: the date and time as
  the title, size and length as the subtitle, file name only in a detail
  line.
Empty and error states
- "Can't read the SD card" and "Can't open this timelapse" have no Try
  again button; the list has pull to refresh, the player has nothing.
  Candidate: Try again in both (Skip parts already does this).
- Offline error text "Not connected to the printer" has no full stop and
  no way to connect; other screens use the shared offline state.

### D2.19 Maintenance (MaintenanceView.swift 142)
- "Hours before this iPad" is a Stepper from 0 to 20,000 in steps of 10.
  A printer with 1,500 hours needs 150 taps (or a long press that races
  past). Candidate: a number field with the number pad, keeping +/- for
  small changes. (Corrected: Settings rows are steppers too, see D2.24, so
  there is no existing number field to copy; it would be a new shared
  row.)
- Per-task "Every 200 h" uses the same Stepper (10-5000 step 10): fine for
  small nudges, same issue for big ones.
- "Mark as done" acts at once with no undo; a mistaken tap resets that
  countdown. Candidate: a toast with Undo (the app has an undo toast for
  library deletes).
- "Mark everything as done now" asks first and says intervals go back to
  the defaults: the confirm is right, but resetting the intervals is a
  second, unrelated effect folded into one button. Candidate: keep the
  person's intervals.
- Progress bars show how much of each interval is used; check their colour
  turns orange or red near due (read next lines).
- Checked: "Due" is orange text and an orange bar. Orange text on white
  is 2.2:1 (D1.5), so in light mode "Due" is the hardest word to read on
  the screen. Folds into the light-mode status colour fix. The row's
  VoiceOver reading is the title, an unlabeled progress value and "Due" or
  "120 h"; candidate: one combined label "Clean the carbon rods, due" or
  "..., 120 hours left".

### D2.20 Site browser (SiteBrowserView 321) and Jog pad (RemoteControlView 295)
Site browser
- Every icon button has a label (Back, Forward, Reload/Stop loading,
  Share, Clear, More, Open another site, Close <site>), the address field
  reads "Address, <host>", the files button reads "3 model files on this
  page". Safari's shortcuts are there (Cmd-L, Cmd-R, Cmd-[, Cmd-], close
  tab, close browser). Best-labelled screen in the app.
- "Close tab" in the More menu uses role .destructive (red). Closing a tab
  loses nothing worth a warning colour; Safari shows it plain. Candidate:
  plain role.
Jog pad
- Clear direction labels for VoiceOver ("Back, Y plus", "Bed up, Z
  minus"), position read as "X 128.0 millimeters", every disabled state
  says why (offline, print loaded, home first), Home asks first and says
  what will move, Park explains itself. Arrow keys and Page Up/Down jog.
- The help line says "set in Settings › Controls": checked, that page
  exists with that title. The other in-app paths checked the same way
  (PC server, Demo printer, Failure detection) also exist.
- Z moves are capped at 10 mm a tap even with the 50 mm step chosen, and
  the footer says so. Good.

### D2.21 Filament helpers (FilamentHelpersView 145): heater left on (safety)
- Purge heats the nozzle to 220 °C (428 °F) and Cold pull to 250 °C
  (482 °F). The sheet's Done button only closes it; nothing turns the
  heater off or reminds the person when they leave mid-way. Cold pull's
  own "Done, turn the heater off" appears only at step 3. The Playground
  and Controls screens set temperatures the same way.
- Does the printer turn an idle heater off by itself? Sources disagree:
  Bambu forum "Thermal auto shut off needed" (42888): a P1 held the bed at
  85 °C for an hour unattended, others report hours, and posters ask for a
  timeout; "After manually loading filament, temp does not set to 0"
  (8791): the hotend stays at 250 °C after a manual load, with one poster
  saying a 15-minute idle timeout turns heaters off. So the app can't rely
  on the firmware.
- The app has no alert for "heater on, nothing printing" (searched the
  Rust crates and Swift for an idle-heater check: none).
- Candidates (round 8, Alerts and safety):
  1. Closing Filament helpers while it set a temperature asks "Leave the
     nozzle at 482 °F?" with Turn it off (default) and Keep it hot.
  2. A serious alert after 15 minutes idle with a heater target above
     zero: "The nozzle has been at 428 °F for 15 minutes with nothing
     printing", with Turn off in the alert. Off for a set temperature the
     person chose in the last minute; fits AlertCenter's serious level
     (badge, no popup).
- Light mode: the green "Pull the filament out firmly in one go" line is
  green on white (2.2:1, D1.5).

### D2.22 Failure detection and PC server settings (DetectionSettings.swift)
- Honest limits section ("It measures the picture; it isn't a trained
  model. It needs the chamber light on, can miss filament the same color
  as the plate..."): exactly the kind of plain caveat the user asked for.
- Two wordings for the same iPadOS path: "Turn them on in the Settings app
  › Notifications › P1S." here, "iPadOS Settings › Notifications › P1S"
  in SettingsView 1150. Candidate: one wording, and a button that opens
  the app's page in iPadOS Settings (UIApplication.openNotificationSettingsURLString,
  iOS 16+) instead of describing the path.
- "Connected, version 1.2" in green text: light contrast again.
- Unpair asks first and says what happens on the PC side. Good.

### D2.23 CAD editors: undo (CadStore, SketchEditor, CadDrawing)
- CAD keeps its own undo and redo stacks (document steps with names,
  sketch steps capped at 200) and wires Cmd-Z / Shift-Cmd-Z to toolbar
  buttons in the drawing view. It doesn't register with the system
  UndoManager, so iPadOS's three-finger swipe and tap undo gestures do
  nothing in CAD. (Corrected: the Edit menu's Undo/Redo is wired, in
  P1SApp.commands, CommandGroup(replacing: .undoRedo), switching to the
  CAD history on the CAD tab with step names, so Cmd-Z works everywhere.
  Only the gestures, which go through UndoManager, miss.)
  Apple HIG, Undo and redo (read 2026-12-22): "people can use a
  three-finger swipe to initiate an undo or redo", and "People generally
  expect to initiate undo and redo in system-supported ways, such as ...
  using keyboard shortcuts on a Mac or iPad". Same page: "Briefly and
  precisely describe the operation to be undone", e.g. "Undo Name"; and
  "Show the results of an undo or redo" (scroll or highlight what came
  back). "Avoid placing unnecessary limits on the number of times people
  can undo": the sketch's 200-step cap is fine, it is far past normal use.
  Candidate: forward CadStore's undo/redo to the scene's UndoManager
  (@Environment(\.undoManager)) with the step names, keeping the stacks.
- Sketch steps are all named "Sketch edit", so the Undo button's menu
  and VoiceOver say "Undo Sketch edit" whatever the step was. Document
  steps carry real names. Candidate: name sketch steps by tool ("Add
  line", "Trim", "Dimension").
- Sketch undo clears the selection each time: fine.
- Destructive actions: Delete in the drawing toolbar has role destructive
  and is undoable; the design delete in the CAD title menu (D2.11) is the
  one that isn't.

### D2.24 Print warning sheet (PrintGateSheet 472) and Settings number rows (SettingRows 219)
Print warning sheet
- Built to the user's own spec from earlier rounds: three steps for a
  critical warning, a 3-second wait on step 2 with a count in the button,
  a GitHub-style "Final chance" step where they type "print anyway". The
  serious level is one plain "Print anyway?" question. No changes planned
  beyond D2.15 (the sheet can fail to show from inside another sheet).
- VoiceOver: during the wait the button's label changes every second
  ("I understand the risk (3)", "(2)", ...) and carries a hint
  "Available in 3 seconds"; a changing label can be re-read each second.
  Candidate: keep the label fixed and let the hint and the WaitBar carry
  the count, with one announcement when it becomes available.
Settings number rows
- Every number setting is a Stepper (20 settings). Painful ranges: roll
  weight 250-3000 g in 50 g steps (up to 55 taps), wattage 30-1000 W in
  10s (97), cost per kWh 0-1 in 0.01 (100), cost per kg 0-200 in 1s
  (up to 180 from the default). Candidate: one shared row that shows the
  value as a tappable field (number pad, validated against the range)
  beside the +/- buttons, used by Settings, Maintenance and Controls.
- Temperature settings are stored in °C with 5 °C steps and shown in the
  person's unit, so in °F each tap jumps 9 °F (482, 491, 500). Same issue
  as the Controls heater steppers (D2.3). Candidate: when the unit is °F,
  step in 10 °F and store the converted °C value, so the shown numbers are
  round.

### D2.25 CAD inspector number rows (CadInspector.swift 1080-1150)
- The best number control in the app: drag sideways on the name to scrub
  (0.1 mm or 0.5° per point, rounded to the step, as in Fusion), type an
  exact value or an expression ("= 42.5" shown under it), commit on
  return or on leaving the field, and a VoiceOver adjustable action on the
  name.
- VoiceOver gap: the TextField's only text is its placeholder ("0"), so
  it reads as "12.5, text field" without saying Width or Depth; the name
  is a separate element. Candidate: .accessibilityLabel(title) on the
  field, or combine the row into one adjustable element with the field as
  its edit action.
- This row is the model for the shared number row proposed in D2.24
  (field + adjust), so Settings and Maintenance would gain typing without
  a new design.

### D2.26 Command palette (CommandPalette.swift)
- Opened by Cmd-K or by tapping the sidebar's search field, so many opens
  are by touch. The "esc" key chip shows either way; with no keyboard it
  means nothing. Candidate: show it only when a hardware keyboard is
  attached (GCKeyboard.coalesced != nil), and otherwise rely on tap
  outside plus a visible Cancel, like Spotlight on iPad.
- Rows are tap gestures with the button trait added and children
  combined: VoiceOver reads them as buttons, but Full Keyboard Access and
  Switch Control can't focus a tap gesture. Candidate: real Buttons with a
  plain style.
- Empty result: "Nothing matches "xyz"". Candidate: add a way forward,
  "Search the library for "xyz"" or "Search Explore", since the palette
  already searches models.
- Shadow 24 pt at 18% black: heavier than Spotlight (see D2.17).
- The dimmed background closes the palette on tap, but VoiceOver users get
  no close element except the hidden cancel button (accessibilityHidden).
  Candidate: .accessibilityAction(.escape) (two-finger scrub) on the
  palette to close it.
- The palette is an overlay, not a presentation, and isn't marked modal
  (.accessibilityAddTraits(.isModal)), so VoiceOver can swipe past it into
  the sidebar and screen behind, which are still live. Candidate: mark the
  palette container modal.

### D2.27 Design system (DesignSystem.swift)
- Radii: card 20, tile 14, inner 10; spacing 16; two springs (0.32/0.86
  and 0.25/0.9). Concentric check: a tile inside a card with 16 pt padding
  "should" have 20 - 16 = 4 pt corners to share the card's centre; the app
  uses 14, so nested corners look slightly fat at the inside edge. Apple's
  fix on iOS 26 is ConcentricRectangle / .containerShape (nilcoalescing,
  "ConcentricRectangle in SwiftUI"), which sheets and popovers already
  supply. The app targets iOS 17, so it would need an availability check.
  Low priority: real Apple apps nest 10-12 pt tiles inside 20+ pt cards
  too; note only.
- Surfaces: contentSurface (cards), glassSurface (floating controls),
  solidSurface and materialSurface (settings-driven fallbacks). One clear
  rule per use; matches D2.17.

## D3 Sources per sub-part (deep pass)

### D3.1 Speed: the 91 ms of swift_conformsToProtocol on first model open
- Emerge Tools, "The Surprising Cost of Protocol Conformances in Swift":
  each uncached conformance lookup scans every conformance record in every
  loaded image (O(n)); measured on an iPhone 7 / iOS 15.1: first check
  about 20 ms (page-ins), cache miss about 3.8 ms, negative result about
  0.9 ms, cache hit about 0.0004 ms. Large apps (Uber, DoorDash, Grab) spent
  over 100 ms in these checks at launch. Advice: fewer runtime casts
  (as?/as!), fewer unused conformances in release builds.
- Emerge Tools, "iOS 16 launch time": iOS 16 precomputes conformances in
  the per-app dyld closure, skipping the scan. The closure isn't always
  used, e.g. when the app is launched from Xcode.
- What it means here: our profiles launch the app through xcodebuild test
  (Corrected: the Main Thread Checker is already off for tests,
  project.yml disableMainThreadChecker), so the 91 ms of first-time conformance
  checks in Profile 2's model open (and part of launch) is likely smaller
  in the sideloaded .ipa. It is first-time cost only (cached after), which
  matches the model sheet going 1358 ms then 635 ms on the second open.
- Action: no code change for conformances themselves. The D4 run should
  profile a Release build launched normally (not under xcodebuild test) to
  get honest numbers; plan: xctrace record --launch on the installed app
  in the simulator from the workflow, with -UITestSeed passed only to the
  test runs.

### D3.2 Speed: views that redraw on every printer report
Source: Apple, "Understanding and improving SwiftUI performance" (Xcode
docs, read 2026-12-22). Key points:
- "Keep your view bodies fast. The code in a view body needs to be
  efficient and rely on limited dependencies."
- Too-frequent updates come from a view that "observes properties on an
  object that has other observable properties"; @Observable tracks only
  the properties a body reads.
- "Reduce the scope of simultaneous layout and state updates by moving
  views with state dependencies that don't affect the layout into a
  separate view hierarchy."
- Stored closures that capture self make a view update whenever the parent
  changes; action closures (Button) are fine. The app's 10 stored
  closures are all action closures, so this rule is already met.
- Instruments' SwiftUI template marks body updates over 500 µs orange and
  over 1 ms red, and has a cause graph ("Show Causes"). Our profiles use
  Time Profiler only; the D4 run should add the SwiftUI instrument
  (xctrace record --template SwiftUI) to get per-view update counts.
Applied to PrintDeck:
- PrinterModel.status is one optional struct, so any view that reads
  model.status (or a field through it) depends on the whole report. 4 views
  read it only to redraw (AlertBadge in the sidebar, CriticalAlertPresenter,
  CriticalAlertCard, DeviceView), because AlertCenter.alerts is a computed,
  memoised value (memo is @ObservationIgnored, inputs compared by value).
  Each report then re-runs those bodies and rebuilds the maintenance list
  and Inputs to compare, even when the alert list didn't change.
- Candidate: make AlertCenter store the alert list as a real observed
  property, recomputed once per report by PrinterModel (one evaluation),
  and assigned only when it differs. Views then read alerts and stop
  reading status. Expected: the sidebar badge, the hidden presenter and
  the Device header stop redrawing on every report; the sidebar List
  re-diff (15-171 ms per segment in Profile 2) loses one cause.
- Dashboard reads model.status in 9 places; D2.1 already lists splitting
  the cards into child views that take only their own fields (Equatable
  inputs), so only the card whose numbers changed redraws.

### D3.3 Speed: opening the model sheet (1358 ms first, 635 ms second)
Sources:
- Apple, SCNSceneRenderer.prepare(_:completionHandler:): "By default,
  SceneKit lazily loads resources onto the GPU for rendering ... can lead
  to stutters ... use this method to prepare content for drawing before
  adding it to the scene. SceneKit uses a secondary thread." Also async.
- Apple DTS on forum thread 821923: first-run SceneKit hitches are "likely
  lazy Metal shader compilation and GPU resource setup, cached to disk
  after first use"; suggests sceneView.prepare([rootNode]) before showing,
  and warns it may not compile every pipeline variant.
- The documentation lists SceneKit availability as iOS 8.0-26.0: SceneKit
  is deprecated as of the 26 SDKs (Apple points new work at RealityKit). It
  still runs; a RealityKit move is far outside round 8. Note only.
Applied to PrintDeck (ModelViewer.swift 66-75):
- makeUIView builds the whole scene (plate, lights, the model's geometry)
  synchronously inside SwiftUI's layout of the sheet; Profile 2 put 897 ms
  in host layout on first open. Candidate: create the SCNView with an
  empty scene, build the nodes off the main thread, call
  view.prepare([world]) asynchronously, then add the node and fade it in
  (0.15 s, none with Reduce Motion), with the library thumbnail shown in
  the same frame meanwhile. The sheet should then appear in one frame and
  the model a moment later, the way Files and Quick Look show a preview
  picture before the 3D model.
- The simulator in CI starts with no shader cache every run, so the first
  open in every profile pays shader compilation that a person's iPad pays
  once after install. Keep reporting first and second open separately.

### D3.4 Speed and navigation: rebuilding the screen on every switch
How it works now (RootView 130-152): the detail column is one
NavigationStack whose root is detail(for: section) with .id(section), so
every sidebar switch destroys the old screen and builds the new one from
scratch: its state, scroll position and any pushed page (a Settings
subpage, a timelapse) are lost, and the build cost (220-455 ms busy per
switch in Profile 2) is paid on every visit, not just the first.
Sources:
- Apple forums 721169 "How to avoid rebuild view when tap on different
  button on NavigationSplitView" and 745147 (detail NavigationStack reset
  to its root on selection change): both report the same reset; the
  answer given in 721169 is to keep a navigation path per sidebar item in
  a model outside the views, so the pushed pages come back.
- What the user asked for ("why doesn't it do what discord does for
  opening new things"): Discord keeps recently opened views alive and
  switches instantly.
Options, with costs:
1. Keep each screen's state outside the view (scroll anchor, pushed path,
   filters) in a per-section store, rebuild the view on return. Cheap in
   memory; doesn't remove the build cost.
2. Keep the last 3 visited screens alive in a ZStack, the inactive ones
   hidden (opacity 0, no hit testing, accessibilityHidden) and told they
   are inactive through an environment value, so they stop the camera
   stream, the 3D view's rendering and any timers. Switching back to a
   kept screen costs one frame. Costs: memory for 3 screens (the camera
   and 3D views are the heavy ones, and the inactive flag must release
   their frames), and kept screens still observe the printer model, so
   they redraw on reports unless their bodies check the flag first.
   Profile 2 measured focus cost 3-45 ms, so this is affordable if the
   Dashboard split (D3.2) lands first.
3. Both: option 2 for the last 3, option 1 for everything else.
Plan for round 8: option 3, measured in the profile run (switch back to a
kept screen should be under 50 ms; first visits unchanged). Keep the
"No fade between screens" rule from the code comment.

### D3.5 Alerts and safety: when to confirm, when to offer undo
Sources:
- NN/g, "Confirmation Dialogs Can Prevent User Errors (If Not Overused)":
  "Use a confirmation dialog before committing to actions with serious
  consequences"; "Do not use confirmation dialogs for routine actions";
  "if you warn people too much, they stop paying attention"; label buttons
  with the outcome ("Delete file", "Keep file"), not Yes/No; be specific,
  not "Are you sure?"; for the most dangerous actions an unusual step such
  as typing a word, reserved for rare cases; and "do go to great lengths
  to provide undo".
- Microsoft Windows UX guidelines, Confirmations: appropriate "if the
  action has significant consequences or cannot be easily undone", when it
  has consequences people "might not be aware of", or "security
  implications"; avoid when undo exists (the Recycle Bin example), for
  frequent actions, when abandoning a task, or "just because there is the
  possibility of users making a mistake".
Audit of PrintDeck's 30 confirmation dialogs against those rules:
- Physical-risk confirms are right and specific: Stop this print, Home all
  axes, Heat the nozzle to 482 °F, Is the build plate clear, Start
  calibration, Trace this outline, the nozzle size change.
- Data confirms with no undo are right: Clear print history, Reset all
  settings, Put every page setting back, Remove this printer, Delete all
  crash reports, Unpair this PC, Forget (a saved site).
- "Print this model?" (ExploreView) confirms a routine action that the
  person just pressed Print for, and the print gate already asks when
  anything is wrong. Check: it is the "ask first" option, off by default
  (D2.5 correction), so fine.
- Missing confirms by these rules: Trust the printer's certificate again
  (security implication, one tap, two places: footer and Setup). Missing
  undo by these rules: delete design in CAD (serious, irreversible, no
  confirm), Maintenance "Mark as done", Playground drawing Clear.
- Wording: every confirm checked uses outcome labels ("Stop print",
  "Delete", "Mark all done"), none uses Yes/No, and the titles name the
  thing. Meets NN/g.
- The typed-word step (print gate's "Final chance") is used once, for
  printing past a critical warning: the rare case NN/g reserves it for.
- Verified by listing every button inside the 30 dialogs: no Yes/No/OK.
  The two vaguest are "Change it" (nozzle size) and "Run it" (macro);
  candidates "Set 0.6 mm nozzle" and "Run macro". Minor.

### D3.6 Feedback: which waiting indicator for which wait
Source: NN/g, "Progress Indicators Make a Slow System Less Insufferable":
under 1 s no looped animation (but some immediate feedback); from about
1 s show an indicator; looped (spinner) for 2-10 s; percent-done for 10 s
or more, or for a set of items ("Updating address 3 of 50"). In a
University of Nebraska-Lincoln study, people shown a looped indicator
waited about three times longer than with none.
Audit of PrintDeck's long waits:
- Upload to the printer: percent ring, then "Starting the print". Meets it.
- Explore download: percent bar. Meets it.
- Playground run: steps done of total. Meets it.
- Timelapse download: spinner only, for a 50-200 MB file over the LAN.
  At a few MB/s that is 20-60 s, well past 10 s: needs a percent bar
  (D2.18). Check whether the Rust FTP download can report bytes; if not,
  that is a small FFI addition (a progress callback, as the upload has).
- Reading the SD card, "Checking every pair of bodies" (CAD
  interference), "Listening for the tune": spinners with a label. The
  first is usually 1-3 s (fine). The CAD check is pairs of bodies, a
  known count: candidate "Checking pair 12 of 45". The tune listening
  scales with the file length: candidate percent of the file processed.
- Camera first frame: a spinner with no time limit (D2.2). Candidate from
  the first pass stands: after 8 s say it's still trying and offer
  Reconnect.

### D3.7 Accessibility: contrast for icons, bars and state (WCAG 1.4.11)
Source: W3C, Understanding SC 1.4.11 Non-text Contrast (WCAG 2.2, AA):
"The visual presentation of the following have a contrast ratio of at
least 3:1 against adjacent color(s)": the parts of a control needed to
see and use it, state indicators (selected, focused), and graphical
objects needed to understand the content (icons, chart lines). Disabled
controls, decorative parts and logos are exempt. A hue-only state change
like "yellow versus white stars" is called out as likely to fail 1.4.1
Use of Color too.
Applied (light mode, against white, values from D1.5):
- Favourite star, yellow, 1.51:1: fails 1.4.11 as a state indicator.
  Candidate: a darker gold in light mode (system yellow's Increase
  Contrast variant, or a filled star with an outline), and the filled vs
  outline shape already differs, which helps 1.4.1.
- Orange (2.2:1) and green (2.2:1) used for status dots, the Maintenance
  "Due" bar and the tray bars: fail 3:1. Red (3.55:1) passes 1.4.11
  but fails 4.5:1 as text (1.4.3).
- Dark mode: all of these pass 3:1 on the dark grouped background.
Fix direction (same as D1.5): in light mode use the Increase Contrast
variants for status colours (orange C93400 5.28:1, green 248A3D 4.40:1,
red D70015 5.38:1), which pass both 1.4.3 for large text and 1.4.11, and
for small text green 248A3D (4.40) still falls just short of 4.5, so
status text keeps a label word next to the colour ("Due", "Low").

### D3.8 Accessibility: VoiceOver announcements and timed banners
Sources:
- Apple, AccessibilityNotification.Announcement.post() (iOS 17+): "Your
  application might need to post accessibility notifications if you need
  assistive technologies to make announcements, or have user interface
  components that change very frequently or that appear and disappear."
- WWDC23 "Build accessible apps with SwiftUI and UIKit" (10036, via
  Orange's a11y notes): iOS 17 added priority levels for queued
  announcements, and the isToggle trait for button-like toggles.
- W3C, Understanding SC 2.2.1 Timing Adjustable (Level A, read
  2026-12-22): for each time limit, the person can turn it off, adjust it
  "over a wide range that is at least ten times the length of the default
  setting", or extend it. A toast that disappears is fine "if users can get
  the same information another way"; otherwise it must meet the criterion.
  PrintDeck's banner durations are 2/3/6 s (errors x2): Long is 2x Normal,
  not 10x, and the Undo in a banner can't be reached any other way, so the
  Undo banners don't meet 2.2.1 today. An "Until I close it" duration
  option would meet the turn-off rule.
Audit:
- The app posts no announcements at all (searched for
  AccessibilityNotification, UIAccessibility.post: none). Banners
  ("Sent to the printer", errors, deletes with Undo) appear at the top and
  vanish after 2/3/6 s (errors double), set in Settings. With VoiceOver,
  focus stays where it was and the banner is never read unless the person
  swipes to it in time. The Undo button in it is the only undo for several
  deletes.
- Candidates:
  1. Post an announcement with each banner (errors at high priority,
     confirmations at default), text plus ", Undo available" when it has
     Undo.
  2. While VoiceOver or Switch Control is running, keep banners with Undo
     until dismissed (or at least the Long duration), meeting 2.2.1, and
     add a Magic Tap / escape action to undo the last change.
  3. isToggle on the custom on/off buttons (chamber light tile, CAD tool
     strip toggles that use isSelected today, Library select mode) so
     VoiceOver says "switch button, on".
- Also announce: print started, print finished/failed (if the app is open),
  connection lost/restored, and a critical alert (the popup sheet does get
  focus, so that one is read already).

### D3.9 Errors: what the person reads when something fails
Source: NN/g, "Error-Message Guidelines" (read 2026-12-22): plain language,
"Avoid technical jargon"; be specific about what happened; "offer some
potential remedies"; don't blame; keep input so they fix rather than
restart; never colour alone; modal dialogs only for serious problems.
How errors reach the screen: Rust error text goes through describe()
(PrinterModel.swift), which only capitalises the first letter. So these
texts from the crates are shown as they are:
| Source (crate) | Shown as | Problem |
|---|---|---|
| bambu-ftps | "Network error: Connection refused (os error 61)" | OS jargon, no remedy |
| bambu-ftps | "The printer's FTP server didn't answer within 30s" | "FTP server", "30s" |
| bambu-ftps | "FTP server said 550: ..." / "Unexpected FTP reply: ..." | protocol codes |
| bambu-mqtt | "MQTT client error: ..." / "Connection closed" | jargon / no remedy |
| bambu-mqtt | "The printer refused `pause`: ..." | backticks, raw command name |
| bambu-cam | "...check the access code and that LAN Only Mode is on" | Setup says Developer Mode; two names for the setting |
| p1s-core | "Camera: <inner error>" | prefix plus raw text |
| p1s-library | "Damaged 3MF: invalid Zip archive: ..." / "The glTF JSON is damaged: expected value at line 1" | parser text |
| p1s-explore | "No connection: <reqwest error>" | library text |
| bambu-tls | "Fingerprint must be 64 hexadecimal digits" | only reachable by typing a fingerprint; fine for that screen |
Good ones already: "The printer didn't answer within 10s; the command may
still have worked" (honest), "There's no microSD card in the printer",
"Plate 2 isn't sliced in this file", "Copies must be between 1 and 50".
Candidate (round 8, top-15 item 11 "error mapper"):
- In describe(), map by error case plus known inner kinds to a plain
  sentence and a remedy, keeping the raw text in Diagnostics (and behind a
  "Details" disclosure where an error has its own screen):
  - connection refused / timed out / host unreachable: "Can't reach the
    printer at 192.168.1.40. Check it's on and on the same Wi-Fi." +
    Try again.
  - FTP 550 on upload: "The printer couldn't save the file. The microSD
    card may be full or locked."
  - access code rejected: "The printer turned down the access code. It
    changes when the printer restarts after an update." + Fix in Settings
    (top-15 item 6).
  - damaged file: "This file is damaged or isn't a 3MF the app can read."
  - durations: "within 30 seconds", not "30s".
- One name for the printer setting the camera needs (check the current
  Bambu firmware name: Developer Mode on recent firmware with LAN Only
  Mode under it) used in both Setup and the camera error.
Checked the setting names (SimplyPrint help "Bambu Lab LAN Only Mode and
Developer Mode: how to enable", read 2026-12-22): on P1 printers it's
Settings > WLAN, turn on LAN-only Mode, restart the printer, then a
Developer Mode switch appears in the same menu (P1 firmware 01.08.02.00 or
later). Bambu's own wiki page "Enable developer mode" says it exposes
MQTT, the live stream and FTP, but gives no menu path. So the camera
error should name both in order: "Check the access code, and that LAN-only
Mode and Developer Mode are on (printer Settings, WLAN)."
Setup's four steps already match this order and wording.

### D3.10 Feedback: haptics on an iPad 10th gen
Sources:
- Apple HIG, Playing haptics: use system patterns "according to their
  documented meanings" (success, warning, error, selection, impacts);
  "Avoid overusing haptics"; "Make haptics optional"; iOS haptics are
  described for "supported iPhone models".
- Nutrient, "Haptic feedback across iPad and iPhone" (iOS 18.2 tests):
  "iPads don't have this hardware in the device itself." Since 2024 only
  the Apple Pencil Pro and the M4 iPad Pro's Magic Keyboard trackpad play
  haptics; notification feedback (success/warning/error) "never played on
  iPad".
Applied:
- The user's device is an iPad 10th gen: no Taptic Engine, and it doesn't
  support the Pencil Pro or the M4 Magic Keyboard. So the app's 17
  dsHaptic/sensoryFeedback uses do nothing for this user, and Settings ›
  Appearance › Haptics is a switch with no effect on their iPad.
- The app also builds for iPhone (TARGETED_DEVICE_FAMILY "1,2"), where
  they work, so the code is fine to keep.
- Candidate: hide the Haptics row on devices that can't play haptics
  (CHHapticEngine.capabilitiesForHardware().supportsHaptics == false),
  removing a dead setting. Also, feedback that relies on haptics alone
  on iPhone must have a visual partner. Checked all 15 call sites: each
  sits on a change that also shows (sidebar selection, banner, layer
  scrub, star, print state, queue's clear-plate prompt, gate steps).
- Four call sites bypass the Haptics setting by using .sensoryFeedback
  directly: CriticalAlerts 308 and PrintGateSheet 425 (press-and-hold
  warning), PrintGateSheet 70 (gate steps), SettingRows 131 (selection
  tick). HIG says make haptics optional. The safety ones may be
  deliberate; the SettingRows one is an oversight. Candidate: route all
  through dsHaptic, keeping the safety ones on even with haptics off only
  if that's stated next to the switch.
- The reviewer grades on screenshots, so this changes nothing in the
  score, but it is one less meaningless control.

### D3.11 Motion: what Reduce Motion changes today (count)
- MotionPreference (system Reduce Motion, the app's Motion setting, Low
  Power) is read in one file, DesignSystem.swift, by the looping helpers
  (spinning fan symbol, pulsing dots). The app has 19 withAnimation, 63
  .animation and 43 .transition uses.
- 13 transitions move content on screen and ignore Reduce Motion:
  banner and critical card (slide from top), Library selection bar and
  toast, camera HUD, site browser bar (slide from bottom), print view
  panel, CAD side panels and sketch panel (slide from the sides), layer
  preview legend, the print gate's push between steps, settings choice
  scale.
- Per the first pass's HIG Motion reading (section 5.1): with Reduce
  Motion, replace moves and scales with fades and stop loops.
- Candidate (top-15 item 8, now sized): one helper
  `.dsTransition(.move(edge:))` that returns .opacity when
  MotionPreference.reduced, and a `dsAnimation` that drops springs to a
  0.15 s ease; swap the 13 move transitions and the springs in
  withAnimation(.dsSpring/.dsPop) calls (they are global statics, so one
  change in DS covers most of them). Size: one file plus 13 one-line
  swaps.

### D3.12 Keyboard and Full Keyboard Access: things made of tap gestures
Source: WWDC21 "Focus on iPad keyboard navigation" (10260): Tab moves
between focus groups and arrow keys move within one; Return selects on
iPadOS; text fields and sidebars are keyboard navigable by default;
"Buttons, segmented controls, and switches are already reachable through
Full Keyboard Access", so they need no extra work. Anything else must opt
in.
Audit: 8 single-tap gestures act as buttons (onTapGesture). The ones that
matter:
- Library model tiles (LibraryView 41): the main way into a model is a tap
  gesture with the button trait added. VoiceOver is fine (trait), but Full
  Keyboard Access, Switch Control and the hardware keyboard can't reach a
  single model. The Library is one of the most used screens.
- Command palette rows (D2.26), site browser tab chips (SiteBrowserView
  297), CAD body rows in the inspector (CadView 670): same.
- Banner dismiss (RootView 727), palette backdrop (RootView 205) and CAD
  message dismiss (CadView 220): dismiss conveniences with other ways out,
  fine.
Candidate: turn the four into Buttons with .buttonStyle(.plain) (look
unchanged, focus ring for free, Return opens), keeping the context menus.
For the Library grid, arrow keys between tiles come with focusable Buttons
in a LazyVGrid on iPadOS 17+ (to verify in the D5 run with a keyboard
test: press Tab into the grid, arrow right, Return opens the model sheet).

### D3.13 Speed: launch, from Apple's own guide
Source: Apple, "Reducing your app's launch time" (Xcode docs, read
2026-12-22):
- Launch is measured "from the user tapping the app icon ... to the app
  drawing its first frame"; work after the first frame (a spinner, a
  document rendering) isn't in the metric but "still contribute[s] to the
  user's perception".
- Code that runs before main(): "C++ static constructors", +load,
  __attribute__((constructor)), __mod_init_func; "move the code to a later
  stage" and use the "dyld Activity instrument" to measure static
  initializer time.
- "Each additional third-party framework that your app loads adds to the
  launch time"; mergeable libraries (Xcode 15+) give static-like launch.
- App delegate / init work runs synchronously on the main thread: "Do only
  the work necessary to prepare your app's initial display"; initialise
  storage and services "on first use rather than on app launch".
- "Reduce the complexity of your initial views."
- Measure with the App Launch template (time profile + thread states) or
  the Time Profile template's App Life Cycle timeline (process init, UIKit
  init, initial scene rendering, initial frame rendering), and mark later
  startup work with os_signpost in the pointsOfInterest category.
Checked: the profile and tour runs build -configuration Release
(scripts/test-ios.sh 72-74, 113), with dead code stripping on, so the
launch numbers aren't debug-build numbers.
Applied:
- The 1.8 s before main is the part this guide targets. OCCT is linked
  statically (-lOCCT) and its C++ static constructors all run before main
  (9.2.2). D4's run uses the App Launch template with the dyld Activity
  instrument to measure static initializer time directly, before any
  decision on loading OCCT lazily.
- After main: the Dashboard is the initial view; D3.2's split of its cards
  helps here too. The demo connection (first status at 7.8 s in the test
  run) is after first frame and shows its own connecting state, so it is
  "perceived" time, not the metric.
- D4 command (simulator, from the workflow): xcrun xctrace record
  --template 'App Launch' --device $UDID --launch -- <installed app
  path>, without -UITestSeed, three cold launches, report the median.

### D3.14 Layout: resizable windows on every iPad
Source: Apple TN3192, "Migrating your app from the deprecated
UIRequiresFullScreen key" (revised 2026-10-09): since iPadOS 26 the
full-screen opt-out is deprecated, and with the iOS 27 SDK it no longer
stops resizing at all. Apps "may experience broken layouts ... when the
system resizes their scenes". It recommends responding to size class and
geometry changes, and in SwiftUI .windowResizability(.contentMinSize) with
a min frame to state a minimum window size;
onInteractiveResizeChange to avoid expensive redraws while dragging.
Applied:
- PrintDeck doesn't set UIRequiresFullScreen (good) and sets no minimum
  window size, so on iPadOS 26+ a person can drag its window down to the
  smallest size the system allows. Only 3 views read the horizontal size
  class (Dashboard, History, Ready to print).
- The screenshots show the window's resize corner arc (D1.1), so windowing
  is on in the test simulator too.
- Not yet tested: the Library grid, Controls, Camera HUD, CAD panels and
  the print gate at a narrow window. The CAD workspace with two side
  panels (CadView 50/63) is the likeliest to break.
- Candidates: (1) a minimum window size via
  .windowResizability(.contentMinSize) + .frame(minWidth: ~700, minHeight:
  ~500) on the root, which keeps the sidebar layout sane; (2) one tour pass
  at a compact window to see what breaks. XCUITest can't drag the window
  corner reliably, so the tour would launch with a forced compact size
  class in a test-only hook. Research run, later.

### D3.15 Wording: plain-language rules checked against the app
The user's rule is human-sounding text, not Apple-style wording, so the
reference here is a plain-language guide rather than the HIG.
Source: GOV.UK Service Manual, "Writing for user interfaces" (read
2026-12-22): "One idea per sentence"; front-load and cut filler ("Total
cost", not "This is the total cost"); drop "now" unless offering a choice;
errors short ("Wrong password"), no "sorry" in validation errors and no
humour; usually no "please" or "please note"; sentence case except proper
nouns; spell out acronyms; write so people who struggle with reading can
use it.
Checked in the app's Swift strings:
- "please": 0. "sorry", "oops", "successfully", "simply": 0. "just": 2,
  both natural ("Puts back what you just changed").
- Sentence case: only "Skip 2 Parts" breaks it (D2.16).
- Acronyms shown to people: AMS, MQTT (only in errors, D3.9), FTP (only
  in errors), G-code (domain term printer owners know), STL/3MF (file
  types), PC. Fine except the error ones, which the error mapper removes.
- Long text: 5 strings run past 220 characters, all settings footers or
  explanations (Demo printer 396, Explore preview options 246, Surfaces
  245, the heater warning 235, print path 223). The heater warning is in a
  safety dialog: "That's above the 518 °F you set as the warning point.
  Stay nearby: parts near the nozzle get very hot, and most filaments burn
  well below this." Two ideas plus a reason; fine for a safety dialog.
  The Explore footer packs three modes into one paragraph; candidate: one
  line per mode.
- "It speaks the same protocols as a real P1S" (Demo printer footer):
  jargon for "It works like a real P1S, so every screen works".

### D3.16 Navigation: the iPadOS 26 menu bar
Source: WWDC25 "Elevate the design of your iPad app" (208): every app gets
a menu bar (pointer to the top edge or swipe down); order custom items "by
frequency of use, and not alphabetically"; put secondary actions in
submenus; give common actions shortcuts; "Populate the View menu with your
tabs (with shortcuts) and a sidebar toggle"; "Menu items should always
remain in the same place, even when inactive" (dim, don't hide).
What PrintDeck has (P1SApp.swift 64-130):
- Edit: Undo/Redo with step names, CAD-aware. Good.
- Printer menu: Refresh status (Cmd-R), Turn light on/off (Cmd-L),
  Pause/Resume print (Shift-Cmd-P, one slot whose title flips; stays in
  place, so fine), Skip parts (dimmed when no job). Good.
- Go menu: Search everything (Cmd-K), Settings (Cmd-,), Open a model file
  (Shift-Cmd-O), then screens Cmd-1...9.
Gaps against the session:
- The screens and a sidebar toggle belong in the View menu, not a custom
  "Go" menu. Candidate: CommandGroup(after: .sidebar) in View with the
  screens and their Cmd-number shortcuts; keep Search everything there too
  or in Go.
- Settings belongs in the app menu (CommandGroup(replacing: .appSettings)),
  where iPad apps with a menu bar put it.
- No File menu items: "Open a model file" belongs in File (CommandGroup
  (after: .newItem) or replacing: .importExport).
- These match top-15 item 5 from the first pass; now with the source.

## D4 Code-wide speed and correctness sweep (deep pass)

### D4.1 Main-thread work and formatters, searched across Views, CAD, Model
- Data(contentsOf:) in views, all on the main actor:
  - PrintView 133: reads a picked file (a 3MF can be 50+ MB) then parses
    it (D2.12). Candidate: read and parse in a detached task with the
    file name shown and a spinner.
  - CadView 511/524 (import a STEP/STL into CAD): same pattern.
  - PlaygroundView 607, PlaygroundTools 750: MIDI/audio files, small, fine.
  - TimelapseView 145: memory-mapped, fine; the write is the problem
    (D2.18).
- CadStore.init (CadStore 166-177): decodes the design index and the last
  design's JSON synchronously the first time CadStore.shared is touched.
  The menu bar's Edit commands touch CadStore.shared whenever the CAD tab
  is selected, and the CAD screen does on open. rebuild() itself runs the
  kernel in a Task (Kernel.run), so only the decode is on the main thread.
  Size depends on the design; note for the CAD first-visit cost (980 ms in
  Profile 1, 355 ms in Profile 2).
- Sketch dragging (CadModel 288-300): each solve encodes the sketch to
  JSON, calls the Rust solver, and decodes the result, on every drag
  change. Fine for small sketches; candidate to measure with a large
  sketch in the D5 run before changing.
- Formatters: Format.listingDate makes a DateFormatter per new string but
  caches the result per string, CAD number formatters are created once,
  and Diagnostics' formatters are only used when exporting. No per-frame
  formatter creation found. ByteCountFormatter.string(fromByteCount:) is a
  class method with an internal shared formatter: fine.
### D4.2 Bug found: timelapses listed in the wrong order
- TimelapseView 49 sorts files with `$0.modified > $1.modified`, but
  `modified` is the printer's raw listing text ("Dec 14 10:02" or
  "Dec 14 2025", bambu-ftps lib.rs 481). That compares strings, so the
  list is in reverse alphabetical order of month names (Sep, Oct, Nov, May,
  Mar, Jun, Jul, Jan, Feb, Dec, Aug, Apr), not newest first, and within a
  month by day as text ("9" after "30").
- Candidate: parse the listing date once (the same rules Format.listingDate
  already has: this year for "HH:mm" entries, rolled back a year if in the
  future) into a Date, sort by that; better, give SdFile a parsed
  timestamp from Rust (UInt64 seconds) and keep the text for display.
  Add a unit test with entries across a year boundary.

### D3.17 Polish and launch: a white flash before a dark app
Sources:
- Apple HIG, Launching: "Design a launch screen that's nearly identical to
  the first screen"; "If you include elements that look different when
  launching completes, people may experience an unpleasant flash";
  "If your app ... displays a solid color before transitioning to the
  first screen, create a launch screen that displays only that solid
  color"; "make sure that your launch screen matches the device's current
  orientation and appearance mode"; no text, no logos.
- juniperphoton, "A simple trick to enhance your Camera App's launch
  experience": the app's own preferredColorScheme doesn't reach the launch
  screen; set UILaunchScreen › UIColorName to a dark colour from the asset
  catalog so the app fades in from black instead of flashing white.
Applied:
- Info.plist has UILaunchScreen as an empty dict, so the launch screen is
  the system background of the iPad's own appearance. The app's theme
  defaults to dark (the user's preference) and can differ from the
  system's. On an iPad in Light appearance, every launch shows a white
  screen, then the dark Dashboard: the "unpleasant flash" the HIG
  describes, and part of why launch feels slower than Discord's.
- Candidate: a LaunchBackground colour set in the asset catalog (Any and
  Dark both the dark grouped background, matching the app's dark
  default), referenced by UILaunchScreen › UIColorName. If the person
  picks Light in the app, the launch is dark then light, a smaller jump;
  the default case, dark, becomes seamless. No logo or text, per the HIG.
  Size: an asset and two plist lines.

## D5 Measuring runs (research branch, nothing shipped)

### D5.1 Xcode accessibility audit, dark mode, 11 screens (run 51171194572, build c07f35b)
Totals: 280 issues: contrast 126 (115 failed, 11 nearly passed), text
clipped 94, Dynamic Type partially unsupported 50, hit area 5, label 5.
Read against the screenshots before believing them:
- Most contrast failures are the sidebar (its rows, section headers and
  ⌘K hint repeat on all 11 screens: 11 × ~9). Measured on the undimmed
  dark Dashboard screenshot (pixel extremes, WCAG formula): sidebar rows
  white on black about 21:1, section headers "Printer/Models/Printing"
  about 9.7:1, search placeholder about 7.5:1. Those are audit false
  positives (Apple forums 758261: developers report the same on tab bars
  and Dynamic Type, no Apple fix). The one real failure there: the "⌘K"
  hint in the search field, about 2.9:1 (needs 4.5:1 as text). Candidate:
  secondary instead of tertiary colour, or hide it with no keyboard
  (D2.26).
- CAD tool strip: the disabled tools (Extrude, Revolve, Fillet...) are
  grey and fail, but WCAG 1.4.11 exempts inactive controls; they read as
  disabled on purpose. Fine.
- Text clipped: the sidebar labels (Search, Playground, Demo printer,
  Demo P1S) on every screen, the CAD tool labels and Explore's source
  lines. None are cut off in the screenshots (dark Explore, dark CAD
  viewed). Treated as false positives at the default size; the D5.2
  largest-text run will show real clipping.
- Dynamic Type partially unsupported: Explore's site names and lines,
  the filament material names (PLA, PETG, ABS, ASA, TPU), temperature
  presets ("500°F / 203°F"), single-letter monograms (C, S, G, M, Y).
  The app caps text size only through its own Text size setting
  (RootView 742-744), so these may be fixed-size fonts or the audit's
  false positives; D5.2 decides.
- Real small ones:
  - "cube.transparent" read as a label: a decorative symbol in the model
    sheet's empty state (ModelPreview 333) isn't hidden from VoiceOver, so
    it reads the symbol name. Candidate: .accessibilityHidden(true).
  - Hit area too small: "Edit filament" (AMS slot), the demo camera
    picture, and 3 unlabeled elements. Candidate: 44 pt targets.
  - Library tiles' labels are the file names ("four-test-cubes.gcode.3mf")
    for the seeded models; the audit calls them not human-readable.
    Candidate: label tiles with the model name without the extension.
### D5.1b Critical popup with a sheet open (first try inconclusive)
- With no sheet open the critical popup appeared (control passed).
- The over-sheet test didn't get the Playground open (-UITestOpen
  playground set it before the screen was ready), so it proved nothing.
  Rewritten to open the Playground from Controls and delay the demo fault
  by 14 s (-UITestConditionsDelay, test-only hook on the research
  branch). Running with D5.2.
- Follow-up on "Dynamic Type partially unsupported": the flagged texts
  match the app's 10 uses of .minimumScaleFactor with .lineLimit(1)
  (filament names on the Dashboard 670, the sidebar's "Demo printer" line
  RootView 637, CAD tool labels CadToolStrip 82/139, heater presets
  ControlsView 200, camera HUD 173...). Shrink-to-fit text doesn't grow
  with the person's text size the way the rest does, which is what the
  audit means. Not all false positives, then. Candidate: let these wrap
  to two lines (or switch to a vertical layout) at accessibility sizes
  instead of shrinking, checked in D5.2's screenshots.

## R8 Build order (draft from all research so far; final after D5.2/D5.3)

Why this order: round 7's lowest was Speed 6.3 (first visits: Camera 1.6 s,
Library 1.1-1.3 s, CAD 0.9 s, Queue 0.55-0.7 s every visit), and round 8
must beat 7.2 or the loop stops. So speed work goes first and is measured
before anything else lands; then the fixes that lift the next-lowest
categories (accessibility/dark, alerts/safety, errors).

### Phase A: Speed (measured with the profile run after each step)
A1. Keep the last 3 screens alive with an inactive flag (D3.4), and keep
    each screen's pushed page/scroll in a per-section store.
A2. AlertCenter: store the alert list, recompute once per report; views
    stop reading model.status to redraw (D3.2).
A3. Dashboard: cards as child views with only their own fields (D2.1,
    D3.2).
A4. Model sheet: empty SCNView first, build nodes off the main thread,
    prepare() asynchronously, thumbnail meanwhile (D3.3).
A5. Library: remove the per-tile O(n²) file-type check; Print… reads the
    file off the main thread (D2.6).
A6. Print view and CAD import: read and parse files off the main thread
    (D4.1, D2.12).
A7. Timelapse: write the download off the main thread, reopen mapped
    (D2.18).
A8. Launch: dark launch screen colour (D3.17); then, only if D5.3 proves
    OCCT static initializers are the 1.8 s, plan lazy loading separately
    (too big for this round otherwise).
A9. Sidebar: make RootView.sidebar its own struct so it stops re-diffing
    on every segment (Profile 2: 15-171 ms).
A10. Experiment, only if A1-A9 leave first visits slow: after launch goes
    idle, build each top screen once off screen (one at a time, a frame
    apart) to pay first-time costs (type metadata, conformance checks,
    shader compilation) before the person taps. No source found that
    documents this for SwiftUI (searched; Apple forums 767579 only
    discusses SwiftUI building NavigationLink destinations early), so it
    is measured, and dropped if it doesn't move the first-visit numbers or
    costs launch time.
### Phase B: Safety and alerts
B1. Delete design in CAD: confirm or undo (top fix since the first pass).
B2. Critical popup / print gate / watch alert from inside a sheet:
    present from the top view controller, mark shown only on appear
    (D2.15; depends on D5.2's result).
B3. Heater left on: ask on closing Filament helpers; idle-heater alert
    after 15 min (D2.21).
B4. Trust certificate again: confirm (footer and Setup).
B5. Undo for Maintenance "Mark as done", drawing Clear (D3.5).
### Phase C: Accessibility and dark/light
C1. Light-mode status colours (Increase Contrast variants), gold star,
    keep a word beside each colour (D1.5, D3.7).
C2. VoiceOver announcements for banners; Undo banners stay while
    VoiceOver runs; "Until I close it" banner duration (D3.8).
C3. Library tiles, palette rows, browser tab chips, CAD body rows as
    Buttons (D3.12); palette marked modal with an escape action (D2.26).
C4. Reduce Motion: one transition helper for the 13 moving transitions
    (D3.11).
C5. Shrink-to-fit text wraps instead at accessibility sizes (D5.1 +
    D5.2); ⌘K hint contrast; hide decorative "cube.transparent"; 44 pt
    hit areas; tile labels without file extensions; CAD inspector fields
    labelled (D2.25); SD refresh label; header traits.
### Phase D: Errors, wording, navigation, polish
D1. Error mapper in describe() with remedies (D3.9); one name for
    LAN-only/Developer Mode in the camera error.
D2. Timelapse: sort by parsed date (bug D4.2), percent download, Try
    again, dates as titles (D2.18).
D3. Number rows: shared field + adjust row (D2.24/D2.25), °F steps of 10.
D4. Menu bar: View menu with screens and sidebar toggle, Settings in the
    app menu, File > Open (D3.16).
D5. Camera first-frame timeout and Reconnect; connection-failure buttons
    that match the cause (top-15 items 6, 7).
D6. Small faults: "Skip 2 Parts", "Close tab" not red, "Change it"/"Run
    it" labels, haptics row hidden on devices without haptics and all
    haptics through dsHaptic (D3.10), notification settings button
    (D2.22), Demo printer footer wording (D3.15).
### Then
Speed pass with numbers (profile run), bug sweep, push, tours light and
dark, round 8 review. If the lowest is 7.2 or less: stop and report.

### D2.28 Symbols, app-wide
- 120 distinct SF Symbols across Views and CAD. Same meaning, same
  symbol: trash for delete, xmark for close, arrow.counterclockwise for
  reset (model view and setting rows), exclamationmark.triangle for
  serious, octagon for critical, gearshape for settings. Printer
  variants: printer for print actions, printer.dotmatrix for the demo
  printer (a deliberate "not your real printer" mark), the Settings row
  icon uses printer.dotmatrix.filled.and.paper. STEP export uses
  gearshape.2 (mechanical part): fine. No change needed.

## Corrections found while building round 8
- D3.3 (Corrected): the model sheet already waits 350 ms before making the
  3D view (ModelPreview .task) and the app already warms SceneKit's
  shaders 2 s after launch (ViewerWarmup, with prepare()). Round 8 added
  only preparing the model's own mesh before it's added.
- R8 A10 (Corrected): a first-visit warm-up already exists
  (ScreenPrewarm in RootView: Controls, Device, Queue, Settings, CAD built
  hidden 2 s after launch). Kept as is; the keep-alive is the new part.
- D3.10 (Corrected): the Haptics switch is already hidden on iPad
  (SettingsView 751, userInterfaceIdiom check). Only the SettingRows tick
  bypassed the switch; now routed through dsHaptic.
- D3.17 / R8 A8: done (LaunchBackground colour, black, in UILaunchScreen).
- Controls heater steppers stay in 5 °C steps: the printer takes whole
  °C, so 10 °F steps can't land on round °F there. Settings rows (stored
  as decimals) do step 10 °F.

## R9 Speed post-mortem: why "keep the last 3 screens built" froze the app

What happened (round 8 build fa12a33):
- RootView's detail column held up to 3 NavigationStacks in a ZStack, hidden with opacity 0.
- The time profile shows the main thread busy 940 to 1000 ms of every second for the whole 90 s run. The hottest work was _UIHostingView.layoutSubviews and UIKitBarItemHost.sizeThatFits (about 5,900 samples): toolbar items measured again and again.
- Every UI tour froze after leaving CAD ("main thread busy for 30.0s"). Screens showed the previous screen's title, and Library's toolbar showed on CAD, Queue and History.

Why:
- A NavigationSplitView's detail column has one navigation bar. Each NavigationStack inside it still sends its title and toolbar items up as preferences, whether or not it is visible: opacity 0 hides pixels, it doesn't remove a view from the hierarchy or from preference collection.
- With 2 or 3 stacks in the column, the bar gets competing titles and items. Re-laying them out changes sizes, which re-runs layout: a loop.
- Apple's forums show the same pattern breaking elsewhere. A developer who used "a ZStack so that state is maintained for all panels" in a NavigationSplitView detail got 100% CPU and a hang after a few sheets; Apple's DTS engineer suggested driving the detail directly from the selection instead (developer.apple.com/forums/thread/761816). Another thread reports multiple NavigationStacks in one split view sharing a single path (developer.apple.com/forums/thread/715764).
- Round 8's research (D3.4) looked at rebuild cost but never at what hidden stacks do to the shared bar. The lesson: a change to navigation structure needs a UI tour before it ships, not only a syntax check and a compile.

Fix (5b3b5bf): one NavigationStack in the detail column again, driven by router.section with .id, as in round 7.

Better ways to make a return visit fast (for round 9, measured before choosing):
1. Make the first build cheap rather than keeping screens alive: ShellFirst and ScreenPrewarm already do this; extend to the screens the round 7 profile showed slowest (Camera 1.6 s, Library 1.1 to 1.3 s first visit).
2. Keep state, not views: scroll position, selected tab and loaded data live in models (Router, LibraryModel), so a rebuilt screen opens where it was left without staying built.
3. A TabView with .sidebarAdaptable (iPadOS 18+) gives each screen its own navigation context, so kept tabs don't share one bar. The app targets iOS 17, and it changes the whole shell, so it's parked unless 1 and 2 fall short.
