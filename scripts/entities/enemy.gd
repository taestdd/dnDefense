class_name Enemy
extends BodyAgent
## 적 유닛. 이동·공격·피격 로직은 서버에서만 돈다.
## 위치·체력·종류·땅속 상태는 enemy.tscn 의 MultiplayerSynchronizer 가 클라이언트로 복제한다.
## 모습은 EnemyView3D 가 3D로 그린다 (공격 이펙트는 attack_fx_* 를 읽는다).
##
## 기본 동작: 코어까지 가장 싼 경로를 따라가다가 막는 건물이 있으면 부순다.
##   근접   — 바로 앞 칸의 건물을 때린다
##   원거리 — 사거리 안의 포탑을 먼저 쏘고, 없으면 경로상 다음 건물을 사거리에서 쏜다
## 보스 기믹: splash(주변 건물 피해), relocate_at(HP가 줄면 옆 입구로 이동),
##            summon(주기적으로 졸개 소환), aura(주변 적 공속 증가)
## 상태 이상: 함정(이속 감소), 냉각탄(이속·공속 감소)
## 어픽스: GameState.affixes 에 따라 분노/신속/분열/장갑/도약/방해/떼거리/재생
## 몸 충돌(BodyAgent): 적끼리, 일꾼과 부딪히고 무게(mass)만큼 밀친다. 일꾼이 몸으로 막고 있으면
##   밀면서 때린다 — 일꾼보다 무겁거나 여럿이 함께 밀면 밀려난다. 일꾼은 HP 0이면 기절한다.
## 접촉 공격: 가는 쪽에 닿은 통나무·일꾼은 바로 때리고, 앞을 막은 벽은 막혀서 느려지면 바로 때린다
##   (경로가 그 벽을 지나지 않아도). 통나무를 든 일꾼을 때리면 통나무가 대신 맞는다.
## 사다리: 사다리병(has_ladder)은 막힌 벽 앞에서 벽을 때리는 대신 사다리를 세운다 (Ladder).
##   걸린 사다리는 모든 적이 넘는다 — 발 → 벽 위 → 안쪽 칸으로 몸 충돌 없이(유령) 천천히 움직인다.
##   오르는 중(벽 위에 닿기 전) 사다리가 넘어가면 바깥으로 떨어져 피해를 입는다.

var type_id := "runner"
var hp := 40.0
var max_hp := 40.0
var burrowed := false:   # 땅속 이동 중 (보스 기믹)
	set(value):
		burrowed = value
		visible = not value

var entrance := 0      # 서버 전용: 나온 입구 번호
## 복제: 사다리를 메고 있다 (사다리병, 세우기 전)
var has_ladder := false
## 복제: 사다리를 오른 높이 (0 = 땅, 1 = 벽 위) — 3D 화면이 띄워 그린다
var climb_h := 0.0

const ARRIVE_DIST := 4.0
const OFF_PATH_DIST := 1.5 * Balance.CELL_SIZE   # 이보다 멀리 밀려나면 경로를 다시 찾는다

var _grid: BuildGrid
var _spawner: WaveSpawner
var _is_child := false   # 분열·소환으로 생긴 적 (다시 분열하지 않음)
var _path := PackedVector2Array()
var _index := 0
var _dead := false
var _attack_cd := 0.0
var _slow_time := 0.0
var _slow_ratio := 0.0
var _chill_time := 0.0
var _chill_ratio := 0.0
var _leapt := false
var _summon_timer := 0.0
var _relocated := false
var _relocate_timer := 0.0
var _raising: Ladder              # 세우는 중인 사다리
var _raise_retry := 0.0           # 사다리를 거둔 뒤 다시 세우기까지
var _climb: Ladder                # 오르내리는 중인 사다리 (넘어가면 해제될 수 있음)
var _climbing := false
var _side := 1.0                  # 앞이 적에게 막히면 비켜설 쪽 (태어날 때 랜덤으로 정해 무리가 양옆으로 퍼진다)
var _climb_pts := PackedVector2Array()   # 발 → 벽 위 → 안쪽 칸
var _climb_i := 0
## 로컬 전용 (모든 피어): 마지막 공격 — 3D 화면이 공격 동작·탄도선을 그리는 데 쓴다
var attack_fx_target := Vector2.ZERO   # 맞은 곳의 상대 위치
var attack_fx_msec := -100000          # 공격한 시각 (Time.get_ticks_msec)


