extends Node
## BenchRunner (autoload): replays a recorded route and measures it.
##
## It does nothing unless the game is started with
##     --bench-spec=<path to spec.json>
## (after the "--" that separates engine and user arguments), or start() is
## called from code. A run:
##   1. applies the config overrides (project settings and the root viewport
##      at once, each autoload as soon as it is in the tree, so the main
##      scene already sees the overridden values in its _ready()),
##   2. waits for the ready condition,
##   3. replays the route's input events on the same physics frames,
##   4. skips warmup_s seconds, then logs every frame's time
##      (Time.get_ticks_usec() deltas) and Performance monitors,
##   5. saves a PNG at every route mark,
##   6. writes frames.csv and summary.json to out_dir and quits.
##
## Exit codes: 0 = valid run, 3 = run finished but is not valid, 2 = the spec
## could not be used (bad spec, route missing or broken), 4 = frames.csv or
## summary.json could not be written (takes precedence over the others).

signal finished(summary: Dictionary)

const Stats = preload("res://addons/bench_judge/core/bench_stats.gd")
const Route = preload("res://addons/bench_judge/core/bench_route.gd")
const Csv = preload("res://addons/bench_judge/core/bench_csv.gd")
const Config = preload("res://addons/bench_judge/core/bench_config.gd")
const Spec = preload("res://addons/bench_judge/core/bench_spec.gd")
const Ready = preload("res://addons/bench_judge/core/bench_ready.gd")

const SUMMARY_FORMAT := "bench-judge-summary"
const CSV_COLUMNS = ["ms", "frame", "t_s", "route_frame", "draw_calls", "objects", "render_objects",
	"primitives", "process_ms", "physics_ms", "video_mem_mb"]

enum Phase { IDLE, WAITING, RUNNING, FINISHING, DONE }

const EXIT_VALID := 0
const EXIT_BAD_SPEC := 2
const EXIT_NOT_VALID := 3
const EXIT_WRITE_FAILED := 4

var phase: Phase = Phase.IDLE
var spec: Dictionary = {}
var last_summary: Dictionary = {}
## The exit code of the last finished run (see the codes above).
var exit_code: int = EXIT_VALID

var _route: Route = null
var _events: Array = []
var _event_index: int = 0
var _mark_index: int = 0
var _route_frame: int = 0
var _ready_check: Ready = null
var _config_result: Dictionary = {}
var _pending_autoloads: Dictionary = {}
var _problems: Array = []
var _warnings: Array = []
var _bad_spec: bool = false
var _shots: Array = []
var _pending_shots: int = 0
var _skip_next_frame: bool = false
var _skipped_frames: int = 0
var _saved_accumulated: bool = true

var _start_usec: int = 0
var _last_usec: int = 0
var _ready_usec: int = 0
var _measure_start_usec: int = 0
var _measuring: bool = false

# Frame log, one packed array per column (kept as members: a packed array
# inside a Dictionary or Array would be copied on every append).
var _ms := PackedFloat64Array()
var _frame := PackedInt64Array()
var _t_s := PackedFloat64Array()
var _route_frames := PackedInt64Array()
var _draws := PackedInt64Array()
var _objects := PackedInt64Array()
var _render_objects := PackedInt64Array()
var _primitives := PackedInt64Array()
var _process_ms := PackedFloat64Array()
var _physics_ms := PackedFloat64Array()
var _vram_mb := PackedFloat64Array()


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = -1000
	if "process_physics_priority" in self:
		set("process_physics_priority", -1000)
	set_process(false)
	set_physics_process(false)
	var spec_path: String = Spec.find_arg(OS.get_cmdline_user_args(), "--bench-spec=")
	if spec_path.is_empty():
		return
	var loaded: Dictionary = Spec.load_file(spec_path)
	if not loaded["errors"].is_empty():
		_fail_without_run(loaded["spec"], loaded["errors"])
		return
	var problem: String = start(loaded["spec"])
	if not problem.is_empty():
		push_error("BenchRunner: " + problem)


func is_active() -> bool:
	return phase == Phase.WAITING or phase == Phase.RUNNING or phase == Phase.FINISHING


