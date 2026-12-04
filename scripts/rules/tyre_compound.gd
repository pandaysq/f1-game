class_name TyreCompound
extends RefCounted
## Tyre compounds for race strategy (0.14.0): soft / medium / hard slicks plus
## intermediate and full wet. Grip and wear ratings are lerped between a dry
## and a wet value by the track wetness (WeatherState), so dry + medium is
## exactly the pre-0.14 physics — the multiplier is 1.0 and nothing moves.
## Ratings can be tuned from vehicle.json (tires.compounds) without touching
## code. Older saves store "slick": sanitize() aliases it to medium.
##
## The dry slicks trade grip against life:
##   soft   +4% grip, 1.55x wear   (quali / short stint)
##   medium  baseline 1.0x wear    (race workhorse)
##   hard   -3.5% grip, 0.62x wear (long stint)

const COMPOUNDS: Array[String] = ["soft", "medium", "hard", "inter", "wet"]
const DRY_COMPOUNDS: Array[String] = ["soft", "medium", "hard"]
const DEFAULT_COMPOUND := "medium"

## Old settings and track files used "slick" for the only dry tyre. Keep the
## alias so existing saves and tests load unchanged.
const ALIASES: Dictionary = {"slick": "medium"}

## Code defaults; vehicle.json tires.compounds may override any rating.
## grip_* multiplies the tire friction, wear_* multiplies the wear rate.
const DEFAULTS: Dictionary = {
	"soft": {"grip_dry": 1.04, "grip_wet": 0.68, "wear_dry": 1.55, "wear_wet": 1.0},
	"medium": {"grip_dry": 1.0, "grip_wet": 0.72, "wear_dry": 1.0, "wear_wet": 1.0},
	"hard": {"grip_dry": 0.965, "grip_wet": 0.74, "wear_dry": 0.62, "wear_wet": 1.0},
	"inter": {"grip_dry": 0.93, "grip_wet": 0.96, "wear_dry": 1.3, "wear_wet": 1.0},
	"wet": {"grip_dry": 0.84, "grip_wet": 1.0, "wear_dry": 1.8, "wear_wet": 0.9},
}

## Chip colors in broadcast tyre-assignment style.
const COLORS: Dictionary = {
	"soft": Color(0.9, 0.16, 0.12),
	"medium": Color(0.96, 0.82, 0.15),
	"hard": Color(0.92, 0.92, 0.92),
	"inter": Color(0.1, 0.85, 0.3),
	"wet": Color(0.2, 0.55, 1.0),
}

## Single-letter chip for the HUD ("S", "M", "H", "I", "W").
const LETTERS: Dictionary = {"soft": "S", "medium": "M", "hard": "H", "inter": "I", "wet": "W"}

## Setup-screen labels.
const LABELS: Dictionary = {
	"soft": "SOFT", "medium": "MEDIUM", "hard": "HARD", "inter": "INTER", "wet": "WET"
}


## True when the compound is one of the setup-screen choices.
static func is_valid(compound: String) -> bool:
	return COMPOUNDS.has(sanitize(compound))


## Normalizes any stored value (old settings files, JSON) to a valid compound.
static func sanitize(compound: String) -> String:
	var key := compound.strip_edges().to_lower()
	if ALIASES.has(key):
		key = str(ALIASES[key])
	return key if COMPOUNDS.has(key) else DEFAULT_COMPOUND


## True for a dry slick (strategy compound rules only apply to these).
static func is_dry(compound: String) -> bool:
	return DRY_COMPOUNDS.has(sanitize(compound))


## Merged ratings (code defaults + optional vehicle.json overrides).
static func _ratings(compound: String, tires: Dictionary) -> Dictionary:
	var key := sanitize(compound)
	var base: Dictionary = DEFAULTS.get(key, DEFAULTS[DEFAULT_COMPOUND])
	var out := {}
	for rating_key in base:
		out[rating_key] = base[rating_key]
	var json: Variant = tires.get("compounds", {}).get(key, {})
	if json is Dictionary:
		for rating_key in json:
			out[rating_key] = float(json[rating_key])
	return out


## Friction multiplier for the compound at the track wetness 0..1. Dry track
## plus medium returns exactly 1.0 (physics unchanged from earlier releases).
static func grip(compound: String, wetness: float, tires: Dictionary = {}) -> float:
	var r := _ratings(compound, tires)
	var wet := clampf(wetness, 0.0, 1.0)
	return lerpf(float(r["grip_dry"]), float(r["grip_wet"]), wet)


## Wear-rate multiplier for the compound at the track wetness 0..1 (wets
## overheat on a dry track, slicks live longer than anyone in the rain).
static func wear_mult(compound: String, wetness: float, tires: Dictionary = {}) -> float:
	var r := _ratings(compound, tires)
	var wet := clampf(wetness, 0.0, 1.0)
	return lerpf(float(r["wear_dry"]), float(r["wear_wet"]), wet)


## The compound with the most grip in the given conditions — the AI's
## automatic setup choice. Ties keep the earlier (faster-wearing) compound out.
static func best_for_wetness(wetness: float, tires: Dictionary = {}) -> String:
	var best := DEFAULT_COMPOUND
	var best_grip := -INF
	for compound in COMPOUNDS:
		var g := grip(compound, wetness, tires)
		if g > best_grip:
			best_grip = g
			best = compound
	return best


## Race-strategy pick for a dry track: soft for a short remaining stint,
## medium normally, hard for a long run. Wet conditions use the weather pick.
static func strategy_pick(wetness: float, laps_left: int, tires: Dictionary = {}) -> String:
	if wetness >= 0.5:
		return best_for_wetness(wetness, tires)
	if wetness >= 0.2:
		return "inter"
	if laps_left <= 3:
		return "soft"
	if laps_left >= 9:
		return "hard"
	return "medium"


## Single-letter HUD chip ("S").
static func letter(compound: String) -> String:
	return str(LETTERS.get(sanitize(compound), "M"))


## Chip color for the compound.
static func color(compound: String) -> Color:
	return COLORS.get(sanitize(compound), COLORS[DEFAULT_COMPOUND])


## Setup-screen label ("MEDIUM").
static func label(compound: String) -> String:
	return str(LABELS.get(sanitize(compound), "MEDIUM"))