## 서버 전용: add_child 전에 호출한다.
func setup(grid: BuildGrid, spawner: WaveSpawner, p_type: String, p_entrance: int, pos: Vector2,
		hp_ratio: float = 1.0, is_child: bool = false) -> void:
	_grid = grid
	_spawner = spawner
	type_id = p_type
	entrance = p_entrance
	position = pos
	_is_child = is_child
	max_hp = maxf(1.0, data()["hp"] * hp_ratio)
	hp = max_hp
	_summon_timer = data().get("summon_every", 0.0)
	has_ladder = data().has("ladder_setup_sec") and not is_child
	_side = 1.0 if randf() < 0.5 else -1.0
	setup_body(body_radius(), data()["mass"], Balance.LAYER_ENEMY,
		Balance.LAYER_TERRAIN | Balance.LAYER_WORKER | Balance.LAYER_ENEMY | Balance.LAYER_PROP)


## 충돌 반지름 (큰 적도 한 칸 통로를 지나가도록 상한을 둔다)
func body_radius() -> float:
	return minf(float(data()["radius"]), Balance.MAX_BODY_RADIUS)


func _ready() -> void:
	add_to_group("enemies")
	if is_boss():
		add_to_group("bosses")
	if multiplayer.is_server() and _grid:
		_grid.grid_changed.connect(_repath)
		_repath()


func data() -> Dictionary:
	return Balance.ENEMIES[type_id]


func is_alive() -> bool:
	return not _dead


func is_boss() -> bool:
	return data().get("boss", false)


## 포탑이 노릴 수 있는지 (땅속 이동 중이면 안 됨)
func is_targetable() -> bool:
	return not _dead and not burrowed


## 냉각탄: 이속·공속 감소
func chill(ratio: float, seconds: float) -> void:
	_chill_ratio = ratio
	_chill_time = seconds