## Starts a run. raw_spec is a spec dictionary (see bench_spec.gd).
## Returns "" or the reason the run could not start (then a summary marked
## not valid is still written, and "finished" is still emitted).
func start(raw_spec: Dictionary) -> String:
	if is_active():
		return "a run is already active"
	_reset()
	var normalized: Dictionary = Spec.normalize(raw_spec)
	spec = normalized["spec"]
	if not normalized["errors"].is_empty():
		return _abort("; ".join(normalized["errors"]))
	_route = Route.new()
	if not str(spec["route"]).is_empty():
		var route_error: String = _route.load_file(str(spec["route"]))
		if not route_error.is_empty():
			return _abort(route_error)
		Engine.physics_ticks_per_second = _route.physics_ticks_per_second
	_events = _route.build_events()
	var parsed_ready: Dictionary = Ready.parse(spec["ready"] if spec["ready"] != null else _route.ready)
	if not str(parsed_ready["error"]).is_empty():
		return _abort("ready: " + str(parsed_ready["error"]))
	_ready_check = Ready.new(parsed_ready["ready"])
	# Before the main scene is added, so a signal emitted in its _ready() is seen.
	_ready_check.watch(get_tree())
	_apply_config()
	Engine.max_fps = int(spec["max_fps"])
	if not spec["vsync"]:
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	# Accumulated mouse motion would merge events differently depending on
	# the frame rate, so the same route would not give the same input.
	_saved_accumulated = Input.use_accumulated_input
	Input.use_accumulated_input = false
	_start_usec = Time.get_ticks_usec()
	phase = Phase.WAITING
	set_process(true)
	set_physics_process(true)
	return ""


## Stops the active run early; the summary is written and marked not valid.
func stop(reason: String = "stopped") -> void:
	if phase == Phase.WAITING or phase == Phase.RUNNING:
		_problems.append(reason)
		_finish()


func _reset() -> void:
	phase = Phase.IDLE
	last_summary = {}
	_route = null
	_events = []
	_event_index = 0
	_mark_index = 0
	_route_frame = 0
	_ready_check = null
	_config_result = Config.new_result()
	_pending_autoloads = {}
	_problems = []
	_warnings = []
	_bad_spec = false
	exit_code = EXIT_VALID
	_shots = []
	_pending_shots = 0
	_skip_next_frame = false
	_skipped_frames = 0
	_start_usec = 0
	_last_usec = 0
	_ready_usec = 0
	_measure_start_usec = 0
	_measuring = false
	_ms = PackedFloat64Array()
	_t_s = PackedFloat64Array()
	_process_ms = PackedFloat64Array()
	_physics_ms = PackedFloat64Array()
	_vram_mb = PackedFloat64Array()
	_frame = PackedInt64Array()
	_route_frames = PackedInt64Array()
	_draws = PackedInt64Array()
	_objects = PackedInt64Array()
	_render_objects = PackedInt64Array()
	_primitives = PackedInt64Array()


func _apply_config() -> void:
	var config: Dictionary = spec["config"]
	var root: Window = get_tree().root
	Config.apply_project_settings(config, root, _config_result)
	Config.apply_viewport(config, root, _config_result)
	var autoloads: Dictionary = config.get("autoloads", {})
	for autoload_name in autoloads:
		var node: Node = root.get_node_or_null(NodePath(str(autoload_name)))
		if node != null:
			if node != self and node.is_node_ready():
				_warnings.append(("autoload '%s' ran its _ready() before BenchRunner; values it read there " +
					"are the old ones (move BenchRunner to the top of the autoload list)") % str(autoload_name))
			Config.apply_autoload(str(autoload_name), node, autoloads[autoload_name], _config_result)
		else:
			_pending_autoloads[str(autoload_name)] = autoloads[autoload_name]
	if not _pending_autoloads.is_empty():
		get_tree().node_added.connect(_on_node_added)


## Autoloads registered after this one enter the tree later; set their
## properties as they arrive, before their own _ready() and the main scene's.
func _on_node_added(node: Node) -> void:
	if node.get_parent() != get_tree().root:
		return
	var key: String = str(node.name)
	if not _pending_autoloads.has(key):
		return
	Config.apply_autoload(key, node, _pending_autoloads[key], _config_result)
	_pending_autoloads.erase(key)
	if _pending_autoloads.is_empty() and get_tree().node_added.is_connected(_on_node_added):
		get_tree().node_added.disconnect(_on_node_added)


func _process(_delta: float) -> void:
	var now: int = Time.get_ticks_usec()
	var frame_ms: float = 0.0
	if _last_usec > 0:
		frame_ms = (now - _last_usec) / 1000.0
	_last_usec = now
	if (phase == Phase.WAITING or phase == Phase.RUNNING) and (now - _start_usec) / 1e6 > float(spec["max_s"]):
		_problems.append("max_s (%.0f s) reached before the run ended" % float(spec["max_s"]))
		_finish()
		return
	match phase:
		Phase.WAITING:
			var state: int = _ready_check.update(frame_ms, get_tree())
			if state == Ready.State.TIMEOUT:
				_problems.append("ready: " + _ready_check.problem)
			if state != Ready.State.WAITING:
				_begin_route(now)
		Phase.RUNNING:
			if not _measuring:
				if (now - _ready_usec) >= float(spec["warmup_s"]) * 1e6:
					_measuring = true
					_measure_start_usec = now
			elif frame_ms > 0.0:
				if _skip_next_frame:
					# This frame's time includes saving a screenshot.
					_skip_next_frame = false
					_skipped_frames += 1
				else:
					_record(frame_ms, now)
			if _is_done(now):
				_finish()


