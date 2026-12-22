# Research for round 8 (2026-12-22)

Everything read and measured before the round 8 fixes, so nothing is lost
between sessions. Each finding says where it came from and what it means for
PrintDeck. "Applied" marks what is already in the code.

## How the numbers are measured, and what inflates them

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

## Profile 1 (2026-12-22, build a555a53, symbolicated)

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

## Sources read, and what each means here

### Apple: SwiftUI performance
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

### Apple: hitches and rendering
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

### Apple: images
- WWDC18 *Image and graphics best practices*. Downsample with ImageIO thumbnail
  at display size; decode off the main thread on a serial queue; prefetch.
  PrintDeck: ImageDecoder already downsamples with
  `CGImageSourceCreateThumbnailAtIndex`.
- Image decoding timing write-up (juniperphoton): images can still be decoded in
  the Core Animation commit on the main thread; `preparingForDisplay()` moves
  it off; `kCGImageSourceShouldCacheImmediately` alone doesn't. **Applied**:
  ImageDecoder now returns `preparingForDisplay()` images (camera frames and
  thumbnails).

### Apple: launch, battery
- WWDC22 *Link fast* (110362). Fewer dylibs; no work in static initializers;
  chained fixups. PrintDeck: OCCT is the suspect for pre-main time (earlier
  measurement: 1.4-2.6 s before main in the simulator).
- WWDC22 *Power down* (10083). Dark backgrounds save up to 70% display power
  on OLED (iPad 10th gen is LCD, so less here); the highest-frame-rate
  animation on screen sets the display rate; set `preferredFrameRateRange` on
  display links. PrintDeck: SceneKit views use 30/60 fps and don't render
  continuously.

### Engineering write-ups and forums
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

### Apple HIG for the other categories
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
