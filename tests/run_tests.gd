extends SceneTree
## Headless tests for Bench Judge. From the project folder:
##
##     godot --headless --path . --script res://tests/run_tests.gd
##
## Exit code 0 = all checks passed, 1 = at least one failed.
## Expected statistics come from tests/reference/stats_ref.py, a separate
## Python implementation that is itself checked against t-table values.
## The last part runs BenchRunner end to end (config overrides, replay,
## measuring, CSV and summary.json) inside this process.

const Stats = preload("res://addons/bench_judge/core/bench_stats.gd")
const Route = preload("res://addons/bench_judge/core/bench_route.gd")
const Csv = preload("res://addons/bench_judge/core/bench_csv.gd")
const Config = preload("res://addons/bench_judge/core/bench_config.gd")
const Spec = preload("res://addons/bench_judge/core/bench_spec.gd")
const Ready = preload("res://addons/bench_judge/core/bench_ready.gd")
const Results = preload("res://addons/bench_judge/core/bench_results.gd")
const Runner = preload("res://addons/bench_judge/runtime/bench_runner.gd")
const Recorder = preload("res://addons/bench_judge/runtime/bench_recorder.gd")

const TMP_DIR := "user://bench_tests"
const E2E_DEADLINE_S := 30.0

const ALL_SCRIPTS := [
	"res://addons/bench_judge/core/bench_stats.gd",
	"res://addons/bench_judge/core/bench_route.gd",
	"res://addons/bench_judge/core/bench_csv.gd",
	"res://addons/bench_judge/core/bench_config.gd",
	"res://addons/bench_judge/core/bench_spec.gd",
	"res://addons/bench_judge/core/bench_ready.gd",
	"res://addons/bench_judge/core/bench_results.gd",
	"res://addons/bench_judge/runtime/bench_runner.gd",
	"res://addons/bench_judge/runtime/bench_recorder.gd",
	"res://addons/bench_judge/editor/bench_dock.gd",
	"res://addons/bench_judge/plugin.gd",
	"res://addons/bench_judge/cli/judge_cli.gd",
	"res://demo/demo.gd",
	"res://demo/demo_settings.gd",
]

var _checks: int = 0
var _failures: int = 0
var _test_name: String = ""
var _runner: Runner = null
var _e2e_target: Node = null
var _e2e_early: Node = null
var _e2e_started_ms: int = 0
var _done: bool = false


func _init() -> void:
	_remove_dir(TMP_DIR)
	var tests: Array[Callable] = [
		_test_scripts_load,
		_test_descriptive,
		_test_special_functions,
		_test_welch,
		_test_judge_cases,
		_test_windows,
		_test_csv,
		_test_route_events,
		_test_route_file,
		_test_config,
		_test_spec,
		_test_ready,
		_test_results,
		_test_recorder_pacing,
	]
	for test in tests:
		_test_name = str(test.get_method())
		test.call()
	print("unit tests: %d checks, %d failed" % [_checks, _failures])
	# These need the root window inside the tree (node_added, get_tree()),
	# which it is only after _init(), so they start from a timer.
	create_timer(0.1).timeout.connect(_start_tree_tests)
	create_timer(E2E_DEADLINE_S).timeout.connect(_on_deadline)


# --- helpers -----------------------------------------------------------------

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		printerr("FAIL %s: %s" % [_test_name, message])


func _is_number(value: Variant) -> bool:
	return typeof(value) == TYPE_INT or typeof(value) == TYPE_FLOAT


func _eq(actual: Variant, expected: Variant, message: String) -> void:
	var same: bool = false
	if _is_number(actual) and _is_number(expected):
		same = actual == expected
	else:
		same = typeof(actual) == typeof(expected) and actual == expected
	_check(same, "%s: got %s, expected %s" % [message, str(actual), str(expected)])


func _near(actual: float, expected: float, tolerance: float, message: String) -> void:
	_check(absf(actual - expected) <= tolerance, "%s: got %s, expected %s" % [message, String.num(actual, 15), String.num(expected, 15)])


## Relative closeness, for numbers from the Python reference.
func _close(actual: float, expected: float, message: String) -> void:
	_near(actual, expected, maxf(absf(expected) * 1e-8, 1e-12), message)


func _floats(values: Array) -> PackedFloat64Array:
	return PackedFloat64Array(values)


