extends Node
## LAN session (0.16.0): host/join lobby plus the in-race car exchange.
##
## Design choice for the lite LAN mode: every peer simulates its own car
## locally, the host also simulates the six AI cars, and remote cars are
## visual ghosts driven by 20 Hz snapshots. This keeps the local handling
## identical to single player (no prediction/reconciliation) and is cheap
## enough for the phone target. Ghosts are pass-through: car-to-car contact
## with a remote player is not simulated yet.
##
## Wire format and ENet wrapper live in NetCodec/NetPeer (phase-3 foundation).

signal lobby_changed
signal race_started(config: Dictionary)
signal connection_failed(reason: String)
signal opponent_left

const MAX_CLIENTS := 1
const SNAPSHOT_HZ := 20.0
const PING_INTERVAL_S := 1.0
const CONNECT_TIMEOUT_S := 8.0

var mode := ""  # "", "host", "client"
var phase := ""  # "", "connecting", "lobby", "race"
var my_slot := 0
var my_name := "HOST"
var players: Array = []
var race_config: Dictionary = {}
var status := ""
var error_text := ""
var ping_ms := -1

var _peer: NetPeer = null
var _ready := false
var _tick := 0
var _send_accum := 0.0
var _ping_accum := 0.0
var _ping_sent_ms := 0
var _connect_left := 0.0
var _cars: Dictionary = {}  # net id -> Car
var _remote: Dictionary = {}  # local car index -> {transform, vel, speed, stamp}


func _process(delta: float) -> void:
	if _peer == null:
		return
	_peer.poll()
	# poll() can emit connect_failed/host_disconnected; those handlers close()
	# and null the peer, so re-check before touching it (0.16.0).
	if _peer == null:
		return
	_peer.drain_packets()
	# A wrong IP can leave ENet retrying for a long time; cap the handshake
	# so the lobby reports a failure instead of hanging (0.16.0).
	if phase == "connecting":
		_connect_left -= delta
		if _connect_left <= 0.0:
			close()
			error_text = "HOST NOT FOUND"
			connection_failed.emit(error_text)
			lobby_changed.emit()
			return
	if not in_race():
		return
	_interpolate(delta)
	_send_accum += delta
	if _send_accum >= 1.0 / SNAPSHOT_HZ:
		_send_accum = 0.0
		_send_state()
	_ping_accum += delta
	if _ping_accum >= PING_INTERVAL_S:
		_ping_accum = 0.0
		_ping_sent_ms = Time.get_ticks_msec()
		_send(NetCodec.encode_ping(_ping_sent_ms), false)


# ---------------------------------------------------------------- lobby


func host_game(port: int, player_name: String) -> Error:
	close()
	_peer = NetPeer.new()
	_wire()
	var err := _peer.host_server(port, MAX_CLIENTS)
	if err != OK:
		_peer = null
		error_text = "PORT %d IS BUSY" % port
		return err
	mode = "host"
	phase = "lobby"
	my_slot = 0
	my_name = player_name
	players = [{"slot": 0, "name": my_name, "ready": true}]
	status = "WAITING FOR PLAYER"
	error_text = ""
	race_config.clear()
	lobby_changed.emit()
	return OK


func join_game(address: String, port: int, player_name: String) -> Error:
	close()
	_peer = NetPeer.new()
	_wire()
	var err := _peer.connect_to_host(address, port)
	if err != OK:
		_peer = null
		error_text = "CANNOT REACH %s" % address
		return err
	mode = "client"
	phase = "connecting"
	my_slot = -1
	my_name = player_name
	players.clear()
	status = "CONNECTING TO %s" % address
	error_text = ""
	_connect_left = CONNECT_TIMEOUT_S
	race_config.clear()
	lobby_changed.emit()
	return OK


func close() -> void:
	if _peer != null:
		_peer.close()
		_peer = null
	mode = ""
	phase = ""
	my_slot = 0
	players.clear()
	race_config.clear()
	_cars.clear()
	_remote.clear()
	_ready = false
	status = ""
	error_text = ""
	ping_ms = -1
	_tick = 0
	_send_accum = 0.0
	_ping_accum = 0.0
	_connect_left = 0.0


func is_active() -> bool:
	return _peer != null and _peer.is_active()


func is_host_game() -> bool:
	return mode == "host"


func in_race() -> bool:
	return phase == "race" and is_active()


func in_lobby() -> bool:
	return phase == "lobby" and is_active()


func can_start() -> bool:
	if mode != "host" or phase != "lobby" or players.size() < 2:
		return false
	return bool(players[1].get("ready", false))


