class_name Unit
extends Node2D
## 일꾼. 플레이어가 조종하며, 싸우지 않고 건물을 수리한다 (무료, 초당 HP 20).
## kind == "drone" 이면 카드 "수리 드론": 조종할 수 없고, 주인의 가장 약한 건물로 날아가 자동 수리한다.
## 명령(이동/수리/정지)은 서버가 받아 실행하고, 위치·방향·수리 이펙트는 unit.tscn 의
## MultiplayerSynchronizer 가 복제한다. 선택(selected)은 각자 화면에서만 쓰는 로컬 상태다.

enum Order { IDLE, MOVE, REPAIR }

# 스폰 시 1회 복제
var owner_peer := 1
var kind := "worker"
# 계속 복제
var facing := 0.0:
	set(value):
		facing = value
		queue_redraw()
var repair_fx := Vector2.ZERO:   # 수리 중인 건물의 상대 위치 (0 = 수리 안 함)
	set(value):
		repair_fx = value
		queue_redraw()

## 로컬 전용: 내 화면에서 선택됐는지
var selected := false:
	set(value):
		selected = value
		queue_redraw()

var _grid: BuildGrid
var _order := Order.IDLE
var _path := PackedVector2Array()
var _index := 0
var _repair_target: Tower
var _logged_repair: Tower   # 플레이 로그: 같은 건물 연속 수리는 1회로 센다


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


# ---------------------------------------------------------------- 그리기

func _draw() -> void:
	var r: float = Balance.WORKER["radius"]
	var color_idx: int = Net.players.get(owner_peer, {}).get("color", 0)
	var color: Color = Balance.PLAYER_COLORS[color_idx]
	if is_drone():
		var d: float = Balance.DRONE["radius"]
		draw_colored_polygon(PackedVector2Array([Vector2(0, -d), Vector2(d, 0), Vector2(0, d), Vector2(-d, 0)]), color)
		if repair_fx != Vector2.ZERO:
			draw_line(Vector2.ZERO, repair_fx, Color(0.4, 1.0, 0.5, 0.7), 1.5)
		return
	if selected:
		draw_arc(Vector2.ZERO, r + 5.0, 0.0, TAU, 32, Color(0.3, 1.0, 0.4), 2.0)
	draw_circle(Vector2.ZERO, r, color)
	draw_arc(Vector2.ZERO, r, 0.0, TAU, 32, Color(1, 1, 1, 0.8), 1.5)
	var dir := Vector2.from_angle(facing)
	draw_line(Vector2.ZERO, dir * (r + 4.0), Color(1, 1, 1, 0.9), 3.0)
	if repair_fx != Vector2.ZERO:
		# 수리 이펙트: 깜빡이는 초록 선
		var a := 0.5 + 0.5 * sin(Time.get_ticks_msec() * 0.02)
		draw_line(dir * r, repair_fx, Color(0.4, 1.0, 0.5, a), 2.0)


func _process(_delta: float) -> void:
	if repair_fx != Vector2.ZERO:
		queue_redraw()
