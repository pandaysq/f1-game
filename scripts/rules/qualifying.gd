class_name QualifyingSession
extends RefCounted
## One flying qualifying lap (0.13.0). The car spawns at the back of the
## grid, behind the start line: the out-lap is not timed, the clock starts
## on the first forward crossing and stops on the next one. Pure logic, no
## persistence — TimeTrial keeps the permanent lap records.
##
## Signal interface mirrors TimeTrial so the same Hud can display it.

signal lap_started
signal lap_completed(lap_time_s: float, is_best: bool)
signal sector_completed(sector: int, time_s: float, is_best: bool)

var track_name: String = ""
var lap_count: int = 0
var current_lap_time: float = -1.0
var last_lap_time: float = -1.0
var best_lap_time: float = -1.0
var sector_times: Array[float] = []
var best_sector_times: Array[float] = []
var finished: bool = false

var _track: TrackData
var _sector_fractions: Array[float] = []
var _last_progress: float = -1.0
var _max_progress: float = 0.0
var _sim_time: float = 0.0
var _lap_start_time: float = 0.0
var _timing: bool = false


func _init(track: TrackData) -> void:
	_track = track
	track_name = track.track_name
	_build_sector_fractions()
	sector_times.resize(_sector_fractions.size())
	sector_times.fill(-1.0)
	best_sector_times.resize(_sector_fractions.size())
	best_sector_times.fill(-1.0)


func _build_sector_fractions() -> void:
	if _track.timing_lines.is_empty():
		_sector_fractions = [1.0 / 3.0, 2.0 / 3.0]
		return
	var n := float(_track.point_count())
	for line in _track.timing_lines:
		var line_name := str(line.get("name", ""))
		if line_name != "start_finish" and line_name.begins_with("sector"):
			_sector_fractions.append(float(int(line.get("index", 0))) / n)
	_sector_fractions.sort()
	if _sector_fractions.is_empty():
		_sector_fractions = [1.0 / 3.0, 2.0 / 3.0]


## Call every physics tick with the car's global position.
func update(position: Vector3, delta: float) -> void:
	if finished:
		return
	_sim_time += delta
	var progress := _progress_of(position)
	if _last_progress < 0.0:
		_last_progress = progress
		return
	var previous := _last_progress
	_last_progress = progress
	if not _timing:
		# The out-lap ends when the car crosses the start line forward.
		if previous > 0.9 and progress < 0.1:
			_timing = true
			_lap_start_time = _sim_time
			_max_progress = 0.0
			current_lap_time = 0.0
			lap_started.emit()
		return
	for i in range(_sector_fractions.size()):
		var threshold := _sector_fractions[i]
		if previous < threshold and progress >= threshold:
			var split := _sim_time - _lap_start_time
			sector_times[i] = split
			var is_best := best_sector_times[i] < 0.0 or split < best_sector_times[i]
			if is_best:
				best_sector_times[i] = split
			sector_completed.emit(i + 1, split, is_best)
	_max_progress = maxf(_max_progress, progress)
	current_lap_time = _sim_time - _lap_start_time
	if previous > 0.9 and progress < 0.1 and _max_progress >= _last_sector_threshold():
		finished = true
		lap_count = 1
		last_lap_time = current_lap_time
		best_lap_time = last_lap_time
		lap_completed.emit(last_lap_time, true)


func _last_sector_threshold() -> float:
	if _sector_fractions.is_empty():
		return 0.5
	return _sector_fractions[_sector_fractions.size() - 1]


## True between the first and second start-line crossing (flying lap).
func is_timing() -> bool:
	return _timing and not finished


## Current lap progress 0..1 (track-limits fallback / minimap hooks).
func progress() -> float:
	return maxf(_last_progress, 0.0)


## Nearest centerline fraction (windowed search around the last known point).
func _progress_of(position: Vector3) -> float:
	var n := _track.point_count()
	var center := 0
	if _last_progress >= 0.0:
		center = int(_last_progress * float(n))
	var best_index := center
	var best_distance := INF
	var window := 24
	for offset in range(-window, window + 1):
		var index := (center + offset + n) % n
		var distance := _track.points[index].distance_to(position)
		if distance < best_distance:
			best_distance = distance
			best_index = index
	return float(best_index) / float(n)


func format_time(seconds: float) -> String:
	if seconds < 0.0:
		return "--:--.---"
	var minutes := int(seconds) / 60
	var rest := seconds - float(minutes * 60)
	return "%02d:%06.3f" % [minutes, rest]
