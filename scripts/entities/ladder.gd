class_name Ladder
extends Node2D
## 사다리: 사다리병이 막힌 벽 바깥 칸(foot)에서 벽(wall)에 기대어 세운다.
##
## 세우는 중(progress 0 → 1): 사다리병이 발치에 서 있어야 한다. 죽거나 밀려나면 사다리를 거둔다.
## 다 세우면(installed): 경로에서 그 벽 칸 비용이 낮아져 모든 적이 벽을 부수지 않고 넘어온다.
## 넘어가는 경우: HP 0 (포탑) / 일꾼이 E / 든 통나무가 사다리 끝에 닿음 / 기댄 벽이 부서짐 /
##   내려설 칸(벽 안쪽)에 벽을 지음
##   → 오르던 적은 바깥쪽 절반이면 떨어진다 (Enemy 가 매 프레임 사다리가 살아 있는지 본다).
##
## 모든 피어가 GameWorld._spawn_ladder 로 같은 이름으로 만든다. progress·hp 는 복제하고,
## 설치·넘어짐은 RPC 로 모두에게 알린다 (경로 미리보기도 바뀌어야 하므로).

var foot := Vector2i.ZERO   # 사다리 발 칸 (벽 바깥)
var wall := Vector2i.ZERO   # 기댄 벽 칸
var exit := Vector2i.ZERO   # 넘어와서 내려서는 칸 (벽 안쪽)
## 복제
var progress := 0.0
var hp: float = Balance.LADDER["hp"]
var max_hp: float = Balance.LADDER["hp"]
var installed := false

var carrier: Enemy          # 서버 전용: 세우는 중인 사다리병
var gone := false           # 넘어졌다 (queue_free 직전)
var _grid: BuildGrid


## 모든 피어에서 add_child 전에 호출한다.
func setup(grid: BuildGrid, p_foot: Vector2i, p_wall: Vector2i) -> void:
	_grid = grid
	foot = p_foot
	wall = p_wall
	exit = wall + (wall - foot)
	position = grid.cell_to_pos(foot)
	var sync := MultiplayerSynchronizer.new()
	sync.name = "Sync"
	var cfg := SceneReplicationConfig.new()
	for prop in [".:progress", ".:hp"]:
		cfg.add_property(NodePath(prop))
		cfg.property_set_replication_mode(NodePath(prop), SceneReplicationConfig.REPLICATION_MODE_ON_CHANGE)
	sync.replication_config = cfg
	add_child(sync)


func _ready() -> void:
	add_to_group("ladders")
	_grid.ladders[wall] = self


func _exit_tree() -> void:
	if _grid.ladders.get(wall) == self:
		_grid.clear_ladder(wall)


## 사다리가 바깥에서 벽 쪽으로 향하는 방향 (단위 벡터)
func dir() -> Vector2:
	return Vector2(wall - foot)


## 사다리 가운데 (포탑이 노리는 곳)
func mid_pos() -> Vector2:
	return (foot_pos() + wall_pos()) * 0.5


func exit_pos() -> Vector2:
	return _grid.cell_to_pos(exit)


func foot_pos() -> Vector2:
	return _grid.cell_to_pos(foot)


func wall_pos() -> Vector2:
	return _grid.cell_to_pos(wall)


## 일꾼·통나무가 사다리에 닿았는지: 발 쪽 또는 벽 위 끝 쪽까지의 가까운 거리
func distance_to_point(p: Vector2) -> float:
	return minf(p.distance_to(foot_pos()), p.distance_to(wall_pos()))


# ---------------------------------------------------------------- 서버 전용

func _physics_process(delta: float) -> void:
	if not multiplayer.is_server() or gone:
		return
	if _grid.blocker_at(wall) == null:
		fall("")    # 기댄 벽이 부서졌다
		return
	if not _grid.is_open_floor(exit):
		fall("")    # 내려설 칸을 벽으로 막았다
		return
	if _log_pushing():
		fall("통나무로 사다리를 밀어 넘어뜨렸다!")
		return
	if installed:
		return
	var setup_sec: float = Balance.ENEMIES["ladder"]["ladder_setup_sec"]
	if carrier == null or not is_instance_valid(carrier) or not carrier.is_alive() \
			or carrier.position.distance_to(foot_pos()) > Balance.CELL_SIZE * 0.9:
		if carrier and is_instance_valid(carrier):
			carrier.ladder_aborted()
		fall("")    # 세우던 사다리병이 죽거나 밀려났다
		return
	progress = minf(1.0, progress + delta / setup_sec)
	if progress >= 1.0:
		carrier.ladder_installed()
		carrier = null
		_install.rpc()
		GameState.announce("사다리가 걸렸다! 적이 벽을 넘어온다 — E로 넘어뜨리세요")


## 든 통나무가 사다리 끝(벽 위) 또는 발에 닿으면 넘어간다
func _log_pushing() -> bool:
	var touch: float = Balance.LOG["thickness"] * 0.5 + Balance.CELL_SIZE * 0.5 + 6.0
	for node in get_tree().get_nodes_in_group("logs"):
		var lg := node as LogProp
		if lg.is_held() and not lg.is_broken():
			if lg.distance_to_point(wall_pos()) <= touch or lg.distance_to_point(foot_pos()) <= touch:
				return true
	return false


## 서버 전용: 포탑에 맞는다
func take_damage(amount: float) -> void:
	if gone:
		return
	hp = maxf(0.0, hp - amount)
	if hp <= 0.0:
		fall("사다리가 부서졌다!")


## 서버 전용: 넘어뜨린다 (사라진다). text 가 있으면 알림.
func fall(text: String) -> void:
	if gone:
		return
	gone = true
	if carrier and is_instance_valid(carrier):
		carrier.ladder_aborted()
	if text != "":
		GameState.announce(text)
	_fall.rpc()


# ---------------------------------------------------------------- RPC (서버 → 전원)

@rpc("authority", "call_local", "reliable")
func _install() -> void:
	installed = true
	progress = 1.0
	_grid.set_ladder_installed(wall, true)


@rpc("authority", "call_local", "reliable")
func _fall() -> void:
	gone = true
	_grid.clear_ladder(wall)
	queue_free()
