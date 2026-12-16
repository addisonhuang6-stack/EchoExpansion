class_name EchoWorldView
extends Node2D

signal zoom_changed(zoom_percent: int)

var local_peer_id := 0
var snapshot: Dictionary = {}
var walls: Array[PackedVector2Array] = []
var wall_group_ids: Array[String] = []
var doors: Array = []
var obstacles: Array = []
var map_revision := -1

var camera: Camera2D
var local_font: Font

var sonar_pulses: Array = []
var sonar_cooldown_left := 0.0
var wall_seen_until: Dictionary = {}
var group_seen_until: Dictionary = {}
var enemy_seen_until: Dictionary = {}
var node_seen_until: Dictionary = {}
var decoy_seen_until: Dictionary = {}
var mine_seen_until: Dictionary = {}
var extraction_seen_until := 0.0
var passive_timer := 0.0
var local_clock := 0.0
var snapshot_clock := 0.0
var zoom_value := 1.0
var zoom_target := 1.0
var zoom_min := 0.55
var zoom_max := 1.9


func _ready() -> void:
	camera = Camera2D.new()
	camera.enabled = true
	camera.position_smoothing_enabled = true
	camera.position_smoothing_speed = 10.0
	add_child(camera)


func setup(peer_id: int, font: Font = null) -> void:
	local_peer_id = peer_id
	local_font = font


func set_active(active: bool) -> void:
	visible = active
	if camera != null:
		camera.enabled = active
	if active:
		queue_redraw()


func apply_snapshot(new_snapshot: Dictionary) -> void:
	snapshot = new_snapshot
	snapshot_clock = local_clock


func apply_map(
	new_map_revision: int,
	new_walls: Array,
	new_obstacles: Array = [],
	new_doors: Array = [],
	new_wall_group_ids: Array = []
) -> void:
	map_revision = new_map_revision
	walls.clear()
	for segment_value in new_walls:
		walls.append(segment_value)
	wall_group_ids.clear()
	for group_value in new_wall_group_ids:
		wall_group_ids.append(str(group_value))
	obstacles = new_obstacles.duplicate(true)
	doors = new_doors.duplicate(true)
	wall_seen_until.clear()
	group_seen_until.clear()
	queue_redraw()


func clear() -> void:
	snapshot = {}
	walls.clear()
	wall_group_ids.clear()
	doors.clear()
	obstacles.clear()
	map_revision = -1
	sonar_pulses.clear()
	passive_timer = 0.0
	sonar_cooldown_left = 0.0
	wall_seen_until.clear()
	group_seen_until.clear()
	enemy_seen_until.clear()
	node_seen_until.clear()
	decoy_seen_until.clear()
	mine_seen_until.clear()
	extraction_seen_until = 0.0
	zoom_value = 1.0
	zoom_target = 1.0
	if camera != null:
		camera.zoom = Vector2.ONE
	queue_redraw()


func trigger_sonar(passive: bool = false) -> bool:
	if not passive and sonar_cooldown_left > 0.0:
		return false
	var player := get_local_player()
	if player.is_empty() or player.get("downed", false) or player.get("waiting", false):
		return false
	var origin: Vector2 = player["pos"]
	var target := get_global_mouse_position()
	var direction := origin.direction_to(target)
	if direction == Vector2.ZERO:
		direction = Vector2.RIGHT
	var upgrades: Dictionary = player.get("upgrades", {})
	var angle_degrees := GameConfig.SONAR_ANGLE_DEG + int(upgrades.get("sonar_angle", 0)) * 10.0
	if not passive and upgrades.has("ghost_run"):
		return false
	var cooldown := GameConfig.sonar_cooldown(upgrades)
	var storm: bool = snapshot.get("environment", "") == "Echo Storm"
	var reach := 1.5 if upgrades.has("long_echo") and not passive else 1.0
	if passive:
		angle_degrees = 360.0
	var speed := GameConfig.SONAR_SPEED + int(upgrades.get("sonar_range", 0)) * 120.0
	var half_angle := deg_to_rad(angle_degrees) * 0.5
	var rays: Array = []
	var max_first_hit := 0.0
	for ray_index in range(GameConfig.SONAR_RAY_COUNT):
		var ratio := float(ray_index) / float(GameConfig.SONAR_RAY_COUNT - 1)
		var angle := lerpf(-half_angle, half_angle, ratio)
		var traced := _trace_sonar_ray(origin, direction.rotated(angle), 8 if storm else GameConfig.SONAR_MAX_BOUNCES)
		rays.append(traced)
		var hits: Array = traced["hits"]
		if not hits.is_empty():
			max_first_hit = maxf(max_first_hit, float(hits[0]["distance"]))
		else:
			max_first_hit = maxf(max_first_hit, float(traced["total_distance"]))
	var visible_travel := minf(
		GameConfig.SONAR_MAX_TRAVEL,
		max_first_hit + maxf(520.0, max_first_hit * 0.55)
	)
	visible_travel *= reach * (1.6 if storm else 1.0)
	if passive:
		visible_travel = 190.0
	if player.get("jammed", false):
		visible_travel = minf(visible_travel, 100.0 if passive else 200.0)
	var duration := maxf(visible_travel / speed + GameConfig.SONAR_FADE_TAIL, 0.9)
	sonar_pulses.append({
		"origin": origin,
		"direction": direction,
		"age": 0.0,
		"speed": speed,
		"max_travel": visible_travel,
		"duration": duration,
		"half_angle": half_angle,
		"color": GameConfig.player_color(int(player.get("color_index", 0))),
		"rays": rays,
		"revealed_walls": {},
		"revealed_groups": {},
		"revealed_enemies": {},
		"revealed_nodes": {},
		"revealed_decoys": {},
		"revealed_mines": {},
		"revealed_extraction": false,
	})
	if not passive:
		sonar_cooldown_left = cooldown
	queue_redraw()
	return true


func adjust_zoom(wheel_direction: int) -> void:
	if wheel_direction == 0:
		return
	zoom_target = clampf(zoom_target + float(wheel_direction) * 0.12, zoom_min, zoom_max)
	zoom_changed.emit(get_zoom_percent())


func get_zoom_percent() -> int:
	return int(round(zoom_target * 100.0))


func get_nearby_door(point: Vector2, radius: float) -> Dictionary:
	var nearest: Dictionary = {}
	var nearest_distance := radius
	for door_value in doors:
		var door: Dictionary = door_value
		var distance := point.distance_to(door["pos"])
		if distance <= nearest_distance:
			nearest = door
			nearest_distance = distance
	return nearest


