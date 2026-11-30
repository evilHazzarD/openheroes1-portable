class_name RmgGenerator
extends RefCounted

## HOMM1 random maps, after ReHoMM4's generator (h4/src/random_map/generator.cpp,
## itself a port of Tihomir Ivanov's homm4-random-map-generator), step by step:
##
##   1. zones      a power diagram round the zones' centres (a template's, laid
##                 out by its links, or the classic ring of starts), its borders
##                 warped by a few sines; a zone's stray pieces go to a neighbour
##   2. walls      every cell next to another zone or the map's edge; a coast
##   3. passages   the template's links first, then Kruskal's spanning tree over
##                 the bordering zones, and a few more; each a straight corridor
##                 through the two walls, guarded at the richer zone's side
##   4. towns      each start zone's town (its gate reaching every passage), and
##                 the neutral towns a template asks for
##   5. content    mines, dwellings, treasures, artifacts by the zone's riches
##   6. paths      A* from each zone's hub to its passages and every object; an
##                 unreachable object is left out; guards on the objects' ways
##   7. obstacles  the walls closed with scenery stamps (RmgStamps), forests and
##                 single obstacles inside, decals
##   8. checks     every town reaches the others; no start zone can be left
##                 without fighting a guard. A failed map is made again from
##                 another seed (up to ATTEMPTS times).
##
## The output is a version 3 scenario dictionary, written the way
## tools/mapconv/schema_v3.gd writes a hand-authored one, which MapLoaderJson
## loads like any other.

const ATTEMPTS := 10
const SIZES := [36, 54, 72]

enum { FREE, WALL, BLOCK, OCC, RES }

const DIR8 := [Vector2i(-1, -1), Vector2i(0, -1), Vector2i(1, -1), Vector2i(-1, 0),
	Vector2i(1, 0), Vector2i(-1, 1), Vector2i(0, 1), Vector2i(1, 1)]
const DIR4 := [Vector2i(0, -1), Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, 1)]
## Direction.MASK_BUILDING: a building is entered from its sides and below.
const BUILDING_APPROACH := [Vector2i(-1, 0), Vector2i(1, 0), Vector2i(-1, 1),
	Vector2i(0, 1), Vector2i(1, 1)]

## Terrain chars (data/terrain/terrain.json).
const LAND := ["G", "S", "T", "L", "D", "I"]
## The scenarios' mix: grass most, dirt in patches, a few other terrains as
## accents (snow, swamp, lava, desert), each in one or two large regions.
const ACCENTS := ["S", "T", "L", "D"]
const TERRAIN_WEIGHT := {"G": 5, "I": 2, "S": 2, "L": 2, "D": 2, "T": 2}
const RARE := ["mercury", "sulfur", "crystal", "gems"]
## ObjectArtData.DRAGON_CITY_PIECES, relative to the action tile.
const DRAGON_CITY_CELLS := [Vector2i(-1, -3), Vector2i(-2, -2), Vector2i(-1, -2),
	Vector2i(0, -2), Vector2i(-2, -1), Vector2i(-1, -1), Vector2i(0, -1),
	Vector2i(-2, 0), Vector2i(-1, 0), Vector2i(0, 0)]
## Random stack classes (NeutralStack.CREATURES_BY_LEVEL): level 1..5.
const STACK_CLASS_BASE := 194

## {seed, size, players, template, template_text, water, monsters}
var setup: Dictionary
var stamps: RmgStamps
var tpl: RmgTemplate = null
var log: Array[String] = []
var failed: String = ""

var W := 0
var H := 0
var N := 0
var rng := RandomNumberGenerator.new()
var players := 2
var water_mode := 1   # 0 none, 1 lakes, 2 coast and lakes, 3 sea
var monster_shift := 0

var zone := PackedInt32Array()
var state := PackedByteArray()
var covered := PackedByteArray()
var water := PackedByteArray()
## A cell's own terrain where it is not its zone's (a character code, 0 for
## the zone's): a neighbour's ground spilt over the wall, dirt patches.
var tover := PackedInt32Array()
var bias := PackedFloat32Array()
var path_side := PackedByteArray()

var centres: Array[Vector2] = []
var power: Array[float] = []
var start: Array[bool] = []
var tier: Array[int] = []
var ztown: Array[bool] = []
var terrain: Array[String] = []
var zone_cells: Array = []
var hubs: Array[int] = []
var items: Array = []
var links: Array[Dictionary] = []
var main_paths: Array = []
var town_gates: Array[int] = []
var guards := {}
var roamers: Array[Dictionary] = []

## Objects as written (v3 minus interaction tiles), each with "_cells" and
## "_removed" kept for the generator.
var objects: Array[Dictionary] = []
var map_players: Array = []
## Scenery parts and blocked cells from stamps: {cell: [part, ...]}, {cell: tall}
var scenery_parts: Dictionary = {}
var drawn_kind: Dictionary = {}   # cell -> the kind a cell was drawn as, piece by piece
var scenery_blocks: Dictionary = {}

var _catalog: Dictionary = {}

# A* scratch
var _gen := 0
var _seen := PackedInt32Array()
var _g := PackedFloat32Array()
var _came := PackedInt32Array()


## The whole job: retries over a fixed sequence of seeds. Returns
## {ok, error, map, log, attempts}.
static func generate(p_setup: Dictionary, p_stamps: RmgStamps = null) -> Dictionary:
	var st := p_stamps if p_stamps != null else RmgStamps.shared()
	var s := p_setup.duplicate(true)
	s.size = clampi(int(s.get("size", 72)), 24, 72)
	s.players = clampi(int(s.get("players", 2)), 2, 4)
	var result := {"ok": false, "error": "", "map": {}, "log": [], "attempts": 0}
	if st.source_maps == 0:
		result.error = "No converted scenario maps to take scenery from."
		return result
	var t: RmgTemplate = null
	var tname := String(s.get("template", RmgTemplate.CLASSIC))
	if tname != "" and tname != RmgTemplate.CLASSIC:
		var made := RmgTemplate.make(tname, String(s.get("template_text", "")), int(s.players),
			RmgTemplate.rank_of_size(int(s.size)))
		if made.template == null:
			result.error = String(made.error)
			return result
		t = made.template
	var log_lines: Array = []
	for attempt in ATTEMPTS:
		var seed := int(s.get("seed", 1)) + attempt * 7919
		var g := RmgGenerator.new()
		g.setup = s
		g.stamps = st
		g.tpl = t
		var problems := g._run(seed)
		result.attempts = attempt + 1
		for l: String in g.log:
			log_lines.append(l)
		if problems.is_empty():
			result.ok = true
			result.map = g._emit()
			result.log = log_lines
			return result
		log_lines.append("attempt %d: %s; retrying" % [attempt + 1, "; ".join(problems)])
	result.error = "No valid map in %d attempts (%s)." % [ATTEMPTS, String(log_lines.back())]
	result.log = log_lines
	return result


# --- cells ----------------------------------------------------------------

func _idx(x: int, y: int) -> int:
	return y * W + x

func _x(c: int) -> int:
	return c % W

func _y(c: int) -> int:
	return c / W

func _at(x: int, y: int) -> int:
	return y * W + x if x >= 0 and y >= 0 and x < W and y < H else -1

func _nb(c: int, d: Vector2i) -> int:
	return _at(c % W + d.x, c / W + d.y)

func _screen(c: int) -> Vector2:
	return Vector2((float(c % W) + 0.5) / W - 0.5, (float(c / W) + 0.5) / H - 0.5)

func _from_screen(p: Vector2) -> Vector2i:
	return Vector2i(clampi(int(floor((p.x + 0.5) * W)), 0, W - 1),
		clampi(int(floor((p.y + 0.5) * H)), 0, H - 1))

func _cell_dist(a: int, b: int) -> float:
	var dx := float(a % W - b % W)
	var dy := float(a / W - b / W)
	return sqrt(dx * dx + dy * dy)

func _walkable(c: int) -> bool:
	if c < 0:
		return false
	var s := state[c]
	return s == FREE or s == OCC or s == RES

func _terrain_at(c: int) -> String:
	if water[c]:
		return "W"
	if tover[c] != 0:
		return String.chr(tover[c])
	return terrain[zone[c]] if zone[c] >= 0 else "G"

func _uniform(lo: float, hi: float) -> float:
	return rng.randf_range(lo, hi)

func _below(n: int) -> int:
	return rng.randi_range(0, n - 1) if n > 1 else 0

