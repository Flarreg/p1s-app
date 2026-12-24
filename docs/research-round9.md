# Round 9 research (Dec 23, 2026)

A research helper read the Swift source and Apple's pages and ranked the changes that would raise the weakest review categories most, without new features. Its claims about Apple frameworks link to the pages it read; items marked unverified were not confirmed.

## Ranked changes
1. History is built twice: the detail column is keyed `.id(router.section)` and History then switches the section to Queue, changing the id. Map History to Queue before it's used as the id. (Speed)
2. Keep scroll position and view toggles in models, not view state: Library grid scroll (`.scrollPosition(id:)`, iOS 17), CAD view toggles and camera. Apple: "SwiftUI recreates views… frequently" (https://developer.apple.com/documentation/xcode/understanding-and-improving-swiftui-performance). (Navigation, Speed)
3. Prewarm Library and Explore safely: set `screenActive` false on the prewarmed copy and have their appear handlers skip pending work while it's false; wrap Device and Library in ShellFirst. (Speed)
4. The sidebar runs an animated `scrollTo` on every section change, in the same frames the new screen is built. Drop the animation. (Speed)
5. Light-mode `statusOrange` 0xC93400 (hue 16°) reads as red next to 0xD70015. Use 0xAD5700 (hue 30°, 5.07:1 on white, 4.55:1 on #F2F2F7). (Alerts, Accessibility)
6. Device's critical alerts have no emergency stop; add `EmergencyStopPanel` as on the Dashboard card. (Alerts)
7. Dashboard heater and fan menus: show a checkmark on the current value (Picker inside the Menu); make the menu label only the value. Why the row goes blank is unverified. (Feedback, Polish)
8. Playground: move Music, Draw Print, Lithophane and Image Print into `ToolSplit`; don't paint the action bar over the screen background. (Layout)

Smaller: white swatch ring at 0.22 alpha is 1.69:1 on white, 0.45 gives 3.36:1 (WCAG 1.4.11, https://www.w3.org/WAI/WCAG21/Understanding/non-text-contrast). Slider thumb tint on iPadOS 26 unverified. Sidebar focus box: the Settings gear has no `.focusEffectDisabled()` (unverified as the source).

## Avoid
- Several stacks or kept-alive screens in a ZStack inside a split view's detail column (the round 8 freeze; https://developer.apple.com/forums/thread/761816).
- Nesting NavigationSplitView and TabView (https://developer.apple.com/forums/thread/762803).
- Moving to TabView `.sidebarAdaptable` now: iOS 18 only, starts as a top tab bar on iPad, known navigation bar bugs (https://developer.apple.com/forums/thread/774769).
- Filtering inside `body` (WWDC23 10160).

## Device tests that can move off the device
- Failure detection unit: a simulator unit test with °F set.
- 100 copies through real OrcaSlicer: the Linux AppImage CLI.
- Model sites: retry the refused sites from a GitHub runner.
- The full-card FTP reply still needs the printer.
