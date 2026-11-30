class_name Lobby
extends CanvasLayer
## 시작 화면: 싱글 플레이 / 방 만들기 / IP로 참가 / 참가자 목록 / 게임 시작(방장).
## 스팀 연동 후에는 IP 입력 대신 스팀 친구 초대·로비 목록으로 바꾸면 된다.

var _name_edit := LineEdit.new()
var _ip_edit := LineEdit.new()
var _player_list := Label.new()
var _start_btn := Button.new()
var _status := Label.new()


func _ready() -> void:
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(440, 0)
	center.add_child(panel)
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 24)
	panel.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	margin.add_child(box)

	var title := Label.new()
	title.text = "dnDefense"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 36)
	box.add_child(title)

	_name_edit.placeholder_text = "닉네임"
	_name_edit.text = Net.local_name
	_name_edit.max_length = 16
	box.add_child(_name_edit)

	_add_button(box, "싱글 플레이", _on_single)
	_add_button(box, "방 만들기 (포트 %d)" % Balance.DEFAULT_PORT, _on_host)

	var join_row := HBoxContainer.new()
	box.add_child(join_row)
	_ip_edit.text = "127.0.0.1"
	_ip_edit.placeholder_text = "방장 IP"
	_ip_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	join_row.add_child(_ip_edit)
	_add_button(join_row, "참가", _on_join)

	box.add_child(HSeparator.new())
	box.add_child(_player_list)
	_start_btn.text = "게임 시작"
	_start_btn.pressed.connect(Net.start_game)
	box.add_child(_start_btn)
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.modulate = Color(1, 1, 1, 0.7)
	box.add_child(_status)

	Net.players_changed.connect(_refresh)
	Net.status_changed.connect(_on_status)
	_on_status(Net.last_status)
	_refresh()


func _add_button(parent: Node, text: String, callback: Callable) -> void:
	var btn := Button.new()
	btn.text = text
	btn.pressed.connect(callback)
	parent.add_child(btn)


func _apply_name() -> void:
	var n := _name_edit.text.strip_edges()
	Net.local_name = n if n != "" else "Player"


func _on_single() -> void:
	_apply_name()
	Net.start_single()


func _on_host() -> void:
	_apply_name()
	Net.host()


func _on_join() -> void:
	_apply_name()
	Net.join(_ip_edit.text.strip_edges())


func _refresh() -> void:
	var lines: PackedStringArray = []
	for id in Net.players:
		lines.append("• %s%s" % [Net.players[id]["name"], " (방장)" if id == 1 else ""])
	_player_list.text = ("참가자 %d/%d\n" % [Net.players.size(), Balance.MAX_PLAYERS]
		+ "\n".join(lines)) if not lines.is_empty() else "참가자 없음"
	_start_btn.visible = Net.is_online() and multiplayer.is_server() and not Net.in_game


func _on_status(text: String) -> void:
	_status.text = text
