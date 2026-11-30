class_name RandomMapPanel
extends Control

## The random map generator's settings, on the scenario picker's own request
## panel art: one row per setting, clicked (or Left/Right) to change it,
## right-clicked to go back. OKAY makes the map and hands it back as a
## scenario; the seed row takes typed digits, a click draws a new seed.
## Every setting but the seed can be Random: the seed then picks it, so the
## same settings make the same map.

signal created(info: ScenarioInfo)
signal cancelled

const ART := UiKit.ART
const BG := ART + "request.png"
const REQ_EXTRA_BG := ART + "reqextra.png"
const REQ_ICN := ART + "request/"

const PANEL_POS := ScenarioPicker.PANEL_POS
const EXTRA_OFFSET_Y := ScenarioPicker.EXTRA_OFFSET_Y
const TITLE_RECT := ScenarioPicker.TITLE_RECT
const LIST_X := ScenarioPicker.LIST_X
const LIST_TOP := 50.0
const LIST_W := ScenarioPicker.LIST_W
const ROW_H := 30.0
const ROWS := ["template", "players", "size", "water", "monsters", "seed"]
const SIZES := [36, 54, 72]
## A setting left to the seed.
const RANDOM := -1
const RANDOM_TEMPLATE := "Random"
## Tries, each with other random picks, before a map with Random settings
## gives up (a template may not fit the size it drew).
const RANDOM_TRIES := 8

var setup: Dictionary = _all_random(RandomMaps.default_setup())
## The fewest players the map may have: the hot-seat humans, two at least.
var min_players: int = 2
var selected_row: int = 0
var _templates: Array[Dictionary] = []
var _panel: Control
var _rows: Array[Button] = []
var _font: Font = null
var _title_value: Label
var _size_value: Label
var _difficulty_value: Label
var _description: Label
var _busy := false
var _thread: Thread = null
var _seed_typed := false
var _message := ""


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	_templates = RmgTemplate.available()

	var blocker := ColorRect.new()
	blocker.color = Color(0, 0, 0, 0)
	blocker.set_anchors_preset(Control.PRESET_FULL_RECT)
	blocker.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(blocker)

	_panel = Control.new()
	_panel.position = PANEL_POS
	_panel.size = Vector2(320, 459)
	_panel.mouse_filter = Control.MOUSE_FILTER_PASS
	add_child(_panel)
	_panel.add_child(UiKit.texture_rect(BG))
	_panel.add_child(UiKit.texture_rect(REQ_EXTRA_BG, Vector2(0, EXTRA_OFFSET_Y)))

	_font = UiKit.font_normal()
	_panel.add_child(UiKit.create_label("Random Map", TITLE_RECT.position, TITLE_RECT.size,
		_font, Color.WHITE, HORIZONTAL_ALIGNMENT_CENTER, VERTICAL_ALIGNMENT_CENTER))

	var y := LIST_TOP
	for i in ROWS.size():
		var row := Button.new()
		row.flat = true
		row.position = Vector2(LIST_X, y)
		row.size = Vector2(LIST_W, ROW_H)
		row.alignment = HORIZONTAL_ALIGNMENT_CENTER
		row.mouse_filter = Control.MOUSE_FILTER_STOP
		row.focus_mode = Control.FOCUS_NONE
		if _font != null:
			row.add_theme_font_override("font", _font)
			row.add_theme_font_size_override("font_size", _font.fixed_size)
		var empty := StyleBoxEmpty.new()
		for s in ["normal", "hover", "pressed", "focus"]:
			row.add_theme_stylebox_override(s, empty)
		var idx := i
		row.gui_input.connect(func(event: InputEvent) -> void: _on_row_input(idx, event))
		_panel.add_child(row)
		_rows.append(row)
		y += ROW_H

	_title_value = UiKit.create_label("", ScenarioPicker.SELECTED_NAME_POS,
		ScenarioPicker.SELECTED_NAME_SIZE, _font, Color.WHITE)
	_panel.add_child(_title_value)
	_size_value = UiKit.create_label("", ScenarioPicker.SIZE_LABEL_POS,
		ScenarioPicker.SIZE_LABEL_SIZE, _font, Color.WHITE)
	_panel.add_child(_size_value)
	_difficulty_value = UiKit.create_label("", ScenarioPicker.DIFF_LABEL_POS,
		ScenarioPicker.DIFF_LABEL_SIZE, _font, Color.WHITE)
	_panel.add_child(_difficulty_value)
	_description = UiKit.create_label("", ScenarioPicker.DESC_LABEL_POS,
		ScenarioPicker.DESC_LABEL_SIZE, _font, Color.WHITE, HORIZONTAL_ALIGNMENT_CENTER,
		VERTICAL_ALIGNMENT_TOP, 0, Color.BLACK, 2)
	_panel.add_child(_description)

	var okay := IcnButton.new()
	okay.setup(REQ_ICN, 1, "okay")
	okay.position = ScenarioPicker.OKAY_POS
	okay.pressed.connect(func(_a: String) -> void: _create())
	_panel.add_child(okay)
	var cancel := IcnButton.new()
	cancel.setup(REQ_ICN, 3, "cancel")
	cancel.position = ScenarioPicker.CANCEL_POS
	cancel.pressed.connect(func(_a: String) -> void: _cancel())
	_panel.add_child(cancel)
	_normalize()
	_refresh()


