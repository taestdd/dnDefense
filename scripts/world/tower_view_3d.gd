class_name TowerView3D
extends Node3D
## 건물 하나(벽·포탑·함정)의 3D 모습. 2D Tower 의 HP·포대·발사를 매 프레임 따라간다.
## 칸 하나 = 1m. 주인 색은 아래 띠와 윗면 테두리로 보여 준다.
##
## 연출: 지을 때 땅에서 솟아오름 / 맞으면 흔들림 / HP가 낮을수록 어두워지고 금이 감 /
##       포탑은 머리를 표적 쪽으로 돌리고 쏠 때 반동·불꽃·탄도선 / 부서지면 무너져 내림

const WALL_HEIGHT := 1.0
const TURRET_BASE_HEIGHT := 0.55
const MOUNT_HEIGHT := WALL_HEIGHT     # 벽 위 포대의 머리 높이
const SHOT_SEC := 0.08
const RISE_SEC := 0.25
const HIT_SHAKE_SEC := 0.2

var tower: Tower
var _body := Node3D.new()          # 흔들림·솟아오름을 적용하는 부분
var _main_mat: StandardMaterial3D  # HP 에 따라 어두워지는 몸통 재질
var _main_color := Color.WHITE
var _cracks: Array[MeshInstance3D] = []
var _head: Node3D                  # 포탑 머리 (포대 포함)
var _barrel: Node3D
var _flash: MeshInstance3D
var _tracer: MeshInstance3D
var _hp_bar := HpBar3D.new()
var _has_mount := false
var _age := 0.0
var _last_hit := -INF


func setup(t: Tower) -> void:
	tower = t
	var color_idx: int = Net.players.get(t.owner_peer, {}).get("color", 0)
	var owner_color: Color = Balance.PLAYER_COLORS[color_idx]
	add_child(_body)
	match t.type_id:
		"wall": _build_wall(owner_color)
		"turret": _build_turret(owner_color)
		"trap": _build_trap(owner_color)
	if t.max_hp > 0.0:
		var top := WALL_HEIGHT if t.is_wall() else TURRET_BASE_HEIGHT + 0.45
		_hp_bar.setup(0.8, 0.08, top + 0.35)
		add_child(_hp_bar)
	_tracer = WorldView3D.make_beam(Color(1.0, 0.95, 0.6), 0.025)
	add_child(_tracer)
	position = WorldView3D.to_3d(t.position)
	_last_hit = t.last_hit_sec


# ---------------------------------------------------------------- 모델

func _part(m: PrimitiveMesh, color: Color, pos: Vector3, parent: Node3D = null, emission := 0.0) -> MeshInstance3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = 0.85
	if emission > 0.0:
		mat.emission_enabled = true
		mat.emission = color
		mat.emission_energy_multiplier = emission
	m.material = mat
	var mi := MeshInstance3D.new()
	mi.mesh = m
	mi.position = pos
	(parent if parent else _body).add_child(mi)
	return mi


func _box(size: Vector3, color: Color, pos: Vector3, parent: Node3D = null) -> MeshInstance3D:
	var m := BoxMesh.new()
	m.size = size
	return _part(m, color, pos, parent)


func _cyl(r_top: float, r_bottom: float, h: float, color: Color, pos: Vector3, parent: Node3D = null) -> MeshInstance3D:
	var m := CylinderMesh.new()
	m.top_radius = r_top
	m.bottom_radius = r_bottom
	m.height = h
	m.radial_segments = 12
	return _part(m, color, pos, parent)


## 벽: 돌 블록 + 윗면 성가퀴 + 주인 색 띠
func _build_wall(owner_color: Color) -> void:
	var stone: Color = tower.data["color"]
	var main := _box(Vector3(0.96, WALL_HEIGHT * 0.85, 0.96), stone, Vector3(0, WALL_HEIGHT * 0.425, 0))
	_main_mat = (main.mesh as BoxMesh).material
	_main_color = stone
	# 위쪽 성가퀴 4개
	for x in [-0.3, 0.3]:
		for z in [-0.3, 0.3]:
			_box(Vector3(0.3, WALL_HEIGHT * 0.15, 0.3), stone.lightened(0.08), Vector3(x, WALL_HEIGHT * 0.925, z))
	# 주인 색 띠 (아래쪽)
	_box(Vector3(0.98, 0.08, 0.98), owner_color, Vector3(0, 0.08, 0))
	_build_cracks(WALL_HEIGHT * 0.85)


## 포탑: 주인 색 받침 + 도는 머리와 포신
func _build_turret(owner_color: Color) -> void:
	var gold: Color = tower.data["color"]
	var base := _box(Vector3(0.9, TURRET_BASE_HEIGHT, 0.9), Color(0.35, 0.36, 0.4), Vector3(0, TURRET_BASE_HEIGHT * 0.5, 0))
	_main_mat = (base.mesh as BoxMesh).material
	_main_color = Color(0.35, 0.36, 0.4)
	_box(Vector3(0.92, 0.08, 0.92), owner_color, Vector3(0, 0.08, 0))
	_build_cracks(TURRET_BASE_HEIGHT)
	_build_head(gold, TURRET_BASE_HEIGHT)


