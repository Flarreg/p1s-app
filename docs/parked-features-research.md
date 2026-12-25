# The nine parked ideas: research before any code (Dec 25)

You asked for all nine (Dec 24, 8:22 PM PT). Each one is checked here for how
it's done properly, what can go wrong, how it gets tested, and whether it can
fully work in a sideloaded app on an iPad 10th gen. None of this goes into
the build you use with the printer on Dec 25: the work happens on the branch
`parked-features`, merged only after you say the current build works.

## The two limits that shape most of these

**iPadOS suspends the app.** About 30 seconds after you leave PrintDeck or
lock the iPad, it stops running. Nothing in the app can watch the printer
then. There is no background mode that fits a printer app: the ones that
keep apps alive are for audio, navigation, calls and accessories, and using
one for anything else is the kind of trick that breaks. What still works
with the app closed:

- A notification scheduled ahead for a set time (already used for "Print
  due to finish", Model/PrintNotifier.swift).
- A Live Activity whose countdown draws itself (`Text(timerInterval:)`),
  with no new data until the app runs again.
- iPadOS 26's `BGContinuedProcessingTask` gives extra time for work the
  person starts and that reports progress, but Apple's own engineer
  describes it as for finite jobs like exports, and it can be stopped at any
  time; one report says it stops on a truly locked device. Not something to
  hang a safety feature on.

So anything that needs live printer data with the app closed can only be
honest about what it knew when the app was last open.

**Sideloading.** The .ipa is built unsigned (ios/project.yml,
`CODE_SIGNING_ALLOWED: NO`) and signed on the iPad by ESign. A Live Activity
needs a widget extension inside the .ipa. ESign signs extensions too, but if
it changes the bundle ID, or the certificate can't sign the extension, the
extension fails while the app still runs, and in the worst case the install
fails. Free certificates strip App Groups (PulseLoop's sideloading notes); a
Live Activity doesn't need an App Group, which helps. To keep the printer-day
build safe, the extension would only ever go in a second .ipa, never the
main one.

## Verdicts

### 1. Lock Screen progress (Live Activity): partly, in a separate .ipa

- Works on iPad only from iPadOS 26 (9to5Mac; Home Assistant's iOS app
  changed its check for exactly this). On older iPadOS the app shows nothing
  new.
- With the app open: live percent, time left and state.
- With the app closed: a countdown to the finish time last reported, which
  can't know about a pause or a failure. It has to say "as of 3:42 PM" and
  turn grey ("not updated") when it passes its stale time, so it never shows
  confident numbers that may be wrong.
- Ends itself when the print ends, if the app sees it.
- Tests: the state-to-content mapping and the stale rules as unit tests; the
  rest needs a device test.
- Risk to the main build: none if it stays in its own .ipa.

### 2. Finish time: already in the app

The Dashboard already shows "Done at 4:20 PM" beside time left
(DashboardView.swift, `Format.finishTime`). The one gap: the "due to finish"
notification says "should be done now" without the time. Adding the clock
time to that text is the whole change.

### 3. Start later: only while PrintDeck stays open on screen

- The P1S has no start-at-a-time command over LAN; Bambu's forum has many
  requests for it and no firmware feature. So PrintDeck itself would have to
  send the start at the chosen time, which means the app must be running.
- The app keeps the screen on while printing already (keep-awake). Start
  later would require the same: PrintDeck open, iPad on power, screen on.
  If the app is closed or the iPad sleeps, the print does not start, and the
  next time the app opens it says the start was missed and asks again.
- Safety, all required: the same print checks as a normal print (gate
  sheet), the plate-clear confirmation when scheduling and again shown on
  screen during the wait, a check just before starting that the printer is
  idle with no error and the bed and nozzle are cold, and a hard rule that
  if the app wakes more than 2 minutes after the chosen time it does not
  start; it tells you instead. It never starts late by surprise.
- Tests: the scheduling rules (missed, late, printer busy, error present)
  as unit tests against the fake printer; the wait itself needs a device
  test.

### 4. Siri and Shortcuts: yes, with care

- App Intents inside the app; no extension, so no signing risk. The build
  uses xcodebuild, which produces the App Intents metadata Siri needs.
- "How's my print?" connects, reads one report, answers, disconnects. If the
  printer doesn't answer within about 10 seconds, it says so instead of
  guessing.
- "Pause my print" asks to confirm first (`requestConfirmation`). A
  developer reports that a confirmation with a custom view fails under Siri
  while working in Shortcuts, so it uses a plain spoken dialog only.
  Resume and stop are not offered by voice; stop can't be undone.
- Tests: the intents' logic against the fake printer; Siri itself needs a
  device test.

### 5. Better time estimates: yes, carefully

- History records actual durations but not the printer's first estimate.
  Each new entry would also save the first time-left the printer reported.
- The correction only applies once there are at least 5 finished prints
  that have both numbers. It uses the median of actual ÷ estimated, ignores
  any print where that ratio is under 0.5 or over 2 (a pause, a failed
  start), and is capped to between 0.8 and 1.25. One odd print can't move it.
- Shown as a second line under time left, "About 2 h 30 min from your past
  prints", never replacing the printer's own number.
- Tests: unit tests for too few prints, outliers, caps, cancelled and failed
  prints, and old history files that lack the new field.

### 6. Failed print photo: yes, while the app is open

- When the printer reports a failure and the app is open, PrintDeck grabs
  one camera frame and saves it with the History entry.
- If the app was closed, it takes the photo the next time it opens and the
  job shows as failed, labelled with the time it was taken, not the time of
  the failure.
- The P1S camera serves one viewer at a time; if Bambu Handy or Studio has
  it, the photo is skipped and the entry says so.
- Tests: fake printer failure plus fake camera frame; camera busy; storage
  clean-up when the entry is deleted.

### 7. Plate cooled alert: yes, while the app is open

- After a print finishes, PrintDeck watches the bed temperature and alerts
  once when it drops below a set point (default 95°F, adjustable), as a
  notification and an in-app banner.
- With the app closed it can't watch the bed. Guessing a cooling time would
  be wrong on a hot day or a cold garage, so it doesn't guess. It tells you
  on the Settings toggle that the app must stay open, and if you come back
  later it shows the bed's current temperature straight away.
- Tests: the threshold logic (one alert only, a new print cancels it, a
  heater turned back on cancels it, no reading means no alert).

### 8. Spoolman sync: yes, optional and off by default

- Spoolman's API: `PUT /api/v1/spool/{id}/use` with either `use_weight`
  (grams) or `use_length` (mm), never both, or it returns 400
  (spoolman/api/v1/spool.py). `GET /api/v1/spool` lists spools,
  `GET /api/v1/health` checks it's there.
- You link each AMS slot to a Spoolman spool once. After a finished print,
  PrintDeck sends the grams used per slot. If Spoolman is offline, the
  report is kept and sent later, never twice (each report gets an id that's
  marked sent only on a 2xx reply).
- Bad data (missing fields, negative weights, HTML instead of JSON) is
  refused with a message, never written over your spool.
- Tests: a fake Spoolman server in Rust tests, covering offline, timeout,
  400, 404, bad JSON and a retry that must not double-count.

### 9. Printer screen off: leave out

No documented or widely confirmed P1S command turns its screen off. Bambu's
manual lists an Auto-Sleep setting on the printer itself (Settings >
Auto-Sleep, the idle time before it sleeps), which does this job already.
Guessing an MQTT command could do something else, so this one isn't built.
The Settings page could mention the printer's own Auto-Sleep setting.

## Order of building

Smallest first, each with its own tests, all older tests green before the
next starts: 2 (notification text), 7, 5, 6, 8, 4, 3, then 1 in its own .ipa.

## Sources

- Apple DTS on BGContinuedProcessingTask: https://developer.apple.com/forums/thread/796944
- BGContinuedProcessingTask on a locked device: https://developer.apple.com/forums/thread/796138
- Live Activities on iPad and Mac: https://9to5mac.com/2025/06/13/live-activities-are-coming-to-ipad-and-mac-heres-how-theyll-work/
- Home Assistant iOS, Live Activities on iPadOS 26: https://github.com/home-assistant/iOS/pull/5733
- Live Activity updates without push: https://developer.apple.com/forums/thread/717544
- Sideloading and App Groups: https://sakshambhutani.xyz/PulseLoopiOS/getting-started/sideloading/
- App Intents confirmation failing under Siri: https://developer.apple.com/forums/thread/767140
- Bambu forum, scheduled print start requests: https://forum.bambulab.com/t/scheduled-delayed-print-start/238416
- Bambu P1 screen manual (Auto-Sleep): https://wiki.bambulab.com/en/p1/manual/screen-operation
- Spoolman spool API source: https://github.com/Donkie/Spoolman/blob/master/spoolman/api/v1/spool.py

## Built on `parked-features` (Dec 25)

| # | Idea | Tests | Needs device test |
|---|------|-------|-------------------|
| 2 | Finish time in the notification | text only | yes: the notification itself |
| 7 | Plate cooled alert | 12 Rust tests (p1s-assist plate) | yes: a real finished print cooling |
| 5 | Learned time estimate | 8 Rust tests (p1s-assist estimate) | yes: five real prints first |
| 6 | Failed print photo | none in Rust (camera and files are in Swift) | yes: a real failure, camera busy case |
| 8 | Spoolman sync | 9 Rust tests (p1s-assist spoolman) | yes: a real Spoolman server |
| 4 | Siri and Shortcuts | none in Rust (App Intents are Swift) | yes: Siri on the iPad |
| 3 | Start later | 9 Rust tests (p1s-assist start) | yes: a real scheduled start |
| 1 | Lock Screen progress | 4 Rust tests (p1s-assist live) | yes: iPadOS 26 and ESign signing the extension |
| 9 | Printer screen off | not built | no |

The Swift side of 6 and 4 can't be unit tested on Linux, and the repo has no
Swift unit test target; they're checked by the Mac build compiling and by
the dark tour, and listed here for the device test.