## The settings the panel opens with (the last map's, say).
func open(initial: Dictionary) -> void:
	for k: String in initial:
		setup[k] = initial[k]
	if is_inside_tree() and not _rows.is_empty():
		_normalize()
		_refresh()


## Keeps the settings consistent: a template for these players (else
## Classic), the players within its range, a known size.
func _normalize() -> void:
	if _templates.is_empty():
		return
	if int(setup.size) != RANDOM and not SIZES.has(int(setup.size)):
		setup.size = 72
	if int(setup.players) != RANDOM:
		setup.players = maxi(int(setup.players), min_players)
	if _random_template():
		return
	var t := _template()
	if String(t.name) != String(setup.template) or int(t.max_players) < min_players:
		setup.template = RmgTemplate.CLASSIC
		t = _template()
	if int(setup.players) != RANDOM:
		setup.players = clampi(int(setup.players), maxi(int(t.min_players), min_players),
			maxi(int(t.max_players), min_players))


static func _all_random(base: Dictionary) -> Dictionary:
	for k in ["players", "size", "water", "monsters"]:
		base[k] = RANDOM
	base.template = RANDOM_TEMPLATE
	return base


func _random_template() -> bool:
	return String(setup.template) == RANDOM_TEMPLATE


## The players a template takes here: [lo, hi].
func _player_range(t: Dictionary) -> Array[int]:
	var lo := maxi(int(t.get("min_players", 2)), min_players)
	return [lo, maxi(int(t.get("max_players", RmgTemplate.MAX_PLAYERS)), lo)]


## `current`'s neighbour `step` along `values` (the first if it is not there).
static func _cycle(values: Array, current: Variant, step: int) -> Variant:
	var i := values.find(current)
	return values[0] if i < 0 else values[posmod(i + step, values.size())]


func _template_index() -> int:
	for i in _templates.size():
		if String(_templates[i].name) == String(setup.template):
			return i
	return 0


func _template() -> Dictionary:
	return _templates[_template_index()] if not _templates.is_empty() else {}


func _fits(t: Dictionary, players: int) -> bool:
	if int(t.max_players) < min_players:
		return false
	return players == RANDOM or (players >= int(t.min_players) and players <= int(t.max_players))


