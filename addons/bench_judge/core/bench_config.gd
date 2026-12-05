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
## Most engine settings in ProjectSettings are read once at start-up, so
## changing them later does nothing. "project_settings" therefore accepts an
## engine setting only if it has a live counterpart (see LIVE_SETTINGS): the
## value is set on that live object (the root Viewport or Engine) and read
## back from there. Other engine settings are refused; pass those as engine
## arguments in "cmdline", or set the live object through "viewport" or
## "autoloads". The game's own settings (keys outside the engine's
## categories) are stored with ProjectSettings.set_setting(); they only
## matter if the game reads them after BenchRunner has started.
## "autoloads" sets properties on autoload nodes (/root/<Name>).
## "viewport" sets properties on the root Viewport.
##
## Every override is checked: an unknown setting, autoload or property is an
## error, a fractional number for a whole-number property is an error, and a
## value that does not read back from the live object is an error too, so a
## switch that silently does nothing cannot pass as a result.

const SECTIONS := ["project_settings", "autoloads", "viewport"]

## Engine settings that can change while the game runs: the live object
## ("viewport" = root Viewport, "engine" = Engine) and the property that
## really takes the value.
const LIVE_SETTINGS := {
	"rendering/anti_aliasing/quality/msaa_2d": ["viewport", "msaa_2d"],
	"rendering/anti_aliasing/quality/msaa_3d": ["viewport", "msaa_3d"],
	"rendering/anti_aliasing/quality/screen_space_aa": ["viewport", "screen_space_aa"],
	"rendering/anti_aliasing/quality/use_taa": ["viewport", "use_taa"],
	"rendering/anti_aliasing/quality/use_debanding": ["viewport", "use_debanding"],
	"rendering/scaling_3d/mode": ["viewport", "scaling_3d_mode"],
	"rendering/scaling_3d/scale": ["viewport", "scaling_3d_scale"],
	"rendering/scaling_3d/fsr_sharpness": ["viewport", "fsr_sharpness"],
	"rendering/textures/default_filters/texture_mipmap_bias": ["viewport", "texture_mipmap_bias"],
	"rendering/occlusion_culling/use_occlusion_culling": ["viewport", "use_occlusion_culling"],
	"rendering/mesh_lod/lod_change/threshold_pixels": ["viewport", "mesh_lod_threshold"],
	"rendering/lights_and_shadows/positional_shadow/atlas_size": ["viewport", "positional_shadow_atlas_size"],
	"rendering/lights_and_shadows/positional_shadow/atlas_16_bits": ["viewport", "positional_shadow_atlas_16_bits"],
	"physics/common/max_physics_steps_per_frame": ["engine", "max_physics_steps_per_frame"],
	"physics/common/physics_jitter_fix": ["engine", "physics_jitter_fix"],
}

## Top-level categories of the engine's own settings. A key in one of them
## must be in LIVE_SETTINGS; any other key is the game's own setting.
const ENGINE_CATEGORIES := ["application", "audio", "autoload", "compression", "debug", "display",
	"dotnet", "editor", "editor_plugins", "filesystem", "gui", "input", "input_devices",
	"internationalization", "layer_names", "memory", "navigation", "network", "physics",
	"rendering", "threading", "xr"]

const STARTUP_ONLY := "is a startup-only setting, use viewport/autoloads/cmdline"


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
	if typeof(config.get("project_settings", {})) == TYPE_DICTIONARY:
		for setting in config.get("project_settings", {}):
			var key: String = str(setting)
			if is_engine_setting(key) and not LIVE_SETTINGS.has(key):
				errors.append("project setting '%s' %s" % [key, STARTUP_ONLY])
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


## True for keys in one of the engine's own setting categories.
static func is_engine_setting(key: String) -> bool:
	return key.get_slice("/", 0) in ENGINE_CATEGORIES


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


## Returns "" or why value cannot go into a property that now holds current.
## coerce() would cut 1.7 down to 1 for an int property, which would then
## read back as "applied"; a typo must not pass that way.
static func value_problem(value: Variant, current: Variant) -> String:
	if typeof(current) == TYPE_INT and typeof(value) == TYPE_FLOAT and float(value) != floorf(float(value)):
		return "expects a whole number, got %s" % str(value)
	return ""


