class_name FeatureChecks
extends RefCounted
## Feature checks for 0.6.0 (race setup, volumes/buses, track limits, ghost,
## career-lite, minimap, nitro fx, cockpit wheel, vibration, menu music).
## Call FeatureChecks.run(check, root).
##
## NOTE: --script runs do not instantiate autoloads, so autoload identifiers
## (Settings / Sfx) must never appear here. Scripts are load()ed at runtime
## and used through their own instances / statics / constant maps instead.

const MENU_LOOP := "res://assets/audio/music/menu_loop.ogg"


static func run(check: Callable, root: Node) -> void:
	print("[features]")
	var settings_script: GDScript = load("res://scripts/settings.gd")
	var settings: Node = settings_script.new()
	_test_track_registry(check, settings, settings_script)
	_test_audio_settings(check, settings)
	_test_menu_music(check)
	_test_track_limits(check)
	_test_race_flags(check)
	_test_race_penalties(check)
	_test_ghost_pipeline(check, root)
	_test_career_store(check)
	_test_hud_widgets(check, root)
	_test_input_feedback(check)
	_test_physics_extras(check)
	_test_lan_codec(check)
	_test_garage_setup(check)
	_test_career_season(check)
	_test_fuel_and_damage(check)
	_test_live_weather_and_tracks(check)
	settings.free()


# ------------------------------------------------------------ settings


static func _test_track_registry(
	check: Callable, settings: Node, settings_script: GDScript
) -> void:
	check.call(settings.track_path("endurance_run") != "", "track registry maps endurance_run")
	check.call(settings.track_path("alpha_loop") == "", "alpha_loop removed from the registry")
	check.call(settings.track_path("nope") == "", "unknown track id maps to empty path")
	check.call(settings.track_name("endurance_run") == "ENDURANCE RUN", "track display name lookup")
	check.call(settings.track_name("custom") == "CUSTOM", "unknown track name falls back to id")
	check.call(settings.track_path("velocity_bay") != "", "track registry maps velocity_bay")
	check.call(settings.track_path("harbor_twist") != "", "track registry maps harbor_twist")
	var laps: Array = settings_script.get_script_constant_map().get("LAP_CHOICES", [])
	var levels: Array = settings_script.get_script_constant_map().get("AI_LEVELS", [])
	check.call(
		laps.has(int(settings.race.get("laps", 5))), "saved race lap count is a legal choice"
	)
	check.call(
		levels.has(str(settings.race.get("difficulty", "pro"))),
		"saved AI difficulty is a legal level"
	)


static func _test_audio_settings(check: Callable, settings: Node) -> void:
	settings.apply_volumes()
	check.call(AudioServer.get_bus_index("Music") >= 0, "Music bus exists")
	check.call(AudioServer.get_bus_index("SFX") >= 0, "SFX bus exists")
	var music_idx := AudioServer.get_bus_index("Music")
	var saved := float(settings.volumes.get("music", 0.55))
	settings.volumes["music"] = 0.0
	settings.apply_volumes()
	check.call(AudioServer.is_bus_mute(music_idx), "music volume 0 mutes the bus")
	settings.volumes["music"] = saved
	settings.apply_volumes()
	check.call(not AudioServer.is_bus_mute(music_idx), "music volume restored unmutes the bus")
	# round-trip through the save file
	var sfx_saved := float(settings.volumes.get("sfx", 1.0))
	settings.volumes["sfx"] = 0.42
	settings.save_settings()
	settings.volumes["sfx"] = 1.0
	settings.load_settings()
	check.call(
		absf(float(settings.volumes.get("sfx", 0.0)) - 0.42) < 0.001,
		"volume round-trips through settings.cfg"
	)
	settings.volumes["sfx"] = sfx_saved
	settings.save_settings()


# ------------------------------------------------------------ race flags


static func _test_race_flags(check: Callable) -> void:
	var flags := RaceFlags.new()
	var seen: Array[String] = []
	flags.changed.connect(func(flag: String) -> void: seen.append(flag))
	flags.start()
	var stopped: Array = [{"speed": 0.0, "finished": false, "on_track": true}]
	for i in range(7):
		flags.update(stopped, 0.5)
	check.call(not flags.yellow, "yellow flag waits out the start grace")
	flags.update(stopped, 1.0)
	flags.update(stopped, 0.6)
	check.call(flags.yellow, "stopped car on track throws a yellow")
	var moving: Array = [{"speed": 30.0, "finished": false, "on_track": true}]
	flags.update(moving, 5.1)
	check.call(not flags.yellow, "green returns once the track is clear")
	check.call(seen == ["yellow", "green"], "flag changes are announced in order")
	var off_flags := RaceFlags.new()
	off_flags.start()
	var parked: Array = [{"speed": 0.0, "finished": false, "on_track": false}]
	for i in range(12):
		off_flags.update(parked, 0.5)
	check.call(not off_flags.yellow, "a car parked off track does not caution the race")


# --------------------------------------------------------- race penalties


