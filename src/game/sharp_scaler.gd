extends Node
## Presents the game frame with sharp-bilinear scaling.
##
## The root renders at 480 pixels high. The adventure scene can widen it
## to fit the window. The title menu does the same and fills its extra width
## with purpose-made side scenery; other screens use the original 640x480 frame.
## Godot's own
## upscale is nearest-neighbour at a fractional factor, which makes some source
## pixels one screen pixel wider than others (at 2.25x every fourth row is 3 px
## tall and the rest 2 px). This node draws a second, window-sized viewport on
## top of the root's, where a screen pixel that straddles two source pixels
## shows its share of each: every source pixel comes out the same size, flat
## inside, with one screen pixel of blend at its edges. At a whole-number scale
## the result is plain nearest-neighbour.

const SHADER := preload("res://src/game/sharp_bilinear.gdshader")
const BASE := Vector2i(640, 480)
const TOUCH_PRESENTATION := &"touch_presentation"
## A scene in one of these groups keeps the 640x480 frame, and the bars beside
## it show these walls instead of black: [left, right]. They are JPEG files at
## the frame's resolution (480 high), exported as they are (importer "keep")
## and scaled with the frame, smoothed.
const WINGS := {
	&"town_wings_warlock": ["res://resources/town/warlock_wing_left.jpg", "res://resources/town/warlock_wing_right.jpg"],
	&"town_wings_sorceress": ["res://resources/town/sorceress_wing_left.jpg", "res://resources/town/sorceress_wing_right.jpg"],
	&"town_wings_barbarian": ["res://resources/town/barbarian_wing_left.jpg", "res://resources/town/barbarian_wing_right.jpg"],
	&"town_wings_knight": ["res://resources/town/knight_wing_left.jpg", "res://resources/town/knight_wing_right.jpg"],
	&"hero_wings": ["res://resources/hero/hero_wing_left.jpg", "res://resources/hero/hero_wing_right.jpg"],
}

var _viewport: RID
var _canvas: RID
var _backdrop: RID
var _frame: RID
var _material: ShaderMaterial
var _window_size := Vector2i.ZERO
var _frame_size := BASE
var _safe_rect := Rect2i()
var _wings: StringName = &""
## Beside the frame the game's cursor would be cut off at the frame's edge:
## with the walls up it is drawn here, over the whole window, instead.
var _cursor: RID
var _frame_rect := Rect2()
var _wing_textures := {}   # group -> [left, right]

func _ready() -> void:
	if OS.has_feature("web"):
		_layout()
		return
	var rs := RenderingServer
	var root_viewport := get_tree().root.get_viewport_rid()
	_viewport = rs.viewport_create()
	rs.viewport_set_active(_viewport, true)
	rs.viewport_set_update_mode(_viewport, RenderingServer.VIEWPORT_UPDATE_ALWAYS)
	rs.viewport_set_transparent_background(_viewport, false)
	rs.viewport_set_disable_3d(_viewport, true)
	# Viewports render children first, so this makes the root's frame ready
	# before it is sampled and keeps our blit after the root's on screen.
	rs.viewport_set_parent_viewport(root_viewport, _viewport)
	_canvas = rs.canvas_create()
	rs.viewport_attach_canvas(_viewport, _canvas)
	_backdrop = rs.canvas_item_create()
	rs.canvas_item_set_parent(_backdrop, _canvas)
	_frame = rs.canvas_item_create()
	rs.canvas_item_set_parent(_frame, _canvas)
	# The shader blends texels itself; it reads them at their centres, so the
	# filter must not mix in a neighbour.
	rs.canvas_item_set_default_texture_filter(_frame, RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_NEAREST)
	_cursor = rs.canvas_item_create()
	rs.canvas_item_set_parent(_cursor, _canvas)
	rs.canvas_item_set_default_texture_filter(_cursor, RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_NEAREST)
	_material = ShaderMaterial.new()
	_material.shader = SHADER
	rs.canvas_item_set_material(_frame, _material.get_rid())
	_layout()