func get_nearby_table(point: Vector2, radius: float) -> Dictionary:
	var nearest: Dictionary = {}
	var nearest_distance := radius
	for obstacle_value in obstacles:
		var obstacle: Dictionary = obstacle_value
		if not obstacle.get("interactive", false):
			continue
		var distance := _distance_to_obstacle(point, obstacle)
		if distance <= nearest_distance:
			nearest = obstacle
			nearest_distance = distance
	return nearest


func get_obstacle_distance(point: Vector2, obstacle: Dictionary) -> float:
	return _distance_to_obstacle(point, obstacle)


func _distance_to_obstacle(point: Vector2, obstacle: Dictionary) -> float:
	var points: PackedVector2Array = obstacle["points"]
	var nearest := INF
	for point_index in range(4):
		var closest := Geometry2D.get_closest_point_to_segment(
			point,
			points[point_index],
			points[(point_index + 1) % 4]
		)
		nearest = minf(nearest, point.distance_to(closest))
	return nearest


func get_local_player() -> Dictionary:
	for player_value in snapshot.get("players", []):
		var player: Dictionary = player_value
		if int(player.get("id", -1)) == local_peer_id:
			return player
	return {}


func get_aim_world_position() -> Vector2:
	return get_global_mouse_position()


func get_local_position() -> Vector2:
	var player := get_local_player()
	if player.is_empty():
		return Vector2.ZERO
	return player.get("pos", Vector2.ZERO)


func _process(delta: float) -> void:
	local_clock += delta
	passive_timer -= delta
	if passive_timer <= 0.0 and snapshot.get("phase") in ["playing", "extraction"]:
		if get_local_player().get("upgrades", {}).has("passive") and trigger_sonar(true):
			passive_timer = 3.0
	sonar_cooldown_left = maxf(sonar_cooldown_left - delta, 0.0)

	for index in range(sonar_pulses.size() - 1, -1, -1):
		var pulse: Dictionary = sonar_pulses[index]
		pulse["age"] = float(pulse["age"]) + delta
		if float(pulse["age"]) > float(pulse["duration"]):
			sonar_pulses.remove_at(index)

	_update_reveals()

	var local_player := get_local_player()
	if camera != null:
		zoom_value = lerpf(zoom_value, zoom_target, 1.0 - exp(-10.0 * delta))
		camera.zoom = Vector2.ONE * zoom_value
		if not local_player.is_empty():
			camera.position = local_player.get("pos", Vector2.ZERO)
		elif player_count() > 0:
			var first: Dictionary = snapshot["players"][0]
			camera.position = first.get("pos", Vector2.ZERO)
		else:
			camera.position = Vector2.ZERO
	queue_redraw()


func _update_reveals() -> void:
	var now := local_clock
	if sonar_pulses.is_empty():
		_prune_reveals(now)
		return
	for pulse_value in sonar_pulses:
		var pulse: Dictionary = pulse_value
		var current_travel := _pulse_radius(pulse)
		if current_travel <= 0.0:
			continue

		for ray_value in pulse["rays"]:
			var ray: Dictionary = ray_value
			for hit_value in ray["hits"]:
				var hit: Dictionary = hit_value
				if float(hit["distance"]) <= current_travel + 1.0:
					var wall_index := int(hit["wall_index"])
					if not pulse["revealed_walls"].has(wall_index):
						pulse["revealed_walls"][wall_index] = true
						wall_seen_until[wall_index] = now + GameConfig.SONAR_REVEAL_LINGER
					if wall_index < wall_group_ids.size():
						var group_id := wall_group_ids[wall_index]
						if (
							(group_id.begins_with("obstacle:") or group_id.begins_with("door:"))
							and not pulse["revealed_groups"].has(group_id)
						):
							pulse["revealed_groups"][group_id] = true
							group_seen_until[group_id] = now + GameConfig.SONAR_REVEAL_LINGER
		for door_value in doors:
			var door: Dictionary = door_value
			var group_id := str(door["group_id"])
			if pulse["revealed_groups"].has(group_id):
				continue
			if _pulse_reaches_point(pulse, door["pos"], 58.0):
				pulse["revealed_groups"][group_id] = true
				group_seen_until[group_id] = now + GameConfig.SONAR_REVEAL_LINGER

		for enemy_value in snapshot.get("enemies", []):
			var enemy: Dictionary = enemy_value
			if not enemy.get("alive", false):
				continue
			var enemy_id := int(enemy["id"])
			if not pulse["revealed_enemies"].has(enemy_id):
				if _pulse_reaches_point(pulse, enemy["pos"], GameConfig.ENEMY_RADIUS + 10.0):
					pulse["revealed_enemies"][enemy_id] = true
					enemy_seen_until[enemy_id] = now + GameConfig.SONAR_REVEAL_LINGER

		for node_value in snapshot.get("nodes", []):
			var node: Dictionary = node_value
			var node_id := int(node["id"])
			if not pulse["revealed_nodes"].has(node_id):
				if _pulse_reaches_point(pulse, node["pos"], GameConfig.NODE_RADIUS + 12.0):
					pulse["revealed_nodes"][node_id] = true
					node_seen_until[node_id] = now + GameConfig.SONAR_REVEAL_LINGER

		for decoy_value in snapshot.get("decoys", []):
			var decoy: Dictionary = decoy_value
			var decoy_id := int(decoy["id"])
			if not pulse["revealed_decoys"].has(decoy_id):
				if _pulse_reaches_point(pulse, decoy["pos"], 22.0):
					pulse["revealed_decoys"][decoy_id] = true
					decoy_seen_until[decoy_id] = now + GameConfig.SONAR_REVEAL_LINGER

		for mine_value in snapshot.get("mines", []):
			var mine: Dictionary = mine_value
			var mine_id := int(mine["id"])
			if not pulse["revealed_mines"].has(mine_id):
				if _pulse_reaches_point(pulse, mine["pos"], 22.0):
					pulse["revealed_mines"][mine_id] = true
					mine_seen_until[mine_id] = now + GameConfig.SONAR_REVEAL_LINGER

		if snapshot.get("phase", "") == "extraction":
			var extraction_position: Vector2 = snapshot.get("extraction_position", Vector2.ZERO)
			if not pulse["revealed_extraction"]:
				if _pulse_reaches_point(pulse, extraction_position, GameConfig.EXTRACTION_RADIUS):
					pulse["revealed_extraction"] = true
					extraction_seen_until = now + GameConfig.SONAR_REVEAL_LINGER

	_prune_reveals(now)


