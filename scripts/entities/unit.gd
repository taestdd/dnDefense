class_name Unit
extends BodyAgent
## 일꾼. 플레이어가 3인칭으로 직접 조종하며, 싸우지 않고 건물을 수리한다 (무료, 초당 HP 20).
## kind == "drone" 이면 카드 "수리 드론": 조종할 수 없고, 주인의 가장 약한 건물로 날아가 자동 수리한다.
## 이동 입력(drive)과 수리 명령은 서버가 받아 실행하고, 위치·방향·수리 이펙트는 unit.tscn 의
## MultiplayerSynchronizer 가 복제한다. 모습은 WorldView3D 가 3D로 그린다.
## 몸 충돌(BodyAgent): 일꾼은 몸으로 길을 막을 수 있다. 다치지는 않지만 더 무거운 적에게는 밀려난다.
## 드론은 지형과 몸을 무시하고 날아다닌다.
## 피격: 앞을 막고 있으면 적에게 맞는다 (통나무를 들고 있으면 통나무가 대신). HP 0이면
##   stun_sec 동안 기절 — 통나무를 놓치고, 조종·건설·수리를 못 하고, 몸 충돌이 꺼져 적이 지나간다.
##   깨면 HP 가득. 안 맞은 지 regen_delay 가 지나면 조금씩 찬다.

enum Order { IDLE, MOVE, REPAIR }

const DRIVE_TIMEOUT := 0.3
const ARRIVE_DIST := 4.0

# 스폰 시 1회 복제
var owner_peer := 1
var kind := "worker"
# 계속 복제
var facing := 0.0
var repair_fx := Vector2.ZERO   # 수리 중인 건물의 상대 위치 (0 = 수리 안 함)
var hp: float = Balance.WORKER["hp"]
var max_hp: float = Balance.WORKER["hp"]
var stunned := false

var _grid: BuildGrid
var _order := Order.IDLE
var _path := PackedVector2Array()
var _index := 0
var _repair_target: Tower
var _logged_repair: Tower   # 플레이 로그: 같은 건물 연속 수리는 1회로 센다
var _drive := Vector2.ZERO  # 서버 전용: 조종 입력 (길이 0~1, 월드 방향)
var _drive_age := 0.0       # 마지막 입력 이후 시간. 입력이 끊기면 멈춘다
var _face := 0.0            # 서버 전용: 플레이어 카메라가 보는 방향 (통나무를 들면 이쪽을 본다)
var carrying: LogProp       # 서버 전용: 들고 있는 통나무
var _stun_left := 0.0       # 서버 전용
var _since_hit := 999.0     # 서버 전용


## 서버 전용: add_child 전에 호출한다.
func setup(grid: BuildGrid, p_owner: int, pos: Vector2, p_kind: String = "worker") -> void:
	_grid = grid
	owner_peer = p_owner
	position = pos
	kind = p_kind
	if p_kind == "drone":
		setup_body(Balance.DRONE["radius"], 1.0, 0, 0)
	else:
		setup_body(Balance.WORKER["radius"], Balance.WORKER["mass"], Balance.LAYER_WORKER,
			Balance.LAYER_TERRAIN | Balance.LAYER_WORKER | Balance.LAYER_ENEMY | Balance.LAYER_PROP)


func _ready() -> void:
	add_to_group("units")
	if is_drone():
		set_ghost(true)


func is_mine() -> bool:
	return owner_peer == multiplayer.get_unique_id()


func is_drone() -> bool:
	return kind == "drone"


## 수리 속도: 기본 × (1 + 수리 보정), 응급 보강이면 HP 25% 이하 건물은 2배
func _repair_rate(base: float, target: Tower) -> float:
	var rate := base * (1.0 + Upgrades.mod(owner_peer, "repair"))
	if Upgrades.flag(owner_peer, "emergency") and target.hp <= target.max_hp * Balance.EMERGENCY_HP_RATIO:
		rate *= 2.0
	return rate


# ---------------------------------------------------------------- 서버 전용

## 수리·이동 명령은 경로를 따라 몸을 돌리므로 통나무가 휘둘린다. 손을 써야 하니 먼저 내려놓는다.
func _drop_carried() -> void:
	if carrying:
		carrying.release()


func command_move(target: Vector2) -> void:
	_drop_carried()
	_logged_repair = null
	_order = Order.MOVE
	_repair_target = null
	_set_path(target)


func command_repair(tower: Tower) -> void:
	_drop_carried()
	_logged_repair = null
	_order = Order.REPAIR
	_repair_target = tower
	_set_path(tower.position)


## 조종 입력 (이동 방향, 카메라가 보는 방향). 움직이기 시작하면 수리 명령은 취소된다.
func drive(dir: Vector2, face: float) -> void:
	if stunned:
		return
	_drive = dir.limit_length(1.0)
	_face = face
	_drive_age = 0.0
	if _drive != Vector2.ZERO and _order != Order.IDLE:
		command_stop()


func command_stop() -> void:
	_order = Order.IDLE
	_repair_target = null
	_path = PackedVector2Array()


## 건설·파괴로 길이 바뀌면 남은 경로를 다시 계산한다.
func repath() -> void:
	if _order != Order.IDLE and _path.size() > 0:
		_set_path(_path[_path.size() - 1])


