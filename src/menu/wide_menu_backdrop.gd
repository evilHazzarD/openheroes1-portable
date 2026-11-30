extends Control

## A JPEG file exported as it is (importer "keep"), so it is read here.
const LEFT_ART := "res://resources/menu/heroes_coastal_left.jpg"

static var _composed_left: ImageTexture

var content := Control.new()
var _bg_left: TextureRect
var _bg_center: TextureRect

func _ready() -> void:
	mouse_filter = MOUSE_FILTER_IGNORE
	_bg_left = TextureRect.new()
	_bg_left.mouse_filter = MOUSE_FILTER_IGNORE
	var art := Image.new()
	if art.load_jpg_from_buffer(FileAccess.get_file_as_bytes(LEFT_ART)) == OK:
		_bg_left.texture = ImageTexture.create_from_image(art)
	_bg_left.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_bg_left.size = _bg_left.texture.get_size()
	add_child(_bg_left)
	_bg_center = UiKit.texture_rect(UiKit.ART + "heroes.png")
	_bg_center.size = Vector2(640, 480)
	add_child(_bg_center)
	if _composed_left == null:
		_align_background_seam()
	if _composed_left != null:
		_bg_left.texture = _composed_left

	content.size = Vector2(640, 480)
	content.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(content)
	get_viewport().size_changed.connect(_layout)
	_layout()

func _layout() -> void:
	if not is_inside_tree():
		return
	var side_width := maxf(0.0, get_viewport_rect().size.x - 640.0)
	_bg_left.size.x = maxf(side_width, _bg_left.texture.get_width())
	_bg_left.position.x = side_width - _bg_left.size.x
	_bg_left.visible = side_width > 0.0
	_bg_center.position.x = side_width
	content.position.x = side_width

func _align_background_seam() -> void:
	var extension := _bg_left.texture.get_image()
	var original := _bg_center.texture.get_image()
	if extension.is_compressed() and extension.decompress() != OK:
		return
	if original.is_compressed() and original.decompress() != OK:
		return
	var adjusted := Image.create_from_data(extension.get_width(), extension.get_height(),
			false, extension.get_format(), extension.get_data())
	# Replace the generated tower with the reflected edge of the original.
	var width := extension.get_width()
	var height := extension.get_height()
	const SOURCE_TOWER_LEFT := 395
	const MIRROR_WIDTH := 64
	const STRETCH_FROM := 310
	var tower_left := width - MIRROR_WIDTH
	for x in range(tower_left - 1, STRETCH_FROM - 1, -1):
		var source_x := roundi(remap(x, STRETCH_FROM, tower_left - 1, STRETCH_FROM, SOURCE_TOWER_LEFT - 1))
		for y in range(height):
			# Clear the generated eave before placing the original roof.
			var sample_x := 365 if source_x >= 372 and y < 100 else source_x
			adjusted.set_pixel(x, y, extension.get_pixel(sample_x, y))
	var tower := original.get_region(Rect2i(0, 0, MIRROR_WIDTH, height))
	# Mirror the banner and silhouette while keeping the windows asymmetric.
	tower.blit_rect(original, Rect2i(6, 105, 12, 29), Vector2i(6, 73))
	tower.blit_rect(original, Rect2i(1, 190, 23, 34), Vector2i(1, 153))
	tower.blit_rect(original, Rect2i(6, 303, 12, 33), Vector2i(6, 250))
	tower.blit_rect(original, Rect2i(6, 310, 12, 33), Vector2i(6, 353))
	tower.flip_x()
	tower.convert(adjusted.get_format())
	adjusted.blit_rect(tower, Rect2i(Vector2i.ZERO, tower.get_size()), Vector2i(tower_left, 0))
	# Carry the stone shoulder under the roof bracket past the main crop.
	for x in range(MIRROR_WIDTH, MIRROR_WIDTH + 7):
		var shoulder_end := 69 - (x - MIRROR_WIDTH) * 4
		for y in range(33, shoulder_end):
			var pixel := original.get_pixel(x, y)
			if pixel.r > pixel.g and pixel.g >= pixel.b:
				adjusted.set_pixel(width - 1 - x, y, pixel)
	# Carry the shaded eave underneath the green roof into the reflection.
	const ROOF_WIDTH := 100
	const ROOF_HEIGHT := 37
	for y in range(ROOF_HEIGHT):
		var roof_end := MIRROR_WIDTH - 1
		for x in range(MIRROR_WIDTH, ROOF_WIDTH):
			var pixel := original.get_pixel(x, y)
			if pixel.g > pixel.r and pixel.g > pixel.b:
				roof_end = x
		# Include the dark outlines and stone between the green roof
		# pixels and the tower edge, so the overhang stays connected.
		for x in range(MIRROR_WIDTH, roof_end + 1):
			adjusted.set_pixel(width - 1 - x, y, original.get_pixel(x, y))
	for x in range(MIRROR_WIDTH, ROOF_WIDTH):
		var eave_end := -1
		for y in range(ROOF_HEIGHT):
			var pixel := original.get_pixel(x, y)
			if pixel.g > pixel.r and pixel.g > pixel.b:
				eave_end = y
		if eave_end >= 0:
			# The underside tapers away from the tower into the roof tip.
			var underside := maxi(3, 20 - (x - MIRROR_WIDTH) / 2)
			for y in range(eave_end + 1, eave_end + underside):
				var pixel := original.get_pixel(x, y)
				if pixel.r >= pixel.b:
					adjusted.set_pixel(width - 1 - x, y, pixel)
	# Blend only the grass past the tower's left contour.
	for x in range(20):
		var fade := smoothstep(0.0, 20.0, float(x))
		for y in range(420, height):
			var pixel := tower.get_pixel(x, y)
			var ground := adjusted.get_pixel(tower_left - 1 - x, y)
			if pixel.g > pixel.r and ground.g > ground.r:
				adjusted.set_pixel(tower_left + x, y, ground.lerp(pixel, fade))
	_composed_left = ImageTexture.create_from_image(adjusted)
