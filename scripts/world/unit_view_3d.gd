class_name UnitView3D
extends Node3D
## 일꾼·드론 하나의 3D 모습. 2D Unit 의 위치·방향·수리 이펙트를 매 프레임 따라간다.
## 모델은 +X 를 앞으로 만든다 (2D facing 각도 f → rotation.y = -f).

const WORKER_SCALE := 1.5     # 몸 충돌 반지름(14px ≈ 0.44칸)에 맞춘 크기
const HAND_HEIGHT := 0.55 * WORKER_SCALE
const DRONE_HEIGHT := 1.3

var unit: Unit
var _body: Node3D        # 걸을 때 통통 튀는 부분
var _beam: MeshInstance3D
var _walk_phase := 0.0
var _wrench: Node3D      # 통나무를 들면 숨긴다 (두 손으로 든다)
var _hp_bar := HpBar3D.new()
var _stun_label: Label3D


func setup(u: Unit) -> void:
	unit = u
	var color_idx: int = Net.players.get(u.owner_peer, {}).get("color", 0)
	var color: Color = Balance.PLAYER_COLORS[color_idx]
	_body = Node3D.new()
	add_child(_body)
	if u.is_drone():
		_build_drone(color)
	else:
		_build_worker(color, u)
		_body.scale = Vector3.ONE * WORKER_SCALE
	_build_beam()
	if not u.is_drone():
		_hp_bar.setup(0.6, 0.06, 1.25 * WORKER_SCALE)
		add_child(_hp_bar)
		_stun_label = Label3D.new()
		_stun_label.text = "기절"
		_stun_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		_stun_label.no_depth_test = true
		_stun_label.fixed_size = true
		_stun_label.pixel_size = 0.0015
		_stun_label.font_size = 32
		_stun_label.outline_size = 8
		_stun_label.modulate = Color(1.0, 0.85, 0.3)
		_stun_label.position.y = 1.0 * WORKER_SCALE
		_stun_label.visible = false
		add_child(_stun_label)
	position = _target_pos()
	rotation.y = -u.facing


func _build_worker(color: Color, u: Unit) -> void:
	var body := _mesh(CapsuleMesh.new(), color)
	(body.mesh as CapsuleMesh).radius = 0.22
	(body.mesh as CapsuleMesh).height = 0.8
	body.position.y = 0.4
	_body.add_child(body)

	var head := _mesh(SphereMesh.new(), Color(0.95, 0.85, 0.72))
	(head.mesh as SphereMesh).radius = 0.15
	(head.mesh as SphereMesh).height = 0.3
	head.position.y = 0.92
	_body.add_child(head)

	# 안전모 (플레이어 색) + 앞을 알려주는 챙
	var helmet := _mesh(SphereMesh.new(), color.lightened(0.25))
	(helmet.mesh as SphereMesh).radius = 0.17
	(helmet.mesh as SphereMesh).height = 0.17
	(helmet.mesh as SphereMesh).is_hemisphere = true
	helmet.position.y = 0.97
	_body.add_child(helmet)
	var brim := _mesh(BoxMesh.new(), color.lightened(0.25))
	(brim.mesh as BoxMesh).size = Vector3(0.14, 0.03, 0.26)
	brim.position = Vector3(0.15, 0.98, 0)
	_body.add_child(brim)

	# 등에 멘 공구 가방
	var pack := _mesh(BoxMesh.new(), color.darkened(0.45))
	(pack.mesh as BoxMesh).size = Vector3(0.16, 0.3, 0.3)
	pack.position = Vector3(-0.22, 0.5, 0)
	_body.add_child(pack)

	# 손에 든 렌치
	var wrench := _mesh(BoxMesh.new(), Color(0.75, 0.75, 0.8))
	(wrench.mesh as BoxMesh).size = Vector3(0.32, 0.05, 0.05)
	wrench.position = Vector3(0.22, HAND_HEIGHT, 0.2)
	_body.add_child(wrench)
	_wrench = wrench

	# 발밑 고리: 내 캐릭터는 밝게, 팀원은 은은하게
	var ring := MeshInstance3D.new()
	var torus := TorusMesh.new()
	torus.inner_radius = 0.46
	torus.outer_radius = 0.54
	ring.mesh = torus
	var ring_mat := StandardMaterial3D.new()
	ring_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	ring_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	ring_mat.albedo_color = Color(color, 0.9 if u.is_mine() else 0.4)
	torus.material = ring_mat
	ring.scale = Vector3(1, 0.2, 1)
	ring.position.y = 0.03
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(ring)

	# 팀원 이름표
	if not u.is_mine():
		var label := Label3D.new()
		label.text = Net.players.get(u.owner_peer, {}).get("name", "?")
		label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		label.no_depth_test = true
		label.fixed_size = true
		label.pixel_size = 0.0015
		label.font_size = 28
		label.outline_size = 8
		label.modulate = color.lightened(0.3)
		label.position.y = 1.4 * WORKER_SCALE
		add_child(label)


