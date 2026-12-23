# gdlint: disable=max-file-lines
extends Node3D
## Main scene: loads the selected track (race setup 0.6.0), spawns the player
## car + 7 AI cars, runs the offline race session (grid start, countdown,
## positions, Overtake Mode, aero wake) and wires camera / HUD / touch controls.
## Time Trial (phase 1) stays available: APEX_MODE=tt — with a best-lap ghost
## and track limits. APEX_TRACK env overrides the saved track choice.

const RACE_CONFIG_PATH := "res://assets/data/race_config.json"
const ENVIRONMENT_MODEL_PATH := "res://assets/models/environment/endurance_run.glb"
## Track margin beyond the road edge that still counts as "on track" (kerbs).
const TRACK_LIMIT_MARGIN_M := 1.5
## The endurance diorama is authored for endurance_run: its own world-space
## road centerline lives in tracks/endurance_run.json, so the scenery stays
## at its authored coordinates. Other tracks run on generated scenery only.
const DIORAMA_TRACK := "endurance_run"
## Recovery teleport distance ahead of the nearest centerline point: long
## enough that R visibly puts the car back on track (the old code selected
## the nearest point, i.e. the exact spot the player was already standing on).
const RESET_AHEAD_M := 12.0

const AI_COLORS := [
	Color(0.88, 0.09, 0.09),
	Color(0.12, 0.45, 0.95),
	Color(0.95, 0.75, 0.1),
	Color(0.1, 0.75, 0.35),
	Color(0.6, 0.2, 0.8),
	Color(0.95, 0.45, 0.1),
	Color(0.5, 0.8, 0.9),
	Color(0.75, 0.75, 0.78),
]

var track: TrackData
var track_id := "endurance_run"
var ai_line: RacingLine
var racing_line_view: RacingLineView
var cars: Array[Car] = []
var drivers: Array[AiDriver] = []
var session: RaceSession
var tt_session: TimeTrial
var qualifying: QualifyingWeekend
var camera_rig: CameraRig
var hud: Hud
var race_hud: RaceHud
var touch_controls: TouchControls
var pause_menu: PauseMenu
var race_audio: RaceAudio
var nitro_fx: NitroFx
var track_limits := TrackLimits.new()
var race_control: RaceControl
var ghost_car: GhostCar
var ghost_recorder := GhostRecorder.new()
var rain_fx: RainFx
var weather_kind := "dry"
var weather_cycle: WeatherCycle
var race_pit: RacePit
var _applied_wetness := -1.0
var _weather_ui_timer := 0.0
var _lights_cache: Array = []
var _base_light_energy: Array[float] = []
var _fog_env: WorldEnvironment = null
var _fog_created := false
var _base_fog: Dictionary = {}
var _race_states: Array = []  # dict pool reused per tick (no churn at 120 Hz)
var _fps_label: Label = null  # always-on FPS chip (Settings.show_fps)
var _fps_next_ms := 0

var _mode := "race"
var _countdown_left := 0.0
var _countdown_total := 3.0
var _lights_shown := 0
var _qualifying := false
var _race_over := false
var _prev_nitro := false
var _touch_overtake := false
var _reset_ready_ms := 0
var _damage_ready_ms := 0

# Dev screenshot hook: APEX_SHOT_DIR=<dir> APEX_SHOT_PLAN="2.0:cockpit,5.0:chase,8.0:top"
# Optional APEX_DRIVE=1 drives the car gently so shots show real action.
# APEX_FAKE_RESULT=1 fabricates a finished race after 2 s (results screen QA
# under software GL: llvmpipe stalls mid-race, see docs/KNOWN_ISSUES.md).
var _shot_dir := ""
var _shot_plan: Array = []  # sorted [[time: float, mode: String], ...]
var _shot_timer := 0.0

# Dev telemetry hook: APEX_TRACE=<seconds> prints car/session state every
# second and quits when the timer runs out (headless drive tests).
var _trace_left := 0.0
var _trace_timer := 0.0
var _trace_elapsed := 0.0

# Dev perf hook: APEX_BENCH=<seconds> samples frame wall time + script
# timings, prints a scene census and quits. QA only (headless runs).
var _bench_hook: ApexBenchHook = null

@onready var debug_overlay: CanvasLayer = $DebugOverlay


func _ready() -> void:
	Settings.apply_quality()
	# 0.10.3 FPS fix: the 120 Hz vehicle/AI hot path saturates weak desktop
	# CPUs (8-car race: ~7 FPS on the QA laptop, physics-bound). The low
	# preset runs the sim at 60 Hz — all game code uses the physics delta —
	# and caps catch-up so a slow frame cannot spiral into 8 physics ticks
	# per frame. Medium/high keep the 120 Hz sim.
	var low := Settings.quality == "low"
	Engine.physics_ticks_per_second = 60 if low else 120
	Engine.max_physics_steps_per_frame = 2 if low else 4
	_pick_track()
	var mode := OS.get_environment("APEX_MODE")
	if mode.is_empty():
		mode = Settings.launch_mode
	if mode == "tt":
		_mode = "tt"
	elif mode == "championship":
		_mode = "championship"
	elif mode == "career":
		_mode = "career"
	# A LAN race is always a plain race: the saved launch mode may still say
	# "championship", but its points/results must not absorb a LAN match.
	if NetSession.in_race():
		_mode = "race"
	var text := FileAccess.get_file_as_string(Settings.track_path(track_id))
	track = TrackData.parse(text, Settings.track_path(track_id))
	if track == null:
		push_error("main: cannot parse track %s" % Settings.track_path(track_id))
		return
	var problems := TrackValidator.validate(track)
	if not problems.is_empty():
		push_error("main: track validation failed: %s" % str(problems))
	TrackBuilder.build(track, self)
	if track_id == DIORAMA_TRACK:
		_add_environment()
	track_limits.cut_committed.connect(_on_cut_committed)
	track_limits.lap_invalidated.connect(_on_lap_invalidated)
	# Perf (0.10.2): scenery and road receive shadows but never cast them;
	# runs before cars exist, so car meshes stay shadow casters.
	_disable_scenery_shadow_casting()

	if _mode == "tt":
		_setup_time_trial()
	else:
		_setup_race()
	_setup_racing_line()
	# Audit: cap directional shadow cascades per quality preset — mobile
	# GPUs spend real time rendering far shadows nobody can see.
	var shadow_dist := Settings.shadow_max_distance()
	for light in SceneQuery.all(self, "DirectionalLight3D"):
		(light as DirectionalLight3D).directional_shadow_max_distance = shadow_dist
	debug_overlay.visible = OS.get_environment("APEX_DEBUG") == "1"
	if Settings.show_fps:
		_fps_label = Label.new()
		_fps_label.text = "-- FPS"
		_fps_label.add_theme_font_size_override("font_size", 16)
		_fps_label.modulate = Color(1, 1, 1, 0.75)
		_fps_label.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
		_fps_label.offset_left = -140.0
		_fps_label.offset_right = -16.0
		_fps_label.offset_top = 10.0
		_fps_label.offset_bottom = 34.0
		_fps_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		add_child(_fps_label)
	_init_bench_hook()
	_init_screenshot_hook()
	if OS.get_environment("APEX_FAKE_RESULT") == "1" and race_hud != null:
		_fake_race_result()
	if not OS.get_environment("APEX_TRACE").is_empty():
		_trace_left = maxf(OS.get_environment("APEX_TRACE").to_float(), 1.0)