func _shuffle(a: Array) -> void:
	for i in range(a.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var tmp: Variant = a[i]
		a[i] = a[j]
		a[j] = tmp

func _pick(a: Array) -> Variant:
	return a[_below(a.size())]

## A stable sort of `keys` by `score` (GDScript's sort_custom is not stable).
static func _order_by(score: Array) -> Array[int]:
	var order: Array[int] = []
	for i in score.size():
		order.append(i)
	order.sort_custom(func(a: int, b: int) -> bool:
		return score[a] < score[b] or (score[a] == score[b] and a < b))
	return order


# --- the run ----------------------------------------------------------------

func _run(seed: int) -> Array[String]:
	rng.seed = seed
	_catalog = JsonFile.read_dict(ObjectCatalog.DEFAULT_PATH)
	W = int(setup.size)
	H = W
	N = W * H
	players = int(setup.players)
	water_mode = clampi(int(setup.get("water", 1)), 0, 3)
	monster_shift = clampi(int(setup.get("monsters", 1)), 0, 2) - 1
	zone.resize(N)
	zone.fill(-1)
	state.resize(N)
	state.fill(FREE)
	covered.resize(N)
	covered.fill(0)
	water.resize(N)
	water.fill(0)
	tover.resize(N)
	tover.fill(0)
	bias.resize(N)
	bias.fill(0.0)
	_seen.resize(N)
	_seen.fill(0)
	_g.resize(N)
	_came.resize(N)

	for step: Callable in [_make_zones, _make_coast, _make_walls, _make_belts, _make_links, _make_sea, _make_clumps, _wfc_walls, _fill_zones,
			_make_main_paths, _make_lakes, _seed_masses, _fill_contents, _place_link_guards, _make_paths,
			_mine_scenery,
			_fill_walls, _fill_forests, _fill_interior, _fill_decals, _mend_seams, _drop_lone, _dress_bare, _drop_lone, _open_tops, _fill_bare_spots]:
		var _t0 := Time.get_ticks_usec()
		step.call()
		PROF[step.get_method()] = float(PROF.get(step.get_method(), 0.0)) + (Time.get_ticks_usec() - _t0) / 1000.0
		if failed != "":
			return [failed]
	var _t1 := Time.get_ticks_usec()
	var r := _check()
	PROF["_check"] = float(PROF.get("_check", 0.0)) + (Time.get_ticks_usec() - _t1) / 1000.0
	return r



## The share of each zone's open ground drawn as ranges and groves inside it.
const CLUMPS := 0.15
## The share of the wall cells a whole range or grove is tried at first.
const WALL_STAMPS := 1.0
static var PROF := {}
## How gladly the open cells beside a wall take bare ground, and the
## walkable pieces of a range or forest (its foot, the trunks along its edge,
## the crowns above): the scenarios ring their masses with these.
const OPEN_BARE := 1.0
const OPEN_MASS := 4.0
## How many cells out from a wall its range may spread onto open ground.
const MARGIN := 2

func _fail(why: String) -> void:
	if failed == "":
		failed = why


# --- 1. zones ---------------------------------------------------------------

func _template_zones() -> void:
	var t := tpl
	var n := t.zones.size()
	var turn := rng.randf()
	var mirror := rng.randi_range(0, 1) == 1
	var p: Array[Vector2] = []
	var fixed: Array[bool] = []
	p.resize(n)
	fixed.resize(n)
	var starts := 0
	for z: Dictionary in t.zones:
		if z.start:
			starts += 1
	var start_no := 0
	for i in n:
		var z: Dictionary = t.zones[i]
		p[i] = Vector2.ZERO
		fixed[i] = false
		if z.polar:
			var a := TAU * (float(z.turn) + turn)
			p[i] = Vector2(float(z.r) * cos(a), float(z.r) * sin(a))
			fixed[i] = true
		elif z.placed:
			var x := -float(z.x) if mirror else float(z.x)
			var y := float(z.y)
			for q in int(turn * 4):
				var nx := -y
				y = x
				x = nx
			p[i] = Vector2(x, y)
			fixed[i] = true
		elif z.start:
			var a := TAU * (turn + float(start_no) / starts)
			p[i] = Vector2(0.34 * cos(a), 0.34 * sin(a))
		if z.start:
			start_no += 1
	var placed: Array[bool] = []
	for i in n:
		placed.append(fixed[i] or bool(t.zones[i].start))
	var more := true
	while more:
		more = false
		var now := placed.duplicate()
		for i in n:
			if placed[i]:
				continue
			var sum := Vector2.ZERO
			var k := 0
			for l: Dictionary in t.links:
				var o := int(l.b) if int(l.a) == i else (int(l.a) if int(l.b) == i else -1)
				if o >= 0 and placed[o]:
					sum += p[o]
					k += 1
			if k == 0:
				continue
			p[i] = 0.7 * sum / k + Vector2(_uniform(-0.03, 0.03), _uniform(-0.03, 0.03))
			now[i] = true
			more = true
		placed = now
	for i in n:
		if not placed[i]:
			p[i] = Vector2(_uniform(-0.25, 0.25), _uniform(-0.25, 0.25))
	var spacing := 0.8 * sqrt(0.64 / n)
	var linked := {}
	for l: Dictionary in t.links:
		linked[mini(int(l.a), int(l.b)) * 64 + maxi(int(l.a), int(l.b))] = true
	var sq: Array[float] = []
	for z: Dictionary in t.zones:
		sq.append(sqrt(float(z.size)))
	const ITERATIONS := 400
	for it in ITERATIONS:
		var step := 0.03 * (1.0 - float(it) / ITERATIONS) + 0.002
		var force: Array[Vector2] = []
		force.resize(n)
		force.fill(Vector2.ZERO)
		for i in n:
			for j in n:
				if i == j:
					continue
				var dv := p[i] - p[j]
				var d := dv.length()
				if d < 1e-6:
					dv = Vector2(1e-3 * (i - j), 0)
					d = 1e-3
				var want := spacing * (sq[i] + sq[j]) / 2.0 \
					* (0.7 if linked.has(mini(i, j) * 64 + maxi(i, j)) else 1.15)
				if d < want:
					force[i] += (want - d) / d * dv
		for l: Dictionary in t.links:
			var a := int(l.a)
			var b := int(l.b)
			var dv := p[b] - p[a]
			var d := dv.length()
			var want := 0.85 * spacing * (sq[a] + sq[b]) / 2.0
			if d <= want:
				continue
			var k := (d - want) / d * 0.5
			force[a] += k * dv
			force[b] -= k * dv
		for i in n:
			if fixed[i]:
				continue
			var f := force[i].length()
			if f > 1e-9:
				var m := minf(f, step) / f
				p[i] = Vector2(clampf(p[i].x + force[i].x * m, -0.4, 0.4),
					clampf(p[i].y + force[i].y * m, -0.4, 0.4))
	power.resize(n)
	power.fill(0.0)
	var total := 0.0
	for z: Dictionary in t.zones:
		total += float(z.size)
	var all_fixed := not fixed.has(false)
	if all_fixed:
		for i in n:
			power[i] = (float(t.zones[i].size) - 1.0) * 0.64 / (PI * n)
	const GRID := 32
	for round_i in (0 if all_fixed else 25):
		var count: Array[int] = []
		count.resize(n)
		count.fill(0)
		var mass: Array[Vector2] = []
		mass.resize(n)
		mass.fill(Vector2.ZERO)
		for gy in GRID:
			for gx in GRID:
				var q := Vector2((gx + 0.5) / GRID - 0.5, (gy + 0.5) / GRID - 0.5)
				var best := 0
				var best_d := 1e18
				for i in n:
					var d := q.distance_squared_to(p[i]) - power[i]
					if d < best_d:
						best_d = d
						best = i
				count[best] += 1
				mass[best] += q
		for i in n:
			var share := float(count[i]) / (GRID * GRID)
			power[i] += 0.25 * (float(t.zones[i].size) / total - share)
			if count[i] > 0:
				p[i] = 0.8 * p[i] + 0.2 * mass[i] / count[i]
	for i in n:
		var z: Dictionary = t.zones[i]
		centres.append(p[i])
		start.append(bool(z.start))
		ztown.append(bool(z.town) and not bool(z.start))
		tier.append(0 if z.start else clampi(int(z.tier), 1, 2))


func _make_zones() -> void:
	if tpl != null:
		_template_zones()
	else:
		var a0 := _uniform(0, TAU)
		for i in players:
			var a := a0 + TAU * i / players
			centres.append(Vector2(0.34 * cos(a), 0.34 * sin(a)))
			start.append(true)
			ztown.append(false)
			tier.append(0)
			power.append(0.0)
		var neutral := maxi(1, players - 1) if W <= 36 else (players + 1 if W <= 54 else 2 * players)
		for i in neutral:
			var best := Vector2.ZERO
			var best_d := -1.0
			for k in 300:
				var q := Vector2(_uniform(-0.4, 0.4), _uniform(-0.4, 0.4))
				var d := 1e9
				for c: Vector2 in centres:
					d = minf(d, q.distance_to(c))
				if d > best_d:
					best = q
					best_d = d
			centres.append(best)
			start.append(false)
			ztown.append(rng.randf() < (0.15 if W <= 36 else (0.35 if W <= 54 else 0.5)))
			tier.append(-1)
			power.append(0.0)
	var amp := 0.035
	var f := _uniform(9, 14)
	var ph: Array[float] = [_uniform(0, TAU), _uniform(0, TAU), _uniform(0, TAU), _uniform(0, TAU)]
	for c in N:
		var s := _screen(c)
		var q := Vector2(s.x + amp * sin(f * s.y + ph[0]) + amp * 0.5 * sin(2.3 * f * (s.x + s.y) + ph[1]),
			s.y + amp * sin(f * s.x + ph[2]) + amp * 0.5 * sin(2.1 * f * (s.x - s.y) + ph[3]))
		var best := 0
		var best_d := 1e18
		for z in centres.size():
			var d := q.distance_squared_to(centres[z]) - power[z]
			if d < best_d:
				best_d = d
				best = z
		zone[c] = best
	_fix_fragments()

	# Terrains, as the scenarios mix them: grass and dirt, plus one accent on a
	# small map, two or three on a large one; only terrains the stamps can
	# close walls with. The starts take the accents first (so players differ),
	# the rest go by weight.
	var usable: Array[String] = []
	for t: String in ["G", "I"]:
		if _terrain_ok(t):
			usable.append(t)
	var accents: Array[String] = []
	for t: String in ACCENTS:
		if _terrain_ok(t):
			accents.append(t)
	_shuffle(accents)
	accents = accents.slice(0, 1 if W <= 36 else (2 if W <= 54 else 2 + _below(2)))
	usable.append_array(accents)
	if usable.is_empty():
		_fail("the converted scenarios have no scenery to build walls with")
		return
	var pool: Array = accents.duplicate()
	for t: String in ["G", "I", "G"]:
		if usable.has(t):
			pool.append(t)
	var head := pool.slice(0, mini(players, pool.size()))
	_shuffle(head)
	pool = head + pool.slice(head.size())
	var next_start := 0
	for z in centres.size():
		if start[z]:
			terrain.append(String(pool[next_start % pool.size()]))
			next_start += 1
		else:
			terrain.append(_weighted_terrain(usable))
	if tpl == null:
		var pairs := _zone_pairs()
		for z in centres.size():
			if start[z]:
				continue
			var near := false
			for key: int in pairs:
				var a := key / 64
				var b := key % 64
				if (a == z and start[b]) or (b == z and start[a]):
					near = true
			tier[z] = 1 if near else 2
		# The zone nearest the middle is the rich one every start fights for
		# (on a ring of starts all the others border one).
		var mid := -1
		for z in centres.size():
			if not start[z] and (mid < 0 or centres[z].length() < centres[mid].length()):
				mid = z
		if mid >= 0:
			tier[mid] = 2


func _terrain_ok(t: String) -> bool:
	var small := 0
	for st: Dictionary in stamps.obstacles.get(t, []):
		if (st.blocks as Array).size() <= 2:
			small += 1
	return stamps.obstacle_count(t) >= 6 and small >= 3


func _weighted_terrain(usable: Array[String]) -> String:
	var total := 0
	for t: String in usable:
		total += int(TERRAIN_WEIGHT.get(t, 1))
	var r := _below(total)
	for t: String in usable:
		r -= int(TERRAIN_WEIGHT.get(t, 1))
		if r < 0:
			return t
	return usable[0]


func _fix_fragments() -> void:
	var n := centres.size()
	for pass_i in 4:
		var changed := false
		var seen := PackedByteArray()
		seen.resize(N)
		var pieces: Array = []
		for z in n:
			pieces.append([])
		for c in N:
			if seen[c]:
				continue
			var z := zone[c]
			var piece: Array[int] = []
			var stack: Array[int] = [c]
			seen[c] = 1
			while not stack.is_empty():
				var cur: int = stack.pop_back()
				piece.append(cur)
				for d: Vector2i in DIR4:
					var nb := _nb(cur, d)
					if nb >= 0 and not seen[nb] and zone[nb] == z:
						seen[nb] = 1
						stack.append(nb)
			(pieces[z] as Array).append(piece)
		for z in n:
			var ps: Array = pieces[z]
			if ps.size() <= 1:
				continue
			var largest := 0
			for i in ps.size():
				if (ps[i] as Array).size() > (ps[largest] as Array).size():
					largest = i
			for i in ps.size():
				if i == largest:
					continue
				var votes := {}
				for cell: int in ps[i]:
					for d: Vector2i in DIR4:
						var nb := _nb(cell, d)
						if nb >= 0 and zone[nb] != z:
							votes[zone[nb]] = int(votes.get(zone[nb], 0)) + 1
				var best := -1
				for k: int in votes:
					if best < 0 or int(votes[k]) > int(votes[best]):
						best = k
				if best < 0:
					continue
				for cell: int in ps[i]:
					zone[cell] = best
				changed = true
		if not changed:
			break


## Zone pairs with at least 4 bordering cell pairs (4-neighbours, both land):
## key a * 64 + b (a < b) -> Array of [cell in a, cell in b].
func _zone_pairs() -> Dictionary:
	var pairs := {}
	for c in N:
		if water[c]:
			continue
		var za := zone[c]
		for d: Vector2i in [Vector2i(1, 0), Vector2i(0, 1)]:
			var nb := _nb(c, d)
			if nb < 0 or water[nb]:
				continue
			var zb := zone[nb]
			if zb == za:
				continue
			var key := mini(za, zb) * 64 + maxi(za, zb)
			if not pairs.has(key):
				pairs[key] = []
			(pairs[key] as Array).append([c, nb] if za < zb else [nb, c])
	for key: int in pairs.keys():
		if (pairs[key] as Array).size() < 4:
			pairs.erase(key)
	return pairs


# --- 2. coast and walls ---------------------------------------------------

## Water round the map's edge, its width warped: 1 to 3 cells, more on the
## larger maps. Never near a start zone's middle.
func _make_coast() -> void:
	if water_mode < 2:
		return
	var f := _uniform(5, 9)
	var ph: Array[float] = [_uniform(0, TAU), _uniform(0, TAU)]
	var widest := 2.0 + W / 36.0 if water_mode < 3 else (2.0 if W <= 36 else 1.0 + W / 18.0)
	for c in N:
		var x := c % W
		var y := c / W
		var e := mini(mini(x, y), mini(W - 1 - x, H - 1 - y))
		var s := _screen(c)
		var n := 0.5 + 0.25 * sin(f * (s.x + s.y) * PI + ph[0]) + 0.25 * sin(f * 1.7 * (s.x - s.y) * PI + ph[1])
		if float(e) < 1.0 + n * widest:
			water[c] = 1
			state[c] = BLOCK
	var wet := {}
	for c in N:
		if water[c]:
			wet[c] = true
	_tidy_water(wet)
	for c in N:
		if water[c] and not wet.has(c):
			water[c] = 0
			state[c] = FREE


## Walls: the cells next to another zone or the map's edge, and where a
## noise says so (on the larger maps) the cells next to those too, for the
## thick ranges and forests the scenarios wall their areas off with.
func _make_walls() -> void:
	var f := _uniform(8, 13)
	var ph := _uniform(0, TAU)
	var thick := 0.0 if W <= 36 else 0.5
	for c in N:
		if water[c]:
			continue
		var z := zone[c]
		var s := _screen(c)
		var r := 2 if 0.5 + 0.25 * (sin(f * s.x + ph) + sin(f * 1.4 * s.y - ph)) < thick else 1
		var x := c % W
		var y := c / W
		var near := false
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				var nb := _at(x + dx, y + dy)
				if nb < 0 and maxi(absi(dx), absi(dy)) == 1 \
						or nb >= 0 and not water[nb] and zone[nb] != z:
					near = true
		if near:
			state[c] = WALL
	_keep_largest_pieces()
	# Ways keep a cell off the walls where they can, so the ranges have room
	# for their foothills (the bias is a step's cost factor; ways lower it).
	for c in N:
		if state[c] != FREE or water[c]:
			continue
		for d: Vector2i in DIR8:
			var nb := _nb(c, d)
			if nb >= 0 and state[nb] == WALL:
				bias[c] = 2.5
				break


## Where zones of different terrains meet, the scenarios change terrain on
## open ground (the border tiles blend it), not under the scenery. So one of
## the two (by a draw) lays its ground over the whole wall and a cell or two
## past it; the wall's scenery stands on one terrain, the change is beside it.
## Then dirt patches, as the scenarios scatter them; then a tidy-up.
func _make_belts() -> void:
	var rank: Array[float] = []
	for z in centres.size():
		rank.append(rng.randf())
	var spill := PackedInt32Array()
	spill.resize(N)
	for c in N:
		if water[c] or zone[c] < 0 or state[c] != WALL:
			continue
		var z := zone[c]
		var t := terrain[z]
		var x := c % W
		var y := c / W
		var best_d := 99
		for dy in range(-4, 5):
			for dx in range(-4, 5):
				var nb := _at(x + dx, y + dy)
				if nb < 0 or water[nb]:
					continue
				var z2 := zone[nb]
				if z2 == z or terrain[z2] == t or rank[z2] < rank[z]:
					continue
				var d := maxi(absi(dx), absi(dy))
				if d < best_d:
					best_d = d
					spill[c] = terrain[z2].unicode_at(0)
	# ... and three or four cells of open ground past it (a noise says which),
	# room for the range's foothills on its own ground.
	var f := _uniform(10, 16)
	var ph := _uniform(0, TAU)
	for grow in 4:
		var next := spill.duplicate()
		for c in N:
			if water[c] or spill[c] != 0 or state[c] == WALL:
				continue
			if grow == 3:
				var s := _screen(c)
				if sin(f * s.x + ph) + sin(f * 1.3 * s.y - ph) < 0.3:
					continue
			for d: Vector2i in DIR8:
				var nb := _nb(c, d)
				if nb >= 0 and spill[nb] != 0 and zone[nb] == zone[c]:
					next[c] = spill[nb]
					break
		spill = next
	for c in N:
		if spill[c] != 0:
			tover[c] = spill[c]
	_dirt_patches()
	_tidy_land()


## Dirt in patches over the open ground (the scenarios have some seven a map,
## from a few cells to large tracts), more on grass.
func _dirt_patches() -> void:
	if not _terrain_ok("I"):
		return
	var dirt_code := "I".unicode_at(0)
	for z in centres.size():
		if terrain[z] == "I":
			continue
		var open: Array[int] = []
		for c in N:
			if zone[c] == z and not water[c] and tover[c] == 0:
				open.append(c)
		var per := 220.0 if terrain[z] == "G" else 450.0
		var count := int(open.size() / per + rng.randf())
		for i in count:
			var seed_cell := open[_below(open.size())]
			var want := rng.randi_range(4, 10) if rng.randf() < 0.6 else rng.randi_range(14, 40)
			var patch := {seed_cell: true}
			var frontier: Array[int] = [seed_cell]
			var guard := 0
			while patch.size() < want and not frontier.is_empty() and guard < 2000:
				guard += 1
				var cur: int = frontier[_below(frontier.size())]
				var d: Vector2i = DIR4[_below(4)]
				var nb := _nb(cur, d)
				if nb >= 0 and zone[nb] == z and not water[nb] and tover[nb] == 0 and not patch.has(nb):
					patch[nb] = true
					frontier.append(nb)
			for c: int in patch:
				tover[c] = dirt_code


## HoMM1 has border tiles for twelve shapes only (an edge, an outer corner,
## an inner corner); a tile its neighbours shape otherwise is drawn as a
## square. `mask` has a bit per differing neighbour: N=1, NE=2, E=4, SE=8,
## S=16, SW=32, W=64, NW=128 (the autotiler's order).
static func _clean_mask(mask: int) -> bool:
	if mask == 0:
		return true
	var n := mask & 1 != 0
	var ne := mask & 2 != 0
	var e := mask & 4 != 0
	var se := mask & 8 != 0
	var s := mask & 16 != 0
	var sw := mask & 32 != 0
	var w := mask & 64 != 0
	var nw := mask & 128 != 0
	var card := int(n) + int(e) + int(s) + int(w)
	if card == 0:
		return int(ne) + int(se) + int(sw) + int(nw) == 1
	if card == 1:
		if n:
			return not (se or sw)
		if s:
			return not (ne or nw)
		if e:
			return not (nw or sw)
		return not (ne or se)
	if card == 2:
		if n and e:
			return not sw
		if n and w:
			return not se
		if s and e:
			return not nw
		if s and w:
			return not ne
	return false


const MASK_DIRS := [Vector2i(0, -1), Vector2i(1, -1), Vector2i(1, 0), Vector2i(1, 1),
	Vector2i(0, 1), Vector2i(-1, 1), Vector2i(-1, 0), Vector2i(-1, -1)]

func _terrain_mask(c: int) -> int:
	var t := _terrain_at(c)
	var mask := 0
	for i in 8:
		var nb := _nb(c, MASK_DIRS[i])
		if nb >= 0 and _terrain_at(nb) != t:
			mask |= 1 << i
	return mask


## Land the border tiles cannot draw takes the terrain most of its land
## neighbours have (a notch filled, a spit cut off), until none is left; any
## still left after a few rounds turns to dirt, which has no border tiles.
func _tidy_land() -> void:
	var dirt_code := "I".unicode_at(0)
	for round_i in 12:
		var changed := false
		for c in N:
			if water[c]:
				continue
			var t := _terrain_at(c)
			if t == "I" or _clean_mask(_terrain_mask(c)):
				continue
			if round_i == 11:
				tover[c] = dirt_code
				continue
			var votes := {}
			for d: Vector2i in DIR8:
				var nb := _nb(c, d)
				if nb >= 0 and not water[nb]:
					var tn := _terrain_at(nb)
					if tn != t:
						votes[tn] = int(votes.get(tn, 0)) + 1
			var best := "I"
			var most := 0
			for k: String in votes:
				if int(votes[k]) > most:
					most = int(votes[k])
					best = k
			tover[c] = best.unicode_at(0)
			changed = true
		if not changed:
			return


## Water the shore tiles cannot draw: out of `wet` (cell -> true), until none
## is left.
func _tidy_water(wet: Dictionary) -> void:
	var changed := true
	while changed:
		changed = false
		for c: int in wet.keys():
			var mask := 0
			for i in 8:
				var nb := _nb(c, MASK_DIRS[i])
				if nb >= 0 and not wet.has(nb):
					mask |= 1 << i
			if not _clean_mask(mask):
				wet.erase(c)
				changed = true


## A narrow neck can split a zone's open area: the largest piece stays, the
## rest is walled.
func _keep_largest_pieces() -> void:
	var seen := PackedByteArray()
	seen.resize(N)
	var best := {}
	for c in N:
		if seen[c] or state[c] != FREE:
			continue
		var z := zone[c]
		var piece: Array[int] = []
		var stack: Array[int] = [c]
		seen[c] = 1
		while not stack.is_empty():
			var cur: int = stack.pop_back()
			piece.append(cur)
			for d: Vector2i in DIR8:
				var nb := _nb(cur, d)
				if nb >= 0 and not seen[nb] and zone[nb] == z and state[nb] == FREE:
					seen[nb] = 1
					stack.append(nb)
		var kept: Array = best.get(z, [])
		if piece.size() > kept.size():
			for old: int in kept:
				state[old] = WALL
			best[z] = piece
		else:
			for old: int in piece:
				state[old] = WALL


## Sea (water 3): where no passage joins two zones, the wall between them is
## sea, and so is the wall along the map's edge; it reaches a cell or two into
## the zones past it. So the lands lie apart as the scenarios' seas part
## theirs, some 40% of the map, joined by the guarded passages and by boat.
func _make_sea() -> void:
	if water_mode < 3:
		return
	var linked := {}
	for l: Dictionary in links:
		var a := int(l.zones[0])
		var b := int(l.zones[1])
		linked[mini(a, b) * 64 + maxi(a, b)] = true
	var keep := PackedByteArray()  # the passages and their approaches stay land
	keep.resize(N)
	for c in N:
		if state[c] == RES:
			for dy in range(-3, 4):
				for dx in range(-3, 4):
					var nb := _at(c % W + dx, c / W + dy)
					if nb >= 0:
						keep[nb] = 1
	var wet := {}
	for c in N:
		if water[c]:
			wet[c] = true
			continue
		if state[c] != WALL or keep[c]:
			continue
		var z := zone[c]
		var sea := false
		for dy in range(-2, 3):
			for dx in range(-2, 3):
				var nb := _at(c % W + dx, c / W + dy)
				if nb < 0:
					sea = true
				elif not water[nb] and zone[nb] != z \
						and not linked.has(mini(z, zone[nb]) * 64 + maxi(z, zone[nb])):
					sea = true
		if sea:
			wet[c] = true
	var f := _uniform(6, 10)
	var ph := _uniform(0, TAU)
	for grow in (1 if W <= 36 else (3 if W <= 54 else 4)):  # a small map's land is precious
		var add: Array[int] = []
		for c in N:
			if wet.has(c) or keep[c] or (state[c] != FREE and state[c] != WALL):
				continue
			var shore := false
			for d: Vector2i in DIR4:
				var nb := _nb(c, d)
				if nb >= 0 and wet.has(nb):
					shore = true
					break
			if not shore:
				continue
			var s := _screen(c)
			var n := 0.5 + 0.25 * (sin(f * s.x * PI + ph) + sin(f * 1.3 * s.y * PI - ph))
			if n < [0.9, 0.7, 0.5, 0.35][grow]:
				add.append(c)
		for c: int in add:
			wet[c] = true
	for round in 3:
		_tidy_water(wet)
		# specks of land left in the sea (a few wall cells) go under too
		var seen := {}
		var changed := false
		for c in N:
			if wet.has(c) or seen.has(c):
				continue
			var piece: Array[int] = [c]
			seen[c] = true
			var head := 0
			while head < piece.size():
				var cur := piece[head]
				head += 1
				for d: Vector2i in DIR4:
					var nb := _nb(cur, d)
					if nb >= 0 and not wet.has(nb) and not seen.has(nb):
						seen[nb] = true
						piece.append(nb)
			if piece.size() <= 12:
				var open := false
				for pc: int in piece:
					if state[pc] == RES:
						open = true
				if not open:
					for pc: int in piece:
						wet[pc] = true
					changed = true
		if not changed:
			break
	_tidy_water(wet)
	for c: int in wet:
		water[c] = 1
		state[c] = BLOCK
	_keep_largest_pieces()


## The sea's cells a boat can sail from the most shores: the largest body.
func _main_sea() -> PackedByteArray:
	var best := PackedByteArray()
	best.resize(N)
	var seen := PackedByteArray()
	seen.resize(N)
	var best_size := 0
	for c in N:
		if not water[c] or seen[c]:
			continue
		var body: Array[int] = [c]
		seen[c] = 1
		var head := 0
		while head < body.size():
			var cur := body[head]
			head += 1
			for d: Vector2i in DIR4:
				var nb := _nb(cur, d)
				if nb >= 0 and water[nb] and not seen[nb]:
					seen[nb] = 1
					body.append(nb)
		if body.size() > best_size:
			best_size = body.size()
			best.fill(0)
			for b: int in body:
				best[b] = 1
	return best


## A free cell of zone z as near its middle as there is one by the sea
## (within two cells of it), or -1.
func _coast_cell(z: int, sea: PackedByteArray) -> int:
	var mid := _zone_centre_cell(z)
	if mid < 0:
		return -1
	var best := -1
	var best_d := 1e18
	for c: int in zone_cells[z]:
		if state[c] != FREE or covered[c]:
			continue
		var by := false
		for dy in range(-2, 3):
			for dx in range(-2, 3):
				var nb := _at(c % W + dx, c / W + dy)
				if nb >= 0 and sea[nb]:
					by = true
		if by:
			var d := _cell_dist(c, mid)
			if d < best_d:
				best_d = d
				best = c
	return best


## A town by the sea builds ships: its shipyard launches them on the cell
## left of the one before its gate (run_setup.gd). `e` is the town's
## approach cells, the one below its gate first. Where the sea is a few cells
## off, a bay is dug to it (two cells wide, so the shore tiles draw it);
## `goals` must stay in reach of the gate. False (nothing dug) if neither.
func _launch_ok(e: Array[int], z: int, sea: PackedByteArray, goals: Array) -> bool:
	if not goals.is_empty() and not _reaches(z, e[0], goals):
		return false
	var launch := _nb(e[0], Vector2i(-1, 0))
	if launch < 0:
		return false
	if sea[launch]:
		return true
	# the town's other approach cells may go under water too (not the gate's)
	var diggable := func(c: int) -> bool:
		return c >= 0 and not water[c] and not covered[c] and c != e[0] \
			and (state[c] == FREE or state[c] == WALL or e.has(c))
	if not diggable.call(launch):
		return false
	# the shortest way to the sea, five cells at most
	var came := {launch: -1}
	var queue: Array[int] = [launch]
	var depth := {launch: 0}
	var reached := -1
	while not queue.is_empty() and reached < 0:
		var cur: int = queue.pop_front()
		for d: Vector2i in DIR4:
			var nb := _nb(cur, d)
			if nb < 0 or came.has(nb):
				continue
			if sea[nb]:
				reached = cur
				break
			if int(depth[cur]) < 5 and diggable.call(nb):
				came[nb] = cur
				depth[nb] = int(depth[cur]) + 1
				queue.append(nb)
	if reached < 0:
		return false
	var dig := {}
	var cur := reached
	while cur >= 0:
		for v: Vector2i in [Vector2i.ZERO, Vector2i(-1, 0), Vector2i(0, 1), Vector2i(-1, 1)]:
			var c := _nb(cur, v)
			if diggable.call(c) and c != e[0]:
				dig[c] = true
		cur = int(came[cur])
	if not dig.has(launch):
		return false
	# every water cell about it must keep a shape the shore tiles can draw
	var near := {}
	for c: int in dig:
		near[c] = true
		for d: Vector2i in DIR8:
			var nb := _nb(c, d)
			if nb >= 0:
				near[nb] = true
	# (and every land cell's against what differs from its own ground; dirt's
	# border is drawn by its neighbours)
	var ground := func(c: int) -> String:
		return "W" if water[c] or dig.has(c) else _terrain_at(c)
	for c: int in near:
		var own: String = ground.call(c)
		if own == "I":
			continue
		var mask := 0
		for i in 8:
			var nb := _nb(c, MASK_DIRS[i])
			if nb >= 0 and ground.call(nb) != own:
				mask |= 1 << i
		if not _clean_mask(mask):
			return false
	var was := {}
	for c: int in dig:
		was[c] = state[c]
		water[c] = 1
		state[c] = BLOCK
		sea[c] = 1
	if not goals.is_empty() and not _reaches(z, e[0], goals):
		for c: int in dig:
			water[c] = 0
			state[c] = int(was[c])
			sea[c] = 0
		return false
	for c: int in dig:
		e.erase(c)
	return true


# --- 3. passages ---------------------------------------------------------------

func _make_links() -> void:
	var pairs := _zone_pairs()
	var n := centres.size()
	var keys: Array = pairs.keys()
	var weights: Array = []
	for k: int in keys:
		var a := k / 64
		var b := k % 64
		weights.append(centres[a].distance_to(centres[b]) + (10.0 if start[a] and start[b] else 0.0))
	var order := _order_by(weights)
	var parent: Array[int] = []
	for i in n:
		parent.append(i)
	var find := func(x: int) -> int:
		while parent[x] != x:
			parent[x] = parent[parent[x]]
			x = parent[x]
		return x
	_pick_islands(pairs)
	if tpl != null:
		for tl: Dictionary in tpl.links:
			var a := mini(int(tl.a), int(tl.b))
			var b := maxi(int(tl.a), int(tl.b))
			if island[a] or island[b] or _apart(a, b):
				continue  # (joined by sea)
			var key := a * 64 + b
			var link := {}
			if not pairs.has(key) or not _make_passage(a, b, pairs[key], link):
				log.append("template link %s-%s: %s" % [tpl.zones[int(tl.a)].id, tpl.zones[int(tl.b)].id,
					"the zones do not border each other" if not pairs.has(key) else "no room for the passage"])
				continue
			link.strength = int(tl.guard)
			parent[find.call(a)] = find.call(b)
			links.append(link)
	for pass_i in 3:
		for i: int in order:
			var key: int = keys[i]
			var a := key / 64
			var b := key % 64
			var ra: int = find.call(a)
			var rb: int = find.call(b)
			if ra == rb:
				continue
			if island[a] or island[b] or _apart(a, b):
				continue  # (an island, or another start's land, is reached by sea)
			var link := {}
			if _make_passage(a, b, pairs[key], link):
				parent[ra] = rb
				link.strength = -1
				links.append(link)
		# Land that would only join through an island (or another start's
		# land): no islands then, and failing that one land.
		var cut := false
		for z in n:
			var home := land[z] if water_mode == 3 else 0
			if not island[z] and find.call(z) != find.call(home):
				cut = true
		if not cut:
			break
		if island.count(1) > 0:
			island.fill(0)
			log.append("islands given up: the land would not join without them")
		elif water_mode == 3:
			land.fill(0)
			log.append("one land: the starts' lands would not join on their own")
		else:
			break
	for i: int in order:  # and a few more (a template has the links it says)
		if tpl != null:
			break
		var key: int = keys[i]
		var a := key / 64
		var b := key % 64
		var linked := false
		for l: Dictionary in links:
			if int(l.zones[0]) == a and int(l.zones[1]) == b:
				linked = true
		if linked or (start[a] and start[b]) or island[a] or island[b] or _apart(a, b):
			continue
		if rng.randf() < 0.35:
			var link := {}
			if _make_passage(a, b, pairs[key], link):
				link.strength = -1
				links.append(link)
	for z in n:  # (islands, and the starts' lands, are reached by sea)
		if island[z] or water_mode == 3:
			parent[find.call(z)] = find.call(0)
	var root: int = find.call(0)
	for z in n:
		if find.call(z) != root:
			_fail("zone %d cannot be reached" % z)
			return


## Sea maps: each start's land is its own (a start and the zones nearest
## it, by the zones' borders), the sea between them, as the scenarios' sea
## maps have it; and of the zones away from the starts some three in five
## are islands, no passage to them, reached by boat only. A zone may be an
## island only if the rest of its land still joins its start without it.
var island := PackedByteArray()
var land := PackedInt32Array()
var _ship_gates := {}   # sea maps: the gates of the starts' towns that build ships   # sea maps: the start whose land a zone is

func _pick_islands(pairs: Dictionary) -> void:
	var n := centres.size()
	island.resize(n)
	island.fill(0)
	land.resize(n)
	land.fill(0)
	if water_mode < 3:
		return
	# (the zones that border each other: a passage may join any two of them)
	var nbrs: Array = []
	for z in n:
		nbrs.append([])
	for key: int in pairs:
		(nbrs[key / 64] as Array).append(key % 64)
		(nbrs[key % 64] as Array).append(key / 64)
	# each zone to the nearest start (breadth first from all at once)
	land.fill(-1)
	var queue: Array[int] = []
	for z in n:
		if start[z]:
			land[z] = z
			queue.append(z)
	var head := 0
	while head < queue.size():
		var z: int = queue[head]
		head += 1
		for o: int in nbrs[z]:
			if land[o] < 0:
				land[o] = land[z]
				queue.append(o)
	for z in n:
		if land[z] < 0:
			land[z] = z  # (no border with any start's land: a land of its own)
	var joined := func() -> bool:
		for z in n:
			if island[z] or start[z]:
				continue
			var seen := {z: true}
			var stack: Array[int] = [z]
			var found := false
			while not stack.is_empty() and not found:
				var cur: int = stack.pop_back()
				for o: int in nbrs[cur]:
					if land[o] != land[z] or island[o] or seen.has(o):
						continue
					if start[o]:
						found = true
						break
					seen[o] = true
					stack.append(o)
			if not found and land[z] != z:
				return false
		return true
	var free_zones: Array[int] = []
	for z in n:
		if not start[z]:
			free_zones.append(z)
	_shuffle(free_zones)
	var want := maxi(1, free_zones.size() * 3 / 5)
	var made: Array = []
	for z: int in free_zones:
		if made.size() >= want:
			break
		island[z] = 1
		if joined.call():
			made.append(z)
		else:
			island[z] = 0
	if not made.is_empty():
		log.append("islands: %s" % str(made))


## Sea maps: a and b on two starts' lands (the sea parts them).
func _apart(a: int, b: int) -> bool:
	return water_mode == 3 and land.size() > maxi(a, b) and land[a] != land[b]


func _make_passage(a: int, b: int, cell_pairs: Array, out: Dictionary) -> bool:
	var mid := (centres[a] + centres[b]) / 2.0
	var clean := func(cell: int, radius: int) -> bool:
		for dy in range(-radius, radius + 1):
			for dx in range(-radius, radius + 1):
				var nb := _at(cell % W + dx, cell / W + dy)
				if nb < 0 or water[nb] or (zone[nb] != a and zone[nb] != b):
					return false
		return true
	var cand: Array = []
	for radius: int in [2, 1]:
		for pr: Array in cell_pairs:
			if clean.call(int(pr[0]), radius) and clean.call(int(pr[1]), radius):
				cand.append(pr)
		if not cand.is_empty():
			break
	if cand.is_empty():
		return false
	var score: Array = []
	for pr: Array in cand:
		score.append(_screen(int(pr[0])).distance_to(mid) + _uniform(0, 0.03))
	var order := _order_by(score)
	for i in mini(order.size(), 12):
		var ca: int = cand[order[i]][0]
		var cb: int = cand[order[i]][1]
		var dvec := Vector2i(ca % W - cb % W, ca / W - cb / W)
		var corridor: Array[int] = [ca, cb]
		var ends: Array[int] = [ca, cb]
		var from: Array[int] = [ca, cb]
		var sign: Array[int] = [1, -1]
		var zs: Array[int] = [a, b]
		for side in 2:
			var cur := from[side]
			for step in 6:
				if state[cur] != WALL:
					break
				var nxt := _nb(cur, dvec * sign[side])
				if nxt < 0 or zone[nxt] != zs[side] or water[nxt]:
					break
				corridor.append(nxt)
				cur = nxt
			ends[side] = cur
		if state[ends[0]] != FREE or state[ends[1]] != FREE:
			continue
		for c: int in corridor:
			state[c] = RES
		out.zones = [a, b]
		out.ends = ends
		out.corridor = corridor
		out.guard = cb if tier[b] >= tier[a] else ca
		return true
	return false


# --- 4. towns -------------------------------------------------------------------

## What an object covers, relative to its tile: {cells, actions, entry, tall,
## footprint}. `cells` are all the cells it draws on or blocks.
func _shape(spec: Dictionary) -> Dictionary:
	var type := String(spec.type)
	var def: Dictionary = _catalog.get(type, {})
	var cells: Array[Vector2i] = [Vector2i.ZERO]
	var actions: Array[Vector2i] = []
	var entry := String(def.get("entry", "all"))
	var footprint: Array[Vector2i] = []
	for e: Variant in def.get("footprint", []):
		footprint.append(Vector2i(int(e[0]), int(e[1])))
	match type:
		"town":
			cells = []
			for dy in range(-2, 1):
				for dx in range(-2, 2):
					cells.append(Vector2i(dx, dy))
			actions = [Vector2i.ZERO]
		"mine":
			cells = [Vector2i(0, 0), Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1)]
			actions = [Vector2i(0, 1)]
		"dragon_city":
			cells = []
			for v: Vector2i in DRAGON_CITY_CELLS:
				cells.append(v)
			actions = [Vector2i.ZERO]
			for v: Vector2i in DRAGON_CITY_CELLS:
				if v != Vector2i.ZERO and v != Vector2i(-1, -3):
					footprint.append(v)
		_:
			if spec.has("art"):
				actions = [Vector2i.ZERO]
				entry = "all" if String(spec.get("unit", "")) == "genie" else "building"
				footprint = []
			else:
				var canonical := Vector2i.ZERO
				var ao: Variant = def.get("action_offset", null)
				if ao is Array:
					canonical = Vector2i(int(ao[0]), int(ao[1]))
				for e: Variant in def.get("action_offsets", [[canonical.x, canonical.y]]):
					actions.append(Vector2i(int(e[0]), int(e[1])))
				var art: Dictionary = def.get("art", {})
				for layer: Dictionary in art.get("layers", []):
					var lt: Array = layer.get("tile", [0, 0])
					var v := Vector2i(int(lt[0]), int(lt[1]))
					if not cells.has(v):
						cells.append(v)
	for v: Vector2i in footprint + actions:
		if not cells.has(v):
			cells.append(v)
	return {"cells": cells, "actions": actions, "entry": entry, "footprint": footprint,
		"tall": bool(def.get("tall", false))}


