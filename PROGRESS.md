# PrintDeck progress

Working list set by the owner on Dec 23, 2026. An item is checked only after its tests pass. Items that need a real iPad or P1S are marked "needs device test". Rust core and slicer are tested on Linux; Macs are used only for app screens and final builds.

## Carried over
- [x] Round 8 freeze fix: one navigation stack in the detail column again (5b3b5bf). The dark main-screen tour now reaches all 12 screens with no stalls (it froze after CAD before). Needs device test on the iPad.

## 1. Rust core: bugs in connection, uploads, queue, history, file conversion (a test for each fix)
- [x] Printer connection: a command sent as the link dropped could go out on the next connection; `send` could hang on a full queue (fixed, tests in bambu-mqtt)
- [x] Uploads: a failed upload left a half file on the card; a full card had no clear message (fixed, tests in p1s-core/tests/faults.rs and bambu-ftps)
- [x] Queue: after confirming a clear plate, the next status report asked again because the printer still shows FINISH; another app's `cube_v2` counted as our `cube` (fixed, 4 tests in p1s-library)
- [x] History: lives in Swift (`PrintHistory.swift`), not the Rust core. Read through: no bug found that a test could pin down on Linux. Known limits: a job that ended while the app was closed gets the reopen time as its end; if a new job started meanwhile, the old one is logged as canceled
- [x] File conversion: padded or zero-count binary STLs failed to read; a NaN corner was written into the STL (fixed, 4 tests in meshconv)

