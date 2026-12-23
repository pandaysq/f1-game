class_name GaragePanel
extends Control
## GARAGE screen (0.17.0): per-track car setup editor. Six parameters from
## CarSetup (wings, ride height, suspension, brake bias, tyre pressure),
## live stat strip and three presets. Every change is saved immediately to
## SetupStore for the selected track; the race scene loads that setup for
## the player car via Car.apply_tuning(). Same F1-broadcast look as the race
## setup panel. Catalog/store are injected by main_menu so headless checks
## can instantiate the panel without autoloads.

const COLUMNS := [
	["front_wing", "rear_wing", "ride_height"],
	["suspension", "brake_bias", "tyre_pressure"],
]

var _store := SetupStore.new()
var _catalog: Array = []
var _track_id := ""
var _setup: Dictionary = {}
var _buttons: Dictionary = {}  # key -> {value: Button}
var _stats_box: HBoxContainer = null


func _init() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	visible = false


## Injects the menu track catalog (Settings.TRACKS shape).
func setup_catalog(catalog: Array) -> void:
	_catalog = catalog


## Replaces the default store (headless checks inject a temp-path instance).
func setup_store(store: SetupStore) -> void:
	_store = store


## Shows the garage for the given track (falls back to the first catalog
## entry / default track when empty).
func open(track_id: String = "") -> void:
	if not track_id.is_empty():
		_track_id = track_id
	elif _track_id.is_empty() and not _catalog.is_empty():
		_track_id = str(_catalog[0].get("id", ""))
	if _track_id.is_empty():
		_track_id = "endurance_run"
	_setup = _store.load_for(_track_id)
	rebuild()
	visible = true


func _unhandled_input(event: InputEvent) -> void:
	if visible and event.is_action_pressed("ui_cancel"):
		_close()
		get_viewport().set_input_as_handled()


func _close() -> void:
	Sfx.back()
	hide()


## Rebuilds the whole panel for the current track and setup.
func rebuild() -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_buttons.clear()
	_stats_box = null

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

	box.add_child(_title("GARAGE"))
	box.add_child(_subtitle("CAR SETUP"))

	if not _catalog.is_empty():
		box.add_child(_section("TRACK"))
		box.add_child(_track_row())

	var columns := HBoxContainer.new()
	columns.add_theme_constant_override("separation", 26)
	columns.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_child(columns)
	for column_keys in COLUMNS:
		var column := VBoxContainer.new()
		column.add_theme_constant_override("separation", 6)
		columns.add_child(column)
		for key: String in column_keys:
			column.add_child(_setup_block(key))

	box.add_child(_stats_panel())
	box.add_child(_section("PRESETS"))
	box.add_child(_preset_row())
	box.add_child(F1Theme.back_row(_close, 20, Vector2(240, 40)))


func _track_row() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	var ids: Array = []
	for entry in _catalog:
		ids.append(str(entry.get("id", "")))
	for i in range(ids.size()):
		var track_id := str(ids[i])
		var label := str(_catalog[i].get("name", track_id.to_upper()))
		var width := F1Theme.fit_width([label], 20, 180.0)
		var b := F1Theme.button(label, 20, Vector2(width, 42))
		b.toggle_mode = true
		b.button_pressed = track_id == _track_id
		b.focus_mode = Control.FOCUS_NONE
		b.pressed.connect(func() -> void: _pick_track(track_id))
		row.add_child(b)
	return row


func _setup_block(key: String) -> VBoxContainer:
	var block := VBoxContainer.new()
	block.add_theme_constant_override("separation", 3)
	block.add_child(_section(str(CarSetup.LABELS.get(key, key))))
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	var values: Array = CarSetup.OPTIONS.get(key, [])
	var labels: Array = []
	for value in values:
		labels.append(CarSetup.value_label(key, value))
	var width := F1Theme.fit_width(labels, 18, 58.0, 28.0)
	_buttons[key] = {}
	for value in values:
		var b := F1Theme.button(CarSetup.value_label(key, value), 18, Vector2(width, 42))
		b.toggle_mode = true
		b.button_pressed = _same_value(value, _setup.get(key))
		b.focus_mode = Control.FOCUS_NONE
		b.pressed.connect(func() -> void: _pick_value(key, value))
		_buttons[key][value] = b
		row.add_child(b)
	block.add_child(row)
	return block


