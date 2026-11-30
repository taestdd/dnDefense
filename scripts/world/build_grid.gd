class_name BuildGrid
extends Node2D
## 맵 그리드: 지형 로드, 경로 탐색, 건설 가능 판정, 바닥 표시(구역색·격자선·경로·미리보기) 그리기.
## 바닥·바위·코어 자체는 WorldView3D 가 3D로 그린다.
## 모든 피어가 같은 데이터를 갖고 각자 계산한다. 건설·파괴 확정은 서버만 한다.
##
## 경로 탐색은 두 벌이다.
##   적:   막는 건물을 "아주 비싼 칸"으로 본다 → 막혀 있으면 가장 싼 벽을 뚫고 지나간다.
##   유닛: 막는 건물을 "못 가는 칸"으로 본다 → 벽을 돌아가고, 벽 옆에 서서 수리한다.

signal grid_changed

const CELL := Balance.CELL_SIZE
const NO_CELL := Vector2i(-1, -1)

const COLOR_LINE := Color(1, 1, 1, 0.04)
const COLOR_SPAWN := Color(0.85, 0.3, 0.3, 0.55)
const COLOR_PATH := Color(1.0, 0.85, 0.3, 0.25)
const COLOR_OK := Color(0.3, 1.0, 0.4, 0.35)
const COLOR_BAD := Color(1.0, 0.25, 0.25, 0.35)

var size := Vector2i.ZERO
var spawns: Array[Vector2i] = []      # 입구 번호 = 이 배열의 순서
var core_cells: Array[Vector2i] = []
var goal := NO_CELL                   # 적 경로 탐색의 목표 (코어 칸 중 하나)
var towers: Dictionary = {}           # Vector2i -> Tower
var ladders: Dictionary = {}          # 벽 칸 Vector2i -> Ladder (세우는 중 포함)
## 구역: 칸 -> 입구 번호. 통로 + 입구 칸 + 안쪽 공간 중 그 입구에 가까운 쪽이 한 구역이다.
var zone_of: Dictionary = {}
var inner_cells: Dictionary = {}      # 링 안쪽(코어 구역) 칸
var zone_colors: Array[Color] = []    # 입구별 담당자 색 (game.gd 가 설정)

var _enemy_astar := AStarGrid2D.new()
var _unit_astar := AStarGrid2D.new()
var _rocks: Dictionary = {}
var _entrance_cells: Dictionary = {}
var _preview_paths: Array[PackedVector2Array] = []
var _hover_cell := NO_CELL
var _hover_ok := false
var _hover_range := 0.0
var _rock_body: StaticBody2D   # 몸 충돌: 바닥에 닿은 바위 칸마다 사각형 하나


func _ready() -> void:
	_load_map(Balance.MAP)


func _load_map(rows: Array) -> void:
	size = Vector2i((rows[0] as String).length(), rows.size())
	for astar in [_enemy_astar, _unit_astar]:
		astar.region = Rect2i(Vector2i.ZERO, size)
		astar.cell_size = Vector2(CELL, CELL)
		astar.offset = Vector2(CELL, CELL) * 0.5   # 경로 좌표 = 칸 중앙
		# 대각선 이동 금지: 대각선 틈으로 빠져나가면 입구 막기가 성립하지 않는다.
		astar.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_NEVER
		astar.update()

	for y in size.y:
		var row: String = rows[y]
		assert(row.length() == size.x, "MAP %d행의 길이가 다릅니다" % y)
		for x in size.x:
			var cell := Vector2i(x, y)
			match row[x]:
				"#":
					_rocks[cell] = true
					_enemy_astar.set_point_solid(cell, true)
					_unit_astar.set_point_solid(cell, true)
				"S":
					spawns.append(cell)
				"C":
					core_cells.append(cell)
				"E":
					_entrance_cells[cell] = true
	assert(not spawns.is_empty() and not core_cells.is_empty(), "MAP에 S(스폰)와 C(코어)가 필요합니다")
	goal = core_cells[0]
	_rebuild_rock_body()
	_compute_zones()
	_refresh_preview()