## Track id: APEX_TRACK env wins (headless/tests), else the race setup choice.
func _pick_track() -> void:
	if NetSession.in_race():
		track_id = str(NetSession.race_config.get("track", Settings.DEFAULT_TRACK))
	else:
		track_id = OS.get_environment("APEX_TRACK")
		if track_id.is_empty():
			track_id = str(Settings.race.get("track", Settings.DEFAULT_TRACK))
	if Settings.track_path(track_id).is_empty():
		push_warning("main: unknown track '%s', falling back" % track_id)
		track_id = Settings.DEFAULT_TRACK


func _add_environment() -> void:
	var packed: PackedScene = load(ENVIRONMENT_MODEL_PATH)
	if packed == null:
		push_warning("main: environment model missing, scenery skipped")
		return
	var scenery := packed.instantiate() as Node3D
	scenery.name = "SceneryEndurance"
	scenery.position = Vector3.ZERO
	add_child(scenery)
	_add_scenery_collision(scenery)


## The diorama has no collision of its own. Build a static trimesh per mesh so
## the car (and the AI) can drive on the map road; road meshes get asphalt
## grip, everything else is treated as grass/runoff.
func _add_scenery_collision(root: Node) -> void:
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is MeshInstance3D and (n as MeshInstance3D).mesh != null:
			var mi := n as MeshInstance3D
			var mesh_name := String(mi.name)
			# Grid and finish decals sit above the actual asphalt collision.
			if mesh_name.begins_with("C20-65_") or mesh_name.begins_with("C20-66_"):
				continue
			var road := _is_road_mesh(mesh_name)
			var body := StaticBody3D.new()
			body.name = "MapCollision"
			body.collision_layer = 1
			body.collision_mask = 1
			body.set_meta("grip", 1.0 if road else 0.55)
			body.set_meta("surface", "asphalt" if road else "grass")
			var shape := CollisionShape3D.new()
			shape.shape = mi.mesh.create_trimesh_shape()
			if shape.shape is ConcavePolygonShape3D:
				(shape.shape as ConcavePolygonShape3D).backface_collision = true
			body.add_child(shape)
			mi.add_child(body)
		for child in n.get_children():
			stack.append(child)


func _is_road_mesh(mesh_name: String) -> bool:
	for prefix in ["C20-15_", "C20-16_", "C20-17_", "C20-44_"]:
		if mesh_name.begins_with(prefix):
			return true
	return false


