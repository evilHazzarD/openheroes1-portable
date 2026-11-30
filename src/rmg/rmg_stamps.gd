class_name RmgStamps
extends RefCounted

## What the random map generator draws its scenery with, learned from the
## scenarios converted from the player's own copy of the game (data/maps): no
## art or map of the original is carried in the project, as ReHoMM4's
## generator reads its obstacles from the player's game files.
##
## HOMM1 paints every map cell with its own 32x32 sprites, so a mountain or a
## clump of trees is a small group of neighbouring cells. A stamp is one such
## group lifted off a converted map: its render parts and blocked cells, on
## cells whose terrain, and every neighbour's, is one terrain (so no shore or
## terrain edge is baked into it). The generator then puts stamps down on its
## own maps wherever that terrain is.
##
##   obstacles[terrain]: stamps with blocked cells (mountains, trees, rocks)
##   decals[terrain]:    stamps without (flowers, cracks, small hills)
##   dwellings:          single-cell dwelling buildings, by creature and terrain
##   tiles[terrain]:     every kind of cell the scenarios have (its scenery
##                       parts and whether it blocks), and which kinds stand
##                       next to which, left-right and top-bottom. HOMM1's
##                       mountains and forests are tile sets whose edge pieces
##                       meet only certain others: the generator puts down only
##                       neighbours the scenarios have, so no seam shows.
##
## The result is cached in user:// until the scenario files change.

const MAP_DIR := "res://data/maps"
const CACHE_PATH := "user://random_maps/stamps.json"
const CACHE_VERSION := 32

## Sprite groups that are scenery. rsrc32 is left out: on a native map it holds
## the mines', the lighthouse's and the Dragon City's own pieces.
const SCENERY_DIRS := ["tree32", "mtn32", "obj32-00", "obj32-01", "obj32-02",
	"obj32-03", "obj32-04", "obj32-05", "obj32-06", "obj32-07"]
## Half the scenery in the scenarios stands in masses of over 30 cells (the
## ranges and forests that wall areas off): those are taken whole too.
const MAX_CELLS := 120
const MAX_W := 14
const MAX_H := 12

static var _shared: RmgStamps = null

## terrain char -> Array[Dictionary stamp]
var obstacles: Dictionary = {}
var decals: Dictionary = {}
## Each: {unit, title, terrain, parts}
var dwellings: Array = []
## terrain char -> {"kinds": [{"parts": [...], "b": 0|1|2, "n": count}],
##                  "r": [[kind right of it, ...] per kind], "d": [... below],
##                  "rn", "dn": how often each of those pairs is seen}
var tiles: Dictionary = {}
## The ground tile each terrain takes for each set of differing neighbours
## (bit i: the neighbour toward N, NE, E, SE, S, SW, W, NW is another
## terrain), with ":w" when one of them is water: terrain char ->
## {"mask[:w]": {"offset|flipH|flipV": count}}. The offset is from the
## terrain's first tile.
var ground: Dictionary = {}
var source_maps: int = 0

# Built from `tiles` on first use: terrain -> {key: kind}, and the reverse
# neighbour sets (terrain -> Array of {kind: true}) for left and up.
var _index: Dictionary = {}
var _right: Dictionary = {}
var _down: Dictionary = {}
var _left: Dictionary = {}
var _up: Dictionary = {}
# While harvesting: terrain -> {"index": {key: i}, "kinds": [], "r": [{}], "d": [{}]}
var _acc: Dictionary = {}
# While harvesting: the masses too big (or cut off by an object, or on two
# terrains) to take whole
var _big: Array = []


static func shared() -> RmgStamps:
	if _shared == null:
		_shared = load_or_build()
	return _shared


static func clear_shared() -> void:
	_shared = null


## The scenario files a cache is valid for: name and length of each.
static func _signature(map_dir: String) -> String:
	var dir := DirAccess.open(map_dir)
	if dir == null:
		return ""
	var names := dir.get_files()
	names.sort()
	var parts := PackedStringArray()
	for file: String in names:
		if not _is_source(file):
			continue
		var f := FileAccess.open(map_dir.path_join(file), FileAccess.READ)
		if f == null:
			continue
		parts.append("%s:%d" % [file, f.get_length()])
		f.close()
	return "|".join(parts)


