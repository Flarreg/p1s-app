# P1S app quality overhaul: audit and plan

Written 2026-12-19, before any code changes, from the brief sent that day.
Each item has acceptance criteria that must be met and shown with evidence
before it counts as done. "Simulator" means the iPad (10th generation)
simulator on GitHub's Mac runner; "device" means the owner's iPad; "demo"
means the built-in simulated P1S. None of the work below has been checked
on a real P1S.

## Audit findings (evidence so far)

1. **No way to see crashes.** The app collects no crash reports and there is
   no UI test target, so nothing has ever opened a Library model in a
   running app outside the owner's iPad. All earlier "green" builds only
   proved the code compiles. The Library crash has not been reproduced yet.
2. **Library preview hazards found by reading the code** (not yet proven to
   be the crash): the SceneKit view lives inside a `Form` row, which UIKit
   can tear down and rebuild while it scrolls or while the zoom transition
   runs; the plate number is changed in `onAppear` after the first load has
   started, so two loads race; the shape cache and print-path cache can hold
   about 160 MB together on a 4 GB iPad; changing the plate never rebuilds
   the 3D geometry. The Rust side checks every index and catches panics, so
   a bad file gives an error, not a crash.
3. **CAD workspace.** The global sidebar (about 320 pt), the CAD browser
   (280 pt) and the inspector stay open together, leaving the viewport about
   a third of the screen in portrait. Toolbar tools are icons without
   labels. Sketch geometry uses one colour for sketch lines, profiles and
   edges. A new circle has no size shown while drawing.
4. **Navigation.** 11 sidebar rows, all equal weight; the sidebar stays in
   task workspaces (CAD, full-screen camera). "Print a file" is a whole
   screen whose main job is the file picker.
5. **Controls and AMS.** Commands show a banner but no per-control pending,
   confirmed or rejected state; the AMS is a list, not the four slots.
6. **Explore.** Only Thingiverse has a public search API this app can use
   with a key; Printables, MakerWorld and others don't offer one, so their
   results can't be merged without scraping against their terms. The
   unified search will be honest about which sites it covers.

## Priorities and acceptance criteria

### P0 Reliability (release blocker, first)

- R1. Crash evidence: the app records crash reports with MetricKit and a
  short log of the last screens and file opens; Settings › Diagnostics lists
  them with the call stack and can share them. Verified by a forced test
  crash on the simulator showing up after relaunch.
- R2. UI test target on the simulator in CI that, for each sample model
  (demo prints plus fixture 3MF, STL, STEP, a 600,000-triangle model and a
  corrupted file): opens it from the Library 50 times; opens and closes it
  within 100 ms 100 times; backgrounds the app mid-load 10 times. Pass:
  zero crashes, every open shows the 3D view or a written error within 5 s.
- R3. Memory: peak during R2 below 600 MB on the simulator and back within
  10% of the starting figure after closing (XCTMemoryMetric), before and
  after numbers recorded.
- R4. The root cause of the owner's crash is named from a crash log
  (theirs or the simulator's). If no log reproduces it, that is said plainly.

### P1 Navigation and CAD workspace

- N1. Native iPadOS sidebar/tab bar (TabView with sidebar-adaptable style,
  sections that collapse, the person's own arrangement kept). The default
  layout needs no customising: four groups, Printer first.
- N2. CAD, the full-screen camera and sketches hide the global navigation
  automatically; the viewport takes at least 70% of the screen in landscape.
- N3. "Print a file" becomes an import action; the screen is removed.
- C1. Every CAD tool has a label and a one-line description; tools change
  with context (sketch, body selected, face selected); ⌘K finds tools.
- C2. Drawing a circle shows its centre, radius and diameter live; the
  diameter can be typed; the result reads "Sketch 1 · 1 profile" in the
  tree and is drawn in the sketch colour, distinct from bodies.
- C3. Selection: hover/tap highlight, selected edges and faces outlined,
  the inspector shows what is selected and its size.
- C4. Feature tree collapsible, sketches/bodies/features with distinct
  symbols; errors in red with the reason.
- C5. Geometry tests: the kernel tests stay green and new tests cover
  every changed operation.

### P2 iPad layouts, Controls, AMS, Library

- I1. Dashboard, Controls, Library detail and Settings use two-column
  layouts in landscape; no control is wider than it needs; detail opens as
  a large sheet or inspector, not a phone-sized popup.
- P1. Controls: each command shows Sending, Done (confirmed by the printer's
  report), Refused (with the printer's reason) or Not confirmed; buttons
  can't send the same command twice while one is pending; jog needs homing
  first; extrude needs 170 °C.
- P2. AMS: four slots drawn as slots with material, colour, loaded state and
  only what the printer reports (no made-up remaining amounts);
  material-based temperatures.

### P3 Explore and print workflow

- E1. One search box across the sites with real APIs, normalised results
  (title, picture, site, licence); other sites open in the built-in browser.
- W1. Discover or import → prepare → slice → review → print, with no screen
  that only opens a file picker; the queue never starts the next print
  until the plate is confirmed clear (existing rule, re-tested).

## Testing and review

- Rust unit and integration tests, clippy, the CAD kernel tests.
- New UI test target run on the simulator in CI for every push.
- One independent reviewer agent at a time (per the owner's limit on
  helper agents) reviews each round's changes and tries to break them.
- Measurements before and after: model open time, peak memory, launch time
  (simulator). Simulator numbers are not iPad numbers and are labelled so.

## Not possible from here

- Testing on a real P1S. Everything printer-side is checked against the demo
  printer only.
- Testing on the owner's iPad; only the simulator.
- The owner's own crash log, unless they send it.

## Round 19 order (agreed 2026-12-19)

1. Library crash: stress tests on the old and new code, fix from evidence.
2. Compile and fix everything written unbuilt (docs/unbuilt.md), plus open review findings.
3. Overhaul sweep: CAD workspace, controls, AMS, iPad layouts.
4. Navigation and search: a settings gear and the connection status at the bottom of the sidebar, low-traffic pages in the footer or menus, one shared search (typed scope chips, grouped results, typo-tolerant, "related to this") on every content-heavy tab.
5. Remaining Bambu Handy gaps.
6. Settings: about ten times more options, searchable, Advanced sections, reset per setting and per group, a warning and a confirm step on every risky one.
7. The 12 new features. Jog pad, footprint trace, air drawing and motor music live in a tucked-away Playground or inside Controls; filament helpers, maintenance moves and macros in Controls and Maintenance.
8. Rewrite all in-app text to sound like a person who knows printers.
9. Break-it and speed tests against A14-level targets (screen open, model shown, frame rate, tap feedback, memory); fix everything found. Simulator timings are an optimistic stand-in for a real iPad 10th gen.
10. Final bug sweep, then the .ipa.

Throughout: no AI look, no clutter, every control labelled with units and current and target values, visible feedback, warnings before risky actions, honest about what was only simulated, one reviewer at a time, keep the repo low-key.
