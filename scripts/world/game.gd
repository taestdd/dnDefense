class_name GameWorld
extends Node2D
## 인게임 월드: 입력 → 서버에 요청 → 서버가 검증 → 모든 피어에 반영.
##
## 조작 (3인칭 — 이동·카메라는 WorldView3D 가 처리하고 나머지를 여기로 넘긴다)
##   WASD            내 일꾼 이동 (서버에 request_drive)
##   1, 2, 3         건설 모드 (벽·포탑·함정) → 좌클릭으로 조준한 칸에 건설 (Shift: 연속 건설)
##   좌클릭 / F      조준한 건물 수리 (움직이면 취소)
##   E               가까운 사다리 넘어뜨리기 / 통나무 들기·놓기
##   ESC / 우클릭    건설 취소
##   N               (방장) 준비 시간 건너뛰기
## 조준 위치는 화면 중앙 조준점이 바닥에 닿는 곳이며, 캐릭터에서 BUILD_REACH 안으로 제한된다.

signal selection_changed(type_id: String)   # 건설 모드 ("" = 선택 모드)
signal entrance_status_changed(statuses: Array[int])

## 입구 상태 (숫자가 클수록 심각)
enum EntranceStatus { OPEN, SECURE, ATTACKED, DANGER, BREACHED }

const FORMATION_SPACING := 20.0
const SHARED_ZONE_COLOR := Color(0.85, 0.85, 0.8)

@export var unit_scene: PackedScene

@onready var grid: BuildGrid = $Grid
@onready var _towers: Node2D = $Towers
@onready var _units: Node2D = $Units
@onready var _waves: WaveSpawner = $WaveSpawner

var build_type := ""
## 입구 번호 -> 담당 플레이어 peer id (모든 피어가 같은 규칙으로 계산)
var entrance_owner: Array[int] = []

var _last_hover := BuildGrid.NO_CELL
var _hover_timer := 0.0
var _unit_serial := 0
var _tower_serial := 0
var hover_cost := 0          # 건설 모드: 조준한 칸의 가격 (3D 화면 조준점 옆에 표시)
var hover_support := false   # 팀원 구역이라 +50%
var _status_timer := 0.0
var _status: Array[int] = []          # 입구별 상태 (EntranceStatus)
var _alert_cooldown: Array[float] = []
var _round_breached: Dictionary = {}   # 서버 전용: 이번 웨이브에 뚫린 입구
var _barrage_timers: Dictionary = {}   # 서버 전용: peer -> 남은 시간
var _blasts: Array = []                # 로컬: 폭발 이펙트
var _overlay := Node2D.new()   # 입구 라벨, 폭발 이펙트 (가장 위에 그림)
var _props := Node2D.new()     # 통나무·사다리 (모든 피어가 같은 이름으로 만든다)
var _ladder_serial := 0        # 서버 전용
## 조준 위치(월드 좌표)를 돌려주는 함수. 3D 화면(WorldView3D)이 카메라 레이로 계산해 넣어 준다.
var aim_pos_provider := Callable()


func _ready() -> void:
	_overlay.z_index = 10
	_overlay.draw.connect(_draw_overlay)
	add_child(_overlay)
	_props.name = "Props"
	add_child(_props)


func start() -> void:
	_assign_entrances()
	_spawn_logs()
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


## 통나무를 맵에 놓는다 (모든 피어에서 같은 이름·위치 → 위치는 서버가 복제)
func _spawn_logs() -> void:
	for i in Balance.LOG_SPAWNS.size():
		var spec: Array = Balance.LOG_SPAWNS[i]
		var prop := LogProp.new()
		prop.name = "Log%d" % (i + 1)
		prop.setup((spec[0] as Vector2) * Balance.CELL_SIZE, spec[1])
		_props.add_child(prop)
		if multiplayer.is_server():
			prop.slipped.connect(func(peer: int) -> void:
				GameState.announce("%s 통나무를 놓쳤다!" % Balance.josa(player_name(peer), "이", "가")))
			prop.broken.connect(func() -> void:
				GameState.announce("통나무가 부서졌다! 다음 준비 단계에 돌아옵니다"))


