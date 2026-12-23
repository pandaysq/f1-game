class_name CareerSeasonPanel
extends Control
## CAREER screen (0.17.0): offline career season with a team budget and a
## four-branch upgrade tree (aero / power unit / chassis / brakes). Three
## states like the championship panel: no career (new season setup), active
## season (calendar + budget + upgrades + START ROUND), finished season
## (results, banked budget, NEXT SEASON keeps upgrades). Autoload-free _init;
## main_menu injects the catalog / lap / level choices and the store.

const UPGRADE_DESC := {
	"aero": "+2.5% DOWNFORCE  +1.5% DRAG / LVL",
	"engine": "+2% TORQUE  +1% TYRE WEAR / LVL",
	"chassis": "-5 KG / LVL",
	"brakes": "+3% BRAKING  +4 KG / LVL",
}

var _store := CareerSeasonStore.new()
var _catalog: Array = []
var _lap_choices: Array = []
var _level_choices: Array = []

var _round_buttons: Dictionary = {}
var _lap_buttons: Dictionary = {}
var _level_buttons: Dictionary = {}
var _picked_round := 4
var _picked_laps := 5
var _picked_level := "pro"
var _confirm_abandon := false


func _init() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	visible = false


## Injects menu data (Settings.TRACKS / LAP_CHOICES / AI_LEVELS).
func setup_catalog(catalog: Array, lap_choices: Array, level_choices: Array) -> void:
	_catalog = catalog
	_lap_choices = lap_choices
	_level_choices = level_choices


## Replaces the default store (headless checks inject a temp-path instance).
func setup_store(store: CareerSeasonStore) -> void:
	_store = store


func _unhandled_input(event: InputEvent) -> void:
	if visible and event.is_action_pressed("ui_cancel"):
		_close()
		get_viewport().set_input_as_handled()


func _close() -> void:
	Sfx.back()
	hide()


## Rebuilds the panel for the current store state.
func rebuild(keep_confirm: bool = false) -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()
	if not keep_confirm:
		_confirm_abandon = false
	_round_buttons.clear()
	_lap_buttons.clear()
	_level_buttons.clear()

	var dim := ColorRect.new()
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0.02, 0.02, 0.04, 0.9)
	add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	center.add_child(box)

	var round_info := _store.next_round()
	var state := _store.state()
	if state.is_empty():
		_build_setup(box)
	elif bool(state.get("done", false)):
		_build_finished(box, state)
	else:
		_build_active(box, state, round_info)


## ------------------------------------------------------------- state: setup


func _build_setup(box: VBoxContainer) -> void:
	box.add_child(_title("CAREER"))
	box.add_child(_subtitle("NEW CAREER SEASON"))
	box.add_child(_section("ROUNDS"))
	var rounds: Array = []
	for v in CareerSeasonStore.ROUND_CHOICES:
		rounds.append(str(v))
	box.add_child(_choice_row(rounds, _round_buttons, _pick_round, str(_picked_round)))
	box.add_child(_section("LAPS PER ROUND"))
	var laps: Array = []
	for v in _lap_choices:
		laps.append(str(v))
	box.add_child(_choice_row(laps, _lap_buttons, _pick_laps, str(_picked_laps)))
	box.add_child(_section("AI DIFFICULTY"))
	box.add_child(_choice_row(_level_choices, _level_buttons, _pick_level, str(_picked_level)))
	box.add_child(_spacer(4))
	box.add_child(
		_subtitle(
			"START BUDGET %d CREDITS  ·  PRIZE MONEY EVERY ROUND" % CareerSeasonStore.START_BUDGET
		)
	)
	var start := F1Theme.button("START CAREER", 28, Vector2(420, 54))
	start.pressed.connect(_start_season)
	box.add_child(start)
	box.add_child(_back_button())


## ------------------------------------------------------------- state: active