func _prune_reveals(now: float) -> void:
	for key in wall_seen_until.keys():
		if float(wall_seen_until[key]) <= now:
			wall_seen_until.erase(key)
	for key in group_seen_until.keys():
		if float(group_seen_until[key]) <= now:
			group_seen_until.erase(key)
	for key in enemy_seen_until.keys():
		if float(enemy_seen_until[key]) <= now:
			enemy_seen_until.erase(key)
	for key in node_seen_until.keys():
		if float(node_seen_until[key]) <= now:
			node_seen_until.erase(key)
	for key in decoy_seen_until.keys():
		if float(decoy_seen_until[key]) <= now:
			decoy_seen_until.erase(key)
	for key in mine_seen_until.keys():
		if float(mine_seen_until[key]) <= now:
			mine_seen_until.erase(key)


func _pulse_radius(pulse: Dictionary) -> float:
	var age := float(pulse["age"])
	return minf(age * float(pulse["speed"]), float(pulse["max_travel"]))


func _point_in_pulse(pulse: Dictionary, point: Vector2, radius: float) -> bool:
	var offset: Vector2 = point - pulse["origin"]
	var distance := offset.length()
	if distance > radius or distance < 1.0:
		return false
	var direction: Vector2 = pulse["direction"]
	var angle_difference := absf(wrapf(direction.angle_to(offset), -PI, PI))
	return angle_difference <= float(pulse["half_angle"])


func _has_line_of_sight(origin: Vector2, target: Vector2) -> bool:
	for wall in walls:
		var hit = Geometry2D.segment_intersects_segment(origin, target, wall[0], wall[1])
		if hit != null:
			if hit.distance_to(origin) > 3.0 and hit.distance_to(target) > 3.0:
				return false
	return true


func _trace_sonar_ray(origin: Vector2, initial_direction: Vector2, bounce_limit: int = GameConfig.SONAR_MAX_BOUNCES) -> Dictionary:
	var segments: Array = []
	var hits: Array = []
	var current := origin
	var direction := initial_direction.normalized()
	var traveled := 0.0
	var energy := 1.0

	for bounce_index in range(bounce_limit + 1):
		var remaining := GameConfig.SONAR_MAX_TRAVEL - traveled
		if remaining <= 0.5:
			break
		var wall_hit := _nearest_wall_hit(current + direction * 0.8, direction, remaining)
		if wall_hit.is_empty():
			var open_end := current + direction * remaining
			segments.append({
				"a": current,
				"b": open_end,
				"start": traveled,
				"end": traveled + remaining,
				"energy": energy * 0.34,
				"bounce": bounce_index,
			})
			traveled += remaining
			break

		var hit_point: Vector2 = wall_hit["point"]
		var hit_distance := current.distance_to(hit_point)
		if hit_distance < 0.35:
			break
		segments.append({
			"a": current,
			"b": hit_point,
			"start": traveled,
			"end": traveled + hit_distance,
			"energy": energy,
			"bounce": bounce_index,
		})
		traveled += hit_distance
		hits.append({
			"point": hit_point,
			"distance": traveled,
			"wall_index": int(wall_hit["wall_index"]),
			"energy": energy,
			"bounce": bounce_index,
		})
		if bounce_index >= bounce_limit:
			break

		var wall: PackedVector2Array = walls[int(wall_hit["wall_index"])]
		var wall_direction := wall[0].direction_to(wall[1]).normalized()
		var normal := Vector2(-wall_direction.y, wall_direction.x)
		if normal.dot(direction) > 0.0:
			normal = -normal
		direction = direction.bounce(normal).normalized()
		current = hit_point + direction * 1.1
		energy *= 0.76 if bounce_limit > GameConfig.SONAR_MAX_BOUNCES else 0.48

	return {
		"segments": segments,
		"hits": hits,
		"total_distance": traveled,
	}


func _nearest_wall_hit(origin: Vector2, direction: Vector2, max_distance: float) -> Dictionary:
	var end_point := origin + direction * max_distance
	var best_distance := INF
	var best_wall := -1
	var best_point := Vector2.INF
	for wall_index in range(walls.size()):
		var wall := walls[wall_index]
		var hit = Geometry2D.segment_intersects_segment(origin, end_point, wall[0], wall[1])
		if hit == null:
			continue
		var hit_distance := origin.distance_to(hit)
		if hit_distance < 0.5 or hit_distance >= best_distance:
			continue
		best_distance = hit_distance
		best_wall = wall_index
		best_point = hit
	if best_wall < 0:
		return {}
	return {
		"point": best_point,
		"distance": best_distance,
		"wall_index": best_wall,
	}


func _pulse_reaches_point(pulse: Dictionary, point: Vector2, padding: float) -> bool:
	var travel := _pulse_radius(pulse)
	if travel <= 0.0:
		return false
	if _point_in_pulse(pulse, point, travel) and _has_line_of_sight(pulse["origin"], point):
		return true
	for ray_value in pulse["rays"]:
		var ray: Dictionary = ray_value
		for segment_value in ray["segments"]:
			var segment: Dictionary = segment_value
			var segment_start := float(segment["start"])
			if segment_start > travel:
				break
			var segment_end := minf(float(segment["end"]), travel)
			var visible_length := segment_end - segment_start
			if visible_length <= 0.0:
				continue
			var a: Vector2 = segment["a"]
			var b: Vector2 = segment["b"]
			var direction := a.direction_to(b)
			var visible_end := a + direction * visible_length
			var nearest := Geometry2D.get_closest_point_to_segment(point, a, visible_end)
			if nearest.distance_to(point) <= padding:
				return true
	return false


func _ray_front(ray: Dictionary, travel: float) -> Dictionary:
	for segment_value in ray["segments"]:
		var segment: Dictionary = segment_value
		if travel <= float(segment["end"]):
			var a: Vector2 = segment["a"]
			var b: Vector2 = segment["b"]
			var direction := a.direction_to(b)
			var local_distance := maxf(travel - float(segment["start"]), 0.0)
			return {
				"point": a + direction * minf(local_distance, a.distance_to(b)),
				"direction": direction,
				"energy": float(segment["energy"]),
				"bounce": int(segment["bounce"]),
			}
	return {}


