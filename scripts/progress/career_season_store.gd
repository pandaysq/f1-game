class_name CareerSeasonStore
extends RefCounted
## Career season (0.17.0): offline championship-style season with a team
## budget and a four-branch upgrade tree. Pure logic (no autoload / scene),
## state in user://career_season.json, injectable path for headless checks.
##
## Flow: new_season() creates a schedule from the track catalog and starting
## budget; each finished round pays prize money by finishing position and
## advances the calendar; buy_upgrade() spends credits on aero / engine /
## chassis / brakes; performance_mods() turns the purchase levels into car
## multipliers applied only in career races (other modes stay spec).
## A new season keeps the banked budget and purchased upgrades.

const DEFAULT_PATH := "user://career_season.json"
const VERSION := 1
const START_BUDGET := 600
const MAX_UPGRADE_LEVEL := 3
const PLAYER_NAME := "YOU"

const UPGRADE_KEYS: Array[String] = ["aero", "engine", "chassis", "brakes"]
const UPGRADE_LABELS := {
	"aero": "AERO",
	"engine": "POWER UNIT",
	"chassis": "CHASSIS",
	"brakes": "BRAKES",
}
## Cost of buying level 1, 2 and 3 of any branch.
const UPGRADE_COSTS: Array[int] = [400, 800, 1300]
## Prize money by finishing position (P1..P8); lower positions get the last.
const PRIZE_MONEY: Array[int] = [700, 550, 450, 350, 300, 250, 200, 150]
const ROUND_CHOICES: Array[int] = [4, 6]
const DIFFICULTIES: Array[String] = ["rookie", "pro", "legend"]

## Upgrade effects per level (documented trade-offs):
## aero: +2.5% downforce, +1.5% drag; engine: +2% torque, +1% tyre wear;
## chassis: -5 kg; brakes: +3% brake torque, +4 kg (bigger discs/calipers).
const AERO_DF_PER_LEVEL := 0.025
const AERO_DRAG_PER_LEVEL := 0.015
const ENGINE_TORQUE_PER_LEVEL := 0.02
const ENGINE_WEAR_PER_LEVEL := 0.01
const CHASSIS_MASS_PER_LEVEL := -5.0
const BRAKE_TORQUE_PER_LEVEL := 0.03
const BRAKE_MASS_PER_LEVEL := 4.0

const KEY_STATE := "state"
const KEY_VERSION := "version"

var path: String = DEFAULT_PATH


func _init(p_path: String = DEFAULT_PATH) -> void:
	path = p_path


## ------------------------------------------------------------- season setup


## Creates a fresh season schedule. Banked budget and upgrades from a previous
## season carry over; without one the career starts at START_BUDGET and level
## zero everywhere. catalog: Settings.TRACKS shape [{id, name, path}].
func new_season(rounds: int, difficulty: String, laps: int, catalog: Array) -> bool:
	var ids: Array[String] = []
	for entry in catalog:
		var id := str(entry.get("id", ""))
		if not id.is_empty() and not ids.has(id):
			ids.append(id)
	if ids.is_empty():
		return false
	var count := clampi(rounds, 1, 24)
	var schedule: Array[String] = []
	for i in range(count):
		schedule.append(ids[i % ids.size()])
	if not DIFFICULTIES.has(difficulty):
		difficulty = "pro"
	var prev := _state()
	var season := int(prev.get("season", 0)) + 1 if not prev.is_empty() else 1
	var budget := int(prev.get("budget", START_BUDGET)) if not prev.is_empty() else START_BUDGET
	var upgrades := (
		sanitize_upgrades(prev.get("upgrades", {}))
		if not prev.is_empty()
		else sanitize_upgrades({})
	)
	var state := {
		"season": season,
		"schedule": schedule,
		"round": 0,
		"difficulty": difficulty,
		"laps": clampi(laps, 1, 99),
		"weather": WeatherState.season_calendar("career-%d" % season, count),
		"budget": budget,
		"upgrades": upgrades,
		"results": [],
		"done": false,
		"created": Time.get_date_string_from_system(),
	}
	return _save({KEY_VERSION: VERSION, KEY_STATE: state})