func _process(_delta: float) -> void:
	var window := DisplayServer.window_get_size()
	var safe := _safe_window_rect(window)
	if window != _window_size or safe != _safe_rect or _game_frame_size(safe.size) != _frame_size \
			or _wants_wings() != _wings:
		_layout()
	_draw_cursor()

## The game's cursor over the frame and the walls alike, at the frame's scale;
## the one inside the frame is hidden meanwhile.
func _draw_cursor() -> void:
	if not _cursor.is_valid():
		return
	var rs := RenderingServer
	rs.canvas_item_clear(_cursor)
	var cursor: SoftwareCursor = Game.cursor if Game != null else null
	if cursor == null:
		return
	cursor.visible = _wings == &""
	if _wings == &"" or not cursor.is_cursor_visible() or cursor.current_texture == null:
		return
	if not (OS.has_feature("android") or OS.has_feature("ios")):
		var mouse := DisplayServer.mouse_get_position() - DisplayServer.window_get_position()
		if not Rect2i(Vector2i.ZERO, _window_size).has_point(mouse) \
				or not DisplayServer.window_is_focused():
			return
	var scale := _frame_rect.size.y / BASE.y
	var at := Pointer.position(get_tree().root) - cursor.current_hotspot
	var tex := cursor.current_texture
	rs.canvas_item_add_texture_rect(_cursor,
			Rect2(_frame_rect.position + at * scale, tex.get_size() * scale), tex.get_rid())

static func _safe_window_rect(window: Vector2i) -> Rect2i:
	var bounds := Rect2i(Vector2i.ZERO, window)
	if OS.has_feature("android") or OS.has_feature("ios"):
		var safe := DisplayServer.get_display_safe_area()
		safe.position -= DisplayServer.window_get_position()
		safe = safe.intersection(bounds)
		if safe.has_area():
			return safe
	return bounds

func _game_frame_size(window: Vector2i) -> Vector2i:
	var scene := get_tree().current_scene
	# Godot clears current_scene temporarily while switching scenes. Keep the
	# presented frame size until the next scene can tell us what it needs.
	if scene == null:
		return _frame_size
	if (scene.is_in_group("wide_adventure") or scene.is_in_group("wide_menu")) \
			and window.y > 0 and not DevFlags.shot_mode():
		return Vector2i(maxi(BASE.x, roundi(float(window.x) * BASE.y / window.y)), BASE.y)
	return BASE

func _exit_tree() -> void:
	if not _viewport.is_valid():
		return
	var rs := RenderingServer
	rs.viewport_set_parent_viewport(get_tree().root.get_viewport_rid(), RID())
	for rid in [_cursor, _frame, _backdrop, _canvas, _viewport]:
		rs.free_rid(rid)

func _layout() -> void:
	var rs := RenderingServer
	var window := DisplayServer.window_get_size()
	if window.x <= 0 or window.y <= 0:
		return
	_window_size = window
	var root := get_tree().root
	_safe_rect = _safe_window_rect(_window_size)
	_frame_size = _game_frame_size(_safe_rect.size)
	root.content_scale_size = _frame_size
	if OS.has_feature("web"):
		return
	var rect := present_rect(_safe_rect.size, _frame_size)
	rect.position += _safe_rect.position
	# Native events still arrive relative to Godot's un-inset presentation.
	# The touch bridge converts them to coordinates in the displayed frame.
	if OS.has_feature("android") or OS.has_feature("ios"):
		var native := present_rect(_window_size, _frame_size)
		var ratio := Vector2(native.size) / Vector2(rect.size)
		var shift := Vector2(native.position - rect.position) * Vector2(_frame_size) / Vector2(rect.size)
		root.set_meta(TOUCH_PRESENTATION, Transform2D(Vector2(ratio.x, 0), Vector2(0, ratio.y), shift))
	rs.viewport_set_size(_viewport, _window_size.x, _window_size.y)
	rs.canvas_item_clear(_backdrop)
	rs.canvas_item_add_rect(_backdrop, Rect2(Vector2.ZERO, _window_size), Color.BLACK)
	_wings = _wants_wings()
	_frame_rect = Rect2(rect)
	if _wings != &"":
		_draw_wings(_wings, Rect2(rect))
	rs.canvas_item_clear(_frame)
	var texture := rs.viewport_get_texture(get_tree().root.get_viewport_rid())
	rs.canvas_item_add_texture_rect(_frame, rect, texture)
	_material.set_shader_parameter("scale", Vector2(rect.size) / Vector2(_frame_size))
	rs.viewport_attach_to_screen(_viewport, Rect2(Vector2.ZERO, _window_size), DisplayServer.MAIN_WINDOW_ID)

