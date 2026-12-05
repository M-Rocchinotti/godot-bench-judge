@tool
extends RefCounted
## Reads finished runs from disk and judges side A against side B.
##
## A run folder holds summary.json (written by BenchRunner) or at least a
## frames.csv in the generic format (first column "ms"). One run gives one
## value, its mean frame time: frames inside a run are not independent
## samples, so the comparison is made between runs, never between frames.

const Stats = preload("res://addons/bench_judge/core/bench_stats.gd")
const Csv = preload("res://addons/bench_judge/core/bench_csv.gd")


static func read_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(path)) != OK or typeof(json.data) != TYPE_DICTIONARY:
		return {}
	return json.data


## The number at the end of a run name ("A-12" -> 12, "run3" -> 3), or -1.
static func run_number(run_name: String) -> int:
	var start: int = run_name.length()
	while start > 0 and run_name[start - 1] >= "0" and run_name[start - 1] <= "9":
		start -= 1
	if start == run_name.length():
		return -1
	return run_name.substr(start).to_int()


## Loads one run folder. Returns {"label", "number", "value", "valid",
## "problems", "windows", "source"}; "number" is the run number from the
## folder name (-1 if it has none), "value" is the mean frame time in ms and
## "source" is "summary", "csv" or "" (nothing usable found).
static func load_run(dir: String, window_s: float = 5.0, budgets: Array = [33.3, 16.7]) -> Dictionary:
	var run := {"label": dir.get_file(), "number": run_number(dir.get_file()), "value": 0.0, "valid": false,
		"problems": [], "windows": {}, "source": ""}
	var summary: Dictionary = read_json(dir.path_join("summary.json"))
	if not summary.is_empty():
		var stats: Dictionary = summary.get("stats", {})
		run["label"] = str(summary.get("label", run["label"]))
		run["value"] = float(stats.get("mean_ms", 0.0))
		run["valid"] = bool(summary.get("valid", false)) and int(stats.get("frames", 0)) >= 2
		run["problems"] = summary.get("problems", [])
		run["windows"] = summary.get("windows", {})
		run["source"] = "summary"
		return run
	var csv: Dictionary = Csv.read_file(dir.path_join("frames.csv"))
	if not str(csv["error"]).is_empty() or not csv["data"].has("ms"):
		run["problems"] = ["no summary.json and no usable frames.csv (%s)" % str(csv["error"])]
		return run
	var ms: PackedFloat64Array = csv["data"]["ms"]
	run["value"] = Stats.mean(ms)
	run["valid"] = ms.size() >= 2
	run["windows"] = Stats.windows_over_budget(ms, window_s, budgets)
	run["source"] = "csv"
	if not run["valid"]:
		run["problems"] = ["fewer than 2 frames"]
	return run


## The run folders of a session folder, by side: folders named "A-<n>" and
## "B-<n>", in run order. Returns {"A": PackedStringArray, "B": PackedStringArray}.
static func session_sides(session_dir: String) -> Dictionary:
	var a_names: Array = []
	var b_names: Array = []
	for sub in DirAccess.get_directories_at(session_dir):
		if sub.begins_with("A-") and sub.substr(2).is_valid_int():
			a_names.append(sub)
		elif sub.begins_with("B-") and sub.substr(2).is_valid_int():
			b_names.append(sub)
	var by_number := func(x: String, y: String) -> bool: return x.substr(2).to_int() < y.substr(2).to_int()
	a_names.sort_custom(by_number)
	b_names.sort_custom(by_number)
	var a := PackedStringArray()
	var b := PackedStringArray()
	for n in a_names:
		a.append(session_dir.path_join(n))
	for n in b_names:
		b.append(session_dir.path_join(n))
	return {"A": a, "B": b}


## All run folders directly inside dir; dir itself if it is a run folder.
static func run_dirs(dir: String) -> PackedStringArray:
	var out := PackedStringArray()
	if FileAccess.file_exists(dir.path_join("summary.json")) or FileAccess.file_exists(dir.path_join("frames.csv")):
		out.append(dir)
		return out
	var subs: Array = Array(DirAccess.get_directories_at(dir))
	# Natural order, so run10 comes after run2.
	subs.sort_custom(func(x: String, y: String) -> bool: return x.naturalnocasecmp_to(y) < 0)
	for sub in subs:
		var path: String = dir.path_join(sub)
		if FileAccess.file_exists(path.path_join("summary.json")) or FileAccess.file_exists(path.path_join("frames.csv")):
			out.append(path)
	return out


