class_name RacePit
extends RefCounted
## Pit-stop orchestration (0.14.0): builds the lane from track data, scales
## race tyre wear, spreads the mandatory AI stops through the race and runs
## the player's auto-box assist (limiter, box braking, service, compound).
## Main owns the scene; this controller owns only pit logic, which keeps the
## scene script under the lint file-size budget and makes the rules testable.

const WEAR_MULT := 2.6
## Player box approach: how far ahead the auto-brake starts looking at zero
## speed. Kept generous so a fast in-lap still stops in the box window.
const PLAYER_STOP_SPEED := 3.0

var lane: PitLane
var enabled := false
var player_requested := false
var player_state := ""  # "", "lane", "stopped", "out"
var player_compound := "medium"

var _session: RaceSession
var _cars: Array[Car] = []
var _drivers: Array[AiDriver] = []
var _hud: RaceHud
var _weather_kind := "dry"
var _player_along := 0.0
var _player_hint := -1
var _player_box := 0.0
var _player_stop_left := 0.0
var _serviced := false
var _ai_pit_lap: Dictionary = {}  # car_index -> lap on which the stop is due


## Wire pit stops for a race. Safe to call on tracks without a lane: the
## controller simply stays disabled and main checks nothing else.
func setup(
	track: TrackData,
	session: RaceSession,
	cars: Array[Car],
	drivers: Array[AiDriver],
	hud: RaceHud,
	weather_kind: String
) -> void:
	_session = session
	_cars = cars
	_drivers = drivers
	_hud = hud
	_weather_kind = weather_kind
	lane = PitLane.from_track(track)
	enabled = session.pit_required() and lane != null and lane.valid
	if not enabled:
		return
	_player_box = lane.box_m(0)
	player_compound = TyreCompound.strategy_pick(
		WeatherState.wetness(weather_kind), int(session.total_laps / 2.0)
	)
	for car in cars:
		car.wear_rate_mult = WEAR_MULT
	for j in range(drivers.size()):
		var car_index := j + 1
		drivers[j].configure_pit(lane, lane.box_m(car_index))
		drivers[j].pit_completed.connect(_on_ai_pit_completed.bind(car_index))
		_ai_pit_lap[car_index] = _pit_plan_lap(car_index)
	if hud != null:
		hud.pit_requested_changed.connect(_on_request_changed)
		hud.compound_picked.connect(_on_compound_picked)
		hud.set_pit_compound(player_compound)


## Lap on which an AI enters the pit lane. Stops are spread over every
## available lap (2..total): on a short sprint half the field stops on the
## penultimate lap and half on the final one, which avoids a single-file
## traffic jam in the boxes. The request itself goes out one lap earlier.
func _pit_plan_lap(car_index: int) -> int:
	var total := _session.total_laps
	var window := maxi(total - 1, 1)
	return 2 + posmod(car_index - 1, window)


## Keyboard shortcut / HUD toggle: only meaningful before the lane.
func toggle_request() -> void:
	if not enabled or _session == null or not _session.started:
		return
	if not _session.classification.is_empty():
		return
	_on_request_changed(not player_requested)


func update(delta: float) -> void:
	if (
		not enabled
		or _session == null
		or not _session.started
		or not _session.classification.is_empty()
	):
		_clear_visit()
		return
	if _cars.is_empty():
		return
	var car := _cars[0]
	var pos := car.global_transform.origin
	var hit := lane.nearest(pos, _player_hint)
	var in_lane := false
	if not hit.is_empty():
		_player_hint = int(hit["index"])
		in_lane = lane.in_lane(pos, _player_hint)
		if in_lane:
			_player_along = maxf(_player_along, float(hit["along"]))
	if not in_lane:
		if player_state != "":
			player_state = ""
			car.pit_limiter_mps = 0.0
			car.external_input = null
			if _serviced:
				_hud.show_message("PIT COMPLETE", "check", TyreCompound.label(car.compound))
				_serviced = false
		return
	if player_state == "":
		# First lane tick this visit: restart the along-distance reference.
		player_state = "lane"
		_player_hint = int(hit["index"])
		_player_along = float(hit["along"])
		_serviced = false
		_player_stop_left = 0.0
		car.pit_limiter_mps = lane.limiter_mps
		if player_requested:
			_hud.show_message("PIT LANE", "timer", "AUTO BOX · LIMITER 80 KM/H")
	if player_state == "stopped":
		_player_stop_left -= delta
		car.external_input = _pit_input(0.0, 1.0)
		if _player_stop_left <= 0.0:
			car.reset_tyres(player_compound)
			car.repair_damage()
			_session.register_pit_stop(0)
			_serviced = true
			player_requested = false
			player_state = "out"
			_hud.set_pit_requested(false)
			_hud.show_message("PIT COMPLETE", "check", TyreCompound.label(car.compound))
		return
	if player_state == "lane" and player_requested:
		_approach_player_box(car)
		return
	car.external_input = _pit_input(0.2, 0.0)