static func _test_race_penalties(check: Callable) -> void:
	var track := TrackData.load_from("res://tests/fixtures/alpha_loop.json")
	var config := {"laps": 1, "pit_stops": false}
	var session := RaceSession.new(track, config, 2)
	session.start_race()
	session.add_penalty(0, 5.0, "TRACK LIMITS")
	session.add_penalty(0, 5.0, "CONTACT")
	session.add_penalty(0, 5.0, "CONTACT")
	check.call(is_equal_approx(session.penalty_seconds[0], 15.0), "penalties accumulate")
	check.call(session.penalty_reasons[0] == "TRACK LIMITS + CONTACT", "penalty reasons merge once")
	# classification applies the penalty to the finish time
	session.laps_completed[0] = 1
	session.laps_completed[1] = 1
	session.finished[0] = true
	session.finished[1] = true
	session.finish_time[0] = 100.0
	session.finish_time[1] = 108.0
	var states: Array = []
	for i in range(2):
		states.append({"pos": track.points[0], "forward": track.direction_at(0), "speed": 0.0})
	session.update(states, 0.01)
	check.call(not session.classification.is_empty(), "penalty race is classified")
	if session.classification.size() == 2:
		check.call(
			int(session.classification[0]["car_index"]) == 1, "penalty drops the player to P2"
		)
		check.call(
			str(session.classification[1]["note"]) == "+15s TRACK LIMITS + CONTACT",
			"results note lists the penalty"
		)
	# blue flag: a car a lap ahead is physically right behind the player
	var blue := RaceSession.new(track, config, 2)
	blue.start_race()
	blue.laps_completed[0] = 1
	blue.laps_completed[1] = 2
	blue.progress[0] = 0.50
	blue.progress[1] = 0.499
	check.call(blue.blue_flag_for(0), "blue flag when the leader is right behind a lapped car")
	blue.progress[1] = 0.10
	check.call(not blue.blue_flag_for(0), "no blue flag when the leader is far behind")


# ------------------------------------------------------------ menu music


static func _test_menu_music(check: Callable) -> void:
	var stream := load(MENU_LOOP) as AudioStreamOggVorbis
	check.call(stream != null, "menu music loop loads")
	if stream != null:
		stream.loop = true
		check.call(stream.loop, "menu music loop flag is settable")
	check.call(load("res://scripts/audio/menu_music.gd") != null, "menu_music.gd compiles")


# ------------------------------------------------------------ track limits


static func _test_track_limits(check: Callable) -> void:
	var limits := TrackLimits.new()
	var invalidated_fired := [false]
	limits.lap_invalidated.connect(func(_c: int) -> void: invalidated_fired[0] = true)
	var cut_fired := [0]
	limits.cut_committed.connect(func(c: int) -> void: cut_fired[0] = c)
	# one sustained excursion = one cut
	limits.update(true, 40.0, 0.9)
	check.call(limits.cuts_this_lap == 0, "0.9 s off track does not count yet")
	limits.update(true, 40.0, 0.3)
	check.call(limits.cuts_this_lap == 1 and cut_fired[0] == 1, "sustained excursion counts a cut")
	# back on road: accumulation resets
	limits.update(false, 40.0, 0.5)
	limits.update(true, 40.0, 0.9)
	check.call(limits.cuts_this_lap == 1, "brief kerb hop does not count")
	# slow speed does not count
	limits.update(true, 3.0, 5.0)
	check.call(limits.cuts_this_lap == 1, "off track at crawl speed does not count")
	# two more full excursions -> invalidation (each cut needs 1 s sustained)
	limits.update(true, 40.0, 1.1)
	limits.update(false, 40.0, 0.2)
	limits.update(true, 40.0, 1.1)
	check.call(limits.cuts_this_lap == TrackLimits.LIMITS_PER_LAP, "three cuts accumulate")
	check.call(invalidated_fired[0], "third cut fires lap_invalidated")
	check.call(not limits.lap_valid(), "lap marked invalid after three cuts")
	limits.reset_lap()
	check.call(limits.lap_valid(), "lap crossing restores validity")


# ------------------------------------------------------------ ghost


static func _test_ghost_pipeline(check: Callable, root: Node) -> void:
	var recorder := GhostRecorder.new()
	recorder.start_lap()
	for i in range(30):  # 30 ticks * 1/60 s = 0.5 s -> ~4 samples at 10 Hz
		recorder.record(i * 0.016, Vector3(float(i), 0.0, 0.0), 0.0, 1.0 / 60.0)

		# replay interpolation via GhostCar

		# replay interpolation via GhostCar
	var samples := recorder.finish_lap()
	check.call(samples.size() >= 3, "ghost recorder decimates to ~10 Hz (%d)" % samples.size())
	check.call(recorder.finish_lap().is_empty(), "finish_lap arms the next recording")
	var saved := GhostRecorder.save_best("TEST_TRACK", 61.23, samples)
	check.call(saved, "ghost best lap persists")
	var loaded := GhostRecorder.load_best("TEST_TRACK")
	check.call(loaded.size() == samples.size(), "ghost best lap round-trips")
	check.call(GhostRecorder.load_best("NOPE_TRACK").is_empty(), "missing ghost returns empty")
	# replay interpolation via GhostCar
	var ghost: GhostCar = load("res://scripts/vehicle/ghost_car.gd").new()
	root.add_child(ghost)
	ghost.play_recording(loaded)
	check.call(ghost.visible, "ghost becomes visible with a recording")
	ghost.play_recording([])
	check.call(not ghost.visible, "ghost hides without a recording")
	ghost.queue_free()


# ------------------------------------------------------------ career-lite


