# Godot Bench Judge

A Godot 4.7 addon that replays a recorded play route for two settings, A and B, several times each, and tells you whether B is really faster, slower, or just noise.

## Features

- **Record a route once, replay it exactly.** Input events are stored per physics frame and injected on the same frames on replay, so every run sees the same camera path and the same screens.
- **Ready condition and warmup.** Measurement starts after the game is ready (a fixed time, N frames in a row above an FPS floor, or a signal such as `world_ready`, even one emitted in the scene's own `_ready()`) plus a warmup you choose, so loading hitches do not end up in the numbers.
- **Per-frame log.** `frames.csv` holds every measured frame: milliseconds from `Time.get_ticks_usec()`, plus draw calls, objects, primitives, process and physics time and video memory from Godot's `Performance` monitors.
- **Screenshots at the same spots.** Marks in the route save a PNG in every run, so you can compare A and B image by image. The frame after a screenshot is left out of the timing.
- **Configs as JSON.** A config overrides properties of autoloads (applied before your main scene runs `_ready()`), the root viewport, the project settings that can change while the game runs (set on the live viewport or `Engine`, not just stored), or adds command-line arguments. Every value is read back from the object that uses it; a fractional number for a whole-number property, a startup-only setting, or a value that does not stick marks the run invalid instead of silently measuring the wrong thing. Everything is restored after the run.
- **A verdict, not a pile of numbers.** Runs alternate A, B, A, B. Each run becomes one number (its mean frame time), and the two sides are compared with Welch's t-test against the run-to-run noise of A. The answer is `FASTER`, `SLOWER`, `NEUTRAL` or `NEED MORE RUNS`, with the reason in one sentence.
- **Windows over budget.** The share of 5-second windows whose average frame time is over 33.3 ms (30 FPS) and 16.7 ms (60 FPS). This catches "smooth most of the time, but one street is slow" better than an average.
- **Editor dock** in a Liquid Glass style (translucent panels, one accent colour, a "Reduce transparency" switch), plus a **command-line judge** for CI.
- **No dependencies.** Plain GDScript, nothing to compile. The Python helpers in `tests/` use only the standard library.

## Requirements

- Godot **4.7** (developed and tested with 4.7.2-stable on Windows). Earlier 4.x versions may work but are not tested.
- For the optional checks in `tests/`: Python 3.10 or newer.

## Installation

Into your own project:

1. Copy `addons/bench_judge/` into your project's `addons/` folder.
2. **Project > Project Settings > Plugins**: enable **Bench Judge**. This adds the `BenchRunner` and `BenchRecorder` autoloads at the top of the autoload list (so the runner's overrides land before any other autoload's `_ready()`) and the dock (top right).
3. Both autoloads do nothing unless the game is started with one of their command-line arguments, so they are safe to leave in a release build. Remove them before export if you prefer.

To try the demo instead, open this repository's `project.godot` in Godot 4.7. The plugin is already enabled and a hand-written demo route is in `bench/routes/demo_route.json` (record your own with **Record route**).

## Configuration

### Configs (A and B)

A config is a JSON object. All keys are optional:

```json
{
  "name": "grid 16",
  "project_settings": {"physics/common/max_physics_steps_per_frame": 4},
  "autoloads": {"DemoSettings": {"grid_size": 16, "shadows": false}},
  "viewport": {"msaa_3d": 0, "scaling_3d_scale": 0.5},
  "cmdline": ["--rendering-method", "mobile"],
  "notes": "free text"
}
```

| Key | What it does |
|---|---|
| `project_settings` | Godot reads most of its own settings only at startup, so changing them later does nothing. An engine setting is accepted only if it has a live counterpart, and the value is set and read back there: MSAA 2D/3D, screen-space AA, TAA, debanding, 3D scaling mode/scale/FSR sharpness, mipmap bias, occlusion culling, mesh LOD threshold, positional shadow atlas size/16 bits (root viewport), `physics/common/max_physics_steps_per_frame` and `physics_jitter_fix` (`Engine`). Any other engine setting is refused ("startup-only setting, use viewport/autoloads/cmdline"). Keys outside the engine's categories (your game's own settings) are stored with `ProjectSettings.set_setting()`; that only helps if your code reads them after `BenchRunner` started. |
| `autoloads` | Sets properties on autoload nodes as soon as they enter the tree, before the main scene's `_ready()`. The easiest way to switch your own features on and off. An autoload listed above `BenchRunner` has already run its `_ready()`; the override still lands, but `summary.json` gets a warning (the plugin puts `BenchRunner` first when you enable it). |
| `viewport` | Sets properties of the root viewport, e.g. `scaling_3d_scale`, `msaa_3d`, `use_occlusion_culling`. |
| `cmdline` | Extra engine arguments, passed before `--` when the dock starts the game. |