## 서버 전용: 준비 단계마다 통나무 HP를 채우고, 부서진 것은 처음 자리로 돌려놓는다.
func restore_logs() -> void:
	for prop in logs():
		prop.restore()


func ladders() -> Array[Ladder]:
	var result: Array[Ladder] = []
	for n in _props.get_children():
		if n is Ladder and not (n as Ladder).gone:
			result.append(n)
	return result


## 서버 전용: 사다리병이 foot 칸에서 wall 에 사다리를 세우기 시작한다. 이미 걸려 있으면 null.
func spawn_ladder(carrier: Enemy, foot: Vector2i, wall: Vector2i) -> Ladder:
	if grid.ladders.has(wall):
		return null
	_ladder_serial += 1
	_spawn_ladder.rpc(_ladder_serial, foot, wall)
	var ladder := _props.get_node_or_null("Ladder%d" % _ladder_serial) as Ladder
	if ladder:
		ladder.carrier = carrier
	return ladder


@rpc("authority", "call_local", "reliable")
func _spawn_ladder(serial: int, foot: Vector2i, wall: Vector2i) -> void:
	var ladder := Ladder.new()
	ladder.name = "Ladder%d" % serial
	ladder.setup(grid, foot, wall)
	_props.add_child(ladder)


## E 로 넘어뜨릴 사다리: 일꾼에서 사다리 발 또는 벽 중심까지 knock_reach 안 중 가장 가까운 것.
## 서버 판정과 화면 안내가 같은 함수를 쓴다.
func knockable_ladder(worker: Unit) -> Ladder:
	if worker == null or worker.stunned:
		return null
	var best: Ladder = null
	var best_d: float = Balance.LADDER["knock_reach"]
	for ladder in ladders():
		var d := ladder.distance_to_point(worker.position)
		if d <= best_d:
			best_d = d
			best = ladder
	return best


func logs() -> Array[LogProp]:
	var result: Array[LogProp] = []
	for n in _props.get_children():
		if n is LogProp:
			result.append(n)
	return result


## 입구를 참가자에게 번갈아 배정한다. 혼자면 모두 내 담당.
## 입구가 하나뿐이면 공동 구역: 모두의 구역이라 누가 지어도 지원 비용(+50%)이 없다.
func _assign_entrances() -> void:
	var peers := _sorted_peers()
	entrance_owner.clear()
	for i in grid.spawns.size():
		entrance_owner.append(peers[i % peers.size()])
	var colors: Array[Color] = []
	for peer in entrance_owner:
		colors.append(SHARED_ZONE_COLOR if is_shared_zone() else player_color(peer))
	grid.set_zone_colors(colors)


## 입구가 하나뿐이라 모두가 함께 지키는 공동 구역인지
func is_shared_zone() -> bool:
	return grid.spawns.size() == 1


## peer 가 i 번 입구의 담당인지 (공동 구역이면 모두 담당)
func owns_entrance(i: int, peer: int) -> bool:
	return is_shared_zone() or (i < entrance_owner.size() and entrance_owner[i] == peer)


## 입구 담당자 이름 (공동 구역이면 "공동")
func entrance_owner_name(i: int) -> String:
	if is_shared_zone():
		return "공동"
	return player_name(entrance_owner[i]) if i < entrance_owner.size() else ""


## 입구 라벨 색 (공동 구역이면 중립색)
func entrance_color(i: int) -> Color:
	if is_shared_zone() or i >= entrance_owner.size():
		return SHARED_ZONE_COLOR
	return player_color(entrance_owner[i])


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
	if z >= 0 and not owns_entrance(z, peer) and not Upgrades.flag(peer, "expedition"):
		cost *= Balance.SUPPORT_BUILD_COST_MULT
	return ceili(cost)


## 벽 위 포대: 내 벽 칸에 포탑을 지으면 그 벽이 포탑 역할도 한다
func can_mount(cell: Vector2i, type_id: String, peer: int) -> bool:
	var t: Tower = grid.towers.get(cell)
	return (type_id == "turret" and t != null and t.is_wall() and not t.mounted and t.owner_peer == peer
		and Upgrades.flag(peer, "wall_turret"))


