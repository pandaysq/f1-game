class_name LanPanel
extends Control
## LAN lobby (0.16.0): host or join a friend on the same Wi-Fi, pick READY
## and start a two-player race with six AI cars. The host owns the race
## settings (track/laps/difficulty/weather/tyre from Race Setup); qualifying
## and pit stops are off in this lite mode. Networking lives in NetSession.
##
## QA hook: APEX_LAN_AUTO=host|join drives the lobby without clicks (used by
## the two-instance headless smoke on localhost).

const PORT := NetCodec.DEFAULT_PORT

var _status_label: Label
var _players_label: Label
var _ip_label: Label
var _settings_label: Label
var _address_edit: LineEdit
var _host_box: VBoxContainer
var _join_box: VBoxContainer
var _lobby_box: VBoxContainer
var _start_button: Button
var _ready_button: Button


func _init() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	visible = false

	var dim := ColorRect.new()
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0.02, 0.02, 0.04, 0.92)
	add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(660, 600)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	center.add_child(scroll)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	box.custom_minimum_size = Vector2(640, 0)
	scroll.add_child(box)

	var title := Label.new()
	title.text = "LAN MULTIPLAYER"
	title.add_theme_font_override("font", F1Theme.font("black"))
	title.add_theme_font_size_override("font_size", 38)
	title.add_theme_color_override("font_color", F1Theme.RED)
	box.add_child(title)

	var subtitle := Label.new()
	subtitle.text = "TWO DRIVERS + SIX AI ON THE SAME WI-FI"
	subtitle.add_theme_font_override("font", F1Theme.font("semibold"))
	subtitle.add_theme_font_size_override("font_size", 16)
	subtitle.add_theme_color_override("font_color", F1Theme.TEXT_DIM)
	box.add_child(subtitle)

	_settings_label = _styled(16, "semibold", F1Theme.TEXT_DIM)
	box.add_child(_settings_label)

	# The host needs the address while waiting in the lobby, so the IP lives
	# outside the host/join boxes (0.16.0 QA catch).
	_ip_label = _styled(16, "semibold", F1Theme.TEXT_DIM)
	box.add_child(_ip_label)

	_host_box = VBoxContainer.new()
	_host_box.add_theme_constant_override("separation", 6)
	box.add_child(_host_box)
	var host_btn := F1Theme.button("HOST GAME", 28, Vector2(380, 54))
	host_btn.pressed.connect(_host)
	_host_box.add_child(host_btn)

	_join_box = VBoxContainer.new()
	_join_box.add_theme_constant_override("separation", 6)
	box.add_child(_join_box)
	var join_caption := _styled(16, "bold", F1Theme.TEXT_DIM)
	join_caption.text = "JOIN: HOST IP ADDRESS"
	_join_box.add_child(join_caption)
	var join_row := HBoxContainer.new()
	join_row.add_theme_constant_override("separation", 10)
	_join_box.add_child(join_row)
	_address_edit = LineEdit.new()
	_address_edit.text = "127.0.0.1"
	_address_edit.placeholder_text = "192.168.0.10"
	_address_edit.custom_minimum_size = Vector2(330, 48)
	_address_edit.add_theme_font_override("font", F1Theme.font("semibold"))
	_address_edit.add_theme_font_size_override("font_size", 22)
	_address_edit.add_theme_color_override("font_color", Color.WHITE)
	_address_edit.add_theme_color_override("caret_color", F1Theme.RED)
	_address_edit.text_submitted.connect(func(_text: String) -> void: _join())
	join_row.add_child(_address_edit)
	var join_btn := F1Theme.button("JOIN", 24, Vector2(150, 48))
	join_btn.pressed.connect(_join)
	join_row.add_child(join_btn)

	_lobby_box = VBoxContainer.new()
	_lobby_box.add_theme_constant_override("separation", 6)
	box.add_child(_lobby_box)
	var lobby_caption := _styled(16, "bold", F1Theme.TEXT_DIM)
	lobby_caption.text = "DRIVERS"
	_lobby_box.add_child(lobby_caption)
	_players_label = _styled(18, "semibold", Color.WHITE)
	_players_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_lobby_box.add_child(_players_label)
	_start_button = F1Theme.button("START RACE", 26, Vector2(320, 50))
	_start_button.pressed.connect(_start)
	_lobby_box.add_child(_start_button)
	_ready_button = F1Theme.button("READY", 24, Vector2(320, 48))
	_ready_button.pressed.connect(_toggle_ready)
	_lobby_box.add_child(_ready_button)

	_status_label = _styled(16, "regular", Color.WHITE)
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_label.custom_minimum_size = Vector2(620, 44)
	box.add_child(_status_label)

	box.add_child(F1Theme.back_row(_close, 24, Vector2(320, 46)))

	NetSession.lobby_changed.connect(_refresh)
	NetSession.connection_failed.connect(func(_reason: String) -> void: _refresh())
	_refresh()


func _ready() -> void:
	match OS.get_environment("APEX_LAN_AUTO"):
		"host":
			_host()
		"join":
			_address_edit.text = "127.0.0.1"
			_join()


func open() -> void:
	_refresh()
	visible = true


