extends Node
## Global settings autoload (Phase 0; persistence 0.4.0; audio/race 0.6.0).
##
## Stores assist toggles, quality preset, audio volumes, per-session race
## parameters (track, laps, AI difficulty) and haptic feedback. Gameplay code
## must read from here, never from hardcoded values, so league rules and the
## setup screen can override per session.
## Saved to user://settings.cfg from the settings screens.

const SAVE_PATH := "user://settings.cfg"

## Tracks selectable in the race setup screen (0.6.0; 0.19.0 adds Velocity Bay
## and Harbor Twist). The diorama environment is authored for endurance_run;
## the other two run on generated road/kerbs/barriers/grass scenery.
const TRACKS := [
	{"id": "endurance_run", "name": "ENDURANCE RUN", "path": "res://tracks/endurance_run.json"},
	{"id": "velocity_bay", "name": "VELOCITY BAY", "path": "res://tracks/velocity_bay.json"},
	{"id": "harbor_twist", "name": "HARBOR TWIST", "path": "res://tracks/harbor_twist.json"},
]
const DEFAULT_TRACK := "endurance_run"

## Lap-count choices and AI levels offered by the setup screen.
const LAP_CHOICES := [3, 5, 8]
const AI_LEVELS := ["rookie", "pro", "legend"]

## Weather kinds and tyre compounds (0.10.0), setup-screen choices.
## Values mirror WeatherState.TYPES / TyreCompound.COMPOUNDS.
const WEATHER_TYPES := ["dry", "light", "heavy"]
const TYRE_COMPOUNDS := ["soft", "medium", "hard", "inter", "wet"]

## Touch control size multipliers (0.11.1): 0.85 small, 1.0 normal,
## 1.15 large. TouchControls derives the actual button sizes from the
## screen and multiplies them by this preference.
const TOUCH_SCALES := [0.85, 1.0, 1.15]

## Assist flags. All individual toggles per master prompt section 4.
## Defaults chosen for a new player: forgiving but honest physics.
var assists: Dictionary = {
	"auto_gearbox": true,
	"steering_assist": true,
	"stability_control": true,
	"abs": true,
	"traction_control": true,
	"racing_line": false,
}

## Quality preset ("low" / "medium" / "high"): MSAA + 3D resolution scale.
## 0.10.2 budgets: low = MSAA off / 0.70, medium = off / 0.85, high = 2x / 1.0.
var quality: String = "medium"

## Audio volumes, linear 0..1, routed through the Master / Music / SFX buses.
var volumes: Dictionary = {"master": 0.85, "music": 0.55, "sfx": 1.0}

## Race setup selections (0.6.0): track id, lap count, AI difficulty level.
## 0.10.0 adds the player tyre compound and the weather kind (races only —
## Time Trial always stays dry so lap records stay comparable).
var race: Dictionary = {
	"track": DEFAULT_TRACK,
	"laps": 5,
	"difficulty": "pro",
	"tyre": "medium",
	"weather": "dry",
	"dynamic_weather": true,
	"qualifying": true,
	"pit_stops": true,
}

## Haptic feedback on touch devices (crash, nitro pulse, green flag).
var vibration: bool = true

## Touch control size preference (0.11.1): 0.85 small, 1.0 normal,
## 1.15 large. TouchControls derives the actual button sizes from the
## screen and multiplies them by this TOUCH_SCALES preference.
var touch_scale: float = 1.0

## FPS chip in the race HUD (device fps testing, 0.10.2).
var show_fps: bool = true

## Launch mode chosen in the main menu ("race" | "tt" | "championship" |
## "career"). The main scene reads it; APEX_MODE env still wins for
## headless/test runs.
var launch_mode: String = "race"


func _ready() -> void:
	var had_cfg := FileAccess.file_exists(SAVE_PATH)
	load_settings()
	if not had_cfg and OS.has_feature("mobile"):
		# first launch on a phone: start from the cheap preset; the player
		# can raise it in settings (0.10.2 fps triage)
		quality = "low"
	apply_quality()
	apply_frame_pacing()
	apply_volumes()
	print(
		(
			"[Settings] ready, assists=%s quality=%s race=%s volumes=%s"
			% [str(assists.keys()), quality, str(race), str(volumes)]
		)
	)


func save_settings() -> void:
	var cf := ConfigFile.new()
	for key in assists:
		cf.set_value("assists", key, assists[key])
	cf.set_value("graphics", "quality", quality)
	for key in volumes:
		cf.set_value("audio", key, volumes[key])
	for key in race:
		cf.set_value("race", key, race[key])
	cf.set_value("game", "vibration", vibration)
	cf.set_value("game", "touch_scale", touch_scale)
	cf.set_value("game", "show_fps", show_fps)
	var err := cf.save(SAVE_PATH)
	if err != OK:
		push_warning("[Settings] cannot save: %s" % error_string(err))


