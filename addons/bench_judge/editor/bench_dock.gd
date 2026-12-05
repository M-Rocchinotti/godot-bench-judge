@tool
extends ScrollContainer
## Editor dock: record a route, run config A and config B N times each
## (alternating A, B, A, B, ...), and show the verdict.
##
## Every run is a separate game process started with the editor's own
## executable, so each run starts cold in the same way. Results go to
## user://bench/sessions/<timestamp>/<A-n|B-n>/ (frames.csv, summary.json,
## shots/), plus verdict.json and report.txt for the whole session.

const Results = preload("res://addons/bench_judge/core/bench_results.gd")
const Config = preload("res://addons/bench_judge/core/bench_config.gd")
const Spec = preload("res://addons/bench_judge/core/bench_spec.gd")
const Ready = preload("res://addons/bench_judge/core/bench_ready.gd")
const Stats = preload("res://addons/bench_judge/core/bench_stats.gd")

const THEME_PATH := "res://addons/bench_judge/editor/liquid_glass_theme.tres"
const STATE_PATH := "user://bench/dock_state.json"
const SESSIONS_DIR := "user://bench/sessions"
const DEFAULT_ROUTE := "res://bench/routes/route.json"
const DEMO_ROUTE := "res://bench/routes/demo_route.json"
## Solid colour the glass is mixed onto when transparency is reduced.
const SOLID_BASE := Color(0.1, 0.11, 0.14)
## Extra time the dock waits beyond the runner's own max_s before it ends a run.
const RUN_GRACE_S := 60.0

const VERDICT_STYLES := {
	"FASTER": &"BJVerdictFaster",
	"SLOWER": &"BJVerdictSlower",
	"NEUTRAL": &"BJVerdictNeutral",
	"NEED MORE RUNS": &"BJVerdictNeedMore",
}

var _base_theme: Theme = null

var _route_edit: LineEdit
var _ready_edit: LineEdit
var _config_a: TextEdit
var _config_b: TextEdit
var _runs_spin: SpinBox
var _min_runs_spin: SpinBox
var _warmup_spin: SpinBox
var _shots_check: CheckBox
var _reduce_check: CheckBox
var _record_button: Button
var _run_button: Button
var _stop_button: Button
var _progress: ProgressBar
var _status_label: Label
var _verdict_label: Label
var _reason_label: Label
var _table: GridContainer
var _timer: Timer

var _mode: String = ""  # "", "record" or "session"
var _pid: int = -1
var _queue: Array = []
var _current: Dictionary = {}
var _run_started_ms: int = 0
var _session_dir: String = ""
var _runs: Dictionary = {"A": [], "B": []}
var _total_runs: int = 0
var _done_runs: int = 0


func _ready() -> void:
	name = "Bench Judge"
	custom_minimum_size = Vector2(280, 0)
	horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_base_theme = load(THEME_PATH) as Theme
	_build_ui()
	_load_state()
	_apply_theme(_reduce_check.button_pressed)
	_timer = Timer.new()
	_timer.wait_time = 0.5
	_timer.timeout.connect(_poll)
	add_child(_timer)


func _exit_tree() -> void:
	if _pid > 0 and OS.is_process_running(_pid):
		OS.kill(_pid)
	_pid = -1


# --- UI ----------------------------------------------------------------------

