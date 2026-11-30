class_name RmgWfc
extends RefCounted

## Draws scenery cell by cell from the kinds of cell the scenarios have and
## which of them stand next to which (RmgStamps.tiles), as wave function
## collapse does: every cell keeps the set of kinds still possible, the most
## constrained is settled first, and each choice narrows its neighbours'
## sets in turn. So HOMM1's mountain and forest pieces join into ranges whose
## every seam is one a scenario has.
##
## One terrain's tables at a time; sets are bitsets in 64-bit words.

var t: String
var k_count := 0
var words := 0
var counts := PackedInt32Array()
var blocks := PackedByteArray()      # 0 open, 1 blocked, 2 blocked and tall
var mass := PackedByteArray()        # 1: a mountain or forest piece
var whole := PackedByteArray()       # 1: a piece finished on every side (a lone tree)
var empty := -1
# kinds allowed next to kind i: flat, i * words + w
var _right := PackedInt64Array()     # may stand right of i
var _left := PackedInt64Array()
var _down := PackedInt64Array()
var _up := PackedInt64Array()
var all_open := PackedInt64Array()   # every kind that does not block
var all_mass := PackedInt64Array()   # mountain and forest pieces, and all that block
var all_kinds := PackedInt64Array()

## Below 1: a piece is that much less likely for each copy of it two or
## three cells off along its row or column: no rows of the same hill over
## and over.
var vary := 1.0
## Below 1: a piece is that much less likely beside one it stands next to
## only once or twice in the scenarios (seen, so allowed, but an odd
## meeting: rows of lone trees, a hill cut off by another).
var odd := 0.05
var join := 0.3
const ODD_BELOW := 3
var _last_dom := PackedInt64Array()
var _last_nbs := PackedInt32Array()
var _last_d0 := PackedInt64Array()   # empty: that start contradicts itself
var _last_pc0 := PackedInt32Array()
## The last solve found its start contradicts itself: no weights would help.
var start_failed := false
var _pair_r := {}   # i * k_count + j -> how often j stands right of i (not
                    # there: a join of two finished edges)
var _pair_d := {}   # ... below i

var _cache: Array = [{}, {}, {}, {}]
var _tables: Array = []  # _right, _left, _down, _up
var _wide: Array = [PackedInt64Array(), PackedInt64Array(), PackedInt64Array(), PackedInt64Array()]
const LOOSE_ABOVE := 64
const REPEAT_AT: Array[Vector2i] = [Vector2i(2, 0), Vector2i(-2, 0), Vector2i(3, 0), Vector2i(-3, 0),
	Vector2i(0, 2), Vector2i(0, -2), Vector2i(0, 3), Vector2i(0, -3)]
var mtn := PackedByteArray()          # 1: a mountain piece
var _hills: Array = []                 # per kind: the mountain sprites on it
## A mountain sprite is that much less likely for each cell it stands on
## already in one solve: the same hill not over and over.
const HILL_AGAIN := 0.5
static var _pop16 := PackedByteArray()
static var _bit_of := {}