## Puts the object down with its tile at `cell` in zone z: its approach cells,
## or [] if it does not fit (nothing changed then).
func _try_place(shape: Dictionary, cell: int, z: int, keep_off_water := 0) -> Array[int]:
	var tx := cell % W
	var ty := cell / W
	var own := {}
	for v: Vector2i in shape.cells:
		var c := _at(tx + v.x, ty + v.y)
		if c < 0 or zone[c] != z or state[c] != FREE or covered[c] or water[c]:
			return []
		own[c] = true
	for c: int in own:  # a gap to other objects
		for d: Vector2i in DIR8:
			var nb := _nb(c, d)
			if nb >= 0 and not own.has(nb) and (state[nb] == BLOCK or state[nb] == OCC) and not water[nb]:
				return []
	if keep_off_water > 0:
		for dy in range(-keep_off_water, keep_off_water + 1):
			for dx in range(-keep_off_water, keep_off_water + 1):
				var nb := _at(tx + dx, ty + dy)
				if nb >= 0 and water[nb]:
					return []
	var entries: Array[int] = []
	var steps: Array = BUILDING_APPROACH if String(shape.entry) == "building" \
		else ([Vector2i(-1, 0), Vector2i(1, 0)] if String(shape.entry) == "horizontal" else DIR8)
	var town := String(shape.get("type_hint", "")) == "town"
	if town:
		steps = [Vector2i(0, 1), Vector2i(-1, 1), Vector2i(1, 1)]
		var below := _at(tx, ty + 1)
		if below < 0 or zone[below] != z or water[below] or (state[below] != FREE and state[below] != RES):
			return []
	for a: Vector2i in shape.actions:
		for d: Vector2i in steps:
			var e := _at(tx + a.x + d.x, ty + a.y + d.y)
			if e < 0 or own.has(e) or entries.has(e) or zone[e] != z or water[e]:
				continue
			if state[e] == FREE or state[e] == RES:
				entries.append(e)
	if entries.is_empty():
		return []
	var walk_actions := String(shape.entry) != "building"
	for c: int in own:
		var v := Vector2i(c % W - tx, c / W - ty)
		state[c] = OCC if walk_actions and (shape.actions as Array).has(v) else BLOCK
	# Only a town's gate keeps its way reserved now; another object's is the
	# path that reaches it (_make_paths). The gap between objects keeps every
	# entrance free meanwhile.
	if town:
		for e: int in entries:
			state[e] = RES
	return entries


func _undo(shape: Dictionary, cell: int, entries: Array[int], before: Dictionary) -> void:
	for c: int in before:
		state[c] = before[c]


## Places `spec` in zone z as close to `target` as it can (spread: the random
## slack added to the distance). The object's index, or -1.
func _place_near(spec: Dictionary, z: int, target: int, spread: float, validate := Callable(),
		keep_off_water := 0) -> int:
	var shape := _shape(spec)
	shape.type_hint = String(spec.type)
	var cand: Array[int] = []
	for c: int in zone_cells[z]:
		if state[c] == FREE and not covered[c]:
			cand.append(c)
	var score: Array = []
	for c: int in cand:
		score.append(_cell_dist(c, target) + _uniform(0, spread))
	var order := _order_by(score)
	for i in mini(order.size(), 400):
		var c: int = cand[order[i]]
		var before := {}
		var tx := c % W
		var ty := c / W
		for v: Vector2i in shape.cells:
			var cc := _at(tx + v.x, ty + v.y)
			if cc >= 0:
				before[cc] = state[cc]
		for a: Vector2i in shape.actions:
			for dy in range(-1, 2):
				for dx in range(-1, 2):
					var cc := _at(tx + a.x + dx, ty + a.y + dy)
					if cc >= 0 and not before.has(cc):
						before[cc] = state[cc]
		var entries := _try_place(shape, c, z, keep_off_water)
		if entries.is_empty():
			continue
		if validate.is_valid() and not validate.call(entries):
			_undo(shape, c, entries, before)
			continue
		var o := spec.duplicate(true)
		o.tile = [tx, ty]
		var abs_cells: Array = []
		for v: Vector2i in shape.cells:
			abs_cells.append(_idx(tx + v.x, ty + v.y))
		o["_cells"] = abs_cells
		o["_shape"] = shape
		o["_entries"] = entries
		o["_removed"] = false
		objects.append(o)
		return objects.size() - 1
	log.append("zone %d: no room for %s" % [z, String(spec.type)])
	return -1


func _zone_centre_cell(z: int) -> int:
	var t := _from_screen(centres[z])
	var target := _idx(t.x, t.y)
	var best := -1
	var best_d := 1e18
	for c: int in zone_cells[z]:
		if state[c] != FREE:
			continue
		var d := _cell_dist(c, target)
		if d < best_d:
			best_d = d
			best = c
	return best


## Can a hero walk from `from` to every goal inside zone z?
func _reaches(z: int, from: int, goals: Array) -> bool:
	var want := {}
	for g: int in goals:
		want[g] = true
	want.erase(from)
	if want.is_empty():
		return true
	var seen := {from: true}
	var stack: Array[int] = [from]
	while not stack.is_empty() and not want.is_empty():
		var cur: int = stack.pop_back()
		for d: Vector2i in DIR8:
			var nb := _nb(cur, d)
			if nb < 0 or seen.has(nb) or zone[nb] != z or not _walkable(nb) or water[nb]:
				continue
			if d.x != 0 and d.y != 0 and not (_walkable(_nb(cur, Vector2i(d.x, 0))) \
					and _walkable(_nb(cur, Vector2i(0, d.y)))):
				continue
			seen[nb] = true
			stack.append(nb)
			want.erase(nb)
	return want.is_empty()


func _fill_zones() -> void:
	var n := centres.size()
	zone_cells = []
	for z in n:
		zone_cells.append([])
	for c in N:
		if not water[c]:
			(zone_cells[zone[c]] as Array).append(c)
	if tpl != null:
		var line := "template zones:"
		for z in tpl.zones.size():
			var open := 0
			for c: int in zone_cells[z]:
				if state[c] == FREE:
					open += 1
			line += " %s=%d" % [tpl.zones[z].id, open]
		log.append(line)
	hubs.resize(n)
	hubs.fill(-1)
	items = []
	for z in n:
		items.append([])
	var owner := 0
	for z in n:
		var centre := _zone_centre_cell(z)
		if centre < 0:
			_fail("zone %d has no room" % z)
			return
		if not start[z]:
			state[centre] = RES
			hubs[z] = centre
			continue
		var player := owner
		owner += 1
		var ends: Array = []
		for l: Dictionary in links:
			for side in 2:
				if int(l.zones[side]) == z:
					ends.append(int(l.ends[side]))
		var spec := {"type": "town", "town_type": 4, "owner": player,
			"params": {"name": "", "has_castle": true}}
		var obj := -1
		if water_mode == 3:  # by the sea if the zone has a shore, for a shipyard
			var sea := _main_sea()
			var coast := _coast_cell(z, sea)
			if coast >= 0:
				obj = _place_near(spec, z, coast, 0.0, func(e: Array[int]) -> bool:
					return _launch_ok(e, z, sea, ends))
				if obj >= 0:
					_ship_gates[objects[obj]._entries[0]] = true
		if obj < 0:
			obj = _place_near(spec, z, centre, 0.0, func(e: Array[int]) -> bool:
				return _reaches(z, e[0], ends), 3)
		if obj < 0:
			_fail("no room for the town in zone %d" % z)
			return
		var gate := _idx(int(objects[obj].tile[0]), int(objects[obj].tile[1]))
		var approach: int = objects[obj]._entries[0]
		hubs[z] = approach
		town_gates.append(approach)
		map_players.append({"side": player, "human": player == 0,
			"heroes": [[gate % W, gate / W]], "color": player})


# --- 5. content ---------------------------------------------------------------

func _add(z: int, spec: Dictionary, near: int, spread: float, guard := 0,
		validate := Callable()) -> int:
	if near < 0:
		return -1
	var o := _place_near(spec, z, near, spread, validate)
	if o < 0:
		return -1
	# A mine's monsters stand at its very entrance, whatever way passes there.
	(items[z] as Array).append({"entries": objects[o]._entries, "guard": guard, "object": o,
		"entrance": String(spec.type) == "mine"})
	return o


## A mine and the monsters on its entrance: wood and ore lightly guarded,
## the rare resources harder, gold hardest; richer zones harder still.
func _mine(z: int, res: String, near: int, spread: float) -> void:
	# as the scenarios' guards run: mostly weak and middling, strong ones few
	var t := 1 if tier[z] >= 2 else 0
	var base := 1 + t
	if res == "gold":
		base = 3 + t
	elif RARE.has(res):
		base = 2 + t
	# a third of the scenarios' mines stand unguarded: here wood and ore in
	# the weaker zones
	var guard := _level(base)
	if tier[z] < 2 and (res == "wood" or res == "ore") and rng.randf() < 0.45:
		guard = 0
	_add(z, {"type": "mine", "res": res}, near, spread, guard)


func _far(z: int) -> int:
	var free: Array[int] = []
	for c: int in zone_cells[z]:
		if state[c] == FREE and not covered[c]:
			free.append(c)
	if free.is_empty():
		return hubs[z]
	return free[_below(free.size())]


func _level(base: int) -> int:
	# (a small map's zones are small and near: its strongest guards a step
	# weaker, or they make up a sixth of its monsters)
	if W <= 36 and base >= 4:
		base -= 1
	return clampi(base + monster_shift, 1, 5)


func _dwelling(units: Array, z: int) -> Dictionary:
	var unit := String(_pick(units))
	var t := terrain[z]
	var options: Array = []
	var anywhere: Array = []
	for dw: Dictionary in stamps.dwellings:
		if String(dw.unit) != unit:
			continue
		var parts: Array = dw.parts
		if parts.size() != 1 or String(parts[0].phase) != "base":
			continue
		anywhere.append(dw)
		if String(dw.terrain) == t:
			options.append(dw)
	if options.is_empty():
		options = anywhere
	if unit == "genie" and options.is_empty():
		return {"type": "ancient_lamp"}
	if unit == "nomad" and options.is_empty():
		return {"type": "desert_tent"}
	if unit == "rogue":
		return {"type": "wagon_camp"}
	if options.is_empty():
		return {}
	var dw: Dictionary = _pick(options)
	var spec: Dictionary = (dw.fields as Dictionary).duplicate(true)
	spec.type = "dwelling"
	spec.unit = unit
	spec.art = [[0, 0, String(dw.parts[0].art)]]
	var lo := int(spec.get("initial_min", 1))
	var hi := maxi(lo, int(spec.get("initial_max", lo)))
	spec.available = rng.randi_range(lo, hi)
	return spec


func _fill_contents() -> void:
	var placed_dragon_city := false
	for z in centres.size():
		if ztown[z]:
			_neutral_town(z, tier[z] >= 2 and rng.randf() < 0.5)
		if start[z]:
			_fill_start(z)
		else:
			_fill_neutral(z)
			if tier[z] >= 2 and not placed_dragon_city and W >= 54 and rng.randf() < 0.5:
				_add(z, {"type": "dragon_city", "owner": -1, "guard": [["dragon", 1], ["dragon", 1],
					["dragon", 1], ["dragon", 1], ["dragon", 1]]}, _far(z), 5)
				placed_dragon_city = true
		_fill_more(z)
	_place_obelisks()
	_place_liths()
	_place_signs()
	_fill_sea()


## A neutral town: on a sea map by the shore when it can be (half of them),
## for its shipyard; elsewhere kept off the water.
func _neutral_town(z: int, castle: bool) -> int:
	var spec := {"type": "town", "town_type": 4, "owner": -1,
		"params": {"name": "", "has_castle": castle}}
	if water_mode == 3 and rng.randf() < 0.5:
		var sea := _main_sea()
		var coast := _coast_cell(z, sea)
		if coast >= 0:
			var o := _place_near(spec, z, coast, 3.0, func(e: Array[int]) -> bool:
				return _launch_ok(e, z, sea, []))
			if o >= 0:
				return o
	return _place_near(spec, z, hubs[z], 6.0, Callable(), 3)


func _fill_start(z: int) -> void:
	var gate := hubs[z]
	_mine(z, "wood", gate, 10)
	_mine(z, "ore", gate, 10)
	for i in 3:
		_add(z, {"type": "resource", "res": "random"}, gate, 20)
	for i in 2:
		_add(z, {"type": "chest"}, gate, 20)
	_add(z, {"type": "campfire"}, gate, 20)
	var dw := _dwelling(["peasant", "goblin"], z)
	if not dw.is_empty():
		_add(z, dw, gate, 14)
	_add(z, {"type": String(_pick(["fountain", "gazebo", "statue"]))}, gate, 24)
	_add(z, {"type": "artifact"}, gate, 30, _level(1))
	if W >= 54:
		_mine(z, String(_pick(RARE)), gate, 24)
		for i in 2:
			_add(z, {"type": "resource", "res": "random"}, gate, 40)


