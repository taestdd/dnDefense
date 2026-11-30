class_name Unit
extends Node2D
## 일꾼. 플레이어가 3인칭으로 직접 조종하며, 싸우지 않고 건물을 수리한다 (무료, 초당 HP 20).
## kind == "drone" 이면 카드 "수리 드론": 조종할 수 없고, 주인의 가장 약한 건물로 날아가 자동 수리한다.
## 이동 입력(drive)과 수리 명령은 서버가 받아 실행하고, 위치·방향·수리 이펙트는 unit.tscn 의
## MultiplayerSynchronizer 가 복제한다. 모습은 WorldView3D 가 3D로 그린다.

enum Order { IDLE, MOVE, REPAIR }

const DRIVE_TIMEOUT := 0.3

# 스폰 시 1회 복제
var owner_peer := 1
var kind := "worker"
# 계속 복제
var facing := 0.0
var repair_fx := Vector2.ZERO   # 수리 중인 건물의 상대 위치 (0 = 수리 안 함)

var _grid: BuildGrid
var _order := Order.IDLE
var _path := PackedVector2Array()
var _index := 0
var _repair_target: Tower
var _logged_repair: Tower   # 플레이 로그: 같은 건물 연속 수리는 1회로 센다
var _drive := Vector2.ZERO  # 서버 전용: 조종 입력 (길이 0~1, 월드 방향)
var _drive_age := 0.0       # 마지막 입력 이후 시간. 입력이 끊기면 멈춘다


## 서버 전용: add_child 전에 호출한다.
func setup(grid: BuildGrid, p_owner: int, pos: Vector2, p_kind: String = "worker") -> void:
	_grid = grid
	owner_peer = p_owner
	position = pos
	kind = p_kind


func _ready() -> void:
	add_to_group("units")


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

func command_move(target: Vector2) -> void:
	_logged_repair = null
	_order = Order.MOVE
	_repair_target = null
	_set_path(target)


func command_repair(tower: Tower) -> void:
	_logged_repair = null
	_order = Order.REPAIR
	_repair_target = tower
	_set_path(tower.position)


## 조종 입력. 움직이기 시작하면 수리 명령은 취소된다.
func drive(dir: Vector2) -> void:
	_drive = dir.limit_length(1.0)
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
	if not multiplayer.is_server() or not GameState.running:
		return
	if is_drone():
		_drone_process(delta)
		return
	var fx := Vector2.ZERO

	_drive_age += delta
	if _drive_age > DRIVE_TIMEOUT:
		_drive = Vector2.ZERO
	if _drive != Vector2.ZERO:
		var speed: float = Balance.WORKER["speed"] * (1.0 + Upgrades.mod(owner_peer, "worker_speed"))
		_move_with_collision(_drive * speed * delta)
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

	if _index < _path.size():
		var target := _path[_index]
		if position.distance_to(target) > 0.5:
			facing = position.angle_to_point(target)
		var speed: float = Balance.WORKER["speed"] * (1.0 + Upgrades.mod(owner_peer, "worker_speed"))
		position = position.move_toward(target, speed * delta)
		if position.distance_to(target) < 0.5:
			_index += 1
	elif _order == Order.MOVE:
		_order = Order.IDLE

	if repair_fx != fx:
		repair_fx = fx


## 바위·막는 건물에 부딪히면 그 축으로는 멈춘다 (벽을 따라 미끄러진다).
func _move_with_collision(step: Vector2) -> void:
	var p := position
	p.x += step.x
	if not _fits(p):
		p.x = position.x
	p.y += step.y
	if not _fits(p):
		p.y = position.y
	position = p


## 몸(반지름 r 정사각형)의 네 귀퉁이가 모두 걸을 수 있는 칸에 있는지.
## 이미 겹쳐 있던 칸은 봐준다 (발밑에 벽이 지어져 갇히지 않게).
func _fits(p: Vector2) -> bool:
	var r: float = Balance.WORKER["radius"]
	for corner in [Vector2(-r, -r), Vector2(r, -r), Vector2(-r, r), Vector2(r, r)]:
		var cell := _grid.pos_to_cell(p + corner)
		if not _grid.is_walkable(cell) and cell != _grid.pos_to_cell(position + corner):
			return false
	return true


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
