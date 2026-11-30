class_name Tower
extends Node2D
## 건물 (벽·포탑·함정). 모든 피어가 서버가 정한 같은 이름(T번호)으로 생성하므로 RPC 경로가 일치한다.
## HP 변화·공격 판정은 서버만 하고, HP는 0.1초 간격으로, 파괴와 발사 이펙트는 즉시 방송한다.
##
## 카드 효과 (주인 기준, 수치는 Upgrades.tower_mod 로 협동 공유 포함)
##   벽: HP 보정, 재생 벽, 폭발 잔해, 불굴, 수리 시너지(수리 중 피해 감소)
##   포탑: 피해·사거리·공속 보정, 관통탄, 냉각탄 / 벽 위 포대(mounted)
##   어픽스 "방해": 공격받은 벽은 잠시 수리 불가
## 모습은 TowerView3D 가 3D로 그린다 (발사 이펙트는 shot_fx_* 를 읽는다).

const HP_SYNC_INTERVAL := 0.1

var type_id := "wall"
var owner_peer := 1
var cell := Vector2i.ZERO
var data: Dictionary = {}
var hp := 0.0
var max_hp := 0.0
var mounted := false   # 벽 위 포대: 벽이 포탑처럼 공격도 한다

## 로컬: 마지막으로 HP가 줄어든 시각 (입구 상태 표시용)
var last_hit_sec := -INF
## 서버 전용
var last_repaired_sec := -INF
var no_repair_until := -INF

var _grid: BuildGrid
var _cooldown := 0.0
## 로컬 전용 (모든 피어): 마지막 발사 — 3D 화면이 포신 방향·반동·탄도선을 그리는 데 쓴다
var shot_fx_target := Vector2.ZERO   # 맞은 적의 상대 위치
var shot_fx_msec := -100000
var _hp_dirty := false
var _hp_sync_timer := 0.0
var _destroyed := false


func setup(grid: BuildGrid, p_type: String, p_owner: int, p_cell: Vector2i) -> void:
	_grid = grid
	type_id = p_type
	owner_peer = p_owner
	cell = p_cell
	position = grid.cell_to_pos(p_cell)
	data = Balance.TOWERS[p_type]
	max_hp = _computed_max_hp()
	hp = max_hp
	if blocks():
		_add_body()


## 몸 충돌: 막는 건물은 칸 전체를 차지하는 단단한 몸체 (부서지면 노드와 함께 사라진다)
func _add_body() -> void:
	var body := StaticBody2D.new()
	body.collision_layer = Balance.LAYER_TERRAIN
	body.collision_mask = 0
	var shape := RectangleShape2D.new()
	shape.size = Vector2(Balance.CELL_SIZE, Balance.CELL_SIZE)
	var cs := CollisionShape2D.new()
	cs.shape = shape
	body.add_child(cs)
	add_child(body)


func blocks() -> bool:
	return data["blocks"]


func is_wall() -> bool:
	return type_id == "wall"


## 공격하는 건물인지 (포탑, 또는 포대를 올린 벽)
func is_shooter() -> bool:
	return data["damage"] > 0.0 or mounted


func is_alive() -> bool:
	return not _destroyed


func needs_repair() -> bool:
	return is_alive() and max_hp > 0.0 and hp < max_hp


func can_be_repaired() -> bool:
	return needs_repair() and _now() >= no_repair_until


static func _now() -> float:
	return Time.get_ticks_msec() / 1000.0


func _computed_max_hp() -> float:
	var base := float(data["hp"])
	if is_wall():
		base *= 1.0 + Upgrades.tower_mod(self, "wall_hp")
	return base


## 포탑 수치 (포대를 올린 벽은 포탑 수치를 쓴다)
func _shooter_data() -> Dictionary:
	return Balance.TOWERS["turret"] if mounted else data


# ---------------------------------------------------------------- 서버 전용

## 카드를 얻는 등 수치가 바뀌면 호출: 최대 HP를 다시 계산하고 HP 비율을 유지한다.
func refresh_stats() -> void:
	if _destroyed or max_hp <= 0.0:
		return
	var ratio := hp / max_hp
	max_hp = _computed_max_hp()
	hp = max_hp * ratio
	_sync_hp.rpc(hp, max_hp)


func take_damage(amount: float, jam: bool = false) -> void:
	if _destroyed or max_hp <= 0.0:
		return
	if Upgrades.flag(owner_peer, "repair_guard") and _now() - last_repaired_sec < 0.5:
		amount *= Balance.REPAIR_GUARD_DAMAGE
	hp = maxf(0.0, hp - amount)
	last_hit_sec = _now()
	if jam:
		no_repair_until = _now() + float(Balance.AFFIXES["jam"]["jam_sec"])
	_hp_dirty = true
	if hp > 0.0:
		return
	# 불굴: 라운드당 1회, 부서질 벽을 HP 50%로 되살린다
	if is_wall() and Upgrades.flag(owner_peer, "undying") and not Upgrades.undying_used.has(owner_peer):
		Upgrades.undying_used[owner_peer] = true
		hp = max_hp * Balance.UNDYING_HP_RATIO
		GameState.announce("불굴! %s의 벽이 다시 일어섰다" % Net.players.get(owner_peer, {}).get("name", "?"))
		return
	Playtest.destroyed(self)
	_destroyed = true
	if is_wall() and Upgrades.flag(owner_peer, "debris"):
		for node in get_tree().get_nodes_in_group("enemies"):
			var e := node as Enemy
			if e.is_targetable() and e.position.distance_to(position) <= Balance.DEBRIS_RADIUS:
				e.take_damage(Balance.DEBRIS_DAMAGE)
		_world_fx(position, Balance.DEBRIS_RADIUS)
	_destroy.rpc()