## The round to race next: {index, track_id, laps, difficulty, weather} or {}
## when no active season / the season is complete.
func next_round() -> Dictionary:
	var state := _state()
	if state.is_empty() or bool(state.get("done", false)):
		return {}
	var schedule: Array = state.get("schedule", [])
	var round_index := int(state.get("round", 0))
	if round_index < 0 or round_index >= schedule.size():
		return {}
	var weather: Array = state.get("weather", [])
	var kind := WeatherState.DEFAULT_TYPE
	if round_index < weather.size():
		kind = WeatherState.sanitize(str(weather[round_index]))
	return {
		"index": round_index,
		"track_id": str(schedule[round_index]),
		"laps": int(state.get("laps", 5)),
		"difficulty": str(state.get("difficulty", "pro")),
		"weather": kind,
	}


## Records a finished career round: pays prize money for the player's finish,
## appends to results and advances the calendar. classification uses the
## RaceSession format [{position, car_index, laps, best_lap, finish_time}].
## Returns {round_index, season_done, prize, budget, rounds, upgrades} or {}.
func record_result(classification: Array) -> Dictionary:
	var state := _state()
	if state.is_empty() or bool(state.get("done", false)):
		return {}
	var schedule: Array = state.get("schedule", [])
	var round_index := int(state.get("round", 0))
	if round_index < 0 or round_index >= schedule.size() or classification.is_empty():
		return {}
	var player := _player_entry(classification)
	var position := int(player.get("position", 99))
	var prize := prize_for_position(position)
	var results: Array = state.get("results", [])
	if not results is Array:
		results = []
	(
		results
		. append(
			{
				"track": str(schedule[round_index]),
				"position": position,
				"prize": prize,
				"best_lap": float(player.get("best_lap", -1.0)),
			}
		)
	)
	var budget := int(state.get("budget", START_BUDGET)) + prize
	state["results"] = results
	state["budget"] = budget
	state["round"] = round_index + 1
	if int(state["round"]) >= schedule.size():
		state["done"] = true
	if not _save({KEY_VERSION: VERSION, KEY_STATE: state}):
		return {}
	return {
		"round_index": round_index,
		"season_done": bool(state.get("done", false)),
		"prize": prize,
		"budget": budget,
		"rounds": schedule.size(),
		"upgrades": sanitize_upgrades(state.get("upgrades", {})),
	}


## ------------------------------------------------------------- upgrades


## Buys the next level of the branch. False when the key is unknown, the
## branch is maxed or the budget does not cover the cost.
func buy_upgrade(key: String) -> bool:
	if not UPGRADE_KEYS.has(key):
		return false
	var state := _state()
	if state.is_empty():
		return false
	var upgrades := sanitize_upgrades(state.get("upgrades", {}))
	var level := int(upgrades.get(key, 0))
	var cost := upgrade_cost(level)
	if cost < 0:
		return false
	var budget := int(state.get("budget", 0))
	if budget < cost:
		return false
	state["budget"] = budget - cost
	upgrades[key] = level + 1
	state["upgrades"] = upgrades
	return _save({KEY_VERSION: VERSION, KEY_STATE: state})


## Cost of the NEXT level in the branch, or -1 when already maxed.
func upgrade_cost(level: int) -> int:
	if level < 0 or level >= MAX_UPGRADE_LEVEL:
		return -1
	return UPGRADE_COSTS[level]


## Cost to buy the next level of a branch in the current career, or -1.
func next_upgrade_cost(key: String) -> int:
	if not UPGRADE_KEYS.has(key):
		return -1
	return upgrade_cost(int(upgrades().get(key, 0)))


## Current levels {aero, engine, chassis, brakes} (0..3 each).
func upgrades() -> Dictionary:
	var state := _state()
	return sanitize_upgrades(state.get("upgrades", {}))


func budget() -> int:
	return int(_state().get("budget", 0))


func results() -> Array:
	var out: Variant = _state().get("results", [])
	return out if out is Array else []


## Player history for the schedule rows: [{track, position, prize, best_lap}].
func player_results() -> Array:
	return results()


func state() -> Dictionary:
	return _state()


func has_season() -> bool:
	return not _state().is_empty()


func is_active() -> bool:
	return not next_round().is_empty()


## Drops the career (budget, upgrades and history reset on the next start).
func abandon() -> void:
	_save({})


