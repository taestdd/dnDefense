extends Node
## 한 판의 진행 상태 (코어 HP, 라운드, 단계, 골드, 어픽스, 투표).
## 값을 바꾸는 건 서버(방장)뿐이고, 바뀔 때마다 broadcast()로 모든 피어에 복사한다.

signal changed
signal game_over(victory: bool)
signal announced(text: String)
signal vote_opened(question: String)
signal vote_closed

## 한 라운드: (처음 1회) 클래스 선택 → 준비 → 웨이브 → 보상(카드) → 다음 라운드 준비 ...
enum Phase { CLASS_PICK, PREP, WAVE, REWARD }

var running := false
var core_hp := 0
var current_round := 0      # 현재(또는 곧 시작할) 라운드, 1부터
var phase := Phase.CLASS_PICK
var phase_time := 0.0       # 현재 단계 남은 시간 (클라이언트도 로컬로 카운트다운)
var gold: Dictionary = {}   # peer_id -> int
var preview := ""           # 준비 단계에 보여줄 다음 웨이브 구성
var affixes: Array = []     # 이번(준비 중이면 다음) 웨이브의 어픽스 id
var enemy_mult := 1.0       # 투표 결과로 바뀌는 적 수 배율 (이번 라운드)

## 서버 전용: 투표
var _votes: Dictionary = {}   # peer -> bool
var vote_open := false


func _process(delta: float) -> void:
	if phase_time > 0.0:
		phase_time = maxf(0.0, phase_time - delta)


func my_gold() -> int:
	return gold.get(multiplayer.get_unique_id(), 0)


func total_rounds() -> int:
	return Balance.ROUNDS.size()


func has_affix(id: String) -> bool:
	return affixes.has(id)


func affix_value(key: String, default: float = 1.0) -> float:
	var v := default
	for id in affixes:
		if Balance.AFFIXES[id].has(key):
			v = float(Balance.AFFIXES[id][key])
	return v


# ---------------------------------------------------------------- 서버 전용

func start_new_game(peer_ids: Array) -> void:
	running = true
	core_hp = Balance.CORE_HP
	current_round = 0
	phase = Phase.CLASS_PICK
	phase_time = Balance.CLASS_PICK_SEC
	affixes = []
	enemy_mult = 1.0
	gold = {}
	for id in peer_ids:
		gold[id] = Balance.START_GOLD
	broadcast()


## 준비 단계 시작: 라운드 번호를 올리고 라운드 골드를 지급한다.
func begin_prep(seconds: float, p_preview: String, p_affixes: Array) -> void:
	current_round += 1
	phase = Phase.PREP
	phase_time = seconds
	preview = p_preview
	affixes = p_affixes
	for id in gold:
		gold[id] += Balance.ROUND_GOLD_BASE + current_round * Balance.ROUND_GOLD_PER_ROUND \
			+ int(Upgrades.mod(id, "round_gold"))
	broadcast()


func begin_wave() -> void:
	phase = Phase.WAVE
	phase_time = 0.0
	broadcast()


func begin_reward(seconds: float) -> void:
	phase = Phase.REWARD
	phase_time = seconds
	broadcast()


## 골드 전송 요청 (아무 피어나 호출 → 서버가 검증). 받는 쪽은 수수료를 뺀 금액을 받는다.
func send_gold(to_peer: int, amount: int) -> void:
	_request_transfer.rpc_id(1, to_peer, amount)


## 모든 화면 중앙에 큰 알림을 띄운다.
func announce(text: String) -> void:
	if multiplayer.is_server():
		_announce.rpc(text)


func try_spend(peer_id: int, amount: int) -> bool:
	if gold.get(peer_id, 0) < amount:
		return false
	gold[peer_id] -= amount
	broadcast()
	return true


func add_gold_all(amount: int) -> void:
	for id in gold:
		gold[id] += amount
	broadcast()


func damage_core(amount: int) -> void:
	if not running:
		return
	core_hp = maxi(0, core_hp - amount)
	broadcast()
	if core_hp == 0:
		end_game(false)


func end_game(victory: bool) -> void:
	if not running:
		return
	running = false
	Playtest.end_match("victory" if victory else "defeat")
	broadcast()
	_notify_game_over.rpc(victory)


func broadcast() -> void:
	if multiplayer.is_server():
		_sync.rpc(running, core_hp, current_round, phase, phase_time, gold, preview, affixes, enemy_mult)


# ---------------------------------------------------------------- 투표 (서버 전용)

func open_vote(question: String) -> void:
	_votes.clear()
	vote_open = true
	_open_vote.rpc(question)


func vote_done() -> bool:
	return _votes.size() >= Net.players.size()


## 투표를 닫고 결과를 반환한다. 안 낸 사람은 반대로 친다.
func close_vote() -> bool:
	vote_open = false
	var yes := 0
	for peer in _votes:
		if _votes[peer]:
			yes += 1
	var need := ceili(Net.players.size() * Balance.VOTE_PASS_RATIO)
	_close_vote.rpc()
	Playtest.vote_closed(yes, Net.players.size(), yes >= need)
	return yes >= need


func cast_vote(agree: bool) -> void:
	_request_vote.rpc_id(1, agree)


# ---------------------------------------------------------------- RPC

@rpc("authority", "call_local", "reliable")
func _sync(p_running: bool, p_core: int, p_round: int, p_phase: int, p_time: float, p_gold: Dictionary,
		p_preview: String, p_affixes: Array, p_mult: float) -> void:
	running = p_running
	core_hp = p_core
	current_round = p_round
	phase = p_phase as Phase
	phase_time = p_time
	gold = p_gold
	preview = p_preview
	affixes = p_affixes
	enemy_mult = p_mult
	changed.emit()


@rpc("any_peer", "call_local", "reliable")
func _request_transfer(to_peer: int, amount: int) -> void:
	if not multiplayer.is_server() or not running:
		return
	var from := multiplayer.get_remote_sender_id()
	if from == 0:
		from = 1
	if from == to_peer or not gold.has(to_peer) or amount <= 0 or gold.get(from, 0) < amount:
		return
	var fee := Balance.TRANSFER_FEE
	var bonus := 0.0
	if Upgrades.flag(from, "fee_free"):
		fee = 0.0
	if Upgrades.flag(from, "vault"):
		fee = 0.0
		bonus = Balance.VAULT_BONUS
	var received := floori(amount * (1.0 - fee + bonus))
	gold[from] -= amount
	gold[to_peer] += received
	Playtest.transfer(from, to_peer, amount, received)
	broadcast()
	var from_name: String = Net.players.get(from, {}).get("name", "?")
	_notify_transfer.rpc_id(to_peer, from_name, received)


@rpc("authority", "call_local", "reliable")
func _notify_transfer(from_name: String, received: int) -> void:
	announced.emit("%s님이 %dG를 보냈습니다" % [from_name, received])


@rpc("any_peer", "call_local", "reliable")
func _request_vote(agree: bool) -> void:
	if not multiplayer.is_server() or not vote_open:
		return
	var peer := multiplayer.get_remote_sender_id()
	_votes[peer if peer != 0 else 1] = agree


@rpc("authority", "call_local", "reliable")
func _open_vote(question: String) -> void:
	vote_opened.emit(question)


@rpc("authority", "call_local", "reliable")
func _close_vote() -> void:
	vote_closed.emit()


@rpc("authority", "call_local", "reliable")
func _announce(text: String) -> void:
	announced.emit(text)


@rpc("authority", "call_local", "reliable")
func _notify_game_over(victory: bool) -> void:
	running = false
	game_over.emit(victory)