## Auto-brake to the player's box and start the service when stopped inside
## the box window. Split out of update() to keep both functions under the
## linter's return-statement budget.
func _approach_player_box(car: Car) -> void:
	var target := lane.approach_speed(_player_box, _player_along)
	if _player_along >= _player_box - 0.5 and car.linear_velocity.length() < PLAYER_STOP_SPEED:
		player_state = "stopped"
		_player_stop_left = lane.stop_time_s
		car.external_input = _pit_input(0.0, 1.0)
		_hud.show_message("BOX", "timer", TyreCompound.label(player_compound))
		return
	if _player_along > _player_box + lane.box_window_m + 8.0:
		# Overshot the box: leave on the limiter, keep the request for a
		# fresh attempt next lap.
		player_state = "out"
		_hud.show_message("BOX MISSED", "timer", "TRY AGAIN NEXT LAP")
		return
	var v_now := car.linear_velocity.dot(-car.global_transform.basis.z)
	var throttle := clampf((target - v_now) / 6.0, 0.0, 1.0)
	var brake := clampf((v_now - target) * 0.5, 0.0, 1.0)
	car.external_input = _pit_input(0.0 if brake > 0.05 else throttle, brake)


## AI strategy tick on every completed lap: send a car to the lane once its
## planned lap starts, with a compound picked for the remaining distance.
func on_lap_completed(car_index: int) -> void:
	if not enabled or car_index <= 0 or car_index >= _cars.size():
		return
	var driver_index := car_index - 1
	if driver_index >= _drivers.size():
		return
	var driver := _drivers[driver_index]
	if driver.pit_done or driver.pit_requested:
		return
	if not _session.needs_pit(car_index):
		return
	var plan := int(_ai_pit_lap.get(car_index, 2))
	if _session.laps_completed[car_index] < plan - 1:
		return
	var laps_left := maxi(_session.total_laps - _session.laps_completed[car_index], 1)
	driver.request_pit(TyreCompound.strategy_pick(WeatherState.wetness(_weather_kind), laps_left))


## Live weather (0.19.0): AI pit compound choice follows the current weather
## kind instead of the weather at the start of the race.
func set_weather_kind(kind: String) -> void:
	_weather_kind = WeatherState.sanitize(kind)


func player_in_pit() -> bool:
	return player_state != ""


## R key / reset button: the limiter must not stick to a teleported car.
func reset_player_visit() -> void:
	_clear_visit()


func _clear_visit() -> void:
	player_state = ""
	if not _cars.is_empty():
		_cars[0].pit_limiter_mps = 0.0
		if _session != null and _session.started:
			_cars[0].external_input = null


func _on_ai_pit_completed(car_index: int) -> void:
	if _session != null:
		_session.register_pit_stop(car_index)


func _on_request_changed(requested: bool) -> void:
	if not enabled or _session == null or not _session.started:
		if _hud != null:
			_hud.set_pit_requested(player_requested)
		return
	# Toggling is only meaningful before the car is committed to the lane.
	if player_state == "lane" or player_state == "stopped":
		if _hud != null:
			_hud.set_pit_requested(player_requested)
		return
	if requested and not _session.needs_pit(0):
		player_requested = false
		if _hud != null:
			_hud.set_pit_requested(false)
		return
	player_requested = requested
	if _hud == null:
		return
	if requested:
		_hud.show_message(
			"PIT REQUESTED", "timer", "BOX THIS LAP · %s" % TyreCompound.label(player_compound)
		)
	elif player_state == "":
		_hud.show_message("PIT CANCELLED")


func _on_compound_picked(compound: String) -> void:
	player_compound = TyreCompound.sanitize(compound)


## Player input while pit assist is active: throttle/brake are overridden,
## steering and the gearbox stay under the driver.
func _pit_input(throttle: float, brake: float) -> Dictionary:
	return {
		"throttle": throttle,
		"brake": brake,
		"steer": Input.get_axis("steer_left", "steer_right"),
		"nitro": false,
		"shift_up": Input.is_action_just_pressed("shift_up"),
		"shift_down": Input.is_action_just_pressed("shift_down"),
		"reverse": false,
	}
