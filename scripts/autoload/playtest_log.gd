extends Node
## 플레이테스트 관찰 지표 기록 (서버/방장만 기록한다).
## 한 판이 끝나면(승리·패배·중간에 나감) user://playtests/ 에 JSON 한 파일로 저장한다.
##
## 기획서의 관찰 지표:
##   버티는 긴장감 — 라운드별 코어 HP, 벽 파괴·수리 횟수
##   선택의 재미   — 카드 선택 분포, 선택에 걸린 시간
##   협동의 드라마 — 팀원 입구 건설·수리·골드 전송 횟수 (판당 지원 행동 5회 이상이 기준)
##
## 저장 위치: macOS ~/Library/Application Support/Godot/app_userdata/dnDefense/playtests
## 여러 판 모아보기: godot --headless --path . --script res://tools/playtest_summary.gd

const DIR := "user://playtests"
const VERSION := 1

signal saved(path: String)

var last_saved_path := ""

var _active := false
var _log: Dictionary = {}
var _round: Dictionary = {}          # 진행 중인 라운드
var _offer_times: Dictionary = {}    # peer -> 선택지를 받은 시각
var _start_msec := 0
var _wave_start_msec := 0


func is_active() -> bool:
	return _active


# ---------------------------------------------------------------- 판 시작·끝

func begin_match() -> void:
	if not multiplayer.is_server():
		return
	last_saved_path = ""
	_active = true
	_start_msec = Time.get_ticks_msec()
	_round = {}
	_offer_times.clear()
	var players: Array = []
	var ids := Net.players.keys()
	ids.sort()
	for id in ids:
		players.append({"peer": id, "name": Net.players[id].get("name", "?"), "class": ""})
	_log = {
		"version": VERSION,
		"started_at": Time.get_datetime_string_from_system(false, true),
		"game_version": ProjectSettings.get_setting("application/config/version", "dev"),
		"players": players,
		"result": "",
		"rounds_reached": 0,
		"duration_sec": 0.0,
		"rounds": [],
		"picks": [],
		"transfers": [],
		"vote": {},
		"support": {},   # peer -> {build, repair, transfer}
	}


## result: "victory" | "defeat" | "quit"
func end_match(result: String) -> void:
	if not _active:
		return
	_active = false
	_close_round()
	_log["result"] = result
	_log["rounds_reached"] = GameState.current_round
	_log["duration_sec"] = _since(_start_msec)
	for p: Dictionary in _log["players"]:
		p["class"] = Upgrades.class_of(p["peer"])
		p["cards"] = Upgrades.cards_of(p["peer"])
	_log["summary"] = _summary()
	_save()


func _notification(what: int) -> void:
	# 창을 닫으면 진행 중인 판도 저장
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		end_match("quit")


# ---------------------------------------------------------------- 라운드

func round_started(round_num: int, affixes: Array, special: String, special_entrances: Array, enemy_mult: float) -> void:
	if not _active:
		return
	_close_round()
	_round = {
		"round": round_num,
		"affixes": affixes.duplicate(),
		"special": special,
		"special_entrances": special_entrances.duplicate(),
		"enemy_mult": enemy_mult,
		"core_hp_start": GameState.core_hp,
		"core_hp_end": GameState.core_hp,
		"wave_sec": 0.0,
		"cleared": false,
		"built": {},             # 건물 종류 -> 수
		"gold_spent": 0,
		"walls_destroyed": 0,
		"buildings_destroyed": 0,
		"repairs": 0,            # 일꾼·드론이 수리를 시작한 횟수
		"repair_hp": 0.0,
		"killed": {},            # 적 종류 -> 수
		"leaked": [],            # 코어에 닿은 적 {type, entrance, damage}
		"breached": [],          # 적이 안쪽까지 들어온 입구
	}


func wave_started() -> void:
	if _active:
		_wave_start_msec = Time.get_ticks_msec()


func wave_cleared() -> void:
	if _active and not _round.is_empty():
		_round["cleared"] = true
		_round["wave_sec"] = _since(_wave_start_msec)


func _close_round() -> void:
	if _round.is_empty():
		return
	_round["core_hp_end"] = GameState.core_hp
	if not _round["cleared"] and _wave_start_msec > 0:
		_round["wave_sec"] = _since(_wave_start_msec)
	_log["rounds"].append(_round)
	_round = {}
	_wave_start_msec = 0


# ---------------------------------------------------------------- 선택

func offer_sent(peer: int) -> void:
	if _active:
		_offer_times[peer] = Time.get_ticks_msec()


func picked(peer: int, kind: String, option_id: String, options: Array, auto: bool) -> void:
	if not _active:
		return
	_log["picks"].append({
		"round": GameState.current_round,
		"peer": peer,
		"kind": kind,
		"picked": option_id,
		"options": options.duplicate(),
		"sec": _since(_offer_times.get(peer, Time.get_ticks_msec())),
		"auto": auto,
	})
	_offer_times[peer] = Time.get_ticks_msec()   # 여러 장 고를 때 다음 장은 여기서부터