func _write_text(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()


func _remove_dir(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	for file_name in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(file_name))
	for dir_name in DirAccess.get_directories_at(path):
		_remove_dir(path.path_join(dir_name))
	DirAccess.remove_absolute(path)


func _make_script(source: String) -> GDScript:
	var script := GDScript.new()
	script.source_code = source
	script.reload()
	return script


# --- scripts -------------------------------------------------------------------

func _test_scripts_load() -> void:
	for path in ALL_SCRIPTS:
		var script: Script = load(path)
		_check(script != null and script.can_instantiate(), "script compiles: " + path)
	var theme: Theme = load("res://addons/bench_judge/editor/liquid_glass_theme.tres")
	_check(theme != null, "theme loads")
	if theme != null:
		_check(theme.has_stylebox("panel", "BJGlass"), "theme has the BJGlass panel")
		_eq(str(theme.get_type_variation_base("BJAccentButton")), "Button", "accent button variation")


# --- statistics ----------------------------------------------------------------

func _test_descriptive() -> void:
	var a: PackedFloat64Array = _floats([44.1, 45.2, 43.8, 44.9, 45.6, 44.3])
	_near(Stats.mean(a), 44.65, 1e-12, "mean")
	_close(Stats.sd(a), 0.6949820141557637, "sd")
	_eq(Stats.mean(PackedFloat64Array()), 0.0, "mean of nothing")
	_eq(Stats.sd(_floats([5.0])), 0.0, "sd of one value")
	var p: PackedFloat64Array = _floats([10.0, 20.0, 30.0, 40.0, 50.0])
	_near(Stats.percentile(p, 50.0), 30.0, 1e-12, "p50")
	_near(Stats.percentile(p, 95.0), 48.0, 1e-9, "p95")
	_near(Stats.percentile(p, 25.0), 20.0, 1e-12, "p25")
	_near(Stats.percentile(p, 0.0), 10.0, 1e-12, "p0")
	_near(Stats.percentile(p, 100.0), 50.0, 1e-12, "p100")
	var unsorted: PackedFloat64Array = _floats([3.0, 1.0, 2.0])
	_near(Stats.percentile(unsorted, 50.0), 2.0, 1e-12, "median of unsorted input")
	_eq(unsorted[0], 3.0, "percentile leaves its input alone")
	var summary: Dictionary = Stats.summarize(p)
	_eq(summary["frames"], 5, "summary frames")
	_near(summary["fps"], 1000.0 / 30.0, 1e-9, "summary fps")
	_near(summary["p99_ms"], 49.6, 1e-9, "summary p99")
	_near(summary["max_ms"], 50.0, 1e-12, "summary max")
	_near(summary["low1_fps"], 1000.0 / 49.6, 1e-9, "summary 1% low fps")
	_eq(Stats.summarize(PackedFloat64Array())["fps"], 0.0, "summary of nothing")


func _test_special_functions() -> void:
	_close(Stats.log_gamma(0.3), 1.0957979948180756, "log_gamma(0.3)")
	_close(Stats.log_gamma(55.5), 166.32150615984037, "log_gamma(55.5)")
	_near(Stats.log_gamma(1.0), 0.0, 1e-12, "log_gamma(1)")
	_near(Stats.reg_inc_beta(1.0, 1.0, 0.3), 0.3, 1e-12, "I_x(1,1) = x")
	_near(Stats.reg_inc_beta(3.0, 1.0, 0.5), 0.125, 1e-12, "I_x(3,1) = x^3")
	_close(Stats.reg_inc_beta(2.5, 0.5, 0.3), 0.018927124071945616, "I_0.3(2.5, 0.5)")
	_eq(Stats.reg_inc_beta(2.0, 3.0, 0.0), 0.0, "I_0")
	_eq(Stats.reg_inc_beta(2.0, 3.0, 1.0), 1.0, "I_1")
	# two-sided 5 % critical values from a t table
	_near(Stats.t_two_sided_p(12.706205, 1.0), 0.05, 1e-6, "t table df 1")
	_near(Stats.t_two_sided_p(2.776445, 4.0), 0.05, 1e-6, "t table df 4")
	_near(Stats.t_two_sided_p(2.228139, 10.0), 0.05, 1e-6, "t table df 10")
	_near(Stats.t_two_sided_p(3.169273, 10.0), 0.01, 1e-6, "t table df 10, 1 %")
	_close(Stats.t_two_sided_p(1.5, 7.3), 0.17556309280308435, "p for t 1.5, df 7.3")
	_eq(Stats.t_two_sided_p(0.0, 5.0), 1.0, "p for t 0")
	_eq(Stats.t_two_sided_p(INF, 5.0), 0.0, "p for t inf")
	_eq(Stats.t_two_sided_p(2.0, 0.0), 1.0, "p for df 0")


func _test_welch() -> void:
	var w: Dictionary = Stats.welch(_floats([1.0, 2.0, 3.0, 4.0]), _floats([2.0, 3.0, 4.0, 5.0]))
	_near(w["df"], 6.0, 1e-9, "equal n and variance gives df 2n - 2")
	_near(w["t"], 1.0 / sqrt(2.0 * (5.0 / 3.0) / 4.0), 1e-12, "t")
	w = Stats.welch(_floats([5.0, 5.0]), _floats([5.0, 5.0]))
	_eq(w["p"], 1.0, "identical constant runs")
	w = Stats.welch(_floats([5.0, 5.0]), _floats([4.0, 4.0]))
	_eq(w["p"], 0.0, "different constant runs")
	_check(is_inf(w["t"]) and w["t"] < 0.0, "t is -inf when B is lower without spread")
	_eq(Stats.welch(_floats([1.0]), _floats([2.0, 3.0]))["p"], 1.0, "one run gives no test")


func _test_judge_cases() -> void:
	# name: [A, B, verdict, delta, noise, t, df, p, wins, pairs] from stats_ref.py
	var cases := {
		"faster": [[44.1, 45.2, 43.8, 44.9, 45.6, 44.3], [42.0, 42.9, 41.7, 42.5, 43.1, 42.2], "FASTER",
			-2.25, 0.6949820141557637, -6.276693967331291, 9.398781910806255, 0.00012025089417324235, 6, 6],
		"neutral": [[44.1, 45.2, 43.8, 44.9], [44.0, 45.0, 44.2, 45.1], "NEUTRAL",
			0.07500000000000284, 0.6582805886043847, 0.17407765595570426, 5.836773755578479, 0.8676846204958569, 2, 4],
		"few": [[44.1, 45.2, 43.8], [42.0, 42.9, 41.7], "NEED MORE RUNS",
			-2.1666666666666714, 0.7371114795832018, -3.8844929803367854, 3.894878036663513, 0.0186898550527006, 3, 3],
		"trend": [[10.0, 12.0, 11.0, 13.0], [9.5, 10.5, 10.0, 11.0], "NEED MORE RUNS",
			-1.25, 1.2909944487358056, -1.7320508075688772, 4.411764705882353, 0.1515805048453037, 4, 4],
		"below_noise": [[10.0, 12.2, 10.0, 12.2, 10.0, 12.2, 10.0, 12.2, 10.0, 12.2, 10.0, 12.2],
			[9.0, 11.2, 9.0, 11.2, 9.0, 11.2, 9.0, 11.2, 9.0, 11.2, 9.0, 11.2], "NEUTRAL",
			-1.0, 1.1489125293076055, -2.132007163556105, 22.000000000000004, 0.04441793488722326, 12, 12],
		"slower": [[20.0, 20.4, 19.8, 20.2], [22.1, 22.6, 21.9, 22.3], "SLOWER",
			2.125, 0.2581988897471602, 10.766108438479097, 5.877472127290034, 4.348695015668147e-05, 0, 4],
	}
	for case_name in cases:
		var c: Array = cases[case_name]
		var r: Dictionary = Stats.judge(_floats(c[0]), _floats(c[1]))
		_eq(r["verdict"], c[2], case_name + " verdict")
		_near(r["delta_ms"], c[3], 1e-9, case_name + " delta")
		_close(r["noise_ms"], c[4], case_name + " noise")
		_close(r["t"], c[5], case_name + " t")
		_close(r["df"], c[6], case_name + " df")
		_close(r["p"], c[7], case_name + " p")
		_eq(r["wins_b"], c[8], case_name + " wins")
		_eq(r["pairs"], c[9], case_name + " pairs")
		_check(not str(r["reason"]).is_empty(), case_name + " has a reason")
	var few: Array = cases["few"]
	_eq(Stats.judge(_floats(few[0]), _floats(few[1]), {"min_runs": 3})["verdict"], "FASTER", "min_runs option")
	_eq(Stats.judge(_floats([20.0, 20.0, 20.0, 20.0]), _floats([20.0, 20.0, 20.0, 20.0]))["verdict"], "NEUTRAL", "identical runs")
	var pct: Dictionary = Stats.judge(_floats([40.0, 40.0, 40.0, 40.0]), _floats([30.0, 30.0, 30.0, 30.0]))
	_near(pct["delta_pct"], -25.0, 1e-12, "delta percent")
	_eq(pct["verdict"], "FASTER", "constant runs, clear difference")


func _test_windows() -> void:
	var frames := PackedFloat64Array()
	for _i in 400:
		frames.append(16.0)
	for _i in 300:
		frames.append(40.0)
	for _i in 10:
		frames.append(20.0)
	var r: Dictionary = Stats.windows_over_budget(frames)
	_eq(r["windows"], 3, "full windows")
	_eq(r["over_count"]["33.3"], 1, "windows over 33.3")
	_eq(r["over_count"]["16.7"], 2, "windows over 16.7")
	_near(r["over"]["33.3"], 1.0 / 3.0, 1e-12, "share over 33.3")
	_near(r["worst_ms"], 40.0, 1e-12, "worst window")
	var partial: Dictionary = Stats.windows_over_budget(_floats([50.0, 50.0, 50.0]))
	_eq(partial["windows"], 1, "a lone partial window counts")
	_eq(partial["over"]["33.3"], 1.0, "partial window over budget")
	var empty: Dictionary = Stats.windows_over_budget(PackedFloat64Array())
	_eq(empty["windows"], 0, "no frames, no windows")
	_eq(empty["over"]["16.7"], 0.0, "no frames, share 0")
	var hitch := PackedFloat64Array()
	for _i in 310:
		hitch.append(16.0)
	hitch.append(100.0)
	_eq(Stats.windows_over_budget(hitch)["over"]["33.3"], 0.0, "one hitch does not fail a 5 s window")
	var custom: Dictionary = Stats.windows_over_budget(frames, 1.0, [20.0])
	_check(custom["over"].has("20.0"), "custom budget key")
	var pooled: Dictionary = Stats.pool_windows([r, partial])
	_eq(pooled["windows"], 4, "pooled windows")
	_eq(pooled["over_count"]["33.3"], 2, "pooled over 33.3")
	_near(pooled["over"]["33.3"], 0.5, 1e-12, "pooled share")
	_near(pooled["worst_ms"], 50.0, 1e-12, "pooled worst")


# --- CSV -------------------------------------------------------------------------

func _test_csv() -> void:
	var columns := PackedStringArray(["ms", "frame", "draw_calls"])
	var data := {
		"ms": _floats([16.6667, 33.3]),
		"frame": PackedInt64Array([1, 2]),
		"draw_calls": PackedInt64Array([840, 845]),
	}
	var text: String = Csv.to_text(columns, data)
	_eq(text, "ms,frame,draw_calls\n16.667,1,840\n33.300,2,845\n", "CSV text")
	_eq(Csv.to_text(PackedStringArray(["ms"]), {"ms": _floats([1.26])}, 1), "ms\n1.3\n", "decimals")
	var parsed: Dictionary = Csv.parse_text(text)
	_eq(parsed["error"], "", "parse error")
	_eq(parsed["rows"], 2, "parsed rows")
	_check(parsed["columns"] == columns, "parsed columns")
	_near(parsed["data"]["ms"][0], 16.667, 1e-12, "parsed ms")
	_near(parsed["data"]["draw_calls"][1], 845.0, 1e-12, "parsed int column")
	var crlf: Dictionary = Csv.parse_text("ms,x\r\n1,2\r\n\r\n3,4\r\n")
	_eq(crlf["rows"], 2, "CRLF and blank lines")
	_near(crlf["data"]["x"][1], 4.0, 1e-12, "CRLF value")
	_check(str(Csv.parse_text("ms,x\n1,abc\n")["error"]).contains("not a number"), "bad number")
	_check(str(Csv.parse_text("ms,x\n1\n")["error"]).contains("cells"), "short row")
	_check(not str(Csv.parse_text("")["error"]).is_empty(), "empty CSV")
	_eq(Csv.check_columns(columns, data), "", "valid columns")
	_check(not Csv.check_columns(PackedStringArray(["frame", "ms"]), data).is_empty(), "ms must come first")
	_check(not Csv.check_columns(PackedStringArray(["ms", "ms"]), data).is_empty(), "duplicate column")
	_check(not Csv.check_columns(PackedStringArray(["ms", "nope"]), data).is_empty(), "column without data")
	_check(not Csv.check_columns(PackedStringArray(["ms", "a,b"]), {"ms": _floats([1.0]), "a,b": _floats([1.0])}).is_empty(), "comma in name")
	_check(not Csv.check_columns(PackedStringArray(["ms"]), {"ms": [1.0]}).is_empty(), "plain Array is refused")
	var uneven: String = Csv.to_text(PackedStringArray(["ms", "frame"]), {"ms": _floats([1.0, 2.0, 3.0]), "frame": PackedInt64Array([1, 2])})
	_eq(uneven, "ms,frame\n1.000,1\n2.000,2\n", "shortest column ends the table")
	var path: String = TMP_DIR.path_join("csv/frames.csv")
	_eq(Csv.write_file(path, columns, data), OK, "write_file")
	var read: Dictionary = Csv.read_file(path)
	_eq(read["rows"], 2, "read_file rows")
	_check(not str(Csv.read_file(TMP_DIR.path_join("missing.csv"))["error"]).is_empty(), "missing file")


# --- route ------------------------------------------------------------------------

func _test_route_events() -> void:
	var key := InputEventKey.new()
	key.keycode = KEY_W
	key.physical_keycode = KEY_W
	key.pressed = true
	key.shift_pressed = true
	var key_data: Dictionary = Route.event_to_dict(key)
	_eq(key_data["class"], "InputEventKey", "key class")
	_eq(key_data["keycode"], KEY_W, "keycode stored")
	var key_back := Route.dict_to_event(key_data) as InputEventKey
	_check(key_back != null, "key rebuilt")
	if key_back != null:
		_eq(key_back.keycode, KEY_W, "keycode")
		_eq(key_back.physical_keycode, KEY_W, "physical keycode")
		_check(key_back.pressed and key_back.shift_pressed and not key_back.echo, "key flags")

	var motion := InputEventMouseMotion.new()
	motion.position = Vector2(100.0, 50.0)
	motion.relative = Vector2(3.5, -2.0)
	motion.button_mask = MOUSE_BUTTON_MASK_RIGHT
	# Through JSON, as in a route file: numbers come back as floats.
	var motion_json: Variant = JSON.parse_string(JSON.stringify(Route.event_to_dict(motion)))
	var motion_back := Route.dict_to_event(motion_json) as InputEventMouseMotion
	_check(motion_back != null, "mouse motion rebuilt from JSON")
	if motion_back != null:
		_eq(motion_back.relative, Vector2(3.5, -2.0), "relative")
		_eq(motion_back.position, Vector2(100.0, 50.0), "position")
		_eq(int(motion_back.button_mask), int(MOUSE_BUTTON_MASK_RIGHT), "button mask")

	var button := InputEventMouseButton.new()
	button.button_index = MOUSE_BUTTON_RIGHT
	button.pressed = true
	button.double_click = true
	var button_back := Route.dict_to_event(JSON.parse_string(JSON.stringify(Route.event_to_dict(button)))) as InputEventMouseButton
	_check(button_back != null and button_back.button_index == MOUSE_BUTTON_RIGHT and button_back.double_click, "mouse button")

	var axis := InputEventJoypadMotion.new()
	axis.device = 1
	axis.axis = JOY_AXIS_LEFT_X
	axis.axis_value = -0.5
	var axis_back := Route.dict_to_event(Route.event_to_dict(axis)) as InputEventJoypadMotion
	_check(axis_back != null and axis_back.device == 1 and axis_back.axis == JOY_AXIS_LEFT_X, "joypad axis")
	if axis_back != null:
		_near(axis_back.axis_value, -0.5, 1e-6, "axis value")

	var pad := InputEventJoypadButton.new()
	pad.button_index = JOY_BUTTON_A
	pad.pressed = true
	var pad_back := Route.dict_to_event(Route.event_to_dict(pad)) as InputEventJoypadButton
	_check(pad_back != null and pad_back.button_index == JOY_BUTTON_A and pad_back.pressed, "joypad button")

	var action := InputEventAction.new()
	action.action = &"jump"
	action.pressed = true
	action.strength = 0.75
	var action_back := Route.dict_to_event(Route.event_to_dict(action)) as InputEventAction
	_check(action_back != null and action_back.action == &"jump", "action name")
	if action_back != null:
		_near(action_back.strength, 0.75, 1e-6, "action strength")

	_eq(Route.event_to_dict(InputEventMagnifyGesture.new()), {}, "unsupported event class")
	_eq(Route.event_to_dict(null), {}, "null event")
	_check(Route.dict_to_event({"class": "Node"}) == null, "classes outside the list are refused")
	_check(Route.dict_to_event({}) == null, "empty dictionary")


func _test_route_file() -> void:
	var key := InputEventKey.new()
	key.physical_keycode = KEY_W
	key.pressed = true
	var motion := InputEventMouseMotion.new()
	motion.relative = Vector2(1.0, 0.0)
	var route := Route.new()
	route.ready = {"mode": "frames", "frames": 10, "fps_floor": 30.0}
	_check(route.add_event(0, key), "add key")
	_check(route.add_event(10, motion), "add motion")
	_check(not route.add_event(-1, key), "negative frame refused")
	_check(not route.add_event(3, InputEventMagnifyGesture.new()), "unsupported event refused")
	route.add_mark(5, "here")
	_eq(route.length_frames, 10, "length follows the last event")

	var loaded := Route.new()
	_eq(loaded.load_json(route.to_json()), "", "round trip loads")
	_eq(loaded.events.size(), 2, "events kept")
	_eq(loaded.marks.size(), 1, "marks kept")
	_eq(loaded.marks[0]["name"], "here", "mark name")
	_eq(loaded.marks[0]["frame"], 5, "mark frame is an int again")
	_eq(loaded.length_frames, 10, "length kept")
	_eq(loaded.ready["mode"], "frames", "ready kept")
	_eq(loaded.physics_ticks_per_second, route.physics_ticks_per_second, "tick rate kept")
	var built: Array = loaded.build_events()
	_eq(built.size(), 2, "events rebuilt")
	_eq(built[0][0], 0, "first event frame")
	_check(built[1][1] is InputEventMouseMotion, "second event class")

	# Out of order input: sorted by frame, ties keep their file order.
	var data := {
		"format": "bench-judge-route", "version": 1, "physics_ticks_per_second": 60, "length_frames": 2,
		"events": [
			{"frame": 5, "event": {"class": "InputEventKey", "keycode": KEY_A}},
			{"frame": 1, "event": {"class": "InputEventKey", "keycode": KEY_B}},
			{"frame": 5, "event": {"class": "InputEventKey", "keycode": KEY_C}},
			{"frame": 1, "event": {"class": "InputEventKey", "keycode": KEY_D}},
			{"frame": 2, "event": {"class": "Node"}},
			{"frame": 3},
		],
		"marks": [{"frame": 9, "name": "late"}, {"frame": 4, "name": "early"}],
	}
	var sorted_route := Route.new()
	_eq(sorted_route.load_dict(data), "", "unsorted route loads")
	var order: Array = []
	for item in sorted_route.events:
		order.append(int(item["event"]["keycode"]))
	_eq(order, [KEY_B, KEY_D, KEY_A, KEY_C], "stable sort by frame")
	_eq(sorted_route.meta.get("skipped_events", 0), 2, "bad events skipped and counted")
	_eq(sorted_route.marks[0]["name"], "early", "marks sorted")
	_eq(sorted_route.length_frames, 9, "length covers the last mark")

	_check(not Route.new().load_dict({"format": "something-else"}).is_empty(), "wrong format refused")
	_check(not Route.new().load_dict({"format": "bench-judge-route", "version": 99}).is_empty(), "newer version refused")
	_check(not Route.new().load_dict({"format": "bench-judge-route", "events": {}}).is_empty(), "events must be an array")
	_check(not Route.new().load_json("{not json").is_empty(), "bad JSON refused")

	var path: String = TMP_DIR.path_join("routes/test_route.json")
	_eq(route.save_file(path), OK, "save_file")
	var from_file := Route.new()
	_eq(from_file.load_file(path), "", "load_file")
	_eq(from_file.events.size(), 2, "events from file")
	_check(not Route.new().load_file(TMP_DIR.path_join("none.json")).is_empty(), "missing file")
	var demo := Route.new()
	_eq(demo.load_file("res://bench/routes/demo_route.json"), "", "the demo route loads")
	_eq(demo.build_events().size(), demo.events.size(), "every demo event rebuilds")


# --- config ------------------------------------------------------------------------

func _test_config() -> void:
	_eq(Config.validate({}).size(), 0, "empty config is valid")
	var full := {
		"name": "B", "notes": "x",
		"project_settings": {"a/b": 1},
		"autoloads": {"X": {"y": 2}},
		"viewport": {"msaa_3d": 0},
		"cmdline": ["--rendering-method", "mobile"],
	}
	_eq(Config.validate(full).size(), 0, "full config is valid")
	_check(Config.validate({"bogus": 1}).size() > 0, "unknown key")
	_check(Config.validate({"autoloads": {"X": 5}}).size() > 0, "autoload props must be an object")
	_check(Config.validate({"project_settings": []}).size() > 0, "section must be an object")
	_check(Config.validate({"cmdline": ["--", "x"]}).size() > 0, "cmdline must not end engine args")
	_check(Config.validate({"cmdline": ["--bench-spec=x"]}).size() > 0, "cmdline must not hold bench args")
	_check(Config.validate({"cmdline": [1]}).size() > 0, "cmdline strings only")
	_eq(Config.cmdline_args(full), PackedStringArray(["--rendering-method", "mobile"]), "cmdline args")
	_eq(Config.config_name(full, "fallback"), "B", "config name")
	_eq(Config.config_name({}, "fallback"), "fallback", "fallback name")

	_eq(Config.parse_text("  ")["error"], "", "empty text means no overrides")
	_check(not str(Config.parse_text("{bad")["error"]).is_empty(), "bad JSON")
	_check(not str(Config.parse_text("[1, 2]")["error"]).is_empty(), "JSON must be an object")
	_check(not str(Config.parse_text("{\"bogus\": 1}")["error"]).is_empty(), "parse_text validates")
	var example_count: int = 0
	for file_name in DirAccess.get_files_at("res://bench/configs"):
		if file_name.ends_with(".json"):
			example_count += 1
			var example: Dictionary = Config.parse_text(FileAccess.get_file_as_string("res://bench/configs/" + file_name))
			_eq(example["error"], "", "example config " + file_name)
	_check(example_count >= 6, "example configs found")

	var as_int: Variant = Config.coerce(2.0, 5)
	_eq(typeof(as_int), TYPE_INT, "float to int")
	_eq(as_int, 2, "float to int value")
	_eq(typeof(Config.coerce(3, 1.5)), TYPE_FLOAT, "int to float")
	_eq(Config.coerce(1.0, false), true, "number to bool")
	_eq(Config.coerce(true, false), true, "bool stays bool")
	_eq(Config.coerce([1, 2], Vector2()), Vector2(1, 2), "array to Vector2")
	_eq(Config.coerce([1, 2], Vector2i()), Vector2i(1, 2), "array to Vector2i")
	_eq(Config.coerce([1, 2, 3], Vector3()), Vector3(1, 2, 3), "array to Vector3")
	_eq(Config.coerce("#ff0000", Color()), Color(1, 0, 0), "string to Color")
	_eq(Config.coerce([0, 1, 0], Color()), Color(0, 1, 0), "array to Color")
	_eq(Config.coerce(7, "x"), "7", "number to String")
	_eq(Config.coerce("x", 5), "x", "impossible conversion is left alone")

	_eq(Config.value_problem(2.0, 5), "", "a whole float is fine for an int")
	_check(Config.value_problem(1.7, 5).contains("whole number"), "a fraction is refused for an int")
	_eq(Config.value_problem(1.7, 0.5), "", "a fraction is fine for a float")
	_check(Config.is_engine_setting("rendering/renderer/rendering_method"), "engine category")
	_check(not Config.is_engine_setting("my_game/graphics/shadows"), "the game's own category")
	var startup_only: PackedStringArray = Config.validate({"project_settings": {"rendering/renderer/rendering_method": "mobile"}})
	_eq(startup_only.size(), 1, "startup-only engine setting refused by validate")
	_check(startup_only[0].contains("startup-only"), "refusal says why: " + str(startup_only))
	_eq(Config.validate({"project_settings": {"rendering/anti_aliasing/quality/msaa_3d": 2}}).size(), 0,
		"engine setting with a live target passes validate")

	var target := Node.new()
	target.set_script(_make_script("extends Node\nvar speed: int = 3\nvar label: String = \"a\"\nvar factor: float = 1.0\n"))
	target.name = "BenchTestAutoload"
	root.add_child(target)
	# Project settings must change the live objects, not just ProjectSettings:
	# the engine reads these settings only at start-up.
	var msaa_before: int = root.msaa_3d
	var steps_before: int = Engine.max_physics_steps_per_frame
	var custom := "bench_judge_test/custom/level"
	ProjectSettings.set_setting(custom, 1)
	var config := {
		"autoloads": {"BenchTestAutoload": {"speed": 7.0, "label": "b", "factor": 2}},
		"project_settings": {
			"rendering/anti_aliasing/quality/msaa_3d": 2,
			"physics/common/max_physics_steps_per_frame": 3,
			custom: 4,
		},
	}
	var result: Dictionary = Config.apply(config, root)
	_eq(result["errors"].size(), 0, "apply errors " + str(result["errors"]))
	_eq(result["applied"].size(), 6, "six overrides applied")
	_eq(typeof(target.get("speed")), TYPE_INT, "int property stays int")
	_eq(target.get("speed"), 7, "autoload int property")
	_eq(target.get("label"), "b", "autoload String property")
	_near(target.get("factor"), 2.0, 1e-12, "autoload float property")
	_eq(root.msaa_3d, Viewport.MSAA_4X, "msaa_3d setting reached the root viewport")
	_eq(Engine.max_physics_steps_per_frame, 3, "physics steps setting reached Engine")
	_eq(ProjectSettings.get_setting(custom), 4, "the game's own setting is stored")
	_check(str(result["applied"]).contains("(viewport.msaa_3d)"), "applied names the live target")
	Config.restore(result["restore"])
	_eq(target.get("speed"), 3, "restore autoload")
	_eq(root.msaa_3d, msaa_before, "restore viewport msaa")
	_eq(Engine.max_physics_steps_per_frame, steps_before, "restore physics steps")
	_eq(ProjectSettings.get_setting(custom), 1, "restore the game's own setting")
	ProjectSettings.clear(custom)

	var fraction: Dictionary = Config.apply({"viewport": {"msaa_3d": 1.7}}, root)
	_eq(fraction["applied"].size(), 0, "a fractional int is not applied")
	_check(str(fraction["errors"]).contains("whole number"), "a fractional int is an error: " + str(fraction["errors"]))
	_eq(root.msaa_3d, msaa_before, "a fractional int leaves the viewport alone")
	var ticks_before: int = Engine.physics_ticks_per_second
	var startup: Dictionary = Config.apply({"project_settings": {"physics/common/physics_ticks_per_second": 30}}, root)
	_check(str(startup["errors"]).contains("startup-only"), "startup-only setting refused by apply")
	_eq(Engine.physics_ticks_per_second, ticks_before, "refused setting changes nothing")
	_check(Config.apply({"autoloads": {"NoSuchAutoload": {"x": 1}}}, root)["errors"].size() == 1, "missing autoload")
	_check(Config.apply({"autoloads": {"BenchTestAutoload": {"nope": 1}}}, root)["errors"].size() == 1, "missing property")
	_check(Config.apply({"project_settings": {"no/such/setting": 1}}, root)["errors"].size() == 1, "missing setting")
	_check(Config.apply({"bogus": 1}, root)["errors"].size() == 1, "invalid config is not applied")
	root.remove_child(target)
	target.free()


# --- spec and ready -----------------------------------------------------------------

func _test_spec() -> void:
	var ok: Dictionary = Spec.normalize({"route": "res://r.json"})
	_eq(ok["errors"].size(), 0, "minimal spec " + str(ok["errors"]))
	_eq(ok["spec"]["warmup_s"], 3.0, "default warmup")
	_eq(ok["spec"]["budgets_ms"], [33.3, 16.7], "default budgets")
	_check(ok["spec"]["ready"] == null, "ready defaults to the route's")
	_eq(Spec.DEFAULTS["route"], "", "defaults are not changed by normalize")
	_check(Spec.normalize({})["errors"].size() > 0, "route or duration needed")
	_eq(Spec.normalize({"duration_s": 10})["errors"].size(), 0, "duration only")
	_eq(typeof(Spec.normalize({"route": "a", "max_fps": 60.0})["spec"]["max_fps"]), TYPE_INT, "int option")
	_check(Spec.normalize({"route": "a", "warmup_s": "x"})["errors"].size() > 0, "number check")
	_check(Spec.normalize({"route": "a", "warmup_s": -1})["errors"].size() > 0, "negative number")
	_check(Spec.normalize({"route": "a", "bogus": 1})["errors"].size() > 0, "unknown key")
	_check(Spec.normalize({"route": "a", "vsync": 1})["errors"].size() > 0, "bool check")
	_check(Spec.normalize({"route": "a", "budgets_ms": [50, -1]})["errors"].size() > 0, "budgets check")
	_check(Spec.normalize({"route": "a", "config": {"bogus": 1}})["errors"].size() > 0, "config checked")
	_check(Spec.normalize({"route": "a", "ready": "nope"})["errors"].size() > 0, "ready checked")
	var with_ready: Dictionary = Spec.normalize({"route": "a", "ready": "frames:10:30"})
	_eq(with_ready["spec"]["ready"]["frames"], 10, "ready string parsed")
	var args := PackedStringArray(["--x=1", "--bench-spec=a/b.json"])
	_eq(Spec.find_arg(args, "--bench-spec="), "a/b.json", "find_arg")
	_eq(Spec.find_arg(args, "--bench-record="), "", "find_arg missing")
	var path: String = TMP_DIR.path_join("spec/spec.json")
	_eq(Spec.save_file(path, {"route": "res://x.json", "label": "A-1"}), OK, "save spec")
	var loaded: Dictionary = Spec.load_file(path)
	_eq(loaded["errors"].size(), 0, "load spec")
	_eq(loaded["spec"]["label"], "A-1", "spec label")
	_check(Spec.load_file(TMP_DIR.path_join("nope.json"))["errors"].size() > 0, "missing spec")


func _test_ready() -> void:
	_eq(Ready.parse("none")["ready"], {"mode": "none"}, "none")
	var frames: Dictionary = Ready.parse("frames")["ready"]
	_eq(frames["frames"], 30, "frames default count")
	_eq(frames["fps_floor"], 20.0, "frames default floor")
	var full: Dictionary = Ready.parse("frames:10:30:5")["ready"]
	_eq([full["frames"], full["fps_floor"], full["timeout_s"]], [10, 30.0, 5.0], "frames with all numbers")
	_eq(Ready.parse("seconds:2")["ready"]["seconds"], 2.0, "seconds")
	var sig: Dictionary = Ready.parse("signal:/root/Demo:world_ready:9")["ready"]
	_eq([sig["node"], sig["signal"], sig["timeout_s"]], ["/root/Demo", "world_ready", 9.0], "signal")
	for bad in ["bogus", "signal:/root/x", "frames:abc", "seconds"]:
		_check(not str(Ready.parse(bad)["error"]).is_empty(), "refused: " + bad)
	_eq(Ready.parse({"mode": "frames"})["error"], "", "dictionary form")
	_check(not str(Ready.parse({"mode": "x"})["error"]).is_empty(), "unknown mode in a dictionary")
	_check(not str(Ready.parse({"mode": "signal"})["error"]).is_empty(), "signal needs node and signal")
	_check(not str(Ready.parse(5)["error"]).is_empty(), "wrong type")

	var r := Ready.new({"mode": "frames", "frames": 3, "fps_floor": 50.0, "timeout_s": 10.0})
	_eq(r.update(30.0), Ready.State.WAITING, "slow frame")
	_eq(r.update(10.0), Ready.State.WAITING, "fast 1")
	_eq(r.update(10.0), Ready.State.WAITING, "fast 2")
	_eq(r.update(25.0), Ready.State.WAITING, "slow frame resets")
	_eq(r.update(10.0), Ready.State.WAITING, "fast 1 again")
	_eq(r.update(10.0), Ready.State.WAITING, "fast 2 again")
	_eq(r.update(10.0), Ready.State.READY, "three fast frames in a row")
	_eq(r.update(500.0), Ready.State.READY, "ready stays ready")

	var t := Ready.new({"mode": "frames", "frames": 100, "fps_floor": 50.0, "timeout_s": 0.05})
	_eq(t.update(30.0), Ready.State.WAITING, "before timeout")
	_eq(t.update(30.0), Ready.State.TIMEOUT, "timeout")
	_check(not t.problem.is_empty(), "timeout explains itself")
	_eq(Ready.new({"mode": "none"}).update(0.0), Ready.State.READY, "none is ready at once")
	var s := Ready.new({"mode": "seconds", "seconds": 0.05})
	_eq(s.update(30.0), Ready.State.WAITING, "seconds waiting")
	_eq(s.update(30.0), Ready.State.READY, "seconds ready")

	var emitter := Node.new()
	emitter.set_script(_make_script("extends Node\nsignal done(value: int)\nsignal plain\n"))
	emitter.name = "BenchReadyTest"
	root.add_child(emitter)
	var w := Ready.new({"mode": "signal", "node": "/root/BenchReadyTest", "signal": "done", "timeout_s": 0.0})
	_eq(w.update(16.0, self), Ready.State.WAITING, "signal not yet emitted")
	emitter.emit_signal("done", 5)
	_eq(w.update(16.0, self), Ready.State.READY, "signal with an argument")
	var p := Ready.new({"mode": "signal", "node": "/root/BenchReadyTest", "signal": "plain", "timeout_s": 0.0})
	_eq(p.update(16.0, self), Ready.State.WAITING, "plain signal not yet emitted")
	_check(emitter.is_connected("plain", p._on_signal), "plain signal connected without unbind")
	emitter.emit_signal("plain")
	_eq(p.update(16.0, self), Ready.State.READY, "signal without arguments")
	var missing := Ready.new({"mode": "signal", "node": "/root/BenchReadyTest", "signal": "nope"})
	_eq(missing.update(16.0, self), Ready.State.TIMEOUT, "unknown signal fails at once")
	root.remove_child(emitter)
	emitter.free()



# --- results -----------------------------------------------------------------------

func _write_summary(dir: String, label: String, mean_ms: float, valid: bool) -> void:
	var frames := PackedFloat64Array()
	for _i in 400:
		frames.append(mean_ms)
	var summary := {
		"label": label, "valid": valid, "problems": [] if valid else ["ready: timed out"],
		"stats": Stats.summarize(frames), "windows": Stats.windows_over_budget(frames),
	}
	_write_text(dir.path_join("summary.json"), JSON.stringify(summary))


func _test_results() -> void:
	var session: String = TMP_DIR.path_join("session")
	var a_values := [44.1, 45.2, 43.8, 44.9]
	var b_values := [42.0, 42.9, 41.7, 42.5]
	for i in 4:
		_write_summary(session.path_join("A-%d" % (i + 1)), "A-%d" % (i + 1), a_values[i], true)
		_write_summary(session.path_join("B-%d" % (i + 1)), "B-%d" % (i + 1), b_values[i], true)
	_write_summary(session.path_join("A-10"), "A-10", 99.0, false)
	DirAccess.make_dir_recursive_absolute(session.path_join("notes"))
	DirAccess.make_dir_recursive_absolute(session.path_join("A-x"))
	var sides: Dictionary = Results.session_sides(session)
	_eq(sides["A"].size(), 5, "A run folders")
	_eq(sides["B"].size(), 4, "B run folders")
	_check(sides["A"][4].ends_with("A-10"), "run folders in numeric order")
	var a_runs: Array = []
	var b_runs: Array = []
	for dir in sides["A"]:
		a_runs.append(Results.load_run(dir))
	for dir in sides["B"]:
		b_runs.append(Results.load_run(dir))
	_eq(a_runs[0]["source"], "summary", "summary source")
	_near(a_runs[0]["value"], 44.1, 1e-9, "run value is the mean")
	var result: Dictionary = Results.judge_runs(a_runs, b_runs)
	_eq(result["n_a"], 4, "invalid run left out")
	_eq(result["excluded"].size(), 1, "invalid run listed")
	_eq(result["verdict"], "FASTER", "session verdict")
	_close(result["p"], 0.0021734878638957843, "session p")
	_eq(result["a_windows"]["windows"], 12, "pooled windows: 3 full 5 s windows per run")
	_check(Results.format_report(result).begins_with("Verdict: FASTER"), "report")

	var csv_run: String = TMP_DIR.path_join("csv_only/run1")
	_write_text(csv_run.path_join("frames.csv"), "ms,frame\n10,1\n20,2\n30,3\n")
	var from_csv: Dictionary = Results.load_run(csv_run)
	_eq(from_csv["source"], "csv", "CSV source")
	_near(from_csv["value"], 20.0, 1e-12, "CSV mean")
	_check(from_csv["valid"], "CSV run valid")
	_eq(Results.run_dirs(TMP_DIR.path_join("csv_only")).size(), 1, "run_dirs finds run folders")
	_eq(Results.run_dirs(csv_run).size(), 1, "run_dirs accepts a run folder")
	var empty_run: Dictionary = Results.load_run(TMP_DIR.path_join("nothing"))
	_check(not empty_run["valid"] and empty_run["source"] == "", "folder without results")
	var none: Dictionary = Results.judge_runs([], [])
	_eq(none["verdict"], "NEED MORE RUNS", "no runs")
	_eq(result["pairs"], 4, "session pairs by run number (A-10 has no B-10)")

	_eq(Results.run_number("A-12"), 12, "run number")
	_eq(Results.run_number("run3"), 3, "run number without a dash")
	_eq(Results.run_number("baseline"), -1, "no run number")
	# Pairs go by run number: with A-2 not valid, B-3 must meet A-3, not A-2's slot.
	var pa: Array = [
		{"label": "A-1", "number": 1, "value": 10.0, "valid": true},
		{"label": "A-2", "number": 2, "value": 0.0, "valid": false},
		{"label": "A-3", "number": 3, "value": 10.0, "valid": true},
	]
	var pb: Array = [
		{"label": "B-1", "number": 1, "value": 9.0, "valid": true},
		{"label": "B-2", "number": 2, "value": 9.0, "valid": true},
		{"label": "B-3", "number": 3, "value": 11.0, "valid": true},
	]
	_eq(Results.pair_runs(pa, pb), {"pairs": 2, "wins_b": 1}, "pairs skip an invalid run instead of shifting")
	for run in pa + pb:
		run["problems"] = [] if run["valid"] else ["ready: timed out"]
		run["windows"] = {}
	var paired: Dictionary = Results.judge_runs(pa, pb)
	_eq([paired["pairs"], paired["wins_b"]], [2, 1], "judge_runs reports pairs by run number")
	for name in ["run10", "run2"]:
		_write_text(TMP_DIR.path_join("csv_only").path_join(name).path_join("frames.csv"), "ms\n10\n10\n")
	var ordered: PackedStringArray = Results.run_dirs(TMP_DIR.path_join("csv_only"))
	_eq(Array(ordered).map(func(d: String) -> String: return d.get_file()), ["run1", "run2", "run10"],
		"run_dirs in natural order")


# --- tests that need the tree ---------------------------------------------------------

func _start_tree_tests() -> void:
	for test in [_test_ready_early_signal, _test_runner_exit_codes]:
		_test_name = str(test.get_method())
		test.call()
	print("tree tests done: %d checks, %d failed" % [_checks, _failures])
	_test_name = "_test_runner_end_to_end"
	_start_end_to_end()


func _test_ready_early_signal() -> void:
	# A node that emits in its own _ready(), as a game does after loading
	# synchronously. watch() must connect before that _ready() runs.
	var early_source := "extends Node\nsignal world_ready\nfunc _ready() -> void:\n\tworld_ready.emit()\n"
	var early := Ready.new({"mode": "signal", "node": "/root/BenchEarlyEmitter", "signal": "world_ready", "timeout_s": 1.0})
	early.watch(self)
	_check(node_added.is_connected(early._on_node_added), "watch() waits for the node to enter the tree")
	var early_node := Node.new()
	early_node.set_script(_make_script(early_source))
	early_node.name = "BenchEarlyEmitter"
	root.add_child(early_node)
	_eq(early.update(16.0, self), Ready.State.READY, "signal emitted in _ready() is seen")
	_check(not node_added.is_connected(early._on_node_added), "watching stops once ready")
	var late := Ready.new({"mode": "signal", "node": "BenchEarlyEmitter2", "signal": "world_ready", "timeout_s": 0.05})
	var late_node := Node.new()
	late_node.set_script(_make_script(early_source))
	late_node.name = "BenchEarlyEmitter2"
	root.add_child(late_node)
	late.watch(self)  # too late: the node already emitted
	_eq(late.update(30.0, self), Ready.State.WAITING, "a missed signal is not invented")
	_eq(late.update(30.0, self), Ready.State.TIMEOUT, "a missed signal times out")
	for n in [early_node, late_node]:
		root.remove_child(n)
		n.free()



func _test_runner_exit_codes() -> void:
	var runner: Runner = Runner.new()
	runner.name = "BenchRunnerExitCodes"
	root.add_child(runner)
	var bad_route: String = runner.start({"route": TMP_DIR.path_join("no_such_route.json"),
		"out_dir": TMP_DIR.path_join("exit/bad_route"), "quit_when_done": false})
	_check(not bad_route.is_empty(), "missing route is refused")
	_eq(runner.exit_code, Runner.EXIT_BAD_SPEC, "missing route exits as a bad spec")
	_check(FileAccess.file_exists(TMP_DIR.path_join("exit/bad_route/summary.json")), "a bad spec still writes a summary")
	# out_dir below a file cannot be created, so nothing can be written.
	_write_text(TMP_DIR.path_join("exit/blocker"), "x")
	runner.start({"route": TMP_DIR.path_join("no_such_route.json"),
		"out_dir": TMP_DIR.path_join("exit/blocker/out"), "quit_when_done": false})
	_eq(runner.exit_code, Runner.EXIT_WRITE_FAILED, "unwritable output has its own exit code")
	root.remove_child(runner)
	runner.free()


func _test_recorder_pacing() -> void:
	var fps_before: int = Engine.max_fps
	_eq(Recorder.apply_frame_pacing("", ""), "", "no pacing options")
	_check(Recorder.apply_frame_pacing("maybe", "").contains("--bench-vsync"), "bad vsync value")
	_check(Recorder.apply_frame_pacing("", "-5").contains("--bench-max-fps"), "negative max fps")
	_check(Recorder.apply_frame_pacing("off", "abc").contains("--bench-max-fps"), "max fps must be a number")
	_eq(Engine.max_fps, fps_before, "bad options change nothing")
	_eq(Recorder.apply_frame_pacing("off", "144"), "", "good pacing options")
	_eq(Engine.max_fps, 144, "max fps applied")
	Engine.max_fps = fps_before


# --- end to end ----------------------------------------------------------------------

func _start_end_to_end() -> void:
	var route := Route.new()
	route.ready = {"mode": "none"}
	var key := InputEventKey.new()
	key.keycode = KEY_W
	key.physical_keycode = KEY_W
	key.pressed = true
	route.add_event(2, key)
	route.add_mark(3, "mark one")
	route.length_frames = 6
	var route_path: String = TMP_DIR.path_join("e2e/route.json")
	_check(route.save_file(route_path) == OK, "save e2e route")
	# An autoload that is ready before the runner starts: the override still
	# lands, but the summary must warn that its _ready() saw the old value.
	_e2e_early = Node.new()
	_e2e_early.set_script(_make_script("extends Node\nvar value: int = 1\n"))
	_e2e_early.name = "BenchE2EEarly"
	root.add_child(_e2e_early)
	_runner = Runner.new()
	_runner.name = "BenchRunnerUnderTest"
	root.add_child(_runner)
	var spec := {
		"route": route_path,
		"out_dir": TMP_DIR.path_join("e2e/out"),
		"label": "E2E",
		"config": {"name": "e2e", "autoloads": {"BenchE2ETarget": {"value": 5}, "BenchE2EEarly": {"value": 2}},
			"viewport": {"msaa_3d": 1}},
		# The scene below emits this in its own _ready().
		"ready": "signal:/root/BenchE2EScene:world_ready:5",
		"warmup_s": 0.0,
		"tail_s": 0.1,
		"quit_when_done": false,
	}
	var problem: String = _runner.start(spec)
	_eq(problem, "", "runner starts")
	# Added after start(): the runner must pick it up as it enters the tree.
	_e2e_target = Node.new()
	_e2e_target.set_script(_make_script("extends Node\nvar value: int = 1\n"))
	_e2e_target.name = "BenchE2ETarget"
	root.add_child(_e2e_target)
	_eq(_e2e_target.get("value"), 5, "late autoload got its override")
	var scene := Node.new()
	scene.set_script(_make_script("extends Node\nsignal world_ready\nfunc _ready() -> void:\n\tworld_ready.emit()\n"))
	scene.name = "BenchE2EScene"
	root.add_child(scene)
	_e2e_started_ms = Time.get_ticks_msec()
	_runner.finished.connect(_on_runner_finished)


func _on_runner_finished(summary: Dictionary) -> void:
	_eq(summary.get("valid", false), true, "e2e run valid " + str(summary.get("problems", [])))
	_check(int(summary["stats"]["frames"]) >= 2, "e2e frames measured")
	_eq(summary["route_events"], 1, "e2e route events")
	_eq(summary["config_name"], "e2e", "e2e config name")
	_check(str(summary["config_applied"]).contains("BenchE2ETarget.value = 5"), "e2e override recorded")
	_eq(_e2e_target.get("value"), 1, "e2e override restored at the end")
	_eq(_runner.exit_code, Runner.EXIT_VALID, "e2e exit code")
	_eq(summary["ready"]["mode"], "signal", "e2e ready by signal")
	_check(not summary["ready"]["timed_out"], "e2e signal emitted in _ready() was seen")
	_check(str(summary["warnings"]).contains("BenchE2EEarly"), "e2e warns about an autoload ready before the runner")
	_check(not str(summary["warnings"]).contains("BenchE2ETarget"), "e2e no warning for a later autoload")
	_check(str(summary["config_applied"]).contains("viewport.msaa_3d = 1"), "e2e viewport override recorded")
	_eq(root.msaa_3d, Viewport.MSAA_DISABLED, "e2e viewport restored")
	_check(Input.is_physical_key_pressed(KEY_W), "e2e replayed key reached Input")
	var out: String = TMP_DIR.path_join("e2e/out")
	var csv: Dictionary = Csv.read_file(out.path_join("frames.csv"))
	_eq(csv["error"], "", "e2e frames.csv parses")
	_eq(csv["columns"][0], "ms", "e2e first column")
	_eq(csv["columns"], PackedStringArray(Runner.CSV_COLUMNS), "e2e columns")
	_eq(csv["rows"], int(summary["stats"]["frames"]), "e2e CSV rows match the summary")
	var on_disk: Dictionary = Results.read_json(out.path_join("summary.json"))
	_eq(on_disk.get("format", ""), "bench-judge-summary", "e2e summary.json")
	var release := InputEventKey.new()
	release.keycode = KEY_W
	release.physical_keycode = KEY_W
	release.pressed = false
	Input.parse_input_event(release)
	_finish()


func _on_deadline() -> void:
	if _done:
		return
	_check(false, "end-to-end run did not finish within %.0f s" % E2E_DEADLINE_S)
	_finish()


func _finish() -> void:
	if _done:
		return
	_done = true
	_remove_dir(TMP_DIR)
	print("all tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)