func _build_ui() -> void:
	var root := VBoxContainer.new()
	root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.add_theme_constant_override("separation", 10)
	add_child(root)
	root.add_child(_label("Bench Judge", &"BJTitle"))
	root.add_child(_label("Record a route, replay it for config A and B, and see whether B is really faster.", &"BJMuted", true))

	var route_box: VBoxContainer = _glass(root, "Route")
	var first_route: String = DEMO_ROUTE if FileAccess.file_exists(DEMO_ROUTE) else DEFAULT_ROUTE
	_route_edit = _line(route_box, first_route, "Route file, e.g. res://bench/routes/level1.json")
	route_box.add_child(_label("Ready condition (used while recording; the route keeps it)", &"BJMuted", true))
	_ready_edit = _line(route_box, "frames:30:20", "none | seconds:5 | frames:30:20 | signal:/root/Main:world_ready")
	var route_row: HBoxContainer = _row(route_box)
	_record_button = _button(route_row, "Record route", _on_record_pressed)
	_button(route_row, "Results folder", _on_open_folder_pressed)
	route_box.add_child(_label("In the game window: F7 adds a mark (a screenshot point), F8 stops and saves.", &"BJMuted", true))

	var config_box: VBoxContainer = _glass(root, "Configs (JSON)")
	config_box.add_child(_label("A: the baseline", &"BJMuted"))
	_config_a = _text(config_box, "{\"name\": \"A\"}")
	config_box.add_child(_label("B: the candidate", &"BJMuted"))
	_config_b = _text(config_box, "{\"name\": \"B\"}")
	config_box.add_child(_label("Keys: project_settings, autoloads, viewport, cmdline. See the README.", &"BJMuted", true))

	var run_box: VBoxContainer = _glass(root, "Runs")
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 10)
	run_box.add_child(grid)
	_runs_spin = _spin(grid, "Runs per side", 1, 50, 1, 4)
	_min_runs_spin = _spin(grid, "Runs needed for a verdict", 2, 50, 1, Stats.DEFAULT_MIN_RUNS)
	_warmup_spin = _spin(grid, "Warmup (s)", 0, 300, 0.5, 3)
	_shots_check = CheckBox.new()
	_shots_check.text = "Screenshots at marks"
	_shots_check.button_pressed = true
	run_box.add_child(_shots_check)
	var run_row: HBoxContainer = _row(run_box)
	_run_button = _button(run_row, "Run A/B", _on_run_pressed, &"BJAccentButton")
	_stop_button = _button(run_row, "Stop", _on_stop_pressed)
	_stop_button.disabled = true
	_progress = ProgressBar.new()
	_progress.show_percentage = false
	_progress.custom_minimum_size = Vector2(0, 8)
	_progress.max_value = 1
	run_box.add_child(_progress)
	_status_label = _label("Idle.", &"BJMuted", true)
	run_box.add_child(_status_label)
	run_box.add_child(_label("Runs alternate A, B, A, B, so slow drift (heat, background work) hits both sides alike. Leave the PC alone while they run.", &"BJMuted", true))

	var verdict_panel := PanelContainer.new()
	verdict_panel.theme_type_variation = &"BJVerdictPanel"
	root.add_child(verdict_panel)
	var verdict_box := VBoxContainer.new()
	verdict_box.add_theme_constant_override("separation", 6)
	verdict_panel.add_child(verdict_box)
	verdict_box.add_child(_label("Verdict", &"BJSection"))
	_verdict_label = _label("-", &"BJVerdictNeutral")
	verdict_box.add_child(_verdict_label)
	_reason_label = _label("Run both sides to get a verdict.", &"BJMuted", true)
	verdict_box.add_child(_reason_label)
	_table = GridContainer.new()
	_table.columns = 3
	_table.add_theme_constant_override("h_separation", 14)
	verdict_box.add_child(_table)

	_reduce_check = CheckBox.new()
	_reduce_check.text = "Reduce transparency"
	_reduce_check.toggled.connect(_on_reduce_toggled)
	root.add_child(_reduce_check)