static func for_terrain(stamps: RmgStamps, terrain: String) -> RmgWfc:
	if not stamps.tiles.has(terrain):
		return null
	var w := RmgWfc.new()
	w.t = terrain
	var data: Dictionary = stamps.tiles[terrain]
	var kinds: Array = data.kinds
	w.k_count = kinds.size()
	w.words = (w.k_count + 63) / 64
	w.counts.resize(w.k_count)
	w.blocks.resize(w.k_count)
	w.mass.resize(w.k_count)
	w.whole.resize(w.k_count)
	w.mtn.resize(w.k_count)
	for i in w.k_count:
		w.counts[i] = int(kinds[i].n)
		w.blocks[i] = int(kinds[i].b)
		if (kinds[i].parts as Array).is_empty() and int(kinds[i].b) == 0:
			w.empty = i
	var n := w.k_count * w.words
	w._right.resize(n)
	w._left.resize(n)
	w._down.resize(n)
	w._up.resize(n)
	for i in w.k_count:
		for j: Variant in data.r[i]:
			w._set_bit(w._right, i, int(j))
			w._set_bit(w._left, int(j), i)
		for j: Variant in data.d[i]:
			w._set_bit(w._down, i, int(j))
			w._set_bit(w._up, int(j), i)
		# (the pairs seen; those added after as finished edges come last)
		var rn: Array = (data.get("rn", []) as Array)
		if i < rn.size():
			for m in (rn[i] as Array).size():
				w._pair_r[i * w.k_count + int(data.r[i][m])] = int(rn[i][m])
			for m in (data.dn[i] as Array).size():
				w._pair_d[i * w.k_count + int(data.d[i][m])] = int(data.dn[i][m])
	if w.empty >= 0:
		var left_of_empty := {}
		var above_empty := {}
		for i in w.k_count:
			for j: Variant in data.r[i]:
				if int(j) == w.empty:
					left_of_empty[i] = true
			for j: Variant in data.d[i]:
				if int(j) == w.empty:
					above_empty[i] = true
		var right_of_empty := {}
		var below_empty := {}
		for j: Variant in data.r[w.empty]:
			right_of_empty[int(j)] = true
		for j: Variant in data.d[w.empty]:
			below_empty[int(j)] = true
		for i in w.k_count:
			if left_of_empty.has(i) and right_of_empty.has(i) and above_empty.has(i) and below_empty.has(i):
				w.whole[i] = 1
	w.all_open.resize(w.words)
	w.all_mass.resize(w.words)
	w.all_kinds.resize(w.words)
	for i in w.k_count:
		w.all_kinds[i >> 6] |= 1 << (i & 63)
		if int(kinds[i].b) > 0:
			w.all_mass[i >> 6] |= 1 << (i & 63)
		for p: Dictionary in kinds[i].parts:
			var art := String(p.get("art", (p.get("frames", [""]) as Array)[0]))
			if art.begins_with("mtn32/"):
				w.mtn[i] = 1
			if art.begins_with("mtn32/") or art.begins_with("tree32/"):
				w.all_mass[i >> 6] |= 1 << (i & 63)
				w.mass[i] = 1
				break
		if w.blocks[i] == 0:
			w.all_open[i >> 6] |= 1 << (i & 63)
	w._tables = [w._right, w._left, w._down, w._up]
	var art_id := {}
	for i in w.k_count:
		var ids := PackedInt32Array()
		for p: Dictionary in kinds[i].parts:
			var art := String(p.get("art", ""))
			if art.begins_with("mtn32/"):
				ids.append(art_id.get_or_add(art, art_id.size()))
		w._hills.append(ids)
	if _pop16.is_empty():
		_pop16.resize(65536)
		for v in range(1, 65536):
			_pop16[v] = _pop16[v >> 1] + (v & 1)
		for b in 64:
			_bit_of[1 << b] = b
	return w


## How often kind b stands toward d of kind a in the scenarios (d: 0
## right, 1 left, 2 down, 3 up); 0 for a join of two finished edges.
func pair_seen(a: int, b: int, d: int) -> int:
	match d:
		0: return _pair_r.get(a * k_count + b, 0)
		1: return _pair_r.get(b * k_count + a, 0)
		2: return _pair_d.get(a * k_count + b, 0)
		_: return _pair_d.get(b * k_count + a, 0)


## A kind's pull beside one it meets `seen` times in the scenarios.
func meet_w(seen: int) -> float:
	if seen <= 0:
		return join  # two masses side by side: a straight seam between them
	return odd if seen < ODD_BELOW else 1.0


func _set_bit(arr: PackedInt64Array, i: int, j: int) -> void:
	arr[i * words + (j >> 6)] |= 1 << (j & 63)


static func popcount(x: int) -> int:
	return _pop16[x & 0xFFFF] + _pop16[(x >> 16) & 0xFFFF] + _pop16[(x >> 32) & 0xFFFF] \
		+ _pop16[(x >> 48) & 0xFFFF]


## The kinds allowed next to any kind in `dom` (a slice of `words`), toward
## direction d: 0 right, 1 left, 2 down, 3 up.
func _union(dom: PackedInt64Array, d: int) -> PackedInt64Array:
	var cache: Dictionary = _cache[d]
	var hit: Variant = cache.get(dom)
	if hit != null:
		return hit
	var table: PackedInt64Array = [_right, _left, _down, _up][d]
	# A wide set allows nearly everything next to it: the union over every
	# kind stands in for it (looser, never wrong), so the search stays quick.
	var pop := 0
	for wi in words:
		pop += popcount(dom[wi])
	if pop > LOOSE_ABOVE:
		if _wide[d].is_empty():
			_wide[d] = _union_exact(all_kinds, table)
		return _wide[d]
	var out := _union_exact(dom, table)
	if cache.size() > 20000:
		cache.clear()
	cache[dom.duplicate()] = out  # (the caller reuses its array)
	return out


