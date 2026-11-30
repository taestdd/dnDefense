class_name WorldView3D
extends Node3D
## 3D 화면: 지형(바닥·바위·코어), 유닛(일꾼·드론), 3인칭 카메라와 조작.
##
## 게임 로직은 여전히 2D 월드(GameWorld, 픽셀 좌표)에서 돈다. 이 노드는 그걸 3D로 보여주고 입력을 넘겨준다.
##   2D 좌표 (x, y) px  ↔  3D 좌표 (x / CELL, 높이, y / CELL)   — 1칸 = 1m
## 바닥에 깔리는 표시(구역색·격자선·적 예상 경로·건설 칸·사거리·입구 이름·폭발)는
## 2D 월드를 SubViewport 에 그려 바닥 바로 위 평면에 텍스처로 붙인다.
##
## 조작 (3인칭)
##   WASD / 방향키   이동 (카메라 방향 기준)        마우스       시점 회전
##   휠              카메라 거리                    Home         시점 원위치
##   Alt (누르는 동안) / ESC   마우스 커서 풀기 → 화면 클릭하면 다시 잡힘
##   건설·수리 키는 GameWorld.handle_input 으로 넘긴다.
## 조준: 화면 중앙(커서가 풀려 있으면 커서)이 바닥에 닿는 곳. 내 캐릭터에서 BUILD_REACH 안으로 당겨진다.

const CELL := float(Balance.CELL_SIZE)
const ROCK_HEIGHT := 1.1
const OVERLAY_HEIGHT := 0.02
const OVERLAY_SCALE := 2          # 2D 오버레이 해상도 배율 (선명도)

const CAM_FOV := 55.0
const CAM_PIVOT_HEIGHT := 1.3     # 캐릭터 머리 근처를 바라본다
const CAM_SHOULDER := 0.6         # 어깨 너머 시점: 오른쪽으로 비켜서 조준점이 캐릭터에 가리지 않게
const CAM_DIST := 6.0
const CAM_MIN_DIST := 3.0
const CAM_MAX_DIST := 22.0        # 멀리 빼면 맵 전체를 내려다볼 수 있다
const CAM_PITCH := 38.0           # 내려다보는 각도 (deg)
const CAM_MIN_PITCH := 12.0       # 이보다 낮으면 바위 벽 속으로 카메라가 들어간다
const CAM_MAX_PITCH := 80.0
const MOUSE_SENS := 0.15          # deg / px
const DRIVE_SEND_EVERY := 0.1     # 입력이 그대로여도 이 간격으로 다시 보낸다 (서버 타임아웃 0.3초)

const COLOR_FLOOR := Color(0.2, 0.22, 0.24)
const COLOR_ROCK := Color(0.32, 0.27, 0.22)
const COLOR_ROCK_TOP := Color(0.25, 0.22, 0.19)
const COLOR_CORE := Color(0.3, 0.75, 1.0)
const COLOR_BG := Color(0.08, 0.09, 0.11)
const COLOR_REPAIR := Color(0.4, 1.0, 0.5)

var world: GameWorld
var grid: BuildGrid

var _camera := Camera3D.new()
var _yaw := 0.0                   # 0 = 북쪽(-z)을 바라봄
var _pitch := CAM_PITCH
var _dist := CAM_DIST
var _pivot := Vector3.ZERO
var _has_pivot := false
var _mouse_released := false      # ESC 로 커서를 풀었는지
var _last_drive := Vector2.ZERO
var _drive_timer := 0.0
var _rocks := MultiMeshInstance3D.new()
var _crystal: MeshInstance3D
var _time := 0.0
var _unit_views: Dictionary = {}  # Unit -> UnitView3D
var _enemy_views: Dictionary = {} # Enemy -> EnemyView3D
var _tower_views: Dictionary = {} # Tower -> TowerView3D
var _log_views: Dictionary = {}   # LogProp -> LogView3D
var _ladder_views: Dictionary = {}  # Ladder -> LadderView3D
var _last_face := 0.0
var _ghost := MeshInstance3D.new()  # 건설 미리보기 (조준한 칸에 반투명 건물)
var _ghost_mat := StandardMaterial3D.new()
var _ui := CanvasLayer.new()
var _crosshair := Control.new()


