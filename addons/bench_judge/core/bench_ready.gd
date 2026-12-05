@tool
extends RefCounted
## The "ready" condition: when the scene counts as loaded, so the route can
## start. Modes:
##
##   {"mode": "none"}                                  ready at once
##   {"mode": "seconds", "seconds": 5}                 after a fixed time
##   {"mode": "frames", "frames": 30, "fps_floor": 20} after N frames in a row
##                                                     faster than the floor
##   {"mode": "signal", "node": "/root/Main", "signal": "world_ready"}
##                                                     when a node emits a signal
##
## Every mode takes "timeout_s" (default 60, 0 = none). The same can be given
## as a short string: "none", "seconds:5", "frames:30:20", "frames:30:20:90",
## "signal:/root/Main:world_ready", "signal:/root/Main:world_ready:90".
##
## For the "signal" mode, call watch(tree) as early as possible (an autoload's
## _ready() is early enough): it connects as soon as the node enters the
## tree, before the node's own _ready(), so a signal emitted in _ready() is
## not missed.

enum State { WAITING, READY, TIMEOUT }

const DEFAULT_TIMEOUT_S := 60.0
const MODES := ["none", "seconds", "frames", "signal"]

var config: Dictionary = {"mode": "none"}
var state: State = State.WAITING
var elapsed_s: float = 0.0
var good_frames: int = 0
## Why the condition failed, if it did.
var problem: String = ""

var _signal_fired: bool = false
var _connected: bool = false
var _watched_tree: SceneTree = null


func _init(ready_config: Dictionary = {"mode": "none"}) -> void:
	config = ready_config


## Call once per rendered frame with that frame's time. tree is needed only
## for the "signal" mode. Returns the new state.
func update(frame_ms: float, tree: SceneTree = null) -> State:
	if state != State.WAITING:
		return state
	elapsed_s += maxf(frame_ms, 0.0) / 1000.0
	var mode: String = str(config.get("mode", "none"))
	match mode:
		"none":
			state = State.READY
		"seconds":
			if elapsed_s >= float(config.get("seconds", 0.0)):
				state = State.READY
		"frames":
			var floor_fps: float = maxf(float(config.get("fps_floor", 20.0)), 0.001)
			if frame_ms > 0.0 and frame_ms <= 1000.0 / floor_fps:
				good_frames += 1
			else:
				good_frames = 0
			if good_frames >= int(config.get("frames", 30)):
				state = State.READY
		"signal":
			if not _connected and tree != null:
				_try_connect(tree)
			if _signal_fired:
				state = State.READY
		_:
			problem = "unknown ready mode '%s'" % mode
			state = State.TIMEOUT
	var timeout_s: float = float(config.get("timeout_s", DEFAULT_TIMEOUT_S))
	if state == State.WAITING and timeout_s > 0.0 and elapsed_s >= timeout_s:
		if problem.is_empty():
			problem = "ready condition not met within %.1f s" % timeout_s
		state = State.TIMEOUT
	if state != State.WAITING:
		stop_watching()
	return state


## Signal mode: connects to the node now if it exists, otherwise as soon as
## it enters the tree (SceneTree.node_added fires before the node's _ready()).
func watch(tree: SceneTree) -> void:
	if str(config.get("mode", "")) != "signal" or tree == null or _connected:
		return
	_try_connect(tree)
	if _connected or state != State.WAITING:
		return
	_watched_tree = tree
	if not tree.node_added.is_connected(_on_node_added):
		tree.node_added.connect(_on_node_added)


func stop_watching() -> void:
	if _watched_tree != null and _watched_tree.node_added.is_connected(_on_node_added):
		_watched_tree.node_added.disconnect(_on_node_added)
	_watched_tree = null


## The configured node as an absolute path string ("/root/Main").
func target_path() -> String:
	var path: String = str(config.get("node", ""))
	return path if path.begins_with("/") else "/root/" + path


func _on_node_added(node: Node) -> void:
	if _connected or str(node.get_path()) != target_path():
		return
	_connect_to(node)
	stop_watching()


func _try_connect(tree: SceneTree) -> void:
	# "/root/X" is looked up relative to the root, which also works before
	# the root window has entered the tree.
	var node: Node = tree.root.get_node_or_null(NodePath(target_path().trim_prefix("/root/")))
	if node != null:
		_connect_to(node)  # otherwise the scene may not be loaded yet


func _connect_to(node: Node) -> void:
	_connected = true
	var signal_name: String = str(config.get("signal", ""))
	if not node.has_signal(signal_name):
		problem = "node %s has no signal '%s'" % [str(config.get("node", "")), signal_name]
		state = State.TIMEOUT
		return
	var arg_count: int = 0
	for info in node.get_signal_list():
		if info["name"] == signal_name:
			arg_count = info["args"].size()
			break
	# unbind(0) is an error, so only drop arguments the signal really has.
	var callback: Callable = _on_signal.unbind(arg_count) if arg_count > 0 else _on_signal
	node.connect(signal_name, callback, CONNECT_ONE_SHOT)


func _on_signal() -> void:
	_signal_fired = true


## Parses a ready condition given as a string or a dictionary.
## Returns {"ready": Dictionary, "error": String}.
static func parse(raw: Variant) -> Dictionary:
	if typeof(raw) == TYPE_DICTIONARY:
		var dict_mode: String = str(raw.get("mode", ""))
		if not (dict_mode in MODES):
			return {"ready": {"mode": "none"}, "error": "unknown ready mode '%s'" % dict_mode}
		if dict_mode == "signal" and (str(raw.get("node", "")).is_empty() or str(raw.get("signal", "")).is_empty()):
			return {"ready": {"mode": "none"}, "error": "ready mode 'signal' needs 'node' and 'signal'"}
		return {"ready": raw.duplicate(true), "error": ""}
	if typeof(raw) != TYPE_STRING:
		return {"ready": {"mode": "none"}, "error": "ready must be a string or an object"}
	var parts: PackedStringArray = str(raw).strip_edges().split(":")
	var mode: String = parts[0]
	var numbers := PackedFloat64Array()
	var first_number: int = 1
	var out := {"mode": mode}
	match mode:
		"none":
			return {"ready": out, "error": ""}
		"seconds", "frames":
			pass
		"signal":
			if parts.size() < 3 or parts[1].is_empty() or parts[2].is_empty():
				return {"ready": {"mode": "none"}, "error": "use signal:<node path>:<signal>[:timeout_s]"}
			out["node"] = parts[1]
			out["signal"] = parts[2]
			first_number = 3
		_:
			return {"ready": {"mode": "none"}, "error": "unknown ready mode '%s'" % mode}
	for i in range(first_number, parts.size()):
		if not parts[i].is_valid_float():
			return {"ready": {"mode": "none"}, "error": "'%s' is not a number in '%s'" % [parts[i], str(raw)]}
		numbers.append(parts[i].to_float())
	match mode:
		"seconds":
			if numbers.is_empty():
				return {"ready": {"mode": "none"}, "error": "use seconds:<s>[:timeout_s]"}
			out["seconds"] = numbers[0]
			if numbers.size() > 1:
				out["timeout_s"] = numbers[1]
		"frames":
			out["frames"] = int(numbers[0]) if numbers.size() > 0 else 30
			out["fps_floor"] = numbers[1] if numbers.size() > 1 else 20.0
			if numbers.size() > 2:
				out["timeout_s"] = numbers[2]
		"signal":
			if numbers.size() > 0:
				out["timeout_s"] = numbers[0]
	return {"ready": out, "error": ""}
