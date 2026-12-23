class_name RaceSetupPanel
extends Control
## Pre-race setup screen (0.6.0): track choice (Settings.TRACKS), lap count
## and AI difficulty; races add tyre compound + weather (0.10.0). Time
## Trial stays dry so lap records stay comparable. Selections persist via
## Settings.race. The START button
## launches scenes/main.tscn with the launch mode chosen in the menu
## ("race" shows laps + difficulty, "tt" hides them).

var _mode: String
var _track_buttons: Dictionary = {}
var _lap_buttons: Dictionary = {}
var _level_buttons: Dictionary = {}
var _qualify_buttons: Dictionary = {}
var _pit_buttons: Dictionary = {}
var _tyre_buttons: Dictionary = {}
var _weather_buttons: Dictionary = {}
var _live_buttons: Dictionary = {}
var _track_info: Label = null


func _init(launch_mode: String) -> void:
	_mode = launch_mode
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	visible = false

	var dim := ColorRect.new()
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0.02, 0.02, 0.04, 0.9)
	add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	center.add_child(box)

	var title := Label.new()
	title.text = "RACE SETUP" if _mode == "race" else "TIME TRIAL"
	title.add_theme_font_override("font", F1Theme.font("black"))
	title.add_theme_font_size_override("font_size", 38)
	title.add_theme_color_override("font_color", F1Theme.RED)
	box.add_child(title)

	var track_ids: Array = []
	for t in Settings.TRACKS:
		track_ids.append(str(t.get("id", "")))
	box.add_child(_section("TRACK"))
	box.add_child(
		_choice_row(
			track_ids,
			_track_buttons,
			_pick_track,
			str(Settings.race.get("track", Settings.DEFAULT_TRACK))
		)
	)
	_track_info = Label.new()
	_track_info.add_theme_font_override("font", F1Theme.font("semibold"))
	_track_info.add_theme_font_size_override("font_size", 14)
	_track_info.add_theme_color_override("font_color", F1Theme.TEXT_DIM)
	_track_info.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(_track_info)
	_refresh_track_info()

	if _mode == "race":
		var columns := HBoxContainer.new()
		columns.add_theme_constant_override("separation", 28)
		columns.alignment = BoxContainer.ALIGNMENT_CENTER
		box.add_child(columns)
		var left := VBoxContainer.new()
		left.add_theme_constant_override("separation", 8)
		columns.add_child(left)
		var right := VBoxContainer.new()
		right.add_theme_constant_override("separation", 8)
		columns.add_child(right)
		var laps: Array = []
		for v in Settings.LAP_CHOICES:
			laps.append(str(v))
		left.add_child(
			_section_block(
				"LAPS", laps, _lap_buttons, _pick_laps, str(int(Settings.race.get("laps", 5))), 96.0
			)
		)
		left.add_child(
			_section_block(
				"AI DIFFICULTY",
				Settings.AI_LEVELS,
				_level_buttons,
				_pick_level,
				str(Settings.race.get("difficulty", "pro")),
				130.0
			)
		)
		left.add_child(
			_section_block(
				"QUALIFYING",
				["on", "off"],
				_qualify_buttons,
				_pick_qualifying,
				"on" if bool(Settings.race.get("qualifying", true)) else "off",
				96.0
			)
		)
		right.add_child(
			_section_block(
				"PIT STOPS",
				["on", "off"],
				_pit_buttons,
				_pick_pit_stops,
				"on" if bool(Settings.race.get("pit_stops", true)) else "off",
				96.0
			)
		)
		right.add_child(
			_section_block(
				"TYRES",
				Settings.TYRE_COMPOUNDS,
				_tyre_buttons,
				_pick_tyre,
				str(Settings.race.get("tyre", "slick")),
				110.0
			)
		)
		right.add_child(
			_section_block(
				"WEATHER",
				Settings.WEATHER_TYPES,
				_weather_buttons,
				_pick_weather,
				str(Settings.race.get("weather", "dry")),
				110.0
			)
		)
		right.add_child(
			_section_block(
				"LIVE WEATHER",
				["on", "off"],
				_live_buttons,
				_pick_live_weather,
				"on" if bool(Settings.race.get("dynamic_weather", true)) else "off",
				96.0
			)
		)

	box.add_child(_spacer(4))
	var controls := Label.new()
	controls.text = (
		"W/S GAS·BRAKE  ·  A/D STEER  ·  SHIFT NITRO  ·  "
		+ "F OVERTAKE  ·  P PIT  ·  R RESET  ·  ESC PAUSE"
	)
	controls.add_theme_font_override("font", F1Theme.font("semibold"))
	controls.add_theme_font_size_override("font_size", 13)
	controls.add_theme_color_override("font_color", Color(1, 1, 1, 0.45))
	controls.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(controls)
	box.add_child(_spacer(4))
	var start_label := "START RACE" if _mode == "race" else "START TIME TRIAL"
	var start := F1Theme.button(start_label, 30, Vector2(380, 60))
	start.pressed.connect(_launch)
	box.add_child(start)
	box.add_child(F1Theme.back_row(_close, 24, Vector2(380, 44)))