## 좌표 변환 ------------------------------------------------------------

static func to_3d(pos: Vector2, height: float = 0.0) -> Vector3:
	return Vector3(pos.x / CELL, height, pos.y / CELL)


static func to_2d(pos: Vector3) -> Vector2:
	return Vector2(pos.x, pos.z) * CELL


## 두 점을 잇는 빛줄기 (수리 빔, 탄도선). place_beam 으로 위치를 잡는다.
static func make_beam(color: Color, radius: float) -> MeshInstance3D:
	var cyl := CylinderMesh.new()
	cyl.top_radius = radius
	cyl.bottom_radius = radius
	cyl.height = 1.0
	cyl.radial_segments = 6
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color = Color(color, 0.85)
	cyl.material = mat
	var beam := MeshInstance3D.new()
	beam.mesh = cyl
	beam.top_level = true   # 부모의 회전과 상관없이 월드 좌표로 놓는다
	beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	beam.visible = false
	return beam


static func place_beam(beam: MeshInstance3D, from: Vector3, to: Vector3) -> void:
	var d := to - from
	var length := d.length()
	if length < 0.01:
		return
	# 원기둥의 Y축을 from→to 방향으로
	var y := d / length
	var x := y.cross(Vector3.UP if absf(y.y) < 0.99 else Vector3.RIGHT).normalized()
	var z := x.cross(y)
	beam.global_transform = Transform3D(Basis(x, y * length, z), (from + to) * 0.5)


## 2D 월드를 받아 3D 화면을 꾸민다. viewport 는 2D 월드가 그려지는 SubViewport.
func setup(game_world: GameWorld, viewport: SubViewport) -> void:
	world = game_world
	grid = game_world.grid
	world.aim_pos_provider = aim_world_pos
	_build_environment()
	_build_terrain()
	_build_core()
	_build_overlay(viewport)
	_build_ui()
	_build_ghost()
	_camera.fov = CAM_FOV
	_camera.current = true
	add_child(_camera)
	_update_camera(0.0)
	grid.grid_changed.connect(_rebuild_rocks)


func _exit_tree() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	# 게임을 시작하지 않고 나가면 setup 에서 붙이지 못한 노드가 남는다
	for n: Node in [_camera, _rocks, _crosshair, _ui, _ghost]:
		if is_instance_valid(n) and n.get_parent() == null:
			n.free()


## 조준 위치 (2D 월드 좌표, px). 내 캐릭터에서 BUILD_REACH 안으로 당긴다.
func aim_world_pos() -> Vector2:
	var vp := get_viewport()
	var screen := vp.get_visible_rect().size * 0.5
	if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
		screen = vp.get_mouse_position()
	var hit = Plane(Vector3.UP, 0.0).intersects_ray(_camera.project_ray_origin(screen), _camera.project_ray_normal(screen))
	var me := world.my_worker()
	if hit == null:
		# 하늘을 보고 있으면 캐릭터 앞쪽 끝
		return me.position + _forward_2d() * Balance.BUILD_REACH if me else Vector2(-1e6, -1e6)
	var p := to_2d(hit)
	if me:
		p = me.position + (p - me.position).limit_length(Balance.BUILD_REACH)
	return p


## 카메라가 바라보는 수평 방향 (2D 월드, 단위 벡터)
func _forward_2d() -> Vector2:
	var y := deg_to_rad(_yaw)
	return Vector2(-sin(y), -cos(y))


func _right_2d() -> Vector2:
	var y := deg_to_rad(_yaw)
	return Vector2(cos(y), -sin(y))


# ---------------------------------------------------------------- 만들기

func _map_size() -> Vector2:
	return Vector2(grid.size)


func _build_environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = COLOR_BG
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.55, 0.6, 0.7)
	env.ambient_light_energy = 0.45
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-55.0, -35.0, 0.0)
	sun.light_energy = 1.1
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 80.0
	add_child(sun)


