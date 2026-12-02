class_name QualifyingWeekend
extends RefCounted
## Qualifying weekend flow (0.13.0): the player starts at the back, the
## out-lap is free, one flying lap sets the grid. Pure orchestration around
## QualifyingSession — the host keeps ownership of the race session and the
## countdown, and receives `finished` when the grid is ready.
##
## AI times are synthetic: integrate each driver's speed profile instead of
## running seven bots for a minute (see docs/DECISIONS.md, D-024).

signal finished

const HOLD_S := 1.2
const RESULTS_S := 5.0

var session: QualifyingSession
var active := false

var _host: Node
var _cars: Array[Car] = []
var _drivers: Array[AiDriver] = []
var _track: TrackData
var _limits: TrackLimits
var _race_hud: RaceHud
var _touch: TouchControls
var _names: Array = []
var _start_grid: Array[Transform3D] = []
var _hud: Hud
var _order: Array[int] = []
var _hold := 0.0
var _results_left := 0.0
var _lap_clean := true


func setup(
	host: Node,
	cars: Array[Car],
	drivers: Array[AiDriver],
	track: TrackData,
	limits: TrackLimits,
	race_hud: RaceHud,
	touch: TouchControls,
	names: Array,
	start_grid: Array[Transform3D]
) -> void:
	_host = host
	_cars = cars
	_drivers = drivers
	_track = track
	_limits = limits
	_race_hud = race_hud
	_touch = touch
	_names = names
	_start_grid = start_grid


func start() -> void:
	active = true
	session = QualifyingSession.new(_track)
	session.lap_started.connect(_on_lap_started)
	session.lap_completed.connect(_on_lap_completed)
	_limits.cut_committed.connect(_on_track_limits)
	_limits.lap_invalidated.connect(_on_track_limits)
	_hud = Hud.new(_cars[0], session)
	_host.add_child(_hud)
	_hud.attach_context(_track, _limits)
	_hud.show_message("QUALIFYING", "stopwatch", "OUT LAP")
	for i in range(1, _cars.size()):
		_cars[i].visible = false
		_cars[i].collision_layer = 0
		_cars[i].collision_mask = 0
	_cars[0].reset_to(_start_grid[_start_grid.size() - 1])
	_cars[0].external_input = _parked_input()
	_limits.reset_lap()
	_race_hud.visible = false
	if _touch != null:
		_touch.set_overtake_enabled(false)
	_hold = HOLD_S
	print("[qualifying] out lap; the flying lap sets the grid")


func update(delta: float) -> void:
	if not active or _cars.is_empty() or session == null:
		return
	if _results_left > 0.0:
		_results_left -= delta
		if _results_left <= 0.0:
			_finish()
		return
	if _hold > 0.0:
		_hold -= delta
		_cars[0].external_input = _parked_input()
		if _hold <= 0.0:
			_cars[0].external_input = null
			_hud.show_message("FLYING LAP", "stopwatch", "CROSS THE LINE TO START")
		return
	session.update(_cars[0].global_transform.origin, delta)


## `ui_accept` skips the five-second classification; false when there is
## nothing to skip so the caller can keep handling the input.
func skip_results() -> bool:
	if not active or _results_left <= 0.0:
		return false
	_results_left = 0.0
	_finish()
	return true


func _on_lap_started() -> void:
	# Out-lap excursions must not invalidate the flying lap.
	_limits.reset_lap()
	_lap_clean = true
	if _hud != null:
		_hud.show_message("FLYING LAP", "stopwatch", "LAP 1")
	Sfx.select()


## F1 qualifying rules: one sustained off-track moment deletes the lap.
## TrackLimits still needs three cuts for Time Trial, so qualifying marks
## the lap dirty on the first committed cut.
func _on_track_limits(_count: int) -> void:
	if not active or session == null or not session.is_timing():
		return
	if _lap_clean:
		_lap_clean = false
		if _hud != null:
			_hud.show_invalid_lap()