func _union_exact(dom: PackedInt64Array, table: PackedInt64Array) -> PackedInt64Array:
	var out := PackedInt64Array()
	out.resize(words)
	for wi in words:
		var x := dom[wi]
		while x != 0:
			var low := x & -x
			var i: int = (wi << 6) + int(_bit_of[low])
			x ^= low
			var base := i * words
			for o in words:
				out[o] |= table[base + o]
	return out


## The set a cell beside a fixed kind may take: `kind` lies toward d of it.
func beside(kind: int, d: int) -> PackedInt64Array:
	# the cell is left of `kind` when kind lies right (d 0): kinds left of it
	var table: PackedInt64Array = [_left, _right, _up, _down][d]
	return table.slice(kind * words, (kind + 1) * words)


## Settles `n` cells. `nbs[i * 4 + d]` is the index of cell i's neighbour
## toward right, left, down, up (or -1), `pos[i]` its place on the map, and
## `dom` each cell's starting set (n * words). `weight` gives a kind's pull
## at a cell. When a choice leads nowhere, the choices around it are undone
## and made again (a wider ring each time it recurs there). Returns each
## cell's kind, or [] if no way is found. With `wclass` (a class per cell),
## a kind's weight is the same for every cell of one class: it is worked out
## once per class.
func solve(n: int, nbs: PackedInt32Array, dom: PackedInt64Array, weight: Callable,
		rng: RandomNumberGenerator, pos: Array[Vector2i], repairs := -1,
		wclass := PackedByteArray()) -> PackedInt32Array:
	var wcache := PackedFloat32Array()
	if not wclass.is_empty():
		var classes := 0
		for c in wclass:
			classes = maxi(classes, c + 1)
		wcache.resize(classes * k_count)
		wcache.fill(-1.0)
	var d := dom.duplicate()
	var all: Array[int] = []
	for i in n:
		all.append(i)
	# each cell's count of kinds still possible, kept up to date as sets narrow
	var pc := PackedInt32Array()
	pc.resize(n)
	start_failed = false
	# (tried again with other weights, the same start needs no working out)
	if dom == _last_dom and nbs == _last_nbs:
		if _last_d0.is_empty():
			start_failed = true
			return PackedInt32Array()
		d = _last_d0.duplicate()
		pc = _last_pc0.duplicate()
	else:
		_last_dom = dom.duplicate()
		_last_nbs = nbs.duplicate()
		_last_d0 = PackedInt64Array()
		if not _propagate(d, n, nbs, all, pc, true):
			start_failed = true
			return PackedInt32Array()  # the start already contradicts itself
		_last_d0 = d.duplicate()
		_last_pc0 = pc.duplicate()
	# the start, every set narrowed by the others: each repair starts here
	var d0 := d.duplicate()
	var pc0 := pc.duplicate()
	var settled := PackedInt32Array()
	settled.resize(n)
	settled.fill(-1)
	var left := repairs if repairs >= 0 else n
	var radius := 2
	var cell_at := {}
	if vary < 1.0:
		for i in n:
			cell_at[pos[i]] = i
	var choices: Array[int] = []
	var ws: Array[float] = []
	var hill_n := {}   # mountain sprite -> cells it stands on so far
	while true:
		var best := -1
		var best_pop := 1 << 30
		for i in n:
			if settled[i] >= 0:
				continue
			var p := pc[i]
			if p == 1:
				settled[i] = _only(d, i)
				for h: int in _hills[settled[i]]:
					hill_n[h] = int(hill_n.get(h, 0)) + 1
				continue
			if p < best_pop or (p == best_pop and rng.randf() < 0.3):
				best = i
				best_pop = p
		if best < 0:
			return settled
		choices.clear()
		ws.clear()
		var total := 0.0
		for wi in words:
			var x := d[best * words + wi]
			while x != 0:
				var low := x & -x
				var k: int = (wi << 6) + int(_bit_of[low])
				x ^= low
				var wgt: float
				if wcache.is_empty():
					wgt = weight.call(best, k)
				else:
					var wk := wclass[best] * k_count + k
					wgt = wcache[wk]
					if wgt < 0.0:
						wgt = weight.call(best, k)
						wcache[wk] = wgt
				if vary < 1.0 and wgt > 0.0 and k != empty:
					for off: Vector2i in REPEAT_AT:
						var j: int = cell_at.get(pos[best] + off, -1)
						if j >= 0 and settled[j] == k:
							wgt *= vary
				if wgt > 0.0 and mtn[k]:
					for h: int in _hills[k]:
						wgt *= pow(HILL_AGAIN, int(hill_n.get(h, 0)))
				if wgt > 0.0:
					for dir in 4:
						var j := nbs[best * 4 + dir]
						if j < 0 or settled[j] < 0:
							continue
						wgt *= meet_w(pair_seen(k, settled[j], dir))
				if wgt > 0.0:
					choices.append(k)
					ws.append(wgt)
					total += wgt
		if not choices.is_empty():
			var r := rng.randf() * total
			var pick := choices[choices.size() - 1]
			for ci in choices.size():
				r -= ws[ci]
				if r < 0:
					pick = choices[ci]
					break
			for wi in words:
				d[best * words + wi] = 0
			d[best * words + (pick >> 6)] = 1 << (pick & 63)
			pc[best] = 1
			settled[best] = pick
			for h: int in _hills[pick]:
				hill_n[h] = int(hill_n.get(h, 0)) + 1
			if _propagate(d, n, nbs, [best], pc, false):
				continue
			settled[best] = -1
		# Nowhere to go from here: undo what is settled near it, then rebuild
		# every open cell's set from the start and what stays settled.
		left -= 1
		if left < 0:
			return PackedInt32Array()
		var at := pos[best]
		for i in n:
			if settled[i] >= 0 and maxi(absi(pos[i].x - at.x), absi(pos[i].y - at.y)) <= radius:
				settled[i] = -1
		radius = mini(radius + 1, 8)
		d = d0.duplicate()
		pc = pc0.duplicate()
		var kept: Array[int] = []
		for i in n:
			if settled[i] >= 0:
				for wi in words:
					d[i * words + wi] = 0
				d[i * words + (settled[i] >> 6)] = 1 << (settled[i] & 63)
				pc[i] = 1
				kept.append(i)
		if not _propagate(d, n, nbs, kept, pc, false):
			# Even so: undo everything settled and go on from the start.
			settled.fill(-1)
			d = d0.duplicate()
			pc = pc0.duplicate()
	return PackedInt32Array()


