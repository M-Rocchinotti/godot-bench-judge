extends Node
## BenchRecorder (autoload): records a play route.
##
## Starts when the game is launched with
##     --bench-record=<route path> [--bench-ready=<ready condition>]
##     [--bench-vsync=on|off] [--bench-max-fps=<N>]
## (after the "--" that separates engine and user arguments), or when
## start_recording() is called from code. Recording begins on the first
## physics tick after the ready condition (see bench_ready.gd) is met.
## Without --bench-vsync and --bench-max-fps the project's own vsync and
## frame limit are used. BenchRunner turns vsync off and leaves the frame
## rate open by default, so record with --bench-vsync=off (the editor dock
## does) to record under the same frame pacing as the replay.
##
## While recording: F7 adds a mark (the runner saves a screenshot there),
## F8 stops and saves. Closing the window also saves.
##
## Events are taken from the root window's window_input signal, so they are
## stored in window coordinates, exactly as Input.parse_input_event() expects
## them on replay.

signal recording_stopped(path: String, error: Error)

const Route = preload("res://addons/bench_judge/core/bench_route.gd")
const Ready = preload("res://addons/bench_judge/core/bench_ready.gd")
const Spec = preload("res://addons/bench_judge/core/bench_spec.gd")

const MARK_KEY := KEY_F7
const STOP_KEY := KEY_F8

## True from start_recording() until stop_recording().
var recording: bool = false

var _route: Route = null
var _path: String = ""
var _ready_check: Ready = null
var _started: bool = false
var _frame: int = 0
var _last_usec: int = 0
var _mark_count: int = 0
var _quit_after: bool = false
var _saved_accumulated: bool = true
var _hint_layer: CanvasLayer = null
var _hint: Label = null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = -1000
	if "process_physics_priority" in self:
		set("process_physics_priority", -1000)
	set_process(false)
	set_physics_process(false)
	var args: PackedStringArray = OS.get_cmdline_user_args()
	var path: String = Spec.find_arg(args, "--bench-record=")
	if path.is_empty():
		return
	var ready_text: String = Spec.find_arg(args, "--bench-ready=")
	var parsed: Dictionary = Ready.parse(ready_text if not ready_text.is_empty() else "none")
	if not str(parsed["error"]).is_empty():
		push_error("BenchRecorder: --bench-ready: %s (recording starts at once)" % parsed["error"])
	var pacing_error: String = apply_frame_pacing(Spec.find_arg(args, "--bench-vsync="), Spec.find_arg(args, "--bench-max-fps="))
	if not pacing_error.is_empty():
		push_error("BenchRecorder: " + pacing_error)
	_quit_after = true
	start_recording(path, parsed["ready"])


## Applies --bench-vsync ("on", "off" or "" = leave as is) and
## --bench-max-fps (a whole number >= 0, or "" = leave as is).
## Returns "" or what was wrong; nothing is changed for a bad value.
static func apply_frame_pacing(vsync_text: String, max_fps_text: String) -> String:
	var errors := PackedStringArray()
	if not vsync_text.is_empty() and vsync_text != "on" and vsync_text != "off":
		errors.append("--bench-vsync must be 'on' or 'off', not '%s'" % vsync_text)
	if not max_fps_text.is_empty() and (not max_fps_text.is_valid_int() or max_fps_text.to_int() < 0):
		errors.append("--bench-max-fps must be a whole number >= 0, not '%s'" % max_fps_text)
	if not errors.is_empty():
		return "; ".join(errors)
	if vsync_text == "off":
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	elif vsync_text == "on":
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED)
	if not max_fps_text.is_empty():
		Engine.max_fps = max_fps_text.to_int()
	return ""


