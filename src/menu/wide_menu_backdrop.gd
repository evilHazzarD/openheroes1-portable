extends Control

## A JPEG file exported as it is (importer "keep"), so it is read here. It
## is larger than the frame and shrunk, smoothed, to the frame's height.
const LEFT_ART := "res://resources/menu/heroes_coastal_left.jpg"

var content := Control.new()
var _bg_left: TextureRect
var _bg_center: TextureRect

func _ready() -> void:
	mouse_filter = MOUSE_FILTER_IGNORE
	_bg_left = TextureRect.new()
	_bg_left.mouse_filter = MOUSE_FILTER_IGNORE
	var art := Image.new()
	if art.load_jpg_from_buffer(FileAccess.get_file_as_bytes(LEFT_ART)) == OK:
		art.generate_mipmaps()
		_bg_left.texture = ImageTexture.create_from_image(art)
	_bg_left.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	_bg_left.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_bg_left.size = Vector2(_art_width(), 480)
	add_child(_bg_left)
	_bg_center = UiKit.texture_rect(UiKit.ART + "heroes.png")
	_bg_center.size = Vector2(640, 480)
	add_child(_bg_center)

	content.size = Vector2(640, 480)
	content.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(content)
	get_viewport().size_changed.connect(_layout)
	_layout()

func _layout() -> void:
	if not is_inside_tree():
		return
	var side_width := maxf(0.0, get_viewport_rect().size.x - 640.0)
	_bg_left.size.x = maxf(side_width, _art_width())
	_bg_left.position.x = side_width - _bg_left.size.x
	_bg_left.visible = side_width > 0.0
	_bg_center.position.x = side_width
	content.position.x = side_width

## The left art's width at the frame's height.
func _art_width() -> float:
	var tex := _bg_left.texture
	return tex.get_width() * 480.0 / tex.get_height() if tex != null else 0.0
