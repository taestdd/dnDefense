class_name LogProp
extends RigidBody2D
## 통나무: 일꾼이 들고 다니며 적을 밀어내는 물건. 회전이 자유로운 물리 몸체다.
##
## 바닥에 놓여 있으면 마찰(ground_damp)이 커서 잘 안 밀린다.
## 들고 있으면 매 물리 프레임 손(일꾼 앞)의 위치·각도를 따라가려 하는데, 힘에 한계가 있다.
##   위치: 손이 내는 힘은 grip_force 까지. 그 반작용을 일꾼이 받는다 (작용·반작용)
##         → 통나무 가운데를 밀면 그 힘이 손을 통해 일꾼에게 전해지고, 일꾼의 힘 예산과 겨룬다.
##   각도: 붙잡는 회전력은 hold_torque 까지.
##         → 같은 힘이라도 손에서 멀리(끝쪽) 밀수록 회전력(힘 × 거리)이 커서 통나무가 돌아가며 밀린다.
##   손에서 slip_dist 넘게 밀려나면 놓친다.
## HP: 밀어서 안 뚫리면(양끝이 벽에 걸림 등) 적이 때린다. 0이 되면 부서져 사라지고,
##   다음 준비 단계에 처음 자리로 돌아온다 (restore).
##
## 물리는 서버에서만 돈다. 위치·각도·든 사람은 MultiplayerSynchronizer 로 복제한다.

signal slipped(peer: int)
signal broken

const POS_GAIN := 14.0     # 손 위치에서 벗어난 거리 × 이 값 = 되돌아가려는 속도
const ANG_GAIN := 10.0     # 각도 오차 × 이 값 = 되돌아가려는 각속도
const GRAB_GRACE := 0.6    # 든 직후 이 시간 동안은 놓치지 않는다 (손으로 끌어오는 중)

## 복제: 들고 있는 플레이어 peer (0 = 바닥에 놓임)
var held_by := 0
## 복제: 남은 HP (0 = 부서짐)
var hp: float = Balance.LOG["hp"]
var max_hp: float = Balance.LOG["hp"]

var holder: Unit           # 서버 전용
var _grace := 0.0
var _d: Dictionary = Balance.LOG
var _spawn_pos := Vector2.ZERO
var _spawn_angle := 0.0
var _shape: CollisionShape2D


## 모든 피어가 같은 이름·위치로 만든다 (add_child 전에 호출).
func setup(pos: Vector2, angle: float) -> void:
	position = pos
	rotation = angle
	_spawn_pos = pos
	_spawn_angle = angle
	gravity_scale = 0.0
	can_sleep = false
	mass = _d["mass"]
	collision_layer = Balance.LAYER_PROP
	collision_mask = Balance.LAYER_TERRAIN | Balance.LAYER_WORKER | Balance.LAYER_ENEMY | Balance.LAYER_PROP
	var mat := PhysicsMaterial.new()
	mat.friction = 0.2
	mat.bounce = 0.0
	physics_material_override = mat
	_set_ground_damp(true)
	# 긴 축이 로컬 X 가 되도록 캡슐을 눕힌다
	var capsule := CapsuleShape2D.new()
	capsule.radius = _d["thickness"] * 0.5
	capsule.height = _d["length"]
	var cs := CollisionShape2D.new()
	cs.shape = capsule
	cs.rotation = PI * 0.5
	add_child(cs)
	_shape = cs
	var sync := MultiplayerSynchronizer.new()
	sync.name = "Sync"
	var cfg := SceneReplicationConfig.new()
	for prop in [".:position", ".:rotation", ".:held_by", ".:hp"]:
		cfg.add_property(NodePath(prop))
		cfg.property_set_replication_mode(NodePath(prop),
			SceneReplicationConfig.REPLICATION_MODE_ALWAYS if prop in [".:position", ".:rotation"] else SceneReplicationConfig.REPLICATION_MODE_ON_CHANGE)
	sync.replication_config = cfg
	add_child(sync)


func _ready() -> void:
	add_to_group("logs")
	if not multiplayer.is_server():
		freeze_mode = RigidBody2D.FREEZE_MODE_KINEMATIC
		freeze = true


func is_held() -> bool:
	return held_by != 0


func is_broken() -> bool:
	return hp <= 0.0


## 통나무가 덮고 있는 칸들 (건설 금지 판정용)
func covered_cells(grid: BuildGrid) -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	if is_broken():
		return cells
	var axis := Vector2.from_angle(rotation)
	var half: float = _d["length"] * 0.5
	for i in 7:
		var c := grid.pos_to_cell(position + axis * lerpf(-half, half, i / 6.0))
		if not cells.has(c):
			cells.append(c)
	return cells