func _build_active(box: VBoxContainer, state: Dictionary, round_info: Dictionary) -> void:
	var schedule: Array = state.get("schedule", [])
	box.add_child(_title("CAREER"))
	(
		box
		. add_child(
			_subtitle(
				(
					"SEASON %d  ·  ROUND %d OF %d"
					% [
						int(state.get("season", 1)),
						int(round_info.get("index", 0)) + 1,
						schedule.size(),
					]
				)
			)
		)
	)
	var budget_row := HBoxContainer.new()
	budget_row.alignment = BoxContainer.ALIGNMENT_CENTER
	budget_row.add_child(
		F1Theme.chip(
			"BUDGET %d CREDITS" % int(state.get("budget", 0)), 17, F1Theme.YELLOW, F1Theme.YELLOW
		)
	)
	box.add_child(budget_row)

	var columns := HBoxContainer.new()
	columns.add_theme_constant_override("separation", 24)
	columns.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_child(columns)
	var left := VBoxContainer.new()
	left.add_theme_constant_override("separation", 3)
	columns.add_child(left)
	var right := VBoxContainer.new()
	right.add_theme_constant_override("separation", 3)
	columns.add_child(right)

	left.add_child(_section("CALENDAR"))
	var weather: Array = state.get("weather", [])
	var history := _store.player_results()
	for i in range(schedule.size()):
		var kind := WeatherState.DEFAULT_TYPE
		if i < weather.size():
			kind = WeatherState.sanitize(str(weather[i]))
		(
			left
			. add_child(
				_schedule_row(
					i,
					str(schedule[i]),
					kind,
					history,
					i == int(round_info.get("index", 0)),
				)
			)
		)

	right.add_child(_section("UPGRADES"))
	var budget := int(state.get("budget", 0))
	var upgrades := CareerSeasonStore.sanitize_upgrades(state.get("upgrades", {}))
	for key in CareerSeasonStore.UPGRADE_KEYS:
		right.add_child(_upgrade_row(key, int(upgrades.get(key, 0)), budget))

	var start_label := "START ROUND %d" % (int(round_info.get("index", 0)) + 1)
	var start := F1Theme.button(start_label, 24, Vector2(600, 48))
	start.pressed.connect(_start_round)
	box.add_child(start)
	box.add_child(_abandon_button())
	box.add_child(_back_button())


## ------------------------------------------------------------- state: done


func _build_finished(box: VBoxContainer, state: Dictionary) -> void:
	var schedule: Array = state.get("schedule", [])
	var results := _store.player_results()
	box.add_child(_title("SEASON COMPLETE"))
	box.add_child(
		_subtitle("SEASON %d  ·  %d ROUNDS" % [int(state.get("season", 1)), schedule.size()])
	)
	var total_prize := 0
	for r in results:
		total_prize += int((r as Dictionary).get("prize", 0))
	var info_row := HBoxContainer.new()
	info_row.add_theme_constant_override("separation", 12)
	info_row.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_child(info_row)
	info_row.add_child(UiIcons.icon("trophy", 22, F1Theme.YELLOW))
	info_row.add_child(F1Theme.chip("PRIZE %d CREDITS" % total_prize, 16, F1Theme.YELLOW))
	info_row.add_child(F1Theme.sep(F1Theme.RED, 16.0))
	info_row.add_child(
		F1Theme.chip(
			"BUDGET %d CREDITS" % int(state.get("budget", 0)), 16, Color.WHITE, F1Theme.GREEN
		)
	)
	box.add_child(_section("RESULTS"))
	for i in range(results.size()):
		var r: Dictionary = results[i]
		(
			box
			. add_child(
				_result_row(
					i,
					str(r.get("track", "")),
					int(r.get("position", 99)),
					int(r.get("prize", 0)),
				)
			)
		)
	var upgrades := CareerSeasonStore.sanitize_upgrades(state.get("upgrades", {}))
	box.add_child(_section("UPGRADES"))
	var upgrade_row := HBoxContainer.new()
	upgrade_row.add_theme_constant_override("separation", 12)
	upgrade_row.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_child(upgrade_row)
	for key in CareerSeasonStore.UPGRADE_KEYS:
		(
			upgrade_row
			. add_child(
				(
					F1Theme
					. chip(
						(
							"%s %d/%d"
							% [
								str(CareerSeasonStore.UPGRADE_LABELS.get(key, key)),
								int(upgrades.get(key, 0)),
								CareerSeasonStore.MAX_UPGRADE_LEVEL,
							]
						),
						14,
						Color.WHITE,
					)
				)
			)
		)
	box.add_child(_spacer(4))
	var again := F1Theme.button("NEXT SEASON", 28, Vector2(420, 52))
	again.pressed.connect(_next_season)
	box.add_child(again)
	box.add_child(_back_button())


