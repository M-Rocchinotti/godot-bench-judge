@tool
extends RefCounted
## A recorded play route: input events keyed by physics frame, plus marks
## (points where the runner takes a screenshot).
##
## Frame 0 is the first physics tick after the "ready" condition was met.
## The route is stored as JSON:
##     {"format": "bench-judge-route", "version": 1,
##      "physics_ticks_per_second": 60, "length_frames": 660,
##      "ready": {...}, "meta": {...},
##      "marks": [{"frame": 200, "name": "street"}],
##      "events": [{"frame": 0, "event": {"class": "InputEventKey", ...}}]}

const FORMAT := "bench-judge-route"
const VERSION := 1

## Input event classes a route may contain, and the properties stored for each.
const CLASS_PROPS := {
	"InputEventKey": ["device", "keycode", "physical_keycode", "key_label", "unicode", "pressed", "echo",
		"shift_pressed", "ctrl_pressed", "alt_pressed", "meta_pressed"],
	"InputEventMouseButton": ["device", "button_index", "button_mask", "pressed", "double_click", "factor",
		"position", "global_position", "shift_pressed", "ctrl_pressed", "alt_pressed", "meta_pressed"],
	"InputEventMouseMotion": ["device", "button_mask", "position", "global_position", "relative", "velocity",
		"screen_relative", "screen_velocity", "pressure", "shift_pressed", "ctrl_pressed", "alt_pressed", "meta_pressed"],
	"InputEventJoypadButton": ["device", "button_index", "pressed", "pressure"],
	"InputEventJoypadMotion": ["device", "axis", "axis_value"],
	"InputEventAction": ["device", "action", "pressed", "strength"],
	"InputEventScreenTouch": ["device", "index", "position", "pressed", "double_tap"],
	"InputEventScreenDrag": ["device", "index", "position", "relative", "velocity", "pressure"],
}

## How each stored property is written and read back.
const PROP_KINDS := {
	"device": "int", "keycode": "int", "physical_keycode": "int", "key_label": "int", "unicode": "int",
	"button_index": "int", "button_mask": "int", "axis": "int", "index": "int",
	"pressed": "bool", "echo": "bool", "double_click": "bool", "double_tap": "bool",
	"shift_pressed": "bool", "ctrl_pressed": "bool", "alt_pressed": "bool", "meta_pressed": "bool",
	"factor": "float", "pressure": "float", "axis_value": "float", "strength": "float",
	"position": "vec2", "global_position": "vec2", "relative": "vec2", "velocity": "vec2",
	"screen_relative": "vec2", "screen_velocity": "vec2",
	"action": "string",
}

var physics_ticks_per_second: int = 60
var length_frames: int = 0
## The ready condition the route was recorded with (see bench_ready.gd).
var ready: Dictionary = {"mode": "none"}
var meta: Dictionary = {}
## Each item: {"frame": int, "event": Dictionary} (serialised event).
var events: Array[Dictionary] = []
## Each item: {"frame": int, "name": String}.
var marks: Array[Dictionary] = []


func clear() -> void:
	physics_ticks_per_second = 60
	length_frames = 0
	ready = {"mode": "none"}
	meta = {}
	events.clear()
	marks.clear()


## Adds an event at a physics frame. Returns false for unsupported events.
func add_event(frame: int, event: InputEvent) -> bool:
	var data: Dictionary = event_to_dict(event)
	if data.is_empty() or frame < 0:
		return false
	events.append({"frame": frame, "event": data})
	length_frames = maxi(length_frames, frame)
	return true


func add_mark(frame: int, mark_name: String) -> void:
	marks.append({"frame": maxi(frame, 0), "name": mark_name})
	length_frames = maxi(length_frames, frame)


func to_dict() -> Dictionary:
	return {
		"format": FORMAT,
		"version": VERSION,
		"physics_ticks_per_second": physics_ticks_per_second,
		"length_frames": length_frames,
		"ready": ready.duplicate(true),
		"meta": meta.duplicate(true),
		"marks": marks.duplicate(true),
		"events": events.duplicate(true),
	}


func to_json() -> String:
	return JSON.stringify(to_dict(), "\t")


