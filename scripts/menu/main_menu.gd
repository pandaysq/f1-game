extends Control
## Main menu (0.4.0, extended 0.8.0/0.16.0/0.17.0): F1-broadcast look —
## animated flowing backdrop, skewed red-accent buttons, settings screen,
## pre-race setup (track / laps / AI difficulty), local stats panel, the
## offline championship screen, career season, LAN lobby and the garage
## setup editor. The menu is the entry scene; it switches into
## scenes/main.tscn with Settings.launch_mode. A looping menu soundtrack
## rides the Music bus (MenuMusic).
##
## Dev hook: APEX_SHOT_DIR=<dir> saves a menu screenshot and quits (visual
## QA); APEX_SHOT_VIEW=settings|setup|stats|championship|lan|garage|career
## opens the respective panel first.

const MAIN_SCENE := "res://scenes/main.tscn"

var _shot_dir := ""
var _shot_wait := 0.0
var _settings_panel: SettingsPanel
var _race_setup: RaceSetupPanel
var _tt_setup: RaceSetupPanel
var _career_panel: CareerPanel
var _champ_panel: ChampionshipPanel
var _career_season_panel: CareerSeasonPanel
var _garage_panel: GaragePanel
var _lan_panel: LanPanel


func _ready() -> void:
	Settings.apply_quality()
	add_child(MenuBackground.new())
	add_child(MenuMusic.new())

	_add_logo()
	_add_buttons()
	_add_footer()
	_settings_panel = SettingsPanel.new(func() -> void: pass)
	add_child(_settings_panel)
	_race_setup = RaceSetupPanel.new("race")
	add_child(_race_setup)
	_tt_setup = RaceSetupPanel.new("tt")
	add_child(_tt_setup)
	_career_panel = CareerPanel.new()
	add_child(_career_panel)
	_champ_panel = ChampionshipPanel.new()
	_champ_panel.setup_catalog(Settings.TRACKS, Settings.LAP_CHOICES, Settings.AI_LEVELS)
	_champ_panel.setup_tyres(str(Settings.race.get("tyre", "slick")))
	add_child(_champ_panel)
	_career_season_panel = CareerSeasonPanel.new()
	_career_season_panel.setup_catalog(Settings.TRACKS, Settings.LAP_CHOICES, Settings.AI_LEVELS)
	add_child(_career_season_panel)
	_garage_panel = GaragePanel.new()
	_garage_panel.setup_catalog(Settings.TRACKS)
	add_child(_garage_panel)
	_lan_panel = LanPanel.new()
	add_child(_lan_panel)
	NetSession.race_started.connect(_on_net_race_started)
	# QA hooks: capture a specific panel instead of the plain menu
	var view := OS.get_environment("APEX_SHOT_VIEW")
	if view == "settings":
		_settings_panel.visible = true
	elif view == "setup":
		_race_setup.visible = true
	elif view == "stats":
		_career_panel.visible = true
	elif view == "championship":
		_champ_panel.rebuild()
		_champ_panel.visible = true
	elif view == "lan":
		_lan_panel.open()
	elif view == "garage":
		_garage_panel.open(str(Settings.race.get("track", Settings.DEFAULT_TRACK)))
	elif view == "career":
		_career_season_panel.rebuild()
		_career_season_panel.visible = true
	if not OS.get_environment("APEX_SHOT_DIR").is_empty():
		_shot_dir = OS.get_environment("APEX_SHOT_DIR")


func _process(delta: float) -> void:
	if _shot_dir.is_empty():
		return
	_shot_wait += delta
	if _shot_wait >= 1.0:
		_shot_dir = ""  # guard: capture once
		var dir := OS.get_environment("APEX_SHOT_DIR")
		await RenderingServer.frame_post_draw
		var img := get_viewport().get_texture().get_image()
		img.save_png("%s/menu_shot.png" % dir)
		print("menu screenshot saved: %s/menu_shot.png" % dir)
		get_tree().quit()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel") and _any_panel_visible():
		return  # handled by the panels themselves
	if event.is_action_pressed("ui_accept") and not _any_panel_visible():
		_race_setup.visible = true


func _any_panel_visible() -> bool:
	return (
		_settings_panel.visible
		or _race_setup.visible
		or _tt_setup.visible
		or _career_panel.visible
		or _champ_panel.visible
		or _career_season_panel.visible
		or _garage_panel.visible
		or _lan_panel.visible
	)