## ------------------------------------------------------------- actions


func _pick_round(value: String) -> void:
	_picked_round = int(value)


func _pick_laps(value: String) -> void:
	_picked_laps = int(value)


func _pick_level(value: String) -> void:
	_picked_level = value


func _start_season() -> void:
	if _store.new_season(_picked_round, _picked_level, _picked_laps, _catalog):
		Sfx.open()
		rebuild()


func _next_season() -> void:
	var state := _store.state()
	if state.is_empty():
		return
	var rounds := int((state.get("schedule", []) as Array).size())
	if rounds < 1:
		rounds = 4
	var difficulty := str(state.get("difficulty", "pro"))
	var laps := int(state.get("laps", 5))
	if _store.new_season(rounds, difficulty, laps, _catalog):
		Sfx.open()
		rebuild()


func _start_round() -> void:
	var round_info := _store.next_round()
	if round_info.is_empty():
		return
	Settings.race["track"] = str(round_info.get("track_id", Settings.DEFAULT_TRACK))
	Settings.race["laps"] = int(round_info.get("laps", 5))
	Settings.race["difficulty"] = str(round_info.get("difficulty", "pro"))
	Settings.race["weather"] = WeatherState.sanitize(str(round_info.get("weather", "dry")))
	Settings.launch_mode = "career"
	Settings.save_settings()
	Sfx.select()
	get_tree().change_scene_to_file("res://scenes/main.tscn")


func _buy_upgrade(key: String) -> void:
	if _store.buy_upgrade(key):
		Sfx.open()
		rebuild()


func _abandon_button() -> Button:
	var label := "ABANDON CAREER" if not _confirm_abandon else "SURE? TAP AGAIN TO ABANDON"
	var b := F1Theme.button(label, 20, Vector2(600, 38))
	if _confirm_abandon:
		b.modulate = Color(1.0, 0.55, 0.55)
	b.pressed.connect(
		func() -> void:
			if not _confirm_abandon:
				_confirm_abandon = true
				Sfx.click()
				rebuild(true)
				return
			_store.abandon()
			Sfx.back()
			rebuild()
	)
	return b


func _back_button() -> HBoxContainer:
	return F1Theme.back_row(_close, 20, Vector2(300, 36))


## ------------------------------------------------------------- widgets