func set_ready(value: bool) -> void:
	_ready = value
	if my_slot >= 0 and my_slot < players.size():
		players[my_slot]["ready"] = value
	if mode == "client" and is_active():
		_send(NetCodec.encode_ready(value), true)
	lobby_changed.emit()


func is_ready() -> bool:
	return _ready


## Host starts the race: normalizes the config, sends it to the client and
## tells the menu to switch into scenes/main.tscn on both peers. The caller
## owns the saved settings (LanPanel), so this class stays UI-free.
func start_race(config: Dictionary) -> bool:
	if not can_start():
		return false
	race_config = {
		"track": str(config.get("track", "endurance_run")),
		"laps": clampi(int(config.get("laps", 5)), 1, 99),
		"difficulty": str(config.get("difficulty", "pro")),
		"tyre": str(config.get("tyre", "medium")),
		"weather": str(config.get("weather", "dry")),
		"qualifying": bool(config.get("qualifying", false)),
		"pit_stops": bool(config.get("pit_stops", false)),
		"dynamic_weather": bool(config.get("dynamic_weather", true)),
		"ai_count": clampi(int(config.get("ai_count", 6)), 0, 6),
		"seed": randi_range(1, 2147483647),
	}
	phase = "race"
	_send(NetCodec.encode_start(race_config), true)
	race_started.emit(race_config)
	lobby_changed.emit()
	return true


func end_race() -> void:
	close()
	lobby_changed.emit()


# ---------------------------------------------------------------- packets


func _wire() -> void:
	_peer.packet_received.connect(_on_packet)
	_peer.remote_connected.connect(_on_remote_connected)
	_peer.remote_disconnected.connect(_on_remote_disconnected)
	_peer.connected_to_host.connect(_on_connected)
	_peer.connect_failed.connect(_on_connect_failed)
	_peer.host_disconnected.connect(_on_host_lost)


func _on_packet(data: PackedByteArray, _channel: int, from_id: int) -> void:
	if data.is_empty():
		return
	match data[0]:
		NetCodec.MSG_HELLO:
			_host_got_hello(data, from_id)
		NetCodec.MSG_WELCOME:
			_client_got_welcome(data)
		NetCodec.MSG_PLAYER_LIST:
			players = NetCodec.decode_player_list(data)
			lobby_changed.emit()
		NetCodec.MSG_READY:
			_host_got_ready()
		NetCodec.MSG_START:
			_client_got_start(data)
		NetCodec.MSG_DENIED:
			_client_denied(NetCodec.decode_denied(data))
		NetCodec.MSG_RACE_STATE:
			_got_race_state(data)
		NetCodec.MSG_PING:
			if mode == "host" and from_id > 0 and _peer != null:
				_peer.send_to(from_id, NetCodec.encode_pong(NetCodec.decode_ping(data)), false)
		NetCodec.MSG_PONG:
			if mode == "client":
				ping_ms = Time.get_ticks_msec() - NetCodec.decode_pong(data)


func _on_remote_connected(_id: int) -> void:
	if mode == "host" and phase == "lobby":
		status = "CLIENT CONNECTED - HANDSHAKE"
		lobby_changed.emit()


func _on_remote_disconnected(_id: int) -> void:
	if mode != "host":
		return
	if phase == "race":
		opponent_left.emit()
		return
	players = [{"slot": 0, "name": my_name, "ready": true}]
	status = "WAITING FOR PLAYER"
	lobby_changed.emit()


func _on_connected() -> void:
	if mode != "client":
		return
	status = "HANDSHAKE"
	_send(
		NetCodec.encode_hello(NetCodec.PROTOCOL_VERSION, randi_range(1, 2147483647), my_name), true
	)


func _on_connect_failed() -> void:
	if mode != "client":
		return
	close()
	error_text = "HOST NOT FOUND"
	connection_failed.emit(error_text)
	lobby_changed.emit()


func _on_host_lost() -> void:
	if mode != "client":
		return
	close()
	error_text = "HOST LEFT"
	opponent_left.emit()
	lobby_changed.emit()


func _host_got_hello(data: PackedByteArray, from_id: int) -> void:
	if mode != "host" or _peer == null:
		return
	if players.size() >= 2:
		_peer.send_to(from_id, NetCodec.encode_denied("LOBBY FULL"), true)
		return
	var hello := NetCodec.decode_hello(data)
	if int(hello.proto) != NetCodec.PROTOCOL_VERSION:
		_peer.send_to(from_id, NetCodec.encode_denied("VERSION MISMATCH"), true)
		return
	var slot := 1
	players.append({"slot": slot, "name": str(hello.name), "ready": false})
	_peer.send_to(
		from_id,
		NetCodec.encode_welcome(
			slot,
			int(hello.token),
			1,
			clampi(int(race_config.get("laps", 0)), 0, 99),
			str(race_config.get("track", ""))
		),
		true
	)
	status = "%s JOINED" % str(hello.name)
	_publish_players()