func _change(row: int, step: int) -> void:
	if _busy:
		return
	match ROWS[row]:
		"template":
			var names: Array = [RANDOM_TEMPLATE]
			for t in _templates:
				if _fits(t, int(setup.players)):
					names.append(String(t.name))
			setup.template = _cycle(names, String(setup.template), step)
		"players":
			var r := _player_range({} if _random_template() else _template())
			setup.players = _cycle([RANDOM] + range(r[0], r[1] + 1), int(setup.players), step)
		"size":
			setup.size = _cycle([RANDOM] + SIZES, int(setup.size), step)
		"water":
			setup.water = _cycle([RANDOM] + range(RandomMaps.WATER_NAMES.size()), int(setup.water), step)
		"monsters":
			setup.monsters = _cycle([RANDOM] + range(RandomMaps.MONSTER_NAMES.size()),
				int(setup.monsters), step)
		"seed":
			setup.seed = randi_range(1, 99999)
			_seed_typed = false
	_set_description("")
	_refresh()


## A message for the description box ("" back to the help line).
func _set_description(text: String) -> void:
	_message = text
	_show(text)


func _show(text: String) -> void:
	_description.text = ScenarioPicker._wrap_text_to_width(_font, text,
		ScenarioPicker.DESC_LABEL_SIZE.x, 3) if _font != null else text


func _row_text(row: int) -> String:
	var key: String = ROWS[row]
	if key != "seed" and key != "template" and int(setup[key]) == RANDOM:
		return "%s: Random" % key.capitalize()
	match key:
		"template":
			return "Template: %s" % String(setup.template)
		"players":
			return "Players: %d" % int(setup.players)
		"size":
			return "Size: %s (%dx%d)" % [RandomMaps.SIZE_NAMES.get(int(setup.size), "?"),
				int(setup.size), int(setup.size)]
		"water":
			return "Water: %s" % RandomMaps.WATER_NAMES[int(setup.water)]
		"monsters":
			return "Monsters: %s" % RandomMaps.MONSTER_NAMES[int(setup.monsters)]
		"seed":
			return "Seed: %d" % int(setup.seed)
	return ""


func _refresh() -> void:
	for i in _rows.size():
		_rows[i].text = _row_text(i)
		SaveLoadDialog.color_row(_rows[i], i == selected_row)
	_title_value.text = RandomMaps.title(setup)
	_size_value.text = "Random" if int(setup.size) == RANDOM \
		else String(RandomMaps.SIZE_NAMES.get(int(setup.size), "?"))
	_difficulty_value.text = "Random" if int(setup.monsters) == RANDOM \
		else ["Easy", "Normal", "Hard"][clampi(int(setup.monsters), 0, 2)]
	if _message == "" and _random_template():
		_show("Any template, picked by the seed. Click a line to change it, right-click to go back.")
	elif _message == "":
		var t := _template()
		var players := "%d-%d players" % [int(t.get("min_players", 2)), int(t.get("max_players", 4))]
		if int(t.get("min_players", 2)) == int(t.get("max_players", 4)):
			players = "%d players" % int(t.get("min_players", 2))
		_show("%s, for %s. Click a line to change it, right-click to go back." % [
			String(setup.template), players])


func _on_row_input(row: int, event: InputEvent) -> void:
	if not (event is InputEventMouseButton) or not event.pressed:
		return
	var mb := event as InputEventMouseButton
	if mb.button_index == MOUSE_BUTTON_LEFT or mb.button_index == MOUSE_BUTTON_RIGHT:
		selected_row = row
		_change(row, 1 if mb.button_index == MOUSE_BUTTON_LEFT else -1)
		accept_event()


func _create() -> void:
	if _busy:
		return
	_busy = true
	_set_description("Making the map")
	# Let the text show before the work (a few seconds on a slow device).
	await get_tree().process_frame
	await get_tree().process_frame
	var s := setup.duplicate()
	var result: Dictionary
	_thread = Thread.new()
	if OS.has_feature("web") or _thread.start(_make.bind(s)) != OK:
		# (no threads in the browser build: the dots stand still)
		_set_description("Making the map...")
		await get_tree().process_frame
		_thread = null
		result = _make(s)
	else:
		# The dots count up while the generator works on its own thread.
		while _thread.is_alive():
			_set_description("Making the map" + ".".repeat(1 + Time.get_ticks_msec() / 400 % 3))
			await get_tree().process_frame
		result = _thread.wait_to_finish()
		_thread = null
	_busy = false
	if not result.ok:
		var why := String(result.error)
		if _random_template() or int(setup.size) == RANDOM:
			why = "No map came out of these settings. Try another seed."
		elif why.contains("no room") or why.contains("cannot be reached"):
			why = "The %s template does not fit this map size. Try a larger map or fewer players." \
				% String(setup.template)
		_set_description(why)
		return
	created.emit(result.info)
	queue_free()