func _glass(parent: Control, title: String) -> VBoxContainer:
	var panel := PanelContainer.new()
	panel.theme_type_variation = &"BJGlass"
	parent.add_child(panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	panel.add_child(box)
	box.add_child(_label(title, &"BJSection"))
	return box


func _label(text: String, variation: StringName = &"", wrap: bool = false) -> Label:
	var label := Label.new()
	label.text = text
	label.theme_type_variation = variation
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if wrap:
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return label


func _line(parent: Control, text: String, placeholder: String) -> LineEdit:
	var edit := LineEdit.new()
	edit.text = text
	edit.placeholder_text = placeholder
	edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(edit)
	return edit


func _text(parent: Control, text: String) -> TextEdit:
	var edit := TextEdit.new()
	edit.text = text
	edit.custom_minimum_size = Vector2(0, 88)
	edit.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(edit)
	return edit


func _row(parent: Control) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	parent.add_child(row)
	return row


func _button(parent: Control, text: String, callback: Callable, variation: StringName = &"") -> Button:
	var button := Button.new()
	button.text = text
	button.theme_type_variation = variation
	button.pressed.connect(callback)
	parent.add_child(button)
	return button


func _spin(grid: GridContainer, text: String, min_value: float, max_value: float, step: float, value: float) -> SpinBox:
	grid.add_child(_label(text, &"BJMuted"))
	var spin := SpinBox.new()
	spin.min_value = min_value
	spin.max_value = max_value
	spin.step = step
	spin.value = value
	grid.add_child(spin)
	return spin


func _apply_theme(reduced: bool) -> void:
	if _base_theme == null:
		return
	if not reduced:
		theme = _base_theme
		return
	# Reduced transparency: every glass surface becomes the solid colour it
	# would show over a dark background, and shadows go away.
	var solid_theme: Theme = _base_theme.duplicate()
	for type_name in solid_theme.get_stylebox_type_list():
		for style_name in solid_theme.get_stylebox_list(type_name):
			var box := solid_theme.get_stylebox(style_name, type_name) as StyleBoxFlat
			if box == null:
				continue
			var solid := box.duplicate() as StyleBoxFlat
			if solid.draw_center:
				var c: Color = solid.bg_color
				solid.bg_color = SOLID_BASE.lerp(Color(c.r, c.g, c.b), c.a)
			solid.shadow_size = 0
			solid_theme.set_stylebox(style_name, type_name, solid)
	theme = solid_theme


func _on_reduce_toggled(pressed: bool) -> void:
	_apply_theme(pressed)
	_save_state()


func _status(text: String) -> void:
	_status_label.text = text


func _set_busy(busy: bool) -> void:
	_record_button.disabled = busy
	_run_button.disabled = busy
	_stop_button.disabled = not busy


# --- state --------------------------------------------------------------------

func _save_state() -> void:
	var state := {
		"route": _route_edit.text,
		"ready": _ready_edit.text,
		"config_a": _config_a.text,
		"config_b": _config_b.text,
		"runs": _runs_spin.value,
		"min_runs": _min_runs_spin.value,
		"warmup_s": _warmup_spin.value,
		"screenshots": _shots_check.button_pressed,
		"reduce_transparency": _reduce_check.button_pressed,
	}
	Spec.save_file(STATE_PATH, state)


func _load_state() -> void:
	var state: Dictionary = Results.read_json(STATE_PATH)
	if state.is_empty():
		return
	_route_edit.text = str(state.get("route", _route_edit.text))
	_ready_edit.text = str(state.get("ready", _ready_edit.text))
	_config_a.text = str(state.get("config_a", _config_a.text))
	_config_b.text = str(state.get("config_b", _config_b.text))
	_runs_spin.value = float(state.get("runs", _runs_spin.value))
	_min_runs_spin.value = float(state.get("min_runs", _min_runs_spin.value))
	_warmup_spin.value = float(state.get("warmup_s", _warmup_spin.value))
	_shots_check.button_pressed = bool(state.get("screenshots", true))
	_reduce_check.set_pressed_no_signal(bool(state.get("reduce_transparency", false)))


# --- actions --------------------------------------------------------------------

func _project_dir() -> String:
	return ProjectSettings.globalize_path("res://")


func _start_game(args: PackedStringArray) -> int:
	var pid: int = OS.create_process(OS.get_executable_path(), args)
	return pid if pid > 0 else -1


func _on_record_pressed() -> void:
	if _pid != -1:
		return
	var route_path: String = _route_edit.text.strip_edges()
	var ready_text: String = _ready_edit.text.strip_edges()
	if route_path.is_empty():
		_status("Give a route file path first.")
		return
	var parsed: Dictionary = Ready.parse(ready_text if not ready_text.is_empty() else "none")
	if not str(parsed["error"]).is_empty():
		_status("Ready condition: " + str(parsed["error"]))
		return
	_save_state()
	var args := PackedStringArray(["--path", _project_dir(), "--",
		"--bench-record=" + ProjectSettings.globalize_path(route_path),
		"--bench-ready=" + (ready_text if not ready_text.is_empty() else "none"),
		# The same frame pacing as the runs (Spec.DEFAULTS: vsync off, no limit).
		"--bench-vsync=off", "--bench-max-fps=0"])
	_pid = _start_game(args)
	if _pid == -1:
		_status("Could not start the game.")
		return
	_mode = "record"
	_set_busy(true)
	_status("Recording. Play the route in the game window; F7 = mark, F8 = stop and save.")
	_timer.start()


func _on_run_pressed() -> void:
	if _pid != -1:
		return
	var route_path: String = _route_edit.text.strip_edges()
	if not FileAccess.file_exists(route_path):
		_status("Route file not found. Record a route first: " + route_path)
		return
	var parsed_a: Dictionary = Config.parse_text(_config_a.text)
	var parsed_b: Dictionary = Config.parse_text(_config_b.text)
	if not str(parsed_a["error"]).is_empty():
		_status("Config A: " + str(parsed_a["error"]))
		return
	if not str(parsed_b["error"]).is_empty():
		_status("Config B: " + str(parsed_b["error"]))
		return
	_save_state()
	_session_dir = SESSIONS_DIR.path_join(_timestamp())
	_queue.clear()
	_runs = {"A": [], "B": []}
	var runs_per_side: int = int(_runs_spin.value)
	for i in range(1, runs_per_side + 1):
		for side in ["A", "B"]:
			var config: Dictionary = parsed_a["config"] if side == "A" else parsed_b["config"]
			var run: Dictionary = _make_run(side, i, config, route_path)
			if run.is_empty():
				return
			_queue.append(run)
	Spec.save_file(_session_dir.path_join("session.json"), {
		"route": route_path,
		"config_a": parsed_a["config"],
		"config_b": parsed_b["config"],
		"runs_per_side": runs_per_side,
		"warmup_s": _warmup_spin.value,
		"started_at": Time.get_datetime_string_from_system(),
		"engine": str(Engine.get_version_info().get("string", "")),
	})
	_total_runs = _queue.size()
	_done_runs = 0
	_progress.max_value = _total_runs
	_progress.value = 0
	_mode = "session"
	_set_busy(true)
	_show_result(Results.judge_runs([], [], {"min_runs": int(_min_runs_spin.value)}))
	_launch_next()
	_timer.start()


func _make_run(side: String, index: int, config: Dictionary, route_path: String) -> Dictionary:
	var label: String = "%s-%d" % [side, index]
	var dir: String = _session_dir.path_join(label)
	var spec := {
		"route": ProjectSettings.globalize_path(route_path),
		"out_dir": ProjectSettings.globalize_path(dir),
		"label": label,
		"config": config,
		"warmup_s": _warmup_spin.value,
		"screenshots": _shots_check.button_pressed,
	}
	var spec_path: String = dir.path_join("spec.json")
	var err: Error = Spec.save_file(spec_path, spec)
	if err != OK:
		_status("Cannot write %s: %s" % [spec_path, error_string(err)])
		return {}
	return {"side": side, "label": label, "dir": dir, "spec_path": spec_path, "cmdline": Config.cmdline_args(config)}


func _launch_next() -> void:
	while not _queue.is_empty():
		_current = _queue.pop_front()
		var args := PackedStringArray(["--path", _project_dir()])
		args.append_array(_current["cmdline"])
		args.append("--")
		args.append("--bench-spec=" + ProjectSettings.globalize_path(_current["spec_path"]))
		_pid = _start_game(args)
		if _pid != -1:
			_run_started_ms = Time.get_ticks_msec()
			_status("Run %d of %d: %s" % [_done_runs + 1, _total_runs, _current["label"]])
			return
		_runs[_current["side"]].append(Results.load_run(_current["dir"]))
		_done_runs += 1
		_progress.value = _done_runs
	_finish_session()


func _poll() -> void:
	if _pid == -1:
		_timer.stop()
		return
	if OS.is_process_running(_pid):
		var limit_ms: float = (float(Spec.DEFAULTS["max_s"]) + RUN_GRACE_S) * 1000.0
		if _mode == "session" and Time.get_ticks_msec() - _run_started_ms > limit_ms:
			OS.kill(_pid)
		return
	_pid = -1
	if _mode == "record":
		_mode = ""
		_set_busy(false)
		_timer.stop()
		var route_path: String = _route_edit.text.strip_edges()
		if FileAccess.file_exists(route_path):
			_status("Route saved: " + route_path)
		else:
			_status("The game closed without saving a route.")
		return
	_runs[_current["side"]].append(Results.load_run(_current["dir"]))
	_done_runs += 1
	_progress.value = _done_runs
	_show_result(Results.judge_runs(_runs["A"], _runs["B"], {"min_runs": int(_min_runs_spin.value)}))
	_launch_next()


func _on_stop_pressed() -> void:
	_queue.clear()
	if _pid > 0 and OS.is_process_running(_pid):
		OS.kill(_pid)
	_status("Stopping...")


func _finish_session() -> void:
	_mode = ""
	_set_busy(false)
	_timer.stop()
	var result: Dictionary = Results.judge_runs(_runs["A"], _runs["B"], {"min_runs": int(_min_runs_spin.value)})
	_show_result(result)
	Spec.save_file(_session_dir.path_join("verdict.json"), result)
	var report := FileAccess.open(_session_dir.path_join("report.txt"), FileAccess.WRITE)
	if report != null:
		report.store_string(Results.format_report(result) + "\n")
		report.close()
	_status("Done. Results: " + ProjectSettings.globalize_path(_session_dir))


func _on_open_folder_pressed() -> void:
	var dir: String = ProjectSettings.globalize_path("user://bench")
	DirAccess.make_dir_recursive_absolute(dir)
	OS.shell_show_in_file_manager(dir)


func _timestamp() -> String:
	var d: Dictionary = Time.get_datetime_dict_from_system()
	return "%04d%02d%02d-%02d%02d%02d" % [d["year"], d["month"], d["day"], d["hour"], d["minute"], d["second"]]


# --- result -------------------------------------------------------------------

func _show_result(result: Dictionary) -> void:
	var verdict: String = str(result["verdict"])
	_verdict_label.text = verdict if result["n_a"] + result["n_b"] > 0 else "-"
	_verdict_label.theme_type_variation = VERDICT_STYLES.get(verdict, &"BJVerdictNeutral")
	var reason: String = str(result["reason"])
	var excluded: Array = result.get("excluded", [])
	if not excluded.is_empty():
		reason += "\nLeft out (not valid): " + "; ".join(PackedStringArray(excluded))
	_reason_label.text = reason
	for child in _table.get_children():
		_table.remove_child(child)
		child.queue_free()
	var aw: Dictionary = result.get("a_windows", {})
	var bw: Dictionary = result.get("b_windows", {})
	_table_row("", "A", "B", &"BJSection")
	_table_row("Runs", str(result["n_a"]), str(result["n_b"]))
	_table_row("Mean frame", "%.2f ms" % result["mean_a"], "%.2f ms" % result["mean_b"])
	for key in aw.get("over", {}).keys():
		_table_row("5 s windows > %s ms" % key,
			"%.0f %%" % (100.0 * float(aw["over"].get(key, 0.0))),
			"%.0f %%" % (100.0 * float(bw.get("over", {}).get(key, 0.0))))
	_table_row("Worst 5 s window", "%.2f ms" % float(aw.get("worst_ms", 0.0)), "%.2f ms" % float(bw.get("worst_ms", 0.0)))
	_table_row("B - A", "%+.2f ms" % result["delta_ms"], "%+.1f %%" % result["delta_pct"])
	_table_row("Noise (sd of A)", "%.2f ms" % result["noise_ms"], "")
	_table_row("Welch t / df", "%.2f" % result["t"], "%.1f" % result["df"])
	_table_row("p", "%.4f" % result["p"], "")
	_table_row("B faster in pairs", "%d of %d" % [result["wins_b"], result["pairs"]], "")


func _table_row(name_text: String, a_text: String, b_text: String, variation: StringName = &"BJMuted") -> void:
	_table.add_child(_label(name_text, variation))
	var a_label: Label = _label(a_text, variation)
	var b_label: Label = _label(b_text, variation)
	a_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	b_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_table.add_child(a_label)
	_table.add_child(b_label)
