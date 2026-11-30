class_name GameWorld
extends Node2D
## 인게임 월드: 입력 → 서버에 요청 → 서버가 검증 → 모든 피어에 반영.
##
## 조작
##   좌클릭/드래그   내 일꾼 선택 (Shift: 추가 선택)
##   우클릭          땅: 이동 / 건물: 수리
##   S               정지
##   1, 2, 3         건설 모드 (벽·포탑·함정) → 좌클릭으로 건설 (Shift: 연속 건설)
##   ESC / 우클릭    건설 취소
##   N               (방장) 준비 시간 건너뛰기

signal selection_changed(type_id: String)   # 건설 모드 ("" = 선택 모드)
signal units_selected(count: int)
signal entrance_status_changed(statuses: Array[int])

## 입구 상태 (숫자가 클수록 심각)
enum EntranceStatus { OPEN, SECURE, ATTACKED, DANGER, BREACHED }

const DRAG_THRESHOLD := 6.0
const FORMATION_SPACING := 20.0

@export var unit_scene: PackedScene

@onready var grid: BuildGrid = $Grid
@onready var _towers: Node2D = $Towers
@onready var _units: Node2D = $Units
@onready var _waves: WaveSpawner = $WaveSpawner

var build_type := ""
var selected_units: Array[Unit] = []
## 입구 번호 -> 담당 플레이어 peer id (모든 피어가 같은 규칙으로 계산)
var entrance_owner: Array[int] = []

var _last_hover := BuildGrid.NO_CELL
var _hover_timer := 0.0
var _dragging := false
var _drag_start := Vector2.ZERO
var _unit_serial := 0
var _tower_serial := 0
var _hover_cost := 0
var _hover_support := false
var _status_timer := 0.0
var _status: Array[int] = []          # 입구별 상태 (EntranceStatus)
var _alert_cooldown: Array[float] = []
var _round_breached: Dictionary = {}   # 서버 전용: 이번 웨이브에 뚫린 입구
var _barrage_timers: Dictionary = {}   # 서버 전용: peer -> 남은 시간
var _blasts: Array = []                # 로컬: 폭발 이펙트
var _overlay := Node2D.new()   # 드래그 박스, 입구 라벨 (가장 위에 그림)


func _ready() -> void:
	_overlay.z_index = 10
	_overlay.draw.connect(_draw_overlay)
	add_child(_overlay)


func start() -> void:
	_assign_entrances()
	Upgrades.world = self
	selection_changed.emit(build_type)
	_overlay.queue_redraw()
	if multiplayer.is_server():
		if not Upgrades.card_gained.is_connected(_on_card_gained):
			Upgrades.card_gained.connect(_on_card_gained)
		GameState.start_new_game(Net.players.keys())
		Playtest.begin_match()
		var i := 0
		for peer in _sorted_peers():
			for n in Balance.WORKERS_PER_PLAYER:
				_spawn_worker(peer, grid.core_center() + _formation_offset(i, Net.players.size() * Balance.WORKERS_PER_PLAYER) + Vector2(0, 40))
				i += 1
		_waves.begin_game()


## 입구 4개를 참가자에게 번갈아 배정한다. 혼자면 4개 모두 내 담당.
func _assign_entrances() -> void:
	var peers := _sorted_peers()
	entrance_owner.clear()
	for i in grid.spawns.size():
		entrance_owner.append(peers[i % peers.size()])
	var colors: Array[Color] = []
	for peer in entrance_owner:
		colors.append(player_color(peer))
	grid.set_zone_colors(colors)


func player_color(peer: int) -> Color:
	var idx: int = Net.players.get(peer, {}).get("color", 0)
	return Balance.PLAYER_COLORS[idx]


func player_name(peer: int) -> String:
	return Net.players.get(peer, {}).get("name", "?")


## 그 칸에 peer 가 지을 때 비용. 팀원 구역이면 +50% (지원 건설)
func build_cost(cell: Vector2i, type_id: String, peer: int) -> int:
	var cost := float(Balance.TOWERS[type_id]["cost"])
	if type_id == "wall":
		cost *= maxf(0.0, 1.0 - Upgrades.mod(peer, "wall_cost"))
	var z := grid.zone(cell)
	if z >= 0 and z < entrance_owner.size() and entrance_owner[z] != peer and not Upgrades.flag(peer, "expedition"):
		cost *= Balance.SUPPORT_BUILD_COST_MULT
	return ceili(cost)