func _unhandled_input(event: InputEvent) -> void:
	if visible and event.is_action_pressed("ui_cancel"):
		_close()
		get_viewport().set_input_as_handled()


func _close() -> void:
	Sfx.back()
	hide()


func _launch() -> void:
	Settings.launch_mode = _mode
	get_tree().change_scene_to_file("res://scenes/main.tscn")


func _section(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", F1Theme.font("bold"))
	l.add_theme_font_size_override("font_size", 18)
	l.add_theme_color_override("font_color", F1Theme.TEXT_DIM)
	return l


func _section_block(
	title_text: String,
	options: Array,
	store: Dictionary,
	pick: Callable,
	current: String,
	min_width: float = 220.0
) -> VBoxContainer:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	box.add_child(_section(title_text))
	box.add_child(_choice_row(options, store, pick, current, min_width))
	return box


func _spacer(h: int) -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(0, h)
	return c


## Row of toggle buttons; picking one re-presses it and un-presses the rest.
## Uniform width fits the widest label so no text ever clips (0.9.0).
func _choice_row(
	options: Array, store: Dictionary, pick: Callable, current: String, min_width: float = 220.0
) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	var labels: Array = []
	for option in options:
		labels.append(String(option).to_upper().replace("_", " "))
	var width := F1Theme.fit_width(labels, 22, min_width)
	for i in range(options.size()):
		var option: Variant = options[i]
		var label: String = labels[i]
		var b := F1Theme.button(label, 22, Vector2(width, 50))
		b.toggle_mode = true
		b.button_pressed = String(option) == current
		b.focus_mode = Control.FOCUS_NONE
		b.pressed.connect(func() -> void: pick.call(option))
		store[option] = b
		row.add_child(b)
	return row


func _sync_buttons(store: Dictionary, chosen: String) -> void:
	for option in store:
		var b: Button = store[option]
		b.button_pressed = String(option) == chosen


func _pick_track(track_id: String) -> void:
	Sfx.select()
	Settings.race["track"] = track_id
	Settings.save_settings()
	_sync_buttons(_track_buttons, track_id)
	_refresh_track_info()


## One-line fact sheet under the track choice (1.0.0): lap length + features.
func _refresh_track_info() -> void:
	if _track_info == null:
		return
	var id := str(Settings.race.get("track", Settings.DEFAULT_TRACK))
	var path := Settings.track_path(id)
	if path.is_empty():
		_track_info.text = ""
		return
	var data := TrackData.load_from(path)
	if data == null:
		_track_info.text = ""
		return
	var parts: Array[String] = ["LAP %.2f KM" % (data.lap_length() / 1000.0)]
	var zones := data.drs_zones.size()
	if zones > 0:
		parts.append("%d DRS ZONE%s" % [zones, "" if zones == 1 else "S"])
	if not data.pit_lane.is_empty():
		parts.append("PIT LANE")
	_track_info.text = "  ·  ".join(parts)


func _pick_laps(laps_text: String) -> void:
	Sfx.select()
	Settings.race["laps"] = int(laps_text)
	Settings.save_settings()
	_sync_buttons(_lap_buttons, laps_text)


func _pick_level(level: String) -> void:
	Sfx.select()
	Settings.race["difficulty"] = level
	Settings.save_settings()
	_sync_buttons(_level_buttons, level)


func _pick_qualifying(value: String) -> void:
	Sfx.select()
	Settings.race["qualifying"] = value == "on"
	Settings.save_settings()
	_sync_buttons(_qualify_buttons, value)


func _pick_pit_stops(value: String) -> void:
	Sfx.select()
	Settings.race["pit_stops"] = value == "on"
	Settings.save_settings()
	_sync_buttons(_pit_buttons, value)


func _pick_tyre(compound: String) -> void:
	var compound_id := TyreCompound.sanitize(compound)
	Sfx.select()
	Settings.race["tyre"] = compound_id
	Settings.save_settings()
	_sync_buttons(_tyre_buttons, compound_id)


func _pick_weather(kind: String) -> void:
	var kind_id := WeatherState.sanitize(kind)
	Sfx.select()
	Settings.race["weather"] = kind_id
	Settings.save_settings()
	_sync_buttons(_weather_buttons, kind_id)


func _pick_live_weather(value: String) -> void:
	Sfx.select()
	Settings.race["dynamic_weather"] = value == "on"
	Settings.save_settings()
	_sync_buttons(_live_buttons, value)