func _build_terrain() -> void:
	var size := _map_size()
	var floor_mesh := PlaneMesh.new()
	floor_mesh.size = size
	var floor_mat := StandardMaterial3D.new()
	floor_mat.albedo_color = COLOR_FLOOR
	floor_mat.roughness = 0.95
	floor_mesh.material = floor_mat
	var floor_node := MeshInstance3D.new()
	floor_node.name = "Floor"
	floor_node.mesh = floor_mesh
	floor_node.position = Vector3(size.x * 0.5, 0.0, size.y * 0.5)
	add_child(floor_node)

	var box := BoxMesh.new()
	box.size = Vector3(1.0, ROCK_HEIGHT, 1.0)
	var rock_mat := StandardMaterial3D.new()
	rock_mat.vertex_color_use_as_albedo = true   # 칸마다 색은 MultiMesh 인스턴스 색으로
	rock_mat.roughness = 1.0
	box.material = rock_mat
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = box
	_rocks.name = "Rocks"
	_rocks.multimesh = mm
	add_child(_rocks)
	_rebuild_rocks()


## 바위 칸이 바뀌면(7라운드 입구 붕괴) 다시 쌓는다.
## 바닥에 닿은 바위는 높게, 안쪽 바위는 조금 낮고 어둡게 해서 길 가장자리가 잘 보이게 한다.
func _rebuild_rocks() -> void:
	var cells := grid.rock_cells()
	var mm := _rocks.multimesh
	mm.instance_count = cells.size()
	for i in cells.size():
		var c: Vector2i = cells[i]
		var edge := _touches_floor(c)
		var h := ROCK_HEIGHT if edge else ROCK_HEIGHT * 0.8
		# 칸마다 살짝 높이를 달리해 덜 밋밋하게 (칸 좌표로 정해서 모든 피어가 같다)
		h += (float(posmod(hash(c), 100)) / 100.0 - 0.5) * 0.15
		var basis := Basis.from_scale(Vector3(1.0, h / ROCK_HEIGHT, 1.0))
		mm.set_instance_transform(i, Transform3D(basis, Vector3(c.x + 0.5, h * 0.5, c.y + 0.5)))
		mm.set_instance_color(i, COLOR_ROCK if edge else COLOR_ROCK_TOP)


func _touches_floor(c: Vector2i) -> bool:
	for d in [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN,
			Vector2i(1, 1), Vector2i(-1, 1), Vector2i(1, -1), Vector2i(-1, -1)]:
		var n: Vector2i = c + d
		if n.x >= 0 and n.y >= 0 and n.x < grid.size.x and n.y < grid.size.y and not grid.is_rock(n):
			return true
	return false


## 코어: 받침대 + 떠서 도는 수정
func _build_core() -> void:
	var center := to_3d(grid.core_center())
	var base := MeshInstance3D.new()
	base.name = "CoreBase"
	var base_mesh := CylinderMesh.new()
	base_mesh.top_radius = 0.85
	base_mesh.bottom_radius = 1.0
	base_mesh.height = 0.3
	var base_mat := StandardMaterial3D.new()
	base_mat.albedo_color = Color(0.25, 0.3, 0.36)
	base_mesh.material = base_mat
	base.mesh = base_mesh
	base.position = center + Vector3(0, 0.15, 0)
	add_child(base)

	_crystal = MeshInstance3D.new()
	_crystal.name = "CoreCrystal"
	var crystal_mesh := SphereMesh.new()   # 세로로 늘린 8면 구 = 수정 모양
	crystal_mesh.radial_segments = 4
	crystal_mesh.rings = 2
	crystal_mesh.radius = 0.45
	crystal_mesh.height = 1.4
	var crystal_mat := StandardMaterial3D.new()
	crystal_mat.albedo_color = COLOR_CORE
	crystal_mat.emission_enabled = true
	crystal_mat.emission = COLOR_CORE
	crystal_mat.emission_energy_multiplier = 1.5
	crystal_mesh.material = crystal_mat
	_crystal.mesh = crystal_mesh
	_crystal.position = center + Vector3(0, 1.2, 0)
	add_child(_crystal)

	var glow := OmniLight3D.new()
	glow.light_color = COLOR_CORE
	glow.light_energy = 1.5
	glow.omni_range = 4.0
	glow.position = center + Vector3(0, 1.0, 0)
	add_child(glow)