Examples are in `bench/configs/`.

### Run spec

The runner reads a spec file given with `--bench-spec=<path>`. The dock writes one per run; you can also write it by hand:

| Key | Default | Meaning |
|---|---|---|
| `route` | (required unless `duration_s`) | Route file (`res://`, `user://` or an absolute path). |
| `out_dir` | `user://bench/last` | Where `frames.csv`, `summary.json` and the PNGs go. |
| `label` | `run` | Name of the run, e.g. `A-1`. |
| `config` | `{}` | A config as above. |
| `ready` | the route's | `none`, `seconds:5`, `frames:30:20` (30 frames in a row above 20 FPS), `signal:/root/Main:world_ready` (caught even when the node emits it in its own `_ready()`); an optional last number is the timeout in seconds (default 60). |
| `warmup_s` | `3.0` | Seconds replayed after ready but not measured. |
| `tail_s` | `0.5` | Seconds measured after the last route frame. |
| `duration_s` | `0` | If > 0, measure this long instead of following the route length. |
| `max_s` | `900` | Hard limit for the whole run. |
| `vsync` / `max_fps` | `false` / `0` | Turn vsync off and leave the frame rate open while measuring. |
| `seed` | `-1` | If >= 0, `seed()` is called with it when the route starts. |
| `screenshots` | `true` | Save a PNG at each mark. |
| `window_s` / `budgets_ms` | `5.0` / `[33.3, 16.7]` | Window length and budgets for "windows over budget". |
| `quit_when_done` | `true` | Quit after writing the results. Exit codes: 0 valid, 3 not valid, 2 bad spec (including a missing or broken route), 4 `frames.csv` or `summary.json` could not be written (takes precedence). |

### Verdict rules

Defaults: at least 4 runs per side, alpha 0.05, trend alpha 0.2.

| Condition | Verdict |
|---|---|
| fewer than 4 valid runs on a side | NEED MORE RUNS |
| p < 0.05 and the difference is at least A's run-to-run noise (sd of A's runs) | FASTER / SLOWER |
| p < 0.05 but the difference is smaller than that noise | NEUTRAL |
| 0.05 <= p < 0.2 | NEED MORE RUNS (a trend, not proven) |
| otherwise | NEUTRAL |

Runs whose `summary.json` says `"valid": false` (ready timed out, a config value did not stick, the run was cut short) are left out and listed.

## Usage

### In the editor

1. **Record**: in the Bench Judge dock, set the route path and a ready condition, press **Record route**. The game starts with vsync off and no frame limit, like the runs; play the path you want to measure. **F7** adds a mark (a screenshot point), **F8** stops and saves (closing the window saves too).
2. **Configs**: put the baseline into **A** and the candidate into **B**.
3. **Run A/B**: choose the runs per side (4 or more) and press **Run A/B**. The dock starts the game once per run, alternating A, B, A, B, and shows progress. Leave the PC alone while it runs.
4. **Read the verdict**. Results land in `user://bench/sessions/<timestamp>/` (`A-1/`, `B-1/`, ... plus `session.json`, `verdict.json`, `report.txt`); **Results folder** opens it.

