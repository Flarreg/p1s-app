# P1S app

Control a Bambu Lab P1S directly over your home network, from an iPad app or
from the command line. The printer logic is written in Rust; the iPad app is a
thin SwiftUI shell over the same Rust core.

Status: the Rust core and the `p1s` command-line tool work and are tested
end to end against a simulated printer. They have **not yet been tried on a
real P1S**. The iPad app is in progress.

## What's here

| Crate | What it does |
| --- | --- |
| `bambu-proto` | The printer's MQTT protocol as Rust types: commands, status, error codes. No networking. |
| `bambu-tls` | TLS for the printer's self-signed certificate, pinned on first use. |
| `bambu-mqtt` | The live connection: status updates, commands, automatic reconnects. |
| `bambu-ftps` | File transfer to the SD card (implicit FTPS on port 990). |
| `bambu-cam` | The P1S camera stream (JPEG frames on port 6000). |
| `threemf` | Reads sliced 3MF files: plates, print time, filaments; matches filaments to AMS trays. |
| `p1s-core` | One `Printer` handle that ties the above together, used by the CLI and the iPad app. |
| `p1s-cli` | The `p1s` command. |
| `p1s-mock` | A simulated P1S (MQTT, FTPS and camera over TLS) for testing without a printer. |
| `p1s-library` | Saved models, favorites and a print queue that waits for you to clear the plate between prints. |
| `p1s-explore` | The Explore tab's core: model sites, Thingiverse API search, picking and unpacking the right file, sending unsliced files to the slice server. No networking of its own: the app does the HTTP. |
| `meshconv` | Converts PLY, OFF, AMF, glTF and GLB models to binary STL on the iPad, with unit and axis fixes, so the slicer can read them; draws plate pictures for sliced meshes; reads 3MF and every other format into a simplified shape for the 3D preview. |
| `toolpath` | Reads the print path out of sliced G-code (plain, or inside a Bambu 3MF) for the layer view: walls, infill, supports and the rest by colour, by layer, simplified to fit the iPad. |
| `p1s-slicer` | A small slice server for your PC or Steam Deck. It runs OrcaSlicer or Bambu Studio so the iPad can print STL and unsliced 3MF files. |
| `p1s-ffi` | Swift bindings (UniFFI) over `p1s-core`, `p1s-library` and `p1s-explore`, used by the iPad app. |
| `ios/` | The SwiftUI iPad app: dashboard, camera, printing with tray matching, Explore, library, queue, print history, SD card, controls. |

## Before you start: put the printer in LAN Only + Developer Mode

Since firmware 01.08.02.00, a P1S only accepts control commands from other
apps in Developer Mode. **Developer Mode turns off Bambu Handy, cloud printing
and remote access** for as long as it's on; firmware updates then go by microSD
card or by switching back to cloud mode for a while.

1. On the printer screen open **Settings → WLAN** (the network page).
2. Turn on **LAN Only Mode**.
3. Restart the printer if it asks.
4. Turn on **Developer Mode** (it appears once LAN Only Mode is on).
5. Note the **IP address** and the 8-character **access code** on that page, and
   the **serial number** under **Settings → Device**.

The access code can change after a firmware update; run `p1s setup` again if
the app reports a wrong code. To go back, turn Developer Mode and LAN Only
Mode off and the printer rejoins Bambu's cloud.

## Command line (Linux, Windows, macOS)

You need Rust and a C compiler (for the TLS library):

- Arch Linux: `sudo pacman -S --needed rustup base-devel && rustup default stable`
- Windows: install Rust from rustup.rs and the "Desktop development with C++" tools it offers.

Then, from this folder:

```sh
cargo install --path crates/p1s-cli     # installs `p1s`
p1s setup --host 192.168.1.50 --serial 01P00A000000000 --code 12345678
p1s status --watch
```

Everyday commands:

```sh
p1s status                      # temperatures, progress, AMS trays, alerts
p1s print benchy.gcode.3mf      # shows plate, time and trays, asks, uploads, starts
p1s print part.3mf --plate 2 --trays 0,2 --timelapse
p1s pause | p1s resume | p1s stop
p1s temp bed 60                 # or: p1s temp nozzle 220
p1s fan chamber 50              # part, aux or chamber, in percent
p1s light off
p1s speed sport                 # silent, standard, sport, ludicrous
p1s files | p1s upload x.3mf | p1s delete x.3mf
p1s snapshot cam.jpg            # one camera frame
p1s info                        # firmware versions
```