func _fill_neutral(z: int) -> void:
	var t := tier[z]
	if t <= 1:
		_mine(z, String(_pick(RARE)), _far(z), 5)
		if rng.randf() < 0.5:
			_mine(z, String(_pick(["wood", "ore"])), _far(z), 5)
		var units := ["archer", "dwarf", "rogue"]
		if terrain[z] == "D":
			units.append("nomad")
		var dw := _dwelling(units, z)
		if not dw.is_empty():
			_add(z, dw, _far(z), 5, _level(2))
		for i in (1 if W <= 36 else 2):
			_add(z, {"type": "artifact"}, _far(z), 5, _level(2))
		_add(z, {"type": "shrine"}, _far(z), 5)
		_add(z, {"type": String(_pick(["gazebo", "fountain", "faerie_ring", "statue"]))}, _far(z), 5)
		if terrain[z] == "D":
			_add(z, {"type": "oasis"}, _far(z), 5)
		if rng.randf() < 0.4:
			_add(z, {"type": String(_pick(["graveyard", "demon_cave"]))}, _far(z), 5)
	else:
		_mine(z, "gold", _far(z), 5)
		_mine(z, String(_pick(RARE)), _far(z), 5)
		var dw := _dwelling(["genie", "rogue", "dwarf", "archer"], z)
		if not dw.is_empty():
			_add(z, dw, _far(z), 5, _level(3))
		_add(z, {"type": "artifact"}, _far(z), 5, _level(3))
		_add(z, {"type": "artifact"}, _far(z), 5, _level(3))
		_add(z, {"type": "shrine"}, _far(z), 5)
		_add(z, {"type": String(_pick(["oracle", "windmill", "gazebo"]))}, _far(z), 5)
		_add(z, {"type": String(_pick(["graveyard", "demon_cave"]))}, _far(z), 5)
	# (a small map's zones hold less: the rate below tops them up as needed)
	var few := 1 if W <= 36 else 0
	for i in 2 + t - few:
		_add(z, {"type": "chest"}, _far(z), 5)
	for i in 3 + t - 2 * few:
		_add(z, {"type": "resource", "res": "random"}, _far(z), 5)
	_add(z, {"type": String(_pick(["fountain", "campfire", "skeleton"] if terrain[z] == "D" else ["fountain", "campfire"]))}, _far(z), 5)


## The rest as densely as the 38 standard scenarios have them, per 1000
## cells of the zone's land (counted from the converted maps): what the
## template put in the zone above counts toward it. Richer zones guard theirs
## harder.
const RATES := {"resource": 22.4, "chest": 13.4, "mine": 9.8, "artifact": 6.2,
	"dwelling": 3.4, "campfire": 4.0, "shrine": 2.3, "gazebo": 1.8, "faerie_ring": 1.35,
	"demon_cave": 1.1, "fountain": 1.1, "statue": 0.9, "graveyard": 0.7, "oracle": 0.47,
	"town": 3.9, "stack": 21.4}
const MILLS := ["G", "I", "T"]   # where the scenarios put windmills and watermills
const DWELLINGS := ["dwelling", "wagon_camp", "desert_tent", "ancient_lamp"]

func _in_zone(z: int) -> Dictionary:
	var have := {}
	for o: Dictionary in objects:
		if o._removed or zone[_idx(int(o.tile[0]), int(o.tile[1]))] != z:
			continue
		var type := String(o.type)
		if DWELLINGS.has(type):
			type = "dwelling"
		have[type] = int(have.get(type, 0)) + 1
	return have


func _fill_more(z: int) -> void:
	var land: int = (zone_cells[z] as Array).size()
	var k := land / 1000.0
	var t := maxi(0, tier[z])
	var tz := terrain[z]
	var have := _in_zone(z)
	var need := func(type: String, per: float) -> int:
		return maxi(0, int(per * k + rng.randf()) - int(have.get(type, 0)))
	if not start[z]:  # more towns where the zone is large (two at most)
		for i in mini(2, need.call("town", RATES.town)):
			var o := _neutral_town(z, t >= 2 and rng.randf() < 0.5)
			if o >= 0:
				(items[z] as Array).append({"entries": objects[o]._entries, "guard": 0, "object": o,
					"entrance": false})
	for i in need.call("mine", RATES.mine):
		# as the scenarios: wood and ore half again as common as each rare one
		var pool := ["wood", "ore", "wood", "ore", "wood", "ore"] + RARE + RARE
		if t > 0:
			pool += ["gold", "gold"]
		_mine(z, String(_pick(pool)), _far(z), 5)
	for i in need.call("resource", RATES.resource):
		_add(z, {"type": "resource", "res": String(_pick(["random", "random", "random", "random",
			"random", "random", "wood", "ore", "gold"]))}, _far(z), 5)
	for i in need.call("chest", RATES.chest):
		_add(z, {"type": "chest"}, _far(z), 5, _level(t + 1) if t > 0 and rng.randf() < 0.3 else 0)
	for i in need.call("artifact", RATES.artifact * (1.0 if t > 0 else 0.75)):
		_add(z, {"type": "artifact"}, _far(z), 5, _level(t + 1))
	for i in need.call("dwelling", RATES.dwelling):
		var dw := _dwelling((["genie"] if t > 0 and rng.randf() < 0.3 else
			["peasant", "goblin", "archer", "dwarf", "rogue"] + (["nomad"] if tz == "D" else [])), z)
		if not dw.is_empty():
			_add(z, dw, _far(z), 5, _level(t + 1) if t > 0 else 0)
	for type: String in ["campfire", "shrine", "gazebo", "faerie_ring", "demon_cave", "fountain",
			"statue", "graveyard", "oracle"]:
		if type == "oracle" and t == 0:
			continue
		for i in need.call(type, float(RATES[type])):
			_add(z, {"type": type}, _far(z), 5)
	if MILLS.has(tz):  # the scenarios' 0.65 and 0.21 over all land, here on theirs
		for i in need.call("windmill", 1.0):
			_add(z, {"type": "windmill"}, _far(z), 5)
		for i in need.call("watermill", 0.35):
			_add(z, {"type": "watermill"}, _far(z), 5)
	if tz == "D":  # likewise the desert's own: skeletons and oases
		for i in need.call("oasis", 2.5):
			_add(z, {"type": "oasis"}, _far(z), 5)
		for i in need.call("skeleton", 4.0):
			_add(z, {"type": "skeleton"}, _far(z), 5)
	# Monsters: the guards above count; wandering ones make up the rest.
	var guarded := 0
	for it: Dictionary in items[z]:
		if int(it.guard) > 0:
			guarded += 1
	for l: Dictionary in links:
		if int(l.zones[0]) == z or int(l.zones[1]) == z:
			guarded += 1
	for i in maxi(0, int(RATES.stack * k + rng.randf()) - guarded):
		var c := _far(z)
		if c < 0 or state[c] != FREE:
			continue
		state[c] = BLOCK  # kept open of paths; its monster goes on it in _make_paths
		roamers.append({"cell": c, "zone": z, "level": _level(maxi(1, t + 1 - _below(2)))})


## Signposts by the ways, naming the nearest town: as many as the scenarios
## have (0.31 per 1000 cells of land), near the zones' hubs.
func _place_signs() -> void:
	var land := 0
	for z in centres.size():
		land += (zone_cells[z] as Array).size()
	var zs: Array[int] = []
	for z in centres.size():
		zs.append(z)
	_shuffle(zs)
	for i in int(0.31 * land / 1000.0 + rng.randf()):
		var z := zs[i % zs.size()]
		_add(z, {"type": "sign", "params": {"text": ""}}, hubs[z], 8)


## On a sea map, what the scenarios set on their seas, per 1000 cells of it:
## buoys (1.15), whirlpools (0.82, two at least: one sends a ship to
## another), shipwrecks (0.79), on open water clear of the shore; and
## lighthouses (0.24) on the shore, on grass or snow as theirs are.
func _fill_sea() -> void:
	if water_mode < 3:
		return
	var sea := _main_sea()
	var cells: Array[int] = []
	for c in N:
		if sea[c]:
			cells.append(c)
	var k := cells.size() / 1000.0
	_shuffle(cells)
	var taken := PackedByteArray()
	taken.resize(N)
	var put := func(type: String) -> bool:
		for c: int in cells:
			if taken[c]:
				continue
			var ok := true
			# clear water all round (a whirlpool's art reaches two cells left)
			for dy in range(-2, 3):
				for dx in range(-3, 3):
					var nb := _at(c % W + dx, c / W + dy)
					if nb < 0 or not sea[nb] or taken[nb]:
						ok = false
			if not ok:
				continue
			for dy in range(-4, 5):
				for dx in range(-4, 5):
					var nb := _at(c % W + dx, c / W + dy)
					if nb >= 0:
						taken[nb] = 1
			objects.append({"type": type, "tile": [c % W, c / W], "_cells": [c],
				"_removed": false, "_shape": {}, "_entries": []})
			return true
		return false
	var whirls := int(0.82 * k + rng.randf())
	if whirls == 1:
		whirls = 2
	for i in int(1.15 * k + rng.randf()):
		put.call("buoy")
	for i in int(0.79 * k + rng.randf()):
		put.call("shipwreck")
	var placed := 0
	for i in whirls:
		if put.call("whirlpool"):
			placed += 1
	if placed == 1:  # a lone whirlpool leads nowhere
		for o: Dictionary in objects:
			if String(o.type) == "whirlpool":
				o._removed = true
	var lights := int(0.24 * k + rng.randf())
	var zs: Array[int] = []
	for z in centres.size():
		zs.append(z)
	_shuffle(zs)
	zs.sort_custom(func(a: int, b: int) -> bool:
		return int(terrain[a] == "G" or terrain[a] == "I") > int(terrain[b] == "G" or terrain[b] == "I"))
	for z: int in zs:
		if lights <= 0:
			break
		var coast := _coast_cell(z, sea)
		if coast < 0:
			continue
		var o := _add(z, {"type": "lighthouse", "owner": -1}, coast, 2.0, 0,
			func(e: Array[int]) -> bool:
				for c: int in e:
					for d: Vector2i in DIR8:
						var nb := _nb(c, d)
						if nb >= 0 and sea[nb]:
							return true
				return false)
		if o >= 0:
			lights -= 1


## Stone liths in pairs (a hero stepping in comes out at another), one pair
## a large map's few thousand cells, in different zones.
func _place_liths() -> void:
	var land := 0
	for z in centres.size():
		land += (zone_cells[z] as Array).size()
	var pairs := int(0.74 * land / 2000.0 + rng.randf())  # the scenarios' 0.74 per 1000
	var zs: Array[int] = []
	for z in centres.size():
		zs.append(z)
	for p in pairs:
		_shuffle(zs)
		var placed := 0
		for z: int in zs:
			if placed == 2:
				break
			var before := objects.size()
			_add(z, {"type": "stone_liths"}, _far(z), 5)
			if objects.size() > before:
				placed += 1


## Obelisks: each shows a part of the puzzle map to the Ultimate Artifact.
func _place_obelisks() -> void:
	var zs: Array[int] = []
	for z in centres.size():
		if not start[z]:
			zs.append(z)
	if zs.is_empty():
		for z in centres.size():
			zs.append(z)
	_shuffle(zs)
	# The scenarios have 16 or so on a 72x72 map (12 to 24): fewer on smaller maps.
	var count := roundi(16.0 * W * W / (72.0 * 72.0))
	for i in count:
		var z := zs[i % zs.size()]
		_add(z, {"type": "obelisk"}, _far(z), 5)


# --- 6. paths --------------------------------------------------------------

func _heap_push(hf: PackedFloat32Array, hc: PackedInt32Array, f: float, c: int) -> void:
	hf.append(f)
	hc.append(c)
	var i := hf.size() - 1
	while i > 0:
		var p := (i - 1) >> 1
		if hf[p] <= hf[i]:
			break
		var tf := hf[p]
		hf[p] = hf[i]
		hf[i] = tf
		var tc := hc[p]
		hc[p] = hc[i]
		hc[i] = tc
		i = p


func _heap_pop(hf: PackedFloat32Array, hc: PackedInt32Array) -> int:
	var top := hc[0]
	var last := hf.size() - 1
	hf[0] = hf[last]
	hc[0] = hc[last]
	hf.resize(last)
	hc.resize(last)
	var i := 0
	while true:
		var l := 2 * i + 1
		var r := l + 1
		var m := i
		if l < last and hf[l] < hf[m]:
			m = l
		if r < last and hf[r] < hf[m]:
			m = r
		if m == i:
			break
		var tf := hf[m]
		hf[m] = hf[i]
		hf[i] = tf
		var tc := hc[m]
		hc[m] = hc[i]
		hc[i] = tc
		i = m
	return top


## A* in zone z from `from` to the nearest goal over walkable cells, no corner
## cut past a blocked cell; [] if none.
func _astar(z: int, from: int, goals: Array) -> Array[int]:
	if goals.is_empty() or from < 0:
		return []
	var goal := {}
	for g: int in goals:
		goal[g] = true
	if goal.has(from):
		return [from]
	_gen += 1
	var hf := PackedFloat32Array()
	var hc := PackedInt32Array()
	_seen[from] = _gen
	_g[from] = 0.0
	_came[from] = -1
	_heap_push(hf, hc, 0.0, from)
	var nh := mini(8, goals.size())
	while not hc.is_empty():
		var cur := _heap_pop(hf, hc)
		if goal.has(cur):
			var path: Array[int] = []
			var at := cur
			while at != -1:
				path.append(at)
				at = _came[at]
			path.reverse()
			return path
		var cx := cur % W
		var cy := cur / W
		var gcur := _g[cur]
		for d: Vector2i in DIR8:
			var nx := cx + d.x
			var ny := cy + d.y
			if nx < 0 or ny < 0 or nx >= W or ny >= H:
				continue
			var nb := ny * W + nx
			if zone[nb] != z or water[nb] or not _walkable(nb):
				continue
			var diagonal := d.x != 0 and d.y != 0
			if diagonal and not (_walkable(cy * W + nx) and _walkable(ny * W + cx)):
				continue
			var step := 1.41 if diagonal else 1.0
			if bias[nb] > 0.0:
				step *= bias[nb]
			var ng := gcur + step
			if _seen[nb] == _gen and ng >= _g[nb]:
				continue
			_seen[nb] = _gen
			_g[nb] = ng
			_came[nb] = cur
			var h := 1 << 30
			for i in nh:
				var gc: int = goals[i]
				h = mini(h, maxi(absi(nx - gc % W), absi(ny - gc / W)))
			_heap_push(hf, hc, ng + h * 0.5, nb)
	return []


func _make_main_paths() -> void:
	for l: Dictionary in links:
		for side in 2:
			var z := int(l.zones[side])
			var path := _astar(z, hubs[z], [int(l.ends[side])])
			if path.is_empty():
				log.append("zone %d: a passage cannot be reached" % z)
				continue
			for c: int in path:
				state[c] = RES
				bias[c] = 0.4
			main_paths.append(path)


## Lakes: blobs of water inside the zones, off the paths and the walls, away
## from the towns (a town by the water would build boats past the guards).
## Groves and ranges inside the zones, whole off the scenarios, before the
## objects and their ways are placed (which then go round them): later the
## open ground left between ways is too narrow for a range to be drawn. Each
## stands clear of the zone's middle and the main ways, in open ground all
## round, so a way passes it on every side.
func _seed_masses() -> void:
	path_side.resize(N)
	path_side.fill(0)  # (the ways round the objects are not laid yet)
	for z in centres.size():
		var open: Array[int] = []
		for c: int in zone_cells[z]:
			if state[c] == FREE and not covered[c] and not water[c]:
				open.append(c)
		if open.is_empty():
			continue
		var want := int(open.size() * 0.16)
		var got := 0
		_shuffle(open)
		var hub := hubs[z]
		for c: int in open:
			if got >= want:
				break
			if state[c] != FREE or covered[c]:
				continue
			if hub >= 0 and maxi(absi(c % W - hub % W), absi(c / W - hub / W)) < 6:
				continue
			var clear := true
			for dy in range(-2, 3):
				for dx in range(-2, 3):
					var nb := _at(c % W + dx, c / W + dy)
					if nb < 0 or state[nb] != FREE or covered[nb] or water[nb] or zone[nb] != z:
						clear = false
						break
				if not clear:
					break
			if not clear:
				continue
			var t := _terrain_at(c)
			var p := _pools_at(c)
			if not _mend_wfc.has(t):
				_mend_wfc[t] = RmgWfc.for_terrain(stamps, t)
			var wt: RmgWfc = _mend_wfc[t]
			var pool: Array = _pk(p, "all", t)
			if wt != null and _want_mountains(t, wt):
				if not (p.mtn as Array).is_empty():
					pool = p.mtn
			elif wt != null and not (p.trees as Array).is_empty() and not _trees_rare(t, wt):
				pool = p.trees
			var before := 0
			for dy in range(-6, 7):
				for dx in range(-6, 7):
					var nb := _at(c % W + dx, c / W + dy)
					if nb >= 0 and state[nb] == BLOCK:
						before += 1
			if _place_stamp(c, "open", pool, 16, true):
				var after := 0
				for dy in range(-6, 7):
					for dx in range(-6, 7):
						var nb := _at(c % W + dx, c / W + dy)
						if nb >= 0 and state[nb] == BLOCK:
							after += 1
				got += after - before


## Ranges and groves inside the zones, as the scenarios have them between
## the towns and the treasures: blobs of wall, drawn with the walls (so whole,
## never cut off), none by the zone's middle or a passage, none cutting off any
## of the zone's open ground.
func _make_clumps() -> void:
	var share := CLUMPS * (0.5 if W <= 36 else 1.0)
	var near_way := PackedByteArray()
	near_way.resize(N)
	for c in N:
		if state[c] == RES:
			for dy in range(-3, 4):
				for dx in range(-3, 4):
					var nb := _at(c % W + dx, c / W + dy)
					if nb >= 0:
						near_way[nb] = 1
	var made := 0
	for z in centres.size():
		var mid := _idx(_from_screen(centres[z]).x, _from_screen(centres[z]).y)
		var open: Array[int] = []
		for c in N:
			if zone[c] == z and not water[c] and (state[c] == FREE or state[c] == RES):
				open.append(c)
		var want := int(open.size() * share)
		var got := 0
		var room: Array[int] = []
		for c: int in open:
			if state[c] == FREE and not near_way[c] and maxi(absi(c % W - mid % W), absi(c / W - mid / W)) >= 7:
				room.append(c)
		_shuffle(room)
		var tries := 0
		for seed_cell: int in room:
			if got >= want or tries > 80:
				break
			if state[seed_cell] != FREE:
				continue
			tries += 1
			# a blob grown at random, rounder where more of it is round a cell
			var size := rng.randi_range(6, 24)
			var blob := {seed_cell: true}
			var front: Array[int] = [seed_cell]
			var steps := 0
			while blob.size() < size and not front.is_empty() and steps < size * 12:
				steps += 1
				var cur: int = front[_below(front.size())]
				var nb := _nb(cur, DIR4[_below(4)])
				if nb < 0 or blob.has(nb) or zone[nb] != z or water[nb] or state[nb] != FREE \
						or near_way[nb] or maxi(absi(nb % W - mid % W), absi(nb / W - mid / W)) < 7:
					continue
				blob[nb] = true
				front.append(nb)
				if front.size() > 40:
					front.remove_at(0)
			if blob.size() < 5:
				continue
			for c: int in blob:
				state[c] = WALL
			if _zone_whole(z, mid, open):
				got += blob.size()
				made += 1
			else:
				for c: int in blob:
					state[c] = FREE
	log.append("clumps: %d" % made)


## Is every open cell of zone z (of `cells`) still reached from `from`?
func _zone_whole(z: int, from: int, cells: Array[int]) -> bool:
	if state[from] == WALL:
		return false
	var total := 0
	for c: int in cells:
		if state[c] == FREE or state[c] == RES:
			total += 1
	var seen := {from: true}
	var stack: Array[int] = [from]
	while not stack.is_empty():
		var cur: int = stack.pop_back()
		for d: Vector2i in DIR4:
			var nb := _nb(cur, d)
			if nb >= 0 and not seen.has(nb) and zone[nb] == z and not water[nb] \
					and (state[nb] == FREE or state[nb] == RES):
				seen[nb] = true
				stack.append(nb)
	return seen.size() >= total


