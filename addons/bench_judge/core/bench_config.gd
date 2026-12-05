@tool
extends RefCounted
## A benchmark configuration: a named set of overrides applied at runtime
## before the route starts. Given as JSON:
##
##     {
##       "name": "B",
##       "project_settings": {"physics/common/max_physics_steps_per_frame": 4},
##       "autoloads": {"GameSettings": {"shadow_quality": 1}},
##       "viewport": {"msaa_3d": 0, "scaling_3d_scale": 0.75},
##       "cmdline": ["--rendering-method", "mobile"]
##     }
##
## "project_settings" are set with ProjectSettings.set_setting(). Settings
## that the engine reads only at start-up (renderer, driver, window) do not
## change this way: pass those as engine arguments in "cmdline", which the
## editor dock puts on the command line when it starts the game.
## "autoloads" sets properties on autoload nodes (/root/<Name>).
## "viewport" sets properties on the root Viewport.
##
## Every override is checked: an unknown setting, autoload or property is an
## error, and a value that does not read back as set is an error too, so a
## switch that silently does nothing cannot pass as a result.

const SECTIONS := ["project_settings", "autoloads", "viewport"]


## Parses config JSON. Returns {"config": Dictionary, "error": String}.
## Empty text means "no overrides".
static func parse_text(text: String) -> Dictionary:
	if text.strip_edges().is_empty():
		return {"config": {}, "error": ""}
	var json := JSON.new()
	if json.parse(text) != OK:
		return {"config": {}, "error": "JSON error at line %d: %s" % [json.get_error_line(), json.get_error_message()]}
	if typeof(json.data) != TYPE_DICTIONARY:
		return {"config": {}, "error": "the config must be a JSON object"}
	var errors: PackedStringArray = validate(json.data)
	return {"config": json.data, "error": "; ".join(errors)}


## Checks the shape of a config. Returns the list of problems.
static func validate(config: Dictionary) -> PackedStringArray:
	var errors := PackedStringArray()
	for key in config:
		if not (key in SECTIONS or key == "name" or key == "cmdline" or key == "notes"):
			errors.append("unknown key '%s'" % str(key))
	if config.has("name") and typeof(config["name"]) != TYPE_STRING:
		errors.append("'name' must be a string")
	for section in SECTIONS:
		if config.has(section) and typeof(config[section]) != TYPE_DICTIONARY:
			errors.append("'%s' must be an object" % section)
	if typeof(config.get("autoloads", {})) == TYPE_DICTIONARY:
		var autoloads: Dictionary = config.get("autoloads", {})
		for autoload_name in autoloads:
			if typeof(autoloads[autoload_name]) != TYPE_DICTIONARY:
				errors.append("autoloads.%s must be an object of properties" % str(autoload_name))
	if config.has("cmdline"):
		var cmdline: Variant = config["cmdline"]
		if typeof(cmdline) != TYPE_ARRAY:
			errors.append("'cmdline' must be an array of strings")
		else:
			for arg in cmdline:
				if typeof(arg) != TYPE_STRING:
					errors.append("'cmdline' must be an array of strings")
					break
				if arg == "--" or arg == "++" or str(arg).begins_with("--bench-"):
					errors.append("'cmdline' must not contain '%s'" % arg)
	return errors


static func config_name(config: Dictionary, fallback: String) -> String:
	var value: Variant = config.get("name", "")
	return value if typeof(value) == TYPE_STRING and not str(value).is_empty() else fallback


