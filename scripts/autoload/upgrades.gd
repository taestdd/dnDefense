extends Node
## 클래스·카드·시너지: 누가 무엇을 가졌는지, 선택지 제시와 선택, 그리고 효과 수치 계산.
##
## 상태(클래스·카드)는 서버가 정하고 _sync_build 로 전원에 복사한다.
## 선택지(offer)는 서버가 플레이어별로 만들어 그 사람에게만 보내고, 선택도 서버가 검증한다.
##
## 효과 계산
##   mod(peer, key)    : 클래스 + 카드 + 시너지의 수치 합 (예: "wall_hp" 0.4 = +40%)
##   flag(peer, name)  : 특수 규칙 보유 여부 (예: "thorns")
##   tower_mod(t, key) : 건물에 적용되는 수치. 주인 수치 + 협동 시너지(share_half)를 가진
##                       팀원의 절반 (그 팀원 입구의 양옆 구역에 있는 건물에 한해)

signal build_changed                       # 누군가의 클래스·카드가 바뀜
signal offer_received(offer: Dictionary)   # 나에게 선택지가 옴
signal offer_closed
signal card_gained(peer: int, card_id: String)   # 서버 전용

var classes: Dictionary = {}   # peer -> class_id
var cards: Dictionary = {}     # peer -> Array[String]
var world: GameWorld           # game.gd 가 설정 (입구 배정 정보가 필요)

## 서버 전용: 진행 중인 선택지. peer -> {"kind", "options", "picks"}
var _offers: Dictionary = {}
var _cache: Dictionary = {}    # peer -> {"mods": {}, "flags": {}}

## 로컬: 지금 내게 열려 있는 선택지 (UI용)
var my_offer: Dictionary = {}

## 서버 전용: 이번 라운드에 "불굴"을 쓴 플레이어
var undying_used: Dictionary = {}


func new_round() -> void:
	undying_used.clear()


func reset() -> void:
	undying_used.clear()
	classes.clear()
	cards.clear()
	_offers.clear()
	_cache.clear()
	my_offer = {}


# ---------------------------------------------------------------- 조회

func class_of(peer: int) -> String:
	return classes.get(peer, "")


func cards_of(peer: int) -> Array:
	return cards.get(peer, [])


func has_card(peer: int, card_id: String) -> bool:
	return cards_of(peer).has(card_id)


func tag_count(peer: int, tag: String) -> int:
	var n := 0
	for id in cards_of(peer):
		if Balance.CARDS[id]["tag"] == tag:
			n += 1
	return n


func has_synergy(peer: int, tag: String) -> bool:
	return tag_count(peer, tag) >= Balance.SYNERGY_COUNT


func mod(peer: int, key: String) -> float:
	return _computed(peer)["mods"].get(key, 0.0)


func flag(peer: int, name: String) -> bool:
	return _computed(peer)["flags"].has(name)


## 건물에 적용되는 수치 (협동 시너지의 절반 공유 포함)
func tower_mod(tower: Tower, key: String) -> float:
	var value := mod(tower.owner_peer, key)
	if world == null:
		return value
	var z := world.grid.zone(tower.cell)
	if z < 0:
		return value
	for peer in classes:
		if peer == tower.owner_peer or not flag(peer, "share_half"):
			continue
		if _is_neighbor_zone_of(peer, z):
			value += 0.5 * mod(peer, key)
	return value


## z 구역이 peer 가 맡은 입구의 양옆이고, peer 자신의 구역은 아닌지
func _is_neighbor_zone_of(peer: int, z: int) -> bool:
	var owners := world.entrance_owner
	if z >= owners.size() or owners[z] == peer:
		return false
	for i in owners.size():
		if owners[i] == peer and (world.grid.next_entrance(i) == z or world.grid.prev_entrance(i) == z):
			return true
	return false


func _computed(peer: int) -> Dictionary:
	if _cache.has(peer):
		return _cache[peer]
	var mods := {}
	var flags := {}
	var sources: Array = []
	var cls := class_of(peer)
	if cls != "":
		sources.append(Balance.CLASSES[cls])
	for id in cards_of(peer):
		sources.append(Balance.CARDS[id])
	for tag in Balance.SYNERGIES:
		if has_synergy(peer, tag):
			sources.append(Balance.SYNERGIES[tag])
	for src: Dictionary in sources:
		var m: Dictionary = src.get("mods", {})
		for k in m:
			mods[k] = mods.get(k, 0.0) + float(m[k])
		for f in src.get("flags", []):
			flags[f] = true
	var result := {"mods": mods, "flags": flags}
	_cache[peer] = result
	return result


# ---------------------------------------------------------------- 선택지 만들기 (서버 전용)

## 클래스 4종 중 랜덤 2개
func offer_classes(peer: int) -> void:
	var ids: Array = Balance.CLASSES.keys()
	ids.shuffle()
	_send_offer(peer, {"kind": "class", "options": ids.slice(0, 2), "picks": 1})