func _begin_route(now: int) -> void:
	for missing in _pending_autoloads:
		_problems.append("config: autoload '%s' not found under /root" % missing)
	_ready_usec = now
	_route_frame = 0
	if int(spec["seed"]) >= 0:
		seed(int(spec["seed"]))
	phase = Phase.RUNNING


func _physics_process(_delta: float) -> void:
	if phase != Phase.RUNNING:
		return
	# This node runs first in each physics tick (process priority -1000), so
	# the events of frame N reach the game before its own physics code of
	# tick N, as they did while recording.
	var sent: bool = false
	while _event_index < _events.size() and int(_events[_event_index][0]) <= _route_frame:
		Input.parse_input_event(_events[_event_index][1])
		_event_index += 1
		sent = true
	if sent:
		Input.flush_buffered_events()
	while _mark_index < _route.marks.size() and int(_route.marks[_mark_index]["frame"]) <= _route_frame:
		if spec["screenshots"]:
			_capture(str(_route.marks[_mark_index]["name"]), _route_frame)
		_mark_index += 1
	_route_frame += 1


func _record(frame_ms: float, now: int) -> void:
	_ms.append(frame_ms)
	_frame.append(Engine.get_process_frames())
	_t_s.append((now - _measure_start_usec) / 1e6)
	_route_frames.append(_route_frame)
	_draws.append(int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)))
	_objects.append(int(Performance.get_monitor(Performance.OBJECT_COUNT)))
	_render_objects.append(int(Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME)))
	_primitives.append(int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)))
	_process_ms.append(Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0)
	_physics_ms.append(Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0)
	_vram_mb.append(Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0)


func _is_done(now: int) -> bool:
	if _pending_shots > 0:
		return false
	if float(spec["duration_s"]) > 0.0:
		return _measuring and (now - _measure_start_usec) >= float(spec["duration_s"]) * 1e6
	var tail_frames: int = ceili(float(spec["tail_s"]) * Engine.physics_ticks_per_second)
	return _route_frame > _route.length_frames + tail_frames


func _capture(mark_name: String, route_frame: int) -> void:
	if DisplayServer.get_name() == "headless":
		return
	_pending_shots += 1
	await RenderingServer.frame_post_draw
	var image: Image = get_viewport().get_texture().get_image()
	var file_name: String = "%02d-%s.png" % [_shots.size() + 1, mark_name.validate_filename()]
	var path: String = str(spec["out_dir"]).path_join("shots").path_join(file_name)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var err: Error = image.save_png(path) if image != null else ERR_CANT_CREATE
	if err == OK:
		_shots.append({"name": mark_name, "file": "shots/" + file_name, "route_frame": route_frame})
	else:
		_problems.append("screenshot '%s' failed: %s" % [mark_name, error_string(err)])
	_skip_next_frame = true
	_pending_shots -= 1


## Ends a run that could not start because of its spec (exit code 2).
func _abort(message: String) -> String:
	_problems.append(message)
	_bad_spec = true
	_finish()
	return message


func _finish() -> void:
	if phase == Phase.FINISHING or phase == Phase.DONE:
		return
	phase = Phase.FINISHING
	set_physics_process(false)
	while _pending_shots > 0:
		await get_tree().process_frame
	set_process(false)
	Input.use_accumulated_input = _saved_accumulated
	if get_tree().node_added.is_connected(_on_node_added):
		get_tree().node_added.disconnect(_on_node_added)
	if _ready_check != null:
		_ready_check.stop_watching()
	last_summary = build_summary()
	var write_error: String = _write_outputs(last_summary)
	if not write_error.is_empty():
		push_error("BenchRunner: " + write_error)
		exit_code = EXIT_WRITE_FAILED
	elif _bad_spec:
		exit_code = EXIT_BAD_SPEC
	else:
		exit_code = EXIT_VALID if last_summary["valid"] else EXIT_NOT_VALID
	Config.restore(_config_result.get("restore", []))
	phase = Phase.DONE
	finished.emit(last_summary)
	if spec.get("quit_when_done", true):
		get_tree().quit(exit_code)


