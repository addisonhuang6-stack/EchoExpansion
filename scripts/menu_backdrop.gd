class_name MenuBackdrop
extends Node2D

var elapsed := 0.0
var pulse_clock := 0.0


func _process(delta: float) -> void:
	elapsed += delta
	pulse_clock += delta
	if pulse_clock > 1.15:
		pulse_clock = 0.0
	queue_redraw()


func _draw() -> void:
	var size := get_viewport_rect().size
	draw_rect(Rect2(Vector2.ZERO, size), Color("#030407"))

	var center := size * Vector2(0.54, 0.52)
	var mouse := get_viewport().get_mouse_position()
	var direction := center.direction_to(mouse)
	if direction == Vector2.ZERO:
		direction = Vector2.RIGHT
	var half_angle := deg_to_rad(30.0)

	for ray_index in range(27):
		var ratio := float(ray_index) / 26.0
		var angle := lerpf(-half_angle, half_angle, ratio)
		var ray_direction := direction.rotated(angle)
		var length := minf(size.length() * 0.7, 930.0)
		var color := Color(0.35, 0.72, 0.88, 0.04 + 0.008 * sin(elapsed * 0.5 + ray_index))
		draw_line(center, center + ray_direction * length, color, 1.0, true)

	for ring_index in range(7):
		var progress := fmod(pulse_clock + ring_index / 7.0, 1.0)
		var radius := 70.0 + progress * 770.0
		var alpha := (1.0 - progress) * 0.17
		draw_arc(center, radius, direction.angle() - half_angle, direction.angle() + half_angle, 48, Color(0.55, 0.88, 1.0, alpha), 1.5, true)

	for satellite_index in range(18):
		var satellite_angle := elapsed * 0.05 + float(satellite_index) * 2.399
		var distance := 120.0 + fmod(float(satellite_index * 73), 460.0)
		var position := center + Vector2.from_angle(satellite_angle) * distance
		var alpha := 0.08 + 0.05 * sin(elapsed * 0.7 + satellite_index)
		draw_circle(position, 1.2 + float(satellite_index % 3) * 0.5, Color(0.7, 0.88, 1.0, alpha))

	draw_circle(center, 54.0, Color(0.03, 0.04, 0.06, 0.92))
	draw_arc(center, 54.0, 0, TAU, 72, Color(0.75, 0.88, 1.0, 0.14), 1.0, true)
	draw_circle(center, 12.0, Color(0.90, 0.96, 1.0, 0.9))
	draw_line(center, center + direction * 72.0, Color(0.9, 0.97, 1.0, 0.28), 1.0, true)