## 아직 3D로 옮기지 않은 2D 그림을 바닥 위 평면에 붙인다.
func _build_overlay(viewport: SubViewport) -> void:
	var size := _map_size()
	viewport.size = Vector2i(size * CELL) * OVERLAY_SCALE
	viewport.canvas_transform = Transform2D.IDENTITY.scaled(Vector2.ONE * OVERLAY_SCALE)
	var mesh := PlaneMesh.new()
	mesh.size = size
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_texture = viewport.get_texture()
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	mesh.material = mat
	var plane := MeshInstance3D.new()
	plane.name = "Overlay2D"
	plane.mesh = mesh
	plane.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	plane.position = Vector3(size.x * 0.5, OVERLAY_HEIGHT, size.y * 0.5)
	add_child(plane)




func _build_ghost() -> void:
	var box := BoxMesh.new()
	_ghost_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_ghost_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	box.material = _ghost_mat
	_ghost.mesh = box
	_ghost.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_ghost.visible = false
	add_child(_ghost)


func _update_ghost() -> void:
	var cell := grid.hover_cell()
	_ghost.visible = world.build_type != "" and cell != BuildGrid.NO_CELL
	if not _ghost.visible:
		return
	var h := {"wall": TowerView3D.WALL_HEIGHT, "turret": TowerView3D.TURRET_BASE_HEIGHT + 0.4, "trap": 0.12}.get(world.build_type, 1.0) as float
	(_ghost.mesh as BoxMesh).size = Vector3(0.96, h, 0.96)
	_ghost.position = Vector3(cell.x + 0.5, h * 0.5, cell.y + 0.5)
	var ok := grid.hover_ok()
	_ghost_mat.albedo_color = Color(0.3, 1.0, 0.4, 0.35) if ok else Color(1.0, 0.25, 0.25, 0.35)


func _build_ui() -> void:
	_ui.layer = 1
	add_child(_ui)
	_crosshair.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_crosshair.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_crosshair.draw.connect(_draw_crosshair)
	_ui.add_child(_crosshair)


## 조준점 + 건설 모드일 때 가격
func _draw_crosshair() -> void:
	if not GameState.running:
		return
	var font := ThemeDB.fallback_font
	var c := _crosshair.size * 0.5
	if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
		c = _crosshair.get_local_mouse_position()
	else:
		var col := Color(1, 1, 1, 0.85)
		for d in [Vector2.LEFT, Vector2.RIGHT, Vector2.UP, Vector2.DOWN]:
			_crosshair.draw_line(c + d * 4.0, c + d * 11.0, Color(0, 0, 0, 0.5), 3.0)
			_crosshair.draw_line(c + d * 4.0, c + d * 11.0, col, 1.5)
	if world.build_type != "":
		var text := "%dG" % world.hover_cost + (" (지원 +50%)" if world.hover_support else "")
		var color := Color(1, 0.9, 0.5) if world.hover_support else Color.WHITE
		_crosshair.draw_string_outline(font, c + Vector2(16, 24), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 15, 4, Color(0, 0, 0, 0.8))
		_crosshair.draw_string(font, c + Vector2(16, 24), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 15, color)


# ---------------------------------------------------------------- 카메라

## 내 캐릭터를 부드럽게 따라가며, 피벗 뒤쪽 위에서 바라본다.
func _update_camera(delta: float) -> void:
	var me := world.my_worker() if world else null
	var target := Vector3(grid.size.x * 0.5, 0.0, grid.size.y * 0.5) if grid else Vector3.ZERO
	if me:
		target = to_3d(me.position)
	target.y = CAM_PIVOT_HEIGHT
	if not _has_pivot or delta <= 0.0:
		_pivot = target
		_has_pivot = me != null
	else:
		_pivot = _pivot.lerp(target, 1.0 - exp(-14.0 * delta))
	var pitch := deg_to_rad(_pitch)
	var yaw := deg_to_rad(_yaw)
	var offset := Vector3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch)) * _dist
	# 멀리 뺄수록(내려다볼수록) 어깨 오프셋은 줄인다
	var r := _right_2d() * CAM_SHOULDER * clampf(1.0 - (_dist - CAM_DIST) / (CAM_MAX_DIST - CAM_DIST), 0.0, 1.0)
	var look := _pivot + Vector3(r.x, 0.0, r.y)
	_camera.look_at_from_position(look + offset, look, Vector3.UP)


