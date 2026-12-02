class_name AiDriver
extends Node
## Drives a Car along a RacingLine with a SpeedProfile (Phase 2).
## Pure-pursuit steering + reachable-speed controller (brake-limited
## against the profile ahead). Deterministic per seed. The race session
## injects per-tick context: frozen (grid/countdown), overtake_available,
## target_offset (overtake side). Emits reset_requested when the car is
## off-track or stuck; the race resets it.

signal reset_requested

const WHEELBASE_M := 3.1
const V_TOP_MPS := 94.0
const BRAKE_LOOKAHEAD_M := 70.0
## Steering/throttle recompute at 30 Hz — per-tick GDScript AI was the top
## CPU cost on phones (0.10.2 fps triage). The tick interval is derived from
## Engine.physics_ticks_per_second (4 ticks at 120 Hz, 2 at 60 Hz) and the
## command slew rate is scaled to match.
const DECISION_HZ := 30.0
## Line-index search window around the last index (at 30 Hz decisions a
## car covers under 3 m per decision; +-12 points is ~70 m of slack).
const SEARCH_WINDOW := 12

var car: Car
var line: RacingLine
var profile: SpeedProfile
var track: TrackData
var difficulty: Dictionary = {}

## race-injected context (defaults keep the driver running free)
var frozen: bool = false
var overtake_available: bool = false
## Overtake/defend offset request from the race director, metres relative to
## the racing line (+ = right of travel). The driver slews toward it.
var target_offset_m: float = 0.0
## 0..1: how early the driver commits to a pass and how much traffic it
## tolerates before lifting. Set from the difficulty level.
var aggression: float = 0.5
## Stable personal line offset so the pack does not drive nose-to-tail on
## exactly the same rubber.
var base_offset_m: float = 0.0
## Race-injected traffic brake (0..1). Applied on top of the speed profile
## when another car is directly ahead and the driver is not yet alongside.
var traffic_brake: float = 0.0

var seed_value: int = 0
## Deterministic per-seed qualifying spread (±1.2%), so identical AI
## difficulty settings still produce an ordered grid instead of a tie.
var quali_bias: float = 0.0

var _index := 0
var _offset_cmd := 0.0
var _searched := false
var _steer_cmd := 0.0
var _rng := RandomNumberGenerator.new()
var _offtrack_seconds := 0.0
var _stuck_seconds := 0.0
var _decision_countdown := 0
var _decision_ticks := 4
var _cmd_throttle := 0.0
var _cmd_brake := 0.0
var _mu_eff := 0.95
var _pace := 1.0
var _steer_noise := 0.0
var _mass := 750.0
var _c_df := 1.0
var _c_drag := 0.48
var _input_buffer := {}  # reused: no dict allocation per tick


func setup(
	p_car: Car,
	p_track: TrackData,
	p_line: RacingLine,
	p_profile: SpeedProfile,
	p_difficulty: Dictionary,
	p_seed: int
) -> void:
	car = p_car
	track = p_track
	line = p_line
	profile = p_profile
	difficulty = p_difficulty
	seed_value = p_seed
	_rng.seed = p_seed
	_decision_ticks = maxi(1, int(round(Engine.physics_ticks_per_second / DECISION_HZ)))
	# AI uses the full assist stack except steering assist (it steers itself)
	car.assists_on["auto_gearbox"] = true
	car.assists_on["traction_control"] = true
	car.assists_on["abs"] = true
	car.assists_on["stability_control"] = true
	car.assists_on["steering_assist"] = false
	# derived constants cached once (0.10.2): reading JSON dictionaries
	# every physics tick was measurable GDScript overhead at 120 Hz
	_mu_eff = float(difficulty.get("mu_eff", 0.95))
	_pace = float(difficulty.get("pace", 1.0))
	_steer_noise = float(difficulty.get("steer_noise", 0.0))
	aggression = clampf(float(difficulty.get("aggression", 0.5)), 0.0, 1.0)
	# ±0.6 m personal line, scaled by aggression: a rookie holds the middle,
	# a legend uses the full width and lines up passes earlier.
	base_offset_m = _rng.randf_range(-0.6, 0.6) * (0.35 + 0.65 * aggression)
	_offset_cmd = base_offset_m
	# Seed-only hash: drawing from _rng here would shift the race line offsets
	# of every existing AI save/replay.
	quali_bias = (float((seed_value * 7919) % 2001) / 2000.0 - 0.5) * 0.024
	_mass = float(car.data.get("mass_kg", 750.0))
	var aero: Dictionary = car.data.get("aero", {})
	_c_df = float(aero.get("front_wing_coeff", 0.45)) + float(aero.get("rear_wing_coeff", 0.55))
	_c_drag = float(aero.get("drag_coeff", 0.48))
	_input_buffer = {
		"throttle": 0.0,
		"brake": 0.0,
		"steer": 0.0,
		"nitro": false,
		"shift_up": false,
		"shift_down": false,
	}


