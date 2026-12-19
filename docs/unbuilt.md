# Changes not yet compiled or tested

GitHub Actions stopped starting jobs on 2026-12-19 ("recent account payments
have failed or your spending limit needs to be increased"). The last commit
that compiled and passed on the Mac runner is f419838. Everything below was
written and syntax-checked only (tree-sitter Swift parse, 0 errors); none of
it has been through the Swift compiler, the unit tests, the UI tests or a
device.

| Commit  | What changed | Risk until built |
|---------|--------------|------------------|
| f48d31f | Fixes from the independent review: test script arrays, Prefs.bool, test launch arguments, preheat overflow, scrub focus, command states, sidebar shortcut order, crash report dedupe, Open File off the main thread, shader depth bias, 3MF duplicate ids | Low: small edits, but the shader change needs a screenshot |
| 37c6842 | Model detail keeps one preview across rotation (AnyLayout); spline drag adds its start point; arc, chord and slot sizes shown while drawing; automatic sizes follow the auto-constrain switch | Low to medium: AnyLayout with mixed padding |
| 8c990df | History as a sortable Table on full-width iPad, grouped list when narrow | Medium: Table, sort comparators and selection context menu are new here |
| (next)  | Explore: with a search typed, the More sites section says it searches each site for that text | Low |

## Before any new .ipa

1. Build the iPad app (ios.yml) and the Rust CI.
2. Run the UI tests on main and on ui-baseline: library stress (crash repro),
   screen tour, CAD plate with a hole and a fillet.
3. Look at the screenshots for the wide-line shader (edges and sketch lines)
   and the History table.
4. Only then publish the .ipa.

## Still open

- The Library crash has not been reproduced; the stress tests that would
  reproduce or rule it out have never run.
- Wide-line shader: untested on a real GPU.
- Dark mode and layout checks need screenshots from the runner.