func _client_got_welcome(data: PackedByteArray) -> void:
	if mode != "client":
		return
	var welcome := NetCodec.decode_welcome(data)
	my_slot = int(welcome.slot)
	phase = "lobby"
	status = "CONNECTED"
	error_text = ""
	lobby_changed.emit()


func _host_got_ready() -> void:
	if mode != "host":
		return
	for player: Dictionary in players:
		if int(player.get("slot", 0)) != 0:
			player["ready"] = true
	_publish_players()


func _client_got_start(data: PackedByteArray) -> void:
	if mode != "client":
		return
	race_config = NetCodec.decode_start(data)
	phase = "race"
	status = ""
	lobby_changed.emit()
	race_started.emit(race_config)


func _client_denied(reason: String) -> void:
	if mode != "client":
		return
	close()
	error_text = reason
	connection_failed.emit(reason)
	lobby_changed.emit()


func _publish_players() -> void:
	if mode != "host" or _peer == null:
		return
	_send(NetCodec.encode_player_list(players), true)
	lobby_changed.emit()


# ---------------------------------------------------------------- race


## Called by the race scene after spawning: local index 0 = own car,
## 1..6 = AI, 7 = the remote player's ghost (same layout on both peers).
func register_car(local_index: int, car: Car) -> void:
	_cars[_net_id(local_index)] = car


func clear_race() -> void:
	_cars.clear()
	_remote.clear()
	_tick = 0
	_send_accum = 0.0
	_ping_accum = 0.0


## Remote cars are visual/physics-free: their transform is driven by packets,
## they never collide and their own physics scripts are switched off.
func prepare_ghost(car: Car) -> void:
	car.freeze = true
	car.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	car.collision_layer = 0
	car.collision_mask = 0
	car.process_mode = Node.PROCESS_MODE_DISABLED


## Speed of a ghost car for the race session (hazard detection, AI context).
## Locally simulated cars simply use their physics velocity.
func speed_for(local_index: int, fallback: float) -> float:
	if not in_race():
		return fallback
	var rec: Dictionary = _remote.get(local_index, {})
	if rec.is_empty():
		return fallback
	return float(rec.get("speed", fallback))


func _send_state() -> void:
	if not in_race() or _cars.is_empty():
		return
	var list: Array = []
	if is_host_game():
		for i in range(7):  # own car + six AI
			_append_state(list, i)
	else:
		_append_state(list, 0)
	if not list.is_empty() and _peer != null:
		_send(NetCodec.encode_race_state(_tick, list), false)
	_tick += 1


func _append_state(list: Array, local_index: int) -> void:
	var car: Car = _cars.get(_net_id(local_index))
	if car == null:
		return
	var xf := car.global_transform
	(
		list
		. append(
			{
				"id": _net_id(local_index),
				"pos": xf.origin,
				"euler": xf.basis.get_euler(),
				"vel": car.linear_velocity,
			}
		)
	)


func _got_race_state(data: PackedByteArray) -> void:
	if not in_race():
		return
	var snap := NetCodec.decode_race_state(data)
	for entry: Dictionary in snap.cars:
		var id := int(entry.get("id", -1))
		if id == my_slot or not _cars.has(id):
			continue
		var pos: Vector3 = entry["pos"]
		var euler: Vector3 = entry["euler"]
		var vel: Vector3 = entry["vel"]
		_remote[_local_index(id)] = {
			"transform": Transform3D(Basis.from_euler(euler), pos),
			"vel": vel,
			"speed": float(entry.get("speed", 0.0)),
			"stamp": Time.get_ticks_msec(),
		}


func _interpolate(delta: float) -> void:
	var weight := 1.0 - exp(-delta * 18.0)
	for local_index: int in _remote:
		var car: Car = _cars.get(_net_id(local_index))
		if car == null:
			continue
		var rec: Dictionary = _remote[local_index]
		var target: Transform3D = rec.transform
		var age := minf(float(Time.get_ticks_msec() - int(rec.stamp)) / 1000.0, 0.15)
		target.origin += (rec.vel as Vector3) * age
		car.global_transform = car.global_transform.interpolate_with(target, weight)


func _net_id(local_index: int) -> int:
	if local_index == 0:
		return my_slot
	if local_index <= 6:
		return local_index + 1
	return 1 - my_slot


func _local_index(net_id: int) -> int:
	if net_id == my_slot:
		return 0
	if net_id >= 2:
		return net_id - 1
	return 7


func _send(data: PackedByteArray, reliable: bool) -> void:
	if _peer != null:
		_peer.send(data, reliable)
