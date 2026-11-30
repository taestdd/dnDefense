class_name WaveSpawner
extends Node
## 서버 전용 한 판 진행:
##   클래스 선택 → [준비 → 웨이브(4개 입구 동시) → 보상(카드 3택 1)] × 8 → 승리
##   5라운드 보상 때 팀 투표, 7라운드 준비 때 랜덤 입구 붕괴, 라운드마다 어픽스
## 서버가 Enemies 노드에 추가한 적은 MultiplayerSpawner 가 클라이언트에 자동 생성한다.
##
## 인원 보정: 기획서의 적 수는 입구 1개·4인 기준이다.
##   일반 적: 입구마다 ceil(수 × 인원 / 4) 마리 (혼자면 1/4)
##   특수 적(미니보스·보스): 수는 그대로, HP만 같은 비율 (SPECIAL_HP_SCALES_WITH_PLAYERS)

enum State { IDLE, CLASS_PICK, PREP, SPAWNING, FIGHTING, REWARD }

@export var enemy_scene: PackedScene

@onready var _grid: BuildGrid = $"../Grid"
@onready var _enemies: Node = $"../Enemies"
@onready var _world: GameWorld = $".."

var _state := State.IDLE
var _timer := 0.0
var _interval := 1.0
var _queues: Array = []           # 입구별 남은 적 종류 목록
var _special_type := ""
var _special_entrances: Array[int] = []
var _serial := 0
var _pending_mult := 1.0          # 투표 결과: 다음 라운드 적 수 배율
var _extra_picks_round := -1      # 투표 결과: 이 라운드 보상에서 카드 추가 선택


func begin_game() -> void:
	Upgrades.reset()
	for peer in Net.players:
		Upgrades.offer_classes(peer)
	_state = State.CLASS_PICK
	_timer = Balance.CLASS_PICK_SEC


## 준비 단계를 건너뛰고 바로 웨이브 시작 (방장 전용 단축키)
func skip_prep() -> void:
	if _state == State.PREP:
		_timer = 0.0


func _physics_process(delta: float) -> void:
	if not multiplayer.is_server() or not GameState.running:
		return
	_timer -= delta
	match _state:
		State.CLASS_PICK:
			if _timer <= 0.0 or not Upgrades.has_pending_offers():
				Upgrades.auto_pick_all()
				begin_prep()
		State.PREP:
			if _timer <= 0.0:
				_start_wave()
		State.SPAWNING:
			if _timer <= 0.0:
				_timer = _interval
				_spawn_tick()
		State.FIGHTING:
			if _enemies.get_child_count() == 0:
				Playtest.wave_cleared()
				_world.on_wave_cleared()
				if GameState.current_round >= GameState.total_rounds():
					_state = State.IDLE
					GameState.end_game(true)
				else:
					_begin_reward()
		State.REWARD:
			var votes_done := not GameState.vote_open or GameState.vote_done()
			if _timer <= 0.0 or (not Upgrades.has_pending_offers() and votes_done):
				_finish_reward()


# ---------------------------------------------------------------- 준비

func begin_prep() -> void:
	_state = State.PREP
	_timer = Balance.PREP_SEC
	var next_round := GameState.current_round + 1
	var data := _round_data(next_round)
	GameState.enemy_mult = _pending_mult
	_pending_mult = 1.0
	Upgrades.new_round()
	_world.restore_logs()

	var special: Dictionary = data.get("special", {})
	_special_type = ""
	if not special.is_empty():
		_special_type = special["type"]
		if _special_type == "boss":
			_special_type = Balance.BOSS_POOL.pick_random()
	_special_entrances = _pick_special_entrances(special)
	var affixes := _roll_affixes(int(data.get("affixes", 0)))

	GameState.begin_prep(_timer, _make_preview(data, affixes), affixes)
	Playtest.round_started(next_round, affixes, _special_type, _special_entrances, GameState.enemy_mult)
	if _special_type != "":
		GameState.announce("%d라운드: %s 출현 — %s" % [next_round, Balance.ENEMIES[_special_type]["name"], _entrance_names(_special_entrances)])
	if next_round == Balance.COLLAPSE_ROUND:
		_world.collapse_random_entrance()


func _roll_affixes(count: int) -> Array:
	var ids: Array = Balance.AFFIXES.keys()
	ids.shuffle()
	return ids.slice(0, count)


# ---------------------------------------------------------------- 웨이브

func _round_data(round_num: int) -> Dictionary:
	return Balance.ROUNDS[clampi(round_num, 1, Balance.ROUNDS.size()) - 1]


func player_ratio() -> float:
	return float(maxi(1, Net.players.size())) / Balance.MAX_PLAYERS


func _scaled_count(count: int, affixes: Array) -> int:
	var mult := GameState.enemy_mult
	if affixes.has("swarm"):
		mult *= Balance.AFFIXES["swarm"]["count"]
	return ceili(count * player_ratio() * mult)


