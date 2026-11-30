class_name LadderView3D
extends Node3D
## 사다리 하나의 3D 모습. 바깥 칸(발)에서 벽 위로 기댄다.
## 세우는 중에는 바닥에 누운 상태에서 progress 만큼 일어서고, 넘어지면 바깥쪽으로 쓰러지며 사라진다.

const COLOR_WOOD := Color(0.62, 0.45, 0.25)

var ladder: Ladder
var _pivot := Node3D.new()      # 사다리 발 (여기를 축으로 일어선다)
var _mesh: Node3D
var _hp_bar := HpBar3D.new()
var _wood: StandardMaterial3D
var _angle := 0.0               # 지금 기운 각도 (0 = 누움)
var _full_angle := 1.0          # 다 세웠을 때 각도
var _highlight := false


## 사다리 모양: 로컬 +Y 로 length 만큼 뻗고, 레일 두 개가 X 로 width 만큼 벌어진다.
static func make_ladder(length: float, width: float, mat: StandardMaterial3D) -> Node3D:
	var root := Node3D.new()
	for side in [-0.5, 0.5]:
		var rail := MeshInstance3D.new()
		var box := BoxMesh.new()
		box.size = Vector3(0.05, length, 0.05)
		box.material = mat
		rail.mesh = box
		rail.position = Vector3(side * width, length * 0.5, 0)
		root.add_child(rail)
	var rungs := maxi(2, int(length / 0.22))
	for i in rungs:
		var rung := MeshInstance3D.new()
		var box := BoxMesh.new()
		box.size = Vector3(width, 0.035, 0.035)
		box.material = mat
		rung.mesh = box
		rung.position = Vector3(0, (i + 0.5) * length / rungs, 0)
		root.add_child(rung)
	return root


func setup(l: Ladder) -> void:
	ladder = l
	_wood = StandardMaterial3D.new()
	_wood.albedo_color = COLOR_WOOD
	_wood.roughness = 0.9
	_wood.emission = Color(1.0, 0.85, 0.4)
	var d := l.dir()
	var base := WorldView3D.to_3d(l.foot_pos() + d * Balance.CELL_SIZE * 0.15)
	var top := WorldView3D.to_3d(l.wall_pos() - d * Balance.CELL_SIZE * 0.45, TowerView3D.WALL_HEIGHT + 0.15)
	var horiz := Vector2(top.x - base.x, top.z - base.z).length()
	_full_angle = atan2(top.y - base.y, horiz)
	var length := (top - base).length() + 0.1
	add_child(_pivot)
	_pivot.position = base
	# 피벗의 -Z 가 벽 쪽을 보게 돌린다 (2D dir → 3D (x, z))
	_pivot.rotation.y = atan2(-d.x, -d.y)
	_mesh = make_ladder(length, 0.42, _wood)
	_pivot.add_child(_mesh)
	_hp_bar.setup(0.6, 0.06, TowerView3D.WALL_HEIGHT + 0.6)
	_hp_bar.position = WorldView3D.to_3d(l.mid_pos(), TowerView3D.WALL_HEIGHT + 0.6)
	add_child(_hp_bar)
	_apply_angle()


## 사다리가 피벗에서 벽 쪽(-Z)으로 _angle 만큼 일어선다 (0 = 벽 쪽으로 누움).
func _apply_angle() -> void:
	# 로컬 +Y(사다리 길이 방향)가 수평 -Z 에서 위로 _angle 만큼 들리도록 X축으로 돌린다
	_mesh.rotation.x = -(PI * 0.5 - _angle)


## E 로 넘어뜨릴 수 있는 사다리면 은은하게 빛나게 한다 (내 화면에서만)
func set_highlight(on: bool) -> void:
	if on == _highlight:
		return
	_highlight = on
	_wood.emission_enabled = on
	_wood.emission_energy_multiplier = 0.5


func follow(delta: float, camera: Camera3D) -> void:
	var want := _full_angle * ease(ladder.progress, 0.6)
	_angle = lerpf(_angle, want, 1.0 - exp(-12.0 * delta))
	_apply_angle()
	_hp_bar.update(ladder.hp / ladder.max_hp, camera)


## 넘어졌다: 바깥쪽으로 쓰러지며 사라진다
func topple() -> void:
	_hp_bar.visible = false
	var tw := create_tween()
	tw.tween_property(_mesh, "rotation:x", PI * 0.5, 0.45).set_ease(Tween.EASE_IN).set_trans(Tween.TRANS_QUAD)
	tw.tween_callback(queue_free)
