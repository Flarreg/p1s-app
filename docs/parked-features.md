# Parked feature ideas (after you test the next build)

The feature list is frozen for this round. These are researched ideas for
later, ranked by how much they help for how little screen space they take.
Each one either lives outside the app's screens or folds into a screen that
already exists, so none adds a new sidebar row.

Sources: the Bambu Lab forum's Bambu Handy and feature-request threads
(forum.bambulab.com, "VOTE: Feature Request" thread and the Bambu Handy
feedback threads), and the most-used OctoPrint and Klipper add-ons
(Tom's Hardware "The Best OctoPrint Plugins", Obico's plugin roundups).

| # | Idea | Why it's worth it | Where it would live |
|---|------|-------------------|---------------------|
| 1 | Live Activity and Lock Screen progress | The thing people check most is "how long is left?". This answers it without opening the app. Bambu Handy users ask for it often. | Lock Screen and the iPad's status area. Nothing new inside the app. |
| 2 | Finish time next to time left | Forum users ask for "done at 4:20 PM", not only "2 h 13 min left". It's one line of text. | The Dashboard job header, beside time left. |
| 3 | Start later ("start at" or "finish by") | A common forum request: a timer like a dishwasher's, so a long print ends when you're home or awake. | One row in the Print page's options, off by default. |
| 4 | Shortcuts and Siri ("How's my print?", "Pause the printer") | Hands-free checks and home automations with no new screens. Pausing would ask to confirm, like in the app. | The Shortcuts app. Nothing new inside PrintDeck. |
| 5 | Better time estimates from your own history | OctoPrint's PrintTimeGenius is popular because slicer estimates are often off. History already has real durations to learn from. | It quietly corrects the existing time-left figure, with a "learned from your prints" note in History. |
| 6 | Snapshot of a failed print in History | When a print fails, the last camera frame shows why. Obico and Octolapse users rely on this. | One picture on the failed entry in History. |
| 7 | Plate cooled alert | Parts come off the plate far more easily once the bed has cooled. One notification when the bed drops to a safe-removal temperature after a print finishes. You picked this one. | Uses the existing print-finished notification. One toggle beside it in Settings. |
| 8 | Spoolman sync (optional) | People with many spools already track them in Spoolman, the open-source spool tracker. Syncing keeps remaining grams in one place. | Settings › Filament, as an optional connection. Hidden until turned on. |
| 9 | Auto screen-off after a print (printer LCD) | Forum users want the printer's screen to sleep once a print ends. | One toggle in Settings › Printer, if the printer accepts the command. |

Left out on purpose: features the printer itself can't do over LAN (RTSP
camera on the P1S, third-party RFID), anything that needs Bambu's cloud,
and features PrintDeck already has (print queue, skip parts, timelapse,
maintenance, filament cost, spool tracking, failure detection).