func _setup_race() -> void:
	var lan := NetSession.in_race()
	if lan:
		NetSession.clear_race()
	var race_cfg: Dictionary = NetSession.race_config if lan else Settings.race
	var config_text := FileAccess.get_file_as_string(RACE_CONFIG_PATH)
	var config: Dictionary = JSON.parse_string(config_text) as Dictionary
	if config.is_empty():
		push_error("main: cannot parse race config")
		return
		# race setup overrides (0.6.0): laps + AI difficulty from Settings.race
	config["laps"] = clampi(int(race_cfg.get("laps", 5)), 1, 99)
	config["pit_stops"] = bool(race_cfg.get("pit_stops", true))
	weather_kind = _resolve_weather_kind()
	# Live weather (0.19.0): start kind from the setup, deterministic timeline
	# seeded per track/kind (or the LAN START seed) so both peers agree.
	var live_weather := bool(race_cfg.get("dynamic_weather", true))
	if lan:
		live_weather = bool(NetSession.race_config.get("dynamic_weather", live_weather))
	var weather_seed := int(race_cfg.get("seed", 0))
	if not lan:
		weather_seed = (
			int(config.get("ai", {}).get("seed", 1234)) + hash(track_id) + hash(weather_kind)
		)
	weather_cycle = WeatherCycle.new()
	weather_cycle.setup(weather_kind, int(config.get("laps", 5)), weather_seed, live_weather)
	var wetness := weather_cycle.wetness()
	print("[race] weather=%s wetness=%.2f live=%s" % [weather_kind, wetness, str(live_weather)])
	var grid_size: int = config.get("grid_size", 8)
	session = RaceSession.new(track, config, grid_size)
	var grid := session.grid_transforms()
	# Race weekend: one flying qualifying lap before the grid countdown.
	# APEX_QUALIFY=0/1 overrides the saved setting for headless QA.
	var qualify_enabled := bool(race_cfg.get("qualifying", true))
	var qualify_env := OS.get_environment("APEX_QUALIFY")
	if lan:
		qualify_enabled = false
	elif qualify_env == "0" or qualify_env == "off":
		qualify_enabled = false
	elif qualify_env == "1" or qualify_env == "on":
		qualify_enabled = true

	var ai_cfg: Dictionary = config.get("ai", {})
	var levels: Dictionary = ai_cfg.get("levels", {})
	var default_level := str(race_cfg.get("difficulty", "pro"))
	if not levels.has(default_level):
		default_level = str(ai_cfg.get("default_level", "pro"))
	var base_seed: int = ai_cfg.get("seed", 1234)
	var ai_count: int = ai_cfg.get("count", grid_size - 1)
	if lan:
		ai_count = clampi(int(race_cfg.get("ai_count", 6)), 0, 6)
	ai_line = RacingLine.build(track, 2.0, 0.9, 9)
	var vehicle: Dictionary = JSON.parse_string(
		FileAccess.get_file_as_string("res://assets/data/vehicle.json")
	)

	for i in range(grid_size):
		var car: Car
		if i == 0:
			car = VehicleFactory.build(AI_COLORS[0], "PlayerCar")
		elif lan and i == 7:
			car = VehicleFactory.build(AI_COLORS[7], "RemoteCar")
		else:
			car = VehicleFactory.build(AI_COLORS[i % AI_COLORS.size()], "AiCar%d" % i)
		add_child(car)
		var slot := i
		if lan:
			slot = (NetSession.my_slot if i == 0 else (i + 1 if i < 7 else 1 - NetSession.my_slot))
		car.global_transform = grid[slot]
		car.track_wetness = wetness
		cars.append(car)
		var ghost := lan and (i == 7 or (i >= 1 and i <= 6 and not NetSession.is_host_game()))
		if ghost:
			NetSession.prepare_ghost(car)
		if i > 0 and i <= ai_count and (not lan or NetSession.is_host_game()):
			var level: Dictionary = levels.get(default_level, {})
			var tires: Dictionary = vehicle.get("tires", {})
			var ai_compound := TyreCompound.best_for_wetness(wetness, tires)
			car.compound = ai_compound
			var ai_mu_eff := (
				float(level.get("mu_eff", 0.65)) * TyreCompound.grip(ai_compound, wetness, tires)
			)
			var profile := SpeedProfile.build(ai_line, vehicle, ai_mu_eff)
			var driver := AiDriver.new()
			add_child(driver)
			driver.setup(car, track, ai_line, profile, level, base_seed + i * 17)
			driver.frozen = true
			drivers.append(driver)
			driver.reset_requested.connect(_on_ai_reset.bind(driver))
	if lan:
		for i in range(cars.size()):
			NetSession.register_car(i, cars[i])
	# Driver-assist toggles from the settings screen were stored but never
	# applied (0.10.4 bug); wire them to the player car now. AI keeps its own
	# assist stack from AiDriver.setup.
	cars[0].assists_on = Settings.assists.duplicate()
	cars[0].compound = TyreCompound.sanitize(str(race_cfg.get("tyre", "slick")))
	# Garage setup (0.17.0) applies to the local player everywhere; career
	# upgrades (budget tree) only in career races, other modes stay spec.
	var career_upgrades: Dictionary = {}
	if _mode == "career":
		career_upgrades = CareerSeasonStore.new().upgrades()
	cars[0].apply_tuning(SetupStore.new().load_for(track_id), career_upgrades)
	# Fuel (0.18.0): every locally simulated car carries race fuel as mass.
	# Remote LAN ghosts are skipped (their physics is disabled anyway).
	var fuel_cfg: Dictionary = vehicle.get("fuel", {})
	var fuel_per_lap := float(fuel_cfg.get("per_lap_kg", 12.0))
	var race_fuel := Car.race_fuel_kg(int(config["laps"]), fuel_cfg)
	var lap_len := track.lap_length()
	for j in range(cars.size()):
		var simulated := j == 0 or not lan or (NetSession.is_host_game() and j <= ai_count)
		if simulated:
			cars[j].setup_fuel(race_fuel, fuel_per_lap, lap_len)
	for j in range(cars.size()):
		var st: Dictionary = {
			"pos": cars[j].global_transform.origin,
			"forward": -cars[j].global_transform.basis.z,
			"speed": 0.0,
		}
		_race_states.append(st)
	camera_rig = CameraRig.new(cars[0])
	add_child(camera_rig)
	camera_rig.cockpit_camera.current = true
	camera_rig.mode_changed.connect(_on_camera_mode_changed)

	race_hud = RaceHud.new(cars[0], session, 0, weather_kind)
	add_child(race_hud)
	race_hud.attach_minimap(track, cars)
	race_hud.set_weather_dynamic(weather_cycle.kind(), weather_cycle.forecast(0.0))
	if lan:
		var rival_tag := "P1" if NetSession.my_slot == 1 else "P2"
		var rival_name := "PLAYER 1" if NetSession.my_slot == 1 else "PLAYER 2"
		race_hud.set_driver_identity(7, rival_tag, rival_name, Color(0.35, 0.6, 1.0))
		NetSession.opponent_left.connect(_on_net_opponent_left)
	race_control = RaceControl.new(track, session, cars, race_hud)
	race_pit = RacePit.new()
	race_pit.setup(track, session, cars, drivers, race_hud, weather_kind)
	race_hud.visible = not qualify_enabled
	touch_controls = TouchControls.new()
	add_child(touch_controls)
	pause_menu = PauseMenu.new()
	add_child(pause_menu)
	touch_controls.pause_pressed.connect(func() -> void: pause_menu.toggle())
	touch_controls.reset_pressed.connect(_reset_car)
	touch_controls.reverse_pressed.connect(_reverse_player)
	touch_controls.overtake_pressed.connect(func() -> void: _touch_overtake = true)
	touch_controls.overtake_released.connect(func() -> void: _touch_overtake = false)
	touch_controls.set_overtake_enabled(not qualify_enabled)
	race_audio = RaceAudio.new(cars[0])
	add_child(race_audio)
	nitro_fx = NitroFx.new()
	add_child(nitro_fx)

	_applied_wetness = wetness
	_update_wet_visuals(wetness)

	_countdown_total = float(config.get("start", {}).get("countdown_s", 3.0))

	session.lap_completed.connect(_on_race_lap_completed)
	cars[0].body_entered.connect(_on_player_contact)
	if qualify_enabled:
		_begin_qualifying(grid)
	else:
		_begin_race_countdown()


