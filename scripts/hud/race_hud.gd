# gdlint: disable=max-file-lines
class_name RaceHud
extends CanvasLayer
## Race HUD (0.9.0 restyle): F1-TV-look UI — position tower with the driver
## tag chip, active-aero + overtake badges (0.12.0), tyre icon row, compound +
## weather chips (0.10.0), speed+gear strip, live standings
## tower with per-driver bar colors and 3-letter tags, start lights, icon
## flash messages and a proper race-result screen. "///" text separators and
## AI<N> labels are gone: DriverRoster names every grid slot, F1Theme.sep
## replaces string dividers. Big elements sit in corners so thumbs do not
## cover them on phones.

signal pit_requested_changed(requested: bool)
signal compound_picked(compound: String)

var start_lights: StartLights

var _car: Car
var _session: RaceSession
var _car_index := 0
var _weather := "dry"

var _pos_label: Label
var _lap_label: Label
var _aero_badge: PanelContainer
var _aero_label: Label
var _aero_state := ""
var _ot_badge: PanelContainer
var _ot_label: Label
var _ot_bar: ProgressBar
var _ot_state := -1
var _ot_frac := -1.0
var _tyre_icon: TextureRect
var _tyre_icon_name := ""
var _tyre_label: Label
var _fuel_label: Label
var _damage_label: Label
var _fuel_text := ""
var _damage_text := ""
var _weather_icon: TextureRect
var _weather_label: Label
var _weather_forecast: Label
var _weather_kind_shown := ""
var _speed_label: Label
var _gear_label: Label
var _message_box: HBoxContainer
var _message_icon: TextureRect
var _message_label: Label
var _message_sub: Label
var _message_tween: Tween
var _flag_banner: PanelContainer
var _flag_label: Label
var _standings_box: VBoxContainer
var _hud_column: VBoxContainer  # tower column: standings + pit panel (no overlap)
var _standings_rows: Dictionary = {}  # car_index -> {pos, gap} labels
var _last_order: Array = []
var _gap_next_ms := 0  # gap column refresh gate (audit: dirty-check, 4 Hz)
var _hud_next_ms := 0  # per-frame HUD refresh gate (0.10.2, ~15 Hz)
var _results_root: Control
var _minimap: MiniMap
var _cars: Array = []
# Pit panel (0.14.0): compound choice + request button, shown only when the
# race enforces a stop (track has a pit lane and the setting is on).
var _pit_panel: PanelContainer
var _pit_button: Button
var _pit_status: Label
var _pit_compound_buttons: Dictionary = {}
var _pit_compound_styles: Dictionary = {}
var _pit_compound := "medium"
var _pit_requested := false
var _compound_chip_style: StyleBoxFlat
var _compound_chip_letter: Label
var _compound_chip_node: PanelContainer
var _compound_state := ""
var _driver_tags: Dictionary = {}
var _driver_names: Dictionary = {}
var _driver_colors: Dictionary = {}