static func _test_career_store(check: Callable) -> void:
	CareerStore.record_race("alpha_loop", "race", 1, 8, 61.234, 5)
	CareerStore.record_race("endurance_run", "race", 4, 8, 95.5, 5)
	var stats := CareerStore.stats()
	check.call(int(stats.get("races", 0)) >= 2, "career records races")
	check.call(int(stats.get("wins", 0)) >= 1, "career counts wins")
	check.call(int(stats.get("podiums", 0)) >= 1, "career counts podiums")
	var best: Dictionary = stats.get("best_by_track", {})
	check.call(
		absf(float(best.get("alpha_loop", 0.0)) - 61.234) < 0.01, "career tracks best lap per track"
	)
	# corrupt file falls back to an empty store
	var file := FileAccess.open(CareerStore.SAVE_PATH, FileAccess.WRITE)
	file.store_string("{corrupt json!!")
	file.close()
	var data := CareerStore.load_data()
	check.call(data.get(CareerStore.KEY_RACES, []).is_empty(), "corrupt career file falls back")
	# cleanup: remove the test store so the dev keeps a clean slate
	DirAccess.remove_absolute(CareerStore.SAVE_PATH)


# ------------------------------------------------------------ hud widgets


static func _test_hud_widgets(check: Callable, root: Node) -> void:
	var track_text := FileAccess.get_file_as_string("res://tests/fixtures/alpha_loop.json")
	var track := TrackData.parse(track_text, "res://tests/fixtures/alpha_loop.json")
	check.call(track != null, "alpha_loop parses for widget checks")
	if track == null:
		return
		# minimap: build + feed positions (draw itself needs a renderer)

		# nitro fx: layer under the HUD, state updates without a renderer

		# cockpit wheel: builds rim/spokes/leds (all under RimRoot)

		# menu panels compile (constructing them needs autoloads; probe load only)

		# nitro fx: layer under the HUD, state updates without a renderer

		# cockpit wheel: builds rim/spokes/leds (all under RimRoot)

		# menu panels compile (constructing them needs autoloads; probe load only)
	var minimap := MiniMap.new(track.points)
	root.add_child(minimap)
	minimap.update_positions([Vector3(1, 0, 2), Vector3(5, 0, 7)])
	check.call(minimap.custom_minimum_size == Vector2(230, 150), "minimap has a sane default size")
	minimap.queue_free()
	# nitro fx: layer under the HUD, state updates without a renderer
	var fx: NitroFx = load("res://scripts/hud/nitro_fx.gd").new()
	root.add_child(fx)
	fx.set_state(true, 60.0, 0.016)
	fx.set_state(false, 60.0, 0.5)
	check.call(fx.layer == 5, "nitro fx renders under the HUD layers")
	fx.queue_free()
	var wheel := CockpitWheel.new()
	root.add_child(wheel)
	var rim_root := wheel.get_node("RimRoot") as Node3D
	var gear_label := rim_root.get_node("GearNumber") as Label3D
	var mount_pitch := wheel.rotation.x
	wheel.update_state(0.5, 0.8, 4)
	check.call(rim_root.rotation.z < 0.0, "cockpit wheel rolls clockwise on right steer")
	check.call(gear_label.text == "4", "cockpit wheel displays the forward gear")
	var lit := 0
	for part in rim_root.get_children():
		if part is MeshInstance3D and part.material_override.emission_enabled:
			lit += 1
	check.call(lit == 12, "cockpit wheel lights 12 of 15 LEDs at 80% RPM")
	wheel.update_state(-0.5, 0.0, 0)
	check.call(rim_root.rotation.z > 0.0, "cockpit wheel rolls counterclockwise on left steer")
	check.call(is_equal_approx(wheel.rotation.x, mount_pitch), "steering preserves mount pitch")
	check.call(gear_label.text == "R", "cockpit wheel displays reverse")
	wheel.queue_free()
	# menu panels compile (constructing them needs autoloads; probe load only)
	check.call(load("res://scripts/menu/race_setup.gd") != null, "race_setup.gd compiles")
	check.call(load("res://scripts/menu/career_panel.gd") != null, "career_panel.gd compiles")
	check.call(load("res://scripts/menu/main_menu.gd") != null, "main_menu.gd compiles")


# ------------------------------------------------------------ input feedback


static func _test_input_feedback(check: Callable) -> void:
	var vibration: GDScript = load("res://scripts/ui/vibration.gd")
	check.call(vibration != null, "vibration.gd compiles")
	var constants: Dictionary = vibration.get_script_constant_map()
	var green := 0
	var nitro := 0
	var crash := 0
	for key in constants:  # keys may arrive as StringName — normalize
		var name := String(key)
		if name == "GREEN_FLAG_MS":
			green = int(constants[key])
		elif name == "NITRO_MS":
			nitro = int(constants[key])
		elif name == "CRASH_MS":
			crash = int(constants[key])
	check.call(green > 0 and green < nitro and nitro < crash, "haptic vocabulary is ordered")


# ------------------------------------------------------------ physics extras