## 벽 위 포대: 내 벽 칸에 포탑을 지으면 그 벽이 포탑 역할도 한다
func can_mount(cell: Vector2i, type_id: String, peer: int) -> bool:
	var t: Tower = grid.towers.get(cell)
	return (type_id == "turret" and t != null and t.is_wall() and not t.mounted and t.owner_peer == peer
		and Upgrades.flag(peer, "wall_turret"))


## 그 칸 구역의 담당자 (구역 밖이면 -1)
func zone_owner(cell: Vector2i) -> int:
	var z := grid.zone(cell)
	return entrance_owner[z] if z >= 0 and z < entrance_owner.size() else -1


func _sorted_peers() -> Array:
	var peers := Net.players.keys()
	peers.sort()
	return peers


func _process(delta: float) -> void:
	if not GameState.running or build_type == "":
		grid.set_hover(BuildGrid.NO_CELL, false, 0.0)
		_last_hover = BuildGrid.NO_CELL
	else:
		# 적·유닛이 움직이면 건설 가능 여부가 바뀌므로 주기적으로 다시 계산
		_hover_timer -= delta
		var cell := grid.pos_to_cell(get_local_mouse_position())
		if cell != _last_hover or _hover_timer <= 0.0:
			_last_hover = cell
			_hover_timer = 0.1
			var data: Dictionary = Balance.TOWERS[build_type]
			var cost := build_cost(cell, build_type, multiplayer.get_unique_id())
			var me := multiplayer.get_unique_id()
			var placeable := grid.can_build(cell, _occupied_cells()) or can_mount(cell, build_type, me)
			var ok: bool = placeable and GameState.my_gold() >= cost
			grid.set_hover(cell, ok, data["range"])
			_hover_cost = cost
			_hover_support = cost != int(data["cost"])
	if _dragging or build_type != "":
		_overlay.queue_redraw()
	if multiplayer.is_server() and GameState.running:
		_server_tick(delta)
	if not _blasts.is_empty():
		for b in _blasts:
			b["time"] -= delta
		_blasts = _blasts.filter(func(b): return b["time"] > 0.0)
		_overlay.queue_redraw()
	_status_timer -= delta
	if _status_timer <= 0.0:
		_status_timer = 0.25
		_update_entrance_status()


# ---------------------------------------------------------------- 입력

func _unhandled_input(event: InputEvent) -> void:
	if not GameState.running:
		return
	var mb := event as InputEventMouseButton
	if mb:
		_handle_mouse(mb)
		return
	var key := event as InputEventKey
	if key and key.pressed and not key.echo:
		_handle_key(key)


func _handle_mouse(mb: InputEventMouseButton) -> void:
	var pos := get_local_mouse_position()
	if mb.button_index == MOUSE_BUTTON_LEFT:
		if mb.pressed:
			if build_type != "":
				request_build.rpc_id(1, grid.pos_to_cell(pos), build_type)
				if not mb.shift_pressed:
					_set_build_type("")
			else:
				_dragging = true
				_drag_start = pos
		elif _dragging:
			_dragging = false
			_finish_selection(pos, mb.shift_pressed)
			_overlay.queue_redraw()
		get_viewport().set_input_as_handled()
	elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
		if build_type != "":
			_set_build_type("")
		else:
			_send_command(Unit.Order.MOVE, pos)   # 서버가 건물 위 클릭이면 수리로 바꾼다
		get_viewport().set_input_as_handled()


func _handle_key(key: InputEventKey) -> void:
	match key.keycode:
		KEY_ESCAPE:
			_set_build_type("")
		KEY_S:
			_send_command(Unit.Order.IDLE, Vector2.ZERO)
		KEY_N:
			if multiplayer.is_server():
				_waves.skip_prep()
		_:
			for type_id in Balance.TOWERS:
				if Balance.TOWERS[type_id]["key"] == key.keycode:
					_set_build_type(type_id)


func _set_build_type(type_id: String) -> void:
	if build_type == type_id:
		return
	build_type = type_id
	_hover_timer = 0.0
	selection_changed.emit(build_type)