## 그 칸 구역의 담당자 (구역 밖이면 -1, 공동 구역이면 0 — 플레이 로그에서 지원 건설로 세지 않는다)
func zone_owner(cell: Vector2i) -> int:
	var z := grid.zone(cell)
	if z < 0 or z >= entrance_owner.size():
		return -1
	return 0 if is_shared_zone() else entrance_owner[z]


func _sorted_peers() -> Array:
	var peers := Net.players.keys()
	peers.sort()
	return peers


func aim_pos() -> Vector2:
	return aim_pos_provider.call() if aim_pos_provider.is_valid() else get_local_mouse_position()


func aim_cell() -> Vector2i:
	return grid.pos_to_cell(aim_pos())


func _process(delta: float) -> void:
	if not GameState.running or build_type == "":
		grid.set_hover(BuildGrid.NO_CELL, false, 0.0)
		_last_hover = BuildGrid.NO_CELL
	else:
		# 적·유닛이 움직이면 건설 가능 여부가 바뀌므로 주기적으로 다시 계산
		_hover_timer -= delta
		var cell := aim_cell()
		if cell != _last_hover or _hover_timer <= 0.0:
			_last_hover = cell
			_hover_timer = 0.1
			var data: Dictionary = Balance.TOWERS[build_type]
			var cost := build_cost(cell, build_type, multiplayer.get_unique_id())
			var me := multiplayer.get_unique_id()
			var placeable := grid.can_build(cell, _occupied_cells()) or can_mount(cell, build_type, me)
			var ok: bool = placeable and GameState.my_gold() >= cost
			grid.set_hover(cell, ok, data["range"])
			hover_cost = cost
			hover_support = cost != int(data["cost"])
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

## 3D 화면이 넘겨주는 입력 (2D 월드는 SubViewport 안에 있어 직접 입력을 받지 않는다).
## 처리했으면 true.
func handle_input(event: InputEvent) -> bool:
	if not GameState.running:
		return false
	var mb := event as InputEventMouseButton
	if mb and mb.pressed:
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if build_type != "":
				request_build.rpc_id(1, aim_cell(), build_type)
				if not mb.shift_pressed:
					_set_build_type("")
			else:
				_repair_aimed()
			return true
		if mb.button_index == MOUSE_BUTTON_RIGHT:
			_set_build_type("")
			return true
		return false
	var key := event as InputEventKey
	if key and key.pressed and not key.echo:
		return _handle_key(key)
	return false


func _handle_key(key: InputEventKey) -> bool:
	match key.keycode:
		KEY_ESCAPE:
			if build_type == "":
				return false   # 건설 중이 아니면 3D 화면이 마우스 풀기에 쓴다
			_set_build_type("")
			return true
		KEY_F:
			_repair_aimed()
			return true
		KEY_E:
			request_grab.rpc_id(1)
			return true
		KEY_N:
			if multiplayer.is_server():
				_waves.skip_prep()
			return true
	for type_id in Balance.TOWERS:
		if Balance.TOWERS[type_id]["key"] == key.keycode:
			_set_build_type(type_id)
			return true
	return false


func _set_build_type(type_id: String) -> void:
	if build_type == type_id:
		return
	build_type = type_id
	_hover_timer = 0.0
	selection_changed.emit(build_type)


## 조준한 칸에 수리할 수 있는 건물이 있으면 내 일꾼에게 수리 명령
func _repair_aimed() -> void:
	var me := my_worker()
	var tower: Tower = grid.towers.get(aim_cell())
	if me and tower and tower.max_hp > 0.0:
		request_command.rpc_id(1, PackedStringArray([me.name]), Unit.Order.MOVE, tower.position)


## 내가 조종하는 일꾼 (아직 스폰 전이면 null)
func my_worker() -> Unit:
	var mine := _my_units()
	return mine[0] if not mine.is_empty() else null


func _worker_of(peer: int) -> Unit:
	for node in get_tree().get_nodes_in_group("units"):
		var u := node as Unit
		if u and u.owner_peer == peer and not u.is_drone():
			return u
	return null


