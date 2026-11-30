class_name PickPanel
extends CanvasLayer
## 화면 중앙 선택 창: 클래스 선택(2택 1), 보상 카드(3택 1 또는 2), 팀 투표.
## 선택지는 서버가 나에게만 보내고(Upgrades.offer_received), 고르면 서버가 검증한다.

var _panel := PanelContainer.new()
var _title := Label.new()
var _timer := Label.new()
var _options := HBoxContainer.new()
var _vote_box := VBoxContainer.new()
var _vote_label := Label.new()
var _vote_buttons := HBoxContainer.new()


func _ready() -> void:
	add_to_group("modal_ui")
	layer = 3
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	center.add_child(_panel)
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 16)
	_panel.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	margin.add_child(box)

	var head := HBoxContainer.new()
	box.add_child(head)
	_title.add_theme_font_size_override("font_size", 20)
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(_title)
	head.add_child(_timer)

	_options.add_theme_constant_override("separation", 10)
	box.add_child(_options)

	box.add_child(_vote_box)
	_vote_box.add_child(HSeparator.new())
	_vote_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_vote_box.add_child(_vote_label)
	_vote_buttons.alignment = BoxContainer.ALIGNMENT_CENTER
	_vote_box.add_child(_vote_buttons)
	for agree in [true, false]:
		var btn := Button.new()
		btn.text = "찬성" if agree else "반대"
		btn.custom_minimum_size = Vector2(100, 0)
		btn.pressed.connect(_on_vote.bind(agree))
		_vote_buttons.add_child(btn)

	Upgrades.offer_received.connect(_on_offer)
	Upgrades.offer_closed.connect(_refresh)
	GameState.vote_opened.connect(_on_vote_opened)
	GameState.vote_closed.connect(_on_vote_closed)
	_vote_box.visible = false
	_refresh()


## 마우스 커서가 필요한 창이 떠 있는지 (클래스·카드 선택, 투표)
func is_open() -> bool:
	return _panel.visible


func _process(_delta: float) -> void:
	if _panel.visible:
		_timer.text = "%d초" % ceili(GameState.phase_time)


func _on_offer(_offer: Dictionary) -> void:
	_refresh()


func _refresh() -> void:
	for c in _options.get_children():
		c.queue_free()
	var offer := Upgrades.my_offer
	var has_offer := not offer.is_empty()
	_options.visible = has_offer
	if has_offer:
		var picks: int = offer["picks"]
		if offer["kind"] == "class":
			_title.text = "클래스를 고르세요"
		else:
			_title.text = "카드를 고르세요" + (" (%d장 더)" % picks if picks > 1 else "")
		for id in offer["options"]:
			_options.add_child(_make_option(offer["kind"], id))
	elif _vote_box.visible:
		_title.text = "팀 투표"
	_panel.visible = has_offer or _vote_box.visible


func _make_option(kind: String, id: String) -> Button:
	var btn := Button.new()
	btn.custom_minimum_size = Vector2(210, 130)
	btn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var me := multiplayer.get_unique_id()
	if kind == "class":
		var c: Dictionary = Balance.CLASSES[id]
		btn.text = "%s\n주 태그: %s\n\n%s" % [c["name"], Balance.TAG_NAMES[c["tag"]], c["desc"]]
	else:
		var c: Dictionary = Balance.CARDS[id]
		var tag: String = c["tag"]
		var count := Upgrades.tag_count(me, tag)
		btn.text = "[%s] %s\n%s 태그 (보유 %d/%d)\n\n%s" % [
			Balance.RARITY_NAMES[c["rarity"]], c["name"], Balance.TAG_NAMES[tag],
			count, Balance.SYNERGY_COUNT, c["desc"]]
		btn.add_theme_color_override("font_color", Balance.RARITY_COLORS[c["rarity"]])
		if count + 1 == Balance.SYNERGY_COUNT:
			btn.text += "\n\n★ 고르면 시너지: " + Balance.SYNERGIES[tag]["desc"]
	btn.pressed.connect(Upgrades.pick.bind(id))
	return btn


func _on_vote_opened(question: String) -> void:
	_vote_label.text = question
	_vote_box.visible = true
	for b in _vote_buttons.get_children():
		(b as Button).disabled = false
	_refresh()


func _on_vote(agree: bool) -> void:
	GameState.cast_vote(agree)
	_vote_label.text += "\n→ %s에 투표했습니다" % ("찬성" if agree else "반대")
	for b in _vote_buttons.get_children():
		(b as Button).disabled = true


func _on_vote_closed() -> void:
	_vote_box.visible = false
	_refresh()