func _add_logo() -> void:
	var box := VBoxContainer.new()
	box.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	box.anchor_left = 0.5
	box.anchor_right = 0.5
	box.offset_left = -320
	box.offset_right = 320
	box.offset_top = 20
	box.add_theme_constant_override("separation", 4)
	add_child(box)

	var strip := ColorRect.new()
	strip.color = F1Theme.RED
	strip.custom_minimum_size = Vector2(96, 10)
	strip.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	box.add_child(strip)

	var title := Label.new()
	title.text = "APEX GP"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_override("font", F1Theme.font("black"))
	title.add_theme_font_size_override("font_size", 96)
	title.add_theme_color_override("font_color", Color.WHITE)
	box.add_child(title)

	var subtitle_row := HBoxContainer.new()
	subtitle_row.add_theme_constant_override("separation", 14)
	subtitle_row.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_child(subtitle_row)
	subtitle_row.add_child(F1Theme.sep(F1Theme.RED, 16.0))
	var subtitle := Label.new()
	subtitle.text = "SEASON ONE"
	subtitle.add_theme_font_override("font", F1Theme.font("semibold"))
	subtitle.add_theme_font_size_override("font_size", 20)
	subtitle.add_theme_color_override("font_color", F1Theme.TEXT_DIM)
	subtitle_row.add_child(subtitle)


func _add_buttons() -> void:
	var box := VBoxContainer.new()
	box.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	box.anchor_left = 0.5
	box.anchor_right = 0.5
	box.anchor_top = 0.5
	box.anchor_bottom = 0.5
	box.offset_left = -200
	box.offset_right = 200
	box.offset_top = -150
	box.add_theme_constant_override("separation", 6)
	add_child(box)

	var play := F1Theme.button("PLAY", 36, Vector2(400, 56))
	play.pressed.connect(func() -> void: _race_setup.visible = true)
	box.add_child(play)

	var career := F1Theme.button("CAREER", 26, Vector2(400, 46))
	career.pressed.connect(
		func() -> void:
			_career_season_panel.rebuild()
			_career_season_panel.visible = true
	)
	box.add_child(career)

	var champ := F1Theme.button("CHAMPIONSHIP", 26, Vector2(400, 46))
	champ.pressed.connect(
		func() -> void:
			_champ_panel.rebuild()
			_champ_panel.visible = true
	)
	box.add_child(champ)

	var tt := F1Theme.button("TIME TRIAL", 26, Vector2(400, 46))
	tt.pressed.connect(func() -> void: _tt_setup.visible = true)
	box.add_child(tt)

	var lan := F1Theme.button("MULTIPLAYER", 26, Vector2(400, 46))
	lan.pressed.connect(func() -> void: _lan_panel.open())
	box.add_child(lan)

	var garage := F1Theme.button("GARAGE", 26, Vector2(400, 46))
	garage.pressed.connect(
		func() -> void: _garage_panel.open(str(Settings.race.get("track", Settings.DEFAULT_TRACK)))
	)
	box.add_child(garage)

	var stats := F1Theme.button("STATS", 26, Vector2(400, 46))
	stats.pressed.connect(func() -> void: _career_panel.visible = true)
	box.add_child(stats)

	var settings := F1Theme.button("SETTINGS", 26, Vector2(400, 46))
	settings.pressed.connect(func() -> void: _settings_panel.visible = true)
	box.add_child(settings)

	play.grab_focus()


func _on_net_race_started(_config: Dictionary) -> void:
	if NetSession.in_race():
		Settings.launch_mode = "race"
		get_tree().change_scene_to_file(MAIN_SCENE)


func _add_footer() -> void:
	var version := Label.new()
	version.text = "APEX GP  v0.19.0"
	version.add_theme_font_override("font", F1Theme.font("bold"))
	version.add_theme_font_size_override("font_size", 16)
	version.add_theme_color_override("font_color", F1Theme.TEXT_DIM)
	version.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	version.offset_left = 24
	version.offset_top = -40
	version.offset_bottom = -16
	add_child(version)

	var note := Label.new()
	note.text = "Fictional league game. Not affiliated with Formula 1."
	note.add_theme_font_override("font", F1Theme.font("regular"))
	note.add_theme_font_size_override("font_size", 14)
	note.add_theme_color_override("font_color", Color(1, 1, 1, 0.4))
	note.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT)
	note.offset_left = -420
	note.offset_top = -38
	note.offset_bottom = -16
	note.offset_right = -24
	note.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	add_child(note)