func _draw() -> void:
	draw_rect(Rect2(-100000.0, -100000.0, 200000.0, 200000.0), Color("#030407"))
	_draw_ambient_ground()
	_draw_sonar()
	_draw_walls()
	_draw_architectural_objects()
	_draw_world_objects()
	_draw_players()
	_draw_enemy_arrow()
	_draw_objective_guides()
	_draw_breath_meter()


func _draw_objective_guides() -> void:
	var player := get_local_player()
	if player.is_empty() or player.waiting or player.downed or local_font == null:
		return
	var origin: Vector2 = player.pos
	var occupied: Array[Vector2] = []
	var route: PackedVector2Array = player.get("route", PackedVector2Array())
	if Input.is_action_pressed("guide"):
		for index in range(route.size()):
			var progress := float(index) / route.size()
			var wave := 0.5 + 0.5 * cos(progress * TAU - local_clock * 5.0)
			draw_circle(route[index], (2.0 + wave * 1.8) / zoom_value, Color(0.45, 0.92, 1.0, (1.0 - progress) * 0.9))
	if snapshot.phase == "extraction":
		if origin.distance_to(snapshot.extraction_position) > GameConfig.EXTRACTION_RADIUS:
			_draw_guide(origin, snapshot.extraction_position, "EXIT", Color.WHITE, occupied)
	elif snapshot.phase == "playing":
		for index in range(snapshot.nodes.size()):
			var node: Dictionary = snapshot.nodes[index]
			if not node.active and not node.get("locked", false):
				_draw_guide(origin, node.pos, String.chr(65 + index), Color("#ffcf6a"), occupied)


func _draw_guide(origin: Vector2, target: Vector2, label: String, tint: Color, occupied: Array[Vector2]) -> void:
	var direction := origin.direction_to(target)
	var distance := origin.distance_to(target) * zoom_value
	var limit := get_viewport_rect().size.y * 0.37
	var distant := distance > limit
	var anchor := direction * minf(distance, limit)
	var offset := GameConfig.NODE_RADIUS * zoom_value + 20.0
	var marker := anchor + Vector2.UP * offset
	if marker.length() < GameConfig.PLAYER_RADIUS * zoom_value + 24.0:
		marker = anchor + Vector2.RIGHT * offset
	if distant:
		marker = anchor - direction * 38.0
	# Keep bearings distinct when several nodes are in the same distant room.
	for previous in occupied:
		if marker.distance_to(previous) < 50.0:
			marker = previous - direction * 52.0
	occupied.append(marker)
	var pulse := 0.5 + 0.5 * sin(local_clock * 4.0)
	draw_set_transform(origin, 0.0, Vector2.ONE / zoom_value)
	if distant:
		var tip := marker + direction * (37.0 + pulse * 3.0 if label == "EXIT" else 26.0 + pulse * 4.0)
		var wing := direction.orthogonal() * 6.0
		draw_colored_polygon(PackedVector2Array([tip, tip - direction * 10.0 + wing, tip - direction * 10.0 - wing]), tint)
	else:
		var radius := GameConfig.NODE_RADIUS * zoom_value + 4.0 + pulse * 5.0
		draw_arc(anchor, radius, 0, TAU, 48, Color(tint, 0.4 + pulse * 0.32), 1.6, true)
	var width := 24.0 if label.length() == 1 else 46.0
	var badge := Rect2(marker - Vector2(width, 22.0) * 0.5, Vector2(width, 22.0))
	draw_rect(badge, Color("#09121c"))
	draw_rect(badge, tint, false, 1.0)
	draw_string(local_font, badge.position + Vector2(0, 16), label, HORIZONTAL_ALIGNMENT_CENTER, width, 14, tint)
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


func _draw_breath_meter() -> void:
	var player := get_local_player()
	var check: Dictionary = player.get("breath", {})
	if not check.has("round") or player.downed or player.waiting or local_font == null:
		return
	if snapshot.phase not in ["playing", "extraction"]:
		return
	var elapsed: float = snapshot.server_time - check.start + minf(local_clock - snapshot_clock, 0.15)
	var scale_factor := 1.0 / zoom_value
	var origin: Vector2 = player.pos + Vector2.DOWN * (40.0 + 38.0 * scale_factor)
	draw_set_transform(origin, 0.0, Vector2.ONE * scale_factor)
	draw_rect(Rect2(-118, -26, 236, 54), Color("#06131ef2"))
	var required: int = snapshot.difficulty.checks
	var text := "Hidden %d/%d   F in green" % [check.completed + 1, required]
	var tint := Color("#92e9ff")
	if check.has("success"):
		text = "Exposed • Try again"
		if check.success:
			text = "Hidden • Breath steady" if check.completed >= required else "Hidden • Steady %d/%d" % [check.completed, required]
		tint = Color("#78ebbe") if check.success else Color("#ff8895")
	else:
		var rate := 200.0 / GameConfig.BREATH_DURATION
		var left := -100.0 + (float(check.target) - GameConfig.breath_window(player.upgrades)) * rate
		draw_rect(Rect2(-100, 8, 200, 6), Color("#324755"))
		draw_rect(Rect2(left, 5, GameConfig.breath_window(player.upgrades) * 2.0 * rate, 12), Color("#55dab0"))
		var x := clampf(-100.0 + elapsed * rate, -100.0, 100.0)
		draw_line(Vector2(x, 0), Vector2(x, 22), Color.WHITE, 3.0)
	draw_string(local_font, Vector2(-116, 6 if check.has("success") else -4), text, HORIZONTAL_ALIGNMENT_CENTER, 232, 15, tint)
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


func _draw_ambient_ground() -> void:
	var player := get_local_player()
	if player.is_empty():
		return
	var center: Vector2 = player["pos"]
	var radius := GameConfig.AMBIENT_REVEAL_RADIUS
	var step := 28.0
	var min_x := floori((center.x - radius) / step) * int(step)
	var max_x := ceili((center.x + radius) / step) * int(step)
	var min_y := floori((center.y - radius) / step) * int(step)
	var max_y := ceili((center.y + radius) / step) * int(step)
	for y in range(min_y, max_y + 1, int(step)):
		for x in range(min_x, max_x + 1, int(step)):
			var jitter_seed := hash("%d:%d" % [x, y])
			var jitter := Vector2(
				float(jitter_seed & 7) - 3.5,
				float((jitter_seed >> 3) & 7) - 3.5
			)
			var point := Vector2(x, y) + jitter
			var alpha := _ambient_alpha_at(point)
			if alpha <= 0.01:
				continue
			draw_circle(point, 0.8, Color(0.43, 0.58, 0.64, alpha * 0.22))


