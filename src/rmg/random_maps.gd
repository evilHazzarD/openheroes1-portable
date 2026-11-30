class_name RandomMaps
extends RefCounted

## The player's generated maps: one scenario file each in user://random_maps,
## which a saved game names by path like any other scenario. Each keeps the
## settings it was made with ("random_map"), so the same seed and settings can
## make it again.

const DIR := "user://random_maps"
## The scenario picker's entry that opens the generator rather than a map.
const NEW_MAP_PATH := "rmg://new"

const SIZE_NAMES := {36: "Small", 54: "Medium", 72: "Large"}
const WATER_NAMES := ["No water", "Lakes", "Coast and lakes", "Sea"]
const MONSTER_NAMES := ["Weak", "Normal", "Strong"]


static func default_setup() -> Dictionary:
	return {"seed": randi_range(1, 99999), "size": 72, "players": 4,
		"template": RmgTemplate.CLASSIC, "template_text": "", "water": 1, "monsters": 1}


## The picker's "Random Map..." row.
static func new_map_entry() -> ScenarioInfo:
	var info := ScenarioInfo.new()
	info.path = NEW_MAP_PATH
	info.name = "Random Map..."
	info.description = "Make a new map: choose a template, size, players, water and monsters."
	info.size = 2
	info.map_difficulty = 1
	info.seat_count = 4
	info.available_colors = [0, 1, 2, 3]
	return info


static func is_new_map(info: ScenarioInfo) -> bool:
	return info != null and info.path == NEW_MAP_PATH


## The maps made so far, newest first.
static func list() -> Array[ScenarioInfo]:
	var out: Array[ScenarioInfo] = []
	var dir := DirAccess.open(DIR)
	if dir == null:
		return out
	var files: Array[Dictionary] = []
	for file: String in dir.get_files():
		if not file.ends_with(".json") or not file.begins_with("rmg_"):
			continue
		var path := DIR.path_join(file)
		files.append({"path": path, "mtime": FileAccess.get_modified_time(path)})
	files.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.mtime) > int(b.mtime) or (int(a.mtime) == int(b.mtime) and String(a.path) > String(b.path)))
	for f: Dictionary in files:
		var d := JsonFile.read_dict(String(f.path), false)
		if d.is_empty() or int(d.get("version", 0)) != 3:
			continue
		var info := ScenarioInfo.from_header(String(f.path), d, -1)
		if info.is_valid():
			out.append(info)
	return out


static func describe(setup: Dictionary) -> String:
	var tname := String(setup.get("template", RmgTemplate.CLASSIC))
	return "Random map (%s), seed %d: %d players, %s, %s, %s monsters." % [
		tname, int(setup.seed), int(setup.players),
		String(SIZE_NAMES.get(int(setup.size), "%dx%d" % [int(setup.size), int(setup.size)])).to_lower(),
		String(WATER_NAMES[clampi(int(setup.water), 0, WATER_NAMES.size() - 1)]).to_lower(),
		String(MONSTER_NAMES[clampi(int(setup.monsters), 0, 2)]).to_lower()]


static func title(setup: Dictionary) -> String:
	var tname := String(setup.get("template", RmgTemplate.CLASSIC))
	return "%s %d" % [tname.left(14), int(setup.seed)]


static func path_for(setup: Dictionary) -> String:
	var tname := String(setup.get("template", RmgTemplate.CLASSIC)).to_lower().replace(" ", "_")
	return DIR.path_join("rmg_%s_%d_%d_%dp.json" % [tname, int(setup.seed), int(setup.size),
		int(setup.players)])


## Makes the map and writes it. Returns {ok, error, path, info, log}.
static func create(setup: Dictionary) -> Dictionary:
	var result := RmgGenerator.generate(setup)
	if not result.ok:
		return {"ok": false, "error": String(result.error), "path": "", "info": null, "log": result.log}
	var map: Dictionary = result.map
	map.name = title(setup)
	map.description = describe(setup)
	DirAccess.make_dir_recursive_absolute(DIR)
	var path := path_for(setup)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "error": "Cannot write %s." % path, "path": "", "info": null, "log": result.log}
	f.store_string(JSON.stringify(map))
	f.close()
	var info := ScenarioInfo.from_header(path, map, -1)
	return {"ok": true, "error": "", "path": path, "info": info, "log": result.log}


static func remove(path: String) -> bool:
	if not path.begins_with(DIR + "/"):
		return false
	return DirAccess.remove_absolute(path) == OK
