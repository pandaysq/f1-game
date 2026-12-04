class_name PitLane
extends RefCounted
## Pit lane model (0.14.0): a lane parallel to the centerline between an
## entry and an exit index, offset to the left or right of the racing
## direction. Tracks may author their own visual pit lane (Endurance Run) or
## leave the geometry out; this class only owns the driving/lap logic:
## lane centreline, along-distance, box slots, speed limit and the stop
## window. Pure logic, unit-testable without a scene.

## Lane point spacing follows the track centerline; these samples are used by
## pure-pursuit AI and the player's pit assist.
var points: Array[Vector3] = []
var distances: Array[float] = []  # distance from the pit entry, metres
var total_length := 0.0

var entry_index := 0
var exit_index := 0
var side_sign := 1.0  # +1 right of travel, -1 left
var offset_m := 18.0
var width_m := 10.0
var limiter_mps := 22.22  # 80 km/h
var taper_m := 45.0
var stop_time_s := 2.5
var box_start_m := 55.0
var box_gap_m := 8.0
var box_window_m := 4.5
var valid := false


## Build the lane from TrackData.pit_lane. Returns an invalid object when the
## track has no pit lane or the data is unusable; callers then disable pits.
static func from_track(track: TrackData, config: Dictionary = {}) -> PitLane:
	var lane := PitLane.new()
	lane._build(track, config)
	return lane


func _build(track: TrackData, config: Dictionary) -> void:
	valid = false
	if track == null or track.pit_lane.is_empty() or track.point_count() < 8:
		return
	var pit := track.pit_lane
	side_sign = -1.0 if str(pit.get("side", "right")).to_lower() == "left" else 1.0
	entry_index = posmod(int(pit.get("entry_index", 0)), track.point_count())
	exit_index = posmod(int(pit.get("exit_index", 1)), track.point_count())
	offset_m = maxf(float(pit.get("offset_m", 18.0)), 1.0)
	width_m = maxf(float(pit.get("width_m", 10.0)), 3.0)
	limiter_mps = clampf(float(pit.get("limiter_kph", 80.0)) / 3.6, 5.0, 40.0)
	taper_m = maxf(float(pit.get("taper_m", 45.0)), 5.0)
	stop_time_s = maxf(float(config.get("stop_time_s", pit.get("stop_time_s", 2.5))), 0.5)
	box_start_m = maxf(float(config.get("box_start_m", pit.get("box_start_m", 55.0))), 5.0)
	box_gap_m = maxf(float(config.get("box_gap_m", pit.get("box_gap_m", 8.0))), 4.0)
	box_window_m = maxf(float(config.get("box_window_m", 4.5)), 1.0)

	# First pass: raw centerline positions and arc lengths. A pit lane may
	# wrap over the start/finish line, so walk with posmod until exit.
	var raw_pos: Array[Vector3] = []
	var raw_len: Array[float] = []
	var idx := entry_index
	var guard := 0
	var max_steps := track.point_count() + 1
	while guard < max_steps:
		raw_pos.append(track.points[idx])
		raw_len.append(0.0)
		if idx == exit_index:
			break
		idx = (idx + 1) % track.point_count()
		guard += 1
	if raw_pos.size() < 3:
		return
	var running := 0.0
	for i in range(1, raw_pos.size()):
		running += raw_pos[i - 1].distance_to(raw_pos[i])
		raw_len[i] = running
	total_length = running
	if total_length < 80.0:
		return

	# Second pass: blend the offset in/out so the lane starts at the road
	# edge and merges back instead of appearing as a wall of asphalt.
	points.clear()
	distances.clear()
	for i in range(raw_pos.size()):
		var along := raw_len[i]
		var ramp := clampf(minf(along, total_length - along) / taper_m, 0.0, 1.0)
		var side := track.side_at(posmod(entry_index + i, track.point_count()))
		var pos := raw_pos[i] + side * side_sign * offset_m * ramp
		points.append(pos)
		distances.append(along)
	valid = true


## Lane point nearest to a world position. hint is the previous lane index
## (use -1 for a full scan); the window is wide enough for a car at 300 km/h.
func nearest(pos: Vector3, hint: int = -1) -> Dictionary:
	if not valid:
		return {}
	var best := 0
	var best_d := INF
	if hint >= 0 and hint < points.size():
		for offset in range(-40, 41):
			var i := posmod(hint + offset, points.size())
			var d := points[i].distance_squared_to(pos)
			if d < best_d:
				best_d = d
				best = i
		if best_d > 1600.0:  # >40 m: teleport/reset, fall back to a full scan
			return nearest(pos, -1)
	else:
		for i in range(points.size()):
			var d := points[i].distance_squared_to(pos)
			if d < best_d:
				best_d = d
				best = i
	return {"index": best, "along": distances[best], "distance": sqrt(best_d)}


## True when the car is physically inside the pit lane (not just near its
## entry taper). The extra 1.5 m absorbs kerb/road-edge width.
func in_lane(pos: Vector3, hint: int = -1) -> bool:
	var hit := nearest(pos, hint)
	if hit.is_empty():
		return false
	var along := float(hit["along"])
	if along < taper_m * 0.6 or along > total_length - taper_m * 0.6:
		return false
	return float(hit["distance"]) <= width_m * 0.5 + 1.5


## Interpolated lane position at a given distance from the entry.
func sample(along: float) -> Dictionary:
	if not valid:
		return {}
	var s := clampf(along, 0.0, total_length)
	var i := 0
	while i < distances.size() - 2 and distances[i + 1] < s:
		i += 1
	var span := maxf(distances[i + 1] - distances[i], 0.001)
	var t := clampf((s - distances[i]) / span, 0.0, 1.0)
	var pos := points[i].lerp(points[i + 1], t)
	var dir := (points[i + 1] - points[i]).normalized()
	return {"pos": pos, "dir": dir, "index": i}


## Point `ahead_m` further down the lane from `along` — AI pure-pursuit target.
func look_ahead(along: float, ahead_m: float) -> Dictionary:
	return sample(along + ahead_m)


## Box slot for a car: the player starts closest to the pit entry.
func box_m(car_index: int) -> float:
	var box := box_start_m + box_gap_m * float(maxi(car_index, 0))
	return minf(box, maxf(total_length - taper_m, box_start_m))


## Speed target for the auto-stop approach: limiter speed until the braking
## zone, then a constant-deceleration ramp to the box. 0 = hold the car still.
func approach_speed(box: float, along: float) -> float:
	var remaining := box - along
	if remaining <= 0.25:
		return 0.0
	return minf(limiter_mps, sqrt(2.0 * 4.2 * remaining))


## How far past/before the box the car is: 0 inside the window.
func box_error(box: float, along: float) -> float:
	return along - box


func is_in_box(box: float, along: float) -> bool:
	return absf(box_error(box, along)) <= box_window_m