func _init(
	car: Car,
	session: RaceSession,
	car_index: int,
	weather: String = WeatherState.DEFAULT_TYPE,
) -> void:
	_car = car
	_session = session
	_car_index = car_index
	_weather = weather

	# top-left tower: position + driver tag / lap / DRS badge + tyre
	var tower := PanelContainer.new()
	tower.add_theme_stylebox_override("panel", F1Theme.panel_style())
	tower.position = Vector2(24, 24)
	add_child(tower)
	var tower_box := VBoxContainer.new()
	tower_box.add_theme_constant_override("separation", 4)
	tower.add_child(tower_box)
	var pos_row := HBoxContainer.new()
	pos_row.add_theme_constant_override("separation", 12)
	tower_box.add_child(pos_row)
	_pos_label = _styled_label(38, "black", Color.WHITE)
	pos_row.add_child(_pos_label)
	var chip := PanelContainer.new()
	var chip_style := F1Theme.panel_style(Color(1, 1, 1, 0.06), _roster_color(car_index))
	chip_style.content_margin_left = 10.0
	chip_style.content_margin_right = 12.0
	chip_style.content_margin_top = 2.0
	chip_style.content_margin_bottom = 2.0
	chip.add_theme_stylebox_override("panel", chip_style)
	chip.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	pos_row.add_child(chip)
	var tag_label := _styled_label(18, "bold", Color.WHITE)
	tag_label.text = _roster_tag(car_index)
	chip.add_child(tag_label)
	_lap_label = _styled_label(20, "semibold", F1Theme.TEXT_DIM)
	tower_box.add_child(_lap_label)
	var status_row := HBoxContainer.new()
	status_row.add_theme_constant_override("separation", 14)
	tower_box.add_child(status_row)
	# Active aero badge: CORNER (loaded) / STRAIGHT (low drag) — automatic.
	_aero_badge = PanelContainer.new()
	var aero_style := StyleBoxFlat.new()
	aero_style.bg_color = Color(0.36, 0.36, 0.4, 0.7)
	aero_style.skew = Vector2(-0.35, 0)
	aero_style.content_margin_left = 12.0
	aero_style.content_margin_right = 12.0
	aero_style.content_margin_top = 2.0
	aero_style.content_margin_bottom = 2.0
	_aero_badge.add_theme_stylebox_override("panel", aero_style)
	status_row.add_child(_aero_badge)
	_aero_label = _styled_label(16, "bold", Color(1, 1, 1, 0.45))
	_aero_label.text = "CORNER"
	_aero_badge.add_child(_aero_label)
	# Overtake badge with the 0.5 MJ battery bar: dim = no attack window,
	# yellow = armed, green = boosting.
	_ot_badge = PanelContainer.new()
	var ot_style := StyleBoxFlat.new()
	ot_style.bg_color = Color(0.36, 0.36, 0.4, 0.7)
	ot_style.skew = Vector2(-0.35, 0)
	ot_style.content_margin_left = 10.0
	ot_style.content_margin_right = 10.0
	ot_style.content_margin_top = 2.0
	ot_style.content_margin_bottom = 3.0
	_ot_badge.add_theme_stylebox_override("panel", ot_style)
	status_row.add_child(_ot_badge)
	var ot_box := VBoxContainer.new()
	ot_box.add_theme_constant_override("separation", 2)
	_ot_badge.add_child(ot_box)
	_ot_label = _styled_label(14, "bold", Color(1, 1, 1, 0.45))
	_ot_label.text = "OT"
	ot_box.add_child(_ot_label)
	_ot_bar = ProgressBar.new()
	_ot_bar.show_percentage = false
	_ot_bar.max_value = 1.0
	_ot_bar.custom_minimum_size = Vector2(46, 4)
	var ot_bar_bg := StyleBoxFlat.new()
	ot_bar_bg.bg_color = Color(1, 1, 1, 0.14)
	ot_bar_bg.set_corner_radius_all(2)
	_ot_bar.add_theme_stylebox_override("background", ot_bar_bg)
	var ot_bar_fill := StyleBoxFlat.new()
	ot_bar_fill.bg_color = Color(1, 1, 1, 0.45)
	ot_bar_fill.set_corner_radius_all(2)
	_ot_bar.add_theme_stylebox_override("fill", ot_bar_fill)
	ot_box.add_child(_ot_bar)
	var tyre_row := HBoxContainer.new()
	tyre_row.add_theme_constant_override("separation", 7)
	status_row.add_child(tyre_row)
	_tyre_icon = UiIcons.icon("car-wheel", 18, F1Theme.TEXT_DIM)
	tyre_row.add_child(_tyre_icon)
	_tyre_label = _styled_label(16, "semibold", F1Theme.TEXT_DIM)
	_tyre_label.text = "100%"
	tyre_row.add_child(_tyre_label)
	status_row.add_child(_compound_chip())
	_weather_icon = UiIcons.icon(WeatherState.icon(_weather), 16, Color(0.62, 0.72, 0.92))
	status_row.add_child(_weather_icon)
	_weather_label = _styled_label(13, "semibold", F1Theme.TEXT_DIM)
	_weather_label.text = WeatherState.label(_weather)
	_weather_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	status_row.add_child(_weather_label)
	_weather_kind_shown = WeatherState.sanitize(_weather)
	_weather_forecast = _styled_label(13, "bold", F1Theme.YELLOW)
	_weather_forecast.visible = false
	_weather_forecast.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	status_row.add_child(_weather_forecast)
	# condition row (0.18.0): fuel load + damage summary, hidden when unused.
	var cond_row := HBoxContainer.new()
	cond_row.add_theme_constant_override("separation", 12)
	tower_box.add_child(cond_row)
	_fuel_label = _styled_label(14, "bold", F1Theme.TEXT_DIM)
	cond_row.add_child(_fuel_label)
	_damage_label = _styled_label(14, "semibold", F1Theme.YELLOW)
	_damage_label.visible = false
	cond_row.add_child(_damage_label)

	# bottom-left strip: speed + gear
	var strip := PanelContainer.new()
	strip.add_theme_stylebox_override("panel", F1Theme.panel_style())
	strip.anchor_left = 0.5
	strip.anchor_right = 0.5
	strip.anchor_top = 1.0
	strip.anchor_bottom = 1.0
	strip.offset_left = -100.0
	strip.offset_right = 100.0
	strip.offset_top = -110.0
	strip.offset_bottom = -18.0
	strip.grow_horizontal = Control.GROW_DIRECTION_BOTH
	strip.grow_vertical = Control.GROW_DIRECTION_BEGIN
	add_child(strip)
	var strip_box := HBoxContainer.new()
	strip_box.add_theme_constant_override("separation", 18)
	strip.add_child(strip_box)
	_speed_label = _styled_label(64, "black", Color.WHITE)
	strip_box.add_child(_speed_label)
	var unit_box := VBoxContainer.new()
	unit_box.add_theme_constant_override("separation", 0)
	strip_box.add_child(unit_box)
	var unit := _styled_label(18, "semibold", F1Theme.TEXT_DIM)
	unit.text = "km/h"
	unit_box.add_child(unit)
	_gear_label = _styled_label(34, "black", F1Theme.YELLOW)
	_gear_label.text = "N"
	unit_box.add_child(_gear_label)

	# standings tower under the HUD tower: one slab per driver (0.9.0).
	# The pit panel lives in the same column, below the standings, so the
	# request controls can never cover the leaderboard on a phone.
	_hud_column = VBoxContainer.new()
	_hud_column.add_theme_constant_override("separation", 10)
	_hud_column.position = Vector2(24, 204)
	add_child(_hud_column)
	_standings_box = VBoxContainer.new()
	_standings_box.add_theme_constant_override("separation", 3)
	_hud_column.add_child(_standings_box)
	_build_pit_panel()

	_message_box = HBoxContainer.new()
	_message_box.anchor_left = 0.5
	_message_box.anchor_right = 0.5
	_message_box.offset_left = -340.0
	_message_box.offset_right = 340.0
	_message_box.offset_top = 248.0
	_message_box.offset_bottom = 308.0
	_message_box.grow_vertical = Control.GROW_DIRECTION_END
	_message_box.alignment = BoxContainer.ALIGNMENT_CENTER
	_message_box.add_theme_constant_override("separation", 12)
	add_child(_message_box)
	_message_icon = UiIcons.icon("flag", 34, Color.WHITE)
	_message_icon.visible = false
	_message_box.add_child(_message_icon)
	_message_label = _styled_label(34, "black", Color.WHITE)
	_message_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	_message_label.add_theme_constant_override("outline_size", 8)
	_message_box.add_child(_message_label)
	_message_sub = _styled_label(20, "semibold", F1Theme.TEXT_DIM)
	_message_sub.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_message_box.add_child(_message_sub)

	start_lights = StartLights.new()
	start_lights.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	start_lights.anchor_left = 0.5
	start_lights.anchor_right = 0.5
	start_lights.offset_left = -220
	start_lights.offset_right = 220
	start_lights.offset_top = 110
	add_child(start_lights)
	_build_flag_banner()
	_build_results_screen()