func _finish_selection(end: Vector2, additive: bool) -> void:
	var picked: Array[Unit] = []
	if _drag_start.distance_to(end) < DRAG_THRESHOLD:
		# 클릭: 가장 가까운 내 일꾼 하나
		var best: Unit = null
		var best_d := INF
		for u in _my_units():
			var d := u.position.distance_to(end)
			if d <= float(Balance.WORKER["radius"]) + 6.0 and d < best_d:
				best_d = d
				best = u
		if best:
			picked.append(best)
	else:
		var rect := Rect2(_drag_start, end - _drag_start).abs()
		for u in _my_units():
			if rect.has_point(u.position):
				picked.append(u)

	if not additive:
		for u in _alive_selection():
			u.selected = false
		selected_units.clear()
	for u in picked:
		if not selected_units.has(u):
			u.selected = true
			selected_units.append(u)
	units_selected.emit(selected_units.size())


func _send_command(order: Unit.Order, target: Vector2) -> void:
	var names := PackedStringArray()
	for u in _alive_selection():
		names.append(u.name)
	if not names.is_empty():
		request_command.rpc_id(1, names, order, target)


func _draw_overlay() -> void:
	# 입구 라벨: 방향 + 담당자 색
	var font := ThemeDB.fallback_font
	for i in mini(grid.spawns.size(), entrance_owner.size()):
		var p := grid.cell_to_pos(grid.spawns[i])
		var color_idx: int = Net.players.get(entrance_owner[i], {}).get("color", 0)
		var label := "%s 입구" % grid.entrance_name(i)
		if i < _status.size() and _status[i] >= EntranceStatus.DANGER:
			label += " ⚠" if Time.get_ticks_msec() % 600 < 300 else ""
		var offset := Vector2(-20, -14) if p.y > grid.core_center().y or absf(p.x - grid.core_center().x) > 100.0 else Vector2(-20, 30)
		_overlay.draw_string(font, p + offset, label, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Balance.PLAYER_COLORS[color_idx])
	if build_type != "" and grid._hover_cell != BuildGrid.NO_CELL:
		var text := "%dG" % _hover_cost + (" (지원 +50%)" if _hover_support else "")
		_overlay.draw_string(font, get_local_mouse_position() + Vector2(14, -8), text,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color(1, 0.9, 0.5) if _hover_support else Color.WHITE)
	for b in _blasts:
		var a: float = b["time"] / 0.4
		_overlay.draw_circle(b["pos"], b["radius"], Color(1.0, 0.6, 0.2, 0.35 * a))
		_overlay.draw_arc(b["pos"], b["radius"], 0.0, TAU, 32, Color(1.0, 0.8, 0.3, a), 2.0)
	if _dragging:
		var rect := Rect2(_drag_start, get_local_mouse_position() - _drag_start).abs()
		_overlay.draw_rect(rect, Color(0.3, 1.0, 0.4, 0.12))
		_overlay.draw_rect(rect, Color(0.3, 1.0, 0.4, 0.8), false, 1.0)


# ---------------------------------------------------------------- 입구 상태

## 입구마다: 열림(막는 건물 없이 길이 뚫려 있음) / 막힘 / 공격받는 중 / 위험(벽 HP 낮음) / 뚫림(안쪽에 적)
func _update_entrance_status() -> void:
	var n := grid.spawns.size()
	var statuses: Array[int] = []
	statuses.resize(n)
	var now := Time.get_ticks_msec() / 1000.0
	for i in n:
		statuses[i] = EntranceStatus.OPEN if grid.path_is_open(i) else EntranceStatus.SECURE
	for t: Tower in grid.towers.values():
		var z := grid.zone(t.cell)
		if z < 0 or not t.blocks() or not t.is_alive():
			continue
		if now - t.last_hit_sec <= Balance.ATTACKED_WINDOW_SEC:
			var s := EntranceStatus.ATTACKED
			if t.hp <= t.max_hp * Balance.DANGER_HP_RATIO:
				s = EntranceStatus.DANGER
			statuses[z] = maxi(statuses[z], s)
	for node in get_tree().get_nodes_in_group("enemies"):
		var e := node as Enemy
		var c := grid.pos_to_cell(e.position)
		if e.is_targetable() and grid.is_inner(c):
			statuses[grid.zone(c)] = EntranceStatus.BREACHED
			if multiplayer.is_server() and GameState.phase == GameState.Phase.WAVE:
				_round_breached[grid.zone(c)] = true
				Playtest.entrance_breached(grid.zone(c))

	if _alert_cooldown.size() != n:
		_alert_cooldown.resize(n)
		_alert_cooldown.fill(-INF)
	for i in n:
		var prev: int = _status[i] if i < _status.size() else EntranceStatus.OPEN
		if statuses[i] > prev and statuses[i] >= EntranceStatus.DANGER and now - _alert_cooldown[i] >= Balance.ALERT_COOLDOWN_SEC:
			_alert_cooldown[i] = now
			var who := player_name(entrance_owner[i]) if i < entrance_owner.size() else ""
			var what := "뚫렸습니다!" if statuses[i] == EntranceStatus.BREACHED else "벽이 무너지기 직전!"
			GameState.announced.emit("%s 입구(%s) %s" % [grid.entrance_name(i), who, what])
	if statuses != _status:
		_status = statuses
		entrance_status_changed.emit(_status)
		_overlay.queue_redraw()