`p1s print` needs a **sliced** 3MF: in Bambu Studio or OrcaSlicer use
*File → Export → Export plate sliced file*. Settings are saved in
`~/.config/p1s/printer.json` (readable only by you, since it holds the access
code).

### Trying it without a printer

```sh
cargo install --path crates/p1s-mock
p1s-mock --mqtt-port 18883 --ftps-port 18990 --camera-port 16000 --tick 0.2 --progress 2
# in another terminal:
p1s setup --host 127.0.0.1 --serial 01P00A000000001 --code 12345678 \
  --mqtt-port 18883 --ftps-port 18990 --camera-port 16000
```

Use `--bind 0.0.0.0` to reach the simulator from an iPad on the same Wi-Fi.

## iPad app

The app is SwiftUI on top of the Rust core through `p1s-ffi`. Screens:
dashboard (job, temperatures, fans, AMS, alerts, camera), camera, print a
sliced 3MF (plate picker, filament-to-tray matching, calibration options,
upload progress), SD card files, and controls (temperatures with presets,
fans, speed, light, axis moves, G-code console), a library of saved models
with favorites and search, and a print queue. The access code is kept in the
iPad's Keychain.

The queue never starts a print on its own. When a print ends it waits until
you tap "The plate is clear, start next", so a finished part is never printed
over. Each queued item keeps its plate, copies and print settings.

When the iPad wakes or Wi-Fi comes back, the app checks the link at once and
replaces a connection that died while asleep within a few seconds, instead of
waiting for the next reconnect attempt. Files on the SD card can be printed
again without uploading them, or saved to the library.

Building it needs a Mac with Xcode, so it's built on GitHub Actions
(`.github/workflows/ios.yml`) and the result is an unsigned `P1S.ipa` for
ESign or another sideloader to sign. On a Mac you can run the same thing:

```sh
brew install xcodegen
scripts/build-ios.sh          # → ios/build/P1S.ipa
```