## The group of WINGS the current scene is in, or &"".
func _wants_wings() -> StringName:
	var scene := get_tree().current_scene
	if scene == null or DevFlags.shot_mode():
		return &""
	for group: StringName in WINGS:
		if scene.is_in_group(group):
			return group
	return &""

## The walls either side of the frame, at the frame's scale, ending against it.
func _draw_wings(group: StringName, frame: Rect2) -> void:
	if not _wing_textures.has(group):
		var pair: Array[Texture2D] = []
		for path: String in WINGS[group]:
			var image := Image.new()
			if image.load_jpg_from_buffer(FileAccess.get_file_as_bytes(path)) != OK:
				return
			image.generate_mipmaps()
			pair.append(ImageTexture.create_from_image(image))
		_wing_textures[group] = pair
	# Each wall the frame's height, against the frame; what does not fit in
	# the window is cut off at its outer edge, as the wide menu's art is.
	var left: Texture2D = _wing_textures[group][0]
	var right: Texture2D = _wing_textures[group][1]
	var lw := left.get_width() * frame.size.y / left.get_height()
	var rw := right.get_width() * frame.size.y / right.get_height()
	_draw_clipped(left, Rect2(frame.position.x - lw, frame.position.y, lw, frame.size.y))
	_draw_clipped(right, Rect2(frame.end.x, frame.position.y, rw, frame.size.y))

## `tex` stretched over `dest`, but only the part inside the safe area: a
## phone's notch and rounded corners stay black.
func _draw_clipped(tex: Texture2D, dest: Rect2) -> void:
	var shown := dest.intersection(Rect2(_safe_rect))
	if shown.size.x <= 0.0 or shown.size.y <= 0.0:
		return
	var k := tex.get_size() / dest.size
	var src := Rect2((shown.position - dest.position) * k, shown.size * k)
	RenderingServer.canvas_item_add_texture_rect_region(_backdrop, shown, tex.get_rid(), src)

## Where the root window puts its game frame in a window of `window` pixels:
## Window._update_viewport_size's arithmetic for stretch mode "viewport",
## aspect "keep", fractional scale. Mouse input is mapped through that rect, so
## the frame must land on exactly the same pixels.
static func present_rect(window: Vector2i, frame_size: Vector2i = BASE) -> Rect2i:
	if window.x <= 0 or window.y <= 0:
		return Rect2i()
	var base := Vector2(frame_size)
	var video := Vector2(window)
	var screen := video
	var base_aspect := base.aspect()
	if not is_equal_approx(base_aspect, video.aspect()):
		if base_aspect < video.aspect():
			screen = Vector2(video.y * base_aspect, video.y)
		else:
			screen = Vector2(video.x, video.x / base_aspect)
	screen = screen.floor()
	var margin := Vector2.ZERO
	if screen.x < video.x:
		margin.x = roundf((video.x - screen.x) / 2.0)
	if screen.y < video.y:
		margin.y = roundf((video.y - screen.y) / 2.0)
	return Rect2i(Vector2i(margin), Vector2i(screen))