func _draw_overlay() -> void:
	# 입구 라벨: 방향 + 담당자 색
	var font := ThemeDB.fallback_font
	for i in mini(grid.spawns.size(), entrance_owner.size()):
		var p := grid.cell_to_pos(grid.spawns[i])
		var label := "%s 입구" % grid.entrance_name(i)
		if i < _status.size() and _status[i] >= EntranceStatus.DANGER:
			label += " ⚠" if Time.get_ticks_msec() % 600 < 300 else ""
		var offset := Vector2(-20, -14) if p.y > grid.core_center().y or absf(p.x - grid.core_center().x) > 100.0 else Vector2(-20, 30)
		_overlay.draw_string(font, p + offset, label, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, entrance_color(i))
	for b in _blasts:
		var a: float = b["time"] / 0.4
		_overlay.draw_circle(b["pos"], b["radius"], Color(1.0, 0.6, 0.2, 0.35 * a))
		_overlay.draw_arc(b["pos"], b["radius"], 0.0, TAU, 32, Color(1.0, 0.8, 0.3, a), 2.0)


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
			var who := entrance_owner_name(i)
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


## 건설할 수 없는 칸: 적과 일꾼이 서 있는 칸
func _occupied_cells() -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	for group in ["enemies", "units"]:
		for node in get_tree().get_nodes_in_group(group):
			cells.append(grid.pos_to_cell((node as Node2D).position))
	for prop in logs():
		cells.append_array(prop.covered_cells(grid))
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
			if owns_entrance(i, peer) and _round_breached.has(i):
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
			GameState.announce("%s 입구 붕괴! 폭이 넓어졌습니다 (%s 담당)" % [grid.entrance_name(i), entrance_owner_name(i)])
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
	var worker := _worker_of(peer)
	# 3인칭: 캐릭터 가까이에만 지을 수 있다 (조준은 칸 단위라 반 칸 + 지연 여유를 둔다)
	if worker == null or worker.stunned or worker.position.distance_to(grid.cell_to_pos(cell)) > Balance.BUILD_REACH + Balance.CELL_SIZE:
		return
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


## 조종 입력 (매 물리 프레임). 보낸 사람의 일꾼만 움직인다.
@rpc("any_peer", "call_local", "unreliable_ordered")
func request_drive(dir: Vector2, face: float) -> void:
	if not multiplayer.is_server() or not GameState.running:
		return
	var worker := _worker_of(_sender())
	if worker:
		worker.drive(dir, face)


## 통나무 들기/놓기. 들고 있으면 놓고, 아니면 가장 가까운 (아무도 안 든) 통나무를 든다.
@rpc("any_peer", "call_local", "reliable")
func request_grab() -> void:
	if not multiplayer.is_server() or not GameState.running:
		return
	var worker := _worker_of(_sender())
	if worker == null or worker.stunned:
		return
	if worker.carrying:
		worker.carrying.release()
		return
	var ladder := knockable_ladder(worker)
	if ladder:
		ladder.fall("%s 사다리를 넘어뜨렸다!" % Balance.josa(player_name(worker.owner_peer), "이", "가"))
		return
	var best := grabbable_log(worker)
	if best:
		best.grab(worker)


## E 를 누르면 들 통나무: 아무도 안 든 것 중 가장 가까운 것 (grab_dist 안).
## 서버 판정과 화면 표시(강조·안내 문구)가 같은 함수를 쓴다.
func grabbable_log(worker: Unit) -> LogProp:
	if worker == null or worker.stunned:
		return null
	var best: LogProp = null
	var best_d: float = Balance.LOG["grab_dist"]
	for prop in logs():
		var d := prop.distance_to_point(worker.position)
		if not prop.is_held() and not prop.is_broken() and d <= best_d:
			best_d = d
			best = prop
	return best


## 이 플레이어가 들고 있는 통나무 (모든 피어에서 복제된 held_by 로 판단)
func log_held_by(peer: int) -> LogProp:
	for prop in logs():
		if prop.held_by == peer:
			return prop
	return null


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
		if u and u.owner_peer == peer and not u.stunned:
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
