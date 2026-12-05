@tool
extends RefCounted
## The run spec: everything one benchmark run needs, given to the game as a
## JSON file with --bench-spec=<path>. Missing keys take the defaults below.
##
##     {
##       "route": "res://bench/routes/demo.route.json",
##       "out_dir": "user://bench/sessions/20261205-101500/A-1",
##       "label": "A-1",
##       "config": {"name": "A", "autoloads": {"DemoSettings": {"grid_size": 24}}},
##       "ready": "signal:/root/Demo:world_ready",
##       "warmup_s": 3.0
##     }

const Config = preload("res://addons/bench_judge/core/bench_config.gd")
const Ready = preload("res://addons/bench_judge/core/bench_ready.gd")

const DEFAULTS := {
	"route": "",
	"out_dir": "user://bench/last",
	"label": "run",
	"config": {},
	"ready": null,  # null: use the ready condition stored in the route
	"warmup_s": 3.0,  # seconds after ready that are replayed but not measured
	"tail_s": 0.5,  # seconds measured after the last route frame
	"duration_s": 0.0,  # > 0: measure this long instead of the route length
	"max_s": 900.0,  # hard limit for the whole run
	"vsync": false,
	"max_fps": 0,
	"seed": -1,  # >= 0: call seed() with it when the route starts
	"screenshots": true,
	"window_s": 5.0,
	"budgets_ms": [33.3, 16.7],
	"quit_when_done": true,
}

const _NUMBERS := ["warmup_s", "tail_s", "duration_s", "max_s", "window_s"]
const _INTS := ["max_fps", "seed"]
const _BOOLS := ["vsync", "screenshots", "quit_when_done"]
const _STRINGS := ["route", "out_dir", "label"]


## Merges a raw spec over the defaults and checks it.
## Returns {"spec": Dictionary, "errors": PackedStringArray}.
static func normalize(raw: Dictionary) -> Dictionary:
	var spec: Dictionary = DEFAULTS.duplicate(true)
	var errors := PackedStringArray()
	for key in raw:
		if not DEFAULTS.has(key):
			errors.append("unknown spec key '%s'" % str(key))
			continue
		var value: Variant = raw[key]
		if key in _NUMBERS:
			if typeof(value) != TYPE_INT and typeof(value) != TYPE_FLOAT:
				errors.append("'%s' must be a number" % key)
				continue
			if float(value) < 0.0:
				errors.append("'%s' must not be negative" % key)
				continue
			spec[key] = float(value)
		elif key in _INTS:
			if typeof(value) != TYPE_INT and typeof(value) != TYPE_FLOAT:
				errors.append("'%s' must be a whole number" % key)
				continue
			spec[key] = int(value)
		elif key in _BOOLS:
			if typeof(value) != TYPE_BOOL:
				errors.append("'%s' must be true or false" % key)
				continue
			spec[key] = value
		elif key in _STRINGS:
			if typeof(value) != TYPE_STRING:
				errors.append("'%s' must be a string" % key)
				continue
			spec[key] = value
		elif key == "config":
			if typeof(value) != TYPE_DICTIONARY:
				errors.append("'config' must be an object")
				continue
			for problem in Config.validate(value):
				errors.append("config: " + problem)
			spec[key] = value.duplicate(true)
		elif key == "ready":
			if value == null:
				spec[key] = null
				continue
			var parsed: Dictionary = Ready.parse(value)
			if not str(parsed["error"]).is_empty():
				errors.append("ready: " + str(parsed["error"]))
				continue
			spec[key] = parsed["ready"]
		elif key == "budgets_ms":
			if typeof(value) != TYPE_ARRAY or value.is_empty():
				errors.append("'budgets_ms' must be a non-empty array of numbers")
				continue
			var budgets: Array = []
			for b in value:
				if (typeof(b) != TYPE_INT and typeof(b) != TYPE_FLOAT) or float(b) <= 0.0:
					errors.append("'budgets_ms' must hold positive numbers")
					budgets.clear()
					break
				budgets.append(float(b))
			if not budgets.is_empty():
				spec[key] = budgets
	if str(spec["route"]).is_empty() and float(spec["duration_s"]) <= 0.0:
		errors.append("give a 'route' or a 'duration_s' above 0")
	if float(spec["window_s"]) <= 0.0:
		errors.append("'window_s' must be above 0")
	return {"spec": spec, "errors": errors}


static func load_file(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"spec": DEFAULTS.duplicate(true), "errors": PackedStringArray(["spec file not found: %s" % path])}
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(path)) != OK:
		var message: String = "spec JSON error at line %d: %s" % [json.get_error_line(), json.get_error_message()]
		return {"spec": DEFAULTS.duplicate(true), "errors": PackedStringArray([message])}
	if typeof(json.data) != TYPE_DICTIONARY:
		return {"spec": DEFAULTS.duplicate(true), "errors": PackedStringArray(["the spec must be a JSON object"])}
	return normalize(json.data)


static func save_file(path: String, spec: Dictionary) -> Error:
	var dir_err: Error = DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if dir_err != OK and not DirAccess.dir_exists_absolute(path.get_base_dir()):
		return dir_err
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(JSON.stringify(spec, "\t"))
	file.close()
	return OK


## Returns the value of "<prefix><value>" in args, or "" when absent.
## Example: find_arg(OS.get_cmdline_user_args(), "--bench-spec=").
static func find_arg(args: PackedStringArray, prefix: String) -> String:
	for arg in args:
		if arg.begins_with(prefix):
			return arg.substr(prefix.length())
	return ""
