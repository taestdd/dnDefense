extends Node
## 화면 전환: 로비 ↔ 인게임. 게임이 끝나거나 나가면 씬을 다시 불러와 깨끗하게 초기화한다.

@onready var _world: GameWorld = $WorldViewport/World
@onready var _view: WorldView3D = $View3D
@onready var _hud: Hud = $HUD
@onready var _lobby: Lobby = $Lobby


func _ready() -> void:
	add_child(PickPanel.new())
	_world.visible = false
	_view.visible = false
	_hud.visible = false
	Net.game_started.connect(_on_game_started)
	Net.server_closed.connect(_return_to_lobby)
	_hud.leave_pressed.connect(_return_to_lobby)
	_world.selection_changed.connect(_hud.set_selected)
	_world.entrance_status_changed.connect(_hud.set_entrance_status)


## F11 / Alt+Enter (맥: Cmd+Ctrl+F) — 전체화면 전환. 어느 화면에서나 동작한다.
func _input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or not key.pressed or key.echo:
		return
	var toggle := key.keycode == KEY_F11 \
		or (key.keycode == KEY_ENTER and key.alt_pressed) \
		or (key.keycode == KEY_F and key.meta_pressed and key.ctrl_pressed)
	if toggle:
		var w := get_window()
		w.mode = Window.MODE_WINDOWED if w.mode == Window.MODE_FULLSCREEN else Window.MODE_FULLSCREEN
		get_viewport().set_input_as_handled()


func _on_game_started() -> void:
	_lobby.visible = false
	_world.visible = true
	_view.visible = true
	_hud.visible = true
	_world.start()
	_view.setup(_world, $WorldViewport)
	_hud.setup(_world)


func _return_to_lobby() -> void:
	Playtest.end_match("quit")
	Net.leave()
	get_tree().reload_current_scene.call_deferred()