static func _is_source(file: String) -> bool:
	return file.ends_with(".json") and file != ScenarioCatalog.INDEX_FILE \
		and not ScenarioCatalog.PROJECT_SCENARIOS.has(file)


static func load_or_build(map_dir: String = MAP_DIR) -> RmgStamps:
	var sig := _signature(map_dir)
	var cached := JsonFile.read_dict(CACHE_PATH, false)
	if int(cached.get("version", 0)) == CACHE_VERSION and String(cached.get("signature", "")) == sig:
		var s := RmgStamps.new()
		s.obstacles = cached.get("obstacles", {})
		s.decals = cached.get("decals", {})
		s.dwellings = cached.get("dwellings", [])
		s.tiles = cached.get("tiles", {})
		s.ground = cached.get("ground", {})
		s.source_maps = int(cached.get("source_maps", 0))
		s._finished_edges()
		return s
	var built := build(map_dir)
	DirAccess.make_dir_recursive_absolute(CACHE_PATH.get_base_dir())
	var f := FileAccess.open(CACHE_PATH, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify({"version": CACHE_VERSION, "signature": sig,
			"source_maps": built.source_maps, "obstacles": built.obstacles,
			"decals": built.decals, "dwellings": built.dwellings, "tiles": built.tiles,
			"ground": built.ground}))
		f.close()
	built._finished_edges()
	return built


## The scenarios' pieces stand next to one another nearly only as they stood
## there (each mountain beside its own other pieces), and no two masses touch
## there. So two pieces may also stand side by side where each is finished on
## the sides that meet: where a scenario has bare ground beside it on that
## side. Masses then pack into ranges, each still whole, none cut off.
func _finished_edges() -> void:
	for t: String in tiles:
		var data: Dictionary = tiles[t]
		var kinds: Array = data.kinds
		var empty := -1
		for i in kinds.size():
			if (kinds[i].parts as Array).is_empty() and int(kinds[i].b) == 0:
				empty = i
				break
		if empty < 0:
			continue
		var right: Array = data.r
		var down: Array = data.d
		var right_done: Array[int] = []   # bare ground may lie right of it
		var left_done: Array[int] = []
		var down_done: Array[int] = []
		var up_done: Array[int] = []
		for i in kinds.size():
			if (right[i] as Array).has(empty) or (right[i] as Array).has(float(empty)):
				right_done.append(i)
			if (down[i] as Array).has(empty) or (down[i] as Array).has(float(empty)):
				down_done.append(i)
		for j: Variant in right[empty]:
			left_done.append(int(j))
		for j: Variant in down[empty]:
			up_done.append(int(j))
		for i: int in right_done:
			var have := {}
			for j: Variant in right[i]:
				have[int(j)] = true
			for j: int in left_done:
				if not have.has(j):
					(right[i] as Array).append(j)
		for i: int in down_done:
			var have := {}
			for j: Variant in down[i]:
				have[int(j)] = true
			for j: int in up_done:
				if not have.has(j):
					(down[i] as Array).append(j)


static func build(map_dir: String = MAP_DIR) -> RmgStamps:
	var s := RmgStamps.new()
	var dir := DirAccess.open(map_dir)
	if dir == null:
		return s
	var names := dir.get_files()
	names.sort()
	var seen := {}
	for file: String in names:
		if not _is_source(file):
			continue
		var d := JsonFile.read_dict(map_dir.path_join(file), false)
		if d.is_empty() or int(d.get("version", 0)) != 3:
			continue
		if (d.get("render_parts", []) as Array).is_empty():
			continue
		s._harvest(d, seen)
		s.source_maps += 1
	for t: String in s._acc:
		var a: Dictionary = s._acc[t]
		var r: Array = []
		var dn: Array = []
		var rn: Array = []
		var dnn: Array = []
		for i in (a.kinds as Array).size():
			r.append((a.r[i] as Dictionary).keys())
			dn.append((a.d[i] as Dictionary).keys())
			rn.append((a.r[i] as Dictionary).values())
			dnn.append((a.d[i] as Dictionary).values())
		s.tiles[t] = {"kinds": a.kinds, "r": r, "d": dn, "rn": rn, "dn": dnn}
	s._cut_big(seen)
	s._acc = {}
	s._big = []
	return s


