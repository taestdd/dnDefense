class_name BodyAgent
extends RigidBody2D
## 몸 충돌이 있는 움직이는 개체 (일꾼·적) 공용.
##
## 위에서 내려다본 평면이라 중력은 없고 회전도 잠근다.
##
## 힘 겨루기: 원하는 속도(steer)로 곧장 바꾸지 않고, 매 프레임 ACCEL × step 만큼만 다가간다.
## 모두 같은 가속도를 쓰므로 낼 수 있는 힘은 무게(mass)에 비례한다. 그래서 부딪혀 밀 때
##   미는 쪽 무게 합 > 버티는 쪽 무게  →  밀려난다 (차이가 클수록 빨리)
##   미는 쪽 무게 합 ≤ 버티는 쪽 무게  →  버틴다
## 예: 일꾼(4)은 러너(1)를 막고, 탱커(6)·보스에게는 밀린다.
##   좁은 틈에서는 앞의 1~2마리만 일꾼에 닿아, 뒤에서 미는 힘은 벽으로 흩어진다
##   (실측: 한 칸 틈에서 러너 8마리도 일꾼을 못 밀었다). 넓은 곳일수록 떼로 밀기가 통한다.
## 버티기(hold): 서 있는 일꾼은 제자리로 되돌아가려 한다 (같은 힘 예산 안에서).
##   물리 엔진의 겹침 보정 때문에 약한 상대에게도 조금씩 밀리는 것을 막는다.
##
## 물리는 서버에서만 돈다. 클라이언트에서는 freeze 상태로 두고, 복제된 position 만 받는다.
## "유령" 상태(땅속 이동 중인 보스, 지형을 무시하는 드론)는 충돌을 끄고 위치를 직접 옮긴다.

const ACCEL := 1500.0   # px/s² — 낼 수 있는 힘 = mass × ACCEL
const HOLD_GAIN := 12.0  # 버티기: 제자리에서 벗어난 거리 × 이 값 = 되돌아가려는 속도
const HOLD_SLIP := 10.0  # 이보다 멀리 밀리면 "밀려난 것" — 버틸 자리를 따라 옮긴다
const HOLD_MAX_SPEED := 120.0

var _ghost := false
var _want := Vector2.ZERO
var _holding := false
var _anchor := Vector2.ZERO


## add_child 전에 호출한다. layer 는 내 레이어, mask 는 부딪힐 레이어들.
func setup_body(radius: float, body_mass: float, layer: int, mask: int) -> void:
	gravity_scale = 0.0
	lock_rotation = true
	can_sleep = false
	mass = body_mass
	collision_layer = layer
	collision_mask = mask
	var mat := PhysicsMaterial.new()
	mat.friction = 0.0     # 벽을 따라 미끄러지게
	mat.bounce = 0.0
	physics_material_override = mat
	var circle := CircleShape2D.new()
	circle.radius = radius
	var cs := CollisionShape2D.new()
	cs.shape = circle
	add_child(cs)


func _enter_tree() -> void:
	# 클라이언트는 시뮬레이션하지 않는다 (서버가 보낸 위치만 따른다)
	if not multiplayer.is_server():
		freeze_mode = RigidBody2D.FREEZE_MODE_KINEMATIC
		freeze = true


## 서버 전용: 이번 프레임에 가고 싶은 속도 (px/s). 부딪히면 물리 엔진이 조정한다.
func steer(velocity: Vector2) -> void:
	_want = velocity
	_holding = false


## 서버 전용: 지금 자리에서 버틴다 (몸으로 막기)
func hold() -> void:
	if not _holding:
		_holding = true
		_anchor = position


func _integrate_forces(state: PhysicsDirectBodyState2D) -> void:
	if _holding:
		var off := _anchor - state.transform.origin
		if off.length() > HOLD_SLIP:
			_anchor = state.transform.origin + off.normalized() * HOLD_SLIP
			off = _anchor - state.transform.origin
		_want = (off * HOLD_GAIN).limit_length(HOLD_MAX_SPEED)
	var dv := _want - state.linear_velocity
	state.linear_velocity += dv.limit_length(ACCEL * state.step)


## 서버 전용: 순간 이동 (도약, 땅속 이동 후 다시 나옴)
func teleport(pos: Vector2) -> void:
	position = pos
	linear_velocity = Vector2.ZERO
	_want = Vector2.ZERO
	_anchor = pos
	if is_inside_tree() and not freeze:
		PhysicsServer2D.body_set_state(get_rid(), PhysicsServer2D.BODY_STATE_TRANSFORM, Transform2D(0.0, pos))


## 유령 상태: 충돌을 끄고, position 을 직접 옮겨 움직인다.
func set_ghost(on: bool) -> void:
	if _ghost == on:
		return
	_ghost = on
	linear_velocity = Vector2.ZERO
	if not multiplayer.is_server():
		return
	set_deferred("freeze_mode", RigidBody2D.FREEZE_MODE_KINEMATIC)
	set_deferred("freeze", on)
	for child in get_children():
		if child is CollisionShape2D:
			child.set_deferred("disabled", on)


func is_ghost() -> bool:
	return _ghost
