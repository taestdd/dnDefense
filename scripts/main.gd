extends Node
## 화면 전환: 로비 ↔ 인게임. 게임이 끝나거나 나가면 씬을 다시 불러와 깨끗하게 초기화한다.

@onready var _world: GameWorld = $World
@onready var _hud: Hud = $HUD
@onready var _lobby: Lobby = $Lobby


func _ready() -> void:
	add_child(PickPanel.new())
	_world.visible = false
	_hud.visible = false
	Net.game_started.connect(_on_game_started)
	Net.server_closed.connect(_return_to_lobby)
	_hud.leave_pressed.connect(_return_to_lobby)
	_world.selection_changed.connect(_hud.set_selected)
	_world.units_selected.connect(_hud.set_unit_count)
	_world.entrance_status_changed.connect(_hud.set_entrance_status)


func _on_game_started() -> void:
	_lobby.visible = false
	_world.visible = true
	_hud.visible = true
	_world.start()
	_hud.setup(_world)


func _return_to_lobby() -> void:
	Playtest.end_match("quit")
	Net.leave()
	get_tree().reload_current_scene.call_deferred()