func _draw_sonar() -> void:
	for pulse_value in sonar_pulses:
		var pulse: Dictionary = pulse_value
		var travel := _pulse_radius(pulse)
		if travel <= 0.0:
			continue
		var base_color: Color = pulse["color"]
		var life_ratio := clampf(float(pulse["age"]) / maxf(float(pulse["duration"]), 0.001), 0.0, 1.0)
		var alpha := 0.52 * (1.0 - life_ratio * 0.72)
		var front_points: Array[Vector2] = []

		for ray_value in pulse["rays"]:
			var ray: Dictionary = ray_value
			for segment_value in ray["segments"]:
				var segment: Dictionary = segment_value
				var segment_start := float(segment["start"])
				if segment_start > travel:
					break
				var segment_end := minf(float(segment["end"]), travel)
				if segment_end <= segment_start:
					continue
				var a: Vector2 = segment["a"]
				var b: Vector2 = segment["b"]
				var segment_direction := a.direction_to(b)
				var visible_end := a + segment_direction * (segment_end - segment_start)
				var segment_energy := float(segment["energy"])
				var segment_color := base_color
				segment_color.a = alpha * (0.006 + segment_energy * 0.032)
				draw_line(a, visible_end, segment_color, 1.0, true)

				var trail_start := maxf(segment_start, travel - 32.0)
				var trail_end := minf(segment_end, travel)
				if trail_end > trail_start:
					var trail_a := a + segment_direction * (trail_start - segment_start)
					var trail_b := a + segment_direction * (trail_end - segment_start)
					var trail_color := base_color
					trail_color.a = alpha * (0.12 + segment_energy * 0.38)
					draw_line(trail_a, trail_b, Color(trail_color.r, trail_color.g, trail_color.b, trail_color.a * 0.13), 4.0, true)
					draw_line(trail_a, trail_b, trail_color, 1.25, true)

			var front := _ray_front(ray, travel)
			if not front.is_empty():
				var front_point: Vector2 = front["point"]
				front_points.append(front_point)
				var front_direction: Vector2 = front["direction"]
				var perpendicular := front_direction.rotated(PI * 0.5)
				var front_color := base_color
				front_color.a = alpha * (0.62 + float(front["energy"]) * 0.35)
				draw_line(
					front_point - perpendicular * 5.0,
					front_point + perpendicular * 5.0,
					front_color,
					1.8,
					true
				)
				draw_circle(front_point, 1.4, Color(base_color.r, base_color.g, base_color.b, front_color.a))

			for hit_value in ray["hits"]:
				var hit: Dictionary = hit_value
				var hit_distance := float(hit["distance"])
				if hit_distance > travel:
					continue
				var since_hit := travel - hit_distance
				if since_hit > 230.0:
					continue
				var impact_ratio := 1.0 - clampf(since_hit / 230.0, 0.0, 1.0)
				var impact_position: Vector2 = hit["point"]
				var impact_color := base_color
				impact_color.a = alpha * impact_ratio * 0.45
				draw_circle(impact_position, 2.0 + impact_ratio * 2.5, impact_color)
				impact_color.a *= 0.42
				draw_arc(
					impact_position,
					7.0 + (1.0 - impact_ratio) * 12.0,
					0.0,
					TAU,
					20,
					impact_color,
					1.0,
					true
				)

		for point_index in range(front_points.size() - 1):
			var point_a := front_points[point_index]
			var point_b := front_points[point_index + 1]
			if point_a.distance_to(point_b) > 105.0:
				continue
			var wave_color := base_color
			wave_color.a = alpha * 0.84
			draw_line(point_a, point_b, Color(base_color.r, base_color.g, base_color.b, wave_color.a * 0.14), 5.0, true)
			draw_line(point_a, point_b, wave_color, 1.35, true)


func _draw_walls() -> void:
	for wall_index in range(walls.size()):
		if wall_index < wall_group_ids.size():
			var group_id := wall_group_ids[wall_index]
			if group_id.begins_with("obstacle:") or group_id.begins_with("door:"):
				continue
		var wall := walls[wall_index]
		var sonar_visible := wall_seen_until.has(wall_index)
		if sonar_visible:
			draw_line(wall[0], wall[1], Color(0.2, 0.55, 0.7, 0.2), 7.0, true)
			draw_line(wall[0], wall[1], Color(0.72, 0.82, 0.92, 0.9), 2.0, true)
		else:
			_draw_clipped_ambient_line(wall[0], wall[1], Color(0.62, 0.76, 0.84, 0.92))

	for wall_value in snapshot.get("temporary_walls", []):
		var wall: Dictionary = wall_value
		var segment: PackedVector2Array = wall["segment"]
		var midpoint := (segment[0] + segment[1]) * 0.5
		var is_known_to_owner := false
		for pulse_value in sonar_pulses:
			var pulse: Dictionary = pulse_value
			if _pulse_reaches_point(pulse, midpoint, 26.0):
				is_known_to_owner = true
				break
		if is_known_to_owner:
			draw_line(segment[0], segment[1], Color(0.3, 0.9, 1.0, 0.18), 12.0, true)
			draw_line(segment[0], segment[1], Color(0.6, 0.95, 1.0, 0.9), 3.0, true)

	var local := get_local_player()
	if not local.is_empty():
		var origin: Vector2 = local["pos"]
		var aim := get_global_mouse_position()
		var direction := origin.direction_to(aim)
		if direction != Vector2.ZERO:
			draw_line(origin + direction * 28.0, origin + direction * 46.0, Color(1, 1, 1, 0.34), 1.0, true)


