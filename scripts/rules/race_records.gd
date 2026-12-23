class_name RaceRecords
extends RefCounted
## Career / championship persistence after the flag (0.14.0 split out of
## main.gd to keep the scene script under the gdlint file-size budget).
## Pure static helpers: the caller passes the finished RaceSession.


## Career-lite: persist the finished race result (player only, 0.6.0).
static func record_career(track_id: String, session: RaceSession) -> void:
	for entry in session.classification:
		if int(entry.get("car_index", -1)) != 0:
			continue
		CareerStore.record_race(
			track_id,
			"race",
			int(entry.get("position", 99)),
			session.car_count,
			float(entry.get("best_lap", -1.0)),
			session.total_laps
		)
		return


## Championship: append the finished round to the season (0.8.0). Returns
## {standings, season_done, round_index} for the results screen, {} outside
## championship mode / on failure.
static func record_championship(session: RaceSession) -> Dictionary:
	var store := ChampionshipStore.new()
	var result := store.record_result(session.classification)
	if result.is_empty():
		push_warning("[championship] result not recorded (no active season?)")
		return {}
	print(
		(
			"[championship] round %d recorded, done=%s"
			% [int(result.get("round_index", 0)) + 1, str(result.get("season_done", false))]
		)
	)
	return result


## Career season (0.17.0): pay prize money, advance the calendar and return
## the results-screen block ({title, sub, table}) through CareerSeasonStore.
## Empty outside career mode / when no career round is active.
static func record_career_round(mode: String, session: RaceSession) -> Dictionary:
	if mode != "career":
		return {}
	var store := CareerSeasonStore.new()
	var result := store.record_result(session.classification)
	if result.is_empty():
		push_warning("[career] result not recorded (no active career round?)")
		return {}
	print(
		(
			"[career] round %d recorded, prize=%d, budget=%d, done=%s"
			% [
				int(result.get("round_index", 0)) + 1,
				int(result.get("prize", 0)),
				int(result.get("budget", 0)),
				str(result.get("season_done", false)),
			]
		)
	)
	return CareerSeasonStore.results_table(result)


## Fictional driver names of the current season for the results screen
## (empty outside championship / career mode - HUD falls back to YOU / AI<i>).
static func championship_names(mode: String) -> Array:
	if mode == "career":
		var career_names: Array = [CareerSeasonStore.PLAYER_NAME]
		career_names.append_array(ChampionshipStore.AI_NAMES)
		return career_names
	if mode != "championship":
		return []
	var state := ChampionshipStore.new().state()
	var names: Variant = state.get("names", [])
	return names if names is Array else []