static func _test_physics_extras(check: Callable) -> void:
	var car: GDScript = load("res://scripts/vehicle/car.gd")
	# kerb rumble force oscillates under load and vanishes unloaded
	var cfg := {"force_frac": 0.12, "vibration_hz": 18.0}
	check.call(car.kerb_bump_force(0.0, 0.0, cfg) == 0.0, "kerb bump is zero for an unloaded wheel")
	var bump_a: float = car.kerb_bump_force(4000.0, 0.0, cfg)
	var bump_b: float = car.kerb_bump_force(4000.0, 1.0 / 72.0, cfg)
	check.call(absf(bump_b - bump_a) > 1.0, "kerb bump oscillates over a quarter period")
	check.call(car.kerb_bump_force(-1.0, 0.0, cfg) == 0.0, "kerb bump never pulls the wheel down")
	# engine braking only when the throttle is closed, scaled by rpm share
	var ebrake := {"brake_nm": 60.0}
	check.call(
		car.engine_brake_nm(13000.0, 13000.0, 1.0, ebrake) == 0.0, "engine brake cuts with throttle"
	)
	check.call(
		is_equal_approx(car.engine_brake_nm(13000.0, 13000.0, 0.0, ebrake), 60.0),
		"engine brake peaks at redline"
	)
	check.call(
		car.engine_brake_nm(0.0, 13000.0, 0.0, ebrake) == 0.0, "engine brake is zero at zero rpm"
	)
	# rolling resistance opposes travel, zero without load
	check.call(
		car.rolling_resistance(4000.0, 10.0, 0.013) < 0.0,
		"rolling resistance opposes forward travel"
	)
	check.call(
		car.rolling_resistance(4000.0, -10.0, 0.013) > 0.0,
		"rolling resistance opposes reverse travel"
	)
	check.call(
		car.rolling_resistance(0.0, 10.0, 0.013) == 0.0,
		"rolling resistance is zero for an airborne wheel"
	)
	# tire wear saturates and costs grip
	var tires := {
		"wear_rate_per_s": 0.00035,
		"wear_slip_weight": 5.0,
		"nominal_load_n": 2000.0,
		"wear_grip_loss_max": 0.10,
	}
	var w := 0.0
	for i in range(20000):
		w = car.wear_step(w, 5000.0, 0.2, 0.1, 0.05, tires)
	check.call(w > 0.5, "tire wear accumulates under slip load")
	check.call(
		car.wear_step(2.0, 5000.0, 0.2, 0.1, 0.05, tires) == 1.0, "tire wear saturates at 1.0"
	)
	check.call(is_equal_approx(car.wear_grip_factor(0.0, tires), 1.0), "fresh tires have full grip")
	check.call(
		is_equal_approx(car.wear_grip_factor(1.0, tires), 0.9),
		"fully worn tires lose wear_grip_loss_max grip"
	)
	# vehicle.json exposes the new physics knobs
	var data: Dictionary = (
		JSON.parse_string(FileAccess.get_file_as_string("res://assets/data/vehicle.json"))
		as Dictionary
	)
	check.call(data.get("kerb", {}).has("force_frac"), "vehicle.json has kerb rumble config")
	check.call(data.get("tires", {}).has("wear_rate_per_s"), "vehicle.json has tire wear config")
	check.call(data.get("engine", {}).has("brake_nm"), "vehicle.json has engine brake config")
	check.call(
		data.get("tires", {}).has("rolling_resistance_coeff"),
		"vehicle.json has rolling resistance config"
	)


# ------------------------------------------------------------ LAN codec


static func _test_lan_codec(check: Callable) -> void:
	check.call(NetCodec.PROTOCOL_VERSION >= 5, "LAN protocol is version 5")
	var config := {
		"seed": 424242,
		"laps": 7,
		"track": "endurance_run",
		"difficulty": "legend",
		"tyre": "soft",
		"weather": "wet",
		"qualifying": false,
		"pit_stops": false,
		"dynamic_weather": false,
		"ai_count": 6,
	}
	var start := NetCodec.decode_start(NetCodec.encode_start(config))
	check.call(int(start.seed) == 424242, "LAN start keeps the seed")
	check.call(int(start.laps) == 7, "LAN start keeps the lap count")
	check.call(str(start.track) == "endurance_run", "LAN start keeps the track")
	check.call(str(start.difficulty) == "legend", "LAN start keeps the difficulty")
	check.call(str(start.tyre) == "soft", "LAN start keeps the tyre")
	check.call(str(start.weather) == "wet", "LAN start keeps the weather")
	check.call(not bool(start.qualifying), "LAN start forces no qualifying")
	check.call(not bool(start.pit_stops), "LAN start forces no pit stops")
	check.call(not bool(start.dynamic_weather), "LAN start keeps the live weather flag")
	check.call(int(start.ai_count) == 6, "LAN start keeps six AI cars")
	check.call(
		NetCodec.decode_denied(NetCodec.encode_denied("LOBBY FULL")) == "LOBBY FULL",
		"LAN denial keeps the reason"
	)
	var cars: Array = [
		{
			"id": 0,
			"pos": Vector3(1.5, 0.2, -3.0),
			"euler": Vector3(0.0, PI * 0.5, 0.0),
			"vel": Vector3(0.0, 0.0, 80.0),
		},
		{
			"id": 7,
			"pos": Vector3(-4.0, 1.0, 9.0),
			"euler": Vector3(0.1, -0.2, 0.3),
			"vel": Vector3(-12.5, 0.5, 10.0),
		},
	]
	var snap := NetCodec.decode_race_state(NetCodec.encode_race_state(77, cars))
	check.call(int(snap.tick) == 77, "LAN snapshot keeps the tick")
	check.call(snap.cars.size() == 2, "LAN snapshot keeps every car")
	check.call(
		int(snap.cars[0].id) == 0 and int(snap.cars[1].id) == 7, "LAN snapshot keeps car ids"
	)
	check.call(
		(snap.cars[0].pos as Vector3).distance_to(Vector3(1.5, 0.2, -3.0)) < 0.01,
		"LAN snapshot keeps positions"
	)
	check.call(
		absf(float(snap.cars[0].euler.y) - PI * 0.5) < 0.01, "LAN snapshot keeps the heading"
	)
	check.call(
		absf(float(snap.cars[0].speed) - 80.0) < 0.2, "LAN snapshot keeps high speeds (no clamp)"
	)
	var ping := NetCodec.encode_ping(123456)
	check.call(int(NetCodec.decode_ping(ping)) == 123456, "LAN ping keeps the timestamp")
	check.call(
		int(NetCodec.decode_pong(NetCodec.encode_pong(123456))) == 123456,
		"LAN pong keeps the timestamp"
	)


