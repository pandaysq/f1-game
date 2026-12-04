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


## Fictional driver names of the current season for the results screen
## (empty outside championship mode - HUD falls back to YOU / AI<i>).
static func championship_names(mode: String) -> Array:
	if mode != "championship":
		return []
	var state := ChampionshipStore.new().state()
	var names: Variant = state.get("names", [])
	return names if names is Array else []
