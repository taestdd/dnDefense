class_name Tower
extends Node2D
## 건물 (벽·포탑·함정). 모든 피어가 서버가 정한 같은 이름(T번호)으로 생성하므로 RPC 경로가 일치한다.
## HP 변화·공격 판정은 서버만 하고, HP는 0.1초 간격으로, 파괴와 발사 이펙트는 즉시 방송한다.
##
## 카드 효과 (주인 기준, 수치는 Upgrades.tower_mod 로 협동 공유 포함)
##   벽: HP 보정, 재생 벽, 폭발 잔해, 불굴, 수리 시너지(수리 중 피해 감소)
##   포탑: 피해·사거리·공속 보정, 관통탄, 냉각탄 / 벽 위 포대(mounted)
##   어픽스 "방해": 공격받은 벽은 잠시 수리 불가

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
var _fx_target := Vector2.ZERO
var _fx_time := 0.0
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
	queue_redraw()


func _physics_process(delta: float) -> void:
	if _fx_time > 0.0:
		_fx_time -= delta
		if _fx_time <= 0.0:
			queue_redraw()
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
	queue_redraw()


@rpc("authority", "call_local", "reliable")
func _destroy() -> void:
	_destroyed = true
	_grid.remove_tower(cell)
	queue_free()


@rpc("authority", "call_local", "unreliable")
func _shot_fx(target_pos: Vector2) -> void:
	_fx_target = target_pos - position
	_fx_time = 0.08
	queue_redraw()


# ---------------------------------------------------------------- 그리기

func _draw() -> void:
	var half := Balance.CELL_SIZE * 0.5 - 2.0
	var rect := Rect2(-half, -half, half * 2.0, half * 2.0)
	var color_idx: int = Net.players.get(owner_peer, {}).get("color", 0)
	var owner_color: Color = Balance.PLAYER_COLORS[color_idx]
	if not blocks():
		# 함정: 바닥 표시
		draw_rect(rect.grow(-4.0), Color(data["color"], 0.6))
		draw_rect(rect.grow(-4.0), owner_color, false, 1.5)
		return
	draw_rect(rect, data["color"])
	draw_rect(rect, owner_color, false, 2.0)
	if data["damage"] > 0.0 or mounted:
		draw_circle(Vector2.ZERO, 6.0, Balance.TOWERS["turret"]["color"] if mounted else Color(0.15, 0.12, 0.08))
	if max_hp > 0.0 and hp < max_hp:
		var bar := Rect2(-half, -half - 6.0, half * 2.0, 4.0)
		draw_rect(bar, Color(0, 0, 0, 0.7))
		var ratio := hp / max_hp
		var col := Color(0.4, 1.0, 0.4) if ratio > 0.5 else (Color(1.0, 0.8, 0.2) if ratio > 0.25 else Color(1.0, 0.3, 0.2))
		draw_rect(Rect2(bar.position, Vector2(bar.size.x * ratio, 4.0)), col)
	if _fx_time > 0.0:
		draw_line(Vector2.ZERO, _fx_target, Color(1, 1, 0.8), 2.0)