func _reset_view() -> void:
	_pitch = CAM_PITCH
	_dist = CAM_DIST


# ---------------------------------------------------------------- 매 프레임

func _process(delta: float) -> void:
	if _crystal:
		_time += delta
		_crystal.rotation.y = _time * 0.8
		_crystal.position.y = 1.2 + sin(_time * 2.0) * 0.08
	if not visible or world == null:
		return
	_update_mouse_mode()
	_sync_units(delta)
	_update_camera(delta)
	_sync_towers(delta)
	_sync_logs(delta)
	_sync_ladders(delta)
	_update_ghost()
	_crosshair.queue_redraw()


func _physics_process(delta: float) -> void:
	if not visible or world == null or not GameState.running:
		return
	var dir := Vector2.ZERO
	if not _typing():
		var fwd := Input.get_action_strength("ui_up") - Input.get_action_strength("ui_down")
		var side := Input.get_action_strength("ui_right") - Input.get_action_strength("ui_left")
		if Input.is_physical_key_pressed(KEY_W): fwd += 1.0
		if Input.is_physical_key_pressed(KEY_S): fwd -= 1.0
		if Input.is_physical_key_pressed(KEY_D): side += 1.0
		if Input.is_physical_key_pressed(KEY_A): side -= 1.0
		dir = (_forward_2d() * clampf(fwd, -1, 1) + _right_2d() * clampf(side, -1, 1)).limit_length(1.0)
	# 카메라 방향도 같이 보낸다 (통나무를 들면 캐릭터가 이쪽을 본다)
	var face := _forward_2d().angle()
	_drive_timer -= delta
	var turned := absf(angle_difference(face, _last_face)) > 0.01
	if dir != _last_drive or turned or (_drive_timer <= 0.0 and dir != Vector2.ZERO):
		_last_drive = dir
		_last_face = face
		_drive_timer = DRIVE_SEND_EVERY
		world.request_drive.rpc_id(1, dir, face)


## 커서는 게임 중 기본으로 잡아 두고(시점 회전), 창이 뜨거나 Alt/ESC 면 풀어 준다.
func _update_mouse_mode() -> void:
	var capture := (GameState.running and not _mouse_released and not _modal_open()
		and not Input.is_key_pressed(KEY_ALT) and get_window().has_focus())
	var want := Input.MOUSE_MODE_CAPTURED if capture else Input.MOUSE_MODE_VISIBLE
	if Input.mouse_mode != want:
		Input.mouse_mode = want


func _modal_open() -> bool:
	for node in get_tree().get_nodes_in_group("modal_ui"):
		if node.is_open():
			return true
	return false


## 입력칸(IP 입력 등)에 포커스가 있으면 이동 키를 무시
func _typing() -> bool:
	return get_viewport().gui_get_focus_owner() is LineEdit


func _unhandled_input(event: InputEvent) -> void:
	if not visible or world == null:
		return
	var captured := Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
	var motion := event as InputEventMouseMotion
	if motion:
		if captured:
			_yaw = fmod(_yaw - motion.relative.x * MOUSE_SENS, 360.0)
			_pitch = clampf(_pitch + motion.relative.y * MOUSE_SENS, CAM_MIN_PITCH, CAM_MAX_PITCH)
			get_viewport().set_input_as_handled()
		return
	var mb := event as InputEventMouseButton
	if mb:
		if mb.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
			if mb.pressed:
				var f := 0.9 if mb.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0 / 0.9
				_dist = clampf(_dist * f, CAM_MIN_DIST, CAM_MAX_DIST)
			get_viewport().set_input_as_handled()
			return
		# ESC 로 커서를 풀었으면, 화면을 클릭해 다시 잡는다 (그 클릭은 건설·수리에 쓰지 않음)
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT and _mouse_released and not Input.is_key_pressed(KEY_ALT):
			_mouse_released = false
			get_viewport().set_input_as_handled()
			return
	var key := event as InputEventKey
	if key and key.pressed and not key.echo and key.keycode == KEY_HOME:
		_reset_view()
		get_viewport().set_input_as_handled()
		return
	if world.handle_input(event):
		get_viewport().set_input_as_handled()
		return
	if key and key.pressed and not key.echo and key.keycode == KEY_ESCAPE:
		_mouse_released = true
		get_viewport().set_input_as_handled()


