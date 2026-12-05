@tool
extends EditorPlugin
## Bench Judge editor plugin: registers the BenchRecorder and BenchRunner
## autoloads and adds the Bench Judge dock.

const AUTOLOADS := {
	"BenchRecorder": "res://addons/bench_judge/runtime/bench_recorder.gd",
	"BenchRunner": "res://addons/bench_judge/runtime/bench_runner.gd",
}
const DockScript = preload("res://addons/bench_judge/editor/bench_dock.gd")

var _dock: Control = null


func _get_plugin_name() -> String:
	return "Bench Judge"


func _get_plugin_icon() -> Texture2D:
	return load("res://addons/bench_judge/icon.svg") as Texture2D


func _enable_plugin() -> void:
	for autoload_name in AUTOLOADS:
		add_autoload_singleton(autoload_name, AUTOLOADS[autoload_name])
	move_autoloads_to_front()


## Puts BenchRunner, then BenchRecorder, before every other autoload.
## Autoloads run _ready() in list order; the runner has to apply its
## overrides before any other autoload reads its values in _ready().
static func move_autoloads_to_front() -> void:
	var first: int = 0
	var found: bool = false
	for prop in ProjectSettings.get_property_list():
		var key: String = str(prop["name"])
		if key.begins_with("autoload/") and not AUTOLOADS.has(key.trim_prefix("autoload/")):
			var order: int = ProjectSettings.get_order(key)
			first = order if not found else mini(first, order)
			found = true
	if not found:
		return
	var next_order: int = first - AUTOLOADS.size()
	for autoload_name in ["BenchRunner", "BenchRecorder"]:
		ProjectSettings.set_order("autoload/" + autoload_name, next_order)
		next_order += 1
	var err: Error = ProjectSettings.save()
	if err != OK:
		push_error("Bench Judge: cannot save the autoload order: %s" % error_string(err))


func _disable_plugin() -> void:
	for autoload_name in AUTOLOADS:
		remove_autoload_singleton(autoload_name)


func _enter_tree() -> void:
	_dock = DockScript.new()
	_dock.name = "Bench Judge"
	add_control_to_dock(DOCK_SLOT_RIGHT_UL, _dock)


func _exit_tree() -> void:
	if _dock != null:
		remove_control_from_docks(_dock)
		_dock.queue_free()
		_dock = null
