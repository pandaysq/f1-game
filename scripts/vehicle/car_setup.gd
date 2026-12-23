class_name CarSetup
extends RefCounted
## Garage car setup (0.17.0): six player-tunable parameters that map onto the
## existing vehicle.json physics constants through Car.apply_tuning().
## Pure logic, no scene/autoload so the garage UI and headless checks share a
## single source of truth. Defaults are an exact identity (all multipliers
## 1.0, brake bias 0.58, zero ride-height change): a car without tuning runs
## the untouched 0.16 physics.
##
## Trade-offs:
## - front wing: +6% front downforce per step (sharper turn-in), +1.5% drag
## - rear wing: +6% rear downforce per step (stability), +3.5% drag
## - ride height: low = +4% ground-effect downforce & lower COM but 10%
##   stiffer suspension; high = -3% downforce, softer, more compliant
## - suspension: soft 0.85x / hard 1.15x spring, damper and ARB rates
## - brake bias: front share 54..62% (front lock-up vs rear instability)
## - tyre pressure: low pressure = more grip + more rolling drag; high
##   pressure = less rolling drag but less mechanical grip

const ITEMS: Array[String] = [
	"front_wing",
	"rear_wing",
	"ride_height",
	"suspension",
	"brake_bias",
	"tyre_pressure",
]

const OPTIONS := {
	"front_wing": [1, 2, 3, 4, 5],
	"rear_wing": [1, 2, 3, 4, 5],
	"ride_height": ["low", "mid", "high"],
	"suspension": ["soft", "mid", "hard"],
	"brake_bias": [54, 56, 58, 60, 62],
	"tyre_pressure": [20, 22, 24, 26],
}

const DEFAULTS := {
	"front_wing": 3,
	"rear_wing": 3,
	"ride_height": "mid",
	"suspension": "mid",
	"brake_bias": 58,
	"tyre_pressure": 22,
}

const LABELS := {
	"front_wing": "FRONT WING",
	"rear_wing": "REAR WING",
	"ride_height": "RIDE HEIGHT",
	"suspension": "SUSPENSION",
	"brake_bias": "BRAKE BIAS",
	"tyre_pressure": "TYRE PRESSURE",
}

const PRESET_NAMES: Array[String] = ["BALANCED", "TOP SPEED", "TECHNICAL"]

const PRESETS := {
	"BALANCED":
	{
		"front_wing": 3,
		"rear_wing": 3,
		"ride_height": "mid",
		"suspension": "mid",
		"brake_bias": 58,
		"tyre_pressure": 22,
	},
	"TOP SPEED":
	{
		"front_wing": 2,
		"rear_wing": 1,
		"ride_height": "low",
		"suspension": "hard",
		"brake_bias": 58,
		"tyre_pressure": 26,
	},
	"TECHNICAL":
	{
		"front_wing": 4,
		"rear_wing": 4,
		"ride_height": "low",
		"suspension": "soft",
		"brake_bias": 60,
		"tyre_pressure": 20,
	},
}


## Valid setup dictionary: every known key gets a legal value, unknown keys
## and bad values fall back to DEFAULTS. JSON floats ("3.0") normalize to the
## option's real type (int or string).
static func normalize(setup: Dictionary) -> Dictionary:
	var out := {}
	for key in ITEMS:
		out[key] = _valid_value(key, setup.get(key, DEFAULTS[key]))
	return out


static func default_setup() -> Dictionary:
	return normalize({})


static func preset(preset_name: String) -> Dictionary:
	var raw: Dictionary = PRESETS.get(preset_name, DEFAULTS)
	return normalize(raw)


static func _valid_value(key: String, value: Variant) -> Variant:
	var options: Array = OPTIONS.get(key, [])
	if options.is_empty():
		return DEFAULTS.get(key, value)
	if options[0] is String:
		var text := str(value).to_lower()
		return text if options.has(text) else DEFAULTS[key]
	if value is int or value is float:
		var number := int(round(float(value)))
		if options.has(number):
			return number
	return DEFAULTS[key]


## Display label for a choice button: "3", "MID", "58%", "22 PSI".
static func value_label(key: String, value: Variant) -> String:
	if key == "brake_bias":
		return "%d%%" % int(value)
	if key == "tyre_pressure":
		return "%d PSI" % int(value)
	return str(value).to_upper()


## Physics multipliers/values consumed by Car.apply_tuning().
## Keys: front_wing, rear_wing, downforce, drag, stiffness, brake_bias
## (fraction 0..1), grip, rolling_resistance, com_dy (metres).
static func mods(setup: Dictionary) -> Dictionary:
	var s := normalize(setup)
	var front := int(s["front_wing"])
	var rear := int(s["rear_wing"])
	var ride := str(s["ride_height"])
	var susp := str(s["suspension"])
	var bias := int(s["brake_bias"])
	var psi := int(s["tyre_pressure"])

	var front_mult := 1.0 + float(front - 3) * 0.06
	var rear_mult := 1.0 + float(rear - 3) * 0.06
	var ride_df := 1.04 if ride == "low" else (0.97 if ride == "high" else 1.0)
	var ride_drag := 0.99 if ride == "low" else (1.02 if ride == "high" else 1.0)
	var ride_stiff := 1.10 if ride == "low" else (0.90 if ride == "high" else 1.0)
	var susp_mult := 0.85 if susp == "soft" else (1.15 if susp == "hard" else 1.0)
	var drag_mult := (1.0 + float(front - 3) * 0.015 + float(rear - 3) * 0.035) * ride_drag
	return {
		"front_wing": front_mult,
		"rear_wing": rear_mult,
		"downforce": ride_df,
		"drag": drag_mult,
		"stiffness": susp_mult * ride_stiff,
		"brake_bias": float(bias) / 100.0,
		"grip": _pressure_grip(psi),
		"rolling_resistance": _pressure_rr(psi),
		"com_dy": -0.015 if ride == "low" else (0.02 if ride == "high" else 0.0),
	}


static func _pressure_grip(psi: int) -> float:
	match psi:
		20:
			return 1.025
		24:
			return 0.985
		26:
			return 0.965
	return 1.0


static func _pressure_rr(psi: int) -> float:
	match psi:
		20:
			return 1.05
		24:
			return 0.96
		26:
			return 0.92
	return 1.0


## Human-readable stat summary for the garage strip: [[label, text], ...].
## Percent values describe the setup relative to the default car.
static func summary(setup: Dictionary) -> Array:
	var m := mods(setup)
	var front_mult := float(m["front_wing"])
	var rear_mult := float(m["rear_wing"])
	var df_mult := (front_mult + rear_mult) * 0.5 * float(m["downforce"])
	var balance := front_mult / maxf(front_mult + rear_mult, 0.001) * 100.0
	return [
		["DOWNFORCE", "%d%%" % int(round(df_mult * 100.0))],
		["DRAG", "%d%%" % int(round(float(m["drag"]) * 100.0))],
		["GRIP", "%d%%" % int(round(float(m["grip"]) * 100.0))],
		["FRONT BALANCE", "%d%%" % int(round(balance))],
		["STIFFNESS", "%d%%" % int(round(float(m["stiffness"]) * 100.0))],
	]