## 회전하는 포탑 머리 (포탑과 벽 위 포대 공용). +X 가 앞.
func _build_head(color: Color, height: float) -> void:
	_head = Node3D.new()
	_head.position.y = height
	_body.add_child(_head)
	_cyl(0.32, 0.36, 0.12, color.darkened(0.3), Vector3(0, 0.06, 0), _head)
	var dome := SphereMesh.new()
	dome.radius = 0.28
	dome.height = 0.28
	dome.is_hemisphere = true
	_part(dome, color, Vector3(0, 0.12, 0), _head)
	_barrel = Node3D.new()
	_barrel.position = Vector3(0.1, 0.22, 0)
	_head.add_child(_barrel)
	var tube := _cyl(0.06, 0.07, 0.5, Color(0.25, 0.25, 0.28), Vector3(0.25, 0, 0), _barrel)
	tube.rotation.z = -PI * 0.5
	_flash = _part(SphereMesh.new(), Color(1.0, 0.85, 0.4), Vector3(0.55, 0, 0), _barrel, 4.0)
	(_flash.mesh as SphereMesh).radius = 0.1
	(_flash.mesh as SphereMesh).height = 0.2
	_flash.visible = false
	_flash.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


## 함정: 바닥에 깔린 판 + 가시. 길을 막지 않으므로 낮게.
func _build_trap(owner_color: Color) -> void:
	var purple: Color = tower.data["color"]
	_box(Vector3(0.84, 0.05, 0.84), owner_color.darkened(0.2), Vector3(0, 0.025, 0))
	_box(Vector3(0.74, 0.06, 0.74), purple, Vector3(0, 0.05, 0))
	for x in [-0.22, 0.0, 0.22]:
		for z in [-0.22, 0.0, 0.22]:
			_cyl(0.0, 0.05, 0.16, purple.lightened(0.35), Vector3(x, 0.16, z))


## 금 간 자국: HP 가 낮아질수록 하나씩 보인다
func _build_cracks(height: float) -> void:
	var dark := Color(0.08, 0.07, 0.06)
	var spots := [
		[Vector3(0.485, height * 0.6, 0.1), Vector3(0.0, 0.0, 0.5)],
		[Vector3(-0.15, height * 0.35, 0.485), Vector3(0.0, PI * 0.5, -0.6)],
		[Vector3(-0.485, height * 0.7, -0.2), Vector3(0.0, 0.0, -0.4)],
		[Vector3(0.2, height * 0.5, -0.485), Vector3(0.0, PI * 0.5, 0.7)],
	]
	for s in spots:
		var crack := _box(Vector3(0.02, height * 0.45, 0.05), dark, s[0])
		crack.rotation = s[1]
		crack.visible = false
		_cracks.append(crack)


# ---------------------------------------------------------------- 매 프레임

func follow(delta: float, camera: Camera3D) -> void:
	_age += delta
	# 지을 때 땅에서 솟아오른다
	var rise := clampf(_age / RISE_SEC, 0.0, 1.0)
	_body.scale = Vector3(1.0, lerpf(0.05, 1.0, ease(rise, 0.4)), 1.0)

	# 벽 위 포대 (카드 효과로 나중에 붙는다)
	if tower.mounted and not _has_mount:
		_has_mount = true
		_build_head(Balance.TOWERS["turret"]["color"], MOUNT_HEIGHT)

	# 맞으면 잠깐 흔들린다
	if tower.last_hit_sec > _last_hit:
		_last_hit = tower.last_hit_sec
	var since_hit := Tower._now() - _last_hit
	if since_hit < HIT_SHAKE_SEC:
		var k := (1.0 - since_hit / HIT_SHAKE_SEC) * 0.05
		_body.position = Vector3(randf_range(-k, k), 0.0, randf_range(-k, k))
	else:
		_body.position = Vector3.ZERO

	# HP 가 낮을수록 어둡고 금이 간다
	if tower.max_hp > 0.0:
		var ratio := clampf(tower.hp / tower.max_hp, 0.0, 1.0)
		if _main_mat:
			_main_mat.albedo_color = _main_color.lerp(_main_color.darkened(0.55), 1.0 - ratio)
		for i in _cracks.size():
			_cracks[i].visible = ratio < 0.8 - i * 0.2
		_hp_bar.update(ratio, camera)

	# 포탑: 표적 쪽으로 머리를 돌리고, 쏠 때 반동·불꽃·탄도선
	var since_shot := (Time.get_ticks_msec() - tower.shot_fx_msec) / 1000.0
	if _head:
		if tower.shot_fx_target != Vector2.ZERO:
			var want := -tower.shot_fx_target.angle()
			_head.rotation.y = lerp_angle(_head.rotation.y, want, 1.0 - exp(-20.0 * delta))
		var recoil := 0.0
		if since_shot < 0.15:
			recoil = sin(since_shot / 0.15 * PI) * 0.1
		_barrel.position.x = 0.1 - recoil
		_flash.visible = since_shot < SHOT_SEC
	_tracer.visible = _head != null and since_shot < SHOT_SEC
	if _tracer.visible:
		var from := _flash.global_position
		WorldView3D.place_beam(_tracer, from, WorldView3D.to_3d(tower.position + tower.shot_fx_target, 0.5))


## 부서지면 바로 지우지 않고 무너져 내린다.
func crumble() -> void:
	_hp_bar.visible = false
	_tracer.visible = false
	var tw := create_tween().set_parallel()
	tw.tween_property(_body, "scale", Vector3(1.15, 0.02, 1.15), 0.35).set_ease(Tween.EASE_IN)
	tw.tween_property(_body, "rotation", Vector3(randf_range(-0.2, 0.2), 0.0, randf_range(-0.2, 0.2)), 0.35)
	tw.chain().tween_callback(queue_free)