func _make_lakes() -> void:
	if water_mode < 1:
		return
	var near_res := PackedByteArray()
	near_res.resize(N)
	for c in N:
		if state[c] == RES or state[c] == WALL or state[c] == BLOCK or water[c]:
			for dy in range(-1, 2):
				for dx in range(-1, 2):
					var nb := _at(c % W + dx, c / W + dy)
					if nb >= 0:
						near_res[nb] = 1
	for g: int in town_gates:
		for dy in range(-4, 5):
			for dx in range(-4, 5):
				var nb := _at(g % W + dx, g / W + dy)
				if nb >= 0:
					near_res[nb] = 1
	var lakes := 0
	var tried := 0
	var lake_cells := 0
	for z in centres.size():
		var open: Array[int] = []
		for c: int in zone_cells[z]:
			if state[c] == FREE and not near_res[c]:
				open.append(c)
		if open.size() < 20:
			continue
		# a lake or two (the scenarios' open ground has its lakes and pools)
		for li in 1 + open.size() / 120:
			if rng.randf() > 0.9:
				continue
			var want := rng.randi_range(8, maxi(9, mini(70, open.size() / 3)))
			var seed_cell := -1
			for tries in 20:
				var c0 := open[_below(open.size())]
				var dry := true
				for dy in range(-3, 4):
					for dx in range(-3, 4):
						var nb := _at(c0 % W + dx, c0 / W + dy)
						if nb >= 0 and water[nb]:
							dry = false
				if dry and state[c0] == FREE:
					seed_cell = c0
					break
			if seed_cell < 0:
				continue
			tried += 1
			var lake := {seed_cell: true}
			var frontier: Array[int] = [seed_cell]
			var guard := 0
			while lake.size() < want and not frontier.is_empty() and guard < 4000:
				guard += 1
				var i := _below(frontier.size())
				var cur := frontier[i]
				var grew := false
				for d: Vector2i in DIR4:
					var nb := _nb(cur, d)
					if nb >= 0 and not lake.has(nb) and zone[nb] == z and state[nb] == FREE \
							and not near_res[nb] and rng.randf() < 0.6:
						lake[nb] = true
						frontier.append(nb)
						grew = true
				if not grew:
					frontier.remove_at(i)
			# smooth: no single-cell spits, holes filled
			for pass_i in 2:
				for c: int in lake.keys():
					var wet := 0
					for d: Vector2i in DIR8:
						var nb := _nb(c, d)
						if nb >= 0 and lake.has(nb):
							wet += 1
					if wet <= 2:
						lake.erase(c)
			_tidy_water(lake)
			if lake.size() < 6:
				continue
			for c: int in lake:
				water[c] = 1
				state[c] = BLOCK
			# never cutting the zone in two
			var from := -1
			for c: int in zone_cells[z]:
				if state[c] == RES:
					from = c
					break
			var zc: Array[int] = []
			zc.assign(zone_cells[z])
			if from >= 0 and not _zone_whole(z, from, zc):
				for c: int in lake:
					water[c] = 0
					state[c] = FREE
				continue
			lakes += 1
			lake_cells += lake.size()
	log.append("lakes: %d of %d tried, %d cells" % [lakes, tried, lake_cells])
	var was_t := PackedInt32Array()
	was_t.resize(N)
	for c in N:
		was_t[c] = _terrain_at(c).unicode_at(0)
	_tidy_land()
	for c in N:  # (a kind drawn for one terrain means nothing on another)
		if drawn_kind.has(c) and _terrain_at(c).unicode_at(0) != was_t[c]:
			drawn_kind.erase(c)


func _place_link_guards() -> void:
	for l: Dictionary in links:
		var strength := int(l.strength)
		if strength == 0:
			continue
		var a := int(l.zones[0])
		var b := int(l.zones[1])
		var level := 0
		if strength > 0:
			level = [0, 2, 3, 4, 5][clampi(strength, 1, 4)]
		elif start[a] and start[b]:
			level = 5
		else:
			level = 2 + maxi(0, maxi(tier[a], tier[b]) - 1)
		_guard(_level(level), int(l.guard))


func _guard(level: int, cell: int) -> void:
	objects.append({"type": "stack", "tile": [cell % W, cell / W],
		"random_stack_id": STACK_CLASS_BASE + clampi(level, 1, 5),
		"_cells": [cell], "_removed": false, "_shape": {}, "_entries": []})
	guards[cell] = true


func _make_paths() -> void:
	var uses := PackedInt32Array()
	uses.resize(N)
	var pending: Array = []
	for z in items.size():
		for it: Dictionary in items[z]:
			var o: Dictionary = objects[int(it.object)]
			var path := _astar(z, hubs[z], it.entries)
			if path.is_empty():
				log.append("zone %d: left out %s (unreachable)" % [z, String(o.type)])
				o._removed = true
				for c: int in o._cells:
					state[c] = FREE
				continue
			for c: int in path:
				state[c] = RES
				if bias[c] == 0.0:
					bias[c] = 0.7
				uses[c] += 1
			if int(it.guard) > 0:
				pending.append({"cell": path.back(), "level": int(it.guard), "path": path,
					"entrance": bool(it.get("entrance", false)), "object": int(it.object)})
	var main := {}
	for p: Array in main_paths:
		for c: int in p:
			main[c] = true
	for town_hub: int in town_gates:
		main[town_hub] = true
	for p: Dictionary in pending:
		var cell := int(p.cell)
		var path: Array = p.path
		if bool(p.entrance) and (guards.has(cell) or main.has(cell)):
			# A mine's monsters stand by its entrance all the same: on a free
			# cell beside it (they guard the cells round them).
			var o: Dictionary = objects[int(p.object)]
			var shape: Dictionary = o._shape
			var act := _idx(int(o.tile[0]) + shape.actions[0].x, int(o.tile[1]) + shape.actions[0].y)
			cell = -1
			for d: Vector2i in DIR8:
				var nb := _nb(act, d)
				if nb >= 0 and not water[nb] and not guards.has(nb) and not main.has(nb) \
						and (state[nb] == FREE and not covered[nb] or state[nb] == RES):
					cell = nb
					if state[nb] == FREE:
						state[nb] = OCC
					break
			if cell >= 0:
				_guard(int(p.level), cell)
			continue
		if guards.has(cell) or main.has(cell) \
				or (uses[cell] > 1 and not bool(p.entrance)):
			cell = -1  # step back along the path to a cell only this path uses
			for i in range(path.size() - 1, 0, -1):
				var pc: int = path[i]
				if uses[pc] == 1 and not main.has(pc) and not guards.has(pc):
					cell = pc
					break
			if cell < 0:
				continue
		_guard(int(p.level), cell)
	for m: Dictionary in roamers:
		var c := int(m.cell)
		state[c] = OCC
		_guard(int(m.level), c)
	# No obstacle on a way (which leads to every object's door), nor on the
	# corners a way's diagonal step goes past (no step may cut a corner past
	# an obstacle). The rest beside a way or a building may take scenery, as
	# in the scenarios, where forests and ranges reach up to both.
	path_side.resize(N)
	path_side.fill(0)
	for c in N:
		if state[c] == OCC:
			path_side[c] = 1  # a pickup or a guard: its way to it is kept
		elif state[c] == RES:
			path_side[c] = 1
			for d: Vector2i in [Vector2i(1, 1), Vector2i(-1, 1), Vector2i(1, -1), Vector2i(-1, -1)]:
				var nb := _nb(c, d)
				if nb < 0 or (state[nb] != RES and state[nb] != OCC):
					continue
				for corner: Vector2i in [Vector2i(d.x, 0), Vector2i(0, d.y)]:
					var cc := _nb(c, corner)
					if cc >= 0:
						path_side[cc] = 1


# --- 7. obstacles -----------------------------------------------------------

## A stamp put down with its block cell `b` on `cell`. mode "wall": its blocked
## cells on walls; "open": on open ground away from the paths. Other cells it
## draws on must be open ground or wall, of its terrain, under no other stamp.
## HoMM1's scenery is drawn on its own ground, opaque: a stamp other than
## dirt's only fits where all around it is its terrain (or water, whose shore
## is drawn on the water), or its square shows. Dirt's fits anywhere, since
## every other terrain's border tiles fade into dirt.
func _ring_ok(st: Dictionary, ox: int, oy: int, t: String) -> bool:
	if t == "I":
		return true
	for v: Array in st.cells:
		for d: Vector2i in DIR8:
			var nb := _at(ox + int(v[0]) + d.x, oy + int(v[1]) + d.y)
			if nb < 0:
				continue
			var tn := _terrain_at(nb)
			if tn != t and tn != "W":
				return false
	return true


## A cell's kind as the scenarios know it (see RmgStamps.tiles), or -1 when
## it sets no condition on its neighbours (water, an object, another terrain
## than `t`, scenery no scenario has).
func _kind_at(c: int, t: String) -> int:
	if c < 0 or water[c] or _terrain_at(c) != t:
		return -1
	if covered[c]:
		if drawn_kind.has(c):
			return int(drawn_kind[c])
		var b := 0
		# (a drawn piece that blocks stays a WALL till _fill_walls: its
		# scenery_blocks entry tells it)
		if state[c] == BLOCK or (state[c] == WALL and scenery_blocks.has(c)):
			b = 2 if bool(scenery_blocks.get(c, false)) else 1
		var parts: Array = scenery_parts.get(c, [])
		var k := stamps.kind_of(t, parts, b)
		for other in [1, 2, 0]:  # what it looks like counts: blocked or not
			if k < 0:
				k = stamps.kind_of(t, parts, other)
		return k
	# bare ground (a block unseen too, and where an object stands: what is
	# drawn round it ends against it as against open ground)
	return stamps.kind_of(t, [], 0)


## The kind of each of a stamp's cells (cached on the stamp).
func _stamp_kinds(st: Dictionary, t: String) -> Dictionary:
	var ck := "_k" + t  # (a stamp may serve two terrains: kinds are each's own)
	if st.has(ck):
		return st[ck]
	var parts := {}
	for p: Dictionary in st.parts:
		var v := Vector2i(int(p.d[0]), int(p.d[1]))
		if not parts.has(v):
			parts[v] = []
		(parts[v] as Array).append(p)
	var blocks := {}
	for b: Array in st.blocks:
		blocks[Vector2i(int(b[0]), int(b[1]))] = 2 if int(b[2]) == 1 else 1
	var kinds := {}
	for v: Array in st.cells:
		var key := Vector2i(int(v[0]), int(v[1]))
		var k := stamps.kind_of(t, parts.get(key, []), int(blocks.get(key, 0)))
		for other in [1, 2, 0]:  # (as _kind_at reads it later)
			if k < 0:
				k = stamps.kind_of(t, parts.get(key, []), other)
		kinds[key] = k
	st[ck] = kinds
	return kinds


## Where a stamp's cell meets scenery already down, the two must meet so in
## some scenario (a mountain's edge piece goes with only certain others).
func _seams_ok(st: Dictionary, ox: int, oy: int, t: String) -> bool:
	var kinds := _stamp_kinds(st, t)
	for v: Vector2i in kinds:
		var k: int = kinds[v]
		if k < 0:
			continue
		for d: Vector2i in DIR4:
			var w := v + d
			if kinds.has(w):
				continue
			var kn := _kind_at(_at(ox + w.x, oy + w.y), t)
			if kn < 0:
				continue
			var ok := true
			match d:
				Vector2i(1, 0):
					ok = stamps.pair_ok(t, k, kn, true)
				Vector2i(-1, 0):
					ok = stamps.pair_ok(t, kn, k, true)
				Vector2i(0, 1):
					ok = stamps.pair_ok(t, k, kn, false)
				_:
					ok = stamps.pair_ok(t, kn, k, false)
			if not ok:
				return false
	return true


## The wall's gaps, and the open cells along it, filled a cell at a time
## with a kind that meets all four neighbours as in some scenario: mountain
## and forest pieces that carry on the masses beside them (blocking ones
## preferred in the wall, walkable ones beside it).
func _fill_gaps() -> void:
	var cells: Array[int] = []
	for c in N:
		if covered[c] or water[c]:
			continue
		if state[c] == WALL:
			cells.append(c)
		elif state[c] == FREE and not path_side[c]:
			for d: Vector2i in DIR8:
				var nb := _nb(c, d)
				if nb >= 0 and (state[nb] == WALL or (covered[nb] and state[nb] == BLOCK)):
					cells.append(c)
					break
	for pass_i in 3:
		_shuffle(cells)
		for c: int in cells:
			if covered[c]:
				continue
			var t := _terrain_at(c)
			var uniform := true
			for d: Vector2i in DIR8:
				var nb := _nb(c, d)
				if nb >= 0 and (water[nb] or _terrain_at(nb) != t):
					uniform = false
					break
			if not uniform:
				continue
			var wall := state[c] == WALL
			var fits := stamps.fits_between(t, _kind_at(_nb(c, Vector2i(-1, 0)), t),
				_kind_at(_nb(c, Vector2i(1, 0)), t), _kind_at(_nb(c, Vector2i(0, -1)), t),
				_kind_at(_nb(c, Vector2i(0, 1)), t))
			var empty := stamps.kind_of(t, [], 0)
			var total := 0.0
			var weights: Array[float] = []
			var options: Array[int] = []
			if not _mend_wfc.has(t):
				_mend_wfc[t] = RmgWfc.for_terrain(stamps, t)
			var gw: RmgWfc = _mend_wfc[t]
			var no_trees := gw != null and _trees_rare(t, gw)
			for k: int in fits:
				if k == empty:
					continue
				if no_trees and gw.mass[k] and not _is_mountain(t, k):
					continue
				var b := stamps.kind_block(t, k)
				if not wall and b > 0:
					continue
				var wgt := float(stamps.kind_count(t, k)) * (25.0 if wall and b > 0 else 1.0) \
					* _fresh(t, k, empty) * _mass_bias(t, k, gw)
				if gw != null:  # an odd meeting (seen once or twice) seldom
					var di := 0
					for dv: Vector2i in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
						var nc := _nb(c, dv)
						var kn := _kind_at(nc, t)
						# (bare wall beside it may still take a piece)
						var later := kn == empty and state[nc] == WALL and not covered[nc]
						if kn >= 0 and not later:
							var seen := gw.pair_seen(k, kn, di)
							if seen <= 0 and kn != empty:
								wgt = 0.0  # two pieces butted together cell by cell: a lattice
							wgt *= gw.meet_w(seen)
						di += 1
				if wgt <= 0.0:
					continue
				options.append(k)
				weights.append(wgt)
				total += wgt
			# Nothing worn out (a wagon a fourth time) starts here; a piece
			# that carries on one beside it still may.
			var carries := false   # a neighbour's piece goes on into this cell
			for d: Vector2i in DIR4:
				var nb := _nb(c, d)
				if nb >= 0 and covered[nb] and _seam_bad(nb):
					carries = true
					break
			if not carries:
				var keep_o: Array[int] = []
				var keep_w: Array[float] = []
				for i in options.size():
					if _fresh(t, options[i], empty) >= 0.1:
						keep_o.append(options[i])
						keep_w.append(weights[i])
				if keep_o.size() < options.size():
					options = keep_o
					weights = keep_w
					total = 0.0
					for wv: float in weights:
						total += wv
			if options.is_empty():
				continue
			if not wall and rng.randf() < 0.5:
				continue  # the open side only now and then
			var r := rng.randf() * total
			var pick := options[options.size() - 1]
			for i in options.size():
				r -= weights[i]
				if r < 0:
					pick = options[i]
					break
			var parts: Array = []
			for p: Dictionary in stamps.kind_parts(t, pick):
				var q := p.duplicate()
				q["d"] = [0, 0]
				parts.append(q)
			scenery_parts[c] = parts
			drawn_kind[c] = pick
			_used(t, pick)
			covered[c] = 1
			var blk := stamps.kind_block(t, pick)
			if blk > 0:
				state[c] = BLOCK
				scenery_blocks[c] = blk == 2


static var _stamp_ids := 0
var _seed_uses := {}

var _lone_at := PackedByteArray()  # cells of the one- and two-piece stamps

func _place_stamp(cell: int, mode: String, pool: Array, attempts: int, by_stamp := false) -> bool:
	if pool.is_empty():
		return false
	if _lone_at.size() != N:
		_lone_at.resize(N)
		_lone_at.fill(0)
	for attempt in attempts:
		var st: Dictionary = pool[_below(pool.size())]
		# (by_stamp: the same whole stamp at most twice, its pieces as often
		# as they come)
		if by_stamp:
			if not st.has("_id"):
				_stamp_ids += 1
				st["_id"] = _stamp_ids
			if int(_seed_uses.get(int(st._id), 0)) >= 2:
				continue
		elif not _stamp_fresh(st):
			continue
		var blocks: Array = st.blocks
		var bsel: Array = blocks[_below(blocks.size())]
		var ox := cell % W - int(bsel[0])
		var oy := cell / W - int(bsel[1])
		var t := _terrain_at(cell)
		var blocked := {}
		for b: Array in blocks:
			blocked[Vector2i(int(b[0]), int(b[1]))] = int(b[2])
		var fits := true
		for v: Array in st.cells:
			var c := _at(ox + int(v[0]), oy + int(v[1]))
			if c < 0 or covered[c] or _terrain_at(c) != t:
				fits = false
				break
			var s := state[c]
			if blocked.has(Vector2i(int(v[0]), int(v[1]))):
				# a wall's mass may spread onto the open ground beside it,
				# never by a path
				if mode == "wallfirst":
					if s != WALL and (s != FREE or water[c] or _near_res[c]):
						fits = false
				elif mode == "wall" and s != WALL and (s != FREE or path_side[c] or water[c]):
					fits = false
				elif mode != "wall" and (s != FREE or path_side[c] or water[c]):
					fits = false
			elif s != FREE and s != WALL:
				fits = false
			if not fits:
				break
		# A lone tree or rock does not stand right beside another: in rows
		# they make a lattice, not a forest.
		var lone := blocks.size() <= 2
		if fits and lone:
			for v: Array in st.cells:
				var c := _at(ox + int(v[0]), oy + int(v[1]))
				for d: Vector2i in DIR4:
					var nb := _nb(c, d)
					if nb >= 0 and _lone_at[nb]:
						fits = false
		if not fits or not _ring_ok(st, ox, oy, t) or not _seams_ok(st, ox, oy, t):
			continue
		if mode == "wallfirst" and not _zones_kept(st, ox, oy, blocked):
			continue
		for v: Array in st.cells:
			var c := _at(ox + int(v[0]), oy + int(v[1]))
			covered[c] = 1
			if lone:
				_lone_at[c] = 1
			var key := Vector2i(int(v[0]), int(v[1]))
			if blocked.has(key):
				state[c] = BLOCK
				scenery_blocks[c] = bool(scenery_blocks.get(c, false)) or blocked[key] == 1
		for p: Dictionary in st.parts:
			var c := _at(ox + int(p.d[0]), oy + int(p.d[1]))
			if not scenery_parts.has(c):
				scenery_parts[c] = []
			(scenery_parts[c] as Array).append(p)
		if not st.has("_arts"):
			st["_arts"] = _arts_of(st.parts)
		var m := false
		var tr := false
		for a: String in st["_arts"]:
			_art_uses[a] = int(_art_uses.get(a, 0)) + 1
			m = m or a.begins_with("mtn32/")
			tr = tr or a.begins_with("tree32/")
		var nb_cells: int = (st.cells as Array).size()
		if m:
			_mtn_n[t] = int(_mtn_n.get(t, 0)) + nb_cells
		elif tr:
			_tree_n[t] = int(_tree_n.get(t, 0)) + nb_cells
		if by_stamp:
			_seed_uses[int(st._id)] = int(_seed_uses.get(int(st._id), 0)) + 1
		if m or tr:
			_sig_uses[_stamp_sig(st)] = int(_sig_uses.get(_stamp_sig(st), 0)) + 1
		return true
	return false


## The same hill or grove (the same sprites, whichever scenario it came
## from) a few times a map at most: more, and the eye picks it out. (Lone
## trees and rocks are kept apart instead.)
const SAME_MASS := 4
var _sig_uses := {}

func _stamp_sig(st: Dictionary) -> String:
	if not st.has("_sig"):
		if not st.has("_arts"):
			st["_arts"] = _arts_of(st.parts)
		var arts: PackedStringArray = (st["_arts"] as PackedStringArray).duplicate()
		arts.sort()
		st["_sig"] = ",".join(arts)
	return st["_sig"]


## The same piece over and over looks made: each use of a piece of art makes
## what shows it less likely the next time (a scenario has the same wagon a
## few times a map, not dozens), whichever stamp or kind brings it.
var _art_uses := {}
var _kind_art := {}   # "t:k" -> its arts
func _arts_of(parts: Array) -> PackedStringArray:
	var out := PackedStringArray()
	for p: Dictionary in parts:
		var art := String(p.get("art", (p.get("frames", [""]) as Array)[0]))
		if not out.has(art):
			out.append(art)
	return out


func _penalty(arts: PackedStringArray, whole_stamp := false) -> float:
	# (forests and ranges are of the same tiles over and over in the
	# scenarios too: those only a little)
	var f := 1.0
	for a: String in arts:
		var u := float(_art_uses.get(a, 0))
		var mass := a.begins_with("tree32/") or a.begins_with("mtn32/")
		if not mass and u >= 5.0:
			return 1e-6  # (a piece seen five times is enough)
		# (a stamp is a whole grove or range: the same one soon shows)
		f = maxf(f, 1.0 + u / ((20.0 if whole_stamp else 300.0) if mass else 2.0))
	return 1.0 / (f * f)


func _kind_arts(t: String, k: int) -> PackedStringArray:
	var key := t + ":" + str(k)
	if not _kind_art.has(key):
		_kind_art[key] = _arts_of(stamps.kind_parts(t, k))
	return _kind_art[key]


## Whether a kind is a mountain piece (the scenarios have as much mountain
## as forest; left alone the drawing favours trees).
func _is_mountain(t: String, k: int) -> bool:
	for a: String in _kind_arts(t, k):
		if a.begins_with("mtn32/"):
			return true
	return false


## A piece other than a mountain's or a tree's that is not worn out yet.
func _fresh_enough(t: String, k: int, wfc: RmgWfc) -> bool:
	if _allow_worn or k == wfc.empty or wfc.mass[k]:
		return true
	for a: String in _kind_arts(t, k):
		if int(_art_uses.get(a, 0)) >= WORN_OUT:
			return false
	return true

const WORN_OUT := 12
var _allow_worn := false


## Every kind but those worn out (a sixth dune or rock: bare ground, opened
## after, rather than a lattice of them).
func _not_worn(t: String, wfc: RmgWfc) -> PackedInt64Array:
	var mask := wfc.all_kinds.duplicate()
	for k in wfc.k_count:
		if not _fresh_enough(t, k, wfc):
			mask[k >> 6] &= ~(1 << (k & 63))
	return mask


