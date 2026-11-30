class_name RmgTemplate
extends RefCounted

## Random map templates: a graph of zones (the players' starts, treasure zones)
## and the links between them, as the Heroes 3 generator's. The text format is
## ReHoMM4's (h4/src/random_map/template.cpp) unchanged, so a template written
## for one works in the other:
##
##   name <the template's name>
##   players <from>-<to>          2 to 4 here (a variant for more is ignored)
##   sizes <from>-<to>            small, medium, large, huge
##   teams ...                    read and ignored (HOMM1 has no teams)
##   zone <id> start
##   zone <id> treasure [rich] [town] [size=N] [x=N y=N | r=N turn=N]
##   link <id> <id> [open|weak|normal|strong|deadly]
##
## A file may hold several templates, and several of one name: its variants for
## other player counts and map sizes. "Classic" is the generator's own layout.

const CLASSIC := "Classic"
const SHIPPED_PATH := "res://data/rmg/templates.json"
const USER_DIR := "user://random_maps/templates"
const MAX_PLAYERS := 4

## The size ranks a template's "sizes" line names. ReHoMM4's small map holds
## about as many cells as a 54x54 one here, so both of the two smaller sizes
## read small variants and 72x72 reads medium ones.
const RANK_SMALL := 1
const RANK_MEDIUM := 2
const RANK_LARGE := 3
const RANK_HUGE := 4

var name: String = ""
var min_players: int = 2
var max_players: int = 6
var min_rank: int = RANK_SMALL
var max_rank: int = RANK_HUGE
## Each: {id, start, tier, size, town, placed, x, y, polar, r, turn}
var zones: Array[Dictionary] = []
## Each: {a, b, guard}: guard -1 by the zones' riches, 0 open, 1..4 weak..deadly
var links: Array[Dictionary] = []


static func rank_of_word(w: String) -> int:
	match w.to_lower():
		"small", "s", "76":
			return RANK_SMALL
		"medium", "m", "152":
			return RANK_MEDIUM
		"large", "l", "228":
			return RANK_LARGE
		"huge", "xl", "extra-large", "extralarge", "304":
			return RANK_HUGE
	return 0


## The rank a map of this many cells per side reads.
static func rank_of_size(map_size: int) -> int:
	return RANK_MEDIUM if map_size >= 72 else RANK_SMALL


static func _guard_of(w: String) -> int:
	match w.to_lower():
		"open", "none":
			return 0
		"weak":
			return 1
		"normal":
			return 2
		"strong":
			return 3
		"deadly":
			return 4
		"auto":
			return -1
	return -2


## "0.25", "3/8"; null when it is not a number.
static func _number(s: String) -> Variant:
	if s.contains("/"):
		var parts := s.split("/")
		if parts.size() != 2 or not parts[0].is_valid_float() or not parts[1].is_valid_float():
			return null
		var d := parts[1].to_float()
		if d == 0.0:
			return null
		return parts[0].to_float() / d
	if not s.is_valid_float():
		return null
	return s.to_float()