# ------------------------------------------------------------ garage setup


static func _test_garage_setup(check: Callable) -> void:
	var defaults := CarSetup.default_setup()
	var m := CarSetup.mods(defaults)
	check.call(is_equal_approx(float(m["front_wing"]), 1.0), "default front wing is stock")
	check.call(is_equal_approx(float(m["rear_wing"]), 1.0), "default rear wing is stock")
	check.call(is_equal_approx(float(m["downforce"]), 1.0), "default ride height is stock")
	check.call(is_equal_approx(float(m["drag"]), 1.0), "default drag is stock")
	check.call(is_equal_approx(float(m["stiffness"]), 1.0), "default suspension is stock")
	check.call(
		is_equal_approx(float(m["brake_bias"]), 0.58), "default brake bias matches vehicle.json"
	)
	check.call(is_equal_approx(float(m["grip"]), 1.0), "default tyre pressure is stock grip")
	check.call(is_equal_approx(float(m["com_dy"]), 0.0), "default ride height keeps COM")
	var top := CarSetup.mods(CarSetup.preset("TOP SPEED"))
	var tech := CarSetup.mods(CarSetup.preset("TECHNICAL"))
	check.call(
		float(top["drag"]) < float(tech["drag"]), "top speed preset has less drag than technical"
	)
	check.call(
		float(tech["front_wing"]) > float(top["front_wing"]),
		"technical preset adds front downforce"
	)
	check.call(float(tech["stiffness"]) < 1.0, "technical preset softens the suspension")
	var sanitized := CarSetup.normalize(
		{"front_wing": 99, "ride_height": "moon", "brake_bias": 60.0, "tyre_pressure": 22.0}
	)
	check.call(int(sanitized["front_wing"]) == 3, "invalid wing step falls back to default")
	check.call(str(sanitized["ride_height"]) == "mid", "invalid ride height falls back to default")
	check.call(
		int(sanitized["brake_bias"]) == 60 and sanitized["brake_bias"] is int,
		"JSON float brake bias normalizes to an int option"
	)
	check.call(CarSetup.summary(defaults).size() == 5, "garage summary lists five stats")
	for preset_name in CarSetup.PRESET_NAMES:
		var preset := CarSetup.preset(preset_name)
		check.call(
			CarSetup.normalize(preset) == preset, "preset %s is legal" % preset_name.to_lower()
		)

	# SetupStore round-trip on a scratch file (never touches user://setups.json)
	var path := "user://setup_checks.json"
	var abs_path := ProjectSettings.globalize_path(path)
	DirAccess.remove_absolute(abs_path)
	var store := SetupStore.new(path)
	check.call(store.load_for("endurance_run") == defaults, "missing setup loads defaults")
	check.call(store.save_for("endurance_run", CarSetup.preset("TOP SPEED")), "setup saves")
	check.call(store.has_for("endurance_run"), "saved setup is listed")
	check.call(
		store.load_for("endurance_run") == CarSetup.normalize(CarSetup.preset("TOP SPEED")),
		"setup round-trips per track"
	)
	check.call(store.load_for("other_track") == defaults, "other track keeps defaults")
	store.clear_for("endurance_run")
	check.call(not store.has_for("endurance_run"), "clear_for drops the track setup")
	DirAccess.remove_absolute(abs_path)
	DirAccess.remove_absolute(abs_path + ".tmp")

	# Car.apply_tuning: stock identity, then setup + career upgrades stack
	# _initialize runs before the tree starts, so no node gets _ready(): call
	# Car._ready() directly (it is plain JSON/powertrain setup, no scene use).
	var car := Car.new()
	car._ready()
	car.apply_tuning(defaults)
	var stock := car.tuning_snapshot()
	check.call(
		(
			is_equal_approx(float(stock["front_wing_cf"]), 0.45)
			and is_equal_approx(float(stock["drag_coeff"]), 0.48)
		),
		"stock tuning is an identity on the car"
	)
	check.call(is_equal_approx(float(stock["mass"]), 750.0), "stock car mass is 750 kg")
	car.apply_tuning(CarSetup.preset("TECHNICAL"))
	var tuned := car.tuning_snapshot()
	check.call(
		float(tuned["front_wing_cf"]) > float(stock["front_wing_cf"]),
		"technical setup adds front downforce on the car"
	)
	check.call(
		float(tuned["spring"]) < float(stock["spring"]), "soft suspension lowers spring rate"
	)
	check.call(is_equal_approx(float(tuned["brake_bias"]), 0.60), "brake bias reaches the car")
	car.apply_tuning(defaults, {"aero": 2, "engine": 3, "chassis": 2, "brakes": 1})
	var upg := car.tuning_snapshot()
	check.call(
		is_equal_approx(float(upg["rear_wing_cf"]), 0.55 * 1.05), "aero upgrades add downforce"
	)
	check.call(is_equal_approx(float(upg["drag_coeff"]), 0.48 * 1.03), "aero upgrades add drag")
	check.call(is_equal_approx(float(upg["torque_mult"]), 1.06), "engine upgrades add torque")
	check.call(is_equal_approx(float(upg["wear_mult"]), 1.03), "engine upgrades add tyre wear")
	check.call(
		is_equal_approx(float(upg["mass"]), 750.0 - 10.0 + 4.0),
		"chassis lightens while brakes add mass"
	)
	check.call(is_equal_approx(float(upg["brake_max"]), 4000.0 * 1.03), "brake upgrades add torque")
	car.free()