func _on_lap_completed(lap_time: float, _is_best: bool) -> void:
	Sfx.select()
	var valid := _lap_clean and _limits.lap_valid()
	var entries := _build_entries(lap_time if valid else -1.0, not valid)
	_results_left = RESULTS_S
	_cars[0].external_input = _parked_input()
	# No freeze: freezing a RigidBody3D and teleporting it later made the
	# solver eject cars skyward. A hard stop behind the results screen is
	# enough and keeps the body in a clean state for the grid reset.
	_cars[0].linear_velocity = Vector3.ZERO
	_cars[0].angular_velocity = Vector3.ZERO
	if _hud != null:
		_hud.visible = false
	_race_hud.visible = true
	var hint := "RACE STARTS IN %d s" % int(RESULTS_S)
	if not valid:
		hint = "LAP DELETED (TRACK LIMITS) — RACE STARTS IN %d s" % int(RESULTS_S)
	_race_hud.show_results(entries, _names, {}, "QUALIFYING", "1 FLYING LAP", hint)
	print(
		(
			"[qualifying] player lap %s%s; grid set"
			% [RaceHud.format_lap(lap_time), "" if valid else " (deleted: track limits)"]
		)
	)


func _build_entries(player_time: float, deleted: bool = false) -> Array:
	var entries: Array = []
	var player_sort := player_time if player_time > 0.0 else 9999.0
	(
		entries
		. append(
			{
				"car_index": 0,
				"time": player_sort,
				"best_lap": player_time,
				"note": "LAP DELETED" if deleted else "",
			}
		)
	)
	for i in range(1, _cars.size()):
		var driver := _driver_for_car(i)
		var lap := driver.quali_lap_time() if driver != null else -1.0
		(
			entries
			. append(
				{
					"car_index": i,
					"time": lap if lap > 0.0 else 9999.0,
					"best_lap": lap,
					"note": "",
				}
			)
		)
	entries.sort_custom(
		func(a: Dictionary, b: Dictionary) -> bool:
			var ta := float(a["time"])
			var tb := float(b["time"])
			if is_equal_approx(ta, tb):
				return int(a["car_index"]) < int(b["car_index"])
			return ta < tb
	)
	_order.clear()
	var out: Array = []
	for pos in range(entries.size()):
		var entry: Dictionary = entries[pos]
		var car_index := int(entry["car_index"])
		_order.append(car_index)
		(
			out
			. append(
				{
					"position": pos + 1,
					"car_index": car_index,
					"best_lap": float(entry["best_lap"]),
				}
			)
		)
		print(
			(
				"[qualifying] P%d %s %s"
				% [
					pos + 1,
					DriverRoster.tag(car_index),
					RaceHud.format_lap(float(entry["best_lap"]))
				]
			)
		)
	return out


func _driver_for_car(car_index: int) -> AiDriver:
	for driver in _drivers:
		if driver.car == _cars[car_index]:
			return driver
	return null


## Shuffle the cars onto their grid slots with collisions off: two bodies
## must never overlap mid-shuffle, and the player may have stopped where
## another car is parked. Cars stay dynamic — freeze+teleport exploded the
## solver — so the contact pairs are disabled for this frame only.
func _finish() -> void:
	if not active:
		return
	active = false
	_disconnect_signals()
	if _cars.is_empty():
		return
	if _order.size() != _cars.size():
		_order.clear()
		for i in range(_cars.size()):
			_order.append(i)
	for ci in range(_cars.size()):
		_cars[ci].collision_layer = 0
		_cars[ci].collision_mask = 0
	for ci in range(_cars.size()):
		var slot := _order.find(ci)
		if slot < 0:
			slot = ci
		_cars[ci].reset_to(_start_grid[slot])
	for ci in range(_cars.size()):
		_cars[ci].visible = true
		_cars[ci].collision_layer = 2
		_cars[ci].collision_mask = 1 | 2
	for driver in _drivers:
		driver.frozen = true
	_cars[0].external_input = null
	_limits.reset_lap()
	if _hud != null:
		_hud.visible = false
		_hud.queue_free()
		_hud = null
	_race_hud.hide_results()
	print("[qualifying] grid reset, race countdown")
	finished.emit()


func _disconnect_signals() -> void:
	if session != null:
		session.lap_started.disconnect(_on_lap_started)
		session.lap_completed.disconnect(_on_lap_completed)
	if _limits != null:
		_limits.cut_committed.disconnect(_on_track_limits)
		_limits.lap_invalidated.disconnect(_on_track_limits)


func _parked_input() -> Dictionary:
	return {
		"throttle": 0.0,
		"brake": 1.0,
		"steer": 0.0,
		"nitro": false,
		"shift_up": false,
		"shift_down": false,
	}