func _physics_process(delta: float) -> void:
	if not multiplayer.is_server() or _dead:
		return
	if not GameState.running:
		steer(Vector2.ZERO)
		return
	var d := data()

	# 보스 기믹: 땅속 이동
	if _relocate_timer > 0.0:
		_relocate_timer -= delta
		if _relocate_timer <= 0.0:
			teleport(_grid.cell_to_pos(_grid.spawns[entrance]))
			set_ghost(false)
			burrowed = false
			_repath()
		return

	_attack_cd -= delta
	_slow_time -= delta
	_chill_time -= delta

	# 어픽스 재생
	if GameState.has_affix("regen") and hp < max_hp:
		hp = minf(max_hp, hp + max_hp * GameState.affix_value("regen", 0.0) * delta)

	# 보스 기믹: 소환
	if d.has("summon_every"):
		_summon_timer -= delta
		if _summon_timer <= 0.0:
			_summon_timer = d["summon_every"]
			_summon()

	# 사다리: 오르내리는 중 / 세우는 중이면 그것만 한다
	if _climbing:
		_climb_process(delta)
		return
	_raise_retry -= delta
	if _raising:
		hold()   # 무리에 밀려도 제자리를 버틴다 (밀려나 발 칸을 벗어나면 사다리를 거둔다)
		return

	var cur := _grid.pos_to_cell(position)
	if _grid.is_core(cur):
		_dead = true
		var dmg: int = d["core_damage"]
		Playtest.enemy_leaked(type_id, entrance, GameState.core_hp if dmg < 0 else dmg)
		GameState.damage_core(GameState.core_hp if dmg < 0 else dmg)
		queue_free()
		return
	var trap := _grid.trap_at(cur)
	if trap:
		_slow_time = trap.data["slow_sec"]
		_slow_ratio = trap.data["slow"]

	if _index >= _path.size():
		_repath()
		steer(Vector2.ZERO)
		return
	# 일꾼·다른 적에게 밀려 길에서 멀어지면 지금 자리에서 다시 찾는다
	if position.distance_to(_path[_index]) > OFF_PATH_DIST:
		_repath()
		if _path.is_empty():
			steer(Vector2.ZERO)
			return
	_skip_passed_points()
	if _try_start_climb():
		return

	var target_building := _pick_attack_target(cur)
	if target_building:
		steer(Vector2.ZERO)
		if _try_raise_ladder(cur, target_building):
			return
		if _try_leap(target_building):
			return
		if _attack_cd <= 0.0:
			_attack_cd = _attack_interval()
			_attack(target_building)
		return

	var target := _path[_index]
	var to := target - position
	if to.length() < ARRIVE_DIST:
		_index += 1
	if _hit_contact(to):
		return
	# 앞의 적에게 막혀 못 가면 옆으로 비켜선다: 모두 같은 점으로 가면 한 줄로 늘어서서
	# 맨 앞 하나만 벽을 때리고, 뒤의 적(사다리병 포함)은 벽에 닿지도 못한다
	if linear_velocity.length() < _speed() * 0.3 and _enemy_ahead(to):
		to += to.normalized().orthogonal() * _side * Balance.CELL_SIZE
	# 감속은 마지막 점에서만: 중간 점마다 감속하면 무리 속에서 밀 힘이 거의 안 나와 뭉쳐 멈춘다
	var spd := _speed()
	if _index >= _path.size() - 1:
		spd = minf(spd, to.length() / delta)
	steer(to.normalized() * spd if to.length() > 0.01 else Vector2.ZERO)


# ---------------------------------------------------------------- 사다리

## 사다리병: 경로가 막힌 벽 바로 앞(상하좌우)에 서 있고, 벽 너머가 내려설 수 있는 칸이면 사다리를 세운다.
func _try_raise_ladder(cur: Vector2i, blocker: Tower) -> bool:
	if not has_ladder or _raise_retry > 0.0 or data().get("attack_range", 0.0) > 0.0:
		return false
	var d := blocker.cell - cur
	if absi(d.x) + absi(d.y) != 1 or _grid.ladders.has(blocker.cell):
		return false
	if not _grid.is_open_floor(blocker.cell + d):
		return false   # 벽이 2줄이거나 너머가 바위면 못 넘는다 → 그냥 때린다
	var world := Upgrades.world as GameWorld
	if world == null:
		return false
	_raising = world.spawn_ladder(self, cur, blocker.cell)
	return _raising != null


## Ladder 가 부른다: 다 세웠다 → 이제 평범한 적처럼 넘어간다
func ladder_installed() -> void:
	has_ladder = false
	_raising = null
	_repath()


## Ladder 가 부른다: 세우던 사다리를 거뒀다 (밀려남·넘어뜨림). 사다리는 아직 메고 있다.
func ladder_aborted() -> void:
	_raising = null
	_raise_retry = 1.5


## 다음 경로점이 사다리가 걸린 벽이고 바로 앞이면 오르기 시작한다.
func _try_start_climb() -> bool:
	if _index >= _path.size():
		return false
	var cell := _grid.pos_to_cell(_path[_index])
	if not _grid.has_ladder(cell) or position.distance_to(_path[_index]) > Balance.CELL_SIZE * 1.3:
		return false
	var ladder: Ladder = _grid.ladders[cell]
	_climb = ladder
	_climbing = true
	_climb_pts = PackedVector2Array([ladder.foot_pos(), ladder.wall_pos(), ladder.exit_pos()])
	_climb_i = 0
	set_ghost(true)
	return true


