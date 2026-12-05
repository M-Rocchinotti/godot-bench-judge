# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [0.1.0] - 2026-12-05

### Added

- `BenchRecorder` autoload: records input events per physics frame into a JSON
  route (`--bench-record=<path>`), F7 adds a screenshot mark, F8 stops.
- `BenchRunner` autoload: replays a route deterministically (`--bench-spec=<spec.json>`),
  waits for a ready condition (seconds, N frames over an FPS floor, or a signal),
  skips the warmup, logs every frame (`Time.get_ticks_usec()` deltas) plus
  Performance monitors to `frames.csv`, saves PNGs at route marks and writes
  `summary.json`. Exit codes 0 valid / 3 not valid / 2 bad spec or route /
  4 output not written. The signal ready mode connects as the node enters
  the tree, so a signal emitted in the scene's own `_ready()` is caught.
- Config overrides as JSON: autoload properties (applied before the main
  scene's `_ready()`), root viewport, extra command-line arguments, and the
  project settings that can change at runtime, which are set on their live
  object (root viewport or `Engine`); startup-only engine settings are
  refused, fractions for whole-number properties are refused, every write is
  read back from the live object and restored after the run, and autoloads
  that ran `_ready()` before the runner are reported as warnings.
- Enabling the plugin puts `BenchRunner` and `BenchRecorder` at the top of
  the autoload list.
- `BenchRecorder` options `--bench-vsync=on|off` and `--bench-max-fps=N`; the
  dock records with vsync off and no frame limit, like the runs.
- Statistics in GDScript: mean, sd, percentiles, Welch's t-test with an exact
  p-value, the A/B verdict (FASTER / SLOWER / NEUTRAL / NEED MORE RUNS) and
  "windows over budget" (share of 5 s windows over 33.3 / 16.7 ms).
- Editor dock with a Liquid Glass theme: record a route, run A and B
  alternately N times, show the verdict; "Reduce transparency" switch.
- Command-line judge `cli/judge_cli.gd` with `--json`, `--fail-on-slower` and
  checked `--min-runs` / `--alpha`; A and B runs are paired by run number.
- Demo scene (camera flight over a grid of meshes), a hand-written demo route
  and six example configs.
- Tests: `tests/run_tests.gd` (headless Godot, 386 checks including an
  end-to-end runner test), a Python reference of the statistics with golden
  values, and `tests/check_gd.py`, a static check for GDScript files.