On Linux (for example Arch), [xtool](https://github.com/xtool-org/xtool)
can build the same IPA. It needs the Swift toolchain (6.1 or newer), xtool,
and the iOS SDK, which `xtool setup` unpacks from an `Xcode.xip` you
download with your own Apple ID. Then:

```sh
sudo pacman -S clang llvm           # plus rustup, and swift-bin from the AUR
xtool setup                         # once; points it at Xcode.xip
scripts/build-ipa-linux.sh          # → ios/build/linux/P1S.ipa
```

The Linux build leaves out the asset catalog (Linux has no `actool`), so the
icon comes from `xtool.yml` and the accent colour from Settings. This route
hasn't been run end to end yet; the Rust half has been cross-compiled for
arm64 iOS on Linux.

Theos works too, the same way an earlier version of this app was built.
Install Theos with its Linux Swift toolchain and put an iOS SDK in
`$THEOS/sdks`, then:

```sh
THEOS=/opt/theos scripts/build-ipa-theos.sh   # → ios/build/theos/P1S.ipa
```

The script rebuilds the Rust library and starts Theos clean every time,
because Theos doesn't notice a changed library. The icon goes in as loose
PNGs (ImageMagick makes the sizes if it's installed). Not run end to end yet.

To try the app without the printer, run `p1s-mock --bind 0.0.0.0 …` on a PC
on the same Wi-Fi and enter its address and custom ports under Advanced.

## Explore tab: find a model, tap Print

Explore shows models from other sites. Tap **Print** and the app downloads the
best file, slices it if it needs slicing, saves it to the library and prints
it. If the last print hasn't been cleared, it asks "Is the build plate
clear?" first; if something is already printing, the model goes to the front
of the queue.

**Sites.** Only sites that allow it are fetched by the app itself:

| Site | How |
| --- | --- |
| Thingiverse | Official API (`api.thingiverse.com`) with your own app token. Search, popular feed, one-tap Print. |
| MakerWorld, Printables, Thangs, Cults3D, MyMiniFactory, Creality Cloud, GrabCAD, CGTrader, Sketchfab, Yeggi, STLFinder | Open in a browser inside the app. You browse and sign in on the site itself, tap its own Download button, and the app catches the file and prints it. |

MakerWorld has no public API and its terms rule out scraping; Printables'
terms forbid automated extraction; MyMiniFactory's downloads need your own
sign-in; Cults3D's API doesn't serve files. So those are browser-only. The app
never sees or stores your passwords for any site.

To get a Thingiverse token: sign in at thingiverse.com, open the developer
portal, create an app ("Web App" is fine) and copy its **App Token** into
Explore → Settings. It's kept in the iPad's Keychain and only sent to
`api.thingiverse.com` (not to the file hosts that downloads redirect to).

**Which file.** When a model has several files, the app picks a sliced
`.gcode.3mf` first, then a 3MF project, then STL/OBJ/STEP, then a format
that needs converting, then an archive, and prefers names that mention P1S,
then other Bambu printers. A file sliced for another printer is flagged
before printing (a P1P file "usually prints fine"; others may crash or
overheat).

### File types

The same rules apply to a site download, a file shared or opened from Files,
one dropped onto the app in Split View, and Library › Add a file.

| Files | What happens |
|---|---|
| `.gcode.3mf` (sliced for a P1S) | Printed as it is. Opened from Files it goes to Print a file, with every print setting. |
| `.3mf` project (Bambu Studio, OrcaSlicer, PrusaSlicer) | Sliced on the slice server with its own settings. |
| STL (binary or text), OBJ, STEP/STP | Sent to the slice server as they are. |
| PLY (text and binary), OFF, AMF (plain or zipped), glTF, GLB | Converted to a binary STL on the iPad by `meshconv`, then sliced. AMF units become millimetres; glTF metres and Y-up become millimetres and Z-up; a glTF that would come out over 2 m is taken to be in millimetres already, since many tools write it that way. A model under 2 mm or over 256 mm across gets a warning before printing, since that usually means the wrong unit. |
| ZIP, TAR, TAR.GZ/TGZ, GZ | Unpacked, the best file inside picked. An archive inside an archive is opened too. A glTF finds its `.bin` next to it. Limits: 512 MB per file, 1 GB in all. |
| Plain G-code (`.gcode`, `.bgcode`) | Refused on purpose: G-code made for another printer can crash the nozzle or overheat a P1S. |
| 7-Zip, RAR | Refused with a note to get the ZIP or unpack on a computer (iPadOS has no decoder the app may use). |
| FBX, USD/USDZ, Blender, Collada, SketchUp, SolidWorks, Fusion, IGES, Maya and similar | Refused with a note to export STL, 3MF or STEP from the app that made them. |
| glTF with Draco or meshopt compression | Refused with a note to export without compression. |

Everything except a sliced 3MF needs the slice server, because a slicer
can't run on the iPad.

**Plate pictures.** A slicer running without a screen writes blank plate
pictures, so a model sliced on the server would show an empty tile. The app
puts a picture back into the sliced 3MF before saving it: for an unsliced
3MF, the project's own plate picture; for a mesh, a drawing made on the iPad
by `meshconv` (orthographic, from the front right and 30° up, two lights,
2× supersampled, transparent background, 512 px). A million triangles take
about 0.1 s on a desktop CPU; meshes over 4 million triangles get no
drawing. Only the `Metadata/plate_N.png` entries change; the G-code and its
checksum are copied byte for byte.

To try the converter on your own files on a computer:

```sh
cargo run --release -p meshconv --example convert -- model.glb part.ply
```

It writes `model.glb.converted.stl` and `model.glb.preview.png` next to each
file, and prints what the 3D preview would draw (3MF files get only that).

### 3D preview

Once a model from Explore is downloaded and sliced, the app shows it on a
256 mm P1S plate before printing: one finger turns it, two move it, a pinch
zooms and a double tap goes back to the standard view. The menu at the top
right looks from the front, the right side, the top or underneath, and a
button opens it full screen. Under it are the size, print time, filament,
how it was sliced, any conversion notes and any warnings, with **Print** (or
**Print anyway**). **Not now** keeps it in the library. Settings › Printing
› Explore › Show the 3D model before printing turns this off for the old
one-tap print. The same preview heads each model in the Library, and
**View in 3D** opens it in Print a file.

How it's built:

- `meshconv::shape` reads the shape: any format above, plus 3MF. For a 3MF it
  follows the production extension Bambu Studio and OrcaSlicer use (one
  `3D/Objects/*.model` per object, pointed to by components), applies the
  component and build item transforms in order, keeps only the chosen plate's
  objects (`Metadata/model_settings.config`), and leaves out modifiers,
  negative parts and support blockers. A 3MF sliced with only G-code has no
  shape, and the plate picture is shown instead.
- STL stores each corner once for every triangle that uses it, about six
  times over; those copies are welded into one. Meshes over
  600,000 triangles are simplified by vertex clustering, with the grid cell
  shrunk until the result fits. 4 million triangles come down to 436,000 in
  0.4 s on a desktop CPU; a 66 MB, 1 million triangle 3MF is read and
  simplified in 0.6 s. The work runs off the main thread, and the last four
  shapes (up to 64 MB) stay cached.
- Rust returns two byte buffers, positions (`f32` x, y, z) and triangle
  corners (`u32`), which SceneKit takes as they are (`ModelViewer.swift`).
  No normals are sent: a shader works out a flat normal for each pixel from
  screen-space derivatives, so printed edges stay sharp, inside-out faces
  still light, and the buffers are a third smaller.
- SceneKit draws only while something moves (`rendersContinuously = false`),
  at 60 fps with 4× multisampling, 2× in Low Power Mode. The model is drawn
  in its filament colour when the 3MF names one.

### Layer view

A sliced file also holds the print path: every move the nozzle will make.
The **Model / Layers** switch at the top left of the 3D preview shows it on
the plate as coloured lines, one colour per kind of line (outer wall, inner
wall, overhang, sparse and solid infill, top and bottom surface, bridge, gap
fill, support, support interface, skirt and brim, prime tower, ironing), one
colour per filament, or by print speed. Files with only print instructions, which have no
3D shape, open straight on it.

- **Play** runs through the layers (6, 12 or 30 a second, in Settings); the
  slider and the arrow buttons pick a layer, and the second slider runs the
  nozzle through that layer, with a bead where it has got to. Layers under
  the current one are drawn dimmer; **Only this layer** hides them. Space
  plays and pauses, and the up and down arrows change layer, with a
  keyboard.
- The line under the slider gives the layer number, its height and the time
  into the print, from the slicer's own estimate when the 3MF has one.
  On a full-screen or Ready to print preview, a strip of bars above the
  slider shows how long each stretch of layers takes, so slow layers (big
  top surfaces, supports) stand out; drag along it to jump.
- The colour key works like a layers panel. Each line type has an eye: tap
  the row to hide or show those lines (hide Support to see the part under
  it), hold it for **Show only** or **Show all**. Rows give the time spent
  printing that line type and its share of the print, plus a row for travel,
  heating and pauses. **Speed** colours lines from the slowest to the
  fastest feed rate on a blue to red ramp, with the range in mm/s; the
  slowest and fastest 1% sit at the ends so one odd move doesn't flatten the
  rest. Under the key: metres of filament (net of retractions, so it matches
  the slicer's own figure) and how much the drawing was simplified.
- Keys: Space plays, the arrows change layer, Home and End jump to the first
  and last layer, 1, 2 and 3 pick the colouring, K shows the key, O toggles
  Only this layer, ⌥⌘H shows every line type again.
- **Follow in 3D** on the dashboard's job card opens the layer view of the
  file this app started and keeps it on the layer the printer reports, with
  that layer half drawn. Moving the slider stops following; **Live** goes
  back.
- The share button in either view saves or shares a picture of it.
- Settings › Print defaults › 3D preview picks whether sliced files open on
  the model or the print path, the colours, Only this layer and the speed.

How it's built:

- `toolpath` streams the G-code (straight out of the zip for a 3MF, without
  unpacking it first) line by line and keeps only moves that push filament.
  It follows G90/G91, M82/M83, G92, arcs (G2/G3 with I and J, cut into
  steps of 0.4 mm or 12° at most), filament changes (T0 to T15) and the
  feature comments of Bambu Studio, OrcaSlicer (`; FEATURE:`), PrusaSlicer
  and Cura (`;TYPE:`). Layers come from `; CHANGE_LAYER`, `;LAYER_CHANGE` or
  `;LAYER:` comments, or from Z when a file has none. Everything before the
  first layer comment is the printer's start routine (purge line, nozzle
  wipe) and is left out. Travel, retraction and wipe moves are not drawn.
- Each run of lines is simplified as it's read, dropping points within
  0.015 mm of the line that replaces them (each replacement is checked
  against every point it drops, so curves stay round). Prints over 700,000
  segments are simplified further, 0.03 mm up to 2 mm, until they fit, and
  only past that is every second (third, ...) layer drawn. A 10 MB,
  300,000-move file reads in 45 ms on a desktop CPU; PrusaSlicer's own output
  for the test parts (50,000 and 108,000 segments, with supports) reads in 6
  and 17 ms.
- Each path also carries its feed rate (a change of speed starts a new
  path), the seconds it takes and the filament it pushes, so the key can
  give time and filament per line type; those come from every path read,
  before any simplifying or thinning.
- Rust returns corners (`f32`), three colour buffers (RGBA8, by feature, by
  filament and by speed, with alternate layers a shade darker so they stand
  apart from the side), line segments in print order (`u32` pairs), one byte
  per segment for its line type, and where each layer ends
  (`PrintPathViewer.swift`). The GPU gets them once. Choosing a layer
  only changes which run of segments two `SCNGeometryElement`s draw
  (`primitiveRange`): one for the layers below, one for the current layer up
  to the nozzle. So scrubbing and playing never touch the buffers. Hiding
  line types copies the kept segments into one new index buffer (8 bytes
  each) and keeps a running count per segment, so layer ranges map onto it:
  one pass over at most 700,000 segments.
- The lines are unlit (constant colour), drawn only for a moment after each
  change. The last two paths (up to 96 MB) stay cached.

### Slicing

A P1S can only print sliced `.gcode.3mf` files, and most models online are
STL or unsliced 3MF. A slicer can't run on the iPad (OrcaSlicer and Bambu
Studio are large desktop C++ apps with no iOS build), and Bambu's cloud slicing
isn't a public API. So the app sends unsliced files to **`p1s-slicer`**, a
small server you run on a computer on the same Wi-Fi, which slices with the
real OrcaSlicer or Bambu Studio command line and sends back a `.gcode.3mf`.
Already-sliced files skip it.

```sh
cargo build --release -p p1s-slicer
target/release/p1s-slicer            # prints its address and token
```

On Windows it looks for OrcaSlicer or Bambu Studio in `Program Files`; on
Linux (including the Steam Deck's desktop mode) in `/usr/bin`, `/opt`, the
Flatpak exports (`io.github.softfever.OrcaSlicer`, `com.bambulab.BambuStudio`)
and on `PATH`. `--slicer PATH` overrides it (an AppImage works that way). Each
job's files go in a `work` folder inside its data folder rather than `/tmp`,
so a Flatpak slicer can reach them if it has access to your home folder. Then:

1. In OrcaSlicer or Bambu Studio, pick your P1S printer, process and filament
   presets and export each one as a **full** JSON preset (not one that only
   lists changes with `inherits`).
2. Save them as `machine.json`, `process.json` and `filament.json` in the
   `profiles` folder it prints at start (`%APPDATA%\p1s-slicer\profiles` on
   Windows, `~/.config/p1s-slicer/profiles` on Linux).
3. In the app: Explore → Settings, enter the computer's address and the token,
   and tap Test connection.

3MF projects are sliced with their own embedded settings unless you start it
with `--force-profiles`; STL/OBJ/STEP always use your profiles. The command
it runs is `--orient 1 --arrange 1 --load-settings "machine.json;process.json"
--load-filaments "filament.json" --slice 0 --export-3mf out.gcode.3mf <file>`.
Other options: `--listen 0.0.0.0:8765`, `--timeout MINUTES` (default 15),
`--new-token`. It slices one file at a time, needs the token on every request
and is meant for your home network only: don't forward its port to the internet.

Protocol: `GET /v1/health` and `POST /v1/slice?name=<file>` with the file as
the body, both with `Authorization: Bearer <token>`. Errors come back as
`{"error": "..."}`.

## Look and feel

The iPad app shares one small design system, `ios/P1S/Views/DesignSystem.swift`, and follows native iPadOS patterns first:

- **Liquid Glass on iPadOS 26.** Cards, tiles, banners and buttons use `glassEffect`, `GlassEffectContainer` and the `.glass` / `.glassProminent` button styles. That code sits behind `#if compiler(>=6.2)` and `if #available(iOS 26.0, *)`, so the app still builds with Xcode 16 and runs on iPadOS 17 and 18, where the same views use a regular material with a hairline edge.
- **Native structure.** Grouped `Form`s for settings, `ContentUnavailableView` for empty and waiting states, `ProgressView` for loading, system fonts with Dynamic Type, system background colours, sidebar and detail navigation with live badges (print progress, prints waiting), pointer highlights on tappable tiles, and VoiceOver labels that read each tile as one line.
- **Search everything (⌘K).** One box over the whole app, like Spotlight or Photoshop's search: go to any screen, open any Settings page (matched by what's on it, so "fahrenheit" finds Units), pause, resume, refresh, the chamber light, import a model, undo and redo, or open any saved model by name. Arrow keys move, Return runs, Esc closes; each result shows its shortcut. Also the magnifying glass at the top of the sidebar (`CommandPalette.swift`).
- **Undo and redo (⌘Z, ⇧⌘Z).** Favourites, renames, removals, adding to the queue and queue reordering go on an undo history of 50 steps (`UndoHistory.swift`), in the Edit menu with the step's name ("Undo Remove Benchy"); their banners have an Undo button. Printer commands can't be taken back, so they're never on it.
- **Removing without a confirmation.** Removing models hides them and their queued prints at once, and deletes them 10 seconds later, when the app goes to the background, or just before the queue starts a print, whichever comes first. Until then ⌘Z or the banner's Undo puts everything back as it was, queued prints and their settings included.
- **Library select mode.** Select (or Select in a model's menu) turns taps into picks: ⌘A picks all, then Favorite, Add to queue (one copy of plate 1 each, with your print defaults) or Remove work on all of them as one undo step; ⌘⌫ removes, Esc leaves. Sort by recently added, name, recently printed, most printed, print time or file size; the choice is kept.
- **Keyboard.** ⌘1 to ⌘9 jump to sidebar items; ⌘, opens Settings; ⌘R refreshes the printer status; ⌘L switches the chamber light; ⇧⌘P pauses or resumes the print; ⌘F opens the camera full screen, Esc closes it. Settings › Keyboard shortcuts lists them all, including the layer view's.
- **Quality of life.** Drop any model file from Files (or another app in Split View) anywhere on the window: a sliced 3MF opens on Print a file, anything else is converted and sliced on Explore (see File types). One-tap preheat for PLA, PETG, ABS, ASA and TPU, plus Cool down, in Controls. Double-tap the camera for full screen with pinch zoom up to 4x. History logs every print with its outcome, time and a Print again action when the file is in the library.

### Performance on iPad 10th generation

The app is tuned for the A14 Bionic with 4 GB of memory, the slowest iPad it targets.

- **Camera.** JPEG frames are decoded on the callback thread with ImageIO, straight to 1280 px on the long side, and handed to the main thread ready to draw. A frame that arrives while the last one is still in flight is dropped, never queued. Settings › Camera can cap the rate at 15 or 5 fps, and frames over the cap are dropped before decoding.
- **Status.** The printer repeats its full report about once a second; reports equal to the last one are dropped before they reach SwiftUI. The sidebar badges and the keep-awake switch are their own small views, so a report redraws them and not the whole split view.
- **Pictures.** Library tiles decode at 400 px, the print sheet's plate render at 120 pt, Explore cards at the drawn size. All go through one `NSCache` (48 MB, 400 images) that iOS empties on a memory warning. Explore no longer uses `AsyncImage`, which kept no cache and decoded full size on every scroll back.
- **Effects.** Glass gives way to solid fills when Reduce Transparency is on, and, unless turned off in Settings › Performance, in Low Power Mode, which also stops looping animations and slows the camera to 5 fps.
- **3D preview.** At most 600,000 triangles, no normal buffer (flat normals come from the shader), drawn only while it moves, 2× multisampling in Low Power Mode. SceneKit's buffers are freed as soon as the preview closes.
- **Layer view.** At most 700,000 line segments (about 20 MB of buffers for a big print), sent to the GPU once; moving through layers changes only the range drawn. The G-code is streamed out of the 3MF, not unpacked into memory first.
- **Restrained motion.** Movement only where something changes: numbers roll when they update, progress fills, fan icons turn while the fan runs, and the live camera dot pulses. No decorative loops, and Reduce Motion (or Settings › Appearance › Motion) turns the rest off.

### Design rules

These avoid the usual signs of a generated interface. Keep them when adding screens:

- One accent colour (chosen in Settings). Other colours only mean a state: green done, orange heating or warning, red error or stop.
- No gradients, glows or animated backgrounds. The background is the system grouped colour, optionally with a faint still wash of the accent.
- Three corner radii, nested: `DS.cardRadius` 20, `DS.tileRadius` 14, `DS.innerRadius` 10. The only exceptions are Settings icons, which follow the iPadOS icon shape.
- Spacing on a 2 pt grid, mostly 4, 8, 12 and 16.
- Card titles are plain headlines: no icons, no capitals.
- SF Symbols only, no emoji. Status dots always sit next to a text label.
- Shadows only from the system (Liquid Glass, materials). No custom drop shadows.
- Tap targets at least 44 pt.

None of the Swift was compiled while this was written, so the first Xcode build may need small fixes. The likeliest spots are the iOS 26 glass calls, since those are the newest APIs.

## Settings

Settings (`ios/P1S/Views/SettingsView.swift`) is laid out like iPadOS Settings: a searchable list of pages with coloured icons, each page a grouped form. Every option is saved in UserDefaults under a `pref.` key (`ios/P1S/Model/Preferences.swift`) and read with `@AppStorage` by the screen it changes, so a change shows at once and survives relaunches.

| Page | Option | What it changes |
| --- | --- | --- |
| Printer connection | address, serial, access code | `SetupView`; reconnects |
| Appearance | Theme: Automatic, Light, Dark | `preferredColorScheme` on the whole app (`RootView`) |
| | Accent colour (8) | app tint, progress, sidebar selection, background tint |
| | Background: System or Tinted | `AmbientBackground`: system grouped colour, or a faint still accent wash |
| | Surfaces: Glass, Solid | every card, tile and banner (`glassSurface` in `DesignSystem.swift`) |
| | Density: Comfortable, Compact | card and tile padding, grid gap and tile width on the dashboard |
| | Motion: Full, Reduced | turning fan icons and the live camera pulse; system Reduce Motion always wins |
| | Haptics | every `dsHaptic` tap (print start, finish, errors, selection) |
| Performance | Lighter effects in Low Power Mode | solid surfaces, reduced motion and a 5 fps camera while Low Power Mode is on (`EffectsPreference`, `MotionPreference`, `PowerState`) |
| Sidebar | Open on | the first screen at launch (`Router`) |
| | Show / hide, drag to reorder | the sidebar list; Dashboard and Settings can't be hidden |
| Dashboard | Fan tiles, AMS, camera, details | which cards `DashboardView` shows |
| | Keep the screen on: never, while printing, always | `isIdleTimerDisabled` |
| Units | Celsius or Fahrenheit | every temperature through `Format.temp`; setpoints still go to the printer in Celsius |
| Keyboard shortcuts | list of every key, by screen | read-only |
| (Library toolbar) | Sort: recently added, name, recently printed, most printed, print time, file size | `LibraryModel.sort`, saved under `pref.library.sort` |
| Print defaults | AMS, bed levelling, flow and vibration calibration, timelapse, first-layer inspection | starting options for every print (`preferredPrintRequest`) |
| | Ask before downloading from Explore | a confirmation before Explore downloads a model |
| | Show the 3D model before printing | the Ready to print screen with the 3D preview; off prints straight away (`Prefs.previewBeforePrint`) |
| | 3D preview: sliced files open on the model or the print path; colour by line type, filament or speed; only the current layer; play speed | `ModelPreview`, `LayerPreview` |
| Camera | Start when opening Camera | whether `CameraView` connects on appear |
| | Frame rate: Full, 15 fps, 5 fps | frames dropped before decoding in `CameraBridge` |
| Alerts and banners | Duration: 2, 3 or 6 s (errors twice as long) | `PrinterModel.show` |
| | Confirmations | hides success banners; errors always show |
| | Notify when a print is due to finish | a local notification at the reported finish time when you leave the app mid-print (`PrintNotifier.swift`); cancelled on return |
| Print history | Keep print history, clear | `PrintHistory.swift`, stored in Application Support/print-history.json (latest 400) |
| Explore and slicer | Thingiverse token, slicer server | `ExploreSettingsView` |
| Storage | clear model pictures, clear temporary files, reset all settings | `URLCache` and `ImageCache`, the temp folder, every `pref.` key |
| About | version, build, iPadOS, Liquid Glass status | read-only |

## How it talks to the printer

- **MQTT over TLS, port 8883.** User `bblp`, password = access code. The app
  subscribes to `device/<serial>/report`, asks for a full snapshot with
  `pushall`, then merges the small updates the printer streams. Commands go to
  `device/<serial>/request`.
- **FTPS, port 990.** Implicit TLS, passive mode. Data connections must resume
  the control connection's TLS session; the client prefers TLS 1.2 for that and
  reconnects automatically if the server refuses.
- **Camera, port 6000.** An 80-byte login packet, then a JPEG about once a second.
- **Certificates.** The printer's certificate is self-signed. The first
  connection records its SHA-256 fingerprint and every later connection must
  match, so another device can't pretend to be your printer. After replacing
  or resetting the printer run `p1s forget-certificate`.

## Development

```sh
cargo test --workspace          # unit tests + end-to-end tests against p1s-mock
cargo clippy --workspace --all-targets
```

## Known gaps

- Not yet run against a real P1S. The protocol follows Home Assistant's
  ha-bambulab, the openHAB binding and Bambu's published port list.
- The `url` used to start a print is `file:///sdcard/<name>`; some firmware may
  want `ftp:///<name>`. `PrintOptions::url` overrides it.
- rustls supports only modern TLS cipher suites; if the printer offered none of
  them, connecting would fail with a handshake error.
- Explore: the Thingiverse API's paths and JSON fields come from its
  documentation and existing clients and haven't been called live from here.
  The parser is lenient, but a change on their side could need a fix. The
  browser sites' search links are best guesses at each site's search page.
- The P1S printer id in sliced files is taken to be `C12` (P1P `C11`).
- `p1s-slicer` is tested with a stand-in slicer, not yet with OrcaSlicer or
  Bambu Studio themselves.
- `meshconv` is tested with small hand-made files in each format and with
  files written by trimesh (PLY, OFF, OBJ, STL, glTF, GLB), not yet a large
  set of real downloads. glTF skins, morph targets and sparse
  accessors are not read (sparse ones give an error).
- The 3D preview's 3MF reading is tested with hand-made Bambu-style projects
  and with 3MF files written by trimesh, not yet with files saved by Bambu
  Studio itself. The SceneKit view and its shader haven't been seen on a
  device yet.
- The layer view is tested with hand-written Bambu, Orca, Prusa and Cura
  style G-code and with files sliced by PrusaSlicer 2.7, not yet with a
  `.gcode.3mf` from Bambu Studio. Its SceneKit side (RGBA8 vertex colours,
  line primitives and changing `primitiveRange` while shown) hasn't run on a
  device; if a changed range doesn't redraw, the fallback is to rebuild the
  `SCNGeometry` around the same buffers. Times per layer come from move
  lengths and feed rates scaled to the slicer's total, so a single layer's
  time is an estimate.
- The Swift code for Explore hasn't been compiled yet (no Mac here); the iPad
  workflow on GitHub Actions is its first build.