## 바닥에 닿은 바위만 충돌체로 만든다 (안쪽 바위는 닿을 일이 없다)
func _rebuild_rock_body() -> void:
	if _rock_body:
		_rock_body.queue_free()
	_rock_body = StaticBody2D.new()
	_rock_body.name = "RockBody"
	_rock_body.collision_layer = Balance.LAYER_TERRAIN
	_rock_body.collision_mask = 0
	var shape := RectangleShape2D.new()
	shape.size = Vector2(CELL, CELL)
	for cell in _rocks:
		if _touches_floor(cell):
			var cs := CollisionShape2D.new()
			cs.shape = shape
			cs.position = cell_to_pos(cell)
			_rock_body.add_child(cs)
	# 맵 바깥으로 밀려나가지 않게 테두리도 막는다
	for side in [Rect2(-CELL, -CELL, (size.x + 2) * CELL, CELL), Rect2(-CELL, size.y * CELL, (size.x + 2) * CELL, CELL),
			Rect2(-CELL, 0, CELL, size.y * CELL), Rect2(size.x * CELL, 0, CELL, size.y * CELL)]:
		var edge := RectangleShape2D.new()
		edge.size = side.size
		var cs := CollisionShape2D.new()
		cs.shape = edge
		cs.position = side.get_center()
		_rock_body.add_child(cs)
	add_child(_rock_body)


func _touches_floor(cell: Vector2i) -> bool:
	for dx in [-1, 0, 1]:
		for dy in [-1, 0, 1]:
			var n: Vector2i = cell + Vector2i(dx, dy)
			if _enemy_astar.is_in_boundsv(n) and not _rocks.has(n):
				return true
	return false


## 1) 스폰마다 통로를 채운다 (입구 칸에서 멈춤) → 통로 + 입구 칸이 그 입구 구역
## 2) 남은 바닥(링 안쪽)은 가장 가까운 입구 칸의 구역으로 나눈다
func _compute_zones() -> void:
	var dirs := [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]
	for i in spawns.size():
		var queue: Array[Vector2i] = [spawns[i]]
		zone_of[spawns[i]] = i
		while not queue.is_empty():
			var c: Vector2i = queue.pop_front()
			if _entrance_cells.has(c):
				continue
			for d in dirs:
				var n: Vector2i = c + d
				if _is_floor(n) and not zone_of.has(n):
					zone_of[n] = i
					queue.append(n)
	# 링 안쪽: 입구 칸들에서 동시에 퍼져 나가며 먼저 닿은 구역으로
	var frontier: Array[Vector2i] = []
	for c in _entrance_cells:
		if zone_of.has(c):
			frontier.append(c)
	while not frontier.is_empty():
		var c: Vector2i = frontier.pop_front()
		for d in dirs:
			var n: Vector2i = c + d
			if _is_floor(n) and not zone_of.has(n) and not is_core(n):
				zone_of[n] = zone_of[c]
				inner_cells[n] = true
				frontier.append(n)


func _is_floor(cell: Vector2i) -> bool:
	return _enemy_astar.is_in_boundsv(cell) and not _rocks.has(cell)


func is_rock(cell: Vector2i) -> bool:
	return _rocks.has(cell)


func rock_cells() -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	cells.assign(_rocks.keys())
	return cells


func is_inner(cell: Vector2i) -> bool:
	return inner_cells.has(cell)


## 그 칸이 속한 입구 번호 (-1 = 구역 없음: 바위, 코어)
func zone(cell: Vector2i) -> int:
	return zone_of.get(cell, -1)


# ---------------------------------------------------------------- 좌표

func cell_to_pos(cell: Vector2i) -> Vector2:
	return Vector2(cell) * CELL + Vector2(CELL, CELL) * 0.5


func pos_to_cell(pos: Vector2) -> Vector2i:
	return Vector2i((pos / CELL).floor())


func core_center() -> Vector2:
	var sum := Vector2.ZERO
	for c in core_cells:
		sum += cell_to_pos(c)
	return sum / core_cells.size()


func is_core(cell: Vector2i) -> bool:
	return core_cells.has(cell)


## 입구 방향 이름 (스폰 위치로 판단)
func entrance_name(index: int) -> String:
	var d := cell_to_pos(spawns[index]) - core_center()
	if absf(d.x) > absf(d.y):
		return "동" if d.x > 0 else "서"
	return "남" if d.y > 0 else "북"