## ------------------------------------------------------------- static mods


## Casts any stored dict to {aero, engine, chassis, brakes} in 0..3.
static func sanitize_upgrades(raw: Variant) -> Dictionary:
	var source: Dictionary = raw if raw is Dictionary else {}
	var out := {}
	for key in UPGRADE_KEYS:
		out[key] = clampi(int(source.get(key, 0)), 0, MAX_UPGRADE_LEVEL)
	return out


static func prize_for_position(position: int) -> int:
	if position < 1:
		return 0
	var index := mini(position - 1, PRIZE_MONEY.size() - 1)
	return PRIZE_MONEY[index]


## Car multipliers from purchased upgrade levels. Zero levels = all 1.0 and
## zero mass delta. Keys: downforce, drag, torque, wear, mass_delta, brake.
static func performance_mods(raw_upgrades: Variant) -> Dictionary:
	var u := sanitize_upgrades(raw_upgrades)
	var aero := int(u["aero"])
	var engine := int(u["engine"])
	var chassis := int(u["chassis"])
	var brakes := int(u["brakes"])
	return {
		"downforce": 1.0 + float(aero) * AERO_DF_PER_LEVEL,
		"drag": 1.0 + float(aero) * AERO_DRAG_PER_LEVEL,
		"torque": 1.0 + float(engine) * ENGINE_TORQUE_PER_LEVEL,
		"wear": 1.0 + float(engine) * ENGINE_WEAR_PER_LEVEL,
		"mass_delta":
		float(chassis) * CHASSIS_MASS_PER_LEVEL + float(brakes) * BRAKE_MASS_PER_LEVEL,
		"brake": 1.0 + float(brakes) * BRAKE_TORQUE_PER_LEVEL,
	}


## Results-screen block for the HUD: career round summary + next step.
static func results_table(result: Dictionary, upgrades_snapshot: Variant = null) -> Dictionary:
	if result.is_empty():
		return {}
	var round_index := int(result.get("round_index", 0))
	var rounds := maxi(int(result.get("rounds", 1)), 1)
	var season_done := bool(result.get("season_done", false))
	var u := sanitize_upgrades(
		upgrades_snapshot if upgrades_snapshot != null else result.get("upgrades", {})
	)
	var upgrade_text := ""
	for key in UPGRADE_KEYS:
		if not upgrade_text.is_empty():
			upgrade_text += "  "
		upgrade_text += "%s %d" % [str(UPGRADE_LABELS.get(key, key)), int(u.get(key, 0))]
	return {
		"title": "CAREER",
		"sub":
		"SEASON COMPLETE" if season_done else ("AFTER ROUND %d OF %d" % [round_index + 1, rounds]),
		"table":
		[
			{
				"left": "",
				"name": "PRIZE MONEY",
				"value": "+%d CREDITS" % int(result.get("prize", 0)),
				"highlight": true,
			},
			{
				"left": "",
				"name": "BUDGET",
				"value": "%d CREDITS" % int(result.get("budget", 0)),
				"highlight": false,
			},
			{"left": "", "name": "UPGRADES", "value": upgrade_text, "highlight": false},
		],
	}


func _player_entry(classification: Array) -> Dictionary:
	for entry in classification:
		if entry is Dictionary and int((entry as Dictionary).get("car_index", -1)) == 0:
			return entry
	return {}


func _state() -> Dictionary:
	var data := _load()
	var state: Variant = data.get(KEY_STATE, {})
	return state if state is Dictionary else {}


func _load() -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if parsed is Dictionary:
		return parsed
	push_warning("career_season_store: corrupt store at %s" % path)
	return {}


## Atomic write: tmp file first, then rename over the target.
func _save(data: Dictionary) -> bool:
	var tmp := path + ".tmp"
	var file := FileAccess.open(tmp, FileAccess.WRITE)
	if file == null:
		push_error("career_season_store: cannot open %s for write" % tmp)
		return false
	file.store_string(JSON.stringify(data, "\t"))
	file.flush()
	file.close()
	var err := DirAccess.rename_absolute(
		ProjectSettings.globalize_path(tmp), ProjectSettings.globalize_path(path)
	)
	if err != OK:
		push_error("career_season_store: rename failed (%d)" % err)
		return false
	return true
