extends SceneTree
## Command-line judge for finished runs.
##
##   godot --headless --path . --script res://addons/bench_judge/cli/judge_cli.gd -- <session dir>
##   godot --headless --path . --script res://addons/bench_judge/cli/judge_cli.gd -- <dir A> <dir B>
##
## A session dir holds run folders A-1, B-1, A-2, ... (as the editor dock
## writes them). Otherwise give one folder of runs per side; a run folder
## holds summary.json or a frames.csv whose first column is "ms".
##
## Options: --min-runs=N (default 4), --alpha=X (default 0.05),
## --json (print the result as JSON), --fail-on-slower (exit 1 if SLOWER).
## Exit codes: 0 verdict printed, 1 SLOWER with --fail-on-slower, 2 usage error.

const Results = preload("res://addons/bench_judge/core/bench_results.gd")
const Spec = preload("res://addons/bench_judge/core/bench_spec.gd")


func _init() -> void:
	quit(_main(OS.get_cmdline_user_args()))


func _main(args: PackedStringArray) -> int:
	var paths := PackedStringArray()
	var options := {}
	var as_json: bool = false
	var fail_on_slower: bool = false
	for arg in args:
		if arg == "--json":
			as_json = true
		elif arg == "--fail-on-slower":
			fail_on_slower = true
		elif arg.begins_with("--min-runs="):
			options["min_runs"] = Spec.find_arg(PackedStringArray([arg]), "--min-runs=").to_int()
		elif arg.begins_with("--alpha="):
			options["alpha"] = Spec.find_arg(PackedStringArray([arg]), "--alpha=").to_float()
		elif arg.begins_with("--"):
			printerr("unknown option " + arg)
			return 2
		else:
			paths.append(arg)
	var a_dirs := PackedStringArray()
	var b_dirs := PackedStringArray()
	if paths.size() == 1:
		var sides: Dictionary = Results.session_sides(paths[0])
		a_dirs = sides["A"]
		b_dirs = sides["B"]
	elif paths.size() == 2:
		a_dirs = Results.run_dirs(paths[0])
		b_dirs = Results.run_dirs(paths[1])
	else:
		printerr("usage: ... --script res://addons/bench_judge/cli/judge_cli.gd -- <session dir> | <dir A> <dir B> [--min-runs=N] [--alpha=X] [--json] [--fail-on-slower]")
		return 2
	if a_dirs.is_empty() or b_dirs.is_empty():
		printerr("no runs found (A: %d, B: %d)" % [a_dirs.size(), b_dirs.size()])
		return 2
	var a_runs: Array = []
	var b_runs: Array = []
	for dir in a_dirs:
		a_runs.append(Results.load_run(dir))
	for dir in b_dirs:
		b_runs.append(Results.load_run(dir))
	var result: Dictionary = Results.judge_runs(a_runs, b_runs, options)
	if as_json:
		print(JSON.stringify(result, "\t"))
	else:
		print(Results.format_report(result))
	if fail_on_slower and result["verdict"] == "SLOWER":
		return 1
	return 0