# --- cell kinds ------------------------------------------------------------------

## A cell's kind, as a key: its terrain, its scenery parts (sorted) and how it
## blocks (0 open, 1 blocked, 2 blocked and tall).
static func kind_key(t: String, parts: Array, b: int) -> String:
	var names := PackedStringArray()
	for p: Dictionary in parts:
		var art := String(p.art) if p.has("art") else "~" + String((p.get("frames", [""]) as Array)[0])
		names.append("%s:%d:%s" % [String(p.phase), int(p.get("order", 0)), art])
	names.sort()
	return "%s|%s|%d" % [t, ";".join(names), b]


func _ensure(t: String) -> bool:
	if _index.has(t):
		return true
	if not tiles.has(t):
		return false
	var data: Dictionary = tiles[t]
	var kinds: Array = data.kinds
	var index := {}
	var right: Array = []
	var down: Array = []
	var left: Array = []
	var up: Array = []
	for i in kinds.size():
		index[kind_key(t, kinds[i].parts, int(kinds[i].b))] = i
		right.append({})
		down.append({})
		left.append({})
		up.append({})
	for i in kinds.size():
		for j: Variant in data.r[i]:
			right[i][int(j)] = true
			left[int(j)][i] = true
		for j: Variant in data.d[i]:
			down[i][int(j)] = true
			up[int(j)][i] = true
	_index[t] = index
	_right[t] = right
	_down[t] = down
	_left[t] = left
	_up[t] = up
	return true


## The kind of a cell with these parts, -1 if the scenarios have none such.
func kind_of(t: String, parts: Array, b: int) -> int:
	if not _ensure(t):
		return -1
	return int((_index[t] as Dictionary).get(kind_key(t, parts, b), -1))


func kind_parts(t: String, k: int) -> Array:
	return tiles[t].kinds[k].parts


func kind_block(t: String, k: int) -> int:
	return int(tiles[t].kinds[k].b)


func kind_count(t: String, k: int) -> int:
	return int(tiles[t].kinds[k].n)


## Whether kind a stands left of kind b (horizontal) or above it somewhere in
## the scenarios.
func pair_ok(t: String, a: int, b: int, horizontal: bool) -> bool:
	if not _ensure(t):
		return false
	return ((_right[t] if horizontal else _down[t]) as Array)[a].has(b)


## The kinds a cell may take between these neighbours (each a kind, or -1
## for one that sets no condition).
func fits_between(t: String, left: int, right: int, up: int, down: int) -> Array[int]:
	var out: Array[int] = []
	if not _ensure(t):
		return out
	var sets: Array = []
	if left >= 0:
		sets.append((_right[t] as Array)[left])
	if right >= 0:
		sets.append((_left[t] as Array)[right])
	if up >= 0:
		sets.append((_down[t] as Array)[up])
	if down >= 0:
		sets.append((_up[t] as Array)[down])
	if sets.is_empty():
		return out
	var smallest: Dictionary = sets[0]
	for st: Dictionary in sets:
		if st.size() < smallest.size():
			smallest = st
	for k: int in smallest:
		var ok := true
		for st: Dictionary in sets:
			if not st.has(k):
				ok = false
				break
		if ok:
			out.append(k)
	return out


## The number of obstacle stamps for a terrain char.
func obstacle_count(t: String) -> int:
	return (obstacles.get(t, []) as Array).size()