## Start the qualifying weekend (0.13.0); see QualifyingWeekend.
func _begin_qualifying(grid: Array[Transform3D]) -> void:
	_qualifying = true
	qualifying = QualifyingWeekend.new()
	qualifying.setup(
		self,
		cars,
		drivers,
		track,
		track_limits,
		race_hud,
		touch_controls,
		RaceRecords.championship_names(_mode),
		grid
	)
	qualifying.finished.connect(_on_qualifying_finished)
	qualifying.start()


func _on_qualifying_finished() -> void:
	_qualifying = false
	qualifying = null
	_begin_race_countdown()


func _begin_race_countdown() -> void:
	_countdown_left = _countdown_total
	_lights_shown = 0
	race_hud.visible = true
	race_hud.start_lights.show_lights(0)
	race_hud.show_message("GET READY")
	if touch_controls != null:
		touch_controls.set_overtake_enabled(true)


## Racing-line assist (0.14.3): a static ribbon on the asphalt plus the same
## ideal line on the minimap. Built from the AI line so the visual and the
## bots always agree; the assist toggle only controls visibility.
func _setup_racing_line() -> void:
	if ai_line == null or ai_line.points.is_empty():
		return
	var enabled := bool(Settings.assists.get("racing_line", false))
	racing_line_view = RacingLineView.new()
	add_child(racing_line_view)
	racing_line_view.build(ai_line.points)
	racing_line_view.visible = enabled
	if race_hud != null:
		race_hud.set_racing_line(ai_line.points, enabled)
	elif hud != null:
		hud.set_racing_line(ai_line.points, enabled)


func _setup_time_trial() -> void:
	var car := VehicleFactory.build()
	add_child(car)
	car.assists_on = Settings.assists.duplicate()
	car.apply_tuning(SetupStore.new().load_for(track_id))
	car.global_transform = TrackBuilder.spawn_transform(track)
	cars.append(car)  # single-car session: keeps _update_* paths uniform
	tt_session = TimeTrial.new(track)
	# racing line feeds the APEX_DRIVE QA driver (ghost/screenshot runs)
	ai_line = RacingLine.build(track, 2.0, 0.9, 9)
	camera_rig = CameraRig.new(car)
	add_child(camera_rig)
	camera_rig.cockpit_camera.current = true
	camera_rig.mode_changed.connect(_on_camera_mode_changed)
	hud = Hud.new(car, tt_session)
	add_child(hud)
	hud.attach_context(track, track_limits)
	var touch := TouchControls.new()
	add_child(touch)
	touch.set_overtake_enabled(false)  # solo Time Trial: no car to attack
	pause_menu = PauseMenu.new()
	add_child(pause_menu)
	touch.pause_pressed.connect(func() -> void: pause_menu.toggle())
	touch.reset_pressed.connect(_reset_car)
	touch.reverse_pressed.connect(_reverse_player)
	touch.overtake_pressed.connect(func() -> void: _touch_overtake = true)
	touch.overtake_released.connect(func() -> void: _touch_overtake = false)
	race_audio = RaceAudio.new(car)
	add_child(race_audio)
	nitro_fx = NitroFx.new()
	add_child(nitro_fx)

	ghost_car = GhostCar.new()
	add_child(ghost_car)
	var ghost := GhostRecorder.load_best(track.track_name)
	if not ghost.is_empty():
		ghost_car.play_recording(ghost)
	tt_session.lap_completed.connect(_on_tt_lap_completed)
	car.body_entered.connect(_on_player_contact)


func _physics_process(delta: float) -> void:
	if _mode == "tt":
		if tt_session != null and not cars.is_empty():
			tt_session.update(cars[0].global_transform.origin, delta)
			_update_feedback(delta)
			_update_ghost_recording(delta)
		return
	if _qualifying and qualifying != null:
		qualifying.update(delta)
		_update_feedback(delta)
		_update_track_limits(delta)
		return
	_update_race(delta)


func _update_race(delta: float) -> void:
	if session == null:
		return

		# player input is blocked until the green flag (jump start = no go
		# penalty model yet, phase 7 rules); AI DRS is handled by AiDriver
	if not session.started and not _race_over:
		_countdown_left -= delta
		var step := _countdown_total / 5.0
		var elapsed := _countdown_total - _countdown_left
		var lights := clampi(1 + int(elapsed / step), 0, 5)
		if lights != _lights_shown:
			_lights_shown = lights
			Sfx.start_light()
		race_hud.start_lights.show_lights(lights)
		if _countdown_left <= 0.0:
			session.start_race()
			race_control.start()
			for driver in drivers:
				driver.frozen = false
			cars[0].external_input = null
			race_hud.start_lights.lights_out()
			Sfx.lights_out()
			Vibration.green_flag()
			race_hud.show_message("GO!")
		else:
			race_hud.show_message(str(ceil(_countdown_left)))
			cars[0].external_input = {
				"throttle": 0.0,
				"brake": 1.0,
				"steer": 0.0,
				"nitro": false,
				"shift_up": false,
				"shift_down": false,
			}
	race_pit.update(delta)
	for i in range(cars.size()):
		var state: Dictionary = _race_states[i]
		state["pos"] = cars[i].global_transform.origin
		state["forward"] = -cars[i].global_transform.basis.z
		state["speed"] = NetSession.speed_for(i, cars[i].linear_velocity.length())
	session.update(_race_states, delta)
	race_control.update(_race_states, delta)
	_update_weather(delta)
	_update_ai_context()

	for i in range(cars.size()):
		cars[i].aero_wake_df = session.wake_df(i)
		cars[i].aero_wake_drag = session.wake_drag(i)
		if i == 0:
			_update_player_overtake()
	_update_feedback(delta)
	_update_track_limits(delta)
	if not _race_over and not session.classification.is_empty():
		_race_over = true
		Sfx.finish()
		var champ := {}
		if _mode == "championship":
			champ = RaceRecords.record_championship(session)
		elif _mode == "career":
			champ = RaceRecords.record_career_round(_mode, session)
		race_hud.show_results(session.classification, RaceRecords.championship_names(_mode), champ)
		if not NetSession.in_race():
			RaceRecords.record_career(track_id, session)
		print("[race] classified, career recorded")