## 시계 방향으로 다음 입구 번호 (보스의 옆 입구 이동에 사용)
func next_entrance(index: int) -> int:
	var order := range(spawns.size())
	var c := core_center()
	order.sort_custom(func(a: int, b: int) -> bool:
		return (cell_to_pos(spawns[a]) - c).angle() < (cell_to_pos(spawns[b]) - c).angle())
	return order[(order.find(index) + 1) % order.size()]


func prev_entrance(index: int) -> int:
	for i in spawns.size():
		if next_entrance(i) == index:
			return i
	return index


# ---------------------------------------------------------------- 건물

## 적의 길을 막는 건물 (벽, 포탑). 함정은 해당 없음.
func blocker_at(cell: Vector2i) -> Tower:
	var t: Tower = towers.get(cell)
	return t if t and t.blocks() else null


func trap_at(cell: Vector2i) -> Tower:
	var t: Tower = towers.get(cell)
	return t if t and not t.blocks() else null


func is_buildable(cell: Vector2i) -> bool:
	return (_enemy_astar.is_in_boundsv(cell) and not _rocks.has(cell) and not towers.has(cell)
		and not is_core(cell) and not spawns.has(cell))


## 입구를 완전히 막는 것도 허용한다. 막을 수 없는 건 유닛·적이 서 있는 칸뿐이다.
func can_build(cell: Vector2i, occupied: Array[Vector2i]) -> bool:
	return is_buildable(cell) and not occupied.has(cell)


func place_tower(cell: Vector2i, tower: Tower) -> void:
	towers[cell] = tower
	if tower.blocks():
		_enemy_astar.set_point_weight_scale(cell, Balance.BUILDING_PATH_WEIGHT)
		_unit_astar.set_point_solid(cell, true)
	_changed()


# ---------------------------------------------------------------- 사다리

## 사다리를 내려올 수 있는 칸: 바닥이고 길을 막는 건물이 없다
func is_open_floor(cell: Vector2i) -> bool:
	return _is_floor(cell) and blocker_at(cell) == null


## 이 벽에 다 세운 사다리가 걸려 있나 (세우는 중이면 false)
func has_ladder(cell: Vector2i) -> bool:
	var l: Ladder = ladders.get(cell)
	return l != null and l.installed and not l.gone


## 사다리가 걸리면 그 벽 칸은 적에게 "느리지만 지나갈 수 있는 칸"이 된다
func set_ladder_installed(cell: Vector2i, on: bool) -> void:
	if blocker_at(cell):
		_enemy_astar.set_point_weight_scale(cell, Balance.LADDER["path_weight"] if on else Balance.BUILDING_PATH_WEIGHT)
	_changed()


func clear_ladder(cell: Vector2i) -> void:
	var was_installed: bool = ladders.has(cell) and (ladders[cell] as Ladder).installed
	ladders.erase(cell)
	if was_installed:
		set_ladder_installed(cell, false)


func remove_tower(cell: Vector2i) -> void:
	if not towers.has(cell):
		return
	towers.erase(cell)
	_enemy_astar.set_point_weight_scale(cell, 1.0)
	_unit_astar.set_point_solid(cell, false)
	_changed()


func _changed() -> void:
	_refresh_preview()
	grid_changed.emit()


# ---------------------------------------------------------------- 입구 붕괴 (7라운드 이벤트)

## 그 입구의 입구 칸 옆 바위 중, 통로와 안쪽을 잇는 칸 하나 (없으면 NO_CELL)
func collapse_candidate(index: int) -> Vector2i:
	var dirs := [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]
	for c in _entrance_cells:
		if zone(c) != index:
			continue
		for d in dirs:
			var n: Vector2i = c + d
			if not _rocks.has(n):
				continue
			var perp := Vector2i(d.y, d.x)
			if _is_floor(n + perp) and _is_floor(n - perp):
				return n
	return NO_CELL


## 바위를 입구 칸으로 바꾼다 (모든 피어에서 같은 칸으로 호출)
func open_cell(cell: Vector2i, index: int) -> void:
	_rocks.erase(cell)
	_entrance_cells[cell] = true
	zone_of[cell] = index
	_enemy_astar.set_point_solid(cell, false)
	_unit_astar.set_point_solid(cell, false)
	_rebuild_rock_body()
	_changed()