func _harvest(d: Dictionary, seen: Dictionary) -> void:
	var rows: Array = d.get("terrain", [])
	var h := rows.size()
	if h == 0:
		return
	var w := String(rows[0]).length()
	var terrain := func(x: int, y: int) -> String:
		return String(rows[y])[x]

	_learn_ground(rows, w, h, d.get("tile_overrides", {}))

	var parts_at := {}     # Vector2i -> Array of scenery parts
	var tainted := {}      # cells that belong to, or touch, an object
	var obj_cells := {}    # cells that belong to an object
	var real_obj := {}     # (of those, a map object's own: not a river or road)
	for p: Dictionary in d.get("render_parts", []):
		var t := Vector2i(int(p.tile[0]), int(p.tile[1]))
		if p.has("object_id"):
			_taint(tainted, t, w, h)
			obj_cells[t] = true
			continue
		var art := String(p.get("art", "")) if p.has("art") else String((p.get("frames", [""]) as Array)[0])
		var group := art.get_slice("/", 0)
		if not SCENERY_DIRS.has(group):
			_taint(tainted, t, w, h)
			obj_cells[t] = true
			continue
		if not parts_at.has(t):
			parts_at[t] = []
		(parts_at[t] as Array).append(p)
	var objects: Array = d.get("objects", [])
	for o: Dictionary in objects:
		var ot: Array = o.get("tile", [])
		if ot.size() == 2:
			_taint(tainted, Vector2i(int(ot[0]), int(ot[1])), w, h)
			obj_cells[Vector2i(int(ot[0]), int(ot[1]))] = true
			if not LOOSE_OBJECTS.has(String(o.get("type", ""))):
				real_obj[Vector2i(int(ot[0]), int(ot[1]))] = true
		for it: Variant in o.get("interaction_tiles", []):
			if it is Array and (it as Array).size() == 2:
				_taint(tainted, Vector2i(int(it[0]), int(it[1])), w, h)
				obj_cells[Vector2i(int(it[0]), int(it[1]))] = true
	var collision := {}
	for c: Dictionary in d.get("collision", []):
		collision[Vector2i(int(c.tile[0]), int(c.tile[1]))] = bool(c.get("tall", false))
	var masked := {}
	for key: String in (d.get("passability_masks", {}) as Dictionary).keys():
		var xy := key.split(",")
		masked[Vector2i(int(xy[0]), int(xy[1]))] = true

	var candidate := {}
	for t: Vector2i in parts_at:
		candidate[t] = true
	for t: Vector2i in collision:
		candidate[t] = true
	for t: Vector2i in masked:
		candidate[t] = true
	# A stamp leaves out only an object's own cells; scenery beside an object
	# is whole all the same.
	for t: Vector2i in obj_cells:
		candidate.erase(t)

	var kind := _learn_tiles(rows, w, h, parts_at, tainted, collision, masked)

	var done := {}
	for start: Vector2i in candidate:
		if done.has(start):
			continue
		var comp: Array[Vector2i] = []
		var stack: Array[Vector2i] = [start]
		done[start] = true
		var clipped := false
		while not stack.is_empty():
			var cur: Vector2i = stack.pop_back()
			comp.append(cur)
			for dy in range(-1, 2):
				for dx in range(-1, 2):
					var nb := cur + Vector2i(dx, dy)
					if candidate.has(nb) and not done.has(nb):
						done[nb] = true
						stack.append(nb)
					elif (obj_cells.has(nb) and parts_at.has(nb)) or (real_obj.has(nb) and _odd_bits(parts_at.get(cur, []))):
						# it goes on under an object (cut off there), or is
						# the object's own (a wagon camp's other wagons, a
						# graveyard's other stones)
						clipped = true
		var lo := comp[0]
		var hi := comp[0]
		for c: Vector2i in comp:
			lo = Vector2i(mini(lo.x, c.x), mini(lo.y, c.y))
			hi = Vector2i(maxi(hi.x, c.x), maxi(hi.y, c.y))
		# (one at the map's edge goes on past it: cut off square there)
		var at_edge := lo.x == 0 or lo.y == 0 or hi.x == w - 1 or hi.y == h - 1
		if clipped or at_edge or comp.size() > MAX_CELLS or hi.x - lo.x + 1 > MAX_W or hi.y - lo.y + 1 > MAX_H:
			# cut into pieces once every scenario's seams are known
			_big.append({"rows": rows, "w": w, "h": h, "comp": comp, "kind": kind,
				"parts_at": parts_at, "collision": collision, "obj_cells": real_obj})
			continue
		# One terrain under the stamp and all round it (by water, scenery is
		# drawn on shore ground: it would show as dark squares inland).
		var tchar: String = terrain.call(comp[0].x, comp[0].y)
		var uniform := true
		for c: Vector2i in comp:
			for dy in range(-1, 2):
				for dx in range(-1, 2):
					var x := c.x + dx
					var y := c.y + dy
					if x < 0 or y < 0 or x >= w or y >= h:
						continue
					if terrain.call(x, y) != tchar:
						uniform = false
		if not uniform:
			if comp.size() >= 6:
				_big.append({"rows": rows, "w": w, "h": h, "comp": comp, "kind": kind,
					"parts_at": parts_at, "collision": collision, "obj_cells": real_obj})
			continue
		var stamp_parts: Array = []
		var blocks: Array = []
		var has_standing := false
		comp.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
			return a.y < b.y or (a.y == b.y and a.x < b.x))
		for c: Vector2i in comp:
			var rel := c - lo
			for p: Dictionary in parts_at.get(c, []):
				var q := {"d": [rel.x, rel.y], "phase": String(p.phase), "order": int(p.get("order", 0))}
				if p.has("art"):
					q["art"] = p.art
				else:
					q["frames"] = p.frames
					if p.has("clock"):
						q["clock"] = p.clock
					else:
						q["fps"] = p.get("fps", 4.0)
				if String(p.phase) != "ground":
					has_standing = true
				stamp_parts.append(q)
			if collision.has(c):
				blocks.append([rel.x, rel.y, 1 if collision[c] else 0])
		if stamp_parts.is_empty():
			continue
		var stamp := {"w": hi.x - lo.x + 1, "h": hi.y - lo.y + 1, "parts": stamp_parts, "blocks": blocks}
		var cells: Array = []
		for c: Vector2i in comp:
			cells.append([c.x - lo.x, c.y - lo.y])
		stamp["cells"] = cells
		var key := tchar + JSON.stringify(stamp_parts) + JSON.stringify(blocks)
		if seen.has(key):
			continue
		seen[key] = true
		if not blocks.is_empty():
			_add(obstacles, tchar, stamp)
		elif comp.size() <= 2 and (not has_standing or comp.size() == 1):
			_add(decals, tchar, stamp)

	# Dwellings drawn on their own cell alone.
	var own := {}
	for p: Dictionary in d.get("render_parts", []):
		if p.has("object_id"):
			var id := int(p.object_id)
			if not own.has(id):
				own[id] = []
			(own[id] as Array).append(p)
	for id: int in own:
		if id < 0 or id >= objects.size():
			continue
		var o: Dictionary = objects[id]
		if String(o.get("type", "")) != "dwelling":
			continue
		var t := Vector2i(int(o.tile[0]), int(o.tile[1]))
		var parts: Array = []
		var single := true
		for p: Dictionary in own[id]:
			if Vector2i(int(p.tile[0]), int(p.tile[1])) != t or not p.has("art"):
				single = false
				break
			parts.append({"phase": String(p.phase), "art": String(p.art)})
		if not single or parts.is_empty():
			continue
		var unit := String(o.get("unit", ""))
		var key := "dwelling|" + unit + JSON.stringify(parts)
		if seen.has(key) or unit == "":
			continue
		seen[key] = true
		var fields := {}
		for k: String in o.keys():
			if not ["tile", "interaction_tiles", "entry", "type", "available"].has(k):
				fields[k] = o[k]
		dwellings.append({"unit": unit, "title": String(o.get("title", "")),
			"terrain": terrain.call(t.x, t.y), "parts": parts, "fields": fields})