## Replaces this route with the content of a dictionary (as read from JSON).
## Returns "" on success or an error message. Events of unknown classes are
## skipped and counted in meta["skipped_events"].
func load_dict(data: Dictionary) -> String:
	if data.get("format", "") != FORMAT:
		return "Not a route file (format is '%s', expected '%s')." % [str(data.get("format", "")), FORMAT]
	if int(data.get("version", 0)) > VERSION:
		return "Route version %d is newer than this addon supports (%d)." % [int(data.get("version", 0)), VERSION]
	var raw_events: Variant = data.get("events", [])
	var raw_marks: Variant = data.get("marks", [])
	if typeof(raw_events) != TYPE_ARRAY or typeof(raw_marks) != TYPE_ARRAY:
		return "Route 'events' and 'marks' must be arrays."
	clear()
	physics_ticks_per_second = maxi(1, int(data.get("physics_ticks_per_second", 60)))
	var raw_ready: Variant = data.get("ready", {"mode": "none"})
	ready = raw_ready.duplicate(true) if typeof(raw_ready) == TYPE_DICTIONARY else {"mode": "none"}
	var raw_meta: Variant = data.get("meta", {})
	meta = raw_meta.duplicate(true) if typeof(raw_meta) == TYPE_DICTIONARY else {}
	var skipped: int = 0
	var keyed: Array = []
	for i in range(raw_events.size()):
		var item: Variant = raw_events[i]
		if typeof(item) != TYPE_DICTIONARY or typeof(item.get("event")) != TYPE_DICTIONARY:
			skipped += 1
			continue
		var frame: int = int(item.get("frame", -1))
		var ev: Dictionary = item["event"]
		if frame < 0 or not CLASS_PROPS.has(str(ev.get("class", ""))):
			skipped += 1
			continue
		keyed.append([frame, i, ev.duplicate(true)])
	# Stable sort by frame: the original index breaks ties.
	keyed.sort_custom(func(x: Array, y: Array) -> bool: return x[0] < y[0] or (x[0] == y[0] and x[1] < y[1]))
	for k in keyed:
		events.append({"frame": k[0], "event": k[2]})
	for item in raw_marks:
		if typeof(item) == TYPE_DICTIONARY and int(item.get("frame", -1)) >= 0:
			marks.append({"frame": int(item["frame"]), "name": str(item.get("name", "mark"))})
	marks.sort_custom(func(x: Dictionary, y: Dictionary) -> bool: return x["frame"] < y["frame"])
	var longest: int = 0
	if not events.is_empty():
		longest = events[events.size() - 1]["frame"]
	if not marks.is_empty():
		longest = maxi(longest, marks[marks.size() - 1]["frame"])
	length_frames = maxi(int(data.get("length_frames", 0)), longest)
	if skipped > 0:
		meta["skipped_events"] = skipped
	return ""


func load_json(text: String) -> String:
	var json := JSON.new()
	var err: Error = json.parse(text)
	if err != OK:
		return "Route JSON error at line %d: %s" % [json.get_error_line(), json.get_error_message()]
	if typeof(json.data) != TYPE_DICTIONARY:
		return "Route JSON must be an object."
	return load_dict(json.data)


func save_file(path: String) -> Error:
	var dir_err: Error = DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if dir_err != OK and not DirAccess.dir_exists_absolute(path.get_base_dir()):
		return dir_err
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(to_json())
	file.close()
	return OK


## Returns "" on success or an error message.
func load_file(path: String) -> String:
	if not FileAccess.file_exists(path):
		return "Route file not found: %s" % path
	return load_json(FileAccess.get_file_as_string(path))


## Returns the events of the route as InputEvent objects, in order, as
## [[frame, InputEvent], ...]. Events that cannot be rebuilt are left out.
func build_events() -> Array:
	var out: Array = []
	for item in events:
		var ev: InputEvent = dict_to_event(item["event"])
		if ev != null:
			out.append([int(item["frame"]), ev])
	return out


# --- event (de)serialisation ------------------------------------------------

## Serialises an InputEvent to a JSON-safe dictionary. Returns {} for event
## classes a route does not store.
static func event_to_dict(event: InputEvent) -> Dictionary:
	if event == null:
		return {}
	var cls: String = event.get_class()
	if not CLASS_PROPS.has(cls):
		return {}
	var data := {"class": cls}
	for prop in CLASS_PROPS[cls]:
		var value: Variant = event.get(prop)
		if value == null:
			continue  # property not present in this engine version
		match PROP_KINDS[prop]:
			"vec2":
				var v: Vector2 = value
				data[prop] = [v.x, v.y]
			"int":
				data[prop] = int(value)
			"bool":
				data[prop] = bool(value)
			"float":
				data[prop] = float(value)
			_:
				data[prop] = str(value)
	return data


## Rebuilds an InputEvent from event_to_dict() output. Returns null for
## unknown classes. Properties missing from the dictionary keep defaults.
static func dict_to_event(data: Dictionary) -> InputEvent:
	var cls: String = str(data.get("class", ""))
	if not CLASS_PROPS.has(cls):
		return null
	var event: InputEvent = ClassDB.instantiate(cls) as InputEvent
	if event == null:
		return null
	for prop in CLASS_PROPS[cls]:
		if not data.has(prop):
			continue
		var value: Variant = data[prop]
		match PROP_KINDS[prop]:
			"vec2":
				if typeof(value) == TYPE_ARRAY and value.size() == 2:
					event.set(prop, Vector2(float(value[0]), float(value[1])))
			"int":
				event.set(prop, int(value))
			"bool":
				event.set(prop, bool(value))
			"float":
				event.set(prop, float(value))
			_:
				event.set(prop, StringName(str(value)) if prop == "action" else str(value))
	return event