func _only(d: PackedInt64Array, i: int) -> int:
	for wi in words:
		var x := d[i * words + wi]
		if x != 0:
			return (wi << 6) + int(_bit_of[x & -x])
	return -1


func _propagate(d: PackedInt64Array, n: int, nbs: PackedInt32Array, queue: Array[int],
		pc: PackedInt32Array, recount: bool) -> bool:
	if recount:
		for i in n:
			var p := 0
			for wi in words:
				var x := d[i * words + wi]
				if x != 0:
					p += _pop16[x & 0xFFFF] + _pop16[(x >> 16) & 0xFFFF] \
						+ _pop16[(x >> 32) & 0xFFFF] + _pop16[(x >> 48) & 0xFFFF]
			pc[i] = p
	var queued := PackedByteArray()
	queued.resize(n)
	for q: int in queue:
		queued[q] = 1
	var mine := PackedInt64Array()
	mine.resize(words)
	while not queue.is_empty():
		var p: int = queue.pop_back()
		queued[p] = 0
		var one := -1
		if pc[p] == 1:
			one = _only(d, p)
		else:
			for wi in words:
				mine[wi] = d[p * words + wi]
		for dir in 4:
			var q := nbs[p * 4 + dir]
			if q < 0:
				continue
			var allowed: PackedInt64Array
			if one >= 0:  # (one kind: its own row of the table)
				var table: PackedInt64Array = _tables[dir]
				allowed = table.slice(one * words, (one + 1) * words)
			else:
				allowed = _union(mine, dir)
			var changed := false
			var any := false
			for wi in words:
				var old := d[q * words + wi]
				var nv := old & allowed[wi]
				if nv != old:
					d[q * words + wi] = nv
					changed = true
				if nv != 0:
					any = true
			if not any:
				return false
			if changed:
				var cnt := 0
				for wi in words:
					var x := d[q * words + wi]
					if x != 0:
						cnt += _pop16[x & 0xFFFF] + _pop16[(x >> 16) & 0xFFFF] \
							+ _pop16[(x >> 32) & 0xFFFF] + _pop16[(x >> 48) & 0xFFFF]
				pc[q] = cnt
				if not queued[q]:
					queued[q] = 1
					queue.append(q)
	return true