func _build_drone(color: Color) -> void:
	var core := _mesh(SphereMesh.new(), color)
	var sphere := core.mesh as SphereMesh
	sphere.radial_segments = 4
	sphere.rings = 2
	sphere.radius = 0.15
	sphere.height = 0.36
	var mat := sphere.material as StandardMaterial3D
	mat.emission_enabled = true
	mat.emission = color
	mat.emission_energy_multiplier = 0.8
	_body.add_child(core)
	# 프로펠러 날개 2개
	for z in [-0.2, 0.2]:
		var rotor := _mesh(CylinderMesh.new(), Color(0.85, 0.85, 0.9))
		(rotor.mesh as CylinderMesh).top_radius = 0.1
		(rotor.mesh as CylinderMesh).bottom_radius = 0.1
		(rotor.mesh as CylinderMesh).height = 0.02
		rotor.position = Vector3(0, 0.12, z)
		_body.add_child(rotor)
	_body.position.y = DRONE_HEIGHT


## 수리 빔: 손에서 건물까지
func _build_beam() -> void:
	_beam = WorldView3D.make_beam(WorldView3D.COLOR_REPAIR, 0.03)
	add_child(_beam)


func _mesh(m: PrimitiveMesh, color: Color) -> MeshInstance3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = 0.8
	m.material = mat
	var mi := MeshInstance3D.new()
	mi.mesh = m
	return mi


func _target_pos() -> Vector3:
	return WorldView3D.to_3d(unit.position)


## 네트워크로 받은 위치는 띄엄띄엄 오므로 부드럽게 따라간다.
func follow(delta: float, camera: Camera3D) -> void:
	if not unit.is_drone():
		_hp_bar.update(unit.hp / unit.max_hp, camera, unit.stunned)
		_stun_label.visible = unit.stunned
		# 기절하면 옆으로 쓰러진다
		_body.rotation.z = lerp_angle(_body.rotation.z, (PI * 0.45) if unit.stunned else 0.0, 1.0 - exp(-10.0 * delta))
	var target := _target_pos()
	var moved := target.distance_to(position)
	position = position.lerp(target, 1.0 - exp(-18.0 * delta))
	rotation.y = lerp_angle(rotation.y, -unit.facing, 1.0 - exp(-14.0 * delta))

	if unit.is_drone():
		_walk_phase += delta
		_body.position.y = DRONE_HEIGHT + sin(_walk_phase * 3.0) * 0.08
		for i in range(1, _body.get_child_count()):
			_body.get_child(i).rotation.y += delta * 30.0
	elif moved > 0.01:
		_walk_phase += delta * 14.0
		_body.position.y = absf(sin(_walk_phase)) * 0.06
	else:
		_body.position.y = move_toward(_body.position.y, 0.0, delta)

	if _wrench:
		var world := Upgrades.world as GameWorld
		_wrench.visible = world == null or world.log_held_by(unit.owner_peer) == null

	_beam.visible = unit.repair_fx != Vector2.ZERO
	if _beam.visible:
		var from := position + Vector3(0, (DRONE_HEIGHT if unit.is_drone() else HAND_HEIGHT), 0)
		var to := WorldView3D.to_3d(unit.position + unit.repair_fx, 0.5)
		WorldView3D.place_beam(_beam, from, to)
		var pulse := 0.5 + 0.5 * sin(Time.get_ticks_msec() * 0.02)
		((_beam.mesh as CylinderMesh).material as StandardMaterial3D).albedo_color.a = 0.4 + 0.5 * pulse
