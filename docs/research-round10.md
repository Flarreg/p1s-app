# Round 10 research (Dec 24, 2026)

A research helper read the Swift source at 8245ed2, the dark-mode screenshots and Apple's pages, and listed what still holds each review category under 9. Claims about Apple frameworks link to pages it read; items marked unverified were not confirmed.

## Ranked fix list
1. History: filter, search, sort and summary run in `body` on every pass (HistoryView.swift:32-161); move into state refilled in a `.task(id:)`; build the job-to-model map once. (Speed; WWDC23 10160 https://developer.apple.com/videos/play/wwdc2023/10160/)
2. ShellFirst resets on every visit because the detail is keyed by section; skip the shell on return visits; give CAD's shell its title (RootView.swift:895, :323). (Speed)
3. Sidebar focus is turned off (SidebarFocusOff) to hide a double outline from a custom row highlight; remove both so keyboard focus works (RootView.swift:696, :402). (Navigation, Accessibility; https://developer.apple.com/design/human-interface-guidelines/focus-and-selection)
4. "Open Maintenance" on the warning goes to Device; the in-card button opens a sheet on top of the full-screen warning. Route both to Maintenance after closing the warning. (Navigation, Alerts; https://developer.apple.com/design/human-interface-guidelines/modality)
5. Grey `.bar` slab under bottom buttons even when nothing scrolls, and a near-invisible bordered Close on it (WarningScreen, PrintGateSheet, RootView). (Polish, Visual; https://developer.apple.com/design/human-interface-guidelines/layout)
6. Dark dangerText #FF453A on #2C2C2E is 4.09:1; use #FF6961 (4.94:1). White on the #FF453A emergency stop is 3.41:1; fill #D70015 (5.38:1). (Accessibility; https://developer.apple.com/design/human-interface-guidelines/color)
7. Gate step buttons differ in height (extra padding on top of large control size). (Layout; https://developer.apple.com/design/human-interface-guidelines/buttons)
8. Menu bar commands read `router.section`, re-evaluated on every switch; use focused values; add SidebarCommands. (Speed, Navigation; unverified cost)
9. FollowPrintView depends on the whole status for a subtitle. (Speed)
10. Playground uses the sparkles symbol, read as "AI feature" (https://www.nngroup.com/articles/ai-sparkles-icon-problem/). (Polish, no-AI-look rule)
11. Pause/Resume/Stop show no progress while sending; heater/fan menu picks show no sending/confirmed line. (Feedback)
12. Four card styles for alert content; `.red` used instead of `.statusRed`. (Layout, Visual)
13. Device offline disables the whole form, Maintenance included, with no reason. (Empty/error states)
14. Library and Print errors have no Try again; InlineError orange vs red banners. (Empty/error states)
15. Wording: "Cancelled" vs "Canceled"; printer fault text leads with the code; gate step 2 subtitle repeats the title; "Other temperature…" silently switches screen. (Wording)

Smaller: Library tiles with three @AppStorage observers and a material badge each; Settings search in body; DateFormatter per call in timelapse dates; tab chips in the site browser use tap gestures (no press state, 30 pt).

## Avoid
- Kept-alive stacks in the split view's detail column (round 8 freeze).
- Filtering or sorting in `body`; conditional rows in List/Table (WWDC23 10160).
- Relying on `safeAreaBar` soft edges before testing (https://developer.apple.com/forums/thread/787796).
- Turning off system focus to hide a cosmetic outline.
- Solid backgrounds under controls; the sparkles symbol; more than one or two prominent buttons per view.
