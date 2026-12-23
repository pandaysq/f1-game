class_name SetupStore
extends RefCounted
## Per-track garage setups (0.17.0): user://setups.json maps track id to a
## CarSetup dictionary. Missing or corrupt entries fall back to defaults, so a
## race never starts without a legal setup. Instance path is injectable for
## headless checks (the real user:// file is never touched there).

const DEFAULT_PATH := "user://setups.json"
const VERSION := 1
const KEY_SETUPS := "setups"

var path: String = DEFAULT_PATH


func _init(p_path: String = DEFAULT_PATH) -> void:
	path = p_path


## Normalized setup saved for the track, or CarSetup defaults when absent.
func load_for(track_id: String) -> Dictionary:
	var setups := _load_setups()
	var raw: Variant = setups.get(track_id, {})
	return CarSetup.normalize(raw if raw is Dictionary else {})


## Normalizes and persists the setup for the track.
func save_for(track_id: String, setup: Dictionary) -> bool:
	if track_id.is_empty():
		return false
	var setups := _load_setups()
	setups[track_id] = CarSetup.normalize(setup)
	return _save({KEY_SETUPS: setups, "version": VERSION})


## Drops the saved setup for the track (next load returns defaults).
func clear_for(track_id: String) -> bool:
	var setups := _load_setups()
	if not setups.has(track_id):
		return true
	setups.erase(track_id)
	return _save({KEY_SETUPS: setups, "version": VERSION})


func has_for(track_id: String) -> bool:
	return _load_setups().has(track_id)


func _load_setups() -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if parsed is Dictionary and (parsed as Dictionary).get(KEY_SETUPS) is Dictionary:
		return (parsed as Dictionary)[KEY_SETUPS]
	return {}  # corrupt file: defaults


func _save(data: Dictionary) -> bool:
	var tmp := path + ".tmp"
	var file := FileAccess.open(tmp, FileAccess.WRITE)
	if file == null:
		push_warning("[setup] cannot save: %s" % error_string(FileAccess.get_open_error()))
		return false
	file.store_string(JSON.stringify(data, "\t"))
	file.flush()
	file.close()
	var err := DirAccess.rename_absolute(
		ProjectSettings.globalize_path(tmp), ProjectSettings.globalize_path(path)
	)
	if err != OK:
		push_warning("[setup] rename failed (%d)" % err)
		return false
	return true