func _pick_special_entrances(special: Dictionary) -> Array[int]:
	var picked: Array[int] = []
	if special.is_empty():
		return picked
	var all := range(_grid.spawns.size())
	all.shuffle()
	for i in mini(special["entrances"], all.size()):
		picked.append(all[i])
	return picked


func _entrance_names(indices: Array[int]) -> String:
	var names: PackedStringArray = []
	for i in indices:
		names.append(_grid.entrance_name(i) + " 입구")
	return ", ".join(names)


## 준비 단계 HUD에 띄울 다음 웨이브 구성
func _make_preview(data: Dictionary, affixes: Array) -> String:
	var parts: PackedStringArray = []
	for type_id in data["enemies"]:
		parts.append("%s %d" % [Balance.ENEMIES[type_id]["name"], _scaled_count(data["enemies"][type_id], affixes)])
	var text := "입구마다 " + " · ".join(parts)
	if _special_type != "":
		text += "  +  %s (%s)" % [Balance.ENEMIES[_special_type]["name"], _entrance_names(_special_entrances)]
	if GameState.enemy_mult != 1.0:
		text += "  [투표: 적 ×%.1f]" % GameState.enemy_mult
	for id in affixes:
		var a: Dictionary = Balance.AFFIXES[id]
		text += "\n어픽스 %s: %s  → 대응: %s" % [a["name"], a["desc"], a["tip"]]
	return text


func _start_wave() -> void:
	var data := _round_data(GameState.current_round)
	_interval = data["interval"]
	_queues = []
	for i in _grid.spawns.size():
		var queue: Array[String] = []
		for type_id in data["enemies"]:
			for n in _scaled_count(data["enemies"][type_id], GameState.affixes):
				queue.append(type_id)
		queue.shuffle()
		if _special_type != "" and _special_entrances.has(i):
			# pop_back 으로 꺼내므로 뒤에서 SPECIAL_SPAWN_AFTER 번째 자리에 넣는다
			queue.insert(maxi(0, queue.size() - Balance.SPECIAL_SPAWN_AFTER), _special_type)
		_queues.append(queue)
	GameState.begin_wave()
	Playtest.wave_started()
	_timer = 0.0
	_state = State.SPAWNING


## 입구마다 한 마리씩 동시에 내보낸다.
func _spawn_tick() -> void:
	var any_left := false
	for i in _queues.size():
		var queue: Array = _queues[i]
		if queue.is_empty():
			continue
		var type_id: String = queue.pop_back()
		spawn_enemy(type_id, i, _grid.cell_to_pos(_grid.spawns[i]))
		if Balance.ENEMIES[type_id].get("boss", false):
			GameState.announce("%s 등장! (%s 입구)" % [Balance.ENEMIES[type_id]["name"], _grid.entrance_name(i)])
		any_left = any_left or not queue.is_empty()
	if not any_left:
		_state = State.FIGHTING


## 적 생성 (웨이브, 분열, 소환에서 공용). hp_ratio: 기본 HP에 곱할 값
func spawn_enemy(type_id: String, entrance: int, pos: Vector2, hp_ratio: float = 1.0, is_child: bool = false) -> Enemy:
	var enemy := enemy_scene.instantiate() as Enemy
	_serial += 1
	enemy.name = "Enemy%d" % _serial   # 피어 간 노드 이름이 같아야 동기화된다
	var is_boss: bool = Balance.ENEMIES[type_id].get("boss", false)
	if is_boss and Balance.SPECIAL_HP_SCALES_WITH_PLAYERS:
		hp_ratio *= player_ratio()
	if not is_boss and not is_child and GameState.has_affix("swarm"):
		hp_ratio *= Balance.AFFIXES["swarm"]["hp"]
	enemy.setup(_grid, self, type_id, entrance, pos, hp_ratio, is_child)
	_enemies.add_child(enemy)
	return enemy


# ---------------------------------------------------------------- 보상과 투표

func _begin_reward() -> void:
	_state = State.REWARD
	_timer = Balance.REWARD_SEC
	var picks := 1
	if _extra_picks_round == GameState.current_round:
		picks += Balance.VOTE_EXTRA_PICKS
	GameState.begin_reward(_timer)
	for peer in Net.players:
		Upgrades.offer_cards(peer, GameState.current_round, picks)
	if GameState.current_round == Balance.VOTE_ROUND:
		GameState.open_vote("다음 라운드 적 %.1f배, 대신 카드 %d장 선택?" % [Balance.VOTE_ENEMY_MULT, 1 + Balance.VOTE_EXTRA_PICKS])


func _finish_reward() -> void:
	if GameState.vote_open:
		var passed := GameState.close_vote()
		if passed:
			_pending_mult = Balance.VOTE_ENEMY_MULT
			_extra_picks_round = GameState.current_round + 1
			GameState.announce("투표 통과! 다음 라운드 적 %.1f배, 보상 카드 %d장" % [Balance.VOTE_ENEMY_MULT, 1 + Balance.VOTE_EXTRA_PICKS])
		else:
			GameState.announce("투표 부결 — 그대로 진행합니다")
	Upgrades.auto_pick_all()
	begin_prep()