func vote_closed(yes: int, total: int, passed: bool) -> void:
	if _active:
		_log["vote"] = {"round": GameState.current_round, "yes": yes, "total": total, "passed": passed}


# ---------------------------------------------------------------- 건설·수리·전송

## zone_owner: 그 칸 구역의 담당자 (-1 = 구역 밖)
func built(peer: int, type_id: String, cost: int, zone_owner: int, mounted: bool) -> void:
	if not _active or _round.is_empty():
		return
	var key := "mount" if mounted else type_id
	_round["built"][key] = _round["built"].get(key, 0) + 1
	_round["gold_spent"] += cost
	if zone_owner > 0 and zone_owner != peer:
		_support(peer, "build")


func destroyed(tower: Tower) -> void:
	if not _active or _round.is_empty():
		return
	_round["buildings_destroyed"] += 1
	if tower.is_wall():
		_round["walls_destroyed"] += 1


func repair_started(peer: int, zone_owner: int) -> void:
	if not _active or _round.is_empty():
		return
	_round["repairs"] += 1
	if zone_owner > 0 and zone_owner != peer:
		_support(peer, "repair")


func repaired(amount: float) -> void:
	if _active and not _round.is_empty():
		_round["repair_hp"] += amount


func transfer(from: int, to: int, amount: int, received: int) -> void:
	if not _active:
		return
	_log["transfers"].append({"round": GameState.current_round, "from": from, "to": to, "amount": amount, "received": received})
	_support(from, "transfer")


func _support(peer: int, kind: String) -> void:
	var key := str(peer)
	var s: Dictionary = _log["support"].get(key, {"build": 0, "repair": 0, "transfer": 0})
	s[kind] += 1
	_log["support"][key] = s


# ---------------------------------------------------------------- 적

func enemy_killed(type_id: String) -> void:
	if _active and not _round.is_empty():
		_round["killed"][type_id] = _round["killed"].get(type_id, 0) + 1


func enemy_leaked(type_id: String, entrance: int, damage: int) -> void:
	if _active and not _round.is_empty():
		_round["leaked"].append({"type": type_id, "entrance": entrance, "damage": damage})


func entrance_breached(entrance: int) -> void:
	if _active and not _round.is_empty() and not _round["breached"].has(entrance):
		_round["breached"].append(entrance)


# ---------------------------------------------------------------- 요약·저장

func _summary() -> Dictionary:
	var card_counts: Dictionary = {}
	var card_picks := 0
	var manual_sec := 0.0
	var manual := 0
	for p: Dictionary in _log["picks"]:
		if p["kind"] != "card":
			continue
		card_picks += 1
		card_counts[p["picked"]] = card_counts.get(p["picked"], 0) + 1
		if not p["auto"]:
			manual += 1
			manual_sec += p["sec"]
	var top_card := ""
	var top_n := 0
	for id in card_counts:
		if card_counts[id] > top_n:
			top_n = card_counts[id]
			top_card = id
	var support_total := 0
	for key in _log["support"]:
		for kind in _log["support"][key]:
			support_total += int(_log["support"][key][kind])
	var core_by_round: Array = []
	var walls := 0
	var repairs := 0
	for r: Dictionary in _log["rounds"]:
		core_by_round.append(r["core_hp_end"])
		walls += int(r["walls_destroyed"])
		repairs += int(r["repairs"])
	return {
		"core_hp_by_round": core_by_round,
		"walls_destroyed": walls,
		"repairs": repairs,
		"card_picks": card_picks,
		"card_counts": card_counts,
		"top_card": top_card,
		"top_card_share": float(top_n) / card_picks if card_picks > 0 else 0.0,
		"avg_pick_sec": manual_sec / manual if manual > 0 else 0.0,
		"auto_picks": card_picks - manual,
		"support_actions": support_total,
		"support_goal_met": support_total >= 5,
	}


func _save() -> void:
	DirAccess.make_dir_recursive_absolute(DIR)
	var stamp := Time.get_datetime_string_from_system(false, false).replace(":", "").replace("-", "").replace("T", "_")
	var path := "%s/%s_%s.json" % [DIR, stamp, _log["result"]]
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_error("플레이 로그 저장 실패: %s" % path)
		return
	f.store_string(JSON.stringify(_log, "  "))
	f.close()
	last_saved_path = ProjectSettings.globalize_path(path)
	print("플레이 로그 저장: ", last_saved_path)
	saved.emit(last_saved_path)


## 로그 폴더를 Finder/탐색기로 연다.
func open_folder() -> void:
	DirAccess.make_dir_recursive_absolute(DIR)
	OS.shell_open(ProjectSettings.globalize_path(DIR))


static func _since(msec: int) -> float:
	return snappedf((Time.get_ticks_msec() - msec) / 1000.0, 0.1)