func _process(_delta: float) -> void:
	var now_ms := Time.get_ticks_msec()
	if now_ms < _hud_next_ms:
		return
	_hud_next_ms = now_ms + 66
	var speed_kmh := _car.linear_velocity.length() * 3.6
	_speed_label.text = "%d" % int(speed_kmh)
	_gear_label.text = "R" if _car.powertrain.gear == 0 else str(_car.powertrain.gear)
	var pos := _session.position_of(_car_index)
	_pos_label.text = "P%d" % pos
	var lap := clampi(_session.laps_completed[_car_index] + 1, 1, _session.total_laps)
	_lap_label.text = "LAP %d/%d" % [lap, _session.total_laps]
	_update_aero()
	_update_overtake()
	_update_tyre()
	_update_condition()
	_update_pit_panel()
	_update_standings()
	if _minimap != null:
		var positions: Array[Vector3] = []
		for c in _cars:
			positions.append((c as Car).global_transform.origin)
		_minimap.update_positions(positions)


## Active aero badge: dim "CORNER", green "STRAIGHT" when the wing is open.
func _update_aero() -> void:
	var straight := _car.aero_mode == "straight"
	var state := "straight" if straight else "corner"
	if state == _aero_state:
		return
	_aero_state = state
	_aero_label.text = "STRAIGHT" if straight else "CORNER"
	var sb: StyleBoxFlat = _aero_badge.get_theme_stylebox("panel")
	if straight:
		sb.bg_color = Color(0.2, 0.95, 0.35)
		_aero_label.add_theme_color_override("font_color", F1Theme.DARK)
	else:
		sb.bg_color = Color(0.36, 0.36, 0.4, 0.7)
		_aero_label.add_theme_color_override("font_color", Color(1, 1, 1, 0.45))


## Overtake badge: dim slab, yellow when armed, green while boosting; the
## thin bar is the remaining 0.5 MJ battery.
func _update_overtake() -> void:
	var state := 2 if _car.overtake_active else (1 if _car.overtake_ready() else 0)
	if state != _ot_state:
		_ot_state = state
		var sb: StyleBoxFlat = _ot_badge.get_theme_stylebox("panel")
		var fill: StyleBoxFlat = _ot_bar.get_theme_stylebox("fill")
		match state:
			1:
				sb.bg_color = F1Theme.YELLOW
				_ot_label.add_theme_color_override("font_color", F1Theme.DARK)
				fill.bg_color = F1Theme.DARK
			2:
				sb.bg_color = Color(0.2, 0.95, 0.35)
				_ot_label.add_theme_color_override("font_color", F1Theme.DARK)
				fill.bg_color = F1Theme.DARK
			_:
				sb.bg_color = Color(0.36, 0.36, 0.4, 0.7)
				_ot_label.add_theme_color_override("font_color", Color(1, 1, 1, 0.45))
				fill.bg_color = Color(1, 1, 1, 0.45)
	var frac := _car.overtake_frac()
	if absf(frac - _ot_frac) > 0.01:
		_ot_frac = frac
		_ot_bar.value = frac


