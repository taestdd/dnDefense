extends SceneTree
## 모아 둔 플레이 로그(user://playtests/*.json)를 읽어 기획서 통과 기준과 비교해 출력한다.
##   godot --headless --path . --script res://tools/playtest_summary.gd
## 다른 폴더의 로그를 볼 때:  ... --script res://tools/playtest_summary.gd -- /path/to/folder

const BALANCE := preload("res://scripts/data/balance.gd")


func _init() -> void:
	var dir_path := "user://playtests"
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		dir_path = args[0]
	var logs := _load_logs(dir_path)
	if logs.is_empty():
		print("로그가 없습니다: ", ProjectSettings.globalize_path(dir_path))
		quit()
		return
	_report(logs)
	quit()


func _load_logs(dir_path: String) -> Array:
	var logs: Array = []
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return logs
	var files := dir.get_files()
	files.sort()
	for f in files:
		if not f.ends_with(".json"):
			continue
		var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(dir_path.path_join(f)))
		if data is Dictionary:
			logs.append(data)
	return logs


func _report(logs: Array) -> void:
	var finished := 0
	var wins := 0
	var rounds_sum := 0
	var core_by_round: Dictionary = {}   # 라운드 -> [코어 HP...]
	var walls_by_round: Dictionary = {}
	var repairs_by_round: Dictionary = {}
	var card_counts: Dictionary = {}
	var card_picks := 0
	var pick_sec := 0.0
	var manual := 0
	var support_by_match: Array = []
	var leaks_by_type: Dictionary = {}

	for log: Dictionary in logs:
		var result: String = log.get("result", "")
		if result == "victory" or result == "defeat":
			finished += 1
			if result == "victory":
				wins += 1
		rounds_sum += int(log.get("rounds_reached", 0))
		for r: Dictionary in log.get("rounds", []):
			var n := int(r["round"])
			_push(core_by_round, n, float(r["core_hp_end"]))
			_push(walls_by_round, n, float(r["walls_destroyed"]))
			_push(repairs_by_round, n, float(r["repairs"]))
			for leak: Dictionary in r.get("leaked", []):
				leaks_by_type[leak["type"]] = leaks_by_type.get(leak["type"], 0) + 1
		for p: Dictionary in log.get("picks", []):
			if p["kind"] != "card":
				continue
			card_picks += 1
			card_counts[p["picked"]] = card_counts.get(p["picked"], 0) + 1
			if not p["auto"]:
				manual += 1
				pick_sec += float(p["sec"])
		support_by_match.append(int(log.get("summary", {}).get("support_actions", 0)))

	print("=== 플레이 로그 요약: %d판 (끝까지 한 판 %d) ===" % [logs.size(), finished])
	print("클리어 %d / %d판  (기준: 3판 중 1~2판)" % [wins, finished])
	print("평균 도달 라운드 %.1f" % (float(rounds_sum) / logs.size()))
	print("")
	print("[버티는 긴장감] 라운드별 평균 — 코어 HP / 벽 파괴 / 수리 시작")
	var rounds := core_by_round.keys()
	rounds.sort()
	for n in rounds:
		print("  %d라운드: %5.1f / %5.1f / %5.1f  (%d판)" % [n, _avg(core_by_round[n]), _avg(walls_by_round[n]), _avg(repairs_by_round[n]), core_by_round[n].size()])
	if not leaks_by_type.is_empty():
		print("  코어에 닿은 적: ", leaks_by_type)
	print("")
	print("[선택의 재미] 카드 %d번 선택, 직접 고른 평균 %.1f초 (자동 %d번)" % [card_picks, pick_sec / maxi(1, manual), card_picks - manual])
	var ids := card_counts.keys()
	ids.sort_custom(func(a, b): return card_counts[a] > card_counts[b])
	for id in ids:
		var share := float(card_counts[id]) / card_picks
		var name: String = BALANCE.CARDS[id]["name"] if BALANCE.CARDS.has(id) else id
		print("  %-10s %3d번 %5.1f%%%s" % [name, card_counts[id], share * 100.0, "  ← 30% 초과" if share > 0.3 else ""])
	print("")
	var met := support_by_match.filter(func(n): return n >= 5).size()
	print("[협동의 드라마] 판당 지원 행동 %s  (기준 5회 이상: %d / %d판)" % [str(support_by_match), met, support_by_match.size()])


func _push(dict: Dictionary, key: int, value: float) -> void:
	if not dict.has(key):
		dict[key] = []
	dict[key].append(value)


func _avg(values: Array) -> float:
	var s := 0.0
	for v in values:
		s += v
	return s / maxi(1, values.size())