func _set_path(target: Vector2) -> void:
	_path = _grid.unit_path(position, target)
	_index = 0


func _physics_process(delta: float) -> void:
	if not multiplayer.is_server():
		return
	if not GameState.running:
		_drop_carried()
		hold()
		return
	if is_drone():
		_drone_process(delta)
		return
	if stunned:
		_stun_left -= delta
		if _stun_left > 0.0:
			return
		_wake()
	_since_hit += delta
	if _since_hit > float(Balance.WORKER["regen_delay"]) and hp < max_hp:
		hp = minf(max_hp, hp + float(Balance.WORKER["regen_per_sec"]) * delta)
	var fx := Vector2.ZERO
	var speed: float = Balance.WORKER["speed"] * (1.0 + Upgrades.mod(owner_peer, "worker_speed"))

	_drive_age += delta
	if _drive_age > DRIVE_TIMEOUT:
		_drive = Vector2.ZERO
	# 통나무를 들고 있으면 카메라 방향을 보고, 무거워서 느려진다 (뒷걸음질해도 통나무는 앞에)
	# 몸은 한 번에 돌지 않는다: 시점을 확 돌리면 손 위치가 순간이동해 바로 놓치기 때문
	if carrying:
		facing = rotate_toward(facing, _face, float(Balance.LOG["carry_turn_speed"]) * delta)
		speed *= Balance.LOG["carry_speed_mult"]
	if _drive != Vector2.ZERO:
		steer(_drive * speed)
		if not carrying:
			facing = _drive.angle()
		if repair_fx != Vector2.ZERO:
			repair_fx = Vector2.ZERO
		return

	if _order == Order.REPAIR:
		if not is_instance_valid(_repair_target) or not _repair_target.is_alive():
			command_stop()
		elif position.distance_to(_repair_target.position) <= Balance.WORKER["repair_range"]:
			if _repair_target.needs_repair():
				facing = position.angle_to_point(_repair_target.position)
				if _repair_target.can_be_repaired():   # 어픽스 "방해" 중이면 기다린다
					_log_repair()
					_repair_target.repair(_repair_rate(Balance.WORKER["repair_per_sec"], _repair_target) * delta)
					fx = _repair_target.position - position
			else:
				command_stop()   # 수리 완료
			_path = PackedVector2Array()
		elif _index >= _path.size():
			command_stop()       # 닿을 수 없는 곳

	var vel := Vector2.ZERO
	if _index < _path.size():
		var target := _path[_index]
		var to := target - position
		if to.length() < ARRIVE_DIST:
			_index += 1
		else:
			facing = to.angle()
			# 마지막 점에 가까우면 감속해서 지나치지 않게
			vel = to.normalized() * minf(speed, to.length() / delta)
	elif _order == Order.MOVE:
		_order = Order.IDLE
	if vel == Vector2.ZERO:
		hold()   # 서 있으면 몸으로 버틴다
	else:
		steer(vel)

	if repair_fx != fx:
		repair_fx = fx


## 서버 전용: 적에게 맞는다. 0이 되면 기절.
func take_damage(amount: float) -> void:
	if stunned or is_drone():
		return
	_since_hit = 0.0
	hp = maxf(0.0, hp - amount)
	if hp <= 0.0:
		_stun()


func _stun() -> void:
	stunned = true
	_stun_left = Balance.WORKER["stun_sec"]
	_drop_carried()
	command_stop()
	_drive = Vector2.ZERO
	repair_fx = Vector2.ZERO
	set_ghost(true)   # 쓰러진 몸은 길을 막지 않는다
	var world := Upgrades.world as GameWorld
	if world:
		GameState.announce("%s 기절했다! (%d초)" % [Balance.josa(world.player_name(owner_peer), "이", "가"), int(Balance.WORKER["stun_sec"])])


func _wake() -> void:
	stunned = false
	hp = max_hp
	set_ghost(false)
	teleport(position)


## 드론: 주인의 건물 중 HP 비율이 가장 낮은 것으로 곧장 날아가 수리한다 (지형 무시).
func _drone_process(delta: float) -> void:
	var fx := Vector2.ZERO
	if not is_instance_valid(_repair_target) or not _repair_target.needs_repair():
		_repair_target = _weakest_building()
	if _repair_target:
		var dist := position.distance_to(_repair_target.position)
		facing = position.angle_to_point(_repair_target.position)
		if dist > Balance.DRONE["repair_range"]:
			position = position.move_toward(_repair_target.position, Balance.DRONE["speed"] * delta)
		elif _repair_target.can_be_repaired():
			_log_repair()
			_repair_target.repair(_repair_rate(Balance.DRONE["repair_per_sec"], _repair_target) * delta)
			fx = _repair_target.position - position
	if repair_fx != fx:
		repair_fx = fx


func _log_repair() -> void:
	if _logged_repair == _repair_target:
		return
	_logged_repair = _repair_target
	var world := Upgrades.world as GameWorld
	Playtest.repair_started(owner_peer, world.zone_owner(_repair_target.cell) if world else -1)


func _weakest_building() -> Tower:
	var best: Tower = null
	var best_ratio := 1.0
	for t: Tower in _grid.towers.values():
		if t.owner_peer != owner_peer or not t.needs_repair():
			continue
		var ratio := t.hp / t.max_hp
		if ratio < best_ratio:
			best_ratio = ratio
			best = t
	return best