## Tyre readout: wheel icon while fresh, worn icon + color code when used up.
func _update_tyre() -> void:
	_refresh_compound_chip()
	var tyre_pct := int(round((1.0 - _car.tire_wear_avg()) * 100.0))
	_tyre_label.text = "%d%%" % tyre_pct
	var wanted := "car-wheel" if tyre_pct >= 92 else "flat-tire"
	if wanted != _tyre_icon_name:
		_tyre_icon_name = wanted
		_tyre_icon.texture = UiIcons.texture(wanted)
	var color := F1Theme.TEXT_DIM
	if tyre_pct < 80:
		color = Color(1.0, 0.45, 0.1)
	elif tyre_pct < 92:
		color = F1Theme.YELLOW
	_tyre_label.add_theme_color_override("font_color", color)
	_tyre_icon.modulate = color


## Fuel + damage readout (0.18.0): fuel percentage (yellow low, red empty),
## damage percentages only when a component actually took a hit.
func _update_condition() -> void:
	var show_fuel := _car.fuel_enabled and _car.fuel_per_meter > 0.0
	_fuel_label.visible = show_fuel
	if show_fuel:
		var pct := int(round(_car.fuel_frac() * 100.0))
		var text := "NO FUEL" if _car.fuel_empty() else "FUEL %d%%" % pct
		var color := F1Theme.TEXT_DIM
		if _car.fuel_empty():
			color = F1Theme.RED
		elif pct <= 25:
			color = F1Theme.YELLOW
		if text != _fuel_text:
			_fuel_text = text
			_fuel_label.text = text
		_fuel_label.add_theme_color_override("font_color", color)
	var parts: Array[String] = []
	if _car.damage_front_wing > 0.005:
		parts.append("WING %d%%" % int(round(_car.damage_front_wing * 100.0)))
	if _car.damage_floor > 0.005:
		parts.append("FLOOR %d%%" % int(round(_car.damage_floor * 100.0)))
	if _car.damage_suspension > 0.005:
		parts.append("SUSP %d%%" % int(round(_car.damage_suspension * 100.0)))
	var dmg_text := "DMG " + " ".join(parts) if not parts.is_empty() else ""
	_damage_label.visible = not dmg_text.is_empty()
	if dmg_text != _damage_text:
		_damage_text = dmg_text
		_damage_label.text = dmg_text
	var worst := maxf(_car.damage_front_wing, maxf(_car.damage_floor, _car.damage_suspension))
	_damage_label.add_theme_color_override(
		"font_color", F1Theme.RED if worst > 0.5 else F1Theme.YELLOW
	)


## Live weather readout (0.19.0): current kind icon/label + forecast string.
func set_weather_dynamic(kind: String, forecast: String) -> void:
	var k := WeatherState.sanitize(kind)
	if k != _weather_kind_shown:
		_weather_kind_shown = k
		_weather_icon.texture = UiIcons.texture(WeatherState.icon(k))
		_weather_label.text = WeatherState.label(k)
		_weather_icon.modulate = (
			Color(0.62, 0.72, 0.92) if WeatherState.wetness(k) > 0.0 else F1Theme.TEXT_DIM
		)
	_weather_forecast.text = forecast
	_weather_forecast.visible = not forecast.is_empty()


## Live standings: one slab per driver — pos, bar color, tag, lap count.
## Rows are built once per car and re-ordered with move_child when the
## order changes (audit A3 — freeing and recreating the slabs mid-fight
## caused frame hitches). Gap texts refresh on a 4 Hz dirty-checked gate
## instead of every frame.
func _update_standings() -> void:
	var order := _session.positions()
	if order != _last_order:
		_last_order = order.duplicate()
		_apply_standings_order(order)
	var now := Time.get_ticks_msec()
	if now < _gap_next_ms:
		return
	_gap_next_ms = now + 250
	for rank in range(order.size()):
		var i: int = order[rank]
		var row: Dictionary = _standings_rows.get(i, {})
		if row.is_empty():
			continue
		var text := _gap_text(i, rank)
		var gap_label := row["gap"] as Label
		if gap_label.text != text:
			gap_label.text = text
		var penalized := _session.total_penalty(i) > 0.0
		gap_label.add_theme_color_override(
			"font_color", F1Theme.YELLOW if penalized else F1Theme.TEXT_DIM
		)


## Puts an existing row node into its rank slot and refreshes the pos
## label. Rows are keyed by car index, so re-ordering is a move_child.
func _apply_standings_order(order: Array) -> void:
	_ensure_standings_rows()
	for rank in range(order.size()):
		var i: int = order[rank]
		var row: Dictionary = _standings_rows.get(i, {})
		if row.is_empty():
			continue
		var node: Node = row["node"]
		if node.get_index() != rank:
			_standings_box.move_child(node, rank)
		(row["pos"] as Label).text = "P%d" % (rank + 1)


## Broadcast gap column (0.10.0): LEADER on P1, "L2" when laps down,
## otherwise the live interval to the car directly ahead.
func _gap_text(car_index: int, rank: int) -> String:
	var text := ""
	if rank == 0:
		text = "LEADER"
	else:
		var behind := _session.laps_behind(car_index)
		if behind > 0:
			text = "L%d" % behind
		else:
			text = "+%.1f" % _session.interval_ahead_s(rank)
	var penalty := _session.total_penalty(car_index)
	if penalty > 0.0:
		text += " +%ds" % int(round(penalty))
	return text