## Shared per-tick feedback: nitro fx + camera shake + haptic edges.
func _update_feedback(delta: float) -> void:
	if cars.is_empty() or camera_rig == null:
		return
	var car := cars[0]
	var speed := car.linear_velocity.length()
	# nitro keeps its own shake; kerb rumble adds on top (0..0.6)
	camera_rig.shake_level = maxf(1.0 if car.nitro_active else 0.0, car.kerb_level * 0.6)
	if nitro_fx != null:
		nitro_fx.set_state(car.nitro_active, speed, delta)
	if car.nitro_active and not _prev_nitro:
		Vibration.nitro_pulse()
	_prev_nitro = car.nitro_active


## Track-limits: measures the player against the road edge (road + margin).
func _update_track_limits(delta: float) -> void:
	if track == null or cars.is_empty():
		return
	# The pit lane sits outside the road edge by design; do not book track
	# limits cuts while the player is on a stop (0.14.0).
	if race_pit != null and race_pit.player_in_pit():
		return
	var progress := 0.0
	if _mode == "tt" and tt_session != null:
		progress = tt_session.progress()
	elif _qualifying and qualifying != null:
		progress = qualifying.session.progress()
	elif session != null and not session.progress.is_empty():
		progress = maxf(session.progress[0], 0.0)
	var n := track.point_count()
	var idx := clampi(int(progress * float(n)), 0, n - 1)
	var half := track.widths[idx] * 0.5 + TRACK_LIMIT_MARGIN_M
	var off := cars[0].global_transform.origin.distance_to(track.points[idx]) > half
	track_limits.update(off, cars[0].linear_velocity.length(), delta)


func _update_ghost_recording(delta: float) -> void:
	if cars.is_empty() or ghost_car == null:
		return
	var car := cars[0]
	var fwd := -car.global_transform.basis.z
	ghost_recorder.record(
		tt_session.current_lap_time, car.global_transform.origin, atan2(-fwd.x, -fwd.z), delta
	)


func _on_tt_lap_completed(lap_time: float, is_best: bool) -> void:
	track_limits.reset_lap()
	if not is_best or not track_limits.lap_valid():
		return
	var samples := ghost_recorder.finish_lap()
	if GhostRecorder.save_best(track.track_name, lap_time, samples):
		ghost_car.play_recording(samples)


func _on_race_lap_completed(car_index: int, _lap_time: float) -> void:
	if car_index == 0:
		track_limits.reset_lap()
	race_pit.on_lap_completed(car_index)


func _on_cut_committed(count: int) -> void:
	if race_hud != null:
		race_hud.show_track_limits(count)
	elif hud != null:
		hud.show_message("TRACK LIMITS %d/%d" % [count, TrackLimits.LIMITS_PER_LAP])


func _on_lap_invalidated(count: int) -> void:
	if race_control != null and race_control.on_track_limits_invalidated():
		return
	if race_hud != null:
		race_hud.show_track_limits(count, true)
	if hud != null:
		hud.show_invalid_lap()


func _on_player_contact(body: Node) -> void:
	if cars.is_empty():
		return
	var speed := cars[0].linear_velocity.length()
	if speed < 5.0:
		return
	var strength := clampf(speed / 30.0, 0.2, 1.0)
	if camera_rig != null:
		camera_rig.add_shake_impulse(strength)
	Vibration.crash(strength)
	if race_control != null:
		race_control.on_contact(body)
	# Impact damage (0.18.0): only real race sessions, rate-limited so a
	# barrier scrape does not stack several contacts into one crash.
	var can_damage := _mode != "tt" and not _qualifying and not _race_over
	if can_damage and speed >= 8.0:
		var now := Time.get_ticks_msec()
		if now >= _damage_ready_ms:
			_damage_ready_ms = now + 400
			cars[0].apply_impact_damage(clampf((speed - 6.0) / 22.0, 0.0, 1.25))


## Visual QA: fabricate a classified race through the real results path so
## the classification screen (and the championship table in 0.8.0) can be
## screenshotted without driving laps under software GL. Writes the round to
## the season store like a real finish (QA-only env gate).
func _fake_race_result() -> void:
	await get_tree().create_timer(2.0).timeout
	var order := [2, 1, 0, 3, 4, 5, 6, 7]  # YOU crosses the line in P3
	for rank in range(order.size()):
		(
			session
			. classification
			. append(
				{
					"position": rank + 1,
					"car_index": int(order[rank]),
					"laps": session.total_laps,
					"best_lap": 62.4 + float(rank) * 0.3,
					"finish_time": 190.0 + float(rank) * 1.7,
				}
			)
		)
	_race_over = true
	var champ := {}
	if _mode == "championship":
		champ = RaceRecords.record_championship(session)
	elif _mode == "career":
		champ = RaceRecords.record_career_round(_mode, session)
	race_hud.show_results(session.classification, RaceRecords.championship_names(_mode), champ)
	print("[race] fake result shown (APEX_FAKE_RESULT)")