## Every template in a file's text. Returns {ok, error, templates}.
static func parse(text: String) -> Dictionary:
	var out: Array[RmgTemplate] = []
	var cur: RmgTemplate = null
	var players_given := false
	var ids := {}
	var joined := {}
	var block_line := 0
	var line_no := 0
	var lines := text.split("\n")
	for raw_line: String in lines:
		line_no += 1
		var raw := raw_line
		var hash := raw.find("#")
		if hash >= 0:
			raw = raw.substr(0, hash)
		var line := raw.strip_edges()
		if line.is_empty():
			continue
		var words: Array[String] = []
		for w: String in line.split(" ", false):
			for piece: String in w.split("\t", false):
				if piece != "=":
					words.append(piece)
		if words.is_empty():
			continue
		var key := words[0].to_lower().trim_suffix("=").trim_suffix(":")
		if key == "name":
			if cur != null:
				var e := cur._finish(players_given)
				if e != "":
					return _fail(0, "the template from line %d: %s" % [block_line, e])
				out.append(cur)
			var tname := line.substr(words[0].length()).strip_edges()
			if tname.begins_with("=") or tname.begins_with(":"):
				tname = tname.substr(1).strip_edges()
			tname = tname.replace(",", "").replace(".", "").replace("\r", "").strip_edges()
			if tname.is_empty():
				return _fail(line_no, "an empty name")
			cur = RmgTemplate.new()
			cur.name = tname
			players_given = false
			ids = {}
			joined = {}
			block_line = line_no
			continue
		if cur == null:
			return _fail(line_no, "a template starts with its name (name <its name>)")
		match key:
			"players":
				if words.size() != 2:
					return _fail(line_no, "players: a number or a range, as 2-4")
				var v := words[1]
				var dash := v.find("-")
				cur.min_players = v.substr(0, dash).to_int() if dash >= 0 else v.to_int()
				cur.max_players = v.substr(dash + 1).to_int() if dash >= 0 else cur.min_players
				if cur.min_players < 2 or cur.max_players > 6 or cur.min_players > cur.max_players:
					return _fail(line_no, "players: 2 to 6")
				players_given = true
			"sizes", "size":
				if words.size() != 2:
					return _fail(line_no, "sizes: a size or a range, as small-large")
				var v := words[1]
				var dash := v.find("-", 1)
				var a := v.substr(0, dash) if dash >= 0 else v
				var b := v.substr(dash + 1) if dash >= 0 else a
				cur.min_rank = rank_of_word(a)
				cur.max_rank = rank_of_word(b)
				if cur.min_rank == 0 or cur.max_rank == 0 or cur.min_rank > cur.max_rank:
					return _fail(line_no, "sizes: small, medium, large or huge, or a range of them")
			"zone":
				if words.size() < 3:
					return _fail(line_no, "zone <name> start|treasure [rich] [size=N] [town] [x=N y=N]")
				var z := {"id": words[1], "start": false, "tier": 1, "size": 1.0, "town": false,
					"placed": false, "x": 0.0, "y": 0.0, "polar": false, "r": 0.0, "turn": 0.0}
				if ids.has(z.id):
					return _fail(line_no, "zone %s twice" % z.id)
				var kind := words[2].to_lower()
				if kind == "start":
					z.start = true
					z.tier = 0
				elif kind != "treasure":
					return _fail(line_no, "a zone is start or treasure, not " + words[2])
				var has_x := false
				var has_y := false
				var has_r := false
				var has_turn := false
				for i in range(3, words.size()):
					var w := words[i].to_lower()
					var eq := w.find("=")
					if w == "rich":
						z.tier = 0 if z.start else 2
					elif w == "normal":
						z.tier = 0 if z.start else 1
					elif w == "town":
						z.town = not z.start
					elif eq >= 0 and _number(w.substr(eq + 1)) != null:
						var k := w.substr(0, eq)
						var v: float = _number(w.substr(eq + 1))
						match k:
							"size":
								if v < 0.25 or v > 4.0:
									return _fail(line_no, "size: 0.25 to 4")
								z.size = v
							"x", "y":
								if v < -0.4 or v > 0.4:
									return _fail(line_no, k + ": -0.4 to 0.4")
								z[k] = v
								if k == "x":
									has_x = true
								else:
									has_y = true
							"r":
								if v < 0.0 or v > 0.4:
									return _fail(line_no, "r: 0 to 0.4")
								z.r = v
								has_r = true
							"turn":
								z.turn = v
								has_turn = true
							_:
								return _fail(line_no, "unknown: " + words[i])
					else:
						return _fail(line_no, "unknown: " + words[i])
				if has_x != has_y:
					return _fail(line_no, "x and y go together")
				if has_r != has_turn:
					return _fail(line_no, "r and turn go together")
				if has_x and has_r:
					return _fail(line_no, "x and y, or r and turn: not both")
				z.placed = has_x
				z.polar = has_r
				ids[z.id] = cur.zones.size()
				cur.zones.append(z)
				if cur.zones.size() > 40:
					return _fail(line_no, "40 zones at most")
			"teams":
				pass  # the panel's teams; HOMM1 has none
			"link":
				if words.size() < 3:
					return _fail(line_no, "link <zone> <zone> [open|weak|normal|strong|deadly]")
				if not ids.has(words[1]):
					return _fail(line_no, "no zone %s (above this line)" % words[1])
				if not ids.has(words[2]):
					return _fail(line_no, "no zone %s (above this line)" % words[2])
				var a: int = ids[words[1]]
				var b: int = ids[words[2]]
				if a == b:
					return _fail(line_no, "a zone linked to itself")
				var pair := "%d,%d" % [mini(a, b), maxi(a, b)]
				if joined.has(pair):
					return _fail(line_no, "these zones are linked already")
				joined[pair] = true
				var link := {"a": a, "b": b, "guard": -1}
				for i in range(3, words.size()):
					var w := words[i]
					if w.to_lower().begins_with("guard="):
						w = w.substr(6)
					var g := _guard_of(w)
					if g == -2:
						return _fail(line_no, "unknown guard: " + words[i])
					link.guard = g
				cur.links.append(link)
			_:
				return _fail(line_no, "unknown: " + words[0])
	if cur != null:
		var e := cur._finish(players_given)
		if e != "":
			return _fail(0, "the template from line %d: %s" % [block_line, e])
		out.append(cur)
	if out.is_empty():
		return _fail(0, "no template in it")
	return {"ok": true, "error": "", "templates": out}


