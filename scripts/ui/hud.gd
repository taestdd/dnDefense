class_name Hud
extends CanvasLayer
## 인게임 상단 바와 게임 종료 패널.

signal leave_pressed

var _selected := ""
var _info := Label.new()
var _help := Label.new()
var _players := Label.new()
var _over := PanelContainer.new()
var _over_label := Label.new()
var _announce := Label.new()
var _announce_time := 0.0
var _boss_bar := ProgressBar.new()
var _boss_label := Label.new()
var _status_rows: Array[Label] = []
var _status_box := VBoxContainer.new()
var _transfer_box := VBoxContainer.new()
var _world: GameWorld
var _build_label := Label.new()

const STATUS_TEXT := ["열림", "막힘", "공격받는 중", "위험!", "뚫림!"]
const STATUS_COLOR := [
	Color(0.85, 0.8, 0.5), Color(0.5, 0.9, 0.55), Color(1.0, 0.85, 0.3),
	Color(1.0, 0.55, 0.2), Color(1.0, 0.3, 0.3),
]


func _ready() -> void:
	add_to_group("modal_ui")
	var top := HBoxContainer.new()
	top.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	top.offset_left = 16
	top.offset_right = -16
	top.offset_top = 14
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top.add_theme_constant_override("separation", 32)
	add_child(top)
	top.add_child(_info)
	_help.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top.add_child(_help)
	top.add_child(_players)
	var leave := Button.new()
	leave.text = "나가기"
	leave.pressed.connect(leave_pressed.emit)
	top.add_child(leave)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	_over.visible = false
	center.add_child(_over)
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 24)
	_over.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 16)
	margin.add_child(box)
	_over_label.add_theme_font_size_override("font_size", 32)
	_over_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(_over_label)
	var back := Button.new()
	back.text = "로비로 돌아가기"
	back.pressed.connect(leave_pressed.emit)
	box.add_child(back)

	# 화면 중앙 상단 알림 (보스 등장 등)
	_announce.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	_announce.offset_top = 150
	_announce.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_announce.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_announce.add_theme_font_size_override("font_size", 26)
	_announce.add_theme_color_override("font_outline_color", Color.BLACK)
	_announce.add_theme_constant_override("outline_size", 8)
	_announce.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_announce)

	# 보스 HP 바
	var boss_box := VBoxContainer.new()
	boss_box.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	boss_box.offset_top = 84
	boss_box.offset_left = -220
	boss_box.offset_right = 220
	boss_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(boss_box)
	_boss_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_boss_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_boss_label.add_theme_constant_override("outline_size", 6)
	boss_box.add_child(_boss_label)
	_boss_bar.custom_minimum_size = Vector2(440, 14)
	_boss_bar.show_percentage = false
	var fill := StyleBoxFlat.new()
	fill.bg_color = Color(0.75, 0.3, 0.9)
	_boss_bar.add_theme_stylebox_override("fill", fill)
	boss_box.add_child(_boss_bar)
	boss_box.visible = false
	_boss_bar.set_meta("box", boss_box)

	# 우측 하단: 입구 상태 + 골드 보내기
	var side := PanelContainer.new()
	side.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT)
	side.offset_left = -300
	side.offset_top = -230
	side.offset_right = -48
	side.offset_bottom = -24
	side.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	side.grow_vertical = Control.GROW_DIRECTION_BEGIN
	add_child(side)
	var side_margin := MarginContainer.new()
	for m in ["left", "right", "top", "bottom"]:
		side_margin.add_theme_constant_override("margin_" + m, 10)
	side.add_child(side_margin)
	var side_box := VBoxContainer.new()
	side_margin.add_child(side_box)
	var title := Label.new()
	title.text = "입구 상태"
	side_box.add_child(title)
	side_box.add_child(_status_box)
	side_box.add_child(_transfer_box)

	# 좌측 하단: 내 빌드 (클래스, 카드, 시너지)
	var build := PanelContainer.new()
	build.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	build.offset_left = 48
	build.offset_right = 440
	build.offset_top = -230
	build.offset_bottom = -24
	build.grow_vertical = Control.GROW_DIRECTION_BEGIN
	add_child(build)
	var build_margin := MarginContainer.new()
	for m in ["left", "right", "top", "bottom"]:
		build_margin.add_theme_constant_override("margin_" + m, 10)
	build.add_child(build_margin)
	_build_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_build_label.add_theme_font_size_override("font_size", 13)
	build_margin.add_child(_build_label)
	Upgrades.build_changed.connect(_refresh_build)
	_refresh_build()

	GameState.game_over.connect(_on_game_over)
	GameState.announced.connect(_on_announced)


## 게임 시작 시 main.gd 가 호출: 입구 목록과 골드 보내기 버튼을 만든다.
func setup(world: GameWorld) -> void:
	_world = world
	for c in _status_box.get_children():
		c.queue_free()
	_status_rows.clear()
	for i in world.grid.spawns.size():
		var row := Label.new()
		_status_box.add_child(row)
		_status_rows.append(row)
	for c in _transfer_box.get_children():
		c.queue_free()
	var others := world._sorted_peers().filter(func(p): return p != multiplayer.get_unique_id())
	if others.is_empty():
		return
	_transfer_box.add_child(HSeparator.new())
	var label := Label.new()
	label.text = "골드 보내기 (수수료 %d%%)" % roundi(Balance.TRANSFER_FEE * 100)
	_transfer_box.add_child(label)
	var row := HFlowContainer.new()
	_transfer_box.add_child(row)
	for peer in others:
		var btn := Button.new()
		btn.text = "%s +%d" % [world.player_name(peer), Balance.TRANSFER_AMOUNT]
		btn.add_theme_color_override("font_color", world.player_color(peer))
		btn.pressed.connect(GameState.send_gold.bind(peer, Balance.TRANSFER_AMOUNT))
		row.add_child(btn)
	set_entrance_status([])