## Tyre compound chip: broadcast-colored single letter (S red, I green,
## W blue). Static per race — compounds are a setup-screen decision.
func _compound_chip() -> PanelContainer:
	var chip := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = TyreCompound.color(_car.compound)
	style.skew = Vector2(-0.35, 0)
	style.content_margin_left = 10.0
	style.content_margin_right = 10.0
	style.content_margin_top = 2.0
	style.content_margin_bottom = 2.0
	chip.add_theme_stylebox_override("panel", style)
	chip.tooltip_text = TyreCompound.label(_car.compound)
	var letter := _styled_label(16, "black", F1Theme.DARK)
	letter.text = TyreCompound.letter(_car.compound)
	chip.add_child(letter)
	_compound_chip_style = style
	_compound_chip_letter = letter
	_compound_chip_node = chip
	_compound_state = _car.compound
	return chip


## Refresh the tower compound chip after a pit stop fits new tyres.
func _refresh_compound_chip() -> void:
	if _compound_chip_node == null or _compound_state == _car.compound:
		return
	_compound_state = _car.compound
	_compound_chip_style.bg_color = TyreCompound.color(_car.compound)
	_compound_chip_node.tooltip_text = TyreCompound.label(_car.compound)
	_compound_chip_letter.text = TyreCompound.letter(_car.compound)


## Pit panel (0.14.0): mandatory-stop status, a PIT request toggle and the
## compound picker for the next stop. Hidden on tracks without a pit lane.
func _build_pit_panel() -> void:
	_pit_panel = PanelContainer.new()
	_pit_panel.add_theme_stylebox_override("panel", F1Theme.panel_style())
	_pit_panel.visible = _session.pit_required()
	_hud_column.add_child(_pit_panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 5)
	_pit_panel.add_child(box)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	box.add_child(row)
	_pit_button = Button.new()
	_pit_button.text = "PIT"
	_pit_button.custom_minimum_size = Vector2(58.0, 30.0)
	_pit_button.focus_mode = Control.FOCUS_NONE
	_pit_button.add_theme_font_override("font", F1Theme.font("bold"))
	_pit_button.add_theme_font_size_override("font_size", 15)
	_pit_button.add_theme_color_override("font_color", Color.WHITE)
	_pit_button.add_theme_color_override("font_hover_color", Color.WHITE)
	var pit_style := StyleBoxFlat.new()
	pit_style.bg_color = F1Theme.RED
	pit_style.set_corner_radius_all(3)
	pit_style.content_margin_left = 10.0
	pit_style.content_margin_right = 10.0
	_pit_button.add_theme_stylebox_override("normal", pit_style)
	_pit_button.add_theme_stylebox_override("hover", pit_style)
	_pit_button.add_theme_stylebox_override("pressed", pit_style)
	_pit_button.pressed.connect(_on_pit_pressed)
	row.add_child(_pit_button)
	_pit_status = _styled_label(14, "bold", F1Theme.TEXT_DIM)
	_pit_status.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(_pit_status)
	var tyre_row := HBoxContainer.new()
	tyre_row.add_theme_constant_override("separation", 4)
	box.add_child(tyre_row)
	for compound in TyreCompound.COMPOUNDS:
		tyre_row.add_child(_pit_compound_button(compound))
	set_pit_compound(_pit_compound)


func _pit_compound_button(compound: String) -> Button:
	var button := Button.new()
	button.text = TyreCompound.letter(compound)
	button.custom_minimum_size = Vector2(34.0, 28.0)
	button.focus_mode = Control.FOCUS_NONE
	button.add_theme_font_override("font", F1Theme.font("black"))
	button.add_theme_font_size_override("font_size", 15)
	button.add_theme_color_override("font_color", F1Theme.DARK)
	button.add_theme_color_override("font_hover_color", F1Theme.DARK)
	button.add_theme_color_override("font_pressed_color", F1Theme.DARK)
	var style := StyleBoxFlat.new()
	style.bg_color = TyreCompound.color(compound)
	style.set_corner_radius_all(3)
	style.set_border_width_all(2)
	style.border_color = Color(1, 1, 1, 0.0)
	button.add_theme_stylebox_override("normal", style)
	button.add_theme_stylebox_override("hover", style)
	button.add_theme_stylebox_override("pressed", style)
	button.tooltip_text = TyreCompound.label(compound)
	button.pressed.connect(_on_compound_pressed.bind(compound))
	_pit_compound_buttons[compound] = button
	_pit_compound_styles[compound] = style
	return button


func _on_pit_pressed() -> void:
	if not _session.pit_required():
		return
	if not _pit_requested and not _session.needs_pit(_car_index):
		return
	_pit_requested = not _pit_requested
	_refresh_pit_panel()
	pit_requested_changed.emit(_pit_requested)


func _on_compound_pressed(compound: String) -> void:
	set_pit_compound(compound)
	compound_picked.emit(_pit_compound)