const _AROUND := [Vector2i(0, -1), Vector2i(1, -1), Vector2i(1, 0), Vector2i(1, 1),
	Vector2i(0, 1), Vector2i(-1, 1), Vector2i(-1, 0), Vector2i(-1, -1)]
static var _terrains: TerrainTable = null

## Which ground tile (and flips) the scenario gives each cell, by its
## terrain and which of its neighbours are another terrain.
func _learn_ground(rows: Array, w: int, h: int, overrides: Variant) -> void:
	if not overrides is Dictionary:
		return
	if _terrains == null:
		_terrains = TerrainTable.load_table()
	for y in h:
		var row := String(rows[y])
		for x in w:
			var o: Variant = (overrides as Dictionary).get("%d,%d" % [x, y])
			if not o is Dictionary or not (o as Dictionary).has("tile"):
				continue
			var t := row[x]
			var base := _terrains.base_tile(t)
			if base < 0:
				continue
			var key := ground_key(rows, w, h, x, y)
			var tile := "%d|%d|%d" % [int(o.tile) - base, 1 if bool(o.get("flipH", false)) else 0,
				1 if bool(o.get("flipV", false)) else 0]
			if not ground.has(t):
				ground[t] = {}
			var at: Dictionary = ground[t]
			if not at.has(key):
				at[key] = {}
			at[key][tile] = int((at[key] as Dictionary).get(tile, 0)) + 1