### From the command line

Record a route (window needed; `--bench-vsync` and `--bench-max-fps` are optional, without them the project's own vsync and frame limit are used):

```sh
godot --path . -- --bench-record=/path/to/route.json --bench-ready=signal:/root/Demo:world_ready --bench-vsync=off --bench-max-fps=0
```

One run (here headless, which only checks the pipeline; see Troubleshooting):

```sh
godot --path . -- --bench-spec=/path/to/A-1/spec.json
```

with a `spec.json` such as

```json
{"route": "res://bench/routes/demo_route.json", "out_dir": "/path/to/session/A-1", "label": "A-1",
 "config": {"name": "grid 24", "autoloads": {"DemoSettings": {"grid_size": 24}}}, "warmup_s": 1.0}
```

Judge a session folder (or two folders, one per side; runs are paired by the number at the end of their folder name, A-3 with B-3):

```sh
godot --headless --path . --script res://addons/bench_judge/cli/judge_cli.gd -- /path/to/session
godot --headless --path . --script res://addons/bench_judge/cli/judge_cli.gd -- runs_a/ runs_b/ --min-runs=6 --json
```

`--min-runs` must be a whole number of at least 2 and `--alpha` a number between 0 and 1; anything else is a usage error (exit 2), so a typo cannot quietly change the verdict rules.

Real output from 4 + 4 headless runs of the demo route (A: grid 24, B: grid 16) with Godot 4.7.2:

```text
Verdict: NEUTRAL
No difference beyond noise (-0.841 ms, p = 0.454).

            A          B
runs          4          4
mean ms    7.94       7.09
delta    -0.84 ms (-10.6 %)
noise    1.94 ms (sd of A's runs)
welch    t = -0.849, df = 3.2, p = 0.4542
pairs    B faster in 2 of 4 (A-n vs B-n)
windows over 16.7 ms   A  12.5 %   B   0.0 %
windows over 33.3 ms   A   0.0 %   B   0.0 %
worst window ms      A  21.73   B   8.33
```

This is the expected answer for headless runs: nothing is rendered, so the frame times say little about the configs, and one slow A run (a 21.7 ms window) shows up as noise rather than as a result. The CSV still shows the configs took effect (2201 vs 1881 objects):

```text
ms,frame,t_s,route_frame,draw_calls,objects,render_objects,primitives,process_ms,physics_ms,video_mem_mb
6.901,153,0.007,60,0,1881,0,0,1.850,0.425,0.000
6.929,154,0.014,61,0,1881,0,0,1.850,0.425,0.000
```

and `summary.json` records what was applied: `"config_applied": ["DemoSettings.grid_size = 16 (was 24)"]`. For real numbers, run with a window (as the dock does).

`frames.csv` is a plain "milliseconds per frame" table: the first column is `ms`, the others are extra data, so other frame-time tools can read it.

### Tests

GDScript tests (statistics against Python golden values, CSV, route files, configs and their live effect, ready conditions including a signal emitted in `_ready()`, run pairing, runner exit codes, and an end-to-end runner test). Two ERROR lines about `user://bench_tests/exit/blocker/out` are expected: that test checks exit code 4 for an output folder that cannot be created.

```sh
godot --headless --path . --script res://tests/run_tests.gd
```

```text
unit tests: 355 checks, 0 failed
tree tests done: 364 checks, 0 failed
all tests: 386 checks, 0 failed
```

Python checks (no Godot needed):

```sh
python -I -m unittest discover -s tests      # or: python -I -m pytest tests
python -I tests/check_gd.py
```

```text
Ran 45 tests in 0.054s
OK
check_gd: 15 GDScript file(s) checked, 0 issue(s)
```

`tests/reference/stats_ref.py` is the same statistic in Python; `python -I tests/reference/stats_ref.py` prints the golden values that `run_tests.gd` checks. `tests/check_gd.py` is a small static check for GDScript (brackets, indentation, missing `:`, `:=` misuse, Godot 3 leftovers, missing `res://` files) for machines without Godot. It does not replace the Godot parser.

## Project structure

```text
addons/bench_judge/
  plugin.cfg, plugin.gd       plugin entry: autoloads + dock
  core/bench_stats.gd         statistics, Welch's t-test, verdict, windows over budget
  core/bench_route.gd         route format, InputEvent <-> JSON
  core/bench_csv.gd           frames.csv writer and reader
  core/bench_config.gd        config parsing, apply with read-back, restore
  core/bench_ready.gd         ready conditions
  core/bench_spec.gd          run spec defaults and checks
  core/bench_results.gd       loading runs, judging a session, the text report
  runtime/bench_recorder.gd   BenchRecorder autoload
  runtime/bench_runner.gd     BenchRunner autoload
  editor/bench_dock.gd        editor dock
  editor/liquid_glass_theme.tres  dock theme
  cli/judge_cli.gd            command-line judge
demo/                         demo scene and DemoSettings autoload
bench/routes/demo_route.json  hand-written demo route
bench/configs/                example configs
tests/                        run_tests.gd, Python reference, check_gd.py
```

## Troubleshooting

- **Headless runs all show the same frame time.** A headless Godot does not render, so its frame times say nothing about rendering cost. Use headless runs only to check that routes, configs and output work; measure with a window.
- **"NEED MORE RUNS" again and again.** The difference is smaller than the noise between equal runs. Add runs to both sides, close other programs, keep the machine plugged in, and do not touch it while it runs. If the verdict stays NEUTRAL with 10+ runs per side, the change does not matter for this route.
- **A run is "not valid".** Open its `summary.json`, `problems` says why: the ready condition timed out (wrong node path or signal, or the game never reached the FPS floor), a config value was refused or read back differently (a startup-only setting: use `viewport`, `autoloads` or `cmdline`; a fraction for a whole-number property), or the run hit `max_s`.
- **A switch shows as applied but changes nothing.** Check `warnings` in `summary.json`: an autoload listed above `BenchRunner` read its values in `_ready()` before the override. Move `BenchRunner` to the top in **Project Settings > Globals > Autoload** (enabling the plugin does this).
- **The replay drifts from what you recorded.** Input arrives on the same physics frames, so movement driven by `_physics_process` follows the route closely. Movement scaled by a varying `_process` delta, wall-clock time, randomness without a fixed `seed`, or threads finishing in a different order can drift. Record and replay with the same frame pacing: runs default to vsync off and no frame limit, the dock records the same way, and from the command line pass `--bench-vsync=off --bench-max-fps=0` to the recorder. Record after the game is ready.
- **Mouse look replays differently.** Routes store window coordinates. Record and replay at the same window size.
- **No screenshots.** Screenshots are skipped in headless mode, and when `screenshots` is `false`.
- **The output contains local paths.** `summary.json` stores the command line of the run. Check it before you share results.

## Version

0.1.0 (see [CHANGELOG.md](CHANGELOG.md)).

## Why this exists

This grew out of weeks of optimizing a large D3D12 renderer behind a translation layer. The most expensive lesson was not about rendering at all: most "wins" were noise. Two runs of the same build differed by more than many changes did, single runs proved nothing, the machine drifted during a session, and a few changes measured faster only because a switch had silently not engaged. The rules that finally made results trustworthy are built into this addon: the same recorded route every time, a ready condition and a warmup, runs alternating A and B, one number per run instead of pooling frames that are not independent, a test against the run-to-run noise, a check that every switch really took effect, and "windows over budget" for the slow stretches an average hides.

## License

MIT, see [LICENSE](LICENSE). Copyright (c) 2026 M-Rocchinotti.