# ---------------------------------------------------------------- 경로

## 적 경로: 현재 위치에서 코어까지 (벽은 비싼 칸으로 통과)
func enemy_path(pos: Vector2) -> PackedVector2Array:
	var start := pos_to_cell(pos)
	if not _enemy_astar.is_in_boundsv(start) or _enemy_astar.is_point_solid(start):
		return PackedVector2Array()
	return _enemy_astar.get_point_path(start, goal)


## 유닛 경로. 목적지가 막힌 칸(건물 등)이면 가장 가까운 도달 가능한 칸까지 간다.
## 마지막 점은 클릭한 정확한 위치로 맞춘다 (칸 중앙으로 몰리지 않게).
func unit_path(from_pos: Vector2, to_pos: Vector2) -> PackedVector2Array:
	var start := pos_to_cell(from_pos)
	var end := pos_to_cell(to_pos).clamp(Vector2i.ZERO, size - Vector2i.ONE)
	if not _unit_astar.is_in_boundsv(start) or _unit_astar.is_point_solid(start):
		return PackedVector2Array()
	var path := _unit_astar.get_point_path(start, end, true)
	if path.is_empty():
		return path
	path[0] = from_pos   # 현재 칸 중앙으로 되돌아가지 않게
	if not _unit_astar.is_point_solid(end) and pos_to_cell(path[path.size() - 1]) == end:
		path[path.size() - 1] = to_pos
	return path


# ---------------------------------------------------------------- 그리기

func set_zone_colors(colors: Array[Color]) -> void:
	zone_colors = colors
	queue_redraw()


## 건설 미리보기: 조준 중인 칸과 지을 수 있는지 (3D 반투명 미리보기용)
func hover_cell() -> Vector2i:
	return _hover_cell


func hover_ok() -> bool:
	return _hover_ok


func set_hover(cell: Vector2i, ok: bool, range_px: float) -> void:
	if cell == _hover_cell and ok == _hover_ok and is_equal_approx(range_px, _hover_range):
		return
	_hover_cell = cell
	_hover_ok = ok
	_hover_range = range_px
	queue_redraw()


## 스폰에서 코어까지 막는 건물 없이 갈 수 있는지 (예상 경로가 건물을 지나지 않음)
func path_is_open(index: int) -> bool:
	if index >= _preview_paths.size():
		return true
	for p in _preview_paths[index]:
		if blocker_at(pos_to_cell(p)):
			return false
	return true


func _refresh_preview() -> void:
	_preview_paths.clear()
	for s in spawns:
		_preview_paths.append(_enemy_astar.get_point_path(s, goal))
	queue_redraw()


func _draw() -> void:
	var cs := Vector2(CELL, CELL)
	if not zone_colors.is_empty():
		for cell in zone_of:
			var z: int = zone_of[cell]
			if z < zone_colors.size():
				draw_rect(Rect2(Vector2(cell) * CELL, cs), Color(zone_colors[z], 0.07))
		for cell in _entrance_cells:
			var z: int = zone_of.get(cell, 0)
			draw_rect(Rect2(Vector2(cell) * CELL, cs).grow(-1.0), Color(zone_colors[z], 0.35), false, 1.0)
	for x in size.x + 1:
		draw_line(Vector2(x * CELL, 0), Vector2(x * CELL, size.y * CELL), COLOR_LINE)
	for y in size.y + 1:
		draw_line(Vector2(0, y * CELL), Vector2(size.x * CELL, y * CELL), COLOR_LINE)
	for s in spawns:
		draw_rect(Rect2(Vector2(s) * CELL, cs), COLOR_SPAWN)

	# 적이 지나갈 예상 경로
	for path in _preview_paths:
		if path.size() > 1:
			draw_polyline(path, COLOR_PATH, 2.0)

	# 건설 미리보기
	if _enemy_astar.is_in_boundsv(_hover_cell):
		draw_rect(Rect2(Vector2(_hover_cell) * CELL, cs), COLOR_OK if _hover_ok else COLOR_BAD)
		if _hover_range > 0.0:
			draw_arc(cell_to_pos(_hover_cell), _hover_range, 0.0, TAU, 48, Color(1, 1, 1, 0.25), 1.5)