## A cell's neighbourhood as `ground` keys it.
static func ground_key(rows: Array, w: int, h: int, x: int, y: int) -> String:
	var t := String(rows[y])[x]
	var mask := 0
	var by_water := false
	for i in 8:
		var nx: int = x + _AROUND[i].x
		var ny: int = y + _AROUND[i].y
		if nx < 0 or ny < 0 or nx >= w or ny >= h:
			continue
		var n := String(rows[ny])[nx]
		if n != t:
			mask |= 1 << i
			if n == "W":
				by_water = true
	return "%d:w" % mask if by_water else str(mask)


## Every land cell clear of objects: its kind, and its right and lower
## neighbours' kinds.
func _learn_tiles(rows: Array, w: int, h: int, parts_at: Dictionary, tainted: Dictionary,
		collision: Dictionary, masked: Dictionary) -> PackedInt32Array:
	var kind := PackedInt32Array()
	kind.resize(w * h)
	kind.fill(-1)
	for y in h:
		var row := String(rows[y])
		for x in w:
			var v := Vector2i(x, y)
			var t := row[x]
			# (a cell with a passability mask is walkable from some sides: the
			# foot of a range, the trunks along a forest's edge. It is learnt as
			# open ground with its scenery, walkable from every side here.)
			if t == "W" or tainted.has(v):
				continue
			if not _acc.has(t):
				_acc[t] = {"index": {}, "kinds": [], "r": [], "d": []}
			var a: Dictionary = _acc[t]
			var parts: Array = []
			for p: Dictionary in parts_at.get(v, []):
				var q := {"phase": String(p.phase), "order": int(p.get("order", 0))}
				if p.has("art"):
					q["art"] = p.art
				else:
					q["frames"] = p.frames
					if p.has("clock"):
						q["clock"] = p.clock
					else:
						q["fps"] = p.get("fps", 4.0)
				parts.append(q)
			var b := 0
			if collision.has(v):
				b = 2 if collision[v] else 1
			var key := kind_key(t, parts, b)
			var k := int((a.index as Dictionary).get(key, -1))
			if k < 0:
				k = (a.kinds as Array).size()
				a.index[key] = k
				(a.kinds as Array).append({"parts": parts, "b": b, "n": 0})
				(a.r as Array).append({})
				(a.d as Array).append({})
			a.kinds[k].n = int(a.kinds[k].n) + 1
			kind[y * w + x] = k
	for y in h:
		var row := String(rows[y])
		for x in w:
			var k := kind[y * w + x]
			if k < 0:
				continue
			var t := row[x]
			var a: Dictionary = _acc[t]
			if x + 1 < w and kind[y * w + x + 1] >= 0 and row[x + 1] == t:
				a.r[k][kind[y * w + x + 1]] = int(a.r[k].get(kind[y * w + x + 1], 0)) + 1
			if y + 1 < h and kind[(y + 1) * w + x] >= 0 and String(rows[y + 1])[x] == t:
				a.d[k][kind[(y + 1) * w + x]] = int(a.d[k].get(kind[(y + 1) * w + x], 0)) + 1
	return kind


## Objects that are one piece set down anywhere: what stands beside them is
## not theirs.
const LOOSE_OBJECTS := ["stack", "resource", "chest", "artifact", "campfire", "lamp", "event"]

## Scenery other than mountains and trees (a wagon, a gravestone): beside an
## object, likely that object's own other pieces.
static func _odd_bits(parts: Array) -> bool:
	for p: Dictionary in parts:
		var art := String(p.get("art", (p.get("frames", [""]) as Array)[0]))
		if not art.begins_with("tree32/") and not art.begins_with("mtn32/"):
			return true
	return false