func repair(amount: float) -> void:
	if not can_be_repaired():
		return
	Playtest.repaired(minf(amount, max_hp - hp))
	hp = minf(max_hp, hp + amount)
	last_repaired_sec = _now()
	_hp_dirty = true


@rpc("authority", "call_local", "reliable")
func mount_turret() -> void:
	mounted = true


func _physics_process(delta: float) -> void:
	if not multiplayer.is_server() or _destroyed:
		return

	# 재생 벽
	if is_wall() and Upgrades.flag(owner_peer, "wall_regen") and hp < max_hp:
		hp = minf(max_hp, hp + max_hp * Balance.WALL_REGEN_RATIO * delta)
		_hp_dirty = true

	_hp_sync_timer -= delta
	if _hp_dirty and _hp_sync_timer <= 0.0:
		_hp_dirty = false
		_hp_sync_timer = HP_SYNC_INTERVAL
		_sync_hp.rpc(hp, max_hp)

	if not GameState.running or not is_shooter():
		return
	_cooldown -= delta
	if _cooldown > 0.0:
		return
	var sd := _shooter_data()
	var range_px: float = sd["range"] + Upgrades.tower_mod(self, "turret_range") * Balance.CELL_SIZE
	# 사다리가 사거리 안에 있으면 그걸 먼저 쏜다 (세우는 중 포함)
	var ladder := _find_ladder(range_px)
	if ladder:
		var ldmg: float = sd["damage"] * (1.0 + Upgrades.tower_mod(self, "turret_damage"))
		ladder.take_damage(ldmg)
		_cooldown = sd["cooldown"] / (1.0 + Upgrades.tower_mod(self, "turret_rate"))
		_shot_fx.rpc(ladder.mid_pos())
		return
	var target := _find_target(range_px)
	if target == null:
		return
	var dmg: float = sd["damage"] * (1.0 + Upgrades.tower_mod(self, "turret_damage"))
	_hit(target, dmg)
	if Upgrades.flag(owner_peer, "pierce"):
		var second := _pierce_target(target)
		if second:
			_hit(second, dmg)
	_cooldown = sd["cooldown"] / (1.0 + Upgrades.tower_mod(self, "turret_rate"))
	_shot_fx.rpc(target.position)


func _hit(e: Enemy, dmg: float) -> void:
	e.take_damage(dmg, true)
	if Upgrades.flag(owner_peer, "frost"):
		e.chill(Balance.FROST_SLOW, Balance.FROST_SEC)


func _find_target(range_px: float) -> Enemy:
	var best: Enemy = null
	var best_d := range_px * range_px
	for node in get_tree().get_nodes_in_group("enemies"):
		var e := node as Enemy
		if e == null or not e.is_targetable():
			continue
		var d := position.distance_squared_to(e.position)
		if d <= best_d:
			best_d = d
			best = e
	return best


func _find_ladder(range_px: float) -> Ladder:
	var best: Ladder = null
	var best_d := range_px * range_px
	for node in get_tree().get_nodes_in_group("ladders"):
		var l := node as Ladder
		if l.gone:
			continue
		var d := position.distance_squared_to(l.mid_pos())
		if d <= best_d:
			best_d = d
			best = l
	return best


## 관통탄: 첫 표적 뒤쪽(포탑에서 더 먼 쪽) 가까이 있는 적 하나
func _pierce_target(first: Enemy) -> Enemy:
	var dir := (first.position - position).normalized()
	var best: Enemy = null
	var best_d := Balance.PIERCE_RADIUS
	for node in get_tree().get_nodes_in_group("enemies"):
		var e := node as Enemy
		if e == first or not e.is_targetable():
			continue
		if (e.position - first.position).dot(dir) <= 0.0:
			continue
		var d := e.position.distance_to(first.position)
		if d <= best_d:
			best_d = d
			best = e
	return best


func _world_fx(pos: Vector2, radius: float) -> void:
	var world := get_parent().get_parent() as GameWorld
	if world:
		world.show_blast(pos, radius)


# ---------------------------------------------------------------- RPC

@rpc("authority", "call_local", "unreliable_ordered")
func _sync_hp(value: float, p_max: float) -> void:
	if value < hp:
		last_hit_sec = _now()
	hp = value
	max_hp = p_max


@rpc("authority", "call_local", "reliable")
func _destroy() -> void:
	_destroyed = true
	_grid.remove_tower(cell)
	queue_free()


@rpc("authority", "call_local", "unreliable")
func _shot_fx(target_pos: Vector2) -> void:
	shot_fx_target = target_pos - position
	shot_fx_msec = Time.get_ticks_msec()