func _draw_architectural_objects() -> void:
	for obstacle_value in obstacles:
		var obstacle: Dictionary = obstacle_value
		var group_id := str(obstacle["group_id"])
		var sonar_visible := group_seen_until.has(group_id)
		var points: PackedVector2Array = obstacle["points"]
		if not sonar_visible:
			var ambient_edge_color := Color(0.64, 0.47, 0.28, 0.92) if obstacle.get("flipped", false) else Color(0.45, 0.67, 0.76, 0.9)
			for point_index in range(4):
				_draw_clipped_ambient_line(
					points[point_index],
					points[(point_index + 1) % 4],
					ambient_edge_color
				)
			continue
		var alpha_multiplier := 1.0
		var outline := PackedVector2Array([
			points[0],
			points[1],
			points[2],
			points[3],
			points[0],
		])
		var flipped := bool(obstacle.get("flipped", false))
		var outline_color := Color(0.64, 0.47, 0.28, 0.9 * alpha_multiplier) if flipped else Color(0.45, 0.67, 0.76, 0.78 * alpha_multiplier)
		var fill_color := Color(0.055, 0.045, 0.034, 0.94 * alpha_multiplier) if flipped else Color(0.035, 0.052, 0.067, 0.92 * alpha_multiplier)
		draw_colored_polygon(points, fill_color)
		draw_polyline(outline, outline_color, 1.7 if flipped else 1.6, true)
		var center: Vector2 = obstacle["center"]
		var size: Vector2 = obstacle["size"]
		if flipped:
			draw_line(points[0], points[2], Color(0.7, 0.5, 0.3, 0.62 * alpha_multiplier), 1.1, true)
			draw_line(points[1], points[3], Color(0.7, 0.5, 0.3, 0.62 * alpha_multiplier), 1.1, true)
		elif obstacle["kind"] == "Crate":
			draw_rect(Rect2(points[0], size).grow(-6.0), outline_color, false, 1.2)
			draw_line(points[0], points[2], outline_color, 1.5, true)
		elif obstacle["kind"] == "Vent Fan":
			draw_arc(center, 22.0, 0.0, TAU, 32, outline_color, 1.5, true)
			draw_circle(center, 4.0, outline_color)
			for blade in range(4):
				var direction := Vector2.from_angle(blade * PI * 0.5)
				draw_line(center + direction * 6.0, center + direction.rotated(0.48) * 17.0, outline_color, 4.0, true)
		elif obstacle["kind"] == "Barrier":
			var axis := Vector2.RIGHT if size.x > size.y else Vector2.DOWN
			var offset := axis * 5.0 + axis.orthogonal() * 8.0
			for stripe in range(-2, 3):
				var midpoint := center + axis * stripe * 18.0
				draw_line(midpoint - offset, midpoint + offset, outline_color, 3.0, true)
		elif size.x >= size.y:
			draw_line(
				center + Vector2(-size.x * 0.28, 0),
				center + Vector2(size.x * 0.28, 0),
				Color(0.42, 0.58, 0.65, 0.5 * alpha_multiplier),
				1.0,
				true
			)
		else:
			draw_line(
				center + Vector2(0, -size.y * 0.28),
				center + Vector2(0, size.y * 0.28),
				Color(0.42, 0.58, 0.65, 0.5 * alpha_multiplier),
				1.0,
				true
			)

	for door_value in doors:
		var door: Dictionary = door_value
		var group_id := str(door["group_id"])
		var sonar_visible := group_seen_until.has(group_id)
		var frame_a: Vector2 = door["frame_a"]
		var frame_b: Vector2 = door["frame_b"]
		var panel_b: Vector2 = door["panel_b"]
		var inward: Vector2 = door["inward"]
		var is_open := bool(door.get("open", true))
		if not sonar_visible:
			var ambient_door_color := Color(0.9, 0.73, 0.42, 0.95) if not is_open else Color(0.72, 0.91, 0.98, 0.92)
			_draw_clipped_ambient_line(frame_a, panel_b, ambient_door_color)
			continue
		var alpha_multiplier := 1.0
		var frame_color := Color(0.66, 0.82, 0.9, 0.9 * alpha_multiplier)
		draw_line(frame_a, frame_a + inward * 12.0, frame_color, 2.2, true)
		draw_line(frame_b, frame_b + inward * 12.0, frame_color, 2.2, true)
		draw_line(frame_a, panel_b, Color(0.35, 0.76, 0.86, 0.18 * alpha_multiplier), 6.0, true)
		draw_line(
			frame_a,
			panel_b,
			Color(0.9, 0.73, 0.42, 0.95 * alpha_multiplier) if not is_open else Color(0.72, 0.91, 0.98, 0.9 * alpha_multiplier),
			2.6 if not is_open else 2.2,
			true
		)
		draw_circle(frame_a, 3.0, frame_color)
		if is_open:
			var swing_radius := frame_a.distance_to(panel_b)
			draw_arc(
				frame_a,
				swing_radius,
				frame_a.angle_to(frame_b),
				frame_a.angle_to(panel_b),
				16,
				Color(0.55, 0.75, 0.83, 0.22 * alpha_multiplier),
				1.0,
				true
			)