## 카드 3장. 1장은 내 클래스 주 태그, 희귀도는 확률대로 (특정 라운드는 희귀 이상)
func offer_cards(peer: int, round_num: int, picks: int) -> void:
	var guaranteed: bool = Balance.RARE_GUARANTEED_ROUNDS.has(round_num)
	var main_tag: String = Balance.CLASSES.get(class_of(peer), {}).get("tag", "")
	var chosen: Array[String] = []
	for slot in Balance.CARD_OFFER_COUNT:
		var tag := main_tag if slot == 0 else ""
		var id := _roll_card(peer, chosen, tag, guaranteed)
		if id != "":
			chosen.append(id)
	if chosen.is_empty():
		return   # 더 받을 카드가 없음
	chosen.shuffle()
	_send_offer(peer, {"kind": "card", "options": chosen, "picks": mini(picks, chosen.size())})


func _roll_card(peer: int, exclude: Array[String], tag: String, guaranteed: bool) -> String:
	var rarity := _roll_rarity(guaranteed)
	# 원하는 조건 → 점점 완화: (태그+희귀도) → (태그) → (희귀도) → (아무거나)
	for attempt in [[tag, rarity], [tag, ""], ["", rarity], ["", ""]]:
		var pool: Array[String] = []
		for id in Balance.CARDS:
			var c: Dictionary = Balance.CARDS[id]
			if has_card(peer, id) or exclude.has(id):
				continue
			if attempt[0] != "" and c["tag"] != attempt[0]:
				continue
			if attempt[1] != "" and c["rarity"] != attempt[1]:
				continue
			if guaranteed and attempt[1] == "" and c["rarity"] == "common" and attempt[0] == "" and _has_non_common_left(peer, exclude):
				continue
			pool.append(id)
		if not pool.is_empty():
			return pool.pick_random()
	return ""


func _has_non_common_left(peer: int, exclude: Array[String]) -> bool:
	for id in Balance.CARDS:
		if Balance.CARDS[id]["rarity"] != "common" and not has_card(peer, id) and not exclude.has(id):
			return true
	return false


func _roll_rarity(guaranteed: bool) -> String:
	var weights: Dictionary = Balance.RARITY_WEIGHTS.duplicate()
	if guaranteed:
		weights.erase("common")
	var total := 0
	for r in weights:
		total += weights[r]
	var roll := randi() % total
	for r in weights:
		roll -= weights[r]
		if roll < 0:
			return r
	return "common"


func _send_offer(peer: int, offer: Dictionary) -> void:
	_offers[peer] = offer
	Playtest.offer_sent(peer)
	_show_offer.rpc_id(peer, offer)


func has_pending_offers() -> bool:
	return not _offers.is_empty()


## 시간이 다 되면 남은 선택을 랜덤으로 채운다.
func auto_pick_all() -> void:
	for peer in _offers.keys():
		var offer: Dictionary = _offers[peer]
		var options: Array = offer["options"].duplicate()
		options.shuffle()
		for i in offer["picks"]:
			Playtest.picked(peer, offer["kind"], options[i], offer["options"], true)
			_apply_pick(peer, offer["kind"], options[i])
		_finish_offer(peer)


# ---------------------------------------------------------------- 선택 (클라이언트 → 서버)

func pick(option_id: String) -> void:
	_request_pick.rpc_id(1, option_id)


@rpc("any_peer", "call_local", "reliable")
func _request_pick(option_id: String) -> void:
	if not multiplayer.is_server():
		return
	var peer := multiplayer.get_remote_sender_id()
	if peer == 0:
		peer = 1
	if not _offers.has(peer):
		return
	var offer: Dictionary = _offers[peer]
	if not offer["options"].has(option_id):
		return
	Playtest.picked(peer, offer["kind"], option_id, offer["options"], false)
	offer["options"].erase(option_id)
	offer["picks"] -= 1
	_apply_pick(peer, offer["kind"], option_id)
	if offer["picks"] <= 0 or offer["options"].is_empty():
		_finish_offer(peer)
	else:
		_show_offer.rpc_id(peer, offer)   # 남은 선택지로 갱신


func _apply_pick(peer: int, kind: String, option_id: String) -> void:
	if kind == "class":
		classes[peer] = option_id
	else:
		var list: Array = cards.get(peer, []).duplicate()
		if not list.has(option_id):
			list.append(option_id)
		cards[peer] = list
		card_gained.emit(peer, option_id)
	_sync_build.rpc(classes, cards)


func _finish_offer(peer: int) -> void:
	_offers.erase(peer)
	_close_offer.rpc_id(peer)


# ---------------------------------------------------------------- RPC (서버 → 클라이언트)

@rpc("authority", "call_local", "reliable")
func _show_offer(offer: Dictionary) -> void:
	my_offer = offer
	offer_received.emit(offer)


@rpc("authority", "call_local", "reliable")
func _close_offer() -> void:
	my_offer = {}
	offer_closed.emit()


@rpc("authority", "call_local", "reliable")
func _sync_build(p_classes: Dictionary, p_cards: Dictionary) -> void:
	classes = p_classes
	cards = p_cards
	_cache.clear()
	build_changed.emit()
