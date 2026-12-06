class_name RaceFlags
extends RefCounted
## Race-director flags (0.15.0): a yellow flag is thrown when a car stops on
## the track (a hazard) and cleared once the track is flowing again. The
## checkered flag moment is the results screen; blue flags are per-car and
## live in RaceSession (they need race-distance data).
##
## Pure logic — fed one state dict per car every physics tick, unit-testable.

signal changed(flag: String)

const HAZARD_SPEED_MPS := 2.5
const HAZARD_DELAY_S := 1.5
const YELLOW_MIN_S := 5.0
const START_GRACE_S := 3.0

var yellow := false

var _armed := false
var _grace_left := 0.0
var _hazard_time := 0.0
var _yellow_left := 0.0


## Arms the system at the green flag. Until then stationary cars on the grid
## must not throw a yellow.
func start() -> void:
	_armed = true
	_grace_left = START_GRACE_S
	_hazard_time = 0.0
	_yellow_left = 0.0


func reset() -> void:
	_armed = false
	_grace_left = 0.0
	_hazard_time = 0.0
	_yellow_left = 0.0
	yellow = false


## states: [{speed: float, finished: bool, on_track: bool}, ...]
func update(states: Array, delta: float) -> void:
	if not _armed:
		return
	if _grace_left > 0.0:
		_grace_left = maxf(_grace_left - delta, 0.0)
		return
	var hazard := false
	for state in states:
		if bool(state.get("finished", false)):
			continue
		if float(state.get("speed", 0.0)) < HAZARD_SPEED_MPS and bool(state.get("on_track", true)):
			hazard = true
			break
	if hazard:
		_hazard_time += delta
		if not yellow and _hazard_time >= HAZARD_DELAY_S:
			yellow = true
			_yellow_left = YELLOW_MIN_S
			changed.emit("yellow")
	else:
		_hazard_time = 0.0
	if yellow:
		_yellow_left -= delta
		# The flag stays out while the hazard is still there: a minimum
		# duration avoids flicker, a recovered track brings the green.
		if _yellow_left <= 0.0 and not hazard:
			yellow = false
			changed.emit("green")