func _draw_world_objects() -> void:
	for node_value in snapshot.get("nodes", []):
		var node: Dictionary = node_value
		var sonar_visible := node_seen_until.has(int(node["id"]))
		var ambient := _ambient_alpha_at(node["pos"])
		if not sonar_visible and ambient <= 0.01:
			continue
		var alpha_multiplier := 1.0 if sonar_visible else ambient
		var color: Color = Color("#ffcf6a") if not node.get("active", false) else Color("#6d737d")
		color.a *= alpha_multiplier
		draw_circle(node["pos"], GameConfig.NODE_RADIUS + 5.0, Color(color.r, color.g, color.b, 0.12 * alpha_multiplier))
		draw_arc(node["pos"], GameConfig.NODE_RADIUS, 0, TAU, 48, color, 2.0, true)
		if not node.get("active", false):
			draw_circle(node["pos"], 4.0, color)
		else:
			draw_line(node["pos"] + Vector2(-8, 0), node["pos"] + Vector2(8, 0), color, 2.0)
			draw_line(node["pos"] + Vector2(0, -8), node["pos"] + Vector2(0, 8), color, 2.0)

	for enemy_value in snapshot.get("enemies", []):
		var enemy: Dictionary = enemy_value
		if not enemy.get("alive", false):
			continue
		var sonar_visible := enemy_seen_until.has(int(enemy["id"]))
		var ambient := _ambient_alpha_at(enemy["pos"])
		if not sonar_visible and ambient <= 0.01:
			continue
		var alpha_multiplier := 1.0 if sonar_visible else ambient
		var position: Vector2 = enemy["pos"]
		var red := Color("#ff526d")
		draw_circle(position, GameConfig.ENEMY_RADIUS + 7.0, Color(red.r, red.g, red.b, 0.10 * alpha_multiplier))
		var points := PackedVector2Array([
			position + Vector2(0, -GameConfig.ENEMY_RADIUS),
			position + Vector2(GameConfig.ENEMY_RADIUS * 0.82, GameConfig.ENEMY_RADIUS * 0.62),
			position + Vector2(-GameConfig.ENEMY_RADIUS * 0.82, GameConfig.ENEMY_RADIUS * 0.62),
		])
		draw_colored_polygon(points, Color(0.95, 0.16, 0.28, 0.9 * alpha_multiplier))
		var kind: String = enemy.get("kind", "Hunter")
		if kind != "Hunter" and local_font != null:
			var caption := "Sleeping" if enemy.get("sleeping", false) else kind
			draw_string(local_font, position + Vector2(-60, -24), caption, HORIZONTAL_ALIGNMENT_CENTER, 120, 14, Color(1, 0.74, 0.58, alpha_multiplier))
		if enemy.get("stunned", false):
			draw_arc(position, GameConfig.ENEMY_RADIUS + 10.0, 0, TAU, 24, Color(1.0, 0.81, 0.42, alpha_multiplier), 1.5, true)

	for decoy_value in snapshot.get("decoys", []):
		var decoy: Dictionary = decoy_value
		var sonar_visible := decoy_seen_until.has(int(decoy["id"]))
		var ambient := _ambient_alpha_at(decoy["pos"])
		if not sonar_visible and ambient <= 0.01:
			continue
		var alpha_multiplier := 1.0 if sonar_visible else ambient
		var decoy_color := Color(0.4, 0.88, 1.0, alpha_multiplier)
		draw_arc(decoy["pos"], 12.0, 0, TAU, 24, decoy_color, 2.0, true)
		draw_line(decoy["pos"] + Vector2(-12, 0), decoy["pos"] + Vector2(12, 0), decoy_color, 1.0)
		draw_line(decoy["pos"] + Vector2(0, -12), decoy["pos"] + Vector2(0, 12), decoy_color, 1.0)

	for mine_value in snapshot.get("mines", []):
		var mine: Dictionary = mine_value
		var sonar_visible := mine_seen_until.has(int(mine["id"]))
		var ambient := _ambient_alpha_at(mine["pos"])
		if not sonar_visible and ambient <= 0.01:
			continue
		var alpha_multiplier := 1.0 if sonar_visible else ambient
		var mine_position: Vector2 = mine["pos"]
		draw_circle(mine_position, 5.0, Color(1.0, 0.81, 0.42, alpha_multiplier))
		draw_arc(mine_position, 16.0, 0, TAU, 24, Color(1.0, 0.8, 0.35, 0.7 * alpha_multiplier), 1.0, true)

	var extraction_ambient := _ambient_alpha_at(snapshot.get("extraction_position", Vector2.ZERO))
	if (
		snapshot.get("phase", "") == "extraction"
		and (extraction_seen_until > local_clock or extraction_ambient > 0.01)
	):
		var extraction_position: Vector2 = snapshot.get("extraction_position", Vector2.ZERO)
		var alpha_multiplier := 1.0 if extraction_seen_until > local_clock else extraction_ambient
		for ring_index in range(3):
			var radius := GameConfig.EXTRACTION_RADIUS - ring_index * 14.0
			draw_arc(extraction_position, radius, 0, TAU, 64, Color(0.85, 0.95, 1.0, 0.55 * alpha_multiplier), 2.0, true)
		draw_circle(extraction_position, 5.0, Color(1, 1, 1, alpha_multiplier))

	for event in snapshot.get("interaction_events", []):
		var is_door: bool = event["type"] == "door"
		var impact: bool = not event["open"] if is_door else event["flipped"]
		var remaining := clampf(float(event["life"]) / float(event["max_life"]), 0.0, 1.0)
		var ring_color := Color("#ffcf6a") if is_door else Color("#e99b76")
		ring_color.a = remaining * (0.84 if impact else 0.58)
		var ring_radius := float(event["radius"]) * (1.0 - remaining * remaining)
		draw_arc(event["pos"], ring_radius, 0, TAU, 128, ring_color, 2.6 if impact else 1.6, true)

	for pulse_value in snapshot.get("pulse_events", []):
		var effect: Dictionary = pulse_value
		var effect_position: Vector2 = effect["pos"]
		var effect_radius: float = effect["radius"]
		var effect_color: Color = effect.get("color", Color.WHITE)
		var life_ratio := clampf(float(effect.get("life", 0.0)) / maxf(float(effect.get("max_life", 1.0)), 0.001), 0.0, 1.0)
		if effect.has("alarm"):
			draw_arc(effect_position, effect_radius * (1.0 - life_ratio), 0, TAU, 128, Color(effect_color, life_ratio), 3.0, true)
		elif effect.has("walker"):
			if effect["walker"] != local_peer_id:
				continue
			var running: bool = effect["sound"] == "run"
			var radius := lerpf(GameConfig.PLAYER_RADIUS, effect_radius, 1.0 - life_ratio * life_ratio)
			effect_color.a = life_ratio * (0.72 if running else 0.5)
			draw_arc(effect_position, radius, 0, TAU, 96, effect_color, 2.0 if running else 1.4, true)
		elif _point_is_revealed_by_any_pulse(effect_position, effect_radius + 48.0):
			effect_color.a = 0.18 + life_ratio * 0.45
			draw_arc(effect_position, effect_radius * (1.0 - life_ratio * 0.35), 0, TAU, 48, effect_color, 2.0, true)

	for shot_value in snapshot.get("shot_events", []):
		var shot: Dictionary = shot_value
		var origin: Vector2 = shot["origin"]
		var end_point: Vector2 = shot["end"]
		if _point_is_revealed_by_any_pulse(origin, 80.0) or _point_is_revealed_by_any_pulse(end_point, 80.0):
			var life_ratio := clampf(float(shot["life"]) / maxf(float(shot["max_life"]), 0.001), 0.0, 1.0)
			draw_line(origin, end_point, Color(1.0, 0.86, 0.5, 0.25 + life_ratio * 0.75), 2.0, true)