func _title(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", F1Theme.font("black"))
	l.add_theme_font_size_override("font_size", 32)
	l.add_theme_color_override("font_color", F1Theme.RED)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return l


func _subtitle(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", F1Theme.font("semibold"))
	l.add_theme_font_size_override("font_size", 17)
	l.add_theme_color_override("font_color", F1Theme.TEXT_DIM)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return l


func _section(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", F1Theme.font("bold"))
	l.add_theme_font_size_override("font_size", 16)
	l.add_theme_color_override("font_color", F1Theme.TEXT_DIM)
	return l


func _spacer(h: int) -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(0, h)
	return c


func _choice_row(
	values: Array, registry: Dictionary, on_pick: Callable, current: String
) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	var labels: Array = []
	for value in values:
		labels.append(String(value).to_upper())
	var width := F1Theme.fit_width(labels, 20, 96.0)
	for value in values:
		var text := String(value).to_upper()
		var b := F1Theme.button(text, 20, Vector2(width, 42))
		b.toggle_mode = true
		b.button_pressed = String(value) == current
		b.focus_mode = Control.FOCUS_NONE
		b.pressed.connect(
			func() -> void:
				for other: Button in registry.values():
					other.button_pressed = false
				b.button_pressed = true
				on_pick.call(str(value))
				Sfx.click()
		)
		registry[str(value)] = b
		row.add_child(b)
	return row


## One upgrade branch: label, trade-off line, level and BUY/MAX button.
func _upgrade_row(key: String, level: int, budget: int) -> PanelContainer:
	var maxed := level >= CareerSeasonStore.MAX_UPGRADE_LEVEL
	var cost := _store.upgrade_cost(level)
	var can_buy := not maxed and budget >= cost
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override(
		"panel",
		F1Theme.panel_style(F1Theme.PANEL_BG, F1Theme.YELLOW if can_buy else Color(1, 1, 1, 0.3))
	)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	panel.add_child(row)
	var info := VBoxContainer.new()
	info.add_theme_constant_override("separation", 0)
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(info)
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 10)
	info.add_child(head)
	head.add_child(_cell(str(CareerSeasonStore.UPGRADE_LABELS.get(key, key)), 18, Color.WHITE))
	(
		head
		. add_child(
			_cell(
				"LEVEL %d/%d" % [level, CareerSeasonStore.MAX_UPGRADE_LEVEL],
				15,
				F1Theme.YELLOW if level > 0 else F1Theme.TEXT_DIM,
			)
		)
	)
	info.add_child(_cell(str(UPGRADE_DESC.get(key, "")), 12, F1Theme.TEXT_DIM))
	var b := F1Theme.button("MAX" if maxed else "BUY %d" % cost, 18, Vector2(132, 40))
	b.focus_mode = Control.FOCUS_NONE
	b.disabled = maxed or not can_buy
	if not b.disabled:
		b.pressed.connect(func() -> void: _buy_upgrade(key))
	row.add_child(b)
	return panel


## R1  ENDURANCE RUN  [weather]  P2 +550  /  NEXT  /  LOCKED
func _schedule_row(
	index: int, track_id: String, weather_kind: String, history: Array, is_next: bool
) -> PanelContainer:
	var done := index < history.size()
	var player: Dictionary = history[index] if done else {}
	var edge := Color(1, 1, 1, 0.3)
	if done:
		edge = F1Theme.GREEN if int(player.get("position", 99)) <= 3 else F1Theme.PANEL_BG
	elif is_next:
		edge = F1Theme.RED
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", F1Theme.panel_style(F1Theme.PANEL_BG, edge))
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 16)
	panel.add_child(row)
	row.add_child(_cell("R%d" % (index + 1), 17, F1Theme.TEXT_DIM))
	row.add_child(_cell(_track_name(track_id), 17, Color.WHITE))
	var wet := WeatherState.wetness(weather_kind)
	(
		row
		. add_child(
			(
				UiIcons
				. icon(
					WeatherState.icon(weather_kind),
					15,
					Color(0.62, 0.72, 0.92) if wet > 0.0 else F1Theme.TEXT_DIM,
				)
			)
		)
	)
	var status := "LOCKED"
	var status_color := F1Theme.TEXT_DIM
	if done:
		status = "P%d  +%d" % [int(player.get("position", 0)), int(player.get("prize", 0))]
		status_color = F1Theme.YELLOW
	elif is_next:
		status = "NEXT"
		status_color = F1Theme.RED
	row.add_child(_cell(status, 17, status_color))
	return panel


func _result_row(index: int, track_id: String, position: int, prize: int) -> PanelContainer:
	var panel := PanelContainer.new()
	var edge := F1Theme.GREEN if position <= 3 else Color(1, 1, 1, 0.3)
	panel.add_theme_stylebox_override("panel", F1Theme.panel_style(F1Theme.PANEL_BG, edge))
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 20)
	panel.add_child(row)
	row.add_child(_cell("R%d" % (index + 1), 17, F1Theme.TEXT_DIM))
	row.add_child(_cell(_track_name(track_id), 17, Color.WHITE))
	row.add_child(_cell("P%d" % position, 17, Color.WHITE))
	row.add_child(_cell("+%d CREDITS" % prize, 17, F1Theme.YELLOW))
	return panel


func _cell(text: String, font_size: int, color: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", F1Theme.font("semibold"))
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", color)
	l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return l


## Track display name from the injected catalog; falls back to the raw id.
func _track_name(track_id: String) -> String:
	for entry in _catalog:
		if str(entry.get("id", "")) == track_id:
			return str(entry.get("name", track_id.to_upper()))
	return track_id.to_upper()
