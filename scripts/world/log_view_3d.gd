class_name LogView3D
extends Node3D
## 통나무 하나의 3D 모습. 바닥에 놓이면 땅에 누워 있고, 들면 허리 높이로 올라간다.

const GROUND_HEIGHT := 0.25
const CARRY_HEIGHT := 0.75

var prop: LogProp
var _height := GROUND_HEIGHT
var _bark: StandardMaterial3D
var _highlight := false
var _hp_bar := HpBar3D.new()


func setup(p: LogProp) -> void:
	prop = p
	var length: float = Balance.LOG["length"] / WorldView3D.CELL
	var radius: float = Balance.LOG["thickness"] * 0.5 / WorldView3D.CELL
	var bark := StandardMaterial3D.new()
	bark.albedo_color = Color(0.42, 0.28, 0.16)
	bark.roughness = 1.0
	bark.emission = Color(1.0, 0.85, 0.4)
	_bark = bark
	var trunk := CylinderMesh.new()
	trunk.top_radius = radius
	trunk.bottom_radius = radius * 1.08
	trunk.height = length
	trunk.radial_segments = 10
	trunk.material = bark
	var mi := MeshInstance3D.new()
	mi.mesh = trunk
	mi.rotation.z = PI * 0.5   # 원기둥 Y축 → X축 (통나무 긴 축 = 2D 로컬 X)
	add_child(mi)
	# 나이테 단면
	var ring_mat := StandardMaterial3D.new()
	ring_mat.albedo_color = Color(0.78, 0.62, 0.4)
	for side in [-1.0, 1.0]:
		var cap := CylinderMesh.new()
		cap.top_radius = radius * 0.9
		cap.bottom_radius = radius * 0.9
		cap.height = 0.02
		cap.radial_segments = 10
		cap.material = ring_mat
		var c := MeshInstance3D.new()
		c.mesh = cap
		c.rotation.z = PI * 0.5
		c.position.x = side * (length * 0.5 + 0.005)
		add_child(c)
	# 잘린 가지 두 개
	for x in [-0.4, 0.5]:
		var stub := CylinderMesh.new()
		stub.top_radius = radius * 0.25
		stub.bottom_radius = radius * 0.35
		stub.height = radius * 1.6
		stub.material = bark
		var s := MeshInstance3D.new()
		s.mesh = stub
		s.position = Vector3(x * length * 0.5, radius * 0.9, 0)
		add_child(s)
	_hp_bar.setup(0.9, 0.08, radius + 0.35)
	add_child(_hp_bar)
	_snap()


func _snap() -> void:
	position = WorldView3D.to_3d(prop.position, _height)
	rotation.y = -prop.rotation


## E 로 들 수 있는 통나무면 은은하게 빛나게 한다 (내 화면에서만)
func set_highlight(on: bool) -> void:
	if on == _highlight:
		return
	_highlight = on
	_bark.emission_enabled = on
	_bark.emission_energy_multiplier = 0.35


func follow(delta: float, camera: Camera3D) -> void:
	visible = not prop.is_broken()
	_hp_bar.update(prop.hp / prop.max_hp, camera, not visible)
	var want := CARRY_HEIGHT if prop.is_held() else GROUND_HEIGHT
	_height = move_toward(_height, want, delta * 3.0)
	var target := WorldView3D.to_3d(prop.position, _height)
	position = position.lerp(target, 1.0 - exp(-20.0 * delta))
	rotation.y = lerp_angle(rotation.y, -prop.rotation, 1.0 - exp(-20.0 * delta))