func _unhandled_input(event: InputEvent) -> void:
	if visible and event.is_action_pressed("ui_cancel"):
		_close()
		get_viewport().set_input_as_handled()


func _close() -> void:
	Sfx.back()
	if not NetSession.in_race():
		NetSession.close()
	hide()
	_refresh()


func _host() -> void:
	var err := NetSession.host_game(PORT, "HOST")
	if err != OK:
		_refresh()


func _join() -> void:
	var address := _address_edit.text.strip_edges()
	if address.is_empty():
		NetSession.error_text = "ENTER THE HOST IP"
		_refresh()
		return
	NetSession.join_game(address, PORT, "PLAYER 2")
	_refresh()


func _start() -> void:
	var race := Settings.race
	if not (
		NetSession
		. start_race(
			{
				"track": str(race.get("track", Settings.DEFAULT_TRACK)),
				"laps": int(race.get("laps", 5)),
				"difficulty": str(race.get("difficulty", "pro")),
				"tyre": TyreCompound.sanitize(str(race.get("tyre", "medium"))),
				"weather": WeatherState.sanitize(str(race.get("weather", "dry"))),
				"qualifying": false,
				"pit_stops": false,
				"dynamic_weather": bool(race.get("dynamic_weather", true)),
				"ai_count": 6,
			}
		)
	):
		NetSession.error_text = "WAIT FOR THE OTHER DRIVER TO READY UP"
	else:
		NetSession.error_text = ""
	_refresh()


func _toggle_ready() -> void:
	NetSession.error_text = ""
	NetSession.set_ready(not NetSession.is_ready())


func _refresh() -> void:
	if _status_label == null:
		return
	var connected := NetSession.phase == "lobby" or NetSession.phase == "race"
	var lobby := NetSession.phase == "lobby"
	_host_box.visible = NetSession.mode == "" or NetSession.mode == "host" and not connected
	_join_box.visible = NetSession.mode == "" or NetSession.mode == "client" and not connected
	_lobby_box.visible = lobby
	_start_button.visible = NetSession.mode == "host"
	_start_button.disabled = not NetSession.can_start()
	_ready_button.visible = NetSession.mode == "client"
	_ready_button.text = "READY" if NetSession.is_ready() else "NOT READY"
	_ready_button.add_theme_color_override(
		"font_color", Color(0.35, 0.95, 0.45) if NetSession.is_ready() else F1Theme.TEXT_DIM
	)
	_settings_label.text = _settings_text()
	_ip_label.visible = NetSession.mode != "client"
	_ip_label.text = "YOUR IP: %s   PORT: %d" % [_local_ip(), PORT]
	_players_label.text = _players_text() if lobby else ""
	var auto := OS.get_environment("APEX_LAN_AUTO")
	if auto == "host" and NetSession.can_start():
		_start()
	elif auto == "join" and NetSession.phase == "lobby" and not NetSession.is_ready():
		_toggle_ready()
	if not NetSession.error_text.is_empty():
		_status_label.text = NetSession.error_text
		_status_label.add_theme_color_override("font_color", F1Theme.YELLOW)
	elif not NetSession.status.is_empty():
		var ping := ""
		if NetSession.ping_ms >= 0 and NetSession.mode == "client":
			ping = "   %d MS" % NetSession.ping_ms
		_status_label.text = NetSession.status + ping
		_status_label.add_theme_color_override("font_color", F1Theme.TEXT_DIM)
	elif NetSession.mode == "":
		_status_label.text = "HOST ON ONE DEVICE, JOIN FROM THE OTHER."
		_status_label.add_theme_color_override("font_color", F1Theme.TEXT_DIM)
	else:
		_status_label.text = ""


func _players_text() -> String:
	var lines: Array[String] = []
	for player: Dictionary in NetSession.players:
		var slot := int(player.get("slot", 0))
		var you := "  (YOU)" if slot == NetSession.my_slot else ""
		var ready := "  READY" if bool(player.get("ready", false)) else "  WAITING"
		lines.append("P%d   %s%s%s" % [slot + 1, str(player.get("name", "")), you, ready])
	return "\n".join(lines)


func _settings_text() -> String:
	var race := Settings.race
	var track := str(race.get("track", Settings.DEFAULT_TRACK))
	var name := track.replace("_", " ").to_upper()
	return (
		"%s  ·  %d LAPS  ·  %s  ·  %s"
		% [
			name,
			int(race.get("laps", 5)),
			str(race.get("difficulty", "pro")).to_upper(),
			str(race.get("weather", "dry")).to_upper(),
		]
	)


func _local_ip() -> String:
	for address: String in IP.get_local_addresses():
		if address.contains(":"):
			continue
		if address.begins_with("127.") or address == "0.0.0.0":
			continue
		if address.begins_with("10.") or address.begins_with("192.168."):
			return address
		if address.begins_with("172."):
			var second := int(address.get_slice(".", 1))
			if second >= 16 and second <= 31:
				return address
	return "CHECK WI-FI"


func _styled(size: int, weight: String, color: Color) -> Label:
	var label := Label.new()
	label.add_theme_font_override("font", F1Theme.font(weight))
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	return label
