# Build status of recent work

Everything through 22960e4 compiles green on the Mac runner, and the full
UI suite (Library stress, CAD plate, screen tour) passed on it. The .ipa
in the latest release is built from 22960e4.

## Speed targets (iPad 10th gen, A14, 4 GB)

Set before measuring. The simulator runs on a much faster Mac, so its
numbers are an optimistic stand-in; the real iPad will be slower.

| What | Target on the iPad | Measured |
|------|--------------------|----------|
| Open a model's 3D view (small models) | p50 under 400 ms, p95 under 800 ms | simulator, old code: p50 199–214 ms, p95 351–433 ms; new code: p50 641–765 ms, p95 876–1746 ms (misses the target) |
| Open the large model | under 1.5 s | simulator, new code: p50 1.85 s, p95 2.3 s (misses the target) |
| Peak memory opening the large model | under 300 MB | simulator, old code: 104 MB; new code: 156 MB |
| Make a lithophane from a 320 px photo | under 3 s, off the main thread | 1.2 s release on the build machine (x86) |
| Quick image print | under 1 s | 0.19 s release |
| Pitch detection, one minute of audio | under 2 s | 0.35 s release |
| Search 5,000 items with typos | under 100 ms | 66 ms release |
| Simplify a 200,000-point path | under 50 ms | 3 ms release (was 11 s before the fix) |

## Open findings

- Library crash: not reproduced. The stress tests (50 opens per model,
  100 rapid open/close cycles, backgrounding while loading, memory) all
  passed on the old code in the simulator. The app records crash reports
  in Settings › Diagnostics, so a crash on the real iPad can be shared.
- Model open got slower and heavier with the page-sized Library preview
  (round 18). Lighter anti-aliasing on big views didn't change the
  simulator numbers, so the cause is still open: the next suspects are the
  bigger page itself and the 3D view being built before the sheet finishes
  sliding up.
- In the stress run, about half of the taps waited the full 60 s for the
  app to settle, which means something keeps animating after a model
  closes. Not found yet; it costs battery on the iPad too.
- App icon variants were not made.