# ---------------------------------------------------------------- 헬퍼

func _my_units() -> Array[Unit]:
	var result: Array[Unit] = []
	for node in get_tree().get_nodes_in_group("units"):
		var u := node as Unit
		if u and u.is_mine() and not u.is_drone():
			result.append(u)
	return result


func _alive_selection() -> Array[Unit]:
	var alive: Array[Unit] = []
	for u in selected_units:
		if is_instance_valid(u):
			alive.append(u)
	selected_units = alive
	return alive


## 건설할 수 없는 칸: 적과 일꾼이 서 있는 칸
func _occupied_cells() -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	for group in ["enemies", "units"]:
		for node in get_tree().get_nodes_in_group(group):
			cells.append(grid.pos_to_cell((node as Node2D).position))
	return cells


## 여러 유닛이 같은 곳에 겹치지 않도록 목적지 주변에 격자로 퍼뜨린다.
func _formation_offset(index: int, count: int) -> Vector2:
	var cols := ceili(sqrt(count))
	var rows := ceili(float(count) / cols)
	var col := index % cols
	var row := index / cols
	return Vector2(col - (cols - 1) * 0.5, row - (rows - 1) * 0.5) * FORMATION_SPACING


## 서버 전용
func _spawn_worker(peer: int, pos: Vector2, kind: String = "worker") -> void:
	var unit := unit_scene.instantiate() as Unit
	_unit_serial += 1
	unit.name = "Unit%d" % _unit_serial
	unit.setup(grid, peer, pos, kind)
	_units.add_child(unit)
	grid.grid_changed.connect(unit.repath)


# ---------------------------------------------------------------- 카드·이벤트 (서버 전용)

func _on_card_gained(peer: int, card_id: String) -> void:
	for t: Tower in grid.towers.values():
		t.refresh_stats()
	if card_id == "drone":
		_spawn_worker(peer, grid.core_center() + Vector2(0, -30), "drone")


## 웨이브를 다 막았을 때: "함께 버티기" 보상 정산
func on_wave_cleared() -> void:
	for peer in Net.players:
		if not Upgrades.flag(peer, "together"):
			continue
		var held := true
		for i in entrance_owner.size():
			if entrance_owner[i] == peer and _round_breached.has(i):
				held = false
		if held:
			GameState.add_gold_all(Balance.TOGETHER_GOLD)
			GameState.announce("함께 버티기! %s의 입구가 버텨서 전원 골드 +%d" % [player_name(peer), Balance.TOGETHER_GOLD])
	_round_breached.clear()


## 7라운드 이벤트: 랜덤 입구 1곳의 옆 바위가 무너져 폭이 1칸 넓어진다.
func collapse_random_entrance() -> void:
	var order := range(grid.spawns.size())
	order.shuffle()
	for i in order:
		var cell := grid.collapse_candidate(i)
		if cell != BuildGrid.NO_CELL:
			_apply_collapse.rpc(cell, i)
			GameState.announce("%s 입구 붕괴! 폭이 넓어졌습니다 (%s 담당)" % [grid.entrance_name(i), player_name(entrance_owner[i])])
			return