func set_entrance_status(statuses: Array[int]) -> void:
	if _world == null:
		return
	for i in _status_rows.size():
		var st: int = statuses[i] if i < statuses.size() else 0
		var row := _status_rows[i]
		row.text = "%s  %-6s  %s" % [_world.grid.entrance_name(i), _world.entrance_owner_name(i), STATUS_TEXT[st]]
		row.add_theme_color_override("font_color", STATUS_COLOR[st])


func set_selected(type_id: String) -> void:
	_selected = type_id


func _process(delta: float) -> void:
	if not visible:
		return
	_announce_time -= delta
	_announce.modulate.a = clampf(_announce_time, 0.0, 1.0)
	_update_boss_bar()
	var info := "코어 %d/%d    라운드 %d/%d    골드 %d" % [
		GameState.core_hp, Balance.CORE_HP, GameState.current_round, GameState.total_rounds(),
		GameState.my_gold()]
	var me := _world.my_worker() if _world else null
	if me:
		info += "    일꾼 HP %d/%d" % [ceili(me.hp), int(me.max_hp)]
		if me.stunned:
			info += " (기절!)"
	match GameState.phase:
		GameState.Phase.CLASS_PICK:
			info += "    클래스 선택 %d초" % ceili(GameState.phase_time)
		GameState.Phase.PREP:
			info += "    준비 %d초" % ceili(GameState.phase_time)
			if multiplayer.is_server():
				info += " (N: 바로 시작)"
			info += "\n다음 웨이브: " + GameState.preview
		GameState.Phase.WAVE:
			info += "    웨이브 진행 중 · 적 %d" % get_tree().get_nodes_in_group("enemies").size()
		GameState.Phase.REWARD:
			info += "    보상 %d초" % ceili(GameState.phase_time)
	_info.text = info

	var parts: PackedStringArray = []
	for type_id in Balance.TOWERS:
		var t: Dictionary = Balance.TOWERS[type_id]
		var mark := "▶" if type_id == _selected else ""
		parts.append("%s[%s] %s %dG" % [mark, OS.get_keycode_string(t["key"]), t["name"], t["cost"]])
	var hint := ""
	if _selected != "":
		hint = "좌클릭: 조준한 칸에 건설 (Shift 연속) · 우클릭/ESC: 취소 · 입구를 완전히 막아도 됩니다"
	else:
		hint = "WASD: 이동 · 마우스: 시점 · %s건물 조준 후 좌클릭/F: 수리 · Alt/ESC: 커서" % _log_hint()
	_help.text = "  ".join(parts) + "\n" + hint

	var names: PackedStringArray = []
	for id in Net.players:
		names.append(Net.players[id]["name"])
	_players.text = ", ".join(names)


## E 안내 (서버의 request_grab 과 같은 순서): 들고 있으면 "놓기" → 사다리 "넘어뜨리기" → 통나무 "들기"
func _log_hint() -> String:
	if _world == null:
		return ""
	var me := _world.my_worker()
	if me == null:
		return ""
	if _world.log_held_by(me.owner_peer):
		return "[E] 통나무 내려놓기 (느리게 움직임) · "
	if _world.knockable_ladder(me):
		return "[E] 사다리 넘어뜨리기 · "
	if _world.grabbable_log(me):
		return "[E] 통나무 들기 · "
	return ""


func _refresh_build() -> void:
	var me := multiplayer.get_unique_id()
	var cls := Upgrades.class_of(me)
	var lines: PackedStringArray = []
	lines.append("내 빌드 — %s" % (Balance.CLASSES[cls]["name"] + " (" + Balance.CLASSES[cls]["desc"] + ")" if cls != "" else "클래스 미선택"))
	for tag in Balance.TAG_NAMES:
		var names: PackedStringArray = []
		for id in Upgrades.cards_of(me):
			if Balance.CARDS[id]["tag"] == tag:
				names.append(Balance.CARDS[id]["name"])
		var n := names.size()
		var syn: String = (" ★" + Balance.SYNERGIES[tag]["desc"]) if n >= Balance.SYNERGY_COUNT else ""
		lines.append("%s %d/%d: %s%s" % [Balance.TAG_NAMES[tag], n, Balance.SYNERGY_COUNT, ", ".join(names) if n > 0 else "-", syn])
	_build_label.text = "\n".join(lines)


func _on_announced(text: String) -> void:
	_announce.text = text
	_announce_time = 4.0


func _update_boss_bar() -> void:
	var box: Control = _boss_bar.get_meta("box")
	var bosses := get_tree().get_nodes_in_group("bosses")
	box.visible = not bosses.is_empty()
	if bosses.is_empty():
		return
	var boss := bosses[0] as Enemy
	_boss_bar.max_value = boss.max_hp
	_boss_bar.value = boss.hp
	_boss_label.text = "%s  %d / %d%s" % [boss.data()["name"], ceili(boss.hp), ceili(boss.max_hp), "  (이동 중)" if boss.burrowed else ""]


## 마우스 커서가 필요한 창이 떠 있는지 (게임 종료 패널)
func is_open() -> bool:
	return visible and _over.visible


func _on_game_over(victory: bool) -> void:
	_over_label.text = "승리!" if victory else "패배..."
	_over.visible = true
	if Playtest.last_saved_path != "":
		_over_label.text += "\n\n플레이 로그 저장됨 (F9: 폴더 열기)"


func _unhandled_key_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key and key.pressed and not key.echo and key.keycode == KEY_F9:
		Playtest.open_folder()