func build_summary() -> Dictionary:
	var problems: Array = _problems.duplicate()
	for e in _config_result.get("errors", []):
		problems.append("config: " + str(e))
	if _ms.size() < 2 and not _bad_spec:
		problems.append("fewer than 2 frames were measured (is warmup_s longer than the route?)")
	var budgets: Array = spec.get("budgets_ms", Stats.DEFAULT_BUDGETS_MS)
	var config: Dictionary = spec.get("config", {})
	var ready_info := {"mode": "none", "seconds": 0.0, "timed_out": false}
	if _ready_check != null:
		ready_info["mode"] = str(_ready_check.config.get("mode", "none"))
		ready_info["seconds"] = (_ready_usec - _start_usec) / 1e6 if _ready_usec > 0 else 0.0
		ready_info["timed_out"] = _ready_check.state == Ready.State.TIMEOUT
	return {
		"format": SUMMARY_FORMAT,
		"version": 1,
		"label": str(spec.get("label", "run")),
		"config_name": Config.config_name(config, str(spec.get("label", "run"))),
		"valid": problems.is_empty(),
		"problems": problems,
		"warnings": _warnings.duplicate(),
		"stats": Stats.summarize(_ms),
		"windows": Stats.windows_over_budget(_ms, float(spec.get("window_s", 5.0)), budgets),
		"monitors": {
			"draw_calls": _mean_int(_draws),
			"objects": _mean_int(_objects),
			"render_objects": _mean_int(_render_objects),
			"primitives": _mean_int(_primitives),
			"process_ms": Stats.mean(_process_ms),
			"physics_ms": Stats.mean(_physics_ms),
			"video_mem_mb_max": Stats.max_value(_vram_mb),
		},
		"ready": ready_info,
		"warmup_s": float(spec.get("warmup_s", 0.0)),
		"measured_s": _t_s[_t_s.size() - 1] if not _t_s.is_empty() else 0.0,
		"screenshot_frames_skipped": _skipped_frames,
		"route": str(spec.get("route", "")),
		"route_frames": _route.length_frames if _route != null else 0,
		"route_events": _events.size(),
		"config": config,
		"config_applied": _config_result.get("applied", []),
		"shots": _shots,
		"engine": str(Engine.get_version_info().get("string", "")),
		"adapter": RenderingServer.get_video_adapter_name(),
		"os": OS.get_name(),
		"cmdline": Array(OS.get_cmdline_args()),
		"finished_at": Time.get_datetime_string_from_system(),
	}


func _write_outputs(summary: Dictionary) -> String:
	var out_dir: String = str(spec.get("out_dir", "user://bench/last"))
	var err: Error = DirAccess.make_dir_recursive_absolute(out_dir)
	if err != OK and not DirAccess.dir_exists_absolute(out_dir):
		return "cannot create %s: %s" % [out_dir, error_string(err)]
	var data := {
		"ms": _ms, "frame": _frame, "t_s": _t_s, "route_frame": _route_frames,
		"draw_calls": _draws, "objects": _objects, "render_objects": _render_objects,
		"primitives": _primitives, "process_ms": _process_ms, "physics_ms": _physics_ms,
		"video_mem_mb": _vram_mb,
	}
	err = Csv.write_file(out_dir.path_join("frames.csv"), PackedStringArray(CSV_COLUMNS), data)
	if err != OK:
		return "cannot write frames.csv: %s" % error_string(err)
	var file := FileAccess.open(out_dir.path_join("summary.json"), FileAccess.WRITE)
	if file == null:
		return "cannot write summary.json: %s" % error_string(FileAccess.get_open_error())
	file.store_string(JSON.stringify(summary, "\t"))
	file.close()
	return ""


## Writes a summary for a spec that could not even be read, then quits.
func _fail_without_run(bad_spec: Dictionary, errors: PackedStringArray) -> void:
	_reset()
	spec = bad_spec
	_bad_spec = true
	for e in errors:
		_problems.append(e)
	push_error("BenchRunner: " + "; ".join(errors))
	last_summary = build_summary()
	var write_error: String = _write_outputs(last_summary)
	if not write_error.is_empty():
		push_error("BenchRunner: " + write_error)
	exit_code = EXIT_WRITE_FAILED if not write_error.is_empty() else EXIT_BAD_SPEC
	get_tree().quit(exit_code)


static func _mean_int(values: PackedInt64Array) -> float:
	if values.is_empty():
		return 0.0
	var total: float = 0.0
	for v in values:
		total += v
	return total / values.size()