## Per-tick AI race context (0.11.0; Overtake in 0.12.0): attack window,
## overtake side, traffic braking. The drivers themselves only know their own
## line; this is the race director's view of the pack.
func _update_ai_context() -> void:
	if session == null or track == null or ai_line == null:
		return
	var caution := race_control != null and race_control.caution() and not _race_over
	for j in range(drivers.size()):
		var i := j + 1
		if i >= cars.size():
			break
		var driver := drivers[j]
		driver.pace_scale = 0.6 if caution else (0.9 if session.blue_flag_for(i) else 1.0)
		driver.overtake_available = session.overtake_available(i) and not _race_over and not caution
		driver.traffic_brake = 0.0
		var desired := driver.base_offset_m
		var ahead := session.ahead_of(i)
		if ahead >= 0:
			# Progress is projection-based; on a dense grid two cars can differ
			# by a fraction of a point and the wrap makes a car BEHIND read as
			# "ahead" by a few metres. The leader then brakes full force for
			# the whole straight. World-space direction is authoritative here:
			# ignore the target unless it is physically in front.
			var my_pos := cars[i].global_transform.origin
			var ahead_pos := cars[ahead].global_transform.origin
			var idx := session.track_index_of(i)
			var along := (ahead_pos - my_pos).dot(track.direction_at(idx))
			if along < -1.0:
				ahead = -1
		if ahead >= 0:
			var gap := session.gap_to_ahead_m(i)
			var idx := session.track_index_of(i)
			var side := track.side_at(idx)
			var ahead_pos := cars[ahead].global_transform.origin
			var my_pos := cars[i].global_transform.origin
			var lateral := (ahead_pos - my_pos).dot(side)
			var speed := cars[i].linear_velocity.length()
			var ahead_speed := NetSession.speed_for(ahead, cars[ahead].linear_velocity.length())
			# Aggressive drivers commit from further back; rookies wait until
			# they are almost in the gearbox before pulling out.
			var trigger := lerpf(10.0, 28.0, driver.aggression)
			if speed > 12.0 and gap < trigger:
				var pass_dir := 0.0
				if absf(lateral) > 0.25:
					pass_dir = -signf(lateral)
				elif idx >= 0 and idx < ai_line.curvature.size():
					var k := ai_line.curvature[idx]
					pass_dir = -signf(k) if absf(k) > 1.0e-5 else -1.0
				else:
					pass_dir = -1.0
				var max_off := maxf(track.widths[idx] * 0.5 - 1.2, 0.4)
				var line_off := ai_line.offsets[idx] if idx < ai_line.offsets.size() else 0.0
				var desired_abs := clampf(line_off + pass_dir * 2.4, -max_off, max_off)
				desired = desired_abs - line_off
				# Do not drive through the car ahead. Brake only when
				# directly behind; once alongside, hold the pass.
				if gap < 5.0 and absf(lateral) < 1.2:
					driver.traffic_brake = clampf((5.0 - gap) / 4.0, 0.2, 1.0)
			elif gap < 12.0 and absf(lateral) < 1.2 and speed > 8.0 and speed > ahead_speed + 2.0:
				# Standing starts: eight cars sit 8 m apart in the same
				# column. Braking before ~30 km/h made the whole grid jam
				# itself; only lift for a genuinely slower car at speed.
				driver.traffic_brake = clampf((12.0 - gap) / 12.0, 0.1, 0.6)
		driver.target_offset_m = desired


## Player Overtake Mode (0.12.1): the battery is always the player's to spend
## while the car is fast enough; no one-second gap or track zone. AI keeps its
## attack-window rule so it does not waste charge in clean air.
## Active aero itself is automatic, so there is no manual wing button.
func _update_player_overtake() -> void:
	var car := cars[0]
	var available := session.started and not _race_over
	car.overtake_requested = (
		available and (Input.is_action_pressed("overtake") or _touch_overtake)
	)


func _on_ai_reset(driver: AiDriver) -> void:
	driver.reset_to_line()


func _on_camera_mode_changed(label: String) -> void:
	Sfx.select()
	if race_hud != null:
		race_hud.show_message("CAMERA: " + label)
	elif hud != null:
		hud.show_message("CAMERA: " + label)


func _process(delta: float) -> void:
	if _bench_hook != null and _bench_hook.active():
		_bench_tick(delta)
	if _fps_label != null:
		var now_ms := Time.get_ticks_msec()
		if now_ms >= _fps_next_ms:
			_fps_next_ms = now_ms + 500
			_fps_label.text = "%d FPS" % Engine.get_frames_per_second()
	if _trace_left > 0.0:
		_trace_left -= delta
		_trace_timer += delta
		_trace_elapsed += delta
		if _trace_timer >= 1.0:
			_trace_timer = 0.0
			_print_trace()
		if _trace_left <= 0.0:
			get_tree().quit()
	if _shot_plan.is_empty():
		return
	_shot_timer += delta
	while not _shot_plan.is_empty() and _shot_timer >= float(_shot_plan[0][0]):
		var mode: String = _shot_plan.pop_front()[1]
		_capture_shot(mode)


## Dev telemetry: one line per car with speed, nearest centerline index and
## how far it is from the centerline. Used by headless drive tests (race + tt).
func _print_trace() -> void:
	if session == null and tt_session == null:
		return
	var laps := 0
	var running := false
	if session != null:
		running = session.started
		if not session.laps_completed.is_empty():
			laps = session.laps_completed[0]
	elif tt_session != null:
		running = true
		laps = tt_session.lap_count
	var parts: Array[String] = []
	for i in range(cars.size()):
		var car := cars[i]
		var pos := car.global_transform.origin
		var best_i := 0
		var best_d := INF
		for j in range(track.point_count()):
			var d := pos.distance_squared_to(track.points[j])
			if d < best_d:
				best_d = d
				best_i = j
		var lap_str := ""
		if session != null and i < session.laps_completed.size():
			lap_str = " lap=%d" % session.laps_completed[i]
		(
			parts
			. append(
				(
					"%d:%s v=%.1f g=%d th=%.2f br=%.2f idx=%d off=%.1f y=%.2f%s"
					% [
						i,
						"P" if i == 0 else "AI",
						NetSession.speed_for(i, car.linear_velocity.length()) * 3.6,
						car.powertrain.gear if car.powertrain != null else -1,
						(
							float(car.last_input.get("throttle", 0.0))
							if not car.last_input.is_empty()
							else -1.0
						),
						(
							float(car.last_input.get("brake", 0.0))
							if not car.last_input.is_empty()
							else -1.0
						),
						best_i,
						sqrt(best_d),
						pos.y,
						lap_str,
					]
				)
			)
		)
	print(
		(
			"[trace] t=%.1f started=%s laps=%d %s"
			% [_trace_elapsed, str(running), laps, " | ".join(parts)]
		)
	)