func _stats_panel() -> PanelContainer:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", F1Theme.panel_style(F1Theme.PANEL_BG, F1Theme.RED))
	_stats_box = HBoxContainer.new()
	_stats_box.add_theme_constant_override("separation", 16)
	_stats_box.alignment = BoxContainer.ALIGNMENT_CENTER
	panel.add_child(_stats_box)
	_refresh_stats()
	return panel


func _preset_row() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	var names: Array = []
	for preset_name in CarSetup.PRESET_NAMES:
		names.append(preset_name)
	var width := F1Theme.fit_width(names, 20, 170.0)
	for preset_name in CarSetup.PRESET_NAMES:
		var b := F1Theme.button(preset_name, 20, Vector2(width, 42))
		b.focus_mode = Control.FOCUS_NONE
		b.pressed.connect(func() -> void: _apply_preset(preset_name))
		row.add_child(b)
	return row


## ------------------------------------------------------------- actions


func _pick_track(track_id: String) -> void:
	if track_id == _track_id:
		return
	Sfx.select()
	_track_id = track_id
	_setup = _store.load_for(_track_id)
	rebuild()


func _pick_value(key: String, value: Variant) -> void:
	Sfx.select()
	_setup[key] = value
	_setup = CarSetup.normalize(_setup)
	_store.save_for(_track_id, _setup)
	_sync_choice(key)
	_refresh_stats()


func _apply_preset(preset_name: String) -> void:
	Sfx.select()
	_setup = CarSetup.preset(preset_name)
	_store.save_for(_track_id, _setup)
	for key in CarSetup.ITEMS:
		_sync_choice(key)
	_refresh_stats()


func _sync_choice(key: String) -> void:
	var group: Dictionary = _buttons.get(key, {})
	for value in group:
		var b: Button = group[value]
		b.set_pressed_no_signal(_same_value(value, _setup.get(key)))


func _refresh_stats() -> void:
	if _stats_box == null:
		return
	for child in _stats_box.get_children():
		_stats_box.remove_child(child)
		child.queue_free()
	var summary := CarSetup.summary(_setup)
	for i in range(summary.size()):
		if i > 0:
			_stats_box.add_child(F1Theme.sep(F1Theme.RED, 18.0))
		var pair: Array = summary[i]
		var group := HBoxContainer.new()
		group.add_theme_constant_override("separation", 8)
		group.add_child(_stat_label(str(pair[0]), 14, F1Theme.TEXT_DIM, "semibold"))
		group.add_child(_stat_label(str(pair[1]), 20, Color.WHITE, "black"))
		_stats_box.add_child(group)


## ------------------------------------------------------------- widgets


func _same_value(a: Variant, b: Variant) -> bool:
	if (a is int or a is float) or (b is int or b is float):
		return is_equal_approx(float(a), float(b))
	return str(a) == str(b)


func _title(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", F1Theme.font("black"))
	l.add_theme_font_size_override("font_size", 34)
	l.add_theme_color_override("font_color", F1Theme.RED)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return l


func _subtitle(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", F1Theme.font("semibold"))
	l.add_theme_font_size_override("font_size", 16)
	l.add_theme_color_override("font_color", F1Theme.TEXT_DIM)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return l


func _section(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", F1Theme.font("bold"))
	l.add_theme_font_size_override("font_size", 15)
	l.add_theme_color_override("font_color", F1Theme.TEXT_DIM)
	return l


func _stat_label(text: String, font_size: int, color: Color, font_kind: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", F1Theme.font(font_kind))
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", color)
	l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return l