# ------------------------------------------------------------ career season


static func _test_career_season(check: Callable) -> void:
	var path := "user://career_checks.json"
	var abs_path := ProjectSettings.globalize_path(path)
	DirAccess.remove_absolute(abs_path)
	var store := CareerSeasonStore.new(path)
	var catalog := [
		{"id": "endurance_run", "name": "ENDURANCE RUN", "path": "res://tracks/endurance_run.json"}
	]
	check.call(store.has_season() == false, "fresh career store has no season")
	check.call(store.next_round().is_empty(), "no career round before the season starts")
	check.call(store.new_season(4, "pro", 5, catalog), "career season starts")
	check.call(
		store.budget() == CareerSeasonStore.START_BUDGET, "career starts with starting budget"
	)
	var round_info := store.next_round()
	check.call(int(round_info.get("index", -1)) == 0, "career starts at round 1")
	check.call(str(round_info.get("track_id", "")) == "endurance_run", "career round has a track")
	check.call(WeatherState.is_valid(str(round_info.get("weather", ""))), "career weather is valid")
	check.call(store.next_upgrade_cost("aero") == 400, "first upgrade costs 400")
	check.call(store.buy_upgrade("aero"), "buying an upgrade succeeds with budget")
	check.call(int(store.upgrades().get("aero", 0)) == 1, "upgrade level increments")
	check.call(store.budget() == 200, "upgrade cost is deducted from the budget")
	check.call(not store.buy_upgrade("aero"), "next upgrade is blocked without budget")
	check.call(not store.buy_upgrade("warp_drive"), "unknown upgrade branch is refused")

	var classification := [
		{"car_index": 1, "position": 2, "best_lap": 91.0, "finish_time": 300.0},
		{"car_index": 0, "position": 1, "best_lap": 90.0, "finish_time": 299.0},
	]
	var result := store.record_result(classification)
	check.call(int(result.get("prize", 0)) == 700, "P1 pays 700 credits")
	check.call(int(result.get("budget", 0)) == 900, "prize is added to the budget")
	check.call(int(result.get("round_index", -1)) == 0, "career result reports the round")
	check.call(not bool(result.get("season_done", true)), "4-round season is not done after one")
	check.call(store.next_round().get("index", -1) == 1, "career advances to the next round")
	var table := CareerSeasonStore.results_table(result)
	check.call(str(table.get("title", "")) == "CAREER", "career results table has a title")
	check.call((table.get("table", []) as Array).size() == 3, "career results table has 3 rows")
	check.call(store.buy_upgrade("aero"), "second upgrade bought after prize money")
	check.call(int(store.upgrades().get("aero", 0)) == 2, "second upgrade level applied")

	var mods := CareerSeasonStore.performance_mods(
		{"aero": 2, "engine": 3, "chassis": 2, "brakes": 1}
	)
	check.call(is_equal_approx(float(mods["downforce"]), 1.05), "aero level 2 adds 5% downforce")
	check.call(is_equal_approx(float(mods["torque"]), 1.06), "engine level 3 adds 6% torque")
	check.call(
		is_equal_approx(float(mods["mass_delta"]), -6.0), "mass delta combines chassis and brakes"
	)
	check.call(is_equal_approx(float(mods["brake"]), 1.03), "brake level 1 adds 3% torque")
	var identity := CareerSeasonStore.performance_mods({})
	check.call(
		(
			is_equal_approx(float(identity["downforce"]), 1.0)
			and is_equal_approx(float(identity["torque"]), 1.0)
			and is_equal_approx(float(identity["mass_delta"]), 0.0)
		),
		"zero upgrades are an identity"
	)

	for pos in [3, 5, 8]:
		store.record_result([{"car_index": 0, "position": pos, "best_lap": 92.0}])
	var state := store.state()
	check.call(bool(state.get("done", false)), "career season completes after all rounds")
	check.call(store.next_round().is_empty(), "finished career has no next round")
	check.call(store.player_results().size() == 4, "career keeps four round results")
	check.call(store.budget() == 100 + 450 + 300 + 150, "prizes accumulate across the season")
	check.call(store.record_result(classification).is_empty(), "finished season rejects results")

	check.call(store.new_season(4, "legend", 8, catalog), "next career season starts")
	var next_state := store.state()
	check.call(int(next_state.get("season", 0)) == 2, "next season increments the number")
	check.call(int(next_state.get("budget", 0)) == 1000, "banked budget carries over")
	check.call(
		int((next_state.get("upgrades", {}) as Dictionary).get("aero", 0)) == 2,
		"upgrades carry over"
	)
	check.call((next_state.get("results", []) as Array).is_empty(), "new season clears results")
	check.call(store.buy_upgrade("chassis"), "chassis upgrade bought from banked budget")
	check.call(store.budget() == 600, "banked budget covers the purchase")
	store.abandon()
	check.call(store.state().is_empty(), "abandon clears the career")
	check.call(store.new_season(4, "pro", 5, catalog), "career restarts after abandon")
	check.call(store.budget() == CareerSeasonStore.START_BUDGET, "restart resets the budget")
	check.call(int(store.upgrades().get("aero", -1)) == 0, "restart resets upgrades")

	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string("{broken json!!")
	file.close()
	check.call(store.state().is_empty(), "corrupt career file falls back to empty")
	DirAccess.remove_absolute(abs_path)
	DirAccess.remove_absolute(abs_path + ".tmp")