func _fresh(t: String, k: int, empty: int) -> float:
	if k == empty:
		return 1.0
	return _penalty(_kind_arts(t, k))


func _used(t: String, k: int) -> void:
	var m := false
	var tr := false
	for a: String in _kind_arts(t, k):
		_art_uses[a] = int(_art_uses.get(a, 0)) + 1
		m = m or a.begins_with("mtn32/")
		tr = tr or a.begins_with("tree32/")
	if m:
		_mtn_n[t] = int(_mtn_n.get(t, 0)) + 1
	elif tr:
		_tree_n[t] = int(_tree_n.get(t, 0)) + 1


# Mountain against forest pieces drawn so far, per terrain, and the share of
# mountain the scenarios have on that terrain.
var _mtn_n := {}
var _tree_n := {}
var _mtn_goal := {}
var _no_tree_mask := {}

func _want_mountains(t: String, wfc: RmgWfc) -> bool:
	if not _mtn_goal.has(t):
		var m := 0.0
		var tr := 0.0
		for k in wfc.k_count:
			if _is_mountain(t, k):
				m += wfc.counts[k]
			elif wfc.mass[k]:
				tr += wfc.counts[k]
		_mtn_goal[t] = m / maxf(1.0, m + tr)
	var have := float(_mtn_n.get(t, 0)) / maxf(1.0, float(_mtn_n.get(t, 0) + _tree_n.get(t, 0)))
	return have < float(_mtn_goal[t])


## A mass piece's pull: mountain or forest, whichever this terrain has less
## of so far than the scenarios have on it.
## A kind's count times how fresh it still is, and its mass bias, kept in
## `memo` for one solve.
func _kind_pull(memo: Dictionary, t: String, k: int, wfc: RmgWfc) -> Vector2:
	var v: Variant = memo.get(k)
	if v == null:
		v = Vector2(float(wfc.counts[k]) * _fresh(t, k, wfc.empty), _mass_bias(t, k, wfc))
		memo[k] = v
	return v


func _mass_bias(t: String, k: int, wfc: RmgWfc) -> float:
	if wfc == null or not wfc.mass[k]:
		return 1.0
	var want_m := _want_mountains(t, wfc)
	return (8.0 if want_m else 1.0) if _is_mountain(t, k) else (1.0 if want_m else 8.0)


## Whether the scenarios all but never put trees on this terrain (desert,
## lava): then none are drawn there at all.
func _trees_rare(t: String, wfc: RmgWfc) -> bool:
	_want_mountains(t, wfc)
	return float(_mtn_goal[t]) >= 0.8


var _mtn_mask := {}

## The mountain pieces.
func _mountain_mask(t: String, wfc: RmgWfc) -> PackedInt64Array:
	if not _mtn_mask.has(t):
		var mask := PackedInt64Array()
		mask.resize(wfc.words)
		for k in wfc.k_count:
			if _is_mountain(t, k):
				mask[k >> 6] |= 1 << (k & 63)
		_mtn_mask[t] = mask
	return _mtn_mask[t]


## Every kind but the forest pieces.
func _without_trees(t: String, wfc: RmgWfc) -> PackedInt64Array:
	if not _no_tree_mask.has(t):
		var mask := wfc.all_kinds.duplicate()
		for k in wfc.k_count:
			if wfc.mass[k] and not _is_mountain(t, k):
				mask[k >> 6] &= ~(1 << (k & 63))
		_no_tree_mask[t] = mask
	return _no_tree_mask[t]


func _stamp_fresh(st: Dictionary) -> bool:
	if not st.has("_arts"):
		st["_arts"] = _arts_of(st.parts)
	if (st.cells as Array).size() >= 3 and int(_sig_uses.get(_stamp_sig(st), 0)) >= SAME_MASS:
		return false
	return rng.randf() < _penalty(st["_arts"], true)


var _pool_cache := {}
func _pools_at(c: int) -> Dictionary:
	var t := _terrain_at(c)
	if not _pool_cache.has(t):
		_pool_cache[t] = _pools(t)
	return _pool_cache[t]


func _pools(t: String) -> Dictionary:
	var all: Array = stamps.obstacles.get(t, [])
	var small: Array = []
	for st: Dictionary in all:
		if (st.blocks as Array).size() <= 2:
			small.append(st)
	var mtn: Array = []
	for st: Dictionary in all:
		for p: Dictionary in st.parts:
			if String(p.get("art", "")).begins_with("mtn32/"):
				mtn.append(st)
				break
	var no_tree := func(arr: Array) -> Array:
		var out: Array = []
		for st: Dictionary in arr:
			var tree := false
			for p: Dictionary in st.parts:
				if String(p.get("art", "")).begins_with("tree32/"):
					tree = true
					break
			if not tree:
				out.append(st)
		return out
	var trees: Array = []
	for st: Dictionary in all:
		for p: Dictionary in st.parts:
			if String(p.get("art", "")).begins_with("tree32/"):
				trees.append(st)
				break
	return {"all": all, "small": small, "mtn": mtn, "trees": trees, "all_nt": no_tree.call(all),
		"small_nt": no_tree.call(small)}


## A pool of stamps, without groves where the scenarios have next to none.
func _pk(p: Dictionary, name: String, t: String) -> Array:
	if not _mend_wfc.has(t):
		_mend_wfc[t] = RmgWfc.for_terrain(stamps, t)
	var wt: RmgWfc = _mend_wfc[t]
	if wt != null and _trees_rare(t, wt):
		return p[name + "_nt"]
	return p[name]


## The walls drawn whole first, by RmgWfc: in windows of some ninety cells
## along them (each overlapping the ones before), the wall cells and the open
## cells two deep beside them, wherever all round is one terrain; the wall
## cells mountain and forest pieces mostly. Each piece meets all round it as
## in some scenario (or two finished edges meet), what lies outside the
## window too, so no range is cut off square. A window that cannot be drawn
## so (paths and terrain edges press on it) is left to the stamps below,
## whole masses lifted off the scenarios; _mend_seams redraws what is left.
const WFC_WINDOW := 90
var _wfc_pending := PackedByteArray()   # wall cells no window has taken yet
var _wfc_orig := {}                      # cell -> its state before a window drew it
var _wfc_open := PackedByteArray()       # cells that must stay walkable

## The walls drawn first with whole ranges and groves lifted off the
## scenarios (finished all round as they are there), their blocked cells on
## the wall or on the open ground beside it, never by a passage nor cutting
## a zone in two; their slopes and the crowns of their trees spread onto the
## open ground. RmgWfc then draws only what is left between them.
var _near_res := PackedByteArray()
var _zc_cache := {}

func _stamp_walls() -> void:
	if path_side.size() != N:
		path_side.resize(N)
		path_side.fill(0)
	_near_res.resize(N)
	_near_res.fill(0)
	_zc_cache = {}
	for c in N:
		if state[c] == RES:
			for dy in range(-2, 3):
				for dx in range(-2, 3):
					var nb := _at(c % W + dx, c / W + dy)
					if nb >= 0:
						_near_res[nb] = 1
		if zone[c] >= 0 and not water[c]:
			if not _zc_cache.has(zone[c]):
				var zc: Array[int] = []
				_zc_cache[zone[c]] = zc
			(_zc_cache[zone[c]] as Array[int]).append(c)
	var walls: Array[int] = []
	for c in N:
		if state[c] == WALL and not covered[c] and not water[c]:
			walls.append(c)
	_shuffle(walls)
	var placed := 0
	for c: int in walls:
		if state[c] != WALL or covered[c] or rng.randf() > WALL_STAMPS:
			continue
		var t := _terrain_at(c)
		var p := _pools_at(c)
		if not _mend_wfc.has(t):
			_mend_wfc[t] = RmgWfc.for_terrain(stamps, t)
		var wt: RmgWfc = _mend_wfc[t]
		var pool: Array = _pk(p, "all", t)
		if wt != null and _want_mountains(t, wt) and not (p.mtn as Array).is_empty():
			pool = p.mtn
		elif wt != null and not (p.trees as Array).is_empty() and not _trees_rare(t, wt):
			pool = p.trees
		var big: Array = []
		for st: Dictionary in pool:
			if (st.blocks as Array).size() > 2:
				big.append(st)
		if _place_stamp(c, "wallfirst", big, 6):
			placed += 1
	log.append("walls set with whole ranges and groves first: %d" % placed)


## Every zone a stamp's blocked cells would fall in stays one piece.
func _zones_kept(st: Dictionary, ox: int, oy: int, blocked: Dictionary) -> bool:
	var was: Array[int] = []
	for key: Vector2i in blocked:
		var c := _at(ox + key.x, oy + key.y)
		if c >= 0 and state[c] == FREE:
			was.append(c)
	if was.is_empty():
		return true
	for c: int in was:
		state[c] = BLOCK
	var ok := true
	var zones := {}
	for c: int in was:
		zones[zone[c]] = true
	for z: int in zones:
		var zc: Array[int] = _zc_cache.get(z, [] as Array[int])
		var from := -1
		for c: int in zc:
			if state[c] == FREE:
				from = c
				break
		if from >= 0 and not _zone_whole(z, from, zc):
			ok = false
			break
	for c: int in was:
		state[c] = FREE
	return ok


func _wfc_walls() -> void:
	var solvers := {}
	_wfc_orig = {}
	# Drawn before the towns, objects and ways are: only the passages' cells
	# (and what is next to them) are kept clear.
	_wfc_open = PackedByteArray()
	_wfc_open.resize(N)
	for c in N:
		if state[c] == RES:
			for d: Vector2i in DIR8:
				var nb := _nb(c, d)
				if nb >= 0:
					_wfc_open[nb] = 1
	_wfc_pending.resize(N)
	_wfc_pending.fill(0)
	var in_region := _wfc_pending
	var region: Array[int] = []
	for c in N:
		if covered[c] or water[c]:
			continue
		var wall := state[c] == WALL
		var margin := false
		if not wall and state[c] == FREE and W > 36:
			# (a small map's towns need every open cell: walls alone there)
			# two cells out: a mountain's upper pieces stand above its foot
			for dy in range(-MARGIN, MARGIN + 1):
				for dx in range(-MARGIN, MARGIN + 1):
					var nb := _at(c % W + dx, c / W + dy)
					if nb >= 0 and state[nb] == WALL:
						margin = true
		if not wall and not margin:
			continue
		var t := _terrain_at(c)
		var uniform := true
		for d: Vector2i in DIR8:
			var nb := _nb(c, d)
			if nb >= 0 and (water[nb] or _terrain_at(nb) != t):
				uniform = false
				break
		if uniform:
			in_region[c] = 1
			region.append(c)
	var done := PackedByteArray()
	done.resize(N)
	var solved := 0
	var failed_windows := 0
	var closed_windows := 0
	var drawn_windows := 0
	var windows := 0
	# A window that cannot be drawn is tried again in smaller pieces: one
	# awkward spot then costs a few cells, not the whole stretch.
	var small := PackedByteArray()
	small.resize(N)
	var ri := 0
	while ri < region.size():
		var start_cell: int = region[ri]
		ri += 1
		if done[start_cell]:
			continue
		var cap := WFC_WINDOW / 3 if small[start_cell] else WFC_WINDOW
		var t := _terrain_at(start_cell)
		if not solvers.has(t):
			solvers[t] = RmgWfc.for_terrain(stamps, t)
		var wfc: RmgWfc = solvers[t]
		# A window: the next cells of this stretch, breadth first.
		var cells: Array[int] = [start_cell]
		var local := {start_cell: 0}
		done[start_cell] = 1
		in_region[start_cell] = 0
		var head := 0
		while head < cells.size() and cells.size() < cap:
			var cur := cells[head]
			head += 1
			for d: Vector2i in DIR8:
				var nb := _nb(cur, d)
				if nb >= 0 and in_region[nb] and not done[nb] and _terrain_at(nb) == t:
					done[nb] = 1
					in_region[nb] = 0
					local[nb] = cells.size()
					cells.append(nb)
					if cells.size() >= cap:
						break
		if wfc == null or wfc.empty < 0:
			continue
		# Windows overlap: what earlier ones drew within two cells of this one
		# is drawn again with it, so the two meet as a scenario would have it
		# (within four, if two would not do).
		var base_cells := cells.duplicate()
		var base_local := local.duplicate()
		var reopen: Array[int] = []
		var saved := {}
		var kinds := PackedInt32Array()
		var n := 0
		windows += 1
		for rr: int in [2, 4]:
			cells = base_cells.duplicate()
			local = base_local.duplicate()
			reopen = []
			for c: int in base_cells:
				for dy in range(-rr, rr + 1):
					for dx in range(-rr, rr + 1):
						var nb := _at(c % W + dx, c / W + dy)
						if nb >= 0 and _wfc_orig.has(nb) and not local.has(nb) and _terrain_at(nb) == t:
							local[nb] = -1
							reopen.append(nb)
			for c: int in reopen:
				local[c] = cells.size()
				cells.append(c)
			saved = {}
			for c: int in reopen:
				saved[c] = [state[c], covered[c], scenery_parts.get(c), scenery_blocks.get(c), drawn_kind.get(c)]
				drawn_kind.erase(c)
				state[c] = int(_wfc_orig[c])
				covered[c] = 0
				scenery_parts.erase(c)
				scenery_blocks.erase(c)
			n = cells.size()
			if _want_mountains(t, wfc):
				kinds = _wfc_window(wfc, cells, local, t, true)
			# (each time bare ground a little less unwelcome: a thinner range
			# that meets all round beats a bare wall its neighbours end against)
			for bare_w: float in [1e-7, 2.0]:
				if not kinds.is_empty() or (bare_w > 1e-7 and wfc.start_failed):
					break
				# (a desert range may have its palms here, among the rocks, as
				# the scenarios' have them)
				kinds = _wfc_window(wfc, cells, local, t, false, bare_w, 1 if _want_mountains(t, wfc) else 2)
			if not kinds.is_empty() or rr == 4:
				break
			for c: int in reopen:  # put back what the earlier windows drew
				var sv: Array = saved[c]
				state[c] = int(sv[0])
				covered[c] = int(sv[1])
				if sv[2] != null:
					scenery_parts[c] = sv[2]
				if sv[3] != null:
					scenery_blocks[c] = sv[3]
				if sv[4] != null:
					drawn_kind[c] = sv[4]
		if not kinds.is_empty():
			drawn_windows += 1
		var retry_small: bool = kinds.is_empty() and cells.size() > reopen.size() + 12 and not small[start_cell]
		if retry_small:
			for c: int in cells:
				if not reopen.has(c):
					small[c] = 1
					done[c] = 0
					in_region[c] = 1
					region.append(c)
		if kinds.is_empty() and not retry_small and not reopen.is_empty():
			# This stretch stays bare: what the earlier windows drew next to it
			# is drawn again (a wide band of it) to end against it, not to run
			# on into it.
			var more: Array[int] = []
			for c: int in base_cells:
				for dy in range(-8, 9):
					for dx in range(-8, 9):
						var nb := _at(c % W + dx, c / W + dy)
						if nb >= 0 and _wfc_orig.has(nb) and not local.has(nb) and _terrain_at(nb) == t:
							local[nb] = -1
							more.append(nb)
			for c: int in more:
				saved[c] = [state[c], covered[c], scenery_parts.get(c), scenery_blocks.get(c), drawn_kind.get(c)]
				drawn_kind.erase(c)
				state[c] = int(_wfc_orig[c])
				covered[c] = 0
				scenery_parts.erase(c)
				scenery_blocks.erase(c)
			reopen.append_array(more)
			var rim_local := {}
			for c: int in reopen:
				rim_local[c] = rim_local.size()
			var rim_kinds := PackedInt32Array()
			for bare_w: float in [1e-7, 2.0]:
				if rim_kinds.is_empty() and not (bare_w > 1e-7 and wfc.start_failed):
					rim_kinds = _wfc_window(wfc, reopen, rim_local, t, false, bare_w,
						1 if _want_mountains(t, wfc) else 2)
			if not rim_kinds.is_empty():
				closed_windows += 1
				cells = reopen
				n = cells.size()
				kinds = rim_kinds
		if kinds.is_empty():
			failed_windows += 1
			for c: int in reopen:  # put back what the earlier windows drew
				var sv: Array = saved[c]
				state[c] = int(sv[0])
				covered[c] = int(sv[1])
				if sv[2] != null:
					scenery_parts[c] = sv[2]
				if sv[3] != null:
					scenery_blocks[c] = sv[3]
				if sv[4] != null:
					drawn_kind[c] = sv[4]
			continue
		for i in n:
			var k := kinds[i]
			var c := cells[i]
			if not _wfc_orig.has(c):
				_wfc_orig[c] = state[c]
			if k == wfc.empty:
				continue
			var parts: Array = []
			for p: Dictionary in stamps.kind_parts(t, k):
				var q := p.duplicate()
				q["d"] = [0, 0]
				parts.append(q)
			scenery_parts[c] = parts
			drawn_kind[c] = k
			_used(t, k)
			covered[c] = 1
			if wfc.blocks[k] > 0:
				# a wall till _fill_walls turns it to BLOCK: objects may stand
				# beside a wall, not beside a block
				state[c] = WALL
				scenery_blocks[c] = wfc.blocks[k] == 2
			solved += 1
	log.append("walls drawn: %d cells; %d of %d windows as ranges, %d left to stamps (%d closed round)" % [solved,
		drawn_windows, windows, failed_windows, closed_windows])


## One window drawn: every wall cell a blocking piece (mountain and forest
## first), the cells beside it bare ground mostly; what lies outside and is
## settled already holds its neighbours to the scenarios' seams.
func _wfc_window(wfc: RmgWfc, cells: Array[int], local: Dictionary, t: String,
		mountains := false, bare_w := 1e-7, family := 0) -> PackedInt32Array:
	var dirs := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
	var n := cells.size()
	var nbs := PackedInt32Array()
	nbs.resize(n * 4)
	var dom := PackedInt64Array()
	dom.resize(n * wfc.words)
	var is_wall := PackedByteArray()
	is_wall.resize(n)
	for i in n:
		var c := cells[i]
		is_wall[i] = 1 if state[c] == WALL else 0
		# A wall cell takes any piece, bare ground at the very last (it is
		# blocked all the same, whatever shows on it). The open side may take
		# a blocking piece too (a range spreads where it will), if not as
		# gladly; never beside a passage.
		var start_set: PackedInt64Array = wfc.all_kinds if is_wall[i] \
			else (wfc.all_open if _wfc_open[c] else wfc.all_kinds)
		var no_trees := _without_trees(t, wfc)
		for wi in wfc.words:
			dom[i * wfc.words + wi] = start_set[wi] & (no_trees[wi] if mountains and is_wall[i] else -1)
		for di in 4:
			var nb := _nb(c, dirs[di])
			if nb >= 0 and local.has(nb):
				nbs[i * 4 + di] = int(local[nb])
				continue
			nbs[i * 4 + di] = -1
			if nb >= 0 and _wfc_pending[nb]:
				continue  # a later window's: it meets this one then
			# anything else stays as it is now (bare ground mostly)
			var kn := _kind_at(nb, t)
			if kn < 0:
				continue
			var allowed := wfc.beside(kn, di)
			var any := false
			for wi in wfc.words:
				if dom[i * wfc.words + wi] & allowed[wi] != 0:
					any = true
			for wi in wfc.words:
				dom[i * wfc.words + wi] &= allowed[wi]
			if not any:
				wfc.start_failed = true
				return PackedInt32Array()
	# One stretch is one range: mountains or forest (family 1 or 2), the other
	# only where nothing else will fit. Mixed, the two lie in layers, each
	# finished along a straight line against the next.
	var mm := _mountain_mask(t, wfc)
	var memo := {}  # (each kind's pull is the same all through one solve)
	var weight := func(i: int, k: int) -> float:
		var pv := _kind_pull(memo, t, k, wfc)
		var w := pv.x
		if family != 0 and wfc.mass[k] \
				and ((mm[k >> 6] >> (k & 63)) & 1 == 1) != (family == 1):
			w *= 0.01
		if is_wall[i]:
			# Ranges: mountain and forest pieces far before odd rocks and
			# flowers, which fill in only where nothing else will do.
			if k == wfc.empty:
				return w * bare_w
			# ranges of mountains and forests, not rows of lone trees
			# (its walkable pieces as gladly as the blocking: a wall one cell
			# thick still blocks, being drawn so, and _open_tops opens what
			# joins no zone to another)
			return w * (12.0 if wfc.mass[k] else 0.1) \
				* (0.05 if wfc.whole[k] else 1.0) * pv.y
		if wfc.blocks[k] > 0:
			return w * 0.1
		# a range's slopes and the crowns of its trees spread onto the open
		# ground beside it, as in the scenarios (it stays walkable)
		return w * (OPEN_BARE if k == wfc.empty else (OPEN_MASS if wfc.mass[k] else 1.0))
	var pos: Array[Vector2i] = []
	for c: int in cells:
		pos.append(Vector2i(c % W, c / W))
	wfc.vary = 0.3
	var res := wfc.solve(n, nbs, dom, weight, rng, pos, 8, is_wall)
	wfc.vary = 1.0
	return res