static func _same(a: Variant, b: Variant) -> bool:
	if typeof(a) == TYPE_FLOAT and typeof(b) == TYPE_FLOAT:
		return is_equal_approx(a, b)
	return typeof(a) == typeof(b) and a == b


## Sets target.prop and reads it back. name is how the override appears in
## the "applied" and "errors" lists.
static func _set_checked(target: Object, prop: String, value: Variant, name: String, result: Dictionary) -> void:
	if not (prop in target):
		result["errors"].append("%s: no property '%s'" % [name, prop])
		return
	var before: Variant = target.get(prop)
	var problem: String = value_problem(value, before)
	if not problem.is_empty():
		result["errors"].append("%s: %s" % [name, problem])
		return
	var wanted: Variant = coerce(value, before)
	target.set(prop, wanted)
	var after: Variant = target.get(prop)
	if not _same(after, wanted):
		result["errors"].append("%s: set to %s but reads back %s" % [name, str(wanted), str(after)])
		return
	result["applied"].append("%s = %s (was %s)" % [name, str(wanted), str(before)])
	result["restore"].append(["object", target, prop, before])


## An empty result for the apply_* functions:
## {"applied": Array of String, "errors": Array of String, "restore": Array}.
## Plain Arrays on purpose: they are shared by reference, so appending
## through the dictionary works (packed arrays would be copied on write).
static func new_result() -> Dictionary:
	return {"applied": [], "errors": [], "restore": []}


## Applies "project_settings". root is the scene tree's root window, the
## live object of the viewport settings in LIVE_SETTINGS.
static func apply_project_settings(config: Dictionary, root: Node, result: Dictionary) -> void:
	var settings: Dictionary = config.get("project_settings", {})
	for setting in settings:
		var key: String = str(setting)
		if not ProjectSettings.has_setting(key):
			result["errors"].append("project setting '%s' does not exist" % key)
			continue
		if LIVE_SETTINGS.has(key):
			var live: Array = LIVE_SETTINGS[key]
			var target: Object = Engine if live[0] == "engine" else root
			if target == null:
				result["errors"].append("project setting '%s': no root viewport" % key)
				continue
			_set_checked(target, live[1], settings[setting], "%s (%s.%s)" % [key, live[0], live[1]], result)
			continue
		if is_engine_setting(key):
			result["errors"].append("project setting '%s' %s" % [key, STARTUP_ONLY])
			continue
		# The game's own setting: storing it is all that can be checked here.
		var before: Variant = ProjectSettings.get_setting(key)
		var problem: String = value_problem(settings[setting], before)
		if not problem.is_empty():
			result["errors"].append("project setting '%s': %s" % [key, problem])
			continue
		var wanted: Variant = coerce(settings[setting], before)
		ProjectSettings.set_setting(key, wanted)
		result["applied"].append("%s = %s (was %s)" % [key, str(wanted), str(before)])
		result["restore"].append(["project_setting", key, before])


## Sets the configured properties of one autoload node.
static func apply_autoload(autoload_name: String, node: Node, props: Dictionary, result: Dictionary) -> void:
	for prop in props:
		_set_checked(node, str(prop), props[prop], "%s.%s" % [autoload_name, str(prop)], result)


static func apply_viewport(config: Dictionary, root: Node, result: Dictionary) -> void:
	var viewport_props: Dictionary = config.get("viewport", {})
	if viewport_props.is_empty():
		return
	if root == null:
		result["errors"].append("no root viewport")
		return
	for prop in viewport_props:
		_set_checked(root, str(prop), viewport_props[prop], "viewport.%s" % str(prop), result)


## Applies a whole config at once. root is the scene tree's root window.
## Returns a result as described at new_result(); its "restore" list can be
## passed to restore(). The runner applies autoloads one by one instead,
## as they enter the tree (see bench_runner.gd).
static func apply(config: Dictionary, root: Node) -> Dictionary:
	var result: Dictionary = new_result()
	result["errors"] = Array(validate(config))
	if not result["errors"].is_empty():
		return result
	apply_project_settings(config, root, result)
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