func load_settings() -> void:
	var cf := ConfigFile.new()
	if cf.load(SAVE_PATH) != OK:
		return
	for key in assists:
		assists[key] = bool(cf.get_value("assists", key, assists[key]))
	quality = str(cf.get_value("graphics", "quality", quality))
	for key in volumes:
		var v := float(cf.get_value("audio", key, volumes[key]))
		volumes[key] = clampf(v, 0.0, 1.0)
	for key in race:
		race[key] = cf.get_value("race", key, race[key])
	if track_path(str(race.get("track", ""))).is_empty():
		race["track"] = DEFAULT_TRACK
	if not (int(race.get("laps", 5)) in LAP_CHOICES):
		race["laps"] = 5
	if not (str(race.get("difficulty", "pro")) in AI_LEVELS):
		race["difficulty"] = "pro"
	if not WeatherState.is_valid(str(race.get("weather", "dry"))):
		race["weather"] = WeatherState.DEFAULT_TYPE
	race["tyre"] = TyreCompound.sanitize(str(race.get("tyre", TyreCompound.DEFAULT_COMPOUND)))
	race["dynamic_weather"] = bool(race.get("dynamic_weather", true))
	race["qualifying"] = bool(race.get("qualifying", true))
	race["pit_stops"] = bool(race.get("pit_stops", true))
	vibration = bool(cf.get_value("game", "vibration", vibration))
	var touch_pref: Variant = cf.get_value("game", "touch_scale", touch_scale)
	if typeof(touch_pref) == TYPE_FLOAT or typeof(touch_pref) == TYPE_INT:
		touch_scale = clampf(float(touch_pref), 0.8, 1.25)
	show_fps = bool(cf.get_value("game", "show_fps", show_fps))


## Applies the quality preset to the root viewport (MSAA + resolution scale).
## Safe to call in menus (no 3D yet) and headless (no SceneTree).
func apply_quality() -> void:
	var loop := Engine.get_main_loop()
	if loop == null or not (loop is SceneTree):
		return
	var viewport: Viewport = (loop as SceneTree).root
	if viewport == null:
		return
	match quality:
		"low":
			viewport.msaa_3d = Viewport.MSAA_DISABLED
			viewport.scaling_3d_scale = 0.70
		"high":
			viewport.msaa_3d = Viewport.MSAA_2X
			viewport.scaling_3d_scale = 1.0
		_:
			viewport.msaa_3d = Viewport.MSAA_DISABLED
			viewport.scaling_3d_scale = 0.85


## Desktop frame pacing (0.10.3 FPS fix): on some Windows OpenGL drivers
## (AMD 30.0.13044.0 on the QA laptop) wglSwapBuffers blocks for three
## vblanks even when the frame is ready — a 2.4 ms probe scene is presented
## at 20 FPS. Disable vsync on desktop and cap to the monitor refresh
## instead; mobile keeps the platform compositor vsync. Measured on the QA
## laptop: probe 20 FPS -> 60 FPS capped (327-474 FPS uncapped).
func apply_frame_pacing() -> void:
	if not OS.has_feature("pc") or DisplayServer.get_name() == "headless":
		return
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var hz := DisplayServer.screen_get_refresh_rate()
	Engine.max_fps = int(round(hz)) if hz >= 30.0 else 60


## Max draw distance of directional-light shadow cascades (audit: mobile
## GPUs spend real time on far shadows nobody can see). Applied to every
## DirectionalLight3D when the race scene loads.
func shadow_max_distance() -> float:
	match quality:
		"low":
			return 40.0
		"high":
			return 100.0
	return 60.0


# ------------------------------------------------------------ audio buses


## Creates the Music and SFX buses (idempotent) and applies saved volumes.
## Buses let the menu music duck independently from the SFX stage.
func apply_volumes() -> void:
	_ensure_bus("Music")
	_ensure_bus("SFX")
	for key in volumes:
		var bus := _bus_for(key)
		var idx := AudioServer.get_bus_index(bus)
		if idx < 0:
			continue
		var linear := float(volumes[key])
		AudioServer.set_bus_mute(idx, linear <= 0.001)
		AudioServer.set_bus_volume_db(idx, linear_to_db(maxf(linear, 0.001)))


func _ensure_bus(bus_name: String) -> void:
	if AudioServer.get_bus_index(bus_name) != -1:
		return
	AudioServer.add_bus()
	var idx := AudioServer.bus_count - 1
	AudioServer.set_bus_name(idx, bus_name)
	AudioServer.set_bus_send(idx, "Master")


## "master" -> "Master", "music" -> "Music", "sfx" -> "SFX".
func _bus_for(key: String) -> String:
	match key:
		"master":
			return "Master"
		"music":
			return "Music"
		"sfx":
			return "SFX"
	return ""


# ------------------------------------------------------------ track registry


## Track file path by id; empty string when unknown. Keeps old saved cfgs
## pointing at a missing track from breaking the main scene.
func track_path(track_id: String) -> String:
	for t in TRACKS:
		if str(t.get("id", "")) == track_id:
			return str(t.get("path", ""))
	return ""


## Display name by id (fallback: upper-cased id).
func track_name(track_id: String) -> String:
	for t in TRACKS:
		if str(t.get("id", "")) == track_id:
			return str(t.get("name", ""))
	return track_id.to_upper()
