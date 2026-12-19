# Build status of recent work

GitHub Actions runs again since the repo went public (2026-12-19).

Compiled green on the Mac runner: everything up to fb047d6 (settings
registry, controls wiring), including the alerts, search, remote control
core and the sidebar gear.

Pushed, build pending at the time of writing:

| Commit  | What changed |
|---------|--------------|
| 39eeabd | Remote control screen |
| 0ef2620 | Device: spaghetti check, camera switches, nozzle setup; flash the light |
| 39329ad | Playground: outline trace, air drawing, motor music |
| bd6604a | Macros, maintenance moves |
| 31851fb | Saved printers |
| a02b063 | Filament helpers |

UI tests (library stress, screen tour, CAD plate) are running on 3744ba5 and
on the ui-baseline branch for the before and after comparison. Newer UI
runs are cancelled on purpose so the Mac runners stay free; the full UI and
break-it suite runs on the final code before the .ipa.