func _physics_process(delta: float) -> void:
	if car == null or line == null or profile == null:
		return
	if not frozen:
		var v_fwd := _forward_speed()
		_recovery_tick(v_fwd, delta)
		# decisions at 30 Hz (0.10.2): pure-pursuit steering and the throttle
		# envelope change slowly next to the physics tick; between decisions
		# the last commanded values are reused as-is
		_decision_countdown -= 1
		if _decision_countdown <= 0:
			_decision_countdown = _decision_ticks
			_update_index()
			var steer := _steering(v_fwd, delta)
			# the profile already IS the achievable speed at this point (its own
			# backward pass is monotone); re-deriving a windowed limit here jumps
			# non-monotonically and caused late braking into the hairpin
			var target := profile.at(_index) * _pace
			var throttle := clampf((target - v_fwd) / 6.0, 0.0, 1.0)
			var brake := clampf((v_fwd - target) * 0.5, 0.0, 1.0)
			# Traffic avoidance: lift/brake when the car directly ahead is
			# slower and the driver is not yet alongside. The race director
			# supplies the value; it fades once the pass is committed.
			brake = maxf(brake, clampf(traffic_brake, 0.0, 1.0))
			# corner power budget: full throttle mid-corner at 25+ m/s trips the
			# traction limit (combined slip); scale throttle by the unused grip
			var k_now := absf(line.curvature[_index])
			var a_lat := v_fwd * v_fwd * k_now
			var a_budget := _mu_eff * 9.81 * 1.4
			if a_budget > 0.1:
				throttle *= sqrt(clampf(1.0 - a_lat * a_lat / (a_budget * a_budget), 0.0, 1.0))
			if brake > 0.05:
				throttle = 0.0
			_cmd_throttle = throttle
			_cmd_brake = brake
			_input_buffer["steer"] = _steer_cmd
			_input_buffer["throttle"] = _cmd_throttle
			_input_buffer["brake"] = brake
	else:
		_input_buffer["steer"] = 0.0
		_input_buffer["throttle"] = 0.0
		_input_buffer["brake"] = 0.0
	car.external_input = _input_buffer
	# Active aero itself is automatic in Car. Overtake Mode spends the 0.5 MJ
	# battery only when the race director says a pass is on and the car is in
	# Straight Mode; boosting mid-corner would just light up the rear tyres.
	car.overtake_requested = (
		overtake_available
		and not frozen
		and _input_buffer["brake"] < 0.2
		and car.aero_mode == "straight"
		and car.overtake_left_mj > 0.02
	)


func _forward_speed() -> float:
	return maxf(-car.global_transform.basis.z.dot(car.linear_velocity), 0.0)


func _update_index() -> void:
	var n := line.points.size()
	if not _searched:
		_searched = true
		var best := 0
		var best_d := INF
		for i in range(n):
			var d := line.points[i].distance_squared_to(car.global_transform.origin)
			if d < best_d:
				best_d = d
				best = i
		_index = best
		return
	var best := _index
	var best_d := INF
	for off in range(-SEARCH_WINDOW, SEARCH_WINDOW + 1):
		var i := (_index + off + n) % n
		var d := line.points[i].distance_squared_to(car.global_transform.origin)
		if d < best_d:
			best_d = d
			best = i
	_index = best