## 통나무 중심선 위에서 p 에 가장 가까운 점
func closest_point(p: Vector2) -> Vector2:
	var axis := Vector2.from_angle(rotation)
	var half: float = _d["length"] * 0.5
	var t := clampf((p - position).dot(axis), -half, half)
	return position + axis * t


## 통나무 위에서 p 에 가장 가까운 점까지의 거리
func distance_to_point(p: Vector2) -> float:
	return p.distance_to(closest_point(p))


# ---------------------------------------------------------------- 서버 전용

## 서버 전용: 바닥의 정해진 자리·각도로 옮긴다 (멈춘 상태로)
func place(pos: Vector2, angle: float) -> void:
	position = pos
	rotation = angle
	linear_velocity = Vector2.ZERO
	angular_velocity = 0.0
	if is_inside_tree():
		PhysicsServer2D.body_set_state(get_rid(), PhysicsServer2D.BODY_STATE_TRANSFORM, Transform2D(angle, pos))
		PhysicsServer2D.body_set_state(get_rid(), PhysicsServer2D.BODY_STATE_LINEAR_VELOCITY, Vector2.ZERO)
		PhysicsServer2D.body_set_state(get_rid(), PhysicsServer2D.BODY_STATE_ANGULAR_VELOCITY, 0.0)


## 서버 전용: 적에게 맞는다. 0이 되면 부서진다 (들고 있던 사람은 놓친다).
func take_damage(amount: float) -> void:
	if is_broken():
		return
	hp = maxf(0.0, hp - amount)
	if is_broken():
		release()
		_set_solid(false)
		broken.emit()


## 서버 전용: 준비 단계마다 HP를 채운다. 부서졌으면 처음 자리로 돌아온다.
func restore() -> void:
	if is_broken():
		_set_solid(true)
		place(_spawn_pos, _spawn_angle)
	hp = max_hp


func _set_solid(on: bool) -> void:
	_shape.set_deferred("disabled", not on)


func grab(u: Unit) -> void:
	holder = u
	held_by = u.owner_peer
	_grace = GRAB_GRACE
	u.facing = (position - u.position).angle()   # 통나무 쪽을 보며 든다
	u.carrying = self
	add_collision_exception_with(u)
	u.add_collision_exception_with(self)
	_set_ground_damp(false)


func release() -> void:
	if holder and is_instance_valid(holder):
		remove_collision_exception_with(holder)
		holder.remove_collision_exception_with(self)
		holder.carrying = null
	holder = null
	held_by = 0
	_set_ground_damp(true)


func _set_ground_damp(on: bool) -> void:
	linear_damp_mode = RigidBody2D.DAMP_MODE_REPLACE
	angular_damp_mode = RigidBody2D.DAMP_MODE_REPLACE
	linear_damp = _d["ground_damp"] if on else 0.0
	angular_damp = _d["ground_damp"] if on else 0.0


## 손이 있어야 할 곳: 일꾼 앞 hold_dist, 각도는 일꾼이 보는 방향에 수직 (가로로 든다)
func _hand_target() -> Array:
	var dir := Vector2.from_angle(holder.facing)
	return [holder.position + dir * float(_d["hold_dist"]), holder.facing + PI * 0.5]


func _integrate_forces(state: PhysicsDirectBodyState2D) -> void:
	if holder == null:
		return
	if not is_instance_valid(holder):
		release()
		return
	var target: Array = _hand_target()
	var pos := state.transform.origin
	var off: Vector2 = target[0] - pos
	_grace -= state.step
	if _grace <= 0.0 and off.length() > float(_d["slip_dist"]):
		var peer := held_by
		release.call_deferred()
		slipped.emit(peer)
		return

	# 위치: 손 위치로 끌어오되 grip_force 까지만. 반작용은 일꾼이 받는다.
	var want_v: Vector2 = holder.linear_velocity + off * POS_GAIN
	var dv := (want_v - state.linear_velocity).limit_length(float(_d["grip_force"]) / mass * state.step)
	state.linear_velocity += dv
	holder.apply_central_impulse(-dv * mass)

	# 각도: 통나무는 앞뒤가 같으므로 180° 차이는 같은 자세로 본다
	var err := wrapf(float(target[1]) - state.transform.get_rotation(), -PI * 0.5, PI * 0.5)
	var want_w := err * ANG_GAIN
	var max_dw := float(_d["hold_torque"]) * state.inverse_inertia * state.step
	state.angular_velocity += clampf(want_w - state.angular_velocity, -max_dw, max_dw)