## A sawmill stands by a forest and an ore pit by a range, as in the
## scenarios: a grove or a range (whole, lifted off them) is set beside each,
## on open ground off the ways.
func _mine_scenery() -> void:
	var dressed := 0
	for o: Dictionary in objects:
		if o._removed or String(o.type) != "mine" or not (String(o.get("res", "")) in ["wood", "ore"]):
			continue
		var own: Array = o._cells
		var t := _terrain_at(int(own[0]))
		var pools := _pools_at(int(own[0]))
		var pool: Array = pools.trees if String(o.res) == "wood" else pools.mtn
		if not _mend_wfc.has(t):
			_mend_wfc[t] = RmgWfc.for_terrain(stamps, t)
		var wt: RmgWfc = _mend_wfc[t]
		if pool.is_empty() or (String(o.res) == "wood" and wt != null and _trees_rare(t, wt)):
			continue
		var near: Array[int] = []
		for c0: int in own:
			for dy in range(-4, 5):
				for dx in range(-4, 5):
					if maxi(absi(dx), absi(dy)) < 2:
						continue
					var c := _at(c0 % W + dx, c0 / W + dy)
					if c >= 0 and state[c] == FREE and not covered[c] and not path_side[c] \
							and not water[c] and zone[c] == zone[int(own[0])] and _terrain_at(c) == t:
						near.append(c)
		_shuffle(near)
		var placed := 0
		for c: int in near:
			if placed >= 2:
				break
			if state[c] == FREE and not covered[c] and _place_stamp(c, "open", pool, 6):
				placed += 1
		if placed > 0:
			dressed += 1
	log.append("mines given a forest or range beside: %d" % dressed)


func _fill_walls() -> void:
	var walls: Array[int] = []
	for c in N:
		if state[c] == WALL:
			walls.append(c)
	_shuffle(walls)
	var pools := {}
	for c: int in walls:
		if state[c] != WALL:
			continue
		var t := _terrain_at(c)
		if not pools.has(t):
			pools[t] = _pools(t)
		var p: Dictionary = pools[t]
		# ranges first where the terrain wants more mountain
		if not _mend_wfc.has(t):
			_mend_wfc[t] = RmgWfc.for_terrain(stamps, t)
		var wt: RmgWfc = _mend_wfc[t]
		if wt != null and _want_mountains(t, wt) and _place_stamp(c, "wall", p.mtn, 8):
			continue
		if not _place_stamp(c, "wall", _pk(p, "all", t), 8):
			_place_stamp(c, "wall", _pk(p, "small", t), 16)
	for c: int in walls:  # a second, more patient pass for the gaps
		if state[c] == WALL and not covered[c]:
			var t := _terrain_at(c)
			_place_stamp(c, "wall", _pk(pools[t], "small", t), 48)
	_fill_gaps()
	# A wall cell a stamp draws on but does not block is blocked now (it looks
	# like the obstacle). A bare one that touches another zone's ground is
	# blocked unseen, so no hero slips between zones there; any other is open.
	var bare := 0
	for c in N:
		if state[c] == WALL and covered[c]:
			state[c] = BLOCK
			scenery_blocks[c] = bool(scenery_blocks.get(c, false))
	var seal: Array[int] = []
	for c in N:
		if state[c] != WALL:
			continue
		var touches := false
		for d: Vector2i in DIR8:
			var nb := _nb(c, d)
			if nb >= 0 and not water[nb] and zone[nb] != zone[c] and state[nb] != BLOCK:
				touches = true
				break
		if touches:
			seal.append(c)
		bare += 1
	for c: int in seal:
		state[c] = BLOCK
		scenery_blocks[c] = false
	for c in N:
		if state[c] == WALL:
			state[c] = FREE
	if bare > 0:
		log.append("%d wall cells bare, %d of them blocked unseen" % [bare, seal.size()])


## Whether cell c meets each of its four neighbours as in some scenario.
func _seam_bad(c: int) -> bool:
	if c < 0 or water[c]:
		return false
	var t := _terrain_at(c)
	var k := _kind_at(c, t)
	if k < 0:
		return false
	for d: Vector2i in DIR4:
		var nb := _nb(c, d)
		var kn := _kind_at(nb, t)
		if kn < 0:
			continue
		var ok := true
		match d:
			Vector2i(1, 0):
				ok = stamps.pair_ok(t, k, kn, true)
			Vector2i(-1, 0):
				ok = stamps.pair_ok(t, kn, k, true)
			Vector2i(0, 1):
				ok = stamps.pair_ok(t, k, kn, false)
			_:
				ok = stamps.pair_ok(t, kn, k, false)
		if not ok:
			return true
	return false


## Where a mountain or forest piece meets a cell it does not go with in any
## scenario (its range cut off square, where a window or stamp ran out), the
## patch around it is drawn again by RmgWfc, held to what lies around the
## patch: open ground takes only pieces one can walk over, and a blocked cell
## stays blocked, whatever is drawn on it. A patch that cannot be drawn is
## tried again wider.
var _mend_wfc := {}
func _mend_seams() -> void:
	var mended := 0
	var left := 0
	for pass_i in 4:
		var bad: Array[int] = []
		for c in N:
			if _seam_bad(c):
				bad.append(c)
		left = bad.size()
		if bad.is_empty():
			break
		_shuffle(bad)
		var radius := 2 + pass_i
		for c: int in bad:
			if not _seam_bad(c):
				continue  # an earlier patch took it
			if _mend_patch(c, radius):
				mended += 1
	left = 0
	for c in N:
		if _seam_bad(c):
			left += 1
	log.append("seams mended: %d patches, %d cells still odd" % [mended, left])


## Blocked land with nothing drawn on it (a wall's seal, or a seam left bare
## beside another terrain) shows as open ground a hero cannot cross. Draw
## blocking scenery there, finished on every side that faces another
## terrain, water or open ground: each run of such cells at once, else cell
## by cell.
var _held := {}

func _dress_bare() -> void:
	var held := {}
	for o: Dictionary in objects:
		if not o._removed:
			for c: int in o._cells:
				held[c] = true
	_held = held
	var bare := {}
	for c in N:
		if state[c] == BLOCK and not water[c] and not covered[c] and not held.has(c):
			bare[c] = true
	var before := bare.size()
	var done := {}
	for c0: int in bare.keys():
		if done.has(c0):
			continue
		var t := _terrain_at(c0)
		var run: Array[int] = [c0]
		done[c0] = true
		var head := 0
		while head < run.size():
			var cur: int = run[head]
			head += 1
			for d: Vector2i in DIR4:
				var nb := _nb(cur, d)
				if nb >= 0 and bare.has(nb) and not done.has(nb) and _terrain_at(nb) == t:
					done[nb] = true
					run.append(nb)
		for from in range(0, run.size(), 120):
			var part: Array[int] = run.slice(from, from + 120)
			var wd: RmgWfc = _mend_wfc.get(t)
			if wd != null and _want_mountains(t, wd) and _dress_cells(part, t, false, true):
				continue
			var rare := wd != null and _trees_rare(t, wd)
			if not _dress_cells(part, t, false, rare):
				for c: int in part:
					# (one cell drawn alone is a scrap: where it may be opened,
					# it is, below)
					if not covered[c] and not _open_safe(c) and not _dress_cells([c], t, false, rare) \
							and not _dress_cells([c], t, true, rare):
						for r in [1, 2, 3]:
							if covered[c] or _mend_patch(c, r, true):
								break
	# What will not take scenery so is opened where that joins nothing new:
	# every walkable cell round it lies in its own zone; else it takes
	# whatever will do, a dune or rock seen often already as well.
	var left := 0
	var opened := 0
	for c: int in bare:
		if covered[c]:
			continue
		if _open_safe(c):
			state[c] = FREE
			scenery_blocks.erase(c)
			opened += 1
			continue
		_allow_worn = true
		var t := _terrain_at(c)
		var wd: RmgWfc = _mend_wfc.get(t)
		var rare := wd != null and _trees_rare(t, wd)
		if not _dress_cells([c], t, false, rare) and not _dress_cells([c], t, true, rare):
			for r in [1, 2, 3]:
				if covered[c] or _mend_patch(c, r, true):
					break
		_allow_worn = false
		if not covered[c]:
			left += 1
	log.append("bare blocks dressed: %d of %d, %d opened, %d left" % [before - left - opened, before, opened, left])


## Every walkable cell round c lies in its own zone: opening it joins none.
func _open_safe(c: int) -> bool:
	for d: Vector2i in DIR8:
		var nb := _nb(c, d)
		if nb >= 0 and not water[nb] and _walkable(nb) and zone[nb] != zone[c]:
			return false
	return true


## A mountain piece with no other round it is a scrap of a range (the
## scenarios have none): it goes. A blocked cell so left bare is drawn again
## with the bare blocks, or (after them) opened where that joins nothing.
func _drop_lone() -> void:
	var mtn := PackedByteArray()
	mtn.resize(N)
	for c: int in scenery_parts:
		for p: Dictionary in scenery_parts[c]:
			if String(p.get("art", "")).begins_with("mtn32/"):
				mtn[c] = 1
				break
	var dropped := 0
	for c in N:
		if not mtn[c] or _held.has(c):
			continue
		var alone := true
		for d: Vector2i in DIR8:
			var nb := _nb(c, d)
			if nb >= 0 and mtn[nb]:
				alone = false
				break
		if not alone:
			continue
		var after_dress := not _held.is_empty()
		if after_dress and state[c] == BLOCK:
			# opened where that joins nothing; else it stays (no unseen wall)
			var safe := true
			for d: Vector2i in DIR8:
				var nb := _nb(c, d)
				if nb >= 0 and not water[nb] and _walkable(nb) and zone[nb] != zone[c]:
					safe = false
					break
			if not safe:
				continue
			state[c] = FREE
			scenery_blocks.erase(c)
		elif state[c] == BLOCK:
			scenery_blocks[c] = false  # drawn again with the bare blocks
		covered[c] = 0
		scenery_parts.erase(c)
		drawn_kind.erase(c)
		dropped += 1
	log.append("lone mountain scraps dropped: %d" % dropped)


## A wall is blocked whole while it is drawn; but much of what shows on it
## (a mountain's upper slopes, the crowns of trees) the scenarios let one walk
## over. Such cells are opened where that joins no zone to another: every
## walkable cell round one lies in its own zone.
func _open_tops() -> void:
	var opened := 0
	for c in N:
		if state[c] != BLOCK or water[c] or not covered[c] or _held.has(c):
			continue
		var t := _terrain_at(c)
		var parts: Array = scenery_parts.get(c, [])
		if parts.is_empty():
			continue
		var k0 := stamps.kind_of(t, parts, 0)
		if k0 < 0:
			continue
		var blocked_n := 0
		for b in [1, 2]:
			var kb := stamps.kind_of(t, parts, b)
			if kb >= 0:
				blocked_n += stamps.kind_count(t, kb)
		if stamps.kind_count(t, k0) <= blocked_n:
			continue
		var safe := true
		for d: Vector2i in DIR8:
			var nb := _nb(c, d)
			if nb >= 0 and not water[nb] and _walkable(nb) and zone[nb] != zone[c]:
				safe = false
				break
		if not safe:
			continue
		state[c] = FREE
		scenery_blocks.erase(c)
		drawn_kind[c] = k0
		opened += 1
	log.append("walkable tops opened: %d" % opened)


func _dress_cells(run: Array[int], t: String, redraw := false, mountains := false) -> bool:
	if not _mend_wfc.has(t):
		_mend_wfc[t] = RmgWfc.for_terrain(stamps, t)
	var wfc: RmgWfc = _mend_wfc[t]
	if wfc == null or wfc.empty < 0:
		return false
	# the run, and round it the open ground off the ways, which may take the
	# walkable rest of a piece (a tree's crown, a mountain's foot)
	var cells: Array[int] = run.duplicate()
	var local := {}
	for i in run.size():
		local[run[i]] = i
	# the drawn blocks beside it may be drawn again (one may end just there)
	for i in (run.size() if redraw else 0):
		for d: Vector2i in DIR4:
			var nb := _nb(run[i], d)
			if nb >= 0 and not local.has(nb) and state[nb] == BLOCK and covered[nb] \
					and not _held.has(nb) and not water[nb] and _terrain_at(nb) == t:
				local[nb] = cells.size()
				cells.append(nb)
	var core := cells.size()
	for ring in 2:
		var upto := cells.size()
		for i in upto:
			for d: Vector2i in DIR4:
				var nb := _nb(cells[i], d)
				if nb >= 0 and not local.has(nb) and state[nb] == FREE and not covered[nb] \
						and not water[nb] and _terrain_at(nb) == t:
					local[nb] = cells.size()
					cells.append(nb)
	var n := cells.size()
	var dirs := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
	var blocking := PackedInt64Array()
	blocking.resize(wfc.words)
	for k in wfc.k_count:
		if wfc.blocks[k] > 0:
			blocking[k >> 6] |= 1 << (k & 63)
	var nbs := PackedInt32Array()
	nbs.resize(n * 4)
	var dom := PackedInt64Array()
	dom.resize(n * wfc.words)
	var fresh_set := _not_worn(t, wfc)
	for i in n:
		var c := cells[i]
		var start_set: PackedInt64Array = blocking if i < core else \
			(wfc.all_kinds if not path_side[c] else wfc.all_open)
		var no_trees := _without_trees(t, wfc)
		for wi in wfc.words:
			dom[i * wfc.words + wi] = start_set[wi] & (no_trees[wi] if mountains else -1) & fresh_set[wi]
		for di in 4:
			var nb := _nb(c, dirs[di])
			if nb >= 0 and local.has(nb):
				nbs[i * 4 + di] = int(local[nb])
				continue
			nbs[i * 4 + di] = -1
			# (an object's cells hold nothing to; bare blocks are bare ground)
			if nb < 0 or _held.has(nb):
				continue
			var kn := _kind_at(nb, t)
			if kn < 0:
				kn = wfc.empty  # another terrain or water: end finished
			var allowed := wfc.beside(kn, di)
			var any := false
			for wi in wfc.words:
				dom[i * wfc.words + wi] &= allowed[wi]
				if dom[i * wfc.words + wi] != 0:
					any = true
			if not any:
				return false
	var memo := {}  # (each kind's pull is the same all through one solve)
	var weight := func(i: int, k: int) -> float:
		var pv := _kind_pull(memo, t, k, wfc)
		var w := pv.x
		if i >= core:
			return w * (20.0 if k == wfc.empty else (12.0 if wfc.mass[k] else 0.05))
		return w * (12.0 if wfc.mass[k] else 0.05) * pv.y \
			* (0.3 if wfc.whole[k] else 1.0)
	var pos: Array[Vector2i] = []
	for c: int in cells:
		pos.append(Vector2i(c % W, c / W))
	var kinds := wfc.solve(n, nbs, dom, weight, rng, pos, 8)
	if kinds.is_empty():
		return false
	for i in n:
		var k := kinds[i]
		var c := cells[i]
		if k == wfc.empty:
			continue
		var parts: Array = []
		for p: Dictionary in stamps.kind_parts(t, k):
			var q := p.duplicate()
			q["d"] = [0, 0]
			parts.append(q)
		scenery_parts[c] = parts
		drawn_kind[c] = k
		_used(t, k)
		covered[c] = 1
		if i < core or wfc.blocks[k] > 0:
			state[c] = BLOCK
			scenery_blocks[c] = wfc.blocks[k] == 2
	return true


## A cell a patch may draw again: 0 no (water, another terrain, an object),
## 1 only as bare ground (beside another terrain, where scenery shows its
## square), 2 yes.
func _redrawable(c: int, t: String) -> int:
	if c < 0 or water[c] or _terrain_at(c) != t or state[c] == OCC:
		return 0
	for d: Vector2i in DIR8:
		var nb := _nb(c, d)
		if nb >= 0 and (water[nb] or _terrain_at(nb) != t):
			return 1
	return 2


func _mend_patch(at: int, radius: int, must_block := false, spread := false) -> bool:
	var t := _terrain_at(at)
	if not _mend_wfc.has(t):
		_mend_wfc[t] = RmgWfc.for_terrain(stamps, t)
	var wfc: RmgWfc = _mend_wfc[t]
	if wfc == null or wfc.empty < 0:
		return false
	var dirs := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
	var bare := PackedInt64Array()
	bare.resize(wfc.words)
	bare[wfc.empty >> 6] = 1 << (wfc.empty & 63)
	# The square round the cell; where a cell at its rim cannot meet what lies
	# outside, what lies there joins the patch too.
	var cells: Array[int] = []
	var local := {}
	var how := PackedByteArray()
	var add := func(c: int) -> void:
		if local.has(c):
			return
		var r := _redrawable(c, t)
		if r > 0:
			local[c] = cells.size()
			cells.append(c)
			how.append(r)
	for dy in range(-radius, radius + 1):
		for dx in range(-radius, radius + 1):
			add.call(_at(at % W + dx, at / W + dy))
	if cells.is_empty():
		return false
	var dom := PackedInt64Array()
	var nbs := PackedInt32Array()
	var fresh_set := _not_worn(t, wfc)
	for grow in 6:
		var n := cells.size()
		nbs.resize(n * 4)
		dom.resize(n * wfc.words)
		var dead: Array[int] = []
		for i in n:
			var c := cells[i]
			var start_set := _mend_start(c, how[i], wfc, bare)
			if _trees_rare(t, wfc):
				# (no new trees; those a range was drawn with may stay)
				var nt := _without_trees(t, wfc)
				var cur := _kind_at(c, t) if covered[c] else -1
				start_set = start_set.duplicate()
				for wi in wfc.words:
					start_set[wi] &= nt[wi]
				if cur >= 0:
					start_set[cur >> 6] |= 1 << (cur & 63)
			if must_block and state[c] == BLOCK:
				start_set = start_set.duplicate()
				start_set[wfc.empty >> 6] &= ~(1 << (wfc.empty & 63))
			if not covered[c] or not drawn_kind.has(c):
				# (what is drawn may stay; nothing worn out is drawn anew)
				start_set = start_set.duplicate()
				for wi in wfc.words:
					start_set[wi] &= fresh_set[wi]
			for wi in wfc.words:
				dom[i * wfc.words + wi] = start_set[wi]
			for di in 4:
				var nb := _nb(c, dirs[di])
				if nb >= 0 and local.has(nb):
					nbs[i * 4 + di] = int(local[nb])
					continue
				nbs[i * 4 + di] = -1
				var kn := _kind_at(nb, t)
				if kn < 0:
					# scenery no scenario has (stamps overlapping): what lies
					# against it stays as it is, so none of it is cut off
					if nb >= 0 and covered[nb] and not water[nb] and _terrain_at(nb) == t:
						var keep := _kind_at(c, t)
						if keep >= 0:
							for wi in wfc.words:
								dom[i * wfc.words + wi] &= (1 << (keep & 63)) if wi == (keep >> 6) else 0
					continue
				var allowed := wfc.beside(kn, di)
				for wi in wfc.words:
					dom[i * wfc.words + wi] &= allowed[wi]
			var any := false
			for wi in wfc.words:
				if dom[i * wfc.words + wi] != 0:
					any = true
			if not any:
				dead.append(c)
		if dead.is_empty():
			break
		if grow == 5 or cells.size() > 400:
			return false
		for c: int in dead:
			for d: Vector2i in DIR8:
				add.call(_nb(c, d))
	var n := cells.size()
	var was := PackedInt32Array()
	for c: int in cells:
		was.append(_kind_at(c, t) if covered[c] else -1)
	var memo := {}  # (each kind's pull is the same all through one solve)
	var weight := func(i: int, k: int) -> float:
		var pv := _kind_pull(memo, t, k, wfc)
		var w := pv.x
		var c := cells[i]
		# what is drawn stays where it still fits (ranges are not wiped)
		if was[i] == k:
			w *= 40.0
		if was[i] >= 0 and wfc.mass[was[i]]:
			# a range's cell stays a range's, in another piece if need be
			if k == wfc.empty:
				w *= 1e-4
			elif wfc.mass[k]:
				w *= 20.0
		if state[c] == BLOCK:
			# a blocked cell shows a block, bare ground only as a last resort
			if k == wfc.empty:
				return w * 1e-6
			return w * (25.0 if wfc.blocks[k] > 0 else 1.0) * (4.0 if wfc.mass[k] else 1.0) \
				* pv.y
		if spread and state[c] == FREE and not path_side[c]:
			# open ground a range or grove may spread over
			if k == wfc.empty:
				return w * 0.01
			return w * (6.0 if wfc.blocks[k] > 0 else 1.0) * (12.0 if wfc.mass[k] else 0.05) \
				* pv.y
		if k == wfc.empty:
			if spread:  # (a range's slopes and the crowns may reach over a way)
				return w * 4.0
			return w * (50.0 if state[c] == RES else 12.0)
		return w * (0.2 if wfc.blocks[k] > 0 else 1.0)
	var pos: Array[Vector2i] = []
	for c: int in cells:
		pos.append(Vector2i(c % W, c / W))
	var kinds := wfc.solve(n, nbs, dom, weight, rng, pos, 12)
	if kinds.is_empty():
		return false
	# Spreading only adds: a patch that would thin a range or grove out is
	# left undrawn.
	var before := 0
	var after := 0
	for i in n:
		if was[i] >= 0 and wfc.mass[was[i]]:
			before += 1
		if kinds[i] != wfc.empty and wfc.mass[kinds[i]]:
			after += 1
	if spread and after < before:
		return false
	for i in n:
		var c := cells[i]
		var k := kinds[i]
		if k == wfc.empty:
			covered[c] = 0
			scenery_parts.erase(c)
			drawn_kind.erase(c)
			if state[c] == BLOCK:
				scenery_blocks[c] = false
			continue
		var parts: Array = []
		for p: Dictionary in stamps.kind_parts(t, k):
			var q := p.duplicate()
			q["d"] = [0, 0]
			parts.append(q)
		scenery_parts[c] = parts
		drawn_kind[c] = k
		_used(t, k)
		covered[c] = 1
		if wfc.blocks[k] > 0 and state[c] == FREE:
			state[c] = BLOCK  # open ground away from the paths, as forests take it
		if state[c] == BLOCK:
			scenery_blocks[c] = wfc.blocks[k] == 2
	return true