func _steering(v_fwd: float, dt: float) -> float:
	var n := line.points.size()
	var look_m := clampf(6.0 + v_fwd * 0.7, 6.0, 30.0)
	var desired_offset := base_offset_m + target_offset_m
	# ~6 m/s lateral slew: decisive enough for a pass, smooth enough not to
	# twitch the car at 300 km/h.
	_offset_cmd = move_toward(_offset_cmd, desired_offset, 6.0 * dt * float(_decision_ticks))
	var i := _index
	var acc := 0.0
	while acc < look_m:
		i = (i + 1) % n
		acc += line.lengths[(i - 1 + n) % n]
	var side := track.side_at(i)
	var target_pos := line.points[i] + side * _offset_cmd
	var to_target := target_pos - car.global_transform.origin
	var fwd := -car.global_transform.basis.z
	var right := car.global_transform.basis.x
	var alpha := atan2(to_target.dot(right), to_target.dot(fwd))
	var delta := atan2(2.0 * WHEELBASE_M * sin(alpha), maxf(look_m, 0.5))
	# curvature-envelope cap: never command a tighter radius than ~0.7x the
	# local line radius (pursuit + slip overshoot spiral otherwise)
	var k_line := 0.0
	for off in range(-1, 4):
		k_line = maxf(k_line, absf(line.curvature[(_index + off + n) % n]))
	var r_line := 1.0 / maxf(k_line, 1e-6)
	var delta_line_cap := atan(WHEELBASE_M / maxf(r_line * 0.7, 5.0))
	delta = clampf(delta, -delta_line_cap, delta_line_cap)
	# grip-envelope cap: never command more steer than the lateral budget can
	# hold (bicycle model). Uncapped pursuit demands 0.4 rad at 25 m/s ->
	# 89 m/s^2 -> guaranteed spin. The 1.5 slack covers understeer gradient.
	var a_cap := _mu_eff * (9.81 + _c_df * v_fwd * v_fwd / _mass) * 1.5
	var delta_cap := atan(a_cap * WHEELBASE_M / maxf(v_fwd * v_fwd, 4.0))
	delta = clampf(delta, -delta_cap, delta_cap)
	var max_steer := car._max_steer_angle(v_fwd)
	var steer := clampf(delta / maxf(max_steer, 0.01), -1.0, 1.0)
	# command slew: full lock in ~0.35 s, kills the correction overshoot
	# slew step scaled by the decision interval keeps the old full-lock time
	steer = move_toward(_steer_cmd, steer, 3.0 * dt * float(_decision_ticks))
	_steer_cmd = steer
	if _steer_noise > 0.0:
		steer = clampf(steer + (_rng.randf() * 2.0 - 1.0) * _steer_noise, -1.0, 1.0)
	return steer


## Max speed now such that braking to every profile speed ahead stays feasible.
func _reachable_speed() -> float:
	var n := line.points.size()
	var mu_eff := float(difficulty.get("mu_eff", 0.95))
	var vehicle: Dictionary = car.data
	var mass := float(vehicle.get("mass_kg", 750.0))
	var aero: Dictionary = vehicle.get("aero", {})
	var c_drag := float(aero.get("drag_coeff", 0.48))
	var c_df := float(aero.get("front_wing_coeff", 0.45)) + float(aero.get("rear_wing_coeff", 0.55))
	var limit := V_TOP_MPS
	var dist := 0.0
	var i := _index
	while dist < BRAKE_LOOKAHEAD_M:
		var v_cap := profile.at(i)
		var a_brake := mu_eff * 9.81 + (mu_eff * c_df + c_drag) / mass * v_cap * v_cap
		limit = minf(limit, sqrt(v_cap * v_cap + 2.0 * a_brake * dist))
		dist += line.lengths[i]
		i = (i + 1) % n
	return limit


## Off-track / stuck watchdog: asks the race for a reset.
func _recovery_tick(v_fwd: float, delta: float) -> void:
	var center_d := track.points[_index].distance_to(car.global_transform.origin)
	var half_width := track.widths[_index] * 0.5
	if center_d > half_width + 4.0:
		_offtrack_seconds += delta
	else:
		_offtrack_seconds = 0.0
	if v_fwd < 1.5 and not frozen:
		_stuck_seconds += delta
	else:
		_stuck_seconds = 0.0
	# 0.7.0: snappier race recovery — a car pinned against a wall must not
	# sit there for 5+ seconds (watchdog margins stay clear of the ~5.8 m
	# clean-line excursions the solo lap test allows)
	if _offtrack_seconds > 3.0 or _stuck_seconds > 2.5:
		_offtrack_seconds = 0.0
		_stuck_seconds = 0.0
		reset_requested.emit()


## Synthetic flying lap for the qualifying grid: integrate the speed profile
## (target speeds already include the difficulty's mu_eff) with the driver's
## pace multiplier. Traffic/wake are ignored — this is a clear-track lap.
func quali_lap_time() -> float:
	if profile == null:
		return -1.0
	var time := 0.0
	for i in range(profile.speeds.size()):
		time += profile.lengths[i] / maxf(profile.speeds[i] * _pace, 1.0)
	return time * (1.0 + quali_bias)


## Reset to the nearest line point, facing along the line.
func reset_to_line() -> void:
	_searched = false
	_update_index()
	var dir := track.direction_at(_index)
	var side := track.side_at(_index)
	var origin := line.points[_index] + Vector3.UP * 0.6
	var offset := base_offset_m + target_offset_m
	if absf(offset) > 0.01:
		origin += side * clampf(offset, -4.0, 4.0)
	_offset_cmd = base_offset_m
	car.reset_to(Transform3D(TrackBuilder.alignment_basis(dir), origin))
