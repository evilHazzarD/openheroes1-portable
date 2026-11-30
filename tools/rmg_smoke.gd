extends SceneTree

## Random map generator smoke test: makes maps over templates, sizes, player
## counts and seeds, loads each one back through MapLoaderJson and prints what
## failed.
##
##   godot --headless --path . --script tools/rmg_smoke.gd
##   godot --headless --path . --script tools/rmg_smoke.gd -- --template=Duel --seeds=5
##   godot --headless --path . --script tools/rmg_smoke.gd -- --out=/tmp/rmg   (keep the maps)
##   flags: --size=36|54|72  --water=0..3  --verbose (the retries' reasons)
##   (without --water the seeds take turns over all four water settings)
##
## Needs converted scenarios in data/maps (the generator takes its scenery
## from them).

func _initialize() -> void:
	var only := ""
	var seeds := 3
	var out_dir := ""
	var sizes: Array = RmgGenerator.SIZES
	var verbose := false
	var water := -1
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--template="):
			only = arg.substr(11)
		elif arg.begins_with("--seeds="):
			seeds = maxi(1, arg.substr(8).to_int())
		elif arg.begins_with("--out="):
			out_dir = arg.substr(6)
		elif arg == "--verbose":
			verbose = true
		elif arg.begins_with("--water="):
			water = clampi(arg.substr(8).to_int(), 0, RandomMaps.WATER_NAMES.size() - 1)
		elif arg.begins_with("--size="):
			sizes = [arg.substr(7).to_int()]
	var stamps := RmgStamps.load_or_build()
	print("scenery from %d maps" % stamps.source_maps)
	var templates := RmgTemplate.available()
	var made := 0
	var failed := 0
	var t0 := Time.get_ticks_msec()
	for t: Dictionary in templates:
		if only != "" and String(t.name) != only:
			continue
		for size: int in sizes:
			for players in range(int(t.min_players), int(t.max_players) + 1):
				for s in seeds:
					var setup := {"seed": 1000 + s * 37 + players, "size": size, "players": players,
						"template": t.name, "template_text": t.text, "water": water if water >= 0 else (s + players) % RandomMaps.WATER_NAMES.size(), "monsters": 1}
					var started := Time.get_ticks_msec()
					var r := RmgGenerator.generate(setup, stamps)
					var ms := Time.get_ticks_msec() - started
					if verbose:
						for l: String in r.log:
							if l.begins_with("attempt") or l.contains("left open") or l.contains("unreachable"):
								print("   ", l)
					if not r.ok:
						failed += 1
						print("FAIL %s %d %dp seed %d: %s" % [t.name, size, players, setup.seed, r.error])
						continue
					var path := (out_dir if out_dir != "" else "user://rmg_smoke").path_join(
						"rmg_%s_%d_%dp_%d.json" % [String(t.name).replace(" ", "_"), size, players, setup.seed])
					DirAccess.make_dir_recursive_absolute(path.get_base_dir())
					var map: Dictionary = r.map
					map.name = RandomMaps.title(setup)
					map.description = RandomMaps.describe(setup)
					var f := FileAccess.open(path, FileAccess.WRITE)
					f.store_string(JSON.stringify(map))
					f.close()
					var loaded := MapLoaderJson.load_map(path)
					if loaded == null:
						failed += 1
						print("LOAD FAIL %s" % path)
						continue
					if out_dir == "":
						DirAccess.remove_absolute(path)
					made += 1
					print("ok %s %d %dp seed %d: %d objects, %d attempts, %d ms" % [t.name, size, players,
						setup.seed, (map.objects as Array).size(), r.attempts, ms])
	print("made %d, failed %d in %d s" % [made, failed, (Time.get_ticks_msec() - t0) / 1000])
	quit(1 if failed > 0 else 0)