## Weather kind for this race (0.10.0): APEX_WEATHER env wins (QA/tests),
## then the championship round calendar, then the setup screen choice.
func _resolve_weather_kind() -> String:
	if NetSession.in_race():
		return WeatherState.sanitize(
			str(NetSession.race_config.get("weather", WeatherState.DEFAULT_TYPE))
		)
	var env := OS.get_environment("APEX_WEATHER")
	if WeatherState.is_valid(env):
		return env
	if _mode == "championship":
		return WeatherState.sanitize(
			str(ChampionshipStore.new().next_round().get("weather", WeatherState.DEFAULT_TYPE))
		)
	return WeatherState.sanitize(str(Settings.race.get("weather", WeatherState.DEFAULT_TYPE)))


## Race progress 0..1 of the leader (completed laps + current lap fraction),
## used to drive the live-weather timeline.
func _race_progress_fraction() -> float:
	if session == null or cars.is_empty():
		return 0.0
	var best := 0.0
	for i in range(mini(session.laps_completed.size(), cars.size())):
		var done := float(session.laps_completed[i]) + clampf(session.progress[i], 0.0, 1.0)
		best = maxf(best, done)
	return clampf(best / float(maxi(session.total_laps, 1)), 0.0, 1.0)


## Live weather tick (0.19.0): advances wetness toward the current phase,
## then pushes grip/wear, road look, rain particles and the HUD forecast at a
## throttled cadence (0.4 s) so the 120 Hz physics step stays cheap.
func _update_weather(delta: float) -> void:
	if weather_cycle == null or session == null or not session.started:
		return
	var progress := _race_progress_fraction()
	var wet := weather_cycle.update(delta, progress)
	_weather_ui_timer += delta
	if _weather_ui_timer < 0.4:
		return
	_weather_ui_timer = 0.0
	if absf(wet - _applied_wetness) > 0.012 or (wet <= 0.03 and _applied_wetness > 0.03):
		_applied_wetness = wet
		_update_wet_visuals(wet)
		for car in cars:
			car.track_wetness = wet
		if race_pit != null:
			race_pit.set_weather_kind(weather_cycle.kind())
	if race_hud != null:
		race_hud.set_weather_dynamic(weather_cycle.kind(), weather_cycle.forecast(progress))


func _update_wet_visuals(wetness: float) -> void:
	if wetness > 0.0 or not _lights_cache.is_empty():
		_apply_wet_look(wetness)
	if wetness > 0.0 or has_meta("wet_scanned"):
		TrackBuilder.apply_wetness(self, wetness)
	if wetness > 0.03:
		if rain_fx == null:
			rain_fx = RainFx.new(wetness, cars)
			add_child(rain_fx)
		else:
			rain_fx.set_wetness(wetness)
	elif rain_fx != null:
		rain_fx.set_wetness(0.0)


## Wet-weather look (0.10.0; idempotent for live weather 0.19.0): darker
## sheen on the generated road ribbon, dimmed sun, thin fog. The imported
## diorama road keeps its authored texture — the rain volume, the spray and
## the dim light still sell the conditions there (KNOWN_ISSUES).
func _apply_wet_look(wetness: float) -> void:
	var wet := clampf(wetness, 0.0, 1.0)
	if _lights_cache.is_empty() and _base_light_energy.is_empty():
		for light in SceneQuery.all(self, "DirectionalLight3D"):
			_lights_cache.append(light)
			_base_light_energy.append((light as DirectionalLight3D).light_energy)
	for i in range(_lights_cache.size()):
		var lamp := _lights_cache[i] as DirectionalLight3D
		if lamp != null:
			lamp.light_energy = _base_light_energy[i] * (1.0 - 0.35 * wet)
	if _fog_env == null:
		var existing := SceneQuery.first(self, "WorldEnvironment") as WorldEnvironment
		if existing != null:
			_fog_env = existing
			_fog_created = false
			if existing.environment != null:
				_base_fog = {
					"enabled": existing.environment.fog_enabled,
					"density": existing.environment.fog_density,
					"color": existing.environment.fog_light_color,
				}
		elif wet > 0.0:
			var env := Environment.new()
			env.fog_enabled = true
			env.fog_density = 0.004 + 0.008 * wet
			env.fog_light_color = Color(0.55, 0.58, 0.62)
			var we := WorldEnvironment.new()
			we.environment = env
			add_child(we)
			_fog_env = we
			_fog_created = true
	if _fog_env == null or _fog_env.environment == null:
		return
	var fog_env := _fog_env.environment
	if _fog_created:
		fog_env.fog_enabled = wet > 0.0001
		if wet > 0.0001:
			fog_env.fog_density = 0.004 + 0.008 * wet
			fog_env.fog_light_color = Color(0.55, 0.58, 0.62)
	elif wet > 0.0001:
		fog_env.fog_enabled = true
		fog_env.fog_density = 0.004 + 0.008 * wet
		fog_env.fog_light_color = Color(0.55, 0.58, 0.62)
	elif not _base_fog.is_empty():
		fog_env.fog_enabled = bool(_base_fog.get("enabled", false))
		fog_env.fog_density = float(_base_fog.get("density", 0.0))
		fog_env.fog_light_color = _base_fog.get("color", Color(0.55, 0.58, 0.62))


## Runs one scripted lap segment for screenshot/CI visual checks.
func _init_screenshot_hook() -> void:
	_shot_dir = OS.get_environment("APEX_SHOT_DIR")

	# visual QA: drive the player car with a real AI driver so shots
	# show actual racing (not a blind full-throttle crash)
	var plan := OS.get_environment("APEX_SHOT_PLAN")
	for entry in plan.split(","):
		var parts := entry.split(":")
		if parts.size() == 2 and parts[0].is_valid_float():
			_shot_plan.append([parts[0].to_float(), parts[1]])
	_shot_plan.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	if OS.get_environment("APEX_DRIVE") != "" and not cars.is_empty():
		var vehicle: Dictionary = JSON.parse_string(
			FileAccess.get_file_as_string("res://assets/data/vehicle.json")
		)
		var race_config: Dictionary = JSON.parse_string(
			FileAccess.get_file_as_string(RACE_CONFIG_PATH)
		)
		var level: Dictionary = race_config.get("ai", {}).get("levels", {}).get("pro", {})
		var profile := SpeedProfile.build(ai_line, vehicle, float(level.get("mu_eff", 0.65)))
		var driver := AiDriver.new()
		add_child(driver)
		driver.setup(cars[0], track, ai_line, profile, level, 777)
		driver.frozen = (not session.started and not _qualifying) if _mode != "tt" else false
		drivers.append(driver)


