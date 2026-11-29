class_name MoveRangeOverlay
extends Node2D

## Shades the cells the active player stack can move to. The original game has
## no such overlay and leans on the hover cursor instead, which a touch screen
## never shows, so without it a player on a phone cannot see a unit's range.

## Half-extents of a grid cell's Voronoi hexagon for the 78x80 pitch: the
## flank edges sit at x = +-39, the top and bottom tips 49.5 px off centre and
## the shoulders 30.5 px off it.
const _HALF_W := 39.0
const _TIP := 49.5
const _SHOULDER := 30.5
const _INSET := 0.9
const FILL := Color(0.0, 0.0, 0.0, 0.28)
const EDGE := Color(1.0, 0.94, 0.55, 0.55)

var _cells: Array[Vector2i] = []
var _origin := Hex.ORIGIN
var _step := Hex.STEP

func _init() -> void:
	# Above the ground tiles (z = row), below obstacles and units (z = 100 + row).
	z_index = 50
	visible = false

## Shows every cell some reachable placement of `actor` would cover.
func show_for(state: BattleState, actor: BattleStack) -> void:
	var seen := {}
	_cells.clear()
	for anchor: Vector2i in state.reachable_for(actor):
		for cell: Vector2i in actor.cells_at(anchor):
			if not seen.has(cell):
				seen[cell] = true
				_cells.append(cell)
	visible = not _cells.is_empty()
	queue_redraw()

func clear() -> void:
	_cells.clear()
	visible = false
	queue_redraw()

func _draw() -> void:
	var half_y := _step.y * 0.5
	for cell in _cells:
		var c := Hex.to_pixel(cell.x, cell.y, _origin, _step) - Vector2(0.0, half_y)
		var pts := PackedVector2Array([
			c + Vector2(0.0, -_TIP) * _INSET,
			c + Vector2(_HALF_W, -_SHOULDER) * _INSET,
			c + Vector2(_HALF_W, _SHOULDER) * _INSET,
			c + Vector2(0.0, _TIP) * _INSET,
			c + Vector2(-_HALF_W, _SHOULDER) * _INSET,
			c + Vector2(-_HALF_W, -_SHOULDER) * _INSET,
		])
		draw_colored_polygon(pts, FILL)
		pts.append(pts[0])
		draw_polyline(pts, EDGE, 1.0, true)