# ------------------------------------------------------------ fuel & damage


static func _test_fuel_and_damage(check: Callable) -> void:
	var data: Dictionary = (
		JSON.parse_string(FileAccess.get_file_as_string("res://assets/data/vehicle.json"))
		as Dictionary
	)
	var fuel_cfg: Dictionary = data.get("fuel", {})
	var damage_cfg: Dictionary = data.get("damage", {})
	check.call(not fuel_cfg.is_empty(), "vehicle.json has fuel config")
	check.call(not damage_cfg.is_empty(), "vehicle.json has damage config")
	var load5 := Car.race_fuel_kg(5, fuel_cfg)
	check.call(is_equal_approx(load5, 5.0 * 12.0 * 0.78 + 6.0), "race fuel load scales with laps")
	check.call(
		is_equal_approx(Car.race_fuel_kg(20, fuel_cfg), 100.0), "race fuel load caps at tank"
	)
	check.call(
		is_equal_approx(Car.fuel_burn_kg(100.0, 0.01, 1.0, 0.35), 1.0),
		"full throttle burns the full per-metre rate"
	)
	check.call(
		is_equal_approx(Car.fuel_burn_kg(100.0, 0.01, 0.0, 0.35), 0.35),
		"coasting burns only the floor share"
	)
	check.call(Car.fuel_burn_kg(0.0, 0.01, 1.0, 0.35) == 0.0, "no distance burns no fuel")

	var car := Car.new()
	car._ready()
	car.apply_tuning(CarSetup.default_setup(), {"chassis": 1})
	car.setup_fuel(50.0, 12.0, 1000.0)
	check.call(is_equal_approx(car.mass, 795.0), "fuel and chassis upgrades sum into mass")
	check.call(is_equal_approx(car.fuel_frac(), 1.0), "full fuel tank reads 100%")
	car.linear_velocity = Vector3(0.0, 0.0, -20.0)
	car._burn_fuel(1.0, 1.0)
	check.call(absf(car.fuel_left - 49.76) < 0.001, "fuel burns per metre at full throttle")
	check.call(is_equal_approx(car.engine_power_scale(), 1.0), "engine has full power with fuel")
	var before := car.fuel_left
	car.linear_velocity = Vector3(0.0, 0.0, -20.0)
	car._burn_fuel(0.0, 1.0)
	check.call(
		absf((before - car.fuel_left) - 0.084) < 0.002,
		"coasting burns less fuel than full throttle"
	)
	car.linear_velocity = Vector3(0.0, 0.0, -50.0)
	car._burn_fuel(1.0, 1.0)
	check.call(is_equal_approx(car.mass, 750.0 - 5.0 + car.fuel_left), "mass tracks remaining fuel")
	car.fuel_left = 0.001
	car.linear_velocity = Vector3(0.0, 0.0, -50.0)
	car._burn_fuel(1.0, 1.0)
	check.call(car.fuel_empty(), "tank empties when fuel runs out")
	check.call(is_equal_approx(car.engine_power_scale(), 0.25), "empty tank cuts engine power")
	car.setup_fuel(8.0, 0.0, 1000.0)
	car.linear_velocity = Vector3(0.0, 0.0, -50.0)
	car._burn_fuel(1.0, 1.0)
	check.call(is_equal_approx(car.fuel_left, 8.0), "no burn when per-lap burn is zero")

	car.repair_damage()
	var clean := car.damage_factors()
	check.call(
		(
			is_equal_approx(float(clean["front_df"]), 1.0)
			and is_equal_approx(float(clean["grip"]), 1.0)
		),
		"clean car has no damage multipliers"
	)
	car.apply_impact_damage(0.5)
	check.call(absf(car.damage_front_wing - 0.15) < 0.001, "impact damages the front wing")
	check.call(absf(car.damage_floor - 0.10) < 0.001, "impact damages the floor")
	check.call(absf(car.damage_suspension - 0.075) < 0.001, "impact damages the suspension")
	var hurt := car.damage_factors()
	check.call(
		is_equal_approx(float(hurt["front_df"]), 1.0 - 0.35 * 0.15),
		"wing damage cuts front downforce"
	)
	check.call(
		is_equal_approx(float(hurt["rear_df"]), 1.0 - 0.20 * 0.10),
		"floor damage cuts rear downforce"
	)
	check.call(is_equal_approx(float(hurt["drag"]), 1.0 + 0.12 * 0.10), "floor damage adds drag")
	check.call(
		is_equal_approx(float(hurt["grip"]), 1.0 - 0.15 * 0.075),
		"suspension damage cuts mechanical grip"
	)
	for i in range(5):
		car.apply_impact_damage(1.5)
	check.call(
		is_equal_approx(car.damage_front_wing, 1.0) and is_equal_approx(car.damage_suspension, 1.0),
		"damage clamps at 100%"
	)
	car.repair_damage()
	check.call(
		is_equal_approx(car.damage_front_wing, 0.0) and is_equal_approx(car.damage_suspension, 0.0),
		"pit repair resets all damage"
	)
	check.call(
		is_equal_approx(float(car.damage_factors()["grip"]), 1.0),
		"repair restores clean multipliers"
	)
	car.free()