static func _fail(line_no: int, e: String) -> Dictionary:
	var msg := ("line %d: " % line_no if line_no > 0 else "") + e
	return {"ok": false, "error": msg, "templates": []}


func _finish(players_given: bool) -> String:
	if name.is_empty():
		return "no name"
	var starts := 0
	for z: Dictionary in zones:
		if z.start:
			starts += 1
	if starts < 2:
		return name + ": 2 start zones at least"
	if starts > 6:
		return name + ": 6 start zones at most"
	if not players_given:
		min_players = 2
		max_players = starts
	if max_players > starts:
		return name + ": more players than start zones"
	var parent: Array[int] = []
	for i in zones.size():
		parent.append(i)
	var find := func(x: int) -> int:
		while parent[x] != x:
			parent[x] = parent[parent[x]]
			x = parent[x]
		return x
	for l: Dictionary in links:
		parent[find.call(int(l.a))] = find.call(int(l.b))
	for i in range(1, zones.size()):
		if find.call(i) != find.call(0):
			return name + ": zone %s is not linked to the others" % zones[i].id
	return ""


func fits(players: int, rank: int) -> bool:
	return players >= min_players and players <= max_players \
		and rank >= min_rank and rank <= max_rank


## The template `tname` in `text` for these players and map rank: its first
## variant for them, with the starts past the players' number made treasure
## zones. When no variant is for this rank, the nearest smaller rank's is
## taken (HOMM1's maps are smaller than ReHoMM4's), then the nearest larger
## one's. null + error otherwise.
static func make(tname: String, text: String, players: int, rank: int) -> Dictionary:
	var parsed := parse(text)
	if not parsed.ok:
		return {"template": null, "error": parsed.error}
	var named := false
	var ranks: Array[int] = []
	for r in range(rank, 0, -1):
		ranks.append(r)
	for r in range(rank + 1, RANK_HUGE + 1):
		ranks.append(r)
	for want: int in ranks:
		for t: RmgTemplate in parsed.templates:
			if t.name != tname:
				continue
			named = true
			if not t.fits(players, want):
				continue
			var n := 0
			for z: Dictionary in t.zones:
				if z.start:
					if n >= players:
						z.start = false
						z.tier = 1
					n += 1
			return {"template": t, "error": ""}
	if not named:
		return {"template": null, "error": "no template " + tname}
	return {"template": null,
		"error": "the template %s is not for %d players on this map size" % [tname, players]}


## Every template the panel can offer: {name, text, file, players:[min,max]}
## per name, Classic first, then the shipped files, then the player's own .txt
## files in USER_DIR (a name already listed is skipped). Only variants for at
## most MAX_PLAYERS players count.
static func available() -> Array[Dictionary]:
	var out: Array[Dictionary] = [{"name": CLASSIC, "text": "", "file": "", "min_players": 2,
		"max_players": MAX_PLAYERS, "min_rank": RANK_SMALL, "max_rank": RANK_HUGE}]
	var sources: Array[Dictionary] = []
	var shipped := JsonFile.read_dict(SHIPPED_PATH)
	for f: Variant in shipped.get("files", []):
		if f is Dictionary:
			sources.append({"file": String(f.get("file", "")), "text": String(f.get("text", ""))})
	var dir := DirAccess.open(USER_DIR)
	if dir != null:
		var names := dir.get_files()
		names.sort()
		for file: String in names:
			if file.get_extension().to_lower() != "txt":
				continue
			var fa := FileAccess.open(USER_DIR.path_join(file), FileAccess.READ)
			if fa != null:
				sources.append({"file": file, "text": fa.get_as_text()})
				fa.close()
	var seen := {CLASSIC: true}
	for src: Dictionary in sources:
		var parsed := parse(String(src.text))
		if not parsed.ok:
			continue
		var by_name := {}
		for t: RmgTemplate in parsed.templates:
			if t.min_players > MAX_PLAYERS:
				continue
			if not by_name.has(t.name):
				by_name[t.name] = {"name": t.name, "text": src.text, "file": src.file,
					"min_players": t.min_players, "max_players": mini(t.max_players, MAX_PLAYERS),
					"min_rank": t.min_rank, "max_rank": t.max_rank}
			else:
				var e: Dictionary = by_name[t.name]
				e.min_players = mini(int(e.min_players), t.min_players)
				e.max_players = maxi(int(e.max_players), mini(t.max_players, MAX_PLAYERS))
				e.min_rank = mini(int(e.min_rank), t.min_rank)
				e.max_rank = maxi(int(e.max_rank), t.max_rank)
		for t: RmgTemplate in parsed.templates:
			if by_name.has(t.name) and not seen.has(t.name):
				seen[t.name] = true
				out.append(by_name[t.name])
	return out
