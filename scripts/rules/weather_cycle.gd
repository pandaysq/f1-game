class_name WeatherCycle
extends RefCounted
## Live race weather (0.19.0): a deterministic timeline of dry/light/heavy
## phases spread over race progress, plus a wetness scalar that ramps toward
## the current phase target (rain wets the track faster than it dries).
## Pure logic — no scene/autoload — so LAN peers build the same timeline from
## the start seed, and headless checks cover it without rendering.
##
## WeatherState.wetness(kind) gives the target wetness per phase; the actual
## wetness changes at WET_RATE / DRY_RATE per second, so a shower builds up
## and a drying track stays slippery for a while (the player's tyre grip and
## wear in Car read the wetness scalar).

const WET_RATE := 0.035
const DRY_RATE := 0.018
const MIN_PHASE_GAP := 0.12

var start_kind := "dry"
var total_laps := 5
var enabled := false
var phases: Array = []  # [{at: float 0..1, kind: String}]
var _wetness := 0.0


## Timeline for a race. Without live weather (or `live` false) it is a single
## phase with the start kind. Seeded, so the same seed always gives the same
## story; `dry` starts stay dry ~35% of the time, otherwise a shower arrives
## in the middle and often clears before the flag.
static func build_phases(start: String, seed_value: int, live: bool) -> Array:
	var kind := WeatherState.sanitize(start)
	if not live:
		return [{"at": 0.0, "kind": kind}]
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var raw: Array = [{"at": 0.0, "kind": kind}]
	if kind == "dry":
		if rng.randf() < 0.65:
			var at := rng.randf_range(0.30, 0.58)
			var rain := "heavy" if rng.randf() < 0.25 else "light"
			raw.append({"at": at, "kind": rain})
			if at <= 0.68 and rng.randf() < 0.55:
				raw.append({"at": rng.randf_range(at + MIN_PHASE_GAP, 0.90), "kind": "dry"})
	elif kind == "light":
		if rng.randf() < 0.55:
			var dry_at := rng.randf_range(0.26, 0.44)
			raw.append({"at": dry_at, "kind": "dry"})
			if rng.randf() < 0.5 and dry_at <= 0.62:
				raw.append({"at": rng.randf_range(dry_at + MIN_PHASE_GAP, 0.82), "kind": "light"})
		elif rng.randf() < 0.5:
			raw.append({"at": rng.randf_range(0.40, 0.68), "kind": "heavy"})
		else:
			raw.append({"at": rng.randf_range(0.38, 0.62), "kind": "dry"})
	else:
		var ease_at := rng.randf_range(0.22, 0.40)
		raw.append({"at": ease_at, "kind": "light"})
		if rng.randf() < 0.6:
			raw.append({"at": rng.randf_range(ease_at + MIN_PHASE_GAP, 0.78), "kind": "dry"})
		else:
			raw.append({"at": rng.randf_range(ease_at + MIN_PHASE_GAP, 0.86), "kind": "heavy"})
	raw.sort_custom(
		func(a: Dictionary, b: Dictionary) -> bool: return float(a["at"]) < float(b["at"])
	)
	var cleaned: Array = []
	for phase in raw:
		var at := float((phase as Dictionary).get("at", 0.0))
		if cleaned.is_empty():
			cleaned.append({"at": 0.0, "kind": str((phase as Dictionary).get("kind", kind))})
			continue
		var last_at := float((cleaned[cleaned.size() - 1] as Dictionary)["at"])
		if at < last_at + MIN_PHASE_GAP or at >= 0.94:
			continue
		cleaned.append({"at": at, "kind": str((phase as Dictionary).get("kind", kind))})
	return cleaned


## Target phase kind at race progress 0..1 (the last phase at or before it).
static func target_at(phase_list: Array, progress: float) -> String:
	var p := clampf(progress, 0.0, 1.0)
	var kind := "dry"
	for phase in phase_list:
		if not (phase is Dictionary):
			continue
		var at := float((phase as Dictionary).get("at", 0.0))
		if p + 0.000001 >= at:
			kind = str((phase as Dictionary).get("kind", kind))
		else:
			break
	return WeatherState.sanitize(kind)


## Weather kind the track actually feels like at this wetness scalar.
static func kind_for_wetness(wetness: float) -> String:
	if wetness >= 0.65:
		return "heavy"
	if wetness >= 0.15:
		return "light"
	return "dry"


## Short forecast string for the HUD: "RAIN LAP 3", "DRYING", "STAYING DRY".
static func forecast_text(phase_list: Array, progress: float, wetness: float, laps: int) -> String:
	var p := clampf(progress, 0.0, 1.0)
	var target_kind := target_at(phase_list, p)
	var target_w := WeatherState.wetness(target_kind)
	var next: Dictionary = {}
	for phase in phase_list:
		if phase is Dictionary and float((phase as Dictionary).get("at", 0.0)) > p + 0.0001:
			next = phase
			break
	if phase_list.size() <= 1:
		if target_kind == "heavy":
			return "HEAVY RAIN"
		return "LIGHT RAIN" if target_kind == "light" else "STAYING DRY"
	if wetness > target_w + 0.08:
		if (
			not next.is_empty()
			and WeatherState.wetness(str(next.get("kind", "dry"))) > target_w + 0.05
		):
			return _phase_label(next, laps)
		return "DRYING"
	if wetness < target_w - 0.08:
		return "RAIN ARRIVING" if target_w > 0.0 else "DRYING"
	if not next.is_empty():
		return _phase_label(next, laps)
	return "DRYING" if target_kind != "dry" else "STAYING DRY"


static func _phase_label(phase: Dictionary, laps: int) -> String:
	var kind := WeatherState.sanitize(str(phase.get("kind", "dry")))
	var at := clampf(float(phase.get("at", 0.0)), 0.0, 1.0)
	var total := maxi(laps, 1)
	var lap := clampi(int(ceil(at * float(total))), 1, total)
	if kind == "dry":
		return "DRY LAP %d" % lap
	if kind == "heavy":
		return "HEAVY RAIN LAP %d" % lap
	return "RAIN LAP %d" % lap


func setup(start: String, p_total_laps: int, seed_value: int, live: bool) -> void:
	start_kind = WeatherState.sanitize(start)
	total_laps = maxi(p_total_laps, 1)
	enabled = live
	phases = build_phases(start_kind, seed_value, live)
	_wetness = WeatherState.wetness(start_kind)


## Advances wetness toward the current phase target; returns the new wetness.
func update(delta: float, progress: float) -> float:
	var target := WeatherState.wetness(target_at(phases, progress))
	if _wetness < target:
		_wetness = minf(_wetness + WET_RATE * delta, target)
	elif _wetness > target:
		_wetness = maxf(_wetness - DRY_RATE * delta, target)
	return _wetness


func wetness() -> float:
	return _wetness


func kind() -> String:
	return kind_for_wetness(_wetness)


func target_kind(progress: float) -> String:
	return target_at(phases, progress)


func forecast(progress: float) -> String:
	return forecast_text(phases, progress, _wetness, total_laps)