# ------------------------------------------------- live weather & new tracks


static func _test_live_weather_and_tracks(check: Callable) -> void:
	for track_id in ["velocity_bay", "harbor_twist"]:
		var track := TrackData.load_from("res://tracks/%s.json" % track_id)
		check.call(track != null, "%s parses" % track_id)
		if track == null:
			continue
		check.call(
			TrackValidator.validate(track).is_empty(), "%s passes the track validator" % track_id
		)
		check.call(track.lap_length() > 1200.0, "%s has a real lap length" % track_id)
		var lane := PitLane.from_track(track)
		check.call(lane.valid, "%s has a usable pit lane" % track_id)
		check.call(track.drs_zones.size() >= 1, "%s defines at least one DRS zone" % track_id)

	var off := WeatherCycle.build_phases("dry", 99, false)
	check.call(
		off.size() == 1 and str(off[0]["kind"]) == "dry",
		"live weather off keeps one constant phase"
	)
	var timeline_a := WeatherCycle.build_phases("dry", 777, true)
	var timeline_b := WeatherCycle.build_phases("dry", 777, true)
	check.call(timeline_a == timeline_b, "weather timeline is deterministic for a seed")
	var saw_dry_only := false
	var saw_shower := false
	for seed in range(1, 41):
		var phases := WeatherCycle.build_phases("dry", seed, true)
		check.call(
			str(phases[0]["kind"]) == "dry" and float(phases[0]["at"]) == 0.0,
			"dry timeline starts dry"
		)
		if phases.size() == 1:
			saw_dry_only = true
		else:
			saw_shower = true
		var last_at := -1.0
		for phase in phases:
			var at := float(phase["at"])
			check.call(WeatherState.is_valid(str(phase["kind"])), "weather phase kind is valid")
			check.call(at > last_at, "weather phases are ordered")
			if last_at >= 0.0:
				check.call(
					at >= last_at + WeatherCycle.MIN_PHASE_GAP - 0.0001, "weather phases keep a gap"
				)
			last_at = at
	check.call(saw_dry_only, "some dry races stay dry")
	check.call(saw_shower, "some dry races get a shower")
	for kind in ["light", "heavy"]:
		var timeline := WeatherCycle.build_phases(str(kind), 123, true)
		check.call(
			str(timeline[0]["kind"]) == str(kind), "%s timeline starts with its weather" % kind
		)

	check.call(WeatherCycle.kind_for_wetness(0.0) == "dry", "wetness 0 reads dry")
	check.call(WeatherCycle.kind_for_wetness(0.45) == "light", "wetness 0.45 reads light rain")
	check.call(WeatherCycle.kind_for_wetness(0.85) == "heavy", "wetness 0.85 reads heavy rain")
	var sample := [{"at": 0.0, "kind": "dry"}, {"at": 0.5, "kind": "light"}]
	check.call(WeatherCycle.target_at(sample, 0.2) == "dry", "target phase before the switch")
	check.call(WeatherCycle.target_at(sample, 0.6) == "light", "target phase after the switch")
	check.call(
		WeatherCycle.forecast_text([{"at": 0.0, "kind": "dry"}], 0.2, 0.0, 5) == "STAYING DRY",
		"constant dry forecast says staying dry"
	)
	var sample_drying := [{"at": 0.0, "kind": "light"}, {"at": 0.4, "kind": "dry"}]
	check.call(
		WeatherCycle.forecast_text(sample_drying, 0.45, 0.2, 5) == "DRYING",
		"forecast reports drying when wetness drops"
	)
	check.call(
		WeatherCycle.forecast_text(sample, 0.6, 0.1, 5) == "RAIN ARRIVING",
		"forecast warns before rain arrives"
	)
	check.call(
		WeatherCycle.forecast_text(sample, 0.1, 0.0, 5) == "RAIN LAP 3",
		"forecast names the lap of the next rain"
	)

	var cycle := WeatherCycle.new()
	cycle.setup("dry", 5, 1, true)
	cycle.phases = [{"at": 0.0, "kind": "dry"}, {"at": 0.5, "kind": "light"}]
	check.call(is_equal_approx(cycle.wetness(), 0.0), "live cycle starts at the start wetness")
	cycle.update(1.0, 0.6)
	check.call(
		is_equal_approx(cycle.wetness(), WeatherCycle.WET_RATE),
		"rain wets the track at WET_RATE per second"
	)
	cycle.update(100.0, 0.6)
	check.call(is_equal_approx(cycle.wetness(), 0.45), "wetness ramps to the light-rain target")
	check.call(cycle.kind() == "light", "live cycle reports light rain")
	cycle.update(1.0, 0.2)
	check.call(
		is_equal_approx(cycle.wetness(), 0.45 - WeatherCycle.DRY_RATE),
		"dry phase dries the track at DRY_RATE per second"
	)
	cycle.update(100.0, 0.2)
	check.call(is_equal_approx(cycle.wetness(), 0.0), "track dries fully in a long dry phase")
	check.call(cycle.forecast(0.2) == "RAIN LAP 3", "live cycle forecasts the next rain phase")