## Starts recording to path. ready_config is a ready condition dictionary.
func start_recording(path: String, ready_config: Dictionary = {"mode": "none"}) -> void:
	if recording:
		stop_recording()
	_route = Route.new()
	_route.ready = ready_config.duplicate(true)
	_route.physics_ticks_per_second = Engine.physics_ticks_per_second
	var window_size: Vector2i = get_window().size
	_route.meta = {
		"recorded_at": Time.get_datetime_string_from_system(),
		"engine": str(Engine.get_version_info().get("string", "")),
		"window_size": [window_size.x, window_size.y],
		"vsync": DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED,
		"max_fps": Engine.max_fps,
	}
	_path = path
	_ready_check = Ready.new(ready_config)
	_ready_check.watch(get_tree())
	_started = false
	_frame = 0
	_last_usec = 0
	_mark_count = 0
	recording = true
	# Merged mouse motion depends on the frame rate; keep every event as is.
	_saved_accumulated = Input.use_accumulated_input
	Input.use_accumulated_input = false
	if not get_window().window_input.is_connected(_on_window_input):
		get_window().window_input.connect(_on_window_input)
	_show_hint("Waiting for the ready condition...")
	set_process(true)
	set_physics_process(true)


## Adds a mark at the current route frame. An empty name becomes "mark-N".
func add_mark(mark_name: String = "") -> void:
	if not recording or not _started:
		return
	_mark_count += 1
	_route.add_mark(_frame, mark_name if not mark_name.is_empty() else "mark-%d" % _mark_count)
	_show_hint("REC  frame %d  mark %d added   F7 mark   F8 stop" % [_frame, _mark_count])


## Stops recording and saves the route. Returns the save result.
func stop_recording() -> Error:
	if not recording:
		return ERR_UNCONFIGURED
	recording = false
	set_process(false)
	set_physics_process(false)
	if get_window().window_input.is_connected(_on_window_input):
		get_window().window_input.disconnect(_on_window_input)
	Input.use_accumulated_input = _saved_accumulated
	_ready_check.stop_watching()
	_route.length_frames = maxi(_route.length_frames, _frame)
	var err: Error = _route.save_file(_path)
	if err == OK:
		print("BenchRecorder: saved %d events, %d marks, %d frames to %s" % [
			_route.events.size(), _route.marks.size(), _route.length_frames, _path])
	else:
		push_error("BenchRecorder: cannot save %s: %s" % [_path, error_string(err)])
	_hide_hint()
	recording_stopped.emit(_path, err)
	if _quit_after:
		get_tree().quit(0 if err == OK else 1)
	return err


func _process(_delta: float) -> void:
	var now: int = Time.get_ticks_usec()
	var frame_ms: float = (now - _last_usec) / 1000.0 if _last_usec > 0 else 0.0
	_last_usec = now
	if recording and not _started:
		var state: int = _ready_check.update(frame_ms, get_tree())
		if state == Ready.State.TIMEOUT:
			push_warning("BenchRecorder: %s; recording starts anyway" % _ready_check.problem)
		if state != Ready.State.WAITING:
			_started = true
			_frame = 0
			_show_hint("REC   F7 mark   F8 stop")


func _physics_process(_delta: float) -> void:
	# Runs first in each tick (priority -1000): events that arrive before
	# tick N are stamped N, and the runner replays them at the start of tick N.
	if recording and _started:
		_frame += 1


func _on_window_input(event: InputEvent) -> void:
	if not recording or not _started:
		return
	var key_event := event as InputEventKey
	if key_event != null:
		var key: int = key_event.physical_keycode if key_event.physical_keycode != KEY_NONE else key_event.keycode
		if key == STOP_KEY or key == MARK_KEY:
			if key_event.pressed and not key_event.echo:
				if key == STOP_KEY:
					stop_recording.call_deferred()
				else:
					add_mark()
			return  # control keys are not part of the route
	_route.add_event(_frame, event)


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST and recording:
		stop_recording()


func _show_hint(text: String) -> void:
	if DisplayServer.get_name() == "headless":
		return
	if _hint == null:
		_hint_layer = CanvasLayer.new()
		_hint_layer.layer = 128
		_hint = Label.new()
		_hint.position = Vector2(12, 8)
		_hint.add_theme_color_override("font_color", Color(1.0, 0.27, 0.23))
		_hint.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
		_hint.add_theme_constant_override("outline_size", 4)
		_hint_layer.add_child(_hint)
		add_child(_hint_layer)
	_hint.text = text


func _hide_hint() -> void:
	if _hint_layer != null:
		_hint_layer.queue_free()
	_hint_layer = null
	_hint = null
