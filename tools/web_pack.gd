extends RefCounted

const Extract := preload("res://tools/extract.gd")
const MapConvert := preload("res://tools/map_convert.gd")
const Convert := preload("res://tools/mapconv/convert.gd")
const Schema := preload("res://tools/mapconv/schema_v3.gd")

static func build(inputs: Dictionary, output: String) -> String:
	var stage := "user://import-%s" % Time.get_ticks_usec()
	var error := _build(inputs, output, stage)
	_remove_stage(stage)
	return error

static func _build(inputs: Dictionary, output: String, stage: String) -> String:
	var maps := stage.path_join("maps")
	var art := stage.path_join("art")
	if DirAccess.make_dir_recursive_absolute(maps) != OK:
		return "Can't create browser storage for the game files."
	if not _write(stage.path_join("heroes.agg"), inputs["heroes.agg"]):
		return "Can't store HEROES.AGG."

	var converter := Convert.new()
	var catalog := Schema.load_catalog()
	for name: String in inputs:
		if name == "heroes.agg":
			continue
		var source := stage.path_join(name)
		if not _write(source, inputs[name]):
			return "Can't store %s." % name
		var converted := MapConvert.convert_file(source, converter, catalog)
		DirAccess.remove_absolute(source)
		if not converted["ok"]:
			return "%s: %s" % [name, converted["error"]]
		var target := maps.path_join(name.get_basename() + ".json")
		if name.get_basename() == "index" or FileAccess.file_exists(target):
			return "Multiple maps have the same name: %s." % name.get_basename()
		if not _write(target, JSON.stringify(converted["map"]).to_utf8_buffer()):
			return "Can't write the converted map %s." % name
	var result := Extract.run({"agg": stage.path_join("heroes.agg"), "out_dir": art, "sweep": false})
	if result["error"] != "":
		return result["error"]
	if result["exit_code"] != 0:
		return "The archive could not be fully converted. %s" % result["diagnosis"]

	var pack := PCKPacker.new()
	var pending := stage.path_join("game.pck")
	if pack.pck_start(pending) != OK:
		return "Can't create the game data pack."
	for path: String in result["manifest"]:
		if not _pack_art(pack, art.path_join(path), "res://assets/art/".path_join(path)):
			return "Can't package %s." % path
	for name in DirAccess.get_files_at(maps):
		if pack.add_file("res://data/maps/".path_join(name), maps.path_join(name)) != OK:
			return "Can't package %s." % name
	if pack.flush() != OK or DirAccess.rename_absolute(pending, output) != OK:
		return "Can't save the game data pack."
	return ""

static func _pack_art(pack: PCKPacker, source: String, target: String) -> bool:
	var resource: Resource
	match source.get_extension():
		"png":
			var image := Image.load_from_file(source)
			if image == null or image.is_empty():
				return false
			if source.get_file() in ["font_atlas.png", "smalfont_atlas.png"]:
				resource = image
			else:
				resource = ImageTexture.create_from_image(image)
		"wav":
			resource = AudioStreamWAV.load_from_file(source)
			if resource == null:
				return false
		_:
			return pack.add_file(target, source) == OK
	var remapped := target + ".res"
	var saved := source + ".res"
	var remap := source + ".remap"
	if ResourceSaver.save(resource, saved, ResourceSaver.FLAG_COMPRESS) != OK:
		return false
	if not _write(remap, ("[remap]\npath=\"%s\"\n" % remapped).to_utf8_buffer()):
		return false
	return pack.add_file(remapped, saved) == OK and pack.add_file(target + ".remap", remap) == OK

static func _write(path: String, bytes: PackedByteArray) -> bool:
	var file := FileAccess.open(path, FileAccess.WRITE)
	return file != null and file.store_buffer(bytes)

static func _remove_stage(path: String) -> void:
	for file in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(file))
	for dir in DirAccess.get_directories_at(path):
		_remove_stage(path.path_join(dir))
	DirAccess.remove_absolute(path)