func set_pit_compound(compound: String) -> void:
	_pit_compound = TyreCompound.sanitize(compound)
	for key in _pit_compound_styles:
		var style: StyleBoxFlat = _pit_compound_styles[key]
		style.border_color = Color.WHITE if key == _pit_compound else Color(1, 1, 1, 0.0)
	_refresh_pit_panel()


func set_pit_requested(requested: bool) -> void:
	_pit_requested = requested
	_refresh_pit_panel()


func _refresh_pit_panel() -> void:
	if _pit_status == null:
		return
	if _pit_requested:
		_pit_status.text = "BOX THIS LAP"
		_pit_status.add_theme_color_override("font_color", F1Theme.YELLOW)
	elif _session.needs_pit(_car_index):
		_pit_status.text = "STOP REQUIRED"
		_pit_status.add_theme_color_override("font_color", Color(1.0, 0.55, 0.15))
	else:
		_pit_status.text = "STOP DONE"
		_pit_status.add_theme_color_override("font_color", Color(0.35, 0.95, 0.45))


func _update_pit_panel() -> void:
	if _pit_panel == null:
		return
	_pit_panel.visible = _session.pit_required()
	if not _pit_panel.visible:
		return
	_refresh_pit_panel()


## Builds the standings slabs once per car index (audit A3: reused and
## re-ordered on position changes, never freed/recreated mid-race).
## LAN override for the remote driver's name/tag/color (0.16.0).
func set_driver_identity(index: int, tag: String, name: String, color: Color) -> void:
	_driver_tags[index] = tag
	_driver_names[index] = name
	_driver_colors[index] = color


func _roster_tag(index: int) -> String:
	return str(_driver_tags.get(index, DriverRoster.tag(index)))


func _roster_name(index: int, names: Array) -> String:
	if _driver_names.has(index):
		return str(_driver_names[index])
	return DriverRoster.display_name(index, names)


func _roster_color(index: int) -> Color:
	return _driver_colors.get(index, DriverRoster.tower_color(index)) as Color


func _ensure_standings_rows() -> void:
	if not _standings_rows.is_empty():
		return
	for i in range(_session.car_count):
		var is_player := i == _car_index
		var row := PanelContainer.new()
		var style := F1Theme.panel_style(
			Color(1, 1, 1, 0.05) if is_player else F1Theme.PANEL_BG,
			F1Theme.RED if is_player else Color(1, 1, 1, 0.14)
		)
		style.content_margin_left = 10.0
		style.content_margin_right = 12.0
		style.content_margin_top = 2.0
		style.content_margin_bottom = 2.0
		row.add_theme_stylebox_override("panel", style)
		var line := HBoxContainer.new()
		line.add_theme_constant_override("separation", 8)
		row.add_child(line)
		var pos_label := _styled_label(13, "bold", F1Theme.TEXT_DIM)
		line.add_child(pos_label)
		var bar := ColorRect.new()
		bar.color = _roster_color(i)
		bar.custom_minimum_size = Vector2(4, 14)
		bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		line.add_child(bar)
		var tag_label := _styled_label(14, "bold", Color.WHITE)
		tag_label.text = _roster_tag(i)
		line.add_child(tag_label)
		var spacer := Control.new()
		spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		line.add_child(spacer)
		var gap_label := _styled_label(13, "semibold", F1Theme.TEXT_DIM)
		line.add_child(gap_label)
		_standings_box.add_child(row)
		_standings_rows[i] = {"node": row, "pos": pos_label, "gap": gap_label}


## Track map widget (0.6.0): built by the main scene once the track is known.
func attach_minimap(track: TrackData, cars: Array) -> void:
	_cars = cars
	_minimap = MiniMap.new(track.points)
	_minimap.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	_minimap.position = Vector2(-262, 86)
	add_child(_minimap)


## Racing-line assist overlay on the minimap (0.14.3).
func set_racing_line(points: Array[Vector3], enabled: bool) -> void:
	if _minimap != null:
		_minimap.set_racing_line(points, enabled)


## Center-top flash message: optional icon + text + dim sub-line. The whole
## box fades out afterwards: before 0.12.1 the last message ("GO!", "CAMERA")
## stayed on screen for the rest of the race.
func show_message(
	message: String,
	icon_name: String = "",
	sub: String = "",
	icon_color: Color = Color.WHITE,
	flash: Color = Color(1.0, 0.9, 0.2)
) -> void:
	if _message_tween != null and _message_tween.is_valid():
		_message_tween.kill()
	_message_box.visible = true
	_message_box.modulate = Color.WHITE
	_message_label.text = message
	_message_sub.text = sub
	_message_sub.visible = not sub.is_empty()
	_message_icon.visible = not icon_name.is_empty()
	if not icon_name.is_empty():
		_message_icon.texture = UiIcons.texture(icon_name)
		_message_icon.modulate = icon_color
	_message_label.modulate = flash
	_message_tween = create_tween()
	_message_tween.tween_property(_message_label, "modulate", Color.WHITE, 1.6)
	_message_tween.tween_interval(0.8)
	_message_tween.tween_property(_message_box, "modulate:a", 0.0, 0.35)
	_message_tween.tween_callback(func() -> void: _message_box.visible = false)


