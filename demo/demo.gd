extends Node3D
## Demo scene for Bench Judge: a camera over a grid of spinning meshes.
##
## WASD moves, Q/E go down/up, hold the right mouse button to look around.
## The meshes are spawned over several frames, like a level that streams
## in, and world_ready is emitted when the last one is in. Use it as the
## ready condition: "signal:/root/Demo:world_ready".

signal world_ready

const MOVE_SPEED := 8.0
const LOOK_SPEED := 0.004
const ROWS_PER_FRAME := 2
const SPACING := 2.5

var _camera: Camera3D = null
var _spinners: Array[Node3D] = []
var _yaw: float = 0.0
var _pitch: float = -0.35
var _spin: bool = true
var _hud: Label = null
var _hud_timer: float = 0.0
var _grid_size: int = 24


func _ready() -> void:
	var shadows: bool = true
	var settings: Node = get_node_or_null("/root/DemoSettings")
	if settings != null:
		_grid_size = int(settings.get("grid_size"))
		shadows = bool(settings.get("shadows"))
		_spin = bool(settings.get("spin"))
	_build_environment(shadows)
	_camera = Camera3D.new()
	_camera.position = Vector3(0.0, 6.0, _grid_size * SPACING * 0.5 + 6.0)
	add_child(_camera)
	_camera.current = true
	_apply_look()
	_build_hud()
	await _spawn_grid()
	world_ready.emit()


func _build_environment(shadows: bool) -> void:
	var sky := Sky.new()
	sky.sky_material = ProceduralSkyMaterial.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	var world := WorldEnvironment.new()
	world.environment = env
	add_child(world)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50.0, -30.0, 0.0)
	sun.shadow_enabled = shadows
	add_child(sun)


func _build_hud() -> void:
	var layer := CanvasLayer.new()
	_hud = Label.new()
	_hud.position = Vector2(12.0, 680.0)
	_hud.add_theme_color_override("font_outline_color", Color(0.0, 0.0, 0.0, 0.8))
	_hud.add_theme_constant_override("outline_size", 4)
	layer.add_child(_hud)
	add_child(layer)


func _spawn_grid() -> void:
	var meshes: Array[Mesh] = [BoxMesh.new(), SphereMesh.new(), TorusMesh.new(), CylinderMesh.new()]
	var materials: Array[StandardMaterial3D] = []
	for i in 6:
		var material := StandardMaterial3D.new()
		material.albedo_color = Color.from_hsv(i / 6.0, 0.55, 0.95)
		material.roughness = 0.35
		material.metallic = 0.2 if i % 2 == 0 else 0.0
		materials.append(material)
	var ground_mesh := PlaneMesh.new()
	ground_mesh.size = Vector2.ONE * (_grid_size * SPACING + 20.0)
	var ground := MeshInstance3D.new()
	ground.mesh = ground_mesh
	add_child(ground)
	var half: float = (_grid_size - 1) * SPACING * 0.5
	for row in _grid_size:
		for col in _grid_size:
			var item := MeshInstance3D.new()
			item.mesh = meshes[(row + col) % meshes.size()]
			item.material_override = materials[(row * 7 + col) % materials.size()]
			item.position = Vector3(col * SPACING - half, 0.8, row * SPACING - half)
			add_child(item)
			_spinners.append(item)
		if row % ROWS_PER_FRAME == ROWS_PER_FRAME - 1:
			await get_tree().process_frame


func _process(delta: float) -> void:
	if _spin:
		for item in _spinners:
			item.rotate_y(delta * 0.8)
	_hud_timer -= delta
	if _hud_timer <= 0.0 and _hud != null:
		_hud_timer = 0.5
		_hud.text = "%d fps   %d meshes   WASD/QE move, right mouse look" % [Engine.get_frames_per_second(), _spinners.size()]


func _physics_process(delta: float) -> void:
	if _camera == null:
		return
	var move := Vector3.ZERO
	if Input.is_physical_key_pressed(KEY_W):
		move.z -= 1.0
	if Input.is_physical_key_pressed(KEY_S):
		move.z += 1.0
	if Input.is_physical_key_pressed(KEY_A):
		move.x -= 1.0
	if Input.is_physical_key_pressed(KEY_D):
		move.x += 1.0
	if Input.is_physical_key_pressed(KEY_E):
		move.y += 1.0
	if Input.is_physical_key_pressed(KEY_Q):
		move.y -= 1.0
	var heading := Basis(Vector3.UP, _yaw)
	_camera.position += heading * move.normalized() * MOVE_SPEED * delta


func _unhandled_input(event: InputEvent) -> void:
	var motion := event as InputEventMouseMotion
	if motion != null and (motion.button_mask & MOUSE_BUTTON_MASK_RIGHT) != 0:
		_yaw -= motion.relative.x * LOOK_SPEED
		_pitch = clampf(_pitch - motion.relative.y * LOOK_SPEED, -1.4, 1.4)
		_apply_look()


func _apply_look() -> void:
	if _camera != null:
		_camera.rotation = Vector3(_pitch, _yaw, 0.0)