static func _taint(tainted: Dictionary, t: Vector2i, w: int, h: int) -> void:
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var x := t.x + dx
			var y := t.y + dy
			if x >= 0 and y >= 0 and x < w and y < h:
				tainted[Vector2i(x, y)] = true


## The big masses cut into pieces of a few to forty cells, each cut only
## along a line where every piece on its side is one the scenarios also show
## with bare ground beyond it (finished there): so each piece is a whole hill
## or grove of its own. Many more of them than of the masses small enough
## to take whole.
const PIECE_MIN := 4
const PIECE_MAX := 100
const PIECE_W := 14

func _cut_big(seen: Dictionary) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 1
	var fin := {}   # terrain -> [right, left, down, up] finished kinds
	for t: String in _acc:
		var a: Dictionary = _acc[t]
		var empty := int((a.index as Dictionary).get(kind_key(t, [], 0), -1))
		if empty < 0:
			continue
		var sides := [{}, {}, {}, {}]
		for i in (a.kinds as Array).size():
			if (a.r[i] as Dictionary).has(empty):
				sides[0][i] = true
			if (a.d[i] as Dictionary).has(empty):
				sides[2][i] = true
		for j: int in (a.r[empty] as Dictionary):
			sides[1][j] = true
		for j: int in (a.d[empty] as Dictionary):
			sides[3][j] = true
		fin[t] = sides
	var dirs := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
	var made := 0
	for big: Dictionary in _big:
		var rows: Array = big.rows
		var w: int = big.w
		var h: int = big.h
		var kind: PackedInt32Array = big.kind
		var obj_cells: Dictionary = big.obj_cells
		var parts_at: Dictionary = big.parts_at
		var in_comp := {}
		for c: Vector2i in big.comp:
			in_comp[c] = true
		var used := {}
		var seeds: Array = (big.comp as Array).duplicate()
		for i in range(seeds.size() - 1, 0, -1):
			var j := rng.randi_range(0, i)
			var tmp: Variant = seeds[i]
			seeds[i] = seeds[j]
			seeds[j] = tmp
		for seed_cell: Vector2i in seeds:
			var t := String(rows[seed_cell.y])[seed_cell.x]
			if not fin.has(t):
				continue
			var sides: Array = fin[t]
			# the least piece round it that is finished wherever it is cut,
			# then grown by a neighbour (and closed again) a few times
			var piece := _closure({seed_cell: true}, in_comp, obj_cells, parts_at, kind, rows, w, t, sides, dirs)
			for grow in 4:
				if piece.is_empty():
					break
				if piece.size() >= PIECE_MIN:
					var cells: Array[Vector2i] = []
					for c: Vector2i in piece:
						cells.append(c)
					var key0 := ",".join(cells.map(func(v: Vector2i) -> String: return "%d:%d" % [v.x, v.y]))
					if not used.has(key0):
						used[key0] = true
						if _uniform_round(cells, rows, w, h, t) and _mass_share(cells, parts_at) >= 0.6:
							var st := _stamp_of(cells, parts_at, big.collision)
							if not st.is_empty() and not (st.blocks as Array).is_empty():
								var key := t + JSON.stringify(st.parts) + JSON.stringify(st.blocks)
								if not seen.has(key):
									seen[key] = true
									_add(obstacles, t, st)
									made += 1
				var rim: Array[Vector2i] = []
				for c: Vector2i in piece:
					for d: Vector2i in dirs:
						var nb: Vector2i = c + d
						if in_comp.has(nb) and not piece.has(nb):
							rim.append(nb)
				if rim.is_empty():
					break
				var more := piece.duplicate()
				more[rim[rng.randi_range(0, rim.size() - 1)]] = true
				piece = _closure(more, in_comp, obj_cells, parts_at, kind, rows, w, t, sides, dirs)
	print_verbose("random maps: %d pieces cut from %d big masses" % [made, _big.size()])


