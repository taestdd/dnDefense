class_name EnemyView3D
extends Node3D
## 적 하나의 3D 모습. 2D Enemy 의 위치·체력·땅속 상태·공격을 매 프레임 따라간다.
## 모델은 +X 를 앞으로 만든다. 방향은 복제되지 않으므로 움직인 방향(공격 중이면 맞은 곳)으로 정한다.
## 크기는 종류별 radius(px)를 m로 바꾼 값 r 을 기준으로 한다.

const ATTACK_ANIM_SEC := 0.18
const TRACER_SEC := 0.12
const SNAP_DIST := 1.5          # 이보다 멀리 한 번에 움직이면(도약·땅속 이동) 따라가지 않고 순간 이동
const BURROW_DEPTH := 2.5

var enemy: Enemy
var _r := 0.25
var _model: Node3D        # 공격 시 앞으로 튀어나가고, 걸을 때 흔들리는 부분
var _hp_root := Node3D.new()
var _hp_fill: MeshInstance3D
var _hp_height := 1.0
var _tracer := MeshInstance3D.new()
var _ranged := false
var _phase := 0.0
var _last_pos := Vector3.ZERO
var _sink := 0.0              # 땅속으로 들어간 깊이 (0 = 지상)


func setup(e: Enemy) -> void:
	enemy = e
	var d := e.data()
	_r = float(d["radius"]) / WorldView3D.CELL
	_ranged = float(d.get("attack_range", 0.0)) > 0.0
	var color: Color = d["color"]
	_model = Node3D.new()
	add_child(_model)
	match e.type_id:
		"runner": _build_runner(color)
		"tanker": _build_tanker(color)
		"ranged": _build_ranged(color)
		"ram": _build_ram(color)
		"giant": _build_giant(color)
		"commander": _build_commander(color, d)
		_: _build_runner(color)
	if e.is_boss():
		_add_boss_ring(color)
	_build_hp_bar()
	_tracer = WorldView3D.make_beam(Color(1.0, 0.6, 0.2), 0.05 if e.is_boss() else 0.03)
	add_child(_tracer)
	position = WorldView3D.to_3d(e.position)
	_last_pos = position


# ---------------------------------------------------------------- 모델

func _part(m: PrimitiveMesh, color: Color, pos: Vector3, emission := 0.0) -> MeshInstance3D:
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
	_model.add_child(mi)
	return mi


func _box(size: Vector3, color: Color, pos: Vector3) -> MeshInstance3D:
	var m := BoxMesh.new()
	m.size = size
	return _part(m, color, pos)


func _ball(radius: float, color: Color, pos: Vector3, emission := 0.0) -> MeshInstance3D:
	var m := SphereMesh.new()
	m.radius = radius
	m.height = radius * 2.0
	m.radial_segments = 12
	m.rings = 6
	return _part(m, color, pos, emission)


func _capsule(radius: float, height: float, color: Color, pos: Vector3) -> MeshInstance3D:
	var m := CapsuleMesh.new()
	m.radius = radius
	m.height = maxf(height, radius * 2.0)
	return _part(m, color, pos)


func _cyl(radius: float, height: float, color: Color, pos: Vector3, rot := Vector3.ZERO) -> MeshInstance3D:
	var m := CylinderMesh.new()
	m.top_radius = radius
	m.bottom_radius = radius
	m.height = height
	m.radial_segments = 10
	var mi := _part(m, color, pos)
	mi.rotation = rot
	return mi


func _eyes(x: float, y: float, spread: float, size: float, color := Color(1.0, 0.9, 0.3)) -> void:
	for z in [-spread, spread]:
		_ball(size, color, Vector3(x, y, z), 3.0)


## 러너: 작고 앞으로 숙인 몸, 빛나는 눈
func _build_runner(color: Color) -> void:
	var r := _r
	var body := _capsule(r, r * 3.2, color, Vector3(0, r * 1.8, 0))
	body.rotation.z = -0.35
	_ball(r * 0.8, color.lightened(0.1), Vector3(r * 0.9, r * 3.2, 0))
	_eyes(r * 1.6, r * 3.3, r * 0.35, r * 0.15)
	for z in [-r * 0.5, r * 0.5]:
		_capsule(r * 0.28, r * 1.6, color.darkened(0.3), Vector3(0, r * 0.7, z))
	_hp_height = r * 4.8


## 탱커: 넓적한 상자 몸통과 어깨 갑옷
func _build_tanker(color: Color) -> void:
	var r := _r
	_box(Vector3(r * 1.6, r * 1.7, r * 2.0), color, Vector3(0, r * 1.45, 0))
	_box(Vector3(r * 0.9, r * 0.7, r * 0.9), color.darkened(0.2), Vector3(r * 0.4, r * 2.55, 0))
	_eyes(r * 0.86, r * 2.6, r * 0.2, r * 0.1)
	var plate := Color(0.45, 0.45, 0.5)
	for z in [-r * 1.15, r * 1.15]:
		_box(Vector3(r * 1.0, r * 0.5, r * 0.6), plate, Vector3(0, r * 2.2, z))
		_capsule(r * 0.32, r * 1.1, color.darkened(0.35), Vector3(0, r * 0.55, z * 0.5))
	_hp_height = r * 3.4


