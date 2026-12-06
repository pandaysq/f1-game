class_name RaceControl
extends RefCounted
## Race director (0.15.0): yellow/blue flags, the final-lap call and the
## player's time penalties (track limits, contacts). Split out of main.gd to
## keep the scene script under the gdlint file-size budget and to make the
## rules callable from the headless checks without a running race.

const CONTACT_COOLDOWN_MS := 3000
const TRACK_LIMIT_PENALTY_S := 5.0

var flags := RaceFlags.new()

var _track: TrackData
var _session: RaceSession
var _cars: Array[Car] = []
var _hud: RaceHud
var _track_penalty_lap := false  # one +5 s per lap after three cuts
var _blue_active := false
var _contact_count := 0
var _last_contact_ms := 0


func _init(track: TrackData, session: RaceSession, cars: Array[Car], hud: RaceHud) -> void:
	_track = track
	_session = session
	_cars = cars
	_hud = hud
	flags.changed.connect(_on_flag)
	session.lap_completed.connect(on_lap_completed)


## Green flag: arm the hazard detector after the grid pulls away.
func start() -> void:
	flags.start()


## Race over / countdown reset: clear the banner and one-shot state.
func stop() -> void:
	flags.reset()
	_track_penalty_lap = false
	_blue_active = false
	if _hud != null:
		_hud.set_yellow_flag(false)


func caution() -> bool:
	return flags.yellow


## Per-tick: enrich the state dicts with what the flag logic needs, run the
## yellow detector and mirror the player's blue flag.
func update(states: Array, delta: float) -> void:
	if _session == null or _track == null or _hud == null:
		return
	if not _session.started or not _session.classification.is_empty():
		return
	for i in range(states.size()):
		var state: Dictionary = states[i]
		state["finished"] = _session.finished[i]
		state["on_track"] = _on_track(i)
	flags.update(states, delta)
	var blue := _session.blue_flag_for(0)
	if blue != _blue_active:
		_blue_active = blue
		if blue:
			_hud.show_message(
				"BLUE FLAG",
				"flag",
				"LET THE LEADER PASS",
				Color(0.45, 0.7, 1.0),
				Color(0.45, 0.7, 1.0)
			)


## Player lap crossing: a new lap gets a fresh track-limits allowance and the
## penultimate lap announces the final one.
func on_lap_completed(car_index: int, _lap_time: float = 0.0) -> void:
	if car_index != 0 or _session == null or _hud == null:
		return
	_track_penalty_lap = false
	if _session.laps_completed[0] == _session.total_laps - 1:
		_hud.show_message("FINAL LAP", "checkered-flag", "", Color.WHITE)


## Third cut in a lap: in a race that is a +5 s penalty (once per lap).
## Returns true when a penalty was booked so the caller skips the plain
## "lap deleted" flash.
func on_track_limits_invalidated() -> bool:
	if _session == null or _hud == null:
		return false
	if not _session.started or not _session.classification.is_empty():
		return false
	if _track_penalty_lap:
		return false
	_track_penalty_lap = true
	_session.add_penalty(0, TRACK_LIMIT_PENALTY_S, "TRACK LIMITS")
	_hud.show_penalty(TRACK_LIMIT_PENALTY_S, "TRACK LIMITS")
	return true


## Car-to-car contact: the first hit is a warning, further hits cost 5 s.
## The cooldown stops one crash booking several penalties through repeated
## body signals.
func on_contact(body: Node) -> void:
	if not (body is Car):
		return
	if _session == null or _hud == null:
		return
	if not _session.started or not _session.classification.is_empty():
		return
	var now := Time.get_ticks_msec()
	if now - _last_contact_ms < CONTACT_COOLDOWN_MS:
		return
	_last_contact_ms = now
	_contact_count += 1
	if _contact_count == 1:
		_hud.show_message("CONTACT WARNING", "flag", "AVOID COLLISIONS", F1Theme.YELLOW)
		return
	_session.add_penalty(0, TRACK_LIMIT_PENALTY_S, "CONTACT")
	_hud.show_penalty(TRACK_LIMIT_PENALTY_S, "CONTACT")


func _on_flag(flag: String) -> void:
	if _hud == null:
		return
	if flag == "yellow":
		_hud.set_yellow_flag(true)
		_hud.show_message("YELLOW FLAG", "flag", "SLOW DOWN", F1Theme.YELLOW)
	elif flag == "green":
		_hud.set_yellow_flag(false)
		_hud.show_message("GREEN FLAG", "flag", "", Color(0.25, 0.95, 0.4))


## True when car i is still between the road edges (+ kerb margin). A car
## parked on the grass or in the pit lane must not caution the track.
func _on_track(i: int) -> bool:
	if _track == null or _session == null or i >= _cars.size():
		return true
	if i >= _session.progress.size() or _session.progress[i] < 0.0:
		return true
	var n := _track.point_count()
	var idx := clampi(int(_session.progress[i] * float(n)), 0, n - 1)
	var half := _track.widths[idx] * 0.5 + 2.0
	return _cars[i].global_transform.origin.distance_to(_track.points[idx]) <= half