## The least set of the mass's cells holding `start` that is finished on
## every side where it meets the rest of the mass: a cell not finished
## toward a neighbour takes that neighbour in. Empty when that runs past
## PIECE_MAX cells or PIECE_W across, onto another terrain or under an object.
func _closure(start: Dictionary, in_comp: Dictionary, obj_cells: Dictionary, parts_at: Dictionary,
		kind: PackedInt32Array, rows: Array, w: int, t: String, sides: Array, dirs: Array) -> Dictionary:
	var piece := start.duplicate()
	var queue: Array = piece.keys()
	var lo: Vector2i = queue[0]
	var hi: Vector2i = queue[0]
	for c: Vector2i in queue:
		lo = Vector2i(mini(lo.x, c.x), mini(lo.y, c.y))
		hi = Vector2i(maxi(hi.x, c.x), maxi(hi.y, c.y))
	while not queue.is_empty():
		var c: Vector2i = queue.pop_back()
		var k := kind[c.y * w + c.x]
		for di in 4:
			var nb: Vector2i = c + dirs[di]
			if piece.has(nb):
				continue
			if obj_cells.has(nb) or nb.x < 0 or nb.y < 0 \
					or nb.x >= w or nb.y >= rows.size():
				if k < 0 or not (sides[di] as Dictionary).has(k):
					return {}  # it goes on under an object, or past the map's edge
				continue
			if not in_comp.has(nb):
				continue
			if k >= 0 and (sides[di] as Dictionary).has(k):
				continue
			if String(rows[nb.y])[nb.x] != t:
				return {}
			piece[nb] = true
			queue.append(nb)
			lo = Vector2i(mini(lo.x, nb.x), mini(lo.y, nb.y))
			hi = Vector2i(maxi(hi.x, nb.x), maxi(hi.y, nb.y))
			if piece.size() > PIECE_MAX or hi.x - lo.x >= PIECE_W or hi.y - lo.y >= PIECE_W:
				return {}
	return piece


## The share of the cells with a mountain or tree on them.
static func _mass_share(cells: Array[Vector2i], parts_at: Dictionary) -> float:
	var n := 0
	for c: Vector2i in cells:
		for p: Dictionary in parts_at.get(c, []):
			var art := String(p.get("art", ""))
			if art.begins_with("mtn32/") or art.begins_with("tree32/"):
				n += 1
				break
	return float(n) / cells.size()


## One terrain under the cells and all round them.
static func _uniform_round(cells: Array[Vector2i], rows: Array, w: int, h: int, t: String) -> bool:
	for c: Vector2i in cells:
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var x := c.x + dx
				var y := c.y + dy
				if x >= 0 and y >= 0 and x < w and y < h and String(rows[y])[x] != t:
					return false
	return true


## A stamp of these cells, as _harvest makes them.
func _stamp_of(comp: Array[Vector2i], parts_at: Dictionary, collision: Dictionary) -> Dictionary:
	var lo := comp[0]
	var hi := comp[0]
	for c: Vector2i in comp:
		lo = Vector2i(mini(lo.x, c.x), mini(lo.y, c.y))
		hi = Vector2i(maxi(hi.x, c.x), maxi(hi.y, c.y))
	var sorted := comp.duplicate()
	sorted.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		return a.y < b.y or (a.y == b.y and a.x < b.x))
	var stamp_parts: Array = []
	var blocks: Array = []
	var cells: Array = []
	for c: Vector2i in sorted:
		var rel := c - lo
		cells.append([rel.x, rel.y])
		for p: Dictionary in parts_at.get(c, []):
			var q := {"d": [rel.x, rel.y], "phase": String(p.phase), "order": int(p.get("order", 0))}
			if p.has("art"):
				q["art"] = p.art
			else:
				q["frames"] = p.frames
				if p.has("clock"):
					q["clock"] = p.clock
				else:
					q["fps"] = p.get("fps", 4.0)
			stamp_parts.append(q)
		if collision.has(c):
			blocks.append([rel.x, rel.y, 1 if collision[c] else 0])
	if stamp_parts.is_empty():
		return {}
	return {"w": hi.x - lo.x + 1, "h": hi.y - lo.y + 1, "parts": stamp_parts, "blocks": blocks, "cells": cells}


static func _add(into: Dictionary, t: String, stamp: Dictionary) -> void:
	if not into.has(t):
		into[t] = []
	(into[t] as Array).append(stamp)