## What a patch cell may show: bare ground beside another terrain; a blocked
## cell anything; open ground by a path or an object only what one can walk
## over; other open ground anything (a range may end there).
func _mend_start(c: int, how: int, wfc: RmgWfc, bare: PackedInt64Array) -> PackedInt64Array:
	if how == 1:
		return bare
	if state[c] == BLOCK:
		return wfc.all_kinds
	if state[c] == FREE and not path_side[c]:
		return wfc.all_kinds
	return wfc.all_open


## Forests: clumps on the open ground (random, then smoothed, as the caves'
## rock in ReHoMM4), filled with the zone's obstacles; none by the paths.
func _fill_forests() -> void:
	for z in centres.size():
		var free: Array[int] = []
		for c: int in zone_cells[z]:
			if state[c] == FREE and not path_side[c] and not covered[c]:
				free.append(c)
		if free.is_empty():
			continue
		var index := {}
		for i in free.size():
			index[free[i]] = i
		var want := PackedByteArray()
		want.resize(free.size())
		for i in free.size():
			want[i] = 1 if rng.randf() < 0.72 else 0
		for pass_i in 4:
			var next := PackedByteArray()
			next.resize(free.size())
			for i in free.size():
				var solid := 0
				for d: Vector2i in DIR8:
					var nb := _nb(free[i], d)
					if nb >= 0 and index.has(nb):
						solid += want[int(index[nb])]
					elif nb < 0 or state[nb] == BLOCK:
						solid += 1
				next[i] = 1 if solid >= 5 or (solid == 4 and want[i]) else 0
			want = next
		var forest: Array[int] = []
		for i in free.size():
			if want[i]:
				forest.append(free[i])
		# Each clump drawn piece by piece (any shape; edges as the scenarios
		# end their masses); what will not draw so takes whole stamps.
		var in_forest := {}
		for c: int in forest:
			in_forest[c] = true
		var drawn := {}
		for c: int in forest:
			if drawn.has(c):
				continue
			var clump: Array[int] = [c]
			drawn[c] = true
			var head := 0
			while head < clump.size() and clump.size() < 60:
				var cur: int = clump[head]
				head += 1
				for d: Vector2i in DIR8:
					var nb := _nb(cur, d)
					if nb >= 0 and in_forest.has(nb) and not drawn.has(nb):
						drawn[nb] = true
						clump.append(nb)
			var tc := _terrain_at(clump[0])
			if not _mend_wfc.has(tc):
				_mend_wfc[tc] = RmgWfc.for_terrain(stamps, tc)
			var wc: RmgWfc = _mend_wfc[tc]
			if wc != null and _want_mountains(tc, wc):
				# a whole range off a scenario where one fits
				var tries := clump.duplicate()
				_shuffle(tries)
				var mp: Array = _pools_at(clump[0]).mtn
				for cc: int in tries.slice(0, 6):
					if not mp.is_empty() and state[cc] == FREE and not covered[cc]:
						_place_stamp(cc, "open", mp, 8)
				var rest: Array[int] = []
				for cc: int in clump:
					if state[cc] == FREE and not covered[cc]:
						rest.append(cc)
				if rest.is_empty():
					continue
				clump = rest
			var okc := false
			if wc != null and _want_mountains(tc, wc):
				okc = _grow_clump(clump, true)
			if not okc:
				okc = _grow_clump(clump, wc != null and _trees_rare(tc, wc))
			if not okc:
				for cc: int in clump:
					if state[cc] == FREE and not covered[cc]:
						var p := _pools_at(cc)
						var tt := _terrain_at(cc)
						if not _place_stamp(cc, "open", _pk(p, "all", tt), 6):
							_place_stamp(cc, "open", _pk(p, "small", tt), 6)


## A clump of open ground (away from the ways) drawn by RmgWfc: mountain and
## forest pieces, blocking ones gladly, and the ground a cell round it bare
## mostly; all held to what lies round it.
func _grow_clump(clump: Array[int], mountains := false) -> bool:
	var t := _terrain_at(clump[0])
	if not _mend_wfc.has(t):
		_mend_wfc[t] = RmgWfc.for_terrain(stamps, t)
	var wfc: RmgWfc = _mend_wfc[t]
	if wfc == null or wfc.empty < 0:
		return false
	var cells: Array[int] = []
	var local := {}
	var core := PackedByteArray()
	for c: int in clump:
		if _redrawable(c, t) == 2 and not covered[c] and state[c] == FREE:
			local[c] = cells.size()
			cells.append(c)
			core.append(1)
	if cells.is_empty():
		return false
	for ring in 2:
		var upto := cells.size()
		for i in upto:
			for d: Vector2i in DIR8:
				var nb := _nb(cells[i], d)
				if nb >= 0 and not local.has(nb) and not covered[nb] and state[nb] == FREE \
						and _redrawable(nb, t) == 2:
					local[nb] = cells.size()
					cells.append(nb)
					core.append(0)
	var n := cells.size()
	var dirs := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
	var nbs := PackedInt32Array()
	nbs.resize(n * 4)
	var dom := PackedInt64Array()
	dom.resize(n * wfc.words)
	for i in n:
		var c := cells[i]
		var start_set: PackedInt64Array = wfc.all_kinds if not path_side[c] else wfc.all_open
		var no_trees := _without_trees(t, wfc)
		for wi in wfc.words:
			dom[i * wfc.words + wi] = start_set[wi] & (no_trees[wi] if mountains else -1)
		for di in 4:
			var nb := _nb(c, dirs[di])
			if nb >= 0 and local.has(nb):
				nbs[i * 4 + di] = int(local[nb])
				continue
			nbs[i * 4 + di] = -1
			var kn := _kind_at(nb, t)
			if kn < 0:
				continue
			var allowed := wfc.beside(kn, di)
			var any := false
			for wi in wfc.words:
				dom[i * wfc.words + wi] &= allowed[wi]
				if dom[i * wfc.words + wi] != 0:
					any = true
			if not any:
				return false
	var memo := {}  # (each kind's pull is the same all through one solve)
	var weight := func(i: int, k: int) -> float:
		var pv := _kind_pull(memo, t, k, wfc)
		var w := pv.x
		if core[i]:
			if k == wfc.empty:
				return w * 1e-7
			return w * (6.0 if wfc.blocks[k] > 0 else 1.0) * (12.0 if wfc.mass[k] else 0.05) \
				* (0.2 if wfc.whole[k] else 1.0) * pv.y
		return w * (3.0 if k == wfc.empty else (12.0 if wfc.mass[k] else 0.05))
	var pos: Array[Vector2i] = []
	for c: int in cells:
		pos.append(Vector2i(c % W, c / W))
	var kinds := wfc.solve(n, nbs, dom, weight, rng, pos, 12)
	if kinds.is_empty():
		return false
	for i in n:
		var k := kinds[i]
		if k == wfc.empty:
			continue
		var c := cells[i]
		var parts: Array = []
		for p: Dictionary in stamps.kind_parts(t, k):
			var q := p.duplicate()
			q["d"] = [0, 0]
			parts.append(q)
		scenery_parts[c] = parts
		drawn_kind[c] = k
		_used(t, k)
		covered[c] = 1
		if wfc.blocks[k] > 0:
			state[c] = BLOCK
			scenery_blocks[c] = wfc.blocks[k] == 2
	return true


## The open ground left away from the ways, run by run: grown into groves
## and ranges as the clumps above (the scenarios leave little of it bare).
func _fill_open() -> void:
	var seen := {}
	for c0 in N:
		if seen.has(c0) or state[c0] != FREE or covered[c0] or path_side[c0] or water[c0]:
			continue
		var t := _terrain_at(c0)
		var run: Array[int] = [c0]
		seen[c0] = true
		var head := 0
		while head < run.size() and run.size() < 60:
			var cur: int = run[head]
			head += 1
			for d: Vector2i in DIR8:
				var nb := _nb(cur, d)
				if nb >= 0 and not seen.has(nb) and state[nb] == FREE and not covered[nb] \
						and not path_side[nb] and not water[nb] and _terrain_at(nb) == t:
					seen[nb] = true
					run.append(nb)
		if run.size() < 3:
			continue
		if not _mend_wfc.has(t):
			_mend_wfc[t] = RmgWfc.for_terrain(stamps, t)
		var wc: RmgWfc = _mend_wfc[t]
		if wc == null:
			continue
		if not (_want_mountains(t, wc) and _grow_clump(run, true)):
			_grow_clump(run, _trees_rare(t, wc))
		# what is still bare: the ranges and groves round it spread over it
		_shuffle(run)
		for c: int in run:
			if state[c] == FREE and not covered[c]:
				_mend_patch(c, 2, false, true)


## Open ground with nothing round it (by a town, most often) now and then
## gets a rock, a bush or a lone tree, or by the ways what is walked over
## (flowers, stones): the scenarios' open ground is a good deal busier.
const BARE_FILL := 0.35

func _fill_bare_spots() -> void:
	var cells: Array[int] = []
	for c in N:
		if (state[c] == FREE or state[c] == RES) and not covered[c] and not water[c]:
			cells.append(c)
	_shuffle(cells)
	var placed := 0
	for c: int in cells:
		if covered[c] or (state[c] != FREE and state[c] != RES):
			continue
		if rng.randf() > BARE_FILL:
			continue
		var bare := true
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var nb := _at(c % W + dx, c / W + dy)
				if nb >= 0 and (covered[nb] or water[nb] or _held.has(nb)):
					bare = false
		if not bare:
			continue
		var t := _terrain_at(c)
		# off the ways a rock, a bush or a lone tree; by them what is walked
		# over (flowers, stones)
		if state[c] == FREE and not path_side[c] \
				and _place_stamp(c, "open", _pk(_pools_at(c), "small", t), 6):
			placed += 1
			continue
		var pool: Array = stamps.decals.get(t, [])
		for attempt in 6:
			if pool.is_empty():
				break
			var st: Dictionary = pool[_below(pool.size())]
			if (st.cells as Array).size() != 1:
				continue
			if not st.has("_arts"):
				st["_arts"] = _arts_of(st.parts)
			var frag := false
			for a: String in st["_arts"]:
				if a.begins_with("tree32/") or a.begins_with("mtn32/"):
					frag = true
			if frag or not _ring_ok(st, c % W, c / W, t) or not _seams_ok(st, c % W, c / W, t):
				continue
			var parts: Array = []
			for p: Dictionary in st.parts:
				var q := p.duplicate()
				q["d"] = [0, 0]
				parts.append(q)
			scenery_parts[c] = parts
			covered[c] = 1
			placed += 1
			break
	log.append("bare spots given scenery: %d" % placed)


func _fill_interior(density := 0.3) -> void:
	for z in centres.size():
		var free: Array[int] = []
		for c: int in zone_cells[z]:
			if state[c] == FREE and not path_side[c] and not covered[c]:
				free.append(c)
		_shuffle(free)
		for i in int(free.size() * density):
			var c := free[i]
			if state[c] == FREE and not covered[c]:
				var p := _pools_at(c)
				_place_stamp(c, "open", _pk(p, "small" if rng.randf() < 0.6 else "all", _terrain_at(c)), 4)


func _fill_decals() -> void:
	for c in N:
		# (on the ways too: they are walked over)
		if water[c] or covered[c] or (state[c] != FREE and state[c] != RES) or rng.randf() > 0.2:
			continue
		var pool: Array = stamps.decals.get(_terrain_at(c), [])
		if pool.is_empty():
			continue
		var st: Dictionary = pool[_below(pool.size())]
		if not st.has("_arts"):
			st["_arts"] = _arts_of(st.parts)
		var frag := false
		for a: String in st["_arts"]:
			if a.begins_with("tree32/") or a.begins_with("mtn32/"):
				frag = true  # a piece of a tree or a range, not a decal
		if frag:
			continue
		# (a piece of several cells, such as a wagon, may not come over and over)
		var big: bool = st.cells.size() > 1
		if big:
			if not _stamp_fresh(st):
				continue
			var worn := false
			for a: String in st["_arts"]:
				if int(_art_uses.get(a, 0)) >= 4 and not a.begins_with("tree32/") \
						and not a.begins_with("mtn32/"):
					worn = true
			if worn:
				continue
		var ok := true
		var ox := c % W - int(st.cells[0][0])
		var oy := c / W - int(st.cells[0][1])
		for v: Array in st.cells:
			var cc := _at(ox + int(v[0]), oy + int(v[1]))
			# (only a one-cell decal on a way)
			if cc < 0 or covered[cc] or water[cc] or _terrain_at(cc) != _terrain_at(c) \
					or not (state[cc] == FREE or (state[cc] == RES and st.cells.size() == 1)):
				ok = false
				break
		if not ok or not _ring_ok(st, ox, oy, _terrain_at(c)) or not _seams_ok(st, ox, oy, _terrain_at(c)):
			continue
		if big:
			for a: String in st["_arts"]:
				_art_uses[a] = int(_art_uses.get(a, 0)) + 1
		for v: Array in st.cells:
			covered[_at(ox + int(v[0]), oy + int(v[1]))] = 1
		for p: Dictionary in st.parts:
			var cc := _at(ox + int(p.d[0]), oy + int(p.d[1]))
			if not scenery_parts.has(cc):
				scenery_parts[cc] = []
			(scenery_parts[cc] as Array).append(p)


# --- 8. checks ------------------------------------------------------------------

func _reach(from: int, through_guards: bool) -> PackedByteArray:
	var seen := PackedByteArray()
	seen.resize(N)
	seen[from] = 1
	var stack: Array[int] = [from]
	while not stack.is_empty():
		var cur: int = stack.pop_back()
		for d: Vector2i in DIR8:
			var nb := _nb(cur, d)
			if nb < 0 or seen[nb] or water[nb] or not _walkable(nb):
				continue
			if not through_guards and guards.has(nb):
				continue
			# Reaching does not cut corners past a blocked cell (the game's tall
			# rule may forbid it); leaving a start zone may (so a leak is found).
			if through_guards and d.x != 0 and d.y != 0 \
					and not (_walkable(_nb(cur, Vector2i(d.x, 0))) and _walkable(_nb(cur, Vector2i(0, d.y)))):
				continue
			seen[nb] = 1
			stack.append(nb)
	return seen


func _check() -> Array[String]:
	var problems: Array[String] = []
	if town_gates.size() != players:
		problems.append("a player has no town")
		return problems
	var full := _reach(town_gates[0], true)
	# (on a sea map the other lands are reached by ship: from a town that
	# builds them on one land to one that does on the other)
	var ships_here := false
	for g: int in _ship_gates:
		if full[g]:
			ships_here = true
	for i in town_gates.size():
		if full[town_gates[i]]:
			continue
		var by_ship := false
		if ships_here:
			var there := _reach(town_gates[i], true)
			for g: int in _ship_gates:
				if there[g]:
					by_ship = true
		if not by_ship:
			problems.append("town %d cannot be reached" % i)
	for g: int in town_gates:
		# A start zone and the zones a template joins to it by open ways are
		# one home: leaving that without a fight is the leak.
		var home := {zone[g]: true}
		var grew := true
		while grew:
			grew = false
			for l: Dictionary in links:
				if int(l.strength) != 0:
					continue
				var a := int(l.zones[0])
				var b := int(l.zones[1])
				if home.has(a) != home.has(b):
					home[a] = true
					home[b] = true
					grew = true
		var sealed := _reach(g, false)
		for c in N:
			if sealed[c] and not home.has(zone[c]):
				problems.append("start zone %d can be left past its guards" % zone[g])
				break
	return problems


# --- output -------------------------------------------------------------------

func _emit() -> Dictionary:
	var rows: Array = []
	for y in H:
		var row := ""
		for x in W:
			row += _terrain_at(_idx(x, y))
		rows.append(row)
	var out_objects: Array = []
	var parts: Array = []
	var order := {}
	var collision := {}
	var add_part := func(c: int, p: Dictionary, object_id: int) -> void:
		var tile := [c % W, c / W]
		var phase := String(p.phase)
		var key := "%s|%d" % [phase, c]
		var at := int(order.get(key, 0))
		order[key] = at + 1
		var q := {"tile": tile, "phase": phase, "order": at, "stable_id": parts.size()}
		if p.has("art"):
			q.art = p.art
		else:
			q.frames = p.frames
			if p.has("clock"):
				q.clock = p.clock
			else:
				q.fps = p.get("fps", 4.0)
		if object_id >= 0:
			q.object_id = object_id
		parts.append(q)
	for c: int in scenery_parts:
		for p: Dictionary in scenery_parts[c]:
			add_part.call(c, p, -1)
	for c: int in scenery_blocks:
		collision[c] = bool(collision.get(c, false)) or bool(scenery_blocks[c])
	for o: Dictionary in objects:
		if o._removed:
			continue
		var id := out_objects.size()
		var tile := Vector2i(int(o.tile[0]), int(o.tile[1]))
		var shape: Dictionary = o._shape
		var spec := o.duplicate(true)
		spec.erase("_cells")
		spec.erase("_shape")
		spec.erase("_removed")
		spec.erase("_entries")
		var type := String(o.type)
		var def: Dictionary = _catalog.get(type, {})
		var tall := bool(def.get("tall", false))
		if o.has("art"):
			spec.erase("art")
			for a: Array in o.art:
				add_part.call(_idx(tile.x + int(a[0]), tile.y + int(a[1])), {"phase": "base", "art": a[2]}, id)
			spec.interaction_tiles = [[tile.x, tile.y]]
			spec.entry = "all" if String(o.get("unit", "")) == "genie" else "building"
		else:
			var interactions: Array = []
			if shape.is_empty():
				interactions = [[tile.x, tile.y]]
			else:
				for a: Vector2i in shape.actions:
					interactions.append([tile.x + a.x, tile.y + a.y])
				for f: Vector2i in shape.footprint:
					var c := _idx(tile.x + f.x, tile.y + f.y)
					collision[c] = bool(collision.get(c, false)) or tall
			spec.interaction_tiles = interactions
			spec.entry = String(def.get("entry", "all"))
		out_objects.append(spec)
	var keys: Array = collision.keys()
	keys.sort()
	var collision_rows: Array = []
	for c: int in keys:
		collision_rows.append({"tile": [c % W, c / W], "tall": bool(collision[c])})
	var humans: Array = []
	for i in range(1, players + 1):
		humans.append(i)
	return {
		"version": 3,
		"name": "",
		"description": "",
		"map_difficulty": clampi(1 + monster_shift, 0, 2),
		"size": SIZES.find(W) if SIZES.has(W) else 2,
		"supported_human_counts": humans,
		"tile_size": 32,
		"seed": int(setup.get("seed", 1)),
		"terrain": rows,
		"tile_overrides": _ground_tiles(rows),
		"players": map_players,
		"objects": out_objects,
		"render_parts": parts,
		"collision": collision_rows,
		"random_map": {"generator": 1, "seed": int(setup.get("seed", 1)),
			"template": String(setup.get("template", RmgTemplate.CLASSIC)), "size": W,
			"players": players, "water": water_mode, "monsters": monster_shift + 1},
	}


## Each cell's ground tile as the scenarios draw a cell of its terrain with
## the same neighbours (RmgStamps.ground): all their variants and corner
## pieces, not only the dozen shapes the game picks by itself. A cell whose
## neighbourhood no scenario has is left to the game.
func _ground_tiles(rows: Array) -> Dictionary:
	var out := {}
	if stamps.ground.is_empty():
		return out
	var terrains := TerrainTable.load_table()
	for y in H:
		for x in W:
			var t := String(rows[y])[x]
			var by_t: Dictionary = stamps.ground.get(t, {})
			var key := RmgStamps.ground_key(rows, W, H, x, y)
			var choices: Dictionary = by_t.get(key, by_t.get(key.trim_suffix(":w"), {}))
			if choices.is_empty():
				continue
			var total := 0
			for k: String in choices:
				total += int(choices[k])
			# (a tile a scenario has there only now and then is an oddity)
			var kept := 0
			for k: String in choices:
				if int(choices[k]) * 50 >= total:
					kept += int(choices[k])
			var r := _below(kept)
			for k: String in choices:
				if int(choices[k]) * 50 < total:
					continue
				r -= int(choices[k])
				if r < 0:
					var f := k.split("|")
					out["%d,%d" % [x, y]] = {"tile": terrains.base_tile(t) + int(f[0]),
						"flipH": f[1] == "1", "flipV": f[2] == "1"}
					break
	return out
