extends Node
## 멀티플레이 연결과 로비(참가자 목록) 관리.
##
## 지금은 ENet(IP 직접 접속)을 쓴다. 스팀 출시 시에는 _create_host_peer()/_create_client_peer()
## 두 함수만 GodotSteam 의 SteamMultiplayerPeer(로비 ID 기반)로 바꾸면 되고,
## 나머지 게임 코드(RPC, MultiplayerSpawner/Synchronizer)는 그대로 동작한다.

signal players_changed
signal status_changed(text: String)
signal game_started
signal server_closed

var players: Dictionary = {}   # peer_id -> {"name": String, "color": int}
var local_name := "Player"
var in_game := false
var last_status := ""


func _ready() -> void:
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)


func is_online() -> bool:
	return not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer)


func start_single() -> void:
	leave()
	players = {1: _make_player(local_name, 0)}
	players_changed.emit()
	start_game()


func host(port: int = Balance.DEFAULT_PORT) -> Error:
	leave()
	var peer := _create_host_peer(port)
	if peer == null:
		_set_status("방 만들기 실패 (포트 %d 이 사용 중일 수 있음)" % port)
		return FAILED
	multiplayer.multiplayer_peer = peer
	players = {1: _make_player(local_name, 0)}
	players_changed.emit()
	_set_status("방 생성됨 · 포트 %d · 참가자를 기다리는 중" % port)
	return OK


func join(address: String, port: int = Balance.DEFAULT_PORT) -> Error:
	leave()
	var peer := _create_client_peer(address, port)
	if peer == null:
		_set_status("접속 실패: 주소를 확인하세요")
		return FAILED
	multiplayer.multiplayer_peer = peer
	_set_status("%s:%d 에 접속 중..." % [address, port])
	return OK


func leave() -> void:
	if is_online():
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	players.clear()
	in_game = false
	players_changed.emit()


## 서버(방장)만 호출 가능
func start_game() -> void:
	if not multiplayer.is_server():
		return
	in_game = true
	_start_game.rpc()


# ---------------------------------------------------------------- 피어 생성 (스팀 교체 지점)

func _create_host_peer(port: int) -> MultiplayerPeer:
	var peer := ENetMultiplayerPeer.new()
	if peer.create_server(port, Balance.MAX_PLAYERS - 1) != OK:
		return null
	return peer


func _create_client_peer(address: String, port: int) -> MultiplayerPeer:
	var peer := ENetMultiplayerPeer.new()
	if peer.create_client(address, port) != OK:
		return null
	return peer


# ---------------------------------------------------------------- 이벤트

func _on_connected_to_server() -> void:
	_set_status("접속됨 · 방장이 시작하기를 기다리는 중")
	_register.rpc_id(1, local_name)


func _on_connection_failed() -> void:
	leave()
	_set_status("접속 실패")


func _on_server_disconnected() -> void:
	leave()
	_set_status("방장과의 연결이 끊겼습니다")
	server_closed.emit()


func _on_peer_disconnected(id: int) -> void:
	if multiplayer.is_server() and players.has(id):
		players.erase(id)
		_sync_players.rpc(players)


# ---------------------------------------------------------------- RPC

## 클라이언트 → 서버: 접속 후 자기 소개
@rpc("any_peer", "reliable")
func _register(player_name: String) -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	if in_game or players.size() >= Balance.MAX_PLAYERS:
		multiplayer.multiplayer_peer.disconnect_peer(id)
		return
	var clean := player_name.strip_edges().substr(0, 16)
	players[id] = _make_player(clean if clean != "" else "Player", _free_color())
	_sync_players.rpc(players)


@rpc("authority", "call_local", "reliable")
func _sync_players(p_players: Dictionary) -> void:
	players = p_players
	players_changed.emit()


@rpc("authority", "call_local", "reliable")
func _start_game() -> void:
	in_game = true
	game_started.emit()


# ---------------------------------------------------------------- 헬퍼

func _make_player(player_name: String, color: int) -> Dictionary:
	return {"name": player_name, "color": color}


func _free_color() -> int:
	var used := {}
	for p in players.values():
		used[p["color"]] = true
	for i in Balance.PLAYER_COLORS.size():
		if not used.has(i):
			return i
	return 0


func _set_status(text: String) -> void:
	last_status = text
	status_changed.emit(text)
