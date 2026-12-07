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
	check.call(NetCodec.PROTOCOL_VERSION >= 4, "LAN protocol is version 4")
	var config := {
		"seed": 424242,
		"laps": 7,
		"track": "endurance_run",
		"difficulty": "legend",
		"tyre": "soft",
		"weather": "wet",
		"qualifying": false,
		"pit_stops": false,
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