func _climb_process(delta: float) -> void:
	var ladder_ok := is_instance_valid(_climb) and not _climb.gone
	if not ladder_ok and _climb_i <= 1:
		# 벽 위에 닿기 전에 사다리가 넘어갔다 → 바깥으로 떨어진다
		var foot := _climb_pts[0]
		_end_climb(foot)
		take_damage(Balance.LADDER["fall_damage"])
		return
	var target := _climb_pts[_climb_i]
	var speed := _speed() * float(Balance.LADDER["climb_speed_mult"])
	position = position.move_toward(target, speed * delta)
	# 높이: 발 → 벽 위로 오르고, 벽 위 → 안쪽으로 내려간다
	if _climb_i == 1:
		climb_h = 1.0 - clampf(position.distance_to(target) / _climb_pts[0].distance_to(target), 0.0, 1.0)
	elif _climb_i == 2:
		climb_h = clampf(position.distance_to(target) / _climb_pts[1].distance_to(target), 0.0, 1.0)
	if position.distance_to(target) < 1.0:
		_climb_i += 1
		if _climb_i >= _climb_pts.size():
			_end_climb(position)


func _end_climb(pos: Vector2) -> void:
	_climb = null
	_climbing = false
	climb_h = 0.0
	set_ghost(false)
	teleport(pos)
	_repath()


## 무리에 밀려 경로점을 이미 지나쳤거나 몸이 닿을 만큼 가까우면 다음 점으로 넘어간다.
## 정확히 4px 안에 들어가야만 넘어가면, 밀려서 지나친 적이 거꾸로 돌아가려 해서
## 같은 점을 둘러싼 채 서로 밀며 멈춘다 (통나무가 부서진 직후처럼 뭉쳐 있을 때).
func _skip_passed_points() -> void:
	var arrive := maxf(ARRIVE_DIST, body_radius())
	while _index < _path.size() - 1:
		var p := _path[_index]
		var seg := _path[_index + 1] - p
		var d := position.distance_to(p)
		if d < arrive or (d < OFF_PATH_DIST and (position - p).dot(seg) >= 0.0):
			_index += 1
		else:
			break


## 가려는 쪽(to)에 닿은 통나무·일꾼·벽을 바로 때린다. 때리면서도 계속 민다.
func _hit_contact(to: Vector2) -> bool:
	var victim: Node2D = _contact_target(to)
	if victim == null:
		return false
	steer(to.normalized() * _speed())
	if _attack_cd <= 0.0:
		_attack_cd = _attack_interval()
		var dmg: float = data()["building_damage"] * GameState.affix_value("building_damage")
		if victim is Tower:
			if _try_raise_ladder(_grid.pos_to_cell(position), victim):
				return true
			_attack(victim)
		elif victim is LogProp:
			var lg := victim as LogProp
			var hit := lg.closest_point(position)
			lg.take_damage(dmg)
			_shot_fx.rpc(hit)
		elif victim is Unit:
			var u := victim as Unit
			if u.carrying:   # 들고 있는 통나무가 대신 맞는다
				u.carrying.take_damage(dmg)
			else:
				u.take_damage(dmg)
			_shot_fx.rpc(u.position)
	return true


## 가는 쪽으로 몸이 닿은 다른 적이 있나
func _enemy_ahead(to: Vector2) -> bool:
	var dir := to.normalized()
	for node in get_tree().get_nodes_in_group("enemies"):
		var e := node as Enemy
		if e == self or e._climbing or e.burrowed:
			continue
		var off := e.position - position
		var reach := body_radius() + e.body_radius() + 4.0
		if off.length_squared() <= reach * reach and off.normalized().dot(dir) > 0.5:
			return true
	return false