# ---------------------------------------------------------------- 유닛

## 2D 유닛마다 3D 모습을 하나씩 붙여 위치·방향·수리 이펙트를 따라가게 한다.
func _sync_units(delta: float) -> void:
	for u in _unit_views.keys():
		if not is_instance_valid(u) or not u.is_inside_tree():
			_unit_views[u].queue_free()
			_unit_views.erase(u)
	for node in get_tree().get_nodes_in_group("units"):
		var u := node as Unit
		if u == null:
			continue
		var view: UnitView3D = _unit_views.get(u)
		if view == null:
			view = UnitView3D.new()
			view.setup(u)
			add_child(view)
			_unit_views[u] = view
		view.follow(delta, _camera)

	for e in _enemy_views.keys():
		if not is_instance_valid(e) or not e.is_inside_tree() or not e.is_alive():
			_enemy_views[e].vanish()
			_enemy_views.erase(e)
	for node in get_tree().get_nodes_in_group("enemies"):
		var e := node as Enemy
		if e == null or not e.is_alive() or _enemy_views.has(e):
			continue
		var ev := EnemyView3D.new()
		add_child(ev)
		ev.setup(e)
		_enemy_views[e] = ev
	for e in _enemy_views:
		_enemy_views[e].follow(delta, _camera)


# ---------------------------------------------------------------- 건물

func _sync_towers(delta: float) -> void:
	for t in _tower_views.keys():
		if not is_instance_valid(t) or not t.is_inside_tree() or not t.is_alive():
			_tower_views[t].crumble()
			_tower_views.erase(t)
	for t: Tower in grid.towers.values():
		if not is_instance_valid(t) or not t.is_alive() or _tower_views.has(t):
			continue
		var tv := TowerView3D.new()
		add_child(tv)
		tv.setup(t)
		_tower_views[t] = tv
	for t in _tower_views:
		_tower_views[t].follow(delta, _camera)


# ---------------------------------------------------------------- 통나무

func _sync_logs(delta: float) -> void:
	# E 로 들 수 있는 통나무를 강조한다 (내가 이미 들고 있으면 없음)
	var me := world.my_worker()
	var target: LogProp = null
	if me and world.log_held_by(me.owner_peer) == null and world.knockable_ladder(me) == null:
		target = world.grabbable_log(me)
	for p in world.logs():
		if not _log_views.has(p):
			var lv := LogView3D.new()
			add_child(lv)
			lv.setup(p)
			_log_views[p] = lv
	for p in _log_views.keys():
		if not is_instance_valid(p):
			_log_views[p].queue_free()
			_log_views.erase(p)
		else:
			_log_views[p].set_highlight(p == target)
			_log_views[p].follow(delta, _camera)


# ---------------------------------------------------------------- 사다리

func _sync_ladders(delta: float) -> void:
	var me := world.my_worker()
	var target: Ladder = null
	if me and world.log_held_by(me.owner_peer) == null:
		target = world.knockable_ladder(me)
	for l in world.ladders():
		if not _ladder_views.has(l):
			var lv := LadderView3D.new()
			add_child(lv)
			lv.setup(l)
			_ladder_views[l] = lv
	for l in _ladder_views.keys():
		if not is_instance_valid(l) or l.gone:
			_ladder_views[l].topple()
			_ladder_views.erase(l)
		else:
			_ladder_views[l].set_highlight(l == target)
			_ladder_views[l].follow(delta, _camera)