func _draw_players() -> void:
	for player_value in snapshot.get("players", []):
		var player: Dictionary = player_value
		var player_id := int(player["id"])
		var position: Vector2 = player["pos"]
		var color := GameConfig.player_color(int(player.get("color_index", 0)))
		var is_local := player_id == local_peer_id
		var waiting: bool = player.get("waiting", false)
		var downed: bool = player.get("downed", false)

		if waiting:
			draw_arc(position, GameConfig.PLAYER_RADIUS, 0, TAU, 28, Color(0.4, 0.45, 0.52, 0.35), 1.0, true)
			continue

		var alpha := 1.0 if is_local else 0.82
		var draw_color := color
		draw_color.a = alpha
		draw_circle(position, GameConfig.PLAYER_RADIUS + (5.0 if is_local else 2.0), Color(color.r, color.g, color.b, 0.08))
		draw_circle(position, GameConfig.PLAYER_RADIUS, draw_color)
		draw_arc(position, GameConfig.PLAYER_RADIUS + 2.0, 0, TAU, 36, Color(0, 0, 0, 0.7), 2.0, true)
		var facing := float(player.get("facing", 0.0))
		var forward := Vector2.from_angle(facing)
		draw_line(position + forward * 9.0, position + forward * (GameConfig.PLAYER_RADIUS + 13.0), Color.WHITE if is_local else color, 2.0, true)

		if downed:
			draw_arc(position, GameConfig.PLAYER_RADIUS + 9.0, 0, TAU, 32, Color("#ff526d"), 2.0, true)
			var timer_text := "%02d" % int(ceil(float(player.get("down_timer", 0.0))))
			if local_font != null:
				local_font.draw_string(
					get_canvas_item(),
					position + Vector2(-20.0, -32.0),
					timer_text,
					HORIZONTAL_ALIGNMENT_LEFT,
					40.0,
					14,
					Color("#ff8b9d")
				)
		elif local_font != null:
			var label := "You" if is_local else str(player.get("name", "Player"))
			local_font.draw_string(
				get_canvas_item(),
				position + Vector2(-34.0, -28.0),
				label,
				HORIZONTAL_ALIGNMENT_CENTER,
				68.0,
				12,
				Color(0.7, 0.76, 0.82, 0.72)
			)


func _draw_enemy_arrow() -> void:
	var local := get_local_player()
	if local.is_empty() or local.get("downed", false) or local.get("waiting", false):
		return
	var nearest_distance := GameConfig.ENEMY_ARROW_RADIUS
	var nearest_position := Vector2.INF
	for enemy_value in snapshot.get("enemies", []):
		var enemy: Dictionary = enemy_value
		if not enemy.get("alive", false):
			continue
		var distance: float = local["pos"].distance_to(enemy["pos"])
		if distance >= nearest_distance:
			continue
		if not enemy_seen_until.has(int(enemy["id"])) and _ambient_alpha_at(enemy["pos"]) <= 0.01:
			continue
		nearest_distance = distance
		nearest_position = enemy["pos"]
	if nearest_position == Vector2.INF:
		return
	var local_position: Vector2 = local["pos"]
	var direction := local_position.direction_to(nearest_position)
	var arrow_center := local_position + Vector2(0, -52.0)
	var perpendicular := direction.rotated(PI * 0.5)
	var tail := arrow_center - direction * 9.0
	var tip := arrow_center + direction * 11.0
	var left := arrow_center - direction * 1.0 + perpendicular * 6.0
	var right := arrow_center - direction * 1.0 - perpendicular * 6.0
	draw_line(tail, tip, Color(1.0, 0.34, 0.42, 0.68), 1.5, true)
	draw_colored_polygon(PackedVector2Array([tip, left, right]), Color(1.0, 0.34, 0.42, 0.78))


func _point_is_revealed_by_any_pulse(point: Vector2, padding: float) -> bool:
	for pulse_value in sonar_pulses:
		var pulse: Dictionary = pulse_value
		if _pulse_reaches_point(pulse, point, padding):
			return true
	return false


func _ambient_alpha_at(point: Vector2) -> float:
	var local := get_local_player()
	if local.is_empty():
		return 0.0
	var origin: Vector2 = local["pos"]
	var distance := origin.distance_to(point)
	if distance >= GameConfig.AMBIENT_REVEAL_RADIUS or not _has_line_of_sight(origin, point):
		return 0.0
	var fade := smoothstep(GameConfig.AMBIENT_CLEAR_RADIUS, GameConfig.AMBIENT_REVEAL_RADIUS, distance)
	return 0.92 * (1.0 - fade)


func _draw_clipped_ambient_line(a: Vector2, b: Vector2, base_color: Color) -> void:
	var span := _ambient_visible_line_span(a, b)
	if span.is_empty():
		return
	var direction: Vector2 = span["direction"]
	var visible_start: float = span["start"]
	var visible_end: float = span["end"]
	var visible_length := visible_end - visible_start
	var chunk_count := maxi(ceili(visible_length / 10.0), 1)
	for chunk_index in range(chunk_count):
		var start_distance := lerpf(
			visible_start,
			visible_end,
			float(chunk_index) / float(chunk_count)
		)
		var end_distance := lerpf(
			visible_start,
			visible_end,
			float(chunk_index + 1) / float(chunk_count)
		)
		var chunk_start := a + direction * start_distance
		var chunk_end := a + direction * end_distance
		var midpoint := (chunk_start + chunk_end) * 0.5
		var alpha := _ambient_alpha_at(midpoint)
		if alpha <= 0.005:
			continue
		var glow_color := base_color
		glow_color.a *= alpha * 0.16
		var core_color := base_color
		core_color.a *= alpha
		draw_line(chunk_start, chunk_end, glow_color, 5.0, true)
		draw_line(chunk_start, chunk_end, core_color, 1.55, true)


func _ambient_visible_line_span(a: Vector2, b: Vector2) -> Dictionary:
	var local := get_local_position()
	var segment := b - a
	var segment_length := segment.length()
	if segment_length <= 0.1:
		return {}
	var direction := segment / segment_length
	var projection := (local - a).dot(direction)
	var clamped_projection := clampf(projection, 0.0, segment_length)
	var nearest_point := a + direction * clamped_projection
	var perpendicular_distance := local.distance_to(nearest_point)
	var radius := GameConfig.AMBIENT_REVEAL_RADIUS
	if perpendicular_distance >= radius:
		return {}
	var half_chord := sqrt(maxf(radius * radius - perpendicular_distance * perpendicular_distance, 0.0))
	var visible_start := clampf(projection - half_chord, 0.0, segment_length)
	var visible_end := clampf(projection + half_chord, 0.0, segment_length)
	if visible_end <= visible_start:
		return {}
	return {
		"direction": direction,
		"start": visible_start,
		"end": visible_end,
	}


func player_count() -> int:
	return snapshot.get("players", []).size()