## 때릴 대상: 통나무 → 일꾼 → (막혀서 느려졌으면) 앞을 막은 벽
func _contact_target(to: Vector2) -> Node2D:
	var lg := _log_ahead(to)
	if lg:
		return lg
	var dir := to.normalized()
	var reach := body_radius() + float(Balance.WORKER["radius"]) + 4.0
	for node in get_tree().get_nodes_in_group("units"):
		var u := node as Unit
		if u.is_drone() or u.stunned:
			continue
		var off := u.position - position
		if off.length() <= reach and off.normalized().dot(dir) > 0.3:
			return u
	if linear_velocity.length() < _speed() * 0.5:
		var probe := position + dir * (body_radius() + 6.0)
		var probe_cell := _grid.pos_to_cell(probe)
		var wall := _grid.blocker_at(probe_cell)
		if wall and not _grid.has_ladder(probe_cell):
			return wall
	return null


## 몸에 닿아 있고 가려는 쪽에 있는 통나무
func _log_ahead(to: Vector2) -> LogProp:
	var reach := body_radius() + float(Balance.LOG["thickness"]) * 0.5 + 4.0
	for node in get_tree().get_nodes_in_group("logs"):
		var lg := node as LogProp
		if lg.is_broken():
			continue
		var off := lg.closest_point(position) - position
		if off.length() <= reach and off.dot(to) > 0.0:
			return lg
	return null


func _speed() -> float:
	var s: float = data()["speed"] * GameState.affix_value("speed")
	if _slow_time > 0.0:
		s *= 1.0 - _slow_ratio
	if _chill_time > 0.0:
		s *= 1.0 - _chill_ratio
	return s


func _attack_interval() -> float:
	var interval: float = data()["attack_interval"]
	if _chill_time > 0.0:
		interval /= 1.0 - _chill_ratio
	interval /= 1.0 + _aura_bonus()
	return interval


## 군단장 오라: 가까운 군단장이 있으면 공속 +30%
func _aura_bonus() -> float:
	for node in get_tree().get_nodes_in_group("bosses"):
		var b := node as Enemy
		if b == self or not b.is_targetable():
			continue
		var bd := b.data()
		if bd.has("aura_range") and b.position.distance_to(position) <= float(bd["aura_range"]):
			return bd["aura_attack_speed"]
	return 0.0


func _pick_attack_target(cur: Vector2i) -> Tower:
	var d := data()
	var attack_range: float = d.get("attack_range", 0.0)
	if attack_range <= 0.0:
		# 근접: 다음 칸이 벽/포탑이면 그걸 때린다
		var next_cell := _grid.pos_to_cell(_path[_index])
		var blocker := _grid.blocker_at(next_cell) if next_cell != cur and not _grid.has_ladder(next_cell) else null
		# 밀려나 있으면 벽에 붙을 때까지 다가간다 (멀리서 때리지 않게)
		if blocker and position.distance_to(blocker.position) > Balance.CELL_SIZE * 0.5 + body_radius() + 6.0:
			return null
		return blocker

	if d.get("prefers_turrets", false):
		var best: Tower = null
		var best_d := attack_range * attack_range
		for t: Tower in _grid.towers.values():
			if t.is_alive() and t.is_shooter():
				var dist := position.distance_squared_to(t.position)
				if dist <= best_d:
					best_d = dist
					best = t
		if best:
			return best
	# 경로상 첫 번째 막는 건물이 사거리 안이면 그걸 쏜다
	for i in range(_index, _path.size()):
		var c := _grid.pos_to_cell(_path[i])
		var b := _grid.blocker_at(c)
		if b and _grid.has_ladder(c):
			continue   # 사다리로 넘을 벽
		if b:
			return b if position.distance_to(b.position) <= attack_range else null
	return null


## 어픽스 도약: 막는 건물을 처음 만났을 때 한 번, 그 건물 너머 칸으로 뛰어넘는다.
func _try_leap(blocker: Tower) -> bool:
	if _leapt or not GameState.has_affix("leap") or is_boss() or data().get("attack_range", 0.0) > 0.0:
		return false
	_leapt = true
	# 경로에서 그 건물 다음 칸 중 막히지 않은 첫 칸
	var found := false
	for i in range(_index, _path.size()):
		var c := _grid.pos_to_cell(_path[i])
		if c == blocker.cell:
			found = true
			continue
		if found and not _grid.blocker_at(c):
			teleport(_path[i])
			_index = i
			_shot_fx.rpc(blocker.position)
			return true
		if found:
			break
	return false