## 2. Fake printer tests (p1s-mock)
- [x] Wi-Fi drops mid-print: reconnects, the print carries on, a pause tried while offline is refused and never sent later (`p1s-core/tests/faults.rs`)
- [x] Wrong access code: fails once with a clear reason and stops logging in again
- [x] Failed upload: no print starts, the partial file is removed from the card, a retry works
- [x] Full SD card: reported as "microSD card is full", partial file removed, other files kept. Needs device test: which FTP reply a real P1S gives on a full card (assumed vsftpd's 451)
- [x] App closing mid-upload: no print starts, the printer stays idle, the next upload of the same name replaces the leftover. Known gap: the leftover half file stays on the card until then

## 3. Slicer tests (p1s-slicer, toolpath, threemf)
- [x] Huge files: a file over the limit is refused before any of it uploads; a 20 MB, 400,000-triangle STL slices; a cut-off upload is refused (`p1s-slicer/tests/slicer_cases.rs`)
- [x] Broken meshes: cut-off STL, faces pointing at missing corners, empty files, NaN corners and junk PLY get a clear 422 naming the file and never reach the slicer; a mesh with a few broken triangles slices without them. Fixed on the way: a cut-off binary STL was half read, and the server sent every STL to the slicer unchecked
- [x] Multi-color: 4 filaments load in order with a planned 4 × 4 purge matrix; OBJ colours reach the slicer. Fixed: tray matching was greedy (could swap close colours) and a two-colour model with one matching tray printed in one colour silently; now matched together, and an unmatched colour is reported
- [x] Many copies on one plate: a 100-copy project goes to the slicer as one project with its layout kept, and the preview shows all 100 in place. Needs device test: a real OrcaSlicer run on the PC (these tests use a stand-in script)

## 4. Model sites (p1s-explore)
- [x] Search pages checked live on Dec 23 in a browser or by fetch: Printables, MakerWorld, Thangs and STLFinder show results for the app's search links. Needs device test: Thingiverse (its API needs your key), Cults3D, MyMiniFactory, GrabCAD, CGTrader, Sketchfab, Creality Cloud and Yeggi turned this environment's requests away, so only the in-app browser on the iPad can check them
- [x] Downloads: the in-app browser's download rules read through; the 3MF format's registered file type was missing from what counts as a model, so such downloads were refused (fixed, test in p1s-ffi/tests/explore.rs). Needs device test: an actual download from each site, since several need a sign-in

## 5. Then
- [x] Print failure detection: its messages gave temperatures in °C whatever the app was set to; now they follow the app's unit (°F for you). Changing the nozzle target mid-print, or a multi-colour job moving to a hotter filament, raised "failing heater" while the hotend was still heating; the watcher now gives a heater time to reach a new target (3 minutes nozzle, 10 bed) and still alerts if it never gets there (2 tests in p1s-watch). Needs device test: the app passing the unit (Swift, compiles on the next Mac build)
- [x] CAD tab: the freeze after opening CAD is fixed (see above). Sketch solver: a zero or negative length, radius or diameter flattened the shape while the solver tried to meet it; now refused before anything moves (tests). Kernel: a NaN size made a box of garbage, a zero-radius cylinder and a NaN extrude went through; sizes are now checked in every primitive, extrude and revolve, and a box dragged the other way is the same box (21 new kernel checks, all pass on Linux with OpenCascade 7.6). Region finding checked with near-closed shapes and 40 overlapping circles. CI now builds and tests the kernel on Linux. Needs device test: CAD on the iPad

## Android: PrintDeck for the Razr Ultra 2025 (asked Dec 26)

Goal: an .apk the user installs on their phone, doing what the iPad app does, laid out for a flip phone, open and on the cover screen. No new features. The iPad app and its .ipa files stay as they are.

Phone facts from Motorola's own pages (motorola.com and lenovo.com product pages, read Dec 26): main screen 7.0 in "Super HD (1224p)" pOLED, 165 Hz; Snapdragon 8 Elite; 16 GB RAM. Motorola's spec page (support site) and the cover-screen size and Android version could not be read from here, so the layout adapts to any window size (Compose window size classes) instead of fixed numbers, and the emulator tests use a tall phone size and a small square cover-like size.

How it's built
- Shared: the Rust crates as they are. p1s-ffi already uses UniFFI, which also generates Kotlin; built for arm64-v8a (the phone) and x86_64 (emulator) with the Android NDK. TLS is rustls with ring, which builds for Android.
- Screens: Kotlin and Jetpack Compose with Material 3, so it looks like an Android app, not the iPad one. Dark by default, °F.
- Builds: a Linux GitHub workflow (android.yml), so Android never waits on a Mac or holds one up. It builds, runs unit tests, takes emulator pictures at both sizes in dark mode, and publishes the .apk to an android-latest release. Each .apk is saved in /mnt/project-files under its own name.
- Signing: one release key made once, kept as repo secrets and a private copy in /mnt/project-files/android-signing (not in the repo), so every .apk updates over the last.

Navigation on a phone: a bottom bar (Printer, Controls, Models, Prints, More) instead of the iPad sidebar. More holds Camera full screen, SD card, Device, CAD, Playground and Settings. On the cover screen: one compact page with status, progress, temperatures, the camera still, and Pause/Stop/Light (each with its warning), plus "Open the phone for more".

Parity checklist (Dec 27: "It needs to have everything the iPad did")

Made from the iPad source at fe45616 (ios/P1S, every screen, sheet, menu, setting and warning), not from the plan above. [x] = built and its emulator test passes on the demo printer; [~] = built, no test yet; [ ] = not started. "Android way" notes where the same job is done differently. Nothing is dropped; anything that can't be done the same way is listed at the end with the reason.

App shell (RootView, P1SApp)
- [x] Setup: address, serial, access code, Developer Mode help steps, custom ports, Try the demo printer (FreshInstallTest)
- [x] Setup: Trust the printer's certificate again, Remove this printer (PrinterSetupTest), Stop using the demo printer (SavedPrintersTest)
- [x] Connection banner states: wrong access code (Change the access code), certificate changed (Trust it), reconnecting, closed (Try again) (ConnectionTest, against the demo printer on this phone); Check now shows after 20 s with no report
- [x] Critical alert full-screen warning with fix steps, controls above the steps, hold-to-stop (TourTest critical)
- [x] Lesser alerts banner (minor/serious summary line) and "Show banners for" choice (AlertsTest)
- [x] Undo banner (UndoHistory: undo a delete or clear) (LibraryPrintsTest: remove a model, then Undo)
- [x] Open a model file / files shared from other apps (Android way: file picker and Share sheet; iPad: drop to print) (ShareInTest, FilePickerTest picks the file in the system picker)
- [x] Search everything: actions, screens, settings, library (SearchTest); the list search finds a print with a typo (SearchTest)
- [x] Command palette (Android way: the same search box; SearchTest)
- [x] Text size choice (small, default, large, extra large) (SettingsActionsTest)
- [x] Keep the screen on (never, always, while printing) (SettingsActionsTest: Always sets the window flag, Never clears it)
- [x] Notification when a print is due to finish (PrintNotifier) (NotificationsTest: set on leaving mid-print, cancelled on return, shown when it goes off)
- [x] Notification when failure detection sees a problem (FailureNotifier) (NotificationsTest)
- [x] Cover screen page (Android only, no iPad equivalent): job, progress, temps, camera, Pause/Stop, Light (TourTest cover)

Dashboard
- [x] Job header: name, state badge, layer, stage, progress, time left, finish time; Start a print when idle
- [x] Pause, Resume, Stop with "Stop this print?" (TourTest stop-confirm)
- [x] Saved status note (shown from cache while reconnecting) (ConnectionTest; found it was replaced at once by the session's empty first report, fixed)
- [x] Firmware update in progress note with percentage (StatusExtrasTest, laid on the demo printer's status, which can't make one)
- [x] Waiting view while connecting, Check printer details after 20 s (PrinterSetupTest; it also shows until the first full report, as on the iPad)
- [x] Follow in 3D (live print path at the current layer) (DashboardTest)
- [x] Skip parts (during a print)
- [x] Conditions: nozzle, bed, fans, speed with Heat to menus, More in Controls, heat warning (DashboardTest, ControlsDeviceTest)
- [x] Speed picker (DashboardTest)
- [x] Filament panel: AMS trays, humidity (DashboardTest), external spool on the panel and the Device page (StatusExtrasTest)
- [x] Camera panel: Start, live frame, Live badge (DashboardTest)
- [x] Printer panel: model, firmware, Wi-Fi, connection (DashboardTest)
- [x] Needs attention on the Printer tab (Android way: alert cards with fix steps); a job's printer error code with its words, opening Device (was missing on Android, added) (AttentionTest)

Controls
- [x] Heaters: nozzle and bed setpoints, raise/lower, Turn both off, confirm above the warning temperatures (ControlsDeviceTest)
- [x] Fans: part, aux, chamber sliders (ControlsDeviceTest)
- [x] Speed and chamber light; Flash the light (ControlsDeviceTest)
- [x] Motion: Home all axes (asks first), jog with step picker (MotionTest)
- [x] Jog pad sheet (RemoteControlView): XY pad, Center, Park, Z, step, refuses while printing or before homing, the corners, hold to keep moving (MotionTest)
- [x] Extruder: feed and retract with the 170 °C minimum (MotionTest)
- [x] Purge and cold pull helpers (FilamentHelpersView): heat, purge 20 mm, the three cold pull steps, asks before leaving the nozzle hot (FilamentHelpersTest)
- [x] Send G-code console: send, printer confirmed/refused/sent lines, Copy to the console (ControlsSettingsTest: M400 confirmed)
- [x] Macros: Save as macro, Run macro (asks first), Delete (ControlsSettingsTest)
- [x] Playground… entry (ScreensTest, PlaygroundCameraTest)
- [x] Not connected state (ConnectionTest)

Print a file (PrintView, ReadyToPrintView, PrintGateSheet)
- [x] Choose a file, preview picture, name, time, weight, plate (TourTest print-screen)
- [x] Plate picker for multi-plate files (PrintScreenTest)
- [x] Use the AMS, tray per filament, Before printing options (bed leveling, flow, vibration, timelapse)
- [x] Different material warning per filament (PrintScreenTest)
- [x] Costs about $x (filament and electricity prices)
- [x] Upload and print confirm, upload progress, printer starts (TourTest print-confirm, printing)
- [x] Print gate: serious "Print anyway?", critical three steps with wait, typed "print anyway" and hold (TourTest gate)
- [x] Hold printing when maintenance is overdue (gate input) (MaintenanceTest: three steps, Don't print backs out)
- [x] Choose another (FilePickerTest), Done on the 3D view (PrintScreenTest)
- [x] Save to library
- [x] Add to print queue
- [x] View in 3D (PrintScreenTest)
- [x] Ready to print sheet for a file brought in: what it is, Not now keeps it, Print sends it (ReadyToPrintTest); plate choice shows for multi-plate files
- [x] Unsliced file: "This file needs slicing" path to the slice server (CadDesignsTest: a CAD part's Print opens it, then the slice server setup)
- [~] Print taken but not started after 90 s message
- [x] Wrong nozzle size or other-printer file refused before upload (check shows on Android) (PrintScreenTest: 0.6 mm set, 0.4 mm file refused before upload)

Print queue and History (PrintsView)
- [x] Queue: list, reorder, remove, retry, Clear finished, Start the next print, "Is the build plate clear?", states empty, waiting, printing, failed (LibraryPrintsTest, QueueHistoryTest)
- [x] History: list with outcome and duration, Show filter, Copy name, Delete, select many (added, as the iPad's table), Clear history (asks first) (LibraryPrintsTest, QueueHistoryTest); Print again is the library's print path (LibraryPrintsTest)
- [x] History recorded at the end of each print (calibration runs left out)
- [x] Spool use counted per print (Spools)

SD card (FilesView)
- [x] List files, Read again (TourTest prints)
- [x] Print again (with the gate), Delete from SD card (asks first) (SdCardTest), empty state, error with Try again (added, as the iPad has) (SdStatesTest)
- [x] Save to library from the SD card (SdCardTest)
- [x] Timelapses list and playback (Android way: the phone's video player)

Library
- [x] Grid of saved models, tile size (LibraryLayoutTest), file type badge when the library holds more than one type, times printed after a queued print finishes (LibraryTilesTest)
- [x] Sort by, Favorites only (LibraryPrintsTest), Favorites first (LibraryLayoutTest)
- [x] Add a file, Import (FilePickerTest), Rename, Remove, Select many (LibraryPrintsTest)
- [x] Model detail: plate, copies, options, Print, Add to queue (LibraryPrintsTest)
- [x] Empty state (LibraryPrintsTest)

Explore
- [~] Site list (12+ sources) (ExploreTest: every site listed), search across sites (would contact the sites, so tests use no site)
- [~] Model cards, Print (download, slice if needed, gate, plate clear), Keep in library
- [~] In-app browser per site (Android way: WebView): tabs, back/forward/reload, address, Copy link, Share, Open in browser, block ads and trackers, files on this page, download handler
- [~] Ask before downloading from Explore
- [~] Explore settings: Thingiverse token, slice server (set up, Test connection) (ExploreTest opens them; Test connection would contact a computer, so not run)

Camera
- [x] Start camera, live frames (ScreensTest), a camera that can't be reached shows why with Start camera (CameraTest), slow first picture says why with Try again (CameraSlowTest)
- [x] Camera page with chamber light, Full screen, share a picture (CameraTest, PlaygroundCameraTest)
- [x] Camera settings: start when opening, frame rate (CameraTest)

3D and layer preview
- [x] Model preview (Android way: OpenGL ES viewer instead of SceneKit, opened full screen): turn, zoom, view from, reset, Model or Layers, share picture (ViewerTest), over-size warning (ModelPreviewTest)
- [x] Layer preview (LayerPreview): layer slider, first/last, only this layer, color by, color key, line types, live layer while printing (ViewerTest)

Device
- [x] Attention section with alert rows and its footer (AttentionTest)
- [x] AMS: trays, Set filament (ScreensTest), Load, AMS options (DeviceOptionsTest), Unload (ControlsDeviceTest), I loaded a new roll, roll weight (FilamentRollsTest, with the roll editor added)
- [x] Print options: pause on triggers, recover from step loss, sensitivity (DeviceOptionsTest)
- [x] Printer checks and camera: spaghetti check, pause when it triggers, sensitivity, record timelapses, camera recording (DeviceOptionsTest)
- [x] Nozzle size: Set and Tell the printer (ControlsDeviceTest: 0.6 then 0.4, asks first)
- [x] Calibration (asks first)
- [x] Firmware page (ScreensTest)
- [x] Maintenance: tasks, Mark as done (ScreensTest, MaintenanceTest), Mark all done (ControlsDeviceTest), due levels (MaintenanceTest)
- [x] Timelapses entry

Failure detection (DetectionSettings, WatchViews)
- [x] Watch prints for failures, sensitivity, pause on alert, send a notification (FailureWatchTest: sensitivity, pause on alert, alerts again when the same file is printed again)
- [x] PC server pairing (Android way: QR through the phone camera, or typed): a wrong code refused, pair with a real p1s-server, Check again, Unpair (PcPairingTest, against p1s-server on the CI machine)
- [x] Failure warning screen with camera picture: Stop print, Ignore, Settings (FailureWatchTest)

Settings
- [x] Saved printers: Switch, Forget, demo printer (SavedPrintersTest; found More didn't show the demo section when the demo started, fixed)
- [x] Printer details page (SavedPrintersTest)
- [x] Appearance: theme (dark default), °F/°C (SettingsActionsTest: Celsius shows °C on the Printer tab)
- [x] Appearance: accent, background, surfaces (added), density, motion, pure black, alert colors, background tint, preview (added), Restore defaults (AppearanceTest, RegistrySettingsTest)
- [x] Sidebar settings (Android way: which tabs show in the bottom bar and their order; hidden tabs open from More) (SettingsActionsTest)
- [x] Dashboard settings: what shows (SettingsActionsTest; found not wired and fixed), open on (SettingsPagesTest)
- [x] Units page (SettingsActionsTest)
- [x] Print defaults: AMS, bed leveling, flow, vibration, timelapse (RegistrySettingsTest rows), sliced files open on (added, reaches the viewer), show the 3D model before printing (ReadyToPrintTest), Reset print defaults (SettingsPagesTest)
- [x] Camera settings (CameraTest)

- [x] Alerts and banners: show banners for, Try the alerts (sample banner, sample error), notify when due to finish, notifications permission (AlertsTest, NotificationsTest; the permission is granted before the test, so the system prompt itself is not shown)
- [x] Performance: lighter effects, typo search (RegistrySettingsTest: Battery Saver row; SearchTest: typos)
- [x] Print history: keep, clear (SettingsPagesTest)
- [x] Storage: clear model pictures (added), temporary files, Reset all settings (SettingsPagesTest)
- [x] Diagnostics: crash reports, delete (SettingsActionsTest)
- [x] About (SettingsActionsTest)
- [x] Every setting in SettingsRegistry (jog pad, heaters warn temps, extruder, G-code console, maintenance, safety asks, library layout, CAD display, search, playground, filament rolls, cost, purge) with Reset per page and Reset all settings (RegistrySettingsTest: every row, Advanced folds included)
- [x] Haptics (HapticsTest; Android buzzed only on the stop button before, now where the iPad does), Confirmations (AlertsTest)
- [x] Demo printer page: pace (SettingsPagesTest), Try the alerts with a condition and a maintenance level, Clear everything, event rows (DemoPageTest)
- [ ] Keyboard shortcuts page (Android way: not shown on a phone with no keyboard; listed below)

Playground
- [x] Draw on the bed, Trace it, Undo, Clear, home first, off while printing (PlaygroundDrawTest)
- [x] Tunes: a MIDI file picked in Files, its preview, Play on the motors, Stop (PlaygroundSoundTest); longest tune setting (RegistrySettingsTest rows)
- [x] Image print, lithophane, drawing print, photo in grey; Open in Print (drawing print made and opened in Print: ScreensTest; every tool screen opens: PlaygroundCameraTest) (PlaygroundPictureTest: lithophane and image print from a picked picture)
- [x] Rattle finder (shake test): mark a speed while it runs, Clear; dials move the toolhead once switched on (PlaygroundSoundTest)

CAD
- [x] OpenCascade built for Android (arm64, x86_64) with the same C kernel layer (CadTest: the kernel loads on the emulator; extrude 327 ms)
- [x] Designs: new, open, rename, duplicate, delete (CadDesignsTest)
- [x] Sketch on a plane (CadAdvancedTest); sketch editor: lines, arcs, circles, polygons, slots, a constraint, a dimension, construction, patterns, Finish sketch (SketchToolsTest)
- [x] Features: extrude, fillet (CadTest), chamfer, shell, hole, mirror, pattern (CadFeaturesTest), push/pull, draft, move, primitives, thread (CadMoreFeaturesTest), revolve, loft, split, plate and flanges, flat pattern DXF (CadAdvancedTest); sweep: no test (needs a path sketch)
- [x] History: roll back, suppress, undo (CadDesignsTest); rename, reorder, edit with Flip side (CadBodiesTest)
- [x] Bodies: color, hide and show, Check interference (CadBodiesTest); construction planes (CadAdvancedTest)
- [x] Parameters (CadTest)
- [x] Import STEP (CadBodiesTest, the part's own STEP export brought back); export STL, 3MF, STEP; send to Print (CadDesignsTest)
- [x] Drawings: sheet, standard views, dimensions (CadTest), notes, title block, export PDF and DXF (CadDrawingTest)
- [x] Viewport: view angle, reset, edges, grid, section view (CadBodiesTest); turn and zoom (CadTest pictures)
- [x] Find tool (CadBodiesTest: typing finds Cylinder and starts it), More tools menu

Can't be the same on Android (for the user to decide)
- Keyboard shortcuts page and the Printer menu bar commands: a phone has no menu bar or keyboard. The same actions stay reachable by buttons and search.
- iPad sidebar badges and Stage Manager sizes: replaced by the bottom bar (badges on its icons) and the phone's own window sizes.
- Command palette (⌘K): the Search everything screen does the same job, opened from the search button on the Printer tab and from More.
- QR pairing with the PC server: Google's code scanner (part of Play services) instead of the iPad's VisionKit scanner. Typing the code works too.
- The system color picker for the accent color: a palette of fixed colors, since Android has no system color picker.
- Tilt (Playground): the phone's gravity sensor instead of the iPad's motion manager; the same tilt-to-move.
- Tunes from audio files (Playground): the phone's MediaCodec decodes them instead of AVFoundation.
- Lighter effects in Low Power Mode: on Android this is Battery Saver, and it drops the camera to 5 frames a second (there is no glass to make solid).
- CAD sketches with Apple Pencil: on a phone one finger draws with drawing tools and two fingers pan and zoom; Select mode pans with one finger.
- CAD layout: the iPad's three columns (history, view, inspector) become the view on top and the history or the feature panel under it.

Android log
- Dec 26: plan written.
- Dec 26: step 1 and most of step 2 done (c7f1069): project, Linux build (android.yml), Kotlin bindings (scripts/android-patch-bindings.py renames an error field called message and the async close, which Kotlin rejects), setup, Dashboard, Controls, warnings with hold-to-stop, cover-screen page, More. Unit tests and the emulator tour passed at both sizes on the first run; pictures checked. The release key isn't made yet (needs the user's yes), so .apk builds are signed with a debug key and won't update over each other.

- Dec 26: PrintDeck-android-dec26.apk (42bef10) saved. The user's install showed "rememberCoroutineScope left the composition" on Try the demo printer: the setup screen started the demo in its own scope and closed as the demo began. Fixed by starting the demo and uploads in the printer model's scope and rethrowing cancellations (afd097d). FreshInstallTest taps the real button: failed on 42bef10 (run 52010726609), passed on the fix. PrintDeck-android-dec26-demofix.apk (898e081, branch android-hotfix = 42bef10 plus the fix).
- Dec 26: print a file, three-step gate, Prints tab with SD card (083f08e). The tour crashed natively inside listFiles; the Rust future was polled again from inside its own callback because the Compose test resumed the coroutine inline. Rust async calls now run on Dispatchers.IO (e312f7a); tour passes through picking a file, the gate, upload and the printer starting (run 52013152877).
- Dec 27: parity checklist above, from the iPad source.
- Dec 27: printing start to finish passes on the emulator (PrintFlowTest: cost, save, queue, upload, skip a part, stop, a finished print in history, filament counted off the roll). The tour found the emergency stop button filling the whole critical warning screen (fixed, 4d6b408) and double status bar space on every page inside the bottom bar (fixed, 53b39bc).
- Dec 27: OpenCascade 7.9.3 and the CAD kernel built for arm64-v8a and x86_64 by occt-android.yml (release occt-android). CAD tab ported: model, rebuild, sketch solver through Rust, sketch editor, feature panel, history, bodies, parameters, interference, measure, section, drawings with PDF and DXF. Checked to compile here against Compose; CadTest on the emulator runs on branch android-cad.
- Dec 27: firmware update note on the Printer tab and the Battery Saver camera setting, the last two pieces the iPad had that Android didn't.
- Dec 27: CadTest passes on the emulator with the real kernel: sketch a rectangle, extrude, fillet the top edges (checked after OK, as the iPad test does), parameters, a drawing with four views and overall dimensions. ScreensTest and PlaygroundCameraTest pass. CAD merged into main. New tests: Controls extras and every Settings page, library/queue/history, heaters/fans/speed/nozzle/maintenance.
## Android look pass (asked Dec 30: "make visuals look better")

Looks only: printing, connection and safety work as before, and the full emulator run has to pass on the final build. Judged from dark pictures of every screen beside the iPad's.

- [x] Tonal buttons, the bottom bar pill and chips in plain greys, the accent only for what is on and the main action
- [x] Switches: white thumb, no outline when off
- [x] Sliders: thin track and small thumb, no step dots or end dot
- [x] Choices (segmented): no check mark, the chosen one a lighter grey
- [x] Messages at the foot of the screen: dark panel, not pale lavender
- [x] Secondary buttons: light text on a thin grey outline instead of green
- [x] Cards: 16 dp corners; easier-to-read notes under cards; titles lined up with the cards
- [x] Lone buttons in cards (Choose a file, Try the demo printer) are list rows
- [x] Job buttons on the Printer tab in two even rows; preheat presets in an even grid
- [x] Critical problem screen: controls on one line, the damage text readable, one loud button
- [x] Screen by screen pass from the new pictures: progress bars, grey setting values with arrows, copies stepper, queue start line, history numbers, safety gate button, setup spacing (the picture tests for these screens pass)
- [x] Full emulator run passes (all 56 at 544cc9d); new .apk: PrintDeck-android-dec30-look.apk

## Log
- Dec 23: fake printer can now fill its SD card and cut an upload part way (`set_sd_capacity`, `cut_next_upload_after`), keeping the partial file like the real FTP server.
- Dec 23: fixed: a command sent just as the link dropped could be sent on the next connection seconds later (bambu-mqtt `discard_queued`, test). `send` can no longer hang waiting for room in the request queue.
- Dec 23: fixed: a failed or cut-off upload left a half file on the SD card that looked printable; it's now removed, and a full card gets its own message (p1s-core, bambu-ftps, tests).
- Dec 23: made `wake_recovers_a_link_that_died_silently` wait out a report already in flight (flaky under load).
- Dec 23: item 1 done: 6 bugs fixed across connection, uploads, queue and conversion, each with a test.
- Dec 23: item 3 done: 9 slicer tests; 4 more bugs fixed (cut-off STL, unchecked meshes to the slicer, greedy tray matching, silent one-colour prints).
- Dec 23: item 4 done as far as this environment reaches; 8 sites need a check on the iPad.
- Dec 23: failure detection improved (units, target changes).
- Dec 23: item 5 done. Every item on the list is checked off or marked for a device test.
- Dec 23: kernel tests also pass on OpenCascade 7.9 (the iPad's version) in CI; that run found an inward shell thicker than half the part built a broken solid instead of failing, now refused.
- Dec 23: PrintDeck-dec23.ipa built with everything above (4e65c23). A research helper's ranked list for the weakest review categories is in docs/research-round9.md.
- Dec 23: printer readings of "nan" or "inf" are now dropped instead of shown as temperatures (bambu-proto, test).
- Dec 24: from the research: History no longer builds the queue screen twice; sidebar scroll on a switch is no longer animated; light-mode orange moved to 0xAD5700 so serious alerts don't look red; Device's critical alerts get the hold-to-stop; white filament swatches get a 3.4:1 ring. Needs device test (screens).
- Dec 24: every critical warning now opens the same full-screen warning (new WarningScreen): printer problems that can damage it (was a sheet), failure detection seeing a print fail (was a half-height sheet), and steps 1 and 2 of a critical print start (the red final step was the only full-screen one). Same layout for all: red rule, what kind of warning, the problem as the title, the facts, the safe choice first. Wording redone in plain words ("Close", "Pause the print", "It's fine, resume"). Needs device test (screens).
- Dec 24, algorithm: search over 20,000 items went from 215 to 41 ms (typo search), 211 to 43 ms (two words), 373 to 61 ms (no match) and 32 to 24 ms (one letter), same results. The typo check now prepares each search word once, reuses its buffers, stops once a word is past the allowed typos, and skips keywords when a title word matches exactly. A test checks the faster distance against the old one on every short string pair.
- Dec 24, algorithm: picking which file to download from a model page. Printer names in file names are now read as whole words, and a sliced file made for another kind of printer (an A1, an H2D, another brand) comes after files the slicer can turn into a P1S print. On 11 real-style file lists the old picker chose right 6 times, the new one 11. Test added.
- Dec 24, algorithm: measured failure detection against camera noise (18 normal prints and 12 spaghetti failures per noise level, 5 levels up to 12 brightness levels and 4% edge speckle). No false alarms at any level and every spaghetti caught, in 4.0 frames with no noise and 4.6 at the most, so I left the detector as it is. A noisy-camera test now guards that.
- Dec 24: from the research: Library keeps its scroll position and CAD keeps edges, grid and the section cut when you leave and come back; Dashboard nozzle, bed and fan menus show a check on the current setting. Needs device test (screens).
- Dec 24: PrintDeck-dec24.ipa built from 07b19de with everything above; dark-mode tour of the critical warning screens passed.
- Dec 24: Playground: Lithophane and Image Print now use the same split layout as the other tools (settings left, picture right, Make the print at the bottom), and the bottom bar uses the bar material on every tool so it matches the background. Needs device test (screens).
- Dec 24: clearer fixes on every warning: numbered steps, one act each, naming the part or button (for printer faults, safe first steps for the part, then the code to search on Bambu's help site, as Bambu's HMS pages suggest), a "You'll know it's fixed when" line, and a button straight to the screen where the fix starts (Controls, Device, Maintenance, SD card or Settings). Shown on the full-screen warning, the Dashboard card, Device and the print-start warning. Test checks every alert has steps. Needs device test (screens).

## Round 10 fix list (from docs/research-round10.md)
- [x] 1 History work out of body (Speed)
- [x] 2 Shell only on first visit; CAD shell title (Speed)
- [x] 3 Sidebar keyboard focus back (Navigation, Accessibility)
- [x] 4 Open Maintenance goes to Maintenance, no modal on the warning (Navigation, Alerts)
- [x] 5 No grey slab under bottom buttons; visible Close (Polish)
- [x] 6 Dark red text and emergency stop contrast (Accessibility)
- [x] 7 Even gate button heights (Layout)
- [ ] 8 Menu commands not tied to the section; Show/Hide Sidebar (Speed, Navigation). Show/Hide Sidebar added; the commands change waits until its cost is measured.
- [x] 9 Follow-print view not redrawn by every report (Speed)
- [x] 10 Playground icon without sparkles (Polish)
- [x] 11 Progress on Pause/Resume/Stop; sending line for heater and fan picks (Feedback)
- [x] 12 One alert card style; statusRed (Layout)
- [x] 13 Device offline: only printer parts disabled, with the reason (Empty states)
- [x] 14 Try again on Library and Print errors; red for errors (Empty states)
- [x] 15 Wording fixes (Wording)
- Dec 24, batch 1 of the round 10 list done (items 1-7, 10, 11, 13-15); 8, 9 and 12 left. Needs device test (screens).
- Dec 24, batch 2: follow-print view redraws only on a new layer; one alert card style across the warning, gate steps and Device; View menu gets Show/Hide Sidebar.
- Dec 24: PrintDeck-dec24-round10.ipa built from d77d377; full dark-mode FullTourTests passed on a Mac (after GitHub dropped two runs waiting for a Mac).
- Dec 24: small speed items from round 10: timelapse dates reuse two formatters instead of making one per date; Library file-type badges use a plain fill instead of a blur per tile.
- Dec 24 ~04:30Z: the build of 4a8276c was dropped twice by GitHub (no Mac runner within 15 min); re-queued. The two changes are small (a formatter and a badge fill) and syntax-checked.

## Round 11 (from docs/review-round10.md and your Dec 24 feedback)
- [x] Emergency stop pinned with the warning's bottom buttons (landscape hid it)
- [x] One sentence for the three-confirmations rule (warning, Dashboard, Device)
- [x] Critical faults: Bambu's own fix steps for 0300-0100-0001-0001/0002 (bed heater), 0300-0100-0001-0006 (bed sensor), 0300-0200-0001-0001 (nozzle heater short), 0300-0200-0001-0003 (nozzle overheat), 0300-0200-0001-0007 (nozzle sensor open), 0300-0300-0001-0001 (hotend fan). Other codes get safe steps for their part, never a look-it-up step; the code is small print. Test checks no step says look up.
- [x] Controls on the warning, Device and print-gate step 1: live temps with Nozzle off and Bed off, Pause and Stop (Stop asks first), Fans to full. Fake-printer test of those commands.
- [x] Print gate: one icon on all steps, Don't print at the bottom on step 3 too, wait shown from the step's first frame, typing box hint isn't the answer, hold button solid when ready with a fill while held
- [x] Playground: disabled start buttons readable, with the reason under them
- [x] Dashboard heater menu: Off in the picker so it shows a check; "More in Controls…"
- Not done: codes whose Bambu page couldn't be read (left to safe part steps, see the review notes); light-mode and Speed grading wait on a free Mac.
- Dec 24: round 11 full tour on a Mac: every test passed except the command palette one (its search field didn't get the keyboard at launch); GitHub stopped the run at its time limit before it saved pictures. Palette now asks for focus again a moment later; the test taps the field.
- Dec 24 ~18:00Z: short tour of the warning screens and palette (run 51631019684) dropped twice by GitHub with no Mac runner. Pictures of round 11 wait on a free Mac.
- Dec 24 evening, rest of the round 10 review:
  - [x] Command palette: icons on the title line, panel sized to its results, page dimmed behind (item 11)
  - [x] Settings number values shown as tappable fields, not dim links (13)
  - [x] Two-dial line says what's in the way (14)
  - [x] Jog pad: Home axes spelled out, Bed up/Bed down labels, parking icon (16)
  - [x] Saved printers empty state like Library's (17)
  - [x] Alerts and banners moved next to Warnings and safety (18, half); the Explore page's slicer address and the PC server page are left as they are, since they set different things
  - [ ] Sidebar selection look (9): left to the system; needs a look on a device
  - [ ] Margin drift and link styles (12, 15): need screen-by-screen work with pictures
  - Tour pictures now saved as they're taken (survive the 90-minute limit). Dark mode only from now on, as you asked.
- Dec 24, 2:57 PM: dark tour of every screen passed (9 tests, 147 pictures, saved as taken). Jog pad Home button spelled out after the pictures showed an icon only. PrintDeck-dec24-round11b.ipa built from d6bca69. Round 11 review waits on the user's OK to start the reviewer.
- Dec 24 evening, day-one prep for the real P1S (arrives Dec 25), from research on firmware 01.10/01.11, Bambu's error list and other LAN apps' troubleshooting:
  - [x] HMS 0500_0500_0001_0007 (Developer Mode off or not applied) shown as "The printer is turning down commands" with steps, Serious not Critical; fake printer can simulate it; end-to-end test
  - [x] 0500 system codes no longer called mainboard damage
  - [x] Plain words for ~90 print_error codes from Bambu's list (no SD card, AMS slot empty, nozzle mismatch...) on the Dashboard
  - [x] Wrong nozzle size or other-printer files refused before upload (tests)
  - [x] Print taken but not started: message after 90 s
  - [x] Setup steps: restart after Developer Mode, access code changes, 2.4 GHz, reserve IP; wrong code / IP / Local Network messages
  - [x] Slow first connection: checks and a button to the printer details after 20 s
  - [x] Upload save wait 120 s for slow SD cards
  - [x] Calibration runs kept out of History and spool counts
  - [x] Camera explains one viewer at a time
  - [x] Sidebar: soft fill marks the open screen
  - needs device test: all of the above against the real printer
  - [x] P1S has no chamber sensor: chamber temperature no longer shown; no lidar: first-layer inspection option removed and off by default
  - [x] Firmware update in progress shown on the Dashboard with its percentage; prints refused until it's done (test)
  - [x] Real P1S presents an X.509 version 1 certificate (other Rust clients hit this); rustls' signature check rejects v1 with UnsupportedCertVersion, so no connection would have worked. Fallback checks the handshake signature with the certificate's own key; in-memory handshake tests for TLS 1.2 and 1.3, wrong-key and pin checks; test failed before the fix. The fake printer now presents a v1 certificate too, so every connection test covers it.
  - [x] Setup steps shown on Printer connection while the demo printer is on
  - PrintDeck-dec25-day1.ipa from 58362db: dark tour passed (a0810f0, 3 tests, 94 pictures) and Settings pages test passed on 58362db. First-day checklist in docs/first-day-p1s.md.
- Dec 25 polish: sidebar fill removed (it made the list draw a blue focus box on the open row in the day1 build); Print queue keeps its large title (shell is a scroll view).
- PrintDeck-dec25-polish.ipa from 9e61fe9: dark tour passed (3 tests, 94 pictures). Sidebar shows the system's selection with no focus box; Controls tool buttons match. Print queue still shows a small centred title on its first visit: open.
- Dec 25 polish batch 2, against docs/review-round10.md (items 1-18; the review lists findings by number, not per category):
  - 1-8 (warnings and the print gate): fixed in round 11 (pinned emergency stop, gate steps matched, step 3 placeholder and hold, Playground bar, CriticalDetail card, fix text, one wording for the three-confirmations rule).
  - 9 sidebar selection: the system's own selection is used everywhere; a custom fill tried in day1 brought a blue focus box and was removed.
  - 10 nozzle menu: already fixed in round 10 (inline picker with a check on Off; "More in Controls…").
  - 11, 13, 14, 16, 17, 18: fixed Dec 24 (palette, stepper values, Two-dial line, jog pad labels, Saved printers empty state, alerts beside safety).
  - 12 margin drift: fixed. Panels used a 16-point inset while forms use 20, and attention rows used a 24/12 icon with a 48 divider. One DS.panelInset (20) now drives panel headers, rows, dividers, the Dashboard camera row, the heater pickers and the critical card; icon rows all 22/10 with RowDivider.iconRow.
  - 15 link styles: fixed. Rows that open a page use grey words and a chevron (How to fix now matches Nozzle size); blue text only for actions in a panel header (camera Start); tool buttons in Controls are bordered.
  - Print queue small title: cause found. CAD uses an inline title, and the shared stack kept it for the next screen (the tour goes CAD then Print queue). The stack now starts fresh when going to or from CAD.
  - From the pictures: the Dashboard critical card's steps said "Bed off below" with no such buttons; the card now has the same heater controls as the full-screen warning, and the panel inset and radius.
  - Speed (GitHub simulator, ScreenTourTests): screen first frame p50 413 ms, worst 641 ms (Controls); model sheet 837 ms; launch to first content 5.5 s; peak memory 113 MB. Runs vary a lot (the same screens ranged 290-430 ms p50 across the last three runs), so no regression or gain can be claimed. Real iPad 10th gen timing can't be measured from here.
- PrintDeck-dec25-polish2.ipa from 4a049f1: dark tour passed (4 tests, 102 pictures). Panel headers now line up with forms (x 333 in both). Print queue small title NOT fixed: it happens only after the sidebar is shown again from CAD (the tour's path); opening Print queue directly shows the large title. The fresh-stack-after-CAD change didn't help and can be taken out. Speed this run: screen first frame p50 229 ms, worst 347 ms; launch to first content 3.9 s; peak memory 113 MB (simulator, noisy).

## Polish list, Dec 25 (from docs/polish-research-dec25.md)

1. Small title after CAD: fixed. TitleTests failed first (bar 54 pt instead of 106 on Print queue, Dashboard, Controls, Library and Explore after CAD; SD card, Device and Camera were fine). Cause: the split view keeps one bar for the detail column, and the next screen's scroll view was laid out under CAD's small bar, so it read as already scrolled and the large title stayed collapsed. A new stack identity (the earlier try) can't help, since the bar is the split view's; that change is taken out. Fix: leaving CAD shows the title on a plain page for one frame, then the screen. After the fix all nine read 106 pt (run 51731077165).
6. Critical warning (from the pictures): the controls the steps name were below the steps, off screen in landscape. Moved above the steps on the full-screen warning and the Dashboard card, the steps now say "the Bed off button" rather than "below", and the scroll bar flashes when the warning opens so the rest reads as more to see. The emergency stop stays pinned. Fixed.
7. Explore site rows (from the pictures): a row whose files line wrapped had its tile lower than the rows beside it. Rows are top-aligned now. Fixed.
8. Sidebar selection two looks: fixed in 8f983a6. Cause: the system list's own selection (`List(selection:)`) never marked the start screen at launch and missed some taps at random (Dashboard and Explore most often), while the app had already switched screens; the background warm-ups weren't the cause (probe). The first try (12fc7e2, drop the custom row style and re-set the selection) didn't help. Now each row is a button and draws its own grey pill and blue label from the screen shown, with the selected trait for VoiceOver. TitleTests/testSidebarSelectionEveryRow failed before (run 51977664012) and passes after (run 51987286938), with the full dark tour. Loses arrow-key moves in the sidebar; Cmd-1 to 9 still work. Build: PrintDeck-dec26-sidebar.ipa. Then fe45616: the pill's left end touched the icons (inset 18 pt each side, about 0 pt of grey before the icon); now inset 8 pt leading and 10 pt trailing, about 8 pt of grey before the icon. Every row pictured in landscape and portrait; run 51995497631 passed 6 of 6. Build: PrintDeck-dec26-sidebar2.ipa.
2. Controls heater rows: reading moved to the trailing edge, after the target, as on the Dashboard, so Nozzle and Bed readings line up whatever the targets say. Fixed.
3. Touch feedback with no haptics on an iPad 10th gen: system buttons show presses; the 22 `.plain` buttons need pressing on a device to confirm. Left: needs device test, not changed blind.
4. Foreground reconnect after switching apps (Bambu Handy's top complaint): `model.wake()` already runs on return. Left: needs device test with the P1S.
5. Typed temperature entry (Mobileraker complaint): would be a new control. Parked.

Skipped as different, not better: skeleton placeholders (ShellFirst already shows the screen's title and background in one frame), more keyboard shortcuts (the standard set and Cmd-1 to 9 are there), status-first order on the Dashboard rows (already the iOS row layout).
- PrintDeck-dec25-titlefix.ipa from 8a0116f: dark tour passed (ScreenTour, FullTour critical alerts, settings pages, empty states, TitleTests large titles: 5 of 5, run 51734121499). Pictures checked: Print queue large title after CAD, critical warning controls on screen at once, Explore rows level, Controls readings at the trailing edge. Known small issue left: sidebar selection pill missing on Dashboard at launch and on Explore.