## Judges loaded runs. a_runs and b_runs are arrays of load_run() results.
## Runs that are not valid are left out and listed in "excluded".
static func judge_runs(a_runs: Array, b_runs: Array, options: Dictionary = {}) -> Dictionary:
	var a := PackedFloat64Array()
	var b := PackedFloat64Array()
	var a_windows: Array = []
	var b_windows: Array = []
	var excluded: Array = []
	for run in a_runs:
		if run["valid"]:
			a.append(float(run["value"]))
			a_windows.append(run["windows"])
		else:
			excluded.append("A %s: %s" % [run["label"], "; ".join(PackedStringArray(run["problems"]))])
	for run in b_runs:
		if run["valid"]:
			b.append(float(run["value"]))
			b_windows.append(run["windows"])
		else:
			excluded.append("B %s: %s" % [run["label"], "; ".join(PackedStringArray(run["problems"]))])
	var result: Dictionary = Stats.judge(a, b, options)
	var pairing: Dictionary = pair_runs(a_runs, b_runs)
	result["pairs"] = pairing["pairs"]
	result["wins_b"] = pairing["wins_b"]
	result["a_values"] = Array(a)
	result["b_values"] = Array(b)
	result["a_windows"] = Stats.pool_windows(a_windows)
	result["b_windows"] = Stats.pool_windows(b_windows)
	result["excluded"] = excluded
	return result


## Pairs run A-n with run B-n by run number (position in the list + 1 for
## runs without a number) and counts the pairs in which B was faster. A pair
## is skipped when either run is not valid or missing.
## Returns {"pairs": int, "wins_b": int}.
static func pair_runs(a_runs: Array, b_runs: Array) -> Dictionary:
	var a_by_number := {}
	for i in a_runs.size():
		if a_runs[i]["valid"]:
			a_by_number[_number_of(a_runs[i], i)] = float(a_runs[i]["value"])
	var pairs: int = 0
	var wins: int = 0
	for i in b_runs.size():
		var number: int = _number_of(b_runs[i], i)
		if not b_runs[i]["valid"] or not a_by_number.has(number):
			continue
		pairs += 1
		if float(b_runs[i]["value"]) < a_by_number[number]:
			wins += 1
	return {"pairs": pairs, "wins_b": wins}


static func _number_of(run: Dictionary, index: int) -> int:
	var number: int = int(run.get("number", -1))
	return number if number >= 0 else index + 1


## Plain-text report of a judge_runs() result.
static func format_report(result: Dictionary) -> String:
	var lines := PackedStringArray()
	lines.append("Verdict: %s" % result["verdict"])
	lines.append(str(result["reason"]))
	lines.append("")
	lines.append("            A          B")
	lines.append("runs     %6d     %6d" % [result["n_a"], result["n_b"]])
	lines.append("mean ms  %6.2f     %6.2f" % [result["mean_a"], result["mean_b"]])
	lines.append("delta    %+.2f ms (%+.1f %%)" % [result["delta_ms"], result["delta_pct"]])
	lines.append("noise    %.2f ms (sd of A's runs)" % result["noise_ms"])
	lines.append("welch    t = %.3f, df = %.1f, p = %.4f" % [result["t"], result["df"], result["p"]])
	lines.append("pairs    B faster in %d of %d (A-n vs B-n)" % [result["wins_b"], result["pairs"]])
	var aw: Dictionary = result.get("a_windows", {})
	var bw: Dictionary = result.get("b_windows", {})
	var keys: Array = aw.get("over", {}).keys()
	for key in bw.get("over", {}).keys():
		if not (key in keys):
			keys.append(key)
	for key in keys:
		lines.append("windows over %s ms   A %5.1f %%   B %5.1f %%" % [
			key, 100.0 * float(aw.get("over", {}).get(key, 0.0)), 100.0 * float(bw.get("over", {}).get(key, 0.0))])
	if not aw.is_empty() or not bw.is_empty():
		lines.append("worst window ms      A %6.2f   B %6.2f" % [float(aw.get("worst_ms", 0.0)), float(bw.get("worst_ms", 0.0))])
	var excluded: Array = result.get("excluded", [])
	if not excluded.is_empty():
		lines.append("")
		lines.append("Left out (not valid):")
		for e in excluded:
			lines.append("  " + str(e))
	return "\n".join(lines)