func _attack(target: Tower) -> void:
	var d := data()
	var dmg: float = d["building_damage"] * GameState.affix_value("building_damage")
	var center := target.cell
	var jam := GameState.has_affix("jam")
	var owner_peer := target.owner_peer
	var was_wall := target.is_wall()
	target.take_damage(dmg, jam)
	var splash: float = d.get("splash", 0.0)
	if splash > 0.0:
		for dx in [-1, 0, 1]:
			for dy in [-1, 0, 1]:
				if dx == 0 and dy == 0:
					continue
				var b := _grid.blocker_at(center + Vector2i(dx, dy))
				if b:
					b.take_damage(dmg * splash, jam)
	# 가시 벽: 때린 적에게 반사
	if was_wall and Upgrades.flag(owner_peer, "thorns"):
		take_damage(Balance.THORNS_DAMAGE)
	_shot_fx.rpc(_grid.cell_to_pos(center))


## 서버 전용. from_turret: 포탑 공격이면 어픽스 "장갑"이 적용된다.
func take_damage(amount: float, from_turret: bool = false) -> void:
	if not is_targetable():
		return
	if from_turret:
		amount *= GameState.affix_value("turret_damage")
	hp -= amount
	if hp <= 0.0:
		_die()
		return
	var relocate_at: float = data().get("relocate_at", 0.0)
	if not _relocated and relocate_at > 0.0 and hp <= max_hp * relocate_at:
		_start_relocate()


func _die() -> void:
	_dead = true
	if _raising and is_instance_valid(_raising):
		_raising.fall("")
	if _climbing:
		climb_h = 0.0
	Playtest.enemy_killed(type_id)
	GameState.add_gold_all(data()["gold"])
	# 어픽스 분열: 일반 적은 죽을 때 작은 적 2마리
	if GameState.has_affix("split") and not is_boss() and not _is_child and _spawner:
		var a: Dictionary = Balance.AFFIXES["split"]
		for i in int(a["split_count"]):
			_spawner.spawn_enemy(type_id, entrance, position + Vector2(randf_range(-6, 6), randf_range(-6, 6)),
				max_hp / data()["hp"] * float(a["split_hp"]), true)
	queue_free()


## 군단장: 졸개 소환 (수는 인원 보정)
func _summon() -> void:
	if _spawner == null:
		return
	var d := data()
	var count := ceili(float(d["summon_count"]) * _spawner.player_ratio())
	for i in count:
		_spawner.spawn_enemy(d["summon_type"], entrance, position + Vector2(randf_range(-10, 10), randf_range(-10, 10)), 1.0, true)
	GameState.announce("%s 졸개 %d마리를 불렀다!" % [Balance.josa(d["name"], "이", "가"), count])


## 보스 기믹: 땅속으로 사라졌다가 시계 방향 옆 입구에서 다시 나온다.
func _start_relocate() -> void:
	_relocated = true
	entrance = _grid.next_entrance(entrance)
	_relocate_timer = data().get("relocate_sec", 3.0)
	burrowed = true
	set_ghost(true)
	GameState.announce("%s 땅속으로 사라졌다! %s 입구로 이동 중" % [Balance.josa(data()["name"], "이", "가"), _grid.entrance_name(entrance)])


## 맵이 바뀌면(건설·파괴) 현재 칸에서 경로를 다시 찾는다.
func _repath() -> void:
	if burrowed or _climbing:
		return
	_path = _grid.enemy_path(position)
	_index = 0


@rpc("authority", "call_local", "unreliable")
func _shot_fx(target_pos: Vector2) -> void:
	attack_fx_target = target_pos - position
	attack_fx_msec = Time.get_ticks_msec()