## Makes the map, first drawing the Random settings from the seed; a draw
## that cannot be made is drawn again. (On the generator's thread.)
func _make(s: Dictionary) -> Dictionary:
	var result: Dictionary = {}
	var drawn := String(s.template) == RANDOM_TEMPLATE
	for k in ["players", "size", "water", "monsters"]:
		drawn = drawn or int(s[k]) == RANDOM
	for attempt in (RANDOM_TRIES if drawn else 1):
		result = RandomMaps.create(_resolve(s, attempt))
		if result.ok:
			break
	return result


## `s` with each Random setting drawn from its seed (and the try number).
func _resolve(s: Dictionary, attempt: int) -> Dictionary:
	var out := s.duplicate()
	var rng := RandomNumberGenerator.new()
	rng.seed = hash([int(s.seed), attempt])
	var t: Dictionary = {}
	if String(s.template) == RANDOM_TEMPLATE:
		var fits := _templates.filter(func(c: Dictionary) -> bool: return _fits(c, int(s.players)))
		t = fits[rng.randi_range(0, fits.size() - 1)] if not fits.is_empty() else _templates[0]
		out.template = String(t.name)
	else:
		for c in _templates:
			if String(c.name) == String(s.template):
				t = c
	out.template_text = String(t.get("text", ""))
	if int(s.players) == RANDOM:
		var r := _player_range(t)
		out.players = rng.randi_range(r[0], r[1])
	if int(s.size) == RANDOM:
		out.size = SIZES[rng.randi_range(0, SIZES.size() - 1)]
	if int(s.water) == RANDOM:
		out.water = rng.randi_range(0, RandomMaps.WATER_NAMES.size() - 1)
	if int(s.monsters) == RANDOM:
		out.monsters = rng.randi_range(0, RandomMaps.MONSTER_NAMES.size() - 1)
	return out


func _exit_tree() -> void:
	if _thread != null and _thread.is_started():
		_thread.wait_to_finish()


func _cancel() -> void:
	if _busy:
		return
	cancelled.emit()
	queue_free()


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	var handled := true
	match event.keycode:
		KEY_UP:
			selected_row = posmod(selected_row - 1, ROWS.size())
			_refresh()
		KEY_DOWN:
			selected_row = posmod(selected_row + 1, ROWS.size())
			_refresh()
		KEY_LEFT:
			_change(selected_row, -1)
		KEY_RIGHT, KEY_SPACE:
			_change(selected_row, 1)
		KEY_ENTER, KEY_KP_ENTER:
			_create()
		KEY_ESCAPE:
			_cancel()
		KEY_BACKSPACE:
			if ROWS[selected_row] == "seed" and not _busy:
				setup.seed = int(setup.seed) / 10
				_refresh()
		_:
			handled = false
			var digit: int = event.keycode - KEY_0 if event.keycode >= KEY_0 and event.keycode <= KEY_9 \
				else (event.keycode - KEY_KP_0 if event.keycode >= KEY_KP_0 and event.keycode <= KEY_KP_9 else -1)
			if digit >= 0 and ROWS[selected_row] == "seed" and not _busy:
				var base := int(setup.seed) if _seed_typed else 0
				setup.seed = mini(base * 10 + digit, 99999999)
				_seed_typed = true
				_set_description("")
				_refresh()
				handled = true
	if handled:
		get_viewport().set_input_as_handled()