## Yellow-flag banner (0.15.0): stays on screen while the track is cautioned,
## under the start lights so it never covers the position tower on a phone.
func _build_flag_banner() -> void:
	_flag_banner = PanelContainer.new()
	var style := F1Theme.panel_style(F1Theme.YELLOW, Color(1.0, 0.8, 0.2, 0.0))
	style.set_corner_radius_all(3)
	style.content_margin_left = 18.0
	style.content_margin_right = 18.0
	style.content_margin_top = 4.0
	style.content_margin_bottom = 5.0
	_flag_banner.add_theme_stylebox_override("panel", style)
	_flag_banner.anchor_left = 0.5
	_flag_banner.anchor_right = 0.5
	_flag_banner.offset_left = -128.0
	_flag_banner.offset_right = 128.0
	_flag_banner.offset_top = 58.0
	_flag_banner.offset_bottom = 94.0
	_flag_banner.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_flag_banner.visible = false
	add_child(_flag_banner)
	_flag_label = _styled_label(20, "black", F1Theme.DARK)
	_flag_label.text = "YELLOW FLAG"
	_flag_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_flag_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_flag_banner.add_child(_flag_label)


func set_yellow_flag(active: bool) -> void:
	if _flag_banner != null:
		_flag_banner.visible = active


## Penalty flash (0.15.0): "+5s" with the reason on the sub-line.
func show_penalty(seconds: float, reason: String) -> void:
	show_message(
		"PENALTY +%ds" % int(round(seconds)),
		"flag",
		reason,
		Color(1.0, 0.42, 0.3),
		Color(1.0, 0.35, 0.2)
	)


## Track-limits feedback (0.6.0): "TRACK LIMITS 1/3" flashes, third cut
## announces the deleted lap (red flag icon + LAP DELETED, 0.9.0 wording).
func show_track_limits(count: int, invalidated: bool = false) -> void:
	if invalidated:
		show_message(
			"LAP DELETED", "flag", "TRACK LIMITS", Color(1.0, 0.42, 0.3), Color(1.0, 0.35, 0.2)
		)
	else:
		show_message(
			"TRACK LIMITS %d/%d" % [count, TrackLimits.LIMITS_PER_LAP], "flag", "", F1Theme.YELLOW
		)


## F1-style classification screen after the finish. names: fictional driver
## roster of the current championship season (index 0 is the player, slot
## i maps to names[i]; empty in plain races -> base roster). champ:
## {standings, season_done, round_index} from ChampionshipStore.record_result
## — adds the points table (0.8.0).
func show_results(
	entries: Array,
	names: Array = [],
	champ: Dictionary = {},
	title_text: String = "RACE RESULT",
	laps_text: String = "",
	hint_text: String = "EXIT VIA THE PAUSE MENU WHEN READY"
) -> void:
	if _results_root.visible:
		return
	set_yellow_flag(false)
	var rows: VBoxContainer = _results_root.get_meta("rows")
	for child in rows.get_children():
		child.queue_free()
	var title: Label = _results_root.get_meta("title")
	title.text = title_text
	var laps: Label = _results_root.get_meta("title_laps")
	laps.text = laps_text if not laps_text.is_empty() else "%d LAPS" % _session.total_laps

	for entry in entries:
		var is_player: bool = entry["car_index"] == 0
		var row := PanelContainer.new()
		row.add_theme_stylebox_override(
			"panel",
			F1Theme.panel_style(
				F1Theme.RED if is_player else F1Theme.PANEL_BG,
				F1Theme.RED if is_player else Color(1, 1, 1, 0.3)
			)
		)
		var line := HBoxContainer.new()
		line.add_theme_constant_override("separation", 12)
		row.add_child(line)
		line.add_child(_cell("P%d" % entry["position"], 22, "black"))
		var bar := ColorRect.new()
		bar.color = _roster_color(int(entry["car_index"]))
		bar.custom_minimum_size = Vector2(4, 18)
		bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		line.add_child(bar)
		line.add_child(_cell(_roster_name(int(entry["car_index"]), names), 20, "semibold"))
		var spacer := Control.new()
		spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		line.add_child(spacer)
		line.add_child(UiIcons.icon("stopwatch", 16, F1Theme.TEXT_DIM))
		var note := str(entry.get("note", ""))
		var time_cell := _cell(
			note if not note.is_empty() else format_lap(entry["best_lap"]),
			16 if not note.is_empty() else 18,
			"regular"
		)
		if not note.is_empty():
			time_cell.add_theme_color_override("font_color", F1Theme.YELLOW)
		line.add_child(time_cell)
		rows.add_child(row)
	_show_championship_table(champ)
	var hint: Label = _results_root.get_meta("hint")
	hint.text = hint_text
	_results_root.visible = true


## Hide the classification screen (used between qualifying and the race).
func hide_results() -> void:
	_results_root.visible = false