func _capture_shot(mode: String) -> void:
	var temp_cam: Camera3D = null
	if mode == "chase":
		camera_rig.activate_chase()
	elif mode == "cockpit":
		camera_rig.activate_cockpit()
	elif mode == "tcam":
		camera_rig.activate_t_cam()
	elif mode == "tv":
		camera_rig.activate_tv()
	elif mode == "top":
		var center := Vector3.ZERO
		for p in track.points:
			center += p
		center /= float(track.point_count())
		temp_cam = Camera3D.new()
		add_child(temp_cam)
		temp_cam.global_position = center + Vector3.UP * 320.0
		temp_cam.look_at(center, Vector3.FORWARD)
		temp_cam.current = true
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	var path := "%s/shot_%02d_%s.png" % [_shot_dir, int(_shot_timer), mode]
	img.save_png(path)
	print("screenshot saved: ", path)
	if temp_cam != null:
		temp_cam.queue_free()
	camera_rig.activate_cockpit()
	if _shot_plan.is_empty():
		get_tree().quit()


func _unhandled_input(event: InputEvent) -> void:
	if _qualifying and qualifying != null and event.is_action_pressed("ui_accept"):
		if qualifying.skip_results():
			get_viewport().set_input_as_handled()
			return
	# Keyboard shortcut for the mobile PIT button (0.14.0).
	if (
		event is InputEventKey
		and event.pressed
		and not event.echo
		and (event as InputEventKey).physical_keycode == KEY_P
		and race_pit != null
		and not _race_over
	):
		race_pit.toggle_request()
		get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("reset_car"):
		_reset_car()

		# pause (ui_cancel / pause_game) is owned by PauseMenu
	elif event.is_action_pressed("toggle_debug"):
		debug_overlay.visible = not debug_overlay.visible


## Reset the player car onto the track (R key / mobile RESET button). The old
## implementation picked the closest centerline point, which on a car that is
## already on the road is effectively the same spot - players thought the
## button did nothing. Teleport ~12 m further along the centerline instead and
## face down the track; bots already reset to the racing line and stay put.
func _reset_car() -> void:
	if cars.is_empty() or track == null or _race_over or _qualifying:
		return
	# A reset cancels the current pit visit (the limiter must not stick on).
	if race_pit != null:
		race_pit.reset_player_visit()
	var now := Time.get_ticks_msec()
	if now < _reset_ready_ms:
		return
	_reset_ready_ms = now + 800
	var n := track.point_count()
	var best_index := 0
	var best_distance := INF
	for i in range(n):
		var distance := track.points[i].distance_squared_to(cars[0].global_transform.origin)
		if distance < best_distance:
			best_distance = distance
			best_index = i
	var ahead := best_index
	var remaining := RESET_AHEAD_M
	for _step in range(n):
		if remaining <= 0.0:
			break
		var next := ahead + 1
		if next >= n:
			if not track.closed:
				break
			next = 0
		remaining -= track.points[ahead].distance_to(track.points[next])
		ahead = next
	var dir := track.direction_at(ahead)
	var basis := TrackBuilder.alignment_basis(dir)
	var origin := track.points[ahead] + Vector3.UP * 0.6
	cars[0].reset_to(Transform3D(basis, origin))
	if race_hud != null:
		race_hud.show_message("CAR RESET")
	elif hud != null:
		hud.show_message("CAR RESET")


## Leaving the race scene closes an active LAN session (0.16.0), so returning
## to the menu never leaves a half-dead peer behind.
func _exit_tree() -> void:
	if NetSession.in_race():
		NetSession.end_race()


## LAN: the other human left, so a two-player race cannot continue.
func _on_net_opponent_left() -> void:
	if race_hud != null:
		race_hud.show_message("OPPONENT LEFT", "flag", "RACE ABORTED", F1Theme.YELLOW)
	await get_tree().create_timer(2.0).timeout
	if not is_inside_tree():
		return
	NetSession.end_race()
	get_tree().change_scene_to_file("res://scenes/menu.tscn")


## Mobile REV button: same path as the keyboard B action.
func _reverse_player() -> void:
	if cars.is_empty():
		return
	if cars[0].toggle_reverse():
		var msg := "REVERSE" if cars[0].powertrain.gear == 0 else "1ST GEAR"
		if race_hud != null:
			race_hud.show_message(msg)
		elif hud != null:
			hud.show_message(msg)
	elif race_hud != null:
		race_hud.show_message("SLOW DOWN TO REVERSE")
	elif hud != null:
		hud.show_message("SLOW DOWN TO REVERSE")


## Dev perf hook: APEX_BENCH=<seconds> (QA only). Optional APEX_TICKS=<n>
## overrides Engine.physics_ticks_per_second so one binary A/Bs tick rates.
## Implementation lives in ApexBenchHook (0.12.2 audit: main.gd file size).
func _init_bench_hook() -> void:
	_bench_hook = ApexBenchHook.new(self)


func _bench_tick(delta: float) -> void:
	_bench_hook.tick(delta)


## Turns shadow casting off for every MeshInstance3D in the scenery and
## the generated track (they only receive shadows). Runs before cars
## exist, so car meshes stay casters. QA census 0.10.2: casters
## 328 -> ~90 on a full grid.
func _disable_scenery_shadow_casting() -> void:
	var stack: Array[Node] = [self]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is MeshInstance3D:
			(n as MeshInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		for child in n.get_children():
			stack.append(child)