## 원거리: 가는 몸에 어깨 위 대포
func _build_ranged(color: Color) -> void:
	var r := _r
	_capsule(r * 0.8, r * 3.0, color, Vector3(0, r * 1.5, 0))
	_ball(r * 0.7, color.lightened(0.15), Vector3(0, r * 3.2, 0))
	_eyes(r * 0.6, r * 3.3, r * 0.3, r * 0.13, Color(1.0, 0.3, 0.2))
	_cyl(r * 0.35, r * 2.4, Color(0.25, 0.2, 0.15), Vector3(r * 0.5, r * 2.6, r * 0.8), Vector3(0, 0, -PI * 0.5))
	_hp_height = r * 4.4


## 파성추 (미니보스): 바퀴 달린 수레에 쇠 머리 통나무
func _build_ram(color: Color) -> void:
	var r := _r
	var wood := color
	_box(Vector3(r * 2.4, r * 0.8, r * 1.7), wood, Vector3(-r * 0.2, r * 0.8, 0))
	# 지붕
	var roof := PrismMesh.new()
	roof.size = Vector3(r * 1.9, r * 0.9, r * 2.4)
	var roof_mi := _part(roof, wood.darkened(0.3), Vector3(-r * 0.2, r * 1.65, 0))
	roof_mi.rotation.y = PI * 0.5
	# 통나무와 쇠 머리
	_cyl(r * 0.3, r * 3.0, wood.lightened(0.15), Vector3(r * 0.7, r * 1.05, 0), Vector3(0, 0, -PI * 0.5))
	_cyl(r * 0.42, r * 0.5, Color(0.5, 0.5, 0.55), Vector3(r * 2.2, r * 1.05, 0), Vector3(0, 0, -PI * 0.5))
	for x in [-r * 1.0, r * 0.6]:
		for z in [-r * 0.95, r * 0.95]:
			_cyl(r * 0.4, r * 0.18, Color(0.2, 0.15, 0.1), Vector3(x, r * 0.4, z), Vector3(PI * 0.5, 0, 0))
	_hp_height = r * 2.6


## 거인 (보스): 큰 사람 모양, 팔 둘
func _build_giant(color: Color) -> void:
	var r := _r
	_capsule(r * 0.9, r * 3.2, color, Vector3(0, r * 2.2, 0))
	_ball(r * 0.6, color.lightened(0.15), Vector3(0, r * 4.1, 0))
	_eyes(r * 0.5, r * 4.2, r * 0.22, r * 0.1, Color(1.0, 0.4, 1.0))
	for z in [-r * 1.15, r * 1.15]:
		var arm := _capsule(r * 0.35, r * 2.4, color.darkened(0.15), Vector3(r * 0.2, r * 2.3, z))
		arm.rotation.z = -0.25
		_capsule(r * 0.4, r * 1.6, color.darkened(0.3), Vector3(0, r * 0.7, z * 0.45))
	_hp_height = r * 5.0


## 군단장 (보스): 왕관과 깃발, 발밑에 오라 범위
func _build_commander(color: Color, d: Dictionary) -> void:
	var r := _r
	_capsule(r * 0.85, r * 2.6, color, Vector3(0, r * 1.6, 0))
	# 망토
	_box(Vector3(r * 0.2, r * 2.0, r * 1.6), color.darkened(0.4), Vector3(-r * 0.75, r * 1.6, 0))
	_ball(r * 0.55, color.lightened(0.2), Vector3(0, r * 3.2, 0))
	_eyes(r * 0.45, r * 3.25, r * 0.2, r * 0.09)
	var gold := Color(1.0, 0.8, 0.3)
	for i in 5:
		var a := TAU * i / 5.0
		var spike := CylinderMesh.new()
		spike.top_radius = 0.0
		spike.bottom_radius = r * 0.12
		spike.height = r * 0.45
		_part(spike, gold, Vector3(cos(a) * r * 0.4, r * 3.75, sin(a) * r * 0.4), 0.5)
	# 깃대와 깃발
	_cyl(r * 0.06, r * 4.5, Color(0.3, 0.25, 0.2), Vector3(-r * 0.3, r * 2.25, r * 1.0))
	_box(Vector3(r * 1.1, r * 0.8, r * 0.04), color, Vector3(-r * 0.85, r * 4.0, r * 1.0))
	# 오라 범위: 이 안의 적은 공속 +30%
	var aura := MeshInstance3D.new()
	var disc := CylinderMesh.new()
	var ar := float(d.get("aura_range", 0.0)) / WorldView3D.CELL
	disc.top_radius = ar
	disc.bottom_radius = ar
	disc.height = 0.01
	disc.radial_segments = 48
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color = Color(color, 0.12)
	disc.material = mat
	aura.mesh = disc
	aura.position.y = 0.04
	aura.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(aura)
	_hp_height = r * 4.6


