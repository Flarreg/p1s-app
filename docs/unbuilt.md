# Build status of recent work

Everything through 2a5adb1 (Playground, spool tracker, print cost,
appearance options, wording pass) compiles green on the Mac runner.
Commits after it are Rust fixes from the break-it tests (tested locally)
and small Swift changes, waiting on the next build.

## Speed targets (iPad 10th gen, A14, 4 GB)

Set before measuring. The simulator runs on a much faster Mac, so its
numbers are an optimistic stand-in; the real iPad will be slower.

| What | Target on the iPad | Measured |
|------|--------------------|----------|
| Open a model's 3D view (small models) | p50 under 400 ms, p95 under 800 ms | simulator, old code: p50 199–214 ms, p95 351–433 ms |
| Peak memory opening the large model | under 300 MB | simulator, old code: 104 MB |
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
- In the stress run, about half of the taps waited the full 60 s for the
  app to settle, which means something keeps animating after a model
  closes. Not found yet; it costs battery on the iPad too.
- App icon variants were not made.