## Championship points table under the classification (top 5 + the player's
## row when further down). champ empty in plain races -> section stays hidden.
## 0.17.0: career rounds pass {title, sub, table:[{left,name,value,highlight}]}
## instead of standings; the same slab renders the prize/budget summary.
func _show_championship_table(champ: Dictionary) -> void:
	var box: VBoxContainer = _results_root.get_meta("champ_box")
	var rows_box: VBoxContainer = _results_root.get_meta("champ_rows")
	for child in rows_box.get_children():
		child.queue_free()
	box.visible = not champ.is_empty()
	if champ.is_empty():
		return
	var season_done := bool(champ.get("season_done", false))
	var header: Label = _results_root.get_meta("champ_title")
	header.text = str(champ.get("title", "CHAMPIONSHIP"))
	var sub: Label = _results_root.get_meta("champ_sub")
	if champ.has("sub"):
		sub.text = str(champ.get("sub", ""))
	else:
		sub.text = (
			"FINAL" if season_done else "AFTER ROUND %d" % (int(champ.get("round_index", 0)) + 1)
		)
	if champ.has("table"):
		var table: Array = champ.get("table", [])
		for row in table:
			if not row is Dictionary:
				continue
			var row_entry: Dictionary = row
			rows_box.add_child(
				_champ_row(
					str(row_entry.get("left", "")),
					str(row_entry.get("name", "")),
					str(row_entry.get("value", "")),
					bool(row_entry.get("highlight", false))
				)
			)
		return
	var standings: Array = champ.get("standings", [])
	var shown := 0
	for i in range(standings.size()):
		var entry: Dictionary = standings[i]
		var name := str(entry.get("name", "?"))
		var is_player := name == ChampionshipStore.PLAYER_NAME
		if shown >= 5 and not is_player:
			continue
		rows_box.add_child(
			_champ_row("P%d" % (i + 1), name, "%d PTS" % int(entry.get("points", 0)), is_player)
		)
		shown += 1


func _champ_row(position: String, name: String, points: String, is_player: bool) -> PanelContainer:
	var row := PanelContainer.new()
	row.add_theme_stylebox_override(
		"panel",
		F1Theme.panel_style(
			F1Theme.RED if is_player else F1Theme.PANEL_BG,
			F1Theme.RED if is_player else Color(1, 1, 1, 0.3)
		)
	)
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 18)
	row.add_child(line)
	line.add_child(_cell(position, 16, "black"))
	line.add_child(_cell(name, 15, "semibold"))
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.add_child(spacer)
	line.add_child(_cell(points, 15, "regular"))
	return row


func _build_results_screen() -> void:
	_results_root = Control.new()
	_results_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_results_root.visible = false
	add_child(_results_root)

	var dim := ColorRect.new()
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0.02, 0.02, 0.04, 0.8)
	_results_root.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_results_root.add_child(center)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 12)
	center.add_child(box)

	var title_row := F1Theme.heading("RACE RESULT", 36, F1Theme.RED, "checkered-flag")
	title_row.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_child(title_row)
	var title: Label = title_row.get_child(1)
	title_row.add_child(F1Theme.sep(F1Theme.RED, 26.0))
	var title_laps := _styled_label(20, "semibold", F1Theme.TEXT_DIM)
	title_laps.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	title_row.add_child(title_laps)

	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 4)
	box.add_child(rows)

	var champ_box := VBoxContainer.new()
	champ_box.add_theme_constant_override("separation", 3)
	champ_box.visible = false
	box.add_child(champ_box)
	var champ_header := HBoxContainer.new()
	champ_header.add_theme_constant_override("separation", 10)
	champ_header.alignment = BoxContainer.ALIGNMENT_CENTER
	champ_box.add_child(champ_header)
	champ_header.add_child(UiIcons.icon("trophy", 20, F1Theme.YELLOW))
	var champ_title := _styled_label(18, "black", F1Theme.YELLOW)
	champ_header.add_child(champ_title)
	champ_header.add_child(F1Theme.sep(F1Theme.YELLOW, 16.0))
	var champ_sub := _styled_label(15, "semibold", F1Theme.TEXT_DIM)
	champ_sub.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	champ_header.add_child(champ_sub)
	var champ_rows := VBoxContainer.new()
	champ_rows.add_theme_constant_override("separation", 4)
	champ_box.add_child(champ_rows)

	var hint := _styled_label(16, "semibold", F1Theme.TEXT_DIM)
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(hint)

	_results_root.set_meta("title", title)
	_results_root.set_meta("title_laps", title_laps)
	_results_root.set_meta("rows", rows)
	_results_root.set_meta("hint", hint)
	_results_root.set_meta("champ_box", champ_box)
	_results_root.set_meta("champ_title", champ_title)
	_results_root.set_meta("champ_sub", champ_sub)
	_results_root.set_meta("champ_rows", champ_rows)


func _cell(text: String, font_size: int, kind: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", F1Theme.font(kind))
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", Color.WHITE)
	return l


func _styled_label(font_size: int, kind: String, color: Color) -> Label:
	var label := Label.new()
	label.text = "--"
	label.add_theme_font_override("font", F1Theme.font(kind))
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	return label


## Shared lap-time formatting (mm:ss.mmm).
static func format_lap(seconds: float) -> String:
	if seconds < 0.0:
		return "--:--.---"
	var minutes := int(seconds) / 60
	var rest := seconds - float(minutes * 60)
	return "%02d:%06.3f" % [minutes, rest]
