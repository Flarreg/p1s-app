# Polish research, Dec 25

What owners notice most in printer apps and well-made iPad apps, held up
against PrintDeck's own dark tour pictures (polish2 build, 4a049f1).
Dark mode only. No new features here: anything that would be one goes on
docs/parked-features.md.

## Sources

- Apple, Designing for iPadOS: https://developer.apple.com/design/human-interface-guidelines/designing-for-ipados
- Apple, Keyboards (standard shortcuts): https://developer.apple.com/design/human-interface-guidelines/keyboards
- Nutrient, Haptic feedback across iPad and iPhone: https://nutrient.io/blog/haptic-feedback-across-ipad-and-iphone
- Bambu Handy reviews (App Store, collected): https://justuseapp.com/en/app/1625671285/bambu-handy/reviews
- Bambu forum, Handy category: https://forum.bambulab.com/c/bambu-lab-software/bambu-handy/12
- Mobileraker on the App Store: https://apps.apple.com/us/app/mobileraker/id1581451248
- Hacking with Swift forum, large title stays collapsed after a screen that was scrolled or inline: https://hackingwithswift.com/forums/swiftui/navigationtitle-will-not-remain-large-after-segueing-from-a-previous-view-that-set-it-to-inline-automatically/25909
- NN/g, Skeleton screens vs progress bars vs spinners: https://www.nngroup.com/videos/skeleton-screens-vs-progress-bars-vs-spinners/

## What printer app owners complain about (Bambu Handy)

From the reviews and the forum list above:

1. Notifications for failures don't arrive; only "finished" does.
2. The camera often fails to connect, or says it's already in use.
3. The connection is lost after switching apps; people refresh 2 or 3 times.
4. iPad: portrait only, "an enlarged version of the iPhone app".
5. A pop-up with no way to dismiss it.
6. Uploads that sit loading for 10 minutes.
7. Hard to get back to the device screen.
8. Phone gets hot, battery drains.

Where PrintDeck stands on each (checked in code, not only in pictures):

1. In-app alerts cover failures while the app is open. With the app closed,
   PrintDeck schedules one "due to finish" notification
   (Model/PrintNotifier.swift) and nothing for failures, because iPadOS
   suspends the app. Lock Screen progress is on the parked list.
2. Camera: the one-viewer message names the cause. Nothing to change.
3. Coming back to the front calls `model.wake()` (App/P1SApp.swift), which
   reconnects. Needs a device test with the real printer.
4. Landscape and portrait both work; the tour shoots both.
5. Every sheet and alert has Cancel or Esc (`.cancelAction`). The critical
   card is meant to stay until the problem clears, which is right.
6. FTPS save has a 120 s limit (crates/bambu-ftps) and says so.
7. Dashboard and Device are sidebar rows, one tap away.
8. The camera stops in the background and on other screens. Idle CPU and
   memory are measured in the tour (113 MB peak on 4a049f1).

## What Apple's iPad guidance asks for

- Adapt to orientation, multitasking widths, Dark Mode and Dynamic Type.
  PrintDeck: two columns fold to one when narrow (Dashboard, Controls).
  The tour has a largest-text mode, not run in this round.
- Standard shortcuts must keep their meaning. PrintDeck already has
  Cmd-, (Settings), Cmd-K (search), Cmd-1 to 9 (screens), Cmd-Z, Cmd-O,
  Cmd-R and Cmd-L under a Printer menu, and Esc on every sheet. Nothing
  repurposed. Nothing to change.
- Don't use Control as a modifier. None used.

## Touch feedback on an iPad 10th gen

iPads have no haptic hardware; only Apple Pencil Pro and the M4 Magic
Keyboard trackpad play haptics (Nutrient). So the four
`.sensoryFeedback` uses do nothing on this iPad, and every press has to
show on screen. System buttons do. The 22 buttons with `.plain` style rely
on the system's own pressed dimming or on a Menu's highlight; there's no
simulator here to press each one, so this is left as a device check, not
changed blind.

## Loading states

Skeletons help full-page loads; spinners suit short waits. PrintDeck shows
the screen's title and background for one frame while a heavy screen
builds (ShellFirst), then the content. That's already the cheap form of a
skeleton, and the first frame is 229 ms at the median in the last run.
Nothing to change.

## Numbers and text

71 uses of `.monospacedDigit()` and 16 `.numericText` transitions, so
temperatures and percentages don't jitter as they change. One mismatch in
the pictures: the Dashboard shows "Heater off 77°F" (status, then the
reading) while Controls shows "77°F Heater off". Same fact, two orders.

## Typed values

A Mobileraker review complains that setting a temperature took three
presses before typing. PrintDeck's heater menus offer common temperatures
plus the full control on Controls (steppers). Typing a number would be a
new control, so it goes on the parked list rather than in this round.

## Ranked fixes

See PROGRESS.md, "Polish list, Dec 25".