## Engine arguments from "cmdline" as a PackedStringArray.
static func cmdline_args(config: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var raw: Variant = config.get("cmdline", [])
	if typeof(raw) == TYPE_ARRAY:
		for arg in raw:
			out.append(str(arg))
	return out


## Converts a JSON value to the type of the current value. JSON has only
## numbers, strings, bools, arrays and objects, so ints arrive as floats and
## vectors as arrays. Unknown combinations are returned unchanged.
static func coerce(value: Variant, current: Variant) -> Variant:
	var number: bool = typeof(value) == TYPE_INT or typeof(value) == TYPE_FLOAT
	match typeof(current):
		TYPE_INT:
			if number or typeof(value) == TYPE_BOOL:
				return int(value)
		TYPE_FLOAT:
			if number:
				return float(value)
		TYPE_BOOL:
			if typeof(value) == TYPE_BOOL:
				return value
			if number:
				return value != 0
		TYPE_STRING:
			return str(value)
		TYPE_STRING_NAME:
			return StringName(str(value))
		TYPE_VECTOR2:
			if typeof(value) == TYPE_ARRAY and value.size() == 2:
				return Vector2(float(value[0]), float(value[1]))
		TYPE_VECTOR2I:
			if typeof(value) == TYPE_ARRAY and value.size() == 2:
				return Vector2i(int(value[0]), int(value[1]))
		TYPE_VECTOR3:
			if typeof(value) == TYPE_ARRAY and value.size() == 3:
				return Vector3(float(value[0]), float(value[1]), float(value[2]))
		TYPE_COLOR:
			if typeof(value) == TYPE_STRING:
				return Color.from_string(value, current)
			if typeof(value) == TYPE_ARRAY and (value.size() == 3 or value.size() == 4):
				var alpha: float = float(value[3]) if value.size() == 4 else 1.0
				return Color(float(value[0]), float(value[1]), float(value[2]), alpha)
	return value


static func _same(a: Variant, b: Variant) -> bool:
	if typeof(a) == TYPE_FLOAT and typeof(b) == TYPE_FLOAT:
		return is_equal_approx(a, b)
	return typeof(a) == typeof(b) and a == b


static func _set_checked(target: Object, prop: String, value: Variant, label: String, result: Dictionary) -> void:
	if not (prop in target):
		result["errors"].append("%s: no property '%s'" % [label, prop])
		return
	var before: Variant = target.get(prop)
	var wanted: Variant = coerce(value, before)
	target.set(prop, wanted)
	var after: Variant = target.get(prop)
	if not _same(after, wanted):
		result["errors"].append("%s.%s: set to %s but reads back %s" % [label, prop, str(wanted), str(after)])
		return
	result["applied"].append("%s.%s = %s (was %s)" % [label, prop, str(wanted), str(before)])
	result["restore"].append(["object", target, prop, before])


## An empty result for the apply_* functions:
## {"applied": Array of String, "errors": Array of String, "restore": Array}.
## Plain Arrays on purpose: they are shared by reference, so appending
## through the dictionary works (packed arrays would be copied on write).
static func new_result() -> Dictionary:
	return {"applied": [], "errors": [], "restore": []}


static func apply_project_settings(config: Dictionary, result: Dictionary) -> void:
	var settings: Dictionary = config.get("project_settings", {})
	for setting in settings:
		var key: String = str(setting)
		if not ProjectSettings.has_setting(key):
			result["errors"].append("project setting '%s' does not exist" % key)
			continue
		var before: Variant = ProjectSettings.get_setting(key)
		var wanted: Variant = coerce(settings[setting], before)
		ProjectSettings.set_setting(key, wanted)
		var after: Variant = ProjectSettings.get_setting(key)
		if not _same(after, wanted):
			result["errors"].append("project setting '%s': set to %s but reads back %s" % [key, str(wanted), str(after)])
			continue
		result["applied"].append("%s = %s (was %s)" % [key, str(wanted), str(before)])
		result["restore"].append(["project_setting", key, before])


## Sets the configured properties of one autoload node.
static func apply_autoload(autoload_name: String, node: Node, props: Dictionary, result: Dictionary) -> void:
	for prop in props:
		_set_checked(node, str(prop), props[prop], autoload_name, result)


static func apply_viewport(config: Dictionary, root: Node, result: Dictionary) -> void:
	var viewport_props: Dictionary = config.get("viewport", {})
	if viewport_props.is_empty():
		return
	if root == null:
		result["errors"].append("no root viewport")
		return
	for prop in viewport_props:
		_set_checked(root, str(prop), viewport_props[prop], "viewport", result)


## Applies a whole config at once. root is the scene tree's root window.
## Returns a result as described at new_result(); its "restore" list can be
## passed to restore(). The runner applies autoloads one by one instead,
## as they enter the tree (see bench_runner.gd).
static func apply(config: Dictionary, root: Node) -> Dictionary:
	var result: Dictionary = new_result()
	result["errors"] = Array(validate(config))
	if not result["errors"].is_empty():
		return result
	apply_project_settings(config, result)
	var autoloads: Dictionary = config.get("autoloads", {})
	for autoload_name in autoloads:
		var node: Node = root.get_node_or_null(NodePath(str(autoload_name))) if root != null else null
		if node == null:
			result["errors"].append("autoload '%s' not found under /root" % str(autoload_name))
			continue
		apply_autoload(str(autoload_name), node, autoloads[autoload_name], result)
	apply_viewport(config, root, result)
	return result


## Undoes apply(). restore_list is the "restore" array of a result.
static func restore(restore_list: Array) -> void:
	for i in range(restore_list.size() - 1, -1, -1):
		var item: Array = restore_list[i]
		if item[0] == "project_setting":
			ProjectSettings.set_setting(item[1], item[2])
		elif item[0] == "object" and is_instance_valid(item[1]):
			item[1].set(item[2], item[3])