func _add_boss_ring(color: Color) -> void:
	var ring := MeshInstance3D.new()
	var torus := TorusMesh.new()
	torus.inner_radius = _r * 1.5
	torus.outer_radius = _r * 1.75
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color = Color(color.lightened(0.3), 0.6)
	torus.material = mat
	ring.mesh = torus
	ring.scale = Vector3(1, 0.15, 1)
	ring.position.y = 0.04
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(ring)


## 체력바: 깎였을 때만 보인다. 매 프레임 카메라를 향하게 돌린다.
func _build_hp_bar() -> void:
	var w := maxf(_r * 2.4, 0.5) if not enemy.is_boss() else _r * 3.0
	var h := 0.07 if not enemy.is_boss() else 0.11
	var back := _quad(Vector2(w + 0.03, h + 0.03), Color(0, 0, 0, 0.7), 0.0)
	_hp_root.add_child(back)
	_hp_fill = _quad(Vector2(w, h), Color(0.4, 1.0, 0.4), 0.002)
	_hp_root.add_child(_hp_fill)
	_hp_root.position.y = _hp_height + 0.25
	_hp_root.visible = false
	add_child(_hp_root)


func _quad(size: Vector2, color: Color, z: float) -> MeshInstance3D:
	var q := QuadMesh.new()
	q.size = size
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.no_depth_test = true
	mat.render_priority = 1
	mat.albedo_color = color
	q.material = mat
	var mi := MeshInstance3D.new()
	mi.mesh = q
	mi.position.z = z
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi


# ---------------------------------------------------------------- 매 프레임

func follow(delta: float, camera: Camera3D) -> void:
	var target := WorldView3D.to_3d(enemy.position)
	if target.distance_to(_last_pos) > SNAP_DIST:
		position = target    # 도약 / 땅속 이동 후 다시 나옴
	else:
		position = position.lerp(target, 1.0 - exp(-18.0 * delta))
	var step := target - _last_pos
	_last_pos = target

	var since := (Time.get_ticks_msec() - enemy.attack_fx_msec) / 1000.0
	var attacking := since < 1.2   # 최근에 공격했으면 공격 대상 쪽을 본다
	var dir := Vector2(step.x, step.z)
	if attacking and enemy.attack_fx_target != Vector2.ZERO:
		dir = enemy.attack_fx_target
	if dir.length() > 0.001:
		rotation.y = lerp_angle(rotation.y, -dir.angle(), 1.0 - exp(-12.0 * delta))

	# 걷기: 몸을 살짝 흔들고 튄다 (몸집이 클수록 느리게)
	var walking := step.length() > 0.0005
	if walking:
		_phase += delta * (14.0 / maxf(_r * 3.0, 1.0))
	_model.position.y = absf(sin(_phase)) * _r * 0.25 if walking else 0.0
	_model.rotation.x = sin(_phase) * 0.08 if walking else 0.0
	# 공격: 앞으로 찌르듯 튀어나갔다 돌아온다
	var lunge := 0.0
	if since < ATTACK_ANIM_SEC:
		lunge = sin(since / ATTACK_ANIM_SEC * PI) * _r * 1.2
	_model.position.x = lunge

	# 땅속 이동: 땅으로 가라앉았다가 새 입구에서 솟아오른다
	_sink = move_toward(_sink, BURROW_DEPTH if enemy.burrowed else 0.0, delta * 3.0)
	_model.position.y -= _sink
	visible = _sink < BURROW_DEPTH - 0.01

	# 체력바
	var ratio := clampf(enemy.hp / enemy.max_hp, 0.0, 1.0) if enemy.max_hp > 0.0 else 1.0
	_hp_root.visible = ratio < 1.0 and not enemy.burrowed
	if _hp_root.visible:
		_hp_root.global_basis = camera.global_basis
		var w: float = (_hp_fill.mesh as QuadMesh).size.x
		_hp_fill.scale.x = maxf(ratio, 0.001)
		_hp_fill.position.x = -w * (1.0 - ratio) * 0.5
		var col := Color(0.4, 1.0, 0.4) if ratio > 0.5 else (Color(1.0, 0.85, 0.3) if ratio > 0.25 else Color(1.0, 0.35, 0.3))
		((_hp_fill.mesh as QuadMesh).material as StandardMaterial3D).albedo_color = col

	# 원거리·보스 공격 탄도선
	_tracer.visible = (_ranged or enemy.is_boss()) and since < TRACER_SEC
	if _tracer.visible:
		var from := global_position + Vector3(0, _hp_height * 0.6, 0)
		WorldView3D.place_beam(_tracer, from, WorldView3D.to_3d(enemy.position + enemy.attack_fx_target, 0.6))


## 적이 사라지면(사망·코어 도달) 바로 지우지 않고 쪼그라들며 사라진다.
func vanish() -> void:
	_hp_root.visible = false
	_tracer.visible = false
	var tw := create_tween()
	tw.tween_property(_model, "scale", Vector3(1.3, 0.05, 1.3), 0.25).set_ease(Tween.EASE_IN)
	tw.tween_callback(queue_free)