## 지원 포격: 적이 가장 많이 모인 곳에 범위 피해
func _fire_barrage(peer: int) -> void:
	var best: Enemy = null
	var best_n := 0
	var enemies := get_tree().get_nodes_in_group("enemies")
	for a in enemies:
		var ea := a as Enemy
		if not ea.is_targetable():
			continue
		var n := 0
		for b in enemies:
			if (b as Enemy).is_targetable() and ea.position.distance_to(b.position) <= Balance.BARRAGE_RADIUS:
				n += 1
		if n > best_n:
			best_n = n
			best = ea
	if best == null:
		return
	var center := best.position
	for b in enemies:
		var e := b as Enemy
		if e.is_targetable() and e.position.distance_to(center) <= Balance.BARRAGE_RADIUS:
			e.take_damage(Balance.BARRAGE_DAMAGE)
	show_blast(center, Balance.BARRAGE_RADIUS)


func _server_tick(delta: float) -> void:
	if GameState.phase != GameState.Phase.WAVE:
		return
	for peer in Net.players:
		if not Upgrades.flag(peer, "barrage"):
			continue
		_barrage_timers[peer] = _barrage_timers.get(peer, Balance.BARRAGE_EVERY) - delta
		if _barrage_timers[peer] <= 0.0:
			_barrage_timers[peer] = Balance.BARRAGE_EVERY
			_fire_barrage(peer)


## 서버가 호출: 모든 화면에 폭발 원을 잠깐 그린다.
func show_blast(pos: Vector2, radius: float) -> void:
	_blast_fx.rpc(pos, radius)


@rpc("authority", "call_local", "unreliable")
func _blast_fx(pos: Vector2, radius: float) -> void:
	_blasts.append({"pos": pos, "radius": radius, "time": 0.4})


@rpc("authority", "call_local", "reliable")
func _apply_collapse(cell: Vector2i, index: int) -> void:
	grid.open_cell(cell, index)


# ---------------------------------------------------------------- RPC (클라이언트 → 서버)

func _sender() -> int:
	var peer := multiplayer.get_remote_sender_id()
	return peer if peer != 0 else 1


## 건설 요청. 서버가 칸·골드를 검증한다. (입구를 완전히 막는 것도 허용)
@rpc("any_peer", "call_local", "reliable")
func request_build(cell: Vector2i, type_id: String) -> void:
	if not multiplayer.is_server() or not GameState.running:
		return
	if not Balance.TOWERS.has(type_id):
		return
	var peer := _sender()
	if can_mount(cell, type_id, peer):
		var mount_cost := build_cost(cell, type_id, peer)
		if GameState.try_spend(peer, mount_cost):
			Playtest.built(peer, type_id, mount_cost, zone_owner(cell), true)
			(grid.towers[cell] as Tower).mount_turret.rpc()
		return
	if not grid.can_build(cell, _occupied_cells()):
		return
	var cost := build_cost(cell, type_id, peer)
	if not GameState.try_spend(peer, cost):
		return
	Playtest.built(peer, type_id, cost, zone_owner(cell), false)
	_tower_serial += 1
	_apply_build.rpc(_tower_serial, cell, type_id, peer)


## 일꾼 명령. 보낸 사람이 소유한 일꾼에만 적용한다.
## MOVE 목표가 건물 칸이면 그 건물 수리 명령이 된다.
@rpc("any_peer", "call_local", "reliable")
func request_command(unit_names: PackedStringArray, order: int, target: Vector2) -> void:
	if not multiplayer.is_server() or not GameState.running:
		return
	var peer := _sender()
	var units: Array[Unit] = []
	for unit_name in unit_names:
		var u := _units.get_node_or_null(NodePath(unit_name)) as Unit
		if u and u.owner_peer == peer:
			units.append(u)
	var tower: Tower = grid.towers.get(grid.pos_to_cell(target))
	for i in units.size():
		match order:
			Unit.Order.IDLE:
				units[i].command_stop()
			Unit.Order.MOVE:
				if tower and tower.max_hp > 0.0:
					units[i].command_repair(tower)
				else:
					units[i].command_move(target + _formation_offset(i, units.size()))


# ---------------------------------------------------------------- RPC (서버 → 전원)

@rpc("authority", "call_local", "reliable")
func _apply_build(serial: int, cell: Vector2i, type_id: String, peer: int) -> void:
	var tower := Tower.new()
	tower.name = "T%d" % serial   # 같은 칸에 다시 지어도 이름이 겹치지 않게
	tower.setup(grid, type_id, peer, cell)
	_towers.add_child(tower)
	grid.place_tower(cell, tower)
