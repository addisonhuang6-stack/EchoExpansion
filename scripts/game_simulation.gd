class_name GameSimulation
extends RefCounted

var rng := RandomNumberGenerator.new()
var server_time := 0.0
var phase_time := 0.0
var phase := "idle"
var level := 1
var host_id := 1
var difficulty: Dictionary = GameConfig.DIFFICULTIES[1]
var map_revision := 0
var environment := ""
var event_bag: Array = []
var next_alarm := 0.0
var alarm_count := 0
var trail: Array = []

var players: Dictionary = {}
var enemies: Dictionary = {}
var nodes: Dictionary = {}
var decoys: Dictionary = {}
var mines: Dictionary = {}
var temporary_walls: Dictionary = {}
var rooms: Dictionary = {}
var corridors: Array[Rect2] = []
var wall_segments: Array[PackedVector2Array] = []
var wall_group_ids: Array[String] = []
var doors: Array = []
var obstacles: Array = []
var door_states: Dictionary = {}
var furniture_states: Dictionary = {}
var map_candidates: Array = []
var map_votes: Dictionary = {}
var selected_candidate_index := -1
var extraction_position := Vector2.ZERO

var shot_events: Array = []
var pulse_events: Array = []
var interaction_events: Array = []
var pending_sonar_alerts: Array = []

var next_enemy_id := 1
var next_node_id := 1
var next_effect_id := 1
var next_map_object_id := 1

var nav := AStarGrid2D.new()
var nav_region := Rect2i()
var nav_cell_size := 16.0


func start_game(player_data: Array, seed_value: int, authority_id: int, difficulty_index: int = 1) -> void:
	difficulty = GameConfig.DIFFICULTIES[clampi(difficulty_index, 0, GameConfig.DIFFICULTIES.size() - 1)]
	event_bag.clear()
	alarm_count = 0
	rng.seed = seed_value
	host_id = authority_id
	server_time = 0.0
	phase_time = 0.0
	phase = "playing"
	level = 1
	map_revision = 0
	next_enemy_id = 1
	next_node_id = 1
	next_effect_id = 1
	next_map_object_id = 1
	players.clear()
	enemies.clear()
	nodes.clear()
	decoys.clear()
	mines.clear()
	temporary_walls.clear()
	rooms.clear()
	wall_segments.clear()
	wall_group_ids.clear()
	doors.clear()
	obstacles.clear()
	door_states.clear()
	furniture_states.clear()
	map_candidates.clear()
	map_votes.clear()
	selected_candidate_index = -1
	shot_events.clear()
	pulse_events.clear()
	interaction_events.clear()
	pending_sonar_alerts.clear()

	for index in range(player_data.size()):
		var entry: Dictionary = player_data[index]
		var peer_id := int(entry["id"])
		players[peer_id] = _make_player(peer_id, str(entry.get("name", "Player")), index)

	_add_room(Vector2i.ZERO, 0)
	_spawn_players_in_room(Vector2i.ZERO)
	_begin_level()


func tick(delta: float) -> void:
	if phase in ["idle", "failed", "victory"]:
		return
	delta = minf(delta, 0.08)
	server_time += delta
	phase_time += delta

	_update_timed_effects(delta)
	if phase not in ["playing", "extraction"]:
		_update_intermission()
		_prune_events(delta)
		return

	_update_environment()
	_update_players(delta)
	_update_pending_sonar_alerts()
	_update_enemies(delta)
	_update_objective_effects(delta)
	_update_extraction()
	_check_team_state()
	_prune_events(delta)


func set_player_input(peer_id: int, move_input: Vector2, facing: float, sprinting: bool, guiding: bool = false) -> void:
	if not players.has(peer_id):
		return
	var player: Dictionary = players[peer_id]
	if player["downed"] or player["waiting"]:
		player["input_move"] = Vector2.ZERO
		player["sprinting"] = false
		return
	player["input_move"] = move_input.limit_length(1.0)
	player["facing"] = facing
	player["sprinting"] = sprinting
	player["guiding"] = guiding


func request_sonar(peer_id: int, direction: Vector2) -> void:
	if not players.has(peer_id):
		return
	var player: Dictionary = players[peer_id]
	if not _can_player_act(player):
		return
	if float(player["sonar_ready_at"]) > server_time:
		return
	if direction.length_squared() < 0.001:
		direction = Vector2.from_angle(float(player["facing"]))
	direction = direction.normalized()
	var origin: Vector2 = player["pos"]
	var angle_degrees := GameConfig.SONAR_ANGLE_DEG + int(player["upgrades"].get("sonar_angle", 0)) * 10.0
	var half_angle := deg_to_rad(angle_degrees) * 0.5
	var speed := GameConfig.SONAR_SPEED + int(player["upgrades"].get("sonar_range", 0)) * 120.0
	if player.upgrades.has("ghost_run"):
		return
	var cooldown := GameConfig.sonar_cooldown(player.upgrades)
	if player.upgrades.has("long_echo"):
		_emit_noise(origin, 520.0 * _noise_scale(), peer_id)
	player["sonar_ready_at"] = server_time + cooldown

	for enemy_value in enemies.values():
		var enemy: Dictionary = enemy_value
		if not enemy["alive"]:
			continue
		var offset: Vector2 = enemy["pos"] - origin
		var distance := offset.length()
		if _jammed(origin) and distance > 200.0:
			continue
		if distance <= 1.0:
			continue
		var angular_padding := asin(clampf(GameConfig.ENEMY_RADIUS / distance, 0.0, 1.0))
		var angle_difference := absf(wrapf(direction.angle_to(offset.normalized()), -PI, PI))
		if angle_difference > half_angle + angular_padding:
			continue
		if not _has_sound_line_of_sight(origin, enemy["pos"]):
			continue
		pending_sonar_alerts.append({
			"source": peer_id,
			"enemy_id": int(enemy["id"]),
			"origin": origin,
			"reach_at": server_time + distance / speed,
		})


func request_shoot(peer_id: int) -> void:
	if phase != "playing" or not players.has(peer_id):
		return
	var player: Dictionary = players[peer_id]
	if not _can_player_act(player):
		return
	if player["reload_end"] > server_time or player["shot_ready_at"] > server_time:
		return
	if int(player["ammo"]) <= 0:
		return

	player["ammo"] = int(player["ammo"]) - 1
	player["shot_ready_at"] = server_time + GameConfig.GUN_FIRE_INTERVAL
	var origin: Vector2 = player["pos"]
	var direction := Vector2.from_angle(float(player["facing"]))
	var end_point := origin + direction * GameConfig.GUN_RANGE
	var nearest_enemy_id := -1
	var nearest_distance := INF

	for enemy_key in enemies.keys():
		var enemy: Dictionary = enemies[enemy_key]
		if not enemy["alive"]:
			continue
		var enemy_center: Vector2 = enemy["pos"]
		var hit_distance := _ray_circle_distance(
			origin,
			direction,
			enemy_center,
			GameConfig.ENEMY_RADIUS
		)
		if hit_distance == INF or hit_distance > GameConfig.GUN_RANGE:
			continue
		if _ray_blocked_before(origin, direction, hit_distance, float(player["radius"])):
			continue
		if hit_distance < nearest_distance:
			nearest_distance = hit_distance
			nearest_enemy_id = int(enemy_key)

	if nearest_enemy_id >= 0:
		var hit_enemy: Dictionary = enemies[nearest_enemy_id]
		end_point = origin + direction * nearest_distance
		hit_enemy["health"] = float(hit_enemy["health"]) - _gun_damage(player)
		if float(hit_enemy["health"]) <= 0.0:
			_kill_enemy(nearest_enemy_id)

	shot_events.append({
		"origin": origin,
		"end": end_point,
		"life": 0.14,
		"max_life": 0.14,
		"owner": peer_id,
	})
	_emit_noise(origin, 1000000.0, peer_id)


func request_reload(peer_id: int) -> void:
	if not players.has(peer_id):
		return
	var player: Dictionary = players[peer_id]
	if not _can_player_act(player) or player["reload_end"] > server_time:
		return
	var magazine := _magazine_size(player)
	if int(player["ammo"]) >= magazine or int(player["reserve"]) <= 0:
		return
	player["reload_end"] = server_time + _reload_time(player)
	player["reload_magazine"] = magazine


func request_interact(peer_id: int) -> void:
	if phase != "playing" or not players.has(peer_id):
		return
	var player: Dictionary = players[peer_id]
	if not _can_player_act(player):
		return
	var player_position: Vector2 = player["pos"]
	var nearest_type := ""
	var nearest_distance := INF
	var nearest_door: Dictionary = {}
	var nearest_table: Dictionary = {}
	var nearest_node_id := -1
	var nearest_player_id := -1

	for door_value in doors:
		var door: Dictionary = door_value
		var distance := player_position.distance_to(door["pos"])
		if distance <= GameConfig.DOOR_INTERACT_RADIUS and distance < nearest_distance:
			nearest_type = "door"
			nearest_distance = distance
			nearest_door = door

	for obstacle_value in obstacles:
		var obstacle: Dictionary = obstacle_value
		if not obstacle.get("interactive", false):
			continue
		var distance := _distance_to_obstacle(player_position, obstacle)
		if distance <= GameConfig.TABLE_INTERACT_RADIUS and distance < nearest_distance:
			nearest_type = "table"
			nearest_distance = distance
			nearest_table = obstacle

	for node_key in nodes.keys():
		var node: Dictionary = nodes[node_key]
		if node["active"] or node.locked:
			continue
		var distance := player_position.distance_to(node["pos"])
		if distance <= GameConfig.NODE_INTERACT_RADIUS and distance < nearest_distance:
			nearest_type = "node"
			nearest_distance = distance
			nearest_node_id = int(node_key)

	for other_key in players.keys():
		var other: Dictionary = players[other_key]
		if int(other_key) == peer_id or not other["downed"]:
			continue
		var distance := player_position.distance_to(other["pos"])
		if distance <= GameConfig.RESCUE_RADIUS and distance < nearest_distance:
			nearest_type = "rescue"
			nearest_distance = distance
			nearest_player_id = int(other_key)

	match nearest_type:
		"door":
			_toggle_door(nearest_door, player_position, peer_id)
		"table":
			_toggle_table(nearest_table, peer_id)
		"node":
			_activate_node(nearest_node_id, peer_id)
		"rescue":
			_rescue_player(nearest_player_id, peer_id)


func _toggle_door(door: Dictionary, player_position: Vector2, peer_id: int = -1) -> void:
	var was_open := bool(door["open"])
	if was_open and not _can_close_door(door, player_position):
		return
	var state_key := str(door["state_key"])
	door_states[state_key] = not was_open
	var radius := GameConfig.DOOR_NOISE_RADIUS * _noise_scale()
	_emit_noise(door["pos"], radius, peer_id)
	interaction_events.append({
		"id": next_effect_id,
		"type": "door",
		"open": not was_open,
		"pos": door["pos"],
		"radius": radius,
		"life": 0.85,
		"max_life": 0.85,
	})
	next_effect_id += 1
	_rebuild_map_geometry()


func _can_close_door(door: Dictionary, actor_position: Vector2) -> bool:
	for player_value in players.values():
		var player: Dictionary = player_value
		if player["waiting"]:
			continue
		if _entity_blocks_door(player["pos"], door, GameConfig.PLAYER_RADIUS):
			return false
	for enemy_value in enemies.values():
		var enemy: Dictionary = enemy_value
		if enemy["alive"] and _entity_blocks_door(enemy["pos"], door, GameConfig.ENEMY_RADIUS):
			return false
	return actor_position.distance_to(door["pos"]) <= GameConfig.DOOR_INTERACT_RADIUS


func _entity_blocks_door(position: Vector2, door: Dictionary, entity_radius: float) -> bool:
	var frame_a: Vector2 = door["frame_a"]
	var frame_b: Vector2 = door["frame_b"]
	var door_axis := frame_a.direction_to(frame_b)
	var door_normal := Vector2(-door_axis.y, door_axis.x)
	var offset: Vector2 = position - door["pos"]
	var along_distance := absf(offset.dot(door_axis))
	var across_distance := absf(offset.dot(door_normal))
	return (
		along_distance <= GameConfig.DOOR_WIDTH * 0.5 + entity_radius * 0.75
		and across_distance <= entity_radius + 7.0
	)


func _toggle_table(table: Dictionary, peer_id: int = -1) -> void:
	var state_key := str(table["state_key"])
	var flipped := not bool(furniture_states.get(state_key, false))
	furniture_states[state_key] = flipped
	var position: Vector2 = table["center"]
	var radius := GameConfig.TABLE_NOISE_RADIUS * _noise_scale()
	_emit_noise(position, radius, peer_id)
	interaction_events.append({
		"id": next_effect_id,
		"type": "table",
		"flipped": flipped,
		"pos": position,
		"radius": radius,
		"life": 0.75,
		"max_life": 0.75,
	})
	next_effect_id += 1
	_rebuild_map_geometry()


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


func request_ability(peer_id: int, slot: int, target_position: Vector2) -> void:
	if phase != "playing" or not players.has(peer_id):
		return
	var player: Dictionary = players[peer_id]
	if not _can_player_act(player):
		return
	var ability_id := _ability_for_slot(slot)
	if ability_id == "" or int(player["upgrades"].get(ability_id, 0)) <= 0:
		return
	var cooldown_key := "%s_ready_at" % ability_id
	if float(player.get(cooldown_key, 0.0)) > server_time:
		return

	var origin: Vector2 = player["pos"]
	var target := target_position
	var max_distance := 260.0
	if ability_id == "silence_field":
		target = origin
	if origin.distance_to(target) > max_distance:
		target = origin + origin.direction_to(target) * max_distance
	if not _point_inside_any_room(target):
		return

	match ability_id:
		"decoy":
			var decoy_id := next_effect_id
			next_effect_id += 1
			decoys[decoy_id] = {
				"id": decoy_id,
				"pos": target,
				"expires_at": server_time + 8.0,
				"next_noise_at": server_time + 0.7,
				"owner": peer_id,
			}
			player[cooldown_key] = server_time + 14.0
		"sound_wall":
			var wall_id := next_effect_id
			next_effect_id += 1
			var direction := origin.direction_to(target)
			if direction == Vector2.ZERO:
				direction = Vector2.from_angle(float(player["facing"]))
			var normal := Vector2(-direction.y, direction.x)
			var half_length := 86.0
			var segment := PackedVector2Array([
				target - normal * half_length,
				target + normal * half_length,
			])
			temporary_walls[wall_id] = {
				"id": wall_id,
				"segment": segment,
				"expires_at": server_time + 7.0,
				"owner": peer_id,
			}
			player[cooldown_key] = server_time + 20.0
			_rebuild_map_geometry()
		"silence_field":
			player["silence_until"] = server_time + 5.5
			player[cooldown_key] = server_time + 22.0
			_add_pulse_event(origin, 84.0, 0.45, Color("#66e0ff"))
		"echo_mine":
			var mine_id := next_effect_id
			next_effect_id += 1
			mines[mine_id] = {
				"id": mine_id,
				"pos": target,
				"expires_at": server_time + 30.0,
				"armed_at": server_time + 0.55,
				"owner": peer_id,
			}
			player[cooldown_key] = server_time + 20.0


func cast_map_vote(peer_id: int, candidate_index: int) -> void:
	if phase != "intermission" or not players.has(peer_id):
		return
	if candidate_index < 0 or candidate_index >= map_candidates.size():
		return
	map_votes[peer_id] = candidate_index
	_try_finish_intermission()


func choose_upgrade(peer_id: int, upgrade_id: String) -> void:
	if phase != "intermission" or not players.has(peer_id):
		return
	var player: Dictionary = players[peer_id]
	if str(player.get("chosen_upgrade", "")) != "":
		return
	if not upgrade_id in player["upgrade_offers"]:
		return
	_apply_upgrade(player, upgrade_id)
	player["chosen_upgrade"] = upgrade_id
	_try_finish_intermission()


func remove_player(peer_id: int) -> void:
	if players.has(peer_id):
		players.erase(peer_id)
		map_votes.erase(peer_id)
		if players.is_empty():
			phase = "idle"
			return
		if phase == "intermission":
			_try_finish_intermission()
		else:
			_check_team_state()


func _route_for(player: Dictionary) -> PackedVector2Array:
	if not player.get("guiding", false) or phase not in ["playing", "extraction"]:
		return PackedVector2Array()
	var origin: Vector2 = player.pos
	var goals: Array[Vector2] = []
	if phase == "extraction":
		goals.append(extraction_position)
	else:
		for node in nodes.values():
			if not node.active and not node.locked:
				goals.append(node.pos)
	if player.get("route_goals") == goals and player.route_map == map_revision and server_time < player.route_until:
		return player.route
	player.route_goals = goals
	player.route_map = map_revision
	player.route_until = server_time + 0.2
	var best := PackedVector2Array()
	for goal in goals:
		var path := _find_nav_path(origin, goal)
		if not path.is_empty() and (best.is_empty() or path.size() < best.size()):
			best = path
	player.route = best.slice(0, 16)
	return player.route


func snapshot() -> Dictionary:
	var public_players: Array = []
	for player_value in players.values():
		var player: Dictionary = player_value
		public_players.append({
			"id": player["id"],
			"name": player["name"],
			"color_index": player["color_index"],
			"pos": player["pos"],
			"facing": player["facing"],
			"health": player["health"],
			"jammed": _jammed(player.pos),
			"guiding": player.get("guiding", false),
			"route": _route_for(player),
			"breath": player["breath"].duplicate(),
			"ammo": player["ammo"],
			"reserve": player["reserve"],
			"reload_end_in": maxf(float(player["reload_end"]) - server_time, 0.0),
			"downed": player["downed"],
			"down_timer": player["down_timer"],
			"waiting": player["waiting"],
			"upgrades": player["upgrades"].duplicate(true),
			"upgrade_offers": player["upgrade_offers"].duplicate(),
			"chosen_upgrade": player["chosen_upgrade"],
			"ability_cooldowns": _ability_cooldowns(player),
		})

	var public_enemies: Array = []
	for enemy_value in enemies.values():
		var enemy: Dictionary = enemy_value
		public_enemies.append({
			"id": enemy["id"],
			"pos": enemy["pos"],
			"kind": enemy.kind,
			"sleeping": enemy.sleeping,
			"health": enemy["health"],
			"alive": enemy["alive"],
			"stunned": float(enemy["stun_until"]) > server_time,
		})

	var public_nodes: Array = []
	for node_value in nodes.values():
		var node: Dictionary = node_value
		public_nodes.append({
			"id": node["id"],
			"pos": node["pos"],
			"active": node["active"],
			"locked": node.locked,
		})

	var public_decoys: Array = []
	for decoy_value in decoys.values():
		var decoy: Dictionary = decoy_value
		public_decoys.append(decoy.duplicate(true))

	var public_mines: Array = []
	for mine_value in mines.values():
		var mine: Dictionary = mine_value
		public_mines.append(mine.duplicate(true))

	var public_temp_walls: Array = []
	for wall_value in temporary_walls.values():
		var wall: Dictionary = wall_value
		public_temp_walls.append({
			"id": wall["id"],
			"segment": wall["segment"],
			"expires_in": maxf(float(wall["expires_at"]) - server_time, 0.0),
		})

	return {
		"server_time": server_time,
		"difficulty": difficulty.duplicate(),
		"environment": environment,
		"alarm_count": alarm_count,
		"phase": phase,
		"phase_time": phase_time,
		"level": level,
		"map_revision": map_revision,
		"players": public_players,
		"enemies": public_enemies,
		"nodes": public_nodes,
		"decoys": public_decoys,
		"mines": public_mines,
		"temporary_walls": public_temp_walls,
		"map_candidates": map_candidates.duplicate(true),
		"map_votes": map_votes.duplicate(true),
		"selected_candidate_index": selected_candidate_index,
		"extraction_position": extraction_position,
		"shot_events": shot_events.duplicate(true),
		"pulse_events": pulse_events.duplicate(true),
		"interaction_events": interaction_events.duplicate(true),
	}


func map_snapshot() -> Dictionary:
	var serializable_walls: Array = []
	var serializable_groups: Array = []
	for segment in wall_segments:
		serializable_walls.append(segment)
	for group_id in wall_group_ids:
		serializable_groups.append(group_id)
	for wall_value in temporary_walls.values():
		var wall: Dictionary = wall_value
		serializable_walls.append(wall["segment"])
		serializable_groups.append("temp:%d" % int(wall["id"]))
	return {
		"map_revision": map_revision,
		"walls": serializable_walls,
		"wall_group_ids": serializable_groups,
		"doors": doors.duplicate(true),
		"obstacles": obstacles.duplicate(true),
	}


func _make_player(peer_id: int, player_name: String, color_index: int) -> Dictionary:
	return {
		"id": peer_id,
		"name": player_name,
		"color_index": color_index,
		"pos": Vector2.ZERO,
		"facing": 0.0,
		"input_move": Vector2.ZERO,
		"sprinting": false,
		"breath": {},
		"breath_round": 0,
		"radius": GameConfig.PLAYER_RADIUS,
		"health": float(difficulty.hp),
		"downed": false,
		"waiting": false,
		"down_timer": 0.0,
		"ammo": GameConfig.GUN_MAGAZINE,
		"reserve": GameConfig.GUN_RESERVE,
		"reload_end": 0.0,
		"reload_magazine": GameConfig.GUN_MAGAZINE,
		"shot_ready_at": 0.0,
		"sonar_ready_at": 0.0,
		"noise_timer": 0.0,
		"silence_until": 0.0,
		"upgrades": {},
		"upgrade_offers": [],
		"chosen_upgrade": "",
		"decoy_ready_at": 0.0,
		"sound_wall_ready_at": 0.0,
		"silence_field_ready_at": 0.0,
		"echo_mine_ready_at": 0.0,
	}


func _jammed(position: Vector2) -> bool:
	for enemy in enemies.values():
		if enemy.alive and enemy.kind == "Devourer" and enemy.pos.distance_to(position) <= 340.0:
			return true
	return false


func _update_environment() -> void:
	while not trail.is_empty() and trail.front().expires <= server_time:
		trail.pop_front()
	if environment == "Blackout Alarm" and server_time >= next_alarm:
		next_alarm = server_time + 8.0
		alarm_count += 1
		var origin: Vector2 = nodes.values()[0].pos
		_emit_noise(origin, 1600.0)
		_add_pulse_event(origin, 1600.0, 1.2, Color("#ff8255"))
		pulse_events.back()["alarm"] = true


func _node_position(room: Vector2i, index: int) -> Vector2:
	var origin: Vector2 = players.values()[0].pos
	var candidate := Vector2.ZERO
	for attempt in range(30):
		candidate = _random_point_in_room(room, 72.0 if attempt < 8 else 46.0, index + attempt * 3)
		if nodes.values().any(func(node): return node.pos.distance_to(candidate) < 100.0):
			continue
		if not _find_nav_path(origin, candidate).is_empty():
			return candidate
	return candidate


func _begin_level() -> void:
	trail.clear()
	environment = ""
	if level > 1:
		if event_bag.is_empty():
			event_bag = GameConfig.EVENTS.duplicate()
			_shuffle_array(event_bag)
		environment = event_bag.pop_back()
		next_alarm = server_time + 8.0
	phase = "playing"
	phase_time = 0.0
	nodes.clear()
	map_candidates.clear()
	map_votes.clear()
	selected_candidate_index = -1
	extraction_position = Vector2.ZERO
	pending_sonar_alerts.clear()

	var objective_room := _current_objective_room()
	for index in range(3):
		var node_id := next_node_id
		next_node_id += 1
		nodes[node_id] = {
			"id": node_id,
			"pos": _node_position(objective_room, index),
			"active": false,
			"room": objective_room,
			"locked": level % 3 == 0 and index > 0,
		}

	var target_enemy_count := GameConfig.enemy_count_for_level(players.size(), level)
	while _alive_or_pending_enemy_count() < target_enemy_count:
		_spawn_enemy()
	for player_value in players.values():
		var player: Dictionary = player_value
		player["breath"] = {}
		player["upgrade_offers"] = []
		player["chosen_upgrade"] = ""


func _current_objective_room() -> Vector2i:
	if rooms.is_empty():
		return Vector2i.ZERO
	var keys := rooms.keys()
	return keys[keys.size() - 1]


func _spawn_players_in_room(room_coord: Vector2i) -> void:
	var center := _room_rect(room_coord).get_center()
	var index := 0
	for player_value in players.values():
		var player: Dictionary = player_value
		var angle := TAU * float(index) / float(maxi(players.size(), 1))
		player["pos"] = center + Vector2.from_angle(angle) * 42.0
		player["health"] = float(difficulty.hp)
		player["downed"] = false
		player["waiting"] = false
		player["down_timer"] = 0.0
		index += 1


func _is_hidden(player: Dictionary) -> bool:
	var check: Dictionary = player["breath"]
	return check.has("round") and check.get("success", true)


func _update_breath(player: Dictionary) -> void:
	if player["downed"] or player["waiting"]:
		player["breath"] = {}
		return
	var nearby := false
	for enemy in enemies.values():
		if enemy["alive"] and enemy["pos"].distance_to(player["pos"]) <= GameConfig.BREATH_RADIUS:
			nearby = true
			break
	if not nearby:
		player["breath"] = {}
		return
	var check: Dictionary = player["breath"]
	if check.is_empty():
		check = {"start": server_time, "completed": 0}
		player["breath"] = check
	if check.completed >= difficulty.checks:
		return
	if check.has("success") and server_time >= check.retry_at:
		check = {"start": server_time, "completed": check.completed}
		player["breath"] = check
	if not check.has("round"):
		for enemy in enemies.values():
			if enemy.get("noise_source", -1) == player.id:
				_set_enemy_destination(enemy, Vector2.INF)
		player["breath_round"] += 1
		check.round = player["breath_round"]
		check.target = 1.0 + 0.15 * (int(check.round) % 4)
	elif not check.has("success") and server_time > check.start + check.target + GameConfig.breath_window(player.upgrades) + 0.10:
		_finish_breath(player, false)


func request_breath(peer_id: int, round_id: int) -> void:
	if phase not in ["playing", "extraction"] or not players.has(peer_id):
		return
	var player: Dictionary = players[peer_id]
	var check: Dictionary = player["breath"]
	if player["downed"] or player["waiting"] or not check.has("round"):
		return
	if check.round != round_id or check.has("success"):
		return
	var offset: float = server_time - check.start - check.target
	var grace := 0.10 if peer_id != 1 else 0.0
	_finish_breath(player, offset >= -GameConfig.breath_window(player.upgrades) and offset <= GameConfig.breath_window(player.upgrades) + grace)


func _finish_breath(player: Dictionary, success: bool) -> void:
	var check: Dictionary = player["breath"]
	check.completed = check.completed + 1 if success else 0
	check.success = success
	check.retry_at = server_time + 0.85
	if not success:
		var radius := GameConfig.BREATH_RADIUS * _noise_scale()
		_emit_noise(player["pos"], radius, player.id)
		_add_pulse_event(player["pos"], radius, 0.65, Color("#ff7183"))
		var pulse: Dictionary = pulse_events.back()
		pulse["walker"] = player["id"]
		pulse["sound"] = "gasp"


func _update_players(delta: float) -> void:
	for player_value in players.values():
		var player: Dictionary = player_value
		_update_breath(player)
		if player["waiting"]:
			continue
		if player["downed"]:
			player["down_timer"] = maxf(float(player["down_timer"]) - delta, 0.0)
			if float(player["down_timer"]) <= 0.0:
				player["downed"] = false
				player["waiting"] = true
				player["health"] = 0.0
			continue

		if player["reload_end"] > 0.0 and float(player["reload_end"]) <= server_time:
			var wanted: int = int(player["reload_magazine"])
			var missing := maxi(wanted - int(player["ammo"]), 0)
			var loaded := mini(missing, int(player["reserve"]))
			player["ammo"] = int(player["ammo"]) + loaded
			player["reserve"] = int(player["reserve"]) - loaded
			player["reload_end"] = 0.0

		var input_vector: Vector2 = player["input_move"]
		var speed := GameConfig.PLAYER_WALK_SPEED + int(player["upgrades"].get("move_speed", 0)) * 18.0
		if player["sprinting"] and input_vector.length_squared() > 0.01:
			speed = GameConfig.PLAYER_RUN_SPEED + int(player["upgrades"].get("move_speed", 0)) * 18.0
		if player.upgrades.has("calm"):
			speed *= 0.85
		var old_position: Vector2 = player["pos"]
		if input_vector.length_squared() > 0.001:
			player["pos"] = _move_circle(
				old_position,
				input_vector * speed * delta,
				GameConfig.PLAYER_RADIUS
			)
			if old_position.is_equal_approx(player["pos"]):
				continue
			player["noise_timer"] = float(player["noise_timer"]) - delta
			if float(player["noise_timer"]) <= 0.0 and float(player["silence_until"]) <= server_time:
				var sprinting: bool = player["sprinting"]
				var radius := _walk_noise_radius(player)
				var interval := GameConfig.WALK_NOISE_INTERVAL
				if sprinting:
					if player.upgrades.has("ghost_run"):
						continue
					radius = _run_noise_radius(player)
					interval = GameConfig.RUN_NOISE_INTERVAL
				radius *= _noise_scale() * (0.45 if environment == "Downpour" else 1.0)
				_emit_noise(player["pos"], radius, player.id)
				var step_color := Color("#ffbd78") if sprinting else Color("#80cbdf")
				_add_pulse_event(player["pos"], radius, 0.52, step_color)
				var step: Dictionary = pulse_events.back()
				step["walker"] = player["id"]
				step["sound"] = "run" if sprinting else "walk"
				player["noise_timer"] = interval
		else:
			player["noise_timer"] = maxf(float(player["noise_timer"]) - delta, 0.08)


func _update_enemies(delta: float) -> void:
	for enemy_value in enemies.values():
		var enemy: Dictionary = enemy_value
		if not enemy["alive"]:
			enemy["respawn_in"] = maxf(float(enemy["respawn_in"]) - delta, 0.0)
			if float(enemy["respawn_in"]) <= 0.0:
				_respawn_enemy(enemy)
			continue
		if float(enemy["stun_until"]) > server_time:
			continue

		if enemy.sleeping:
			continue
		if enemy.kind == "Tracker":
			for trace_index in range(trail.size() - 1, -1, -1):
				var trace: Dictionary = trail[trace_index]
				if trace.at <= enemy.last_trace:
					break
				if not players.has(trace.source) or _is_hidden(players[trace.source]):
					continue
				if enemy.pos.distance_to(trace.pos) <= trace.radius + 120.0:
					_set_enemy_destination(enemy, trace.pos, trace.source)
					enemy.last_trace = trace.at
					break
		var target: Vector2 = enemy["path_target"]
		if target == Vector2.INF:
			enemy["wander_timer"] = float(enemy["wander_timer"]) - delta
			if float(enemy["wander_timer"]) <= 0.0:
				_set_enemy_destination(enemy, _random_wander_point())
				enemy["wander_timer"] = rng.randf_range(2.5, 5.5)
			target = enemy["path_target"]

		if target != Vector2.INF:
			enemy["repath_timer"] = float(enemy["repath_timer"]) - delta
			if enemy["path"].is_empty() or float(enemy["repath_timer"]) <= 0.0:
				_set_enemy_path(enemy, target)
				enemy["repath_timer"] = 0.75
			_follow_enemy_path(enemy, delta)

		enemy["attack_cooldown"] = maxf(float(enemy["attack_cooldown"]) - delta, 0.0)
		if float(enemy["attack_cooldown"]) <= 0.0:
			var victim_id := _closest_attackable_player(enemy["pos"])
			if victim_id >= 0:
				_damage_player(victim_id, GameConfig.ENEMY_DAMAGE)
				enemy["attack_cooldown"] = GameConfig.ENEMY_ATTACK_INTERVAL


func _update_timed_effects(delta: float) -> void:
	var remove_decoys: Array = []
	for decoy_key in decoys.keys():
		var decoy: Dictionary = decoys[decoy_key]
		if float(decoy["expires_at"]) <= server_time:
			remove_decoys.append(decoy_key)
			continue
		if float(decoy["next_noise_at"]) <= server_time:
			_emit_noise(decoy["pos"], 430.0)
			decoy["next_noise_at"] = server_time + 1.15
	for decoy_key in remove_decoys:
		decoys.erase(decoy_key)

	var remove_mines: Array = []
	for mine_key in mines.keys():
		var mine: Dictionary = mines[mine_key]
		if float(mine["expires_at"]) <= server_time:
			remove_mines.append(mine_key)
			continue
		if float(mine["armed_at"]) > server_time:
			continue
		for enemy_value in enemies.values():
			var enemy: Dictionary = enemy_value
			if enemy["alive"] and enemy["pos"].distance_to(mine["pos"]) <= 62.0:
				_emit_noise(mine["pos"], 680.0)
				enemy["health"] = float(enemy["health"]) - 70.0
				enemy["stun_until"] = server_time + 1.35
				if float(enemy["health"]) <= 0.0:
					_kill_enemy(int(enemy["id"]))
				_add_pulse_event(mine["pos"], 120.0, 0.7, Color("#ffcf6a"))
				remove_mines.append(mine_key)
				break
	for mine_key in remove_mines:
		mines.erase(mine_key)

	var remove_walls: Array = []
	for wall_key in temporary_walls.keys():
		var wall: Dictionary = temporary_walls[wall_key]
		if float(wall["expires_at"]) <= server_time:
			remove_walls.append(wall_key)
	if not remove_walls.is_empty():
		for wall_key in remove_walls:
			temporary_walls.erase(wall_key)
		_rebuild_map_geometry()


func _update_objective_effects(_delta: float) -> void:
	if phase != "playing":
		return
	if nodes.is_empty():
		return
	for node_value in nodes.values():
		if not node_value["active"]:
			return
	_complete_objective()


func _update_extraction() -> void:
	if phase != "extraction":
		return
	if players.is_empty():
		return
	for player_value in players.values():
		var waiting_player: Dictionary = player_value
		if waiting_player["waiting"]:
			phase = "failed"
			phase_time = 0.0
			return
	for player_value in players.values():
		var player: Dictionary = player_value
		if player["waiting"]:
			return
		if player["downed"]:
			return
		if player["pos"].distance_to(extraction_position) > GameConfig.EXTRACTION_RADIUS:
			return
	phase = "victory"
	phase_time = 0.0


func _check_team_state() -> void:
	if players.is_empty():
		return
	var has_standing := false
	var has_connected := false
	for player_value in players.values():
		var player: Dictionary = player_value
		has_connected = true
		if not player["downed"] and not player["waiting"]:
			has_standing = true
			break
	if has_connected and not has_standing:
		phase = "failed"
		phase_time = 0.0


func _activate_node(node_id: int, peer_id: int) -> void:
	if not nodes.has(node_id):
		return
	var node: Dictionary = nodes[node_id]
	if node.active or node.locked:
		return
	node["active"] = true
	if level % 3 == 0:
		for next_node in nodes.values():
			if not next_node.active:
				next_node.locked = false
				break
	_emit_noise(node["pos"], GameConfig.NODE_ALERT_RADIUS * _noise_scale(), peer_id)
	_add_pulse_event(node["pos"], 190.0, 1.0, Color("#ffcf6a"))
	if peer_id >= 0:
		var player: Dictionary = players.get(peer_id, {})
		if not player.is_empty():
			player["shot_ready_at"] = maxf(float(player["shot_ready_at"]), server_time + 0.02)


func _rescue_player(peer_id: int, rescuer_id: int) -> void:
	if not players.has(peer_id) or not players.has(rescuer_id):
		return
	var player: Dictionary = players[peer_id]
	if not player["downed"]:
		return
	player["downed"] = false
	player["waiting"] = false
	player["down_timer"] = 0.0
	player["health"] = maxf(float(difficulty.hp) * 0.4, 40.0)
	_add_pulse_event(player["pos"], 70.0, 0.55, Color("#66e0ff"))
	_emit_noise(player["pos"], 170.0 * _noise_scale(), rescuer_id)


func _damage_player(player_id: int, amount: float) -> void:
	if not players.has(player_id):
		return
	var player: Dictionary = players[player_id]
	if player["downed"] or player["waiting"] or _is_hidden(player):
		return
	player["health"] = maxf(float(player["health"]) - amount, 0.0)
	_add_pulse_event(player["pos"], 58.0, 0.35, Color("#ff526d"))
	if float(player["health"]) <= 0.0:
		player["breath"] = {}
		player["downed"] = true
		player["down_timer"] = GameConfig.DOWNED_RESCUE_TIME
		player["input_move"] = Vector2.ZERO
		_check_team_state()


func _complete_objective() -> void:
	if phase != "playing":
		return
	if level >= GameConfig.MAX_LEVEL:
		_begin_extraction()
		return
	phase = "intermission"
	phase_time = 0.0
	_generate_map_candidates()
	_generate_upgrade_offers()


func _begin_extraction() -> void:
	phase = "extraction"
	phase_time = 0.0
	extraction_position = _room_rect(Vector2i.ZERO).get_center()
	for player_value in players.values():
		var player: Dictionary = player_value
		if player["waiting"] or player["downed"]:
			player["waiting"] = false
			player["downed"] = false
			player["health"] = float(difficulty.hp) * 0.5
			player["down_timer"] = 0.0
	_add_pulse_event(extraction_position, GameConfig.EXTRACTION_RADIUS, 1.6, Color("#ffffff"))


func _generate_map_candidates() -> void:
	map_candidates.clear()
	map_votes.clear()
	selected_candidate_index = -1
	var count := GameConfig.candidate_count_for_players(players.size())
	var frontier: Array[Vector2i] = []
	var occupied_neighbors: Dictionary = {}
	for room_key in rooms.keys():
		var room_coord: Vector2i = room_key
		var neighbor_offsets := [
			Vector2i(1, 0),
			Vector2i(-1, 0),
			Vector2i(0, 1),
			Vector2i(0, -1),
		]
		for offset in neighbor_offsets:
			var candidate_coord: Vector2i = room_coord + offset
			if rooms.has(candidate_coord) or occupied_neighbors.has(candidate_coord):
				continue
			occupied_neighbors[candidate_coord] = true
			frontier.append(candidate_coord)
	_shuffle_array(frontier)
	for index in range(mini(count, frontier.size())):
		var coord := frontier[index]
		var template := rng.randi_range(0, GameConfig.ROOM_TEMPLATE_NAMES.size() - 1)
		map_candidates.append({
			"index": index,
			"coord_x": coord.x,
			"coord_y": coord.y,
			"template": template,
			"name": GameConfig.ROOM_TEMPLATE_NAMES[template],
			"description": GameConfig.ROOM_TEMPLATE_DESCRIPTIONS[template],
		})


func _generate_upgrade_offers() -> void:
	for player_value in players.values():
		var player: Dictionary = player_value
		player["chosen_upgrade"] = ""
		var pool := GameConfig.UPGRADE_POOL.duplicate(true)
		var filtered: Array = []
		for upgrade_value in pool:
			var upgrade: Dictionary = upgrade_value
			var upgrade_id: String = upgrade["id"]
			var owned := int(player["upgrades"].get(upgrade_id, 0))
			if upgrade.tag == "Trade-off" and owned > 0:
				continue
			if player.upgrades.has("ghost_run") and (upgrade.tag == "Sonar" or upgrade_id == "long_echo"):
				continue
			if upgrade_id == "ghost_run" and player.upgrades.has("long_echo"):
				continue
			if upgrade_id in ["decoy", "sound_wall", "silence_field", "echo_mine"] and owned > 0:
				continue
			filtered.append(upgrade)
		_shuffle_array(filtered)
		# Automatic selection uses the first offer. Keep trade-offs opt-in.
		for option in filtered:
			if option.tag != "Trade-off":
				filtered.erase(option)
				filtered.push_front(option)
				break
		var offers: Array = []
		for index in range(mini(3, filtered.size())):
			offers.append(filtered[index]["id"])
		player["upgrade_offers"] = offers


func _try_finish_intermission() -> void:
	if phase != "intermission" or players.is_empty():
		return
	var all_upgraded := true
	for player_value in players.values():
		var player: Dictionary = player_value
		if str(player.get("chosen_upgrade", "")) == "":
			all_upgraded = false
			break
	if not all_upgraded:
		return
	if map_candidates.size() > 1:
		for player_id in players.keys():
			if not map_votes.has(player_id):
				return
	selected_candidate_index = _winning_candidate_index()
	_advance_level()


func _update_intermission() -> void:
	if phase != "intermission":
		return
	if phase_time >= GameConfig.INTERMISSION_TIMEOUT:
		for player_value in players.values():
			var player: Dictionary = player_value
			if str(player.get("chosen_upgrade", "")) == "" and not player["upgrade_offers"].is_empty():
				var auto_id: String = player["upgrade_offers"][0]
				_apply_upgrade(player, auto_id)
				player["chosen_upgrade"] = auto_id
		for player_id in players.keys():
			if not map_votes.has(player_id) and not map_candidates.is_empty():
				map_votes[player_id] = 0
		selected_candidate_index = _winning_candidate_index()
		_advance_level()


func _winning_candidate_index() -> int:
	if map_candidates.is_empty():
		return -1
	if map_candidates.size() == 1:
		return 0
	var counts: Dictionary = {}
	for vote_value in map_votes.values():
		var vote := int(vote_value)
		counts[vote] = int(counts.get(vote, 0)) + 1
	var highest_count := -1
	var winners: Array[int] = []
	for candidate_index in range(map_candidates.size()):
		var count := int(counts.get(candidate_index, 0))
		if count > highest_count:
			highest_count = count
			winners = [candidate_index]
		elif count == highest_count:
			winners.append(candidate_index)
	if winners.size() == 1:
		return winners[0]
	var host_vote := int(map_votes.get(host_id, winners[0]))
	if host_vote in winners:
		return host_vote
	return winners[0]


func _advance_level() -> void:
	if selected_candidate_index < 0 or selected_candidate_index >= map_candidates.size():
		selected_candidate_index = 0
	if map_candidates.is_empty():
		return
	var candidate: Dictionary = map_candidates[selected_candidate_index]
	var coord := Vector2i(int(candidate["coord_x"]), int(candidate["coord_y"]))
	_add_room(coord, int(candidate["template"]))
	level += 1
	phase = "playing"
	phase_time = 0.0
	for player_value in players.values():
		var player: Dictionary = player_value
		if player["waiting"] or player["downed"]:
			player["waiting"] = false
			player["downed"] = false
			player["health"] = float(difficulty.hp)
			player["down_timer"] = 0.0
		else:
			player["health"] = float(difficulty.hp)
		player["silence_until"] = 0.0
	_begin_level()


func _apply_upgrade(player: Dictionary, upgrade_id: String) -> void:
	var upgrades: Dictionary = player["upgrades"]
	upgrades[upgrade_id] = int(upgrades.get(upgrade_id, 0)) + 1
	if upgrade_id == "gun_mag":
		player["ammo"] = _magazine_size(player)


func _ability_cooldowns(player: Dictionary) -> Dictionary:
	return {
		"decoy": maxf(float(player.get("decoy_ready_at", 0.0)) - server_time, 0.0),
		"sound_wall": maxf(float(player.get("sound_wall_ready_at", 0.0)) - server_time, 0.0),
		"silence_field": maxf(float(player.get("silence_field_ready_at", 0.0)) - server_time, 0.0),
		"echo_mine": maxf(float(player.get("echo_mine_ready_at", 0.0)) - server_time, 0.0),
	}


func _gun_damage(player: Dictionary) -> float:
	return GameConfig.GUN_DAMAGE + int(player["upgrades"].get("gun_damage", 0)) * 20.0


func _magazine_size(player: Dictionary) -> int:
	return GameConfig.GUN_MAGAZINE + int(player["upgrades"].get("gun_mag", 0)) * 2


func _reload_time(player: Dictionary) -> float:
	return GameConfig.GUN_RELOAD_TIME / (1.0 + int(player["upgrades"].get("reload_speed", 0)) * 0.20)


func _walk_noise_radius(player: Dictionary) -> float:
	return maxf(GameConfig.WALK_NOISE_RADIUS - int(player["upgrades"].get("quiet_step", 0)) * 28.0, 28.0)


func _run_noise_radius(player: Dictionary) -> float:
	return maxf(GameConfig.RUN_NOISE_RADIUS - int(player["upgrades"].get("quiet_run", 0)) * 45.0, 75.0)


func _ability_for_slot(slot: int) -> String:
	match slot:
		1:
			return "decoy"
		2:
			return "sound_wall"
		3:
			return "silence_field"
		4:
			return "echo_mine"
	return ""


func _can_player_act(player: Dictionary) -> bool:
	return not player["downed"] and not player["waiting"] and phase in ["playing", "extraction"]


func _closest_attackable_player(position: Vector2) -> int:
	var best_id := -1
	var best_distance := INF
	for player_key in players.keys():
		var player: Dictionary = players[player_key]
		if player["downed"] or player["waiting"] or _is_hidden(player):
			continue
		var distance := position.distance_to(player["pos"])
		if distance <= GameConfig.PLAYER_RADIUS + GameConfig.ENEMY_RADIUS + 5.0 and distance < best_distance:
			best_distance = distance
			best_id = int(player_key)
	return best_id


func _ray_circle_distance(origin: Vector2, direction: Vector2, center: Vector2, radius: float) -> float:
	var to_center := center - origin
	var projection := to_center.dot(direction)
	if projection < 0.0:
		return INF
	var closest_point := origin + direction * projection
	if closest_point.distance_to(center) > radius:
		return INF
	var offset := sqrt(maxf(radius * radius - closest_point.distance_squared_to(center), 0.0))
	return maxf(projection - offset, 0.0)


func _ray_blocked_before(
	origin: Vector2,
	direction: Vector2,
	distance: float,
	ignore_radius: float
) -> bool:
	var end_point := origin + direction * maxf(distance - ignore_radius, 0.0)
	for wall in _all_wall_segments():
		var hit = Geometry2D.segment_intersects_segment(origin, end_point, wall[0], wall[1])
		if hit != null:
			return true
	return false


func _noise_scale() -> float:
	return float(difficulty.noise) * (1.5 if environment == "Absolute Silence" else 1.0)


func _emit_noise(origin: Vector2, radius: float, source: int = -1) -> void:
	if players.has(source) and _is_hidden(players[source]):
		return
	if players.has(source):
		trail.append({"pos": origin, "source": source, "at": server_time, "expires": server_time + 4.0, "radius": radius})
	for enemy_value in enemies.values():
		var enemy: Dictionary = enemy_value
		if not enemy["alive"]:
			continue
		if enemy["pos"].distance_to(origin) <= radius:
			if enemy.sleeping and radius < 200.0:
				continue
			enemy.sleeping = false
			_set_enemy_destination(enemy, origin, source)


func _update_pending_sonar_alerts() -> void:
	if pending_sonar_alerts.is_empty():
		return
	var remaining_alerts: Array = []
	for alert_value in pending_sonar_alerts:
		var alert: Dictionary = alert_value
		if float(alert["reach_at"]) > server_time:
			remaining_alerts.append(alert)
			continue
		var enemy_id := int(alert["enemy_id"])
		if not enemies.has(enemy_id):
			continue
		var enemy: Dictionary = enemies[enemy_id]
		if not enemy["alive"]:
			continue
		if enemy.sleeping:
			continue
		var source: int = alert["source"]
		if players.has(source) and not _is_hidden(players[source]):
			_set_enemy_destination(enemy, alert["origin"], source)
	pending_sonar_alerts = remaining_alerts


func _has_sound_line_of_sight(origin: Vector2, target: Vector2) -> bool:
	for wall in _all_wall_segments():
		var hit = Geometry2D.segment_intersects_segment(origin, target, wall[0], wall[1])
		if hit == null:
			continue
		if hit.distance_to(origin) > 3.0 and hit.distance_to(target) > 3.0:
			return false
	return true


func _set_enemy_destination(enemy: Dictionary, target: Vector2, source: int = -1) -> void:
	enemy["noise_source"] = source
	enemy["path_target"] = target
	enemy["path"] = PackedVector2Array()
	enemy["path_index"] = 0
	enemy["repath_timer"] = 0.0


func _set_enemy_path(enemy: Dictionary, target: Vector2) -> void:
	var path := _find_nav_path(enemy["pos"], target)
	enemy["path"] = path
	enemy["path_index"] = 0


func _follow_enemy_path(enemy: Dictionary, delta: float) -> void:
	var path: PackedVector2Array = enemy["path"]
	if path.is_empty():
		return
	var path_index := int(enemy["path_index"])
	while path_index < path.size() and enemy["pos"].distance_to(path[path_index]) < 18.0:
		path_index += 1
	if path_index >= path.size():
		enemy["path"] = PackedVector2Array()
		enemy["path_target"] = Vector2.INF
		enemy["path_index"] = 0
		return
	enemy["path_index"] = path_index
	var direction: Vector2 = enemy["pos"].direction_to(path[path_index])
	enemy["pos"] = _move_circle(
		enemy["pos"],
		direction * GameConfig.ENEMY_SPEED * delta,
		GameConfig.ENEMY_RADIUS
	)


func _spawn_enemy() -> void:
	var enemy_id := next_enemy_id
	next_enemy_id += 1
	enemies[enemy_id] = {
		"id": enemy_id,
		"kind": {4: "Tracker", 5: "Devourer", 6: "Sleeper"}.get(enemy_id, "Hunter"),
		"pos": Vector2.ZERO,
		"health": GameConfig.ENEMY_HEALTH,
		"alive": true,
		"respawn_in": 0.0,
		"path": PackedVector2Array(),
		"path_index": 0,
		"path_target": Vector2.INF,
		"repath_timer": 0.0,
		"wander_timer": rng.randf_range(0.5, 2.0),
		"attack_cooldown": 0.0,
		"stun_until": 0.0,
	}
	_respawn_enemy(enemies[enemy_id])


func _respawn_enemy(enemy: Dictionary) -> void:
	var spawn_point := _random_enemy_spawn_point()
	enemy.sleeping = enemy.kind == "Sleeper"
	enemy.noise_source = -1
	enemy.last_trace = server_time
	enemy["pos"] = spawn_point
	enemy["health"] = GameConfig.ENEMY_HEALTH
	enemy["alive"] = true
	enemy["respawn_in"] = 0.0
	enemy["path"] = PackedVector2Array()
	enemy["path_index"] = 0
	enemy["path_target"] = Vector2.INF
	enemy["repath_timer"] = 0.0
	enemy["wander_timer"] = rng.randf_range(1.0, 3.0)
	enemy["stun_until"] = 0.0


func _kill_enemy(enemy_id: int) -> void:
	if not enemies.has(enemy_id):
		return
	var enemy: Dictionary = enemies[enemy_id]
	enemy["alive"] = false
	enemy["health"] = 0.0
	enemy["respawn_in"] = GameConfig.ENEMY_RESPAWN_DELAY
	enemy["path"] = PackedVector2Array()
	enemy["path_target"] = Vector2.INF
	_add_pulse_event(enemy["pos"], 52.0, 0.35, Color("#ff526d"))


func _alive_or_pending_enemy_count() -> int:
	return enemies.size()


func _random_enemy_spawn_point() -> Vector2:
	var room_keys := rooms.keys()
	for _attempt in range(30):
		var coord: Vector2i = room_keys[rng.randi_range(0, room_keys.size() - 1)]
		var candidate := _random_point_in_room(coord, 58.0, rng.randi())
		var far_enough := true
		for player_value in players.values():
			var player: Dictionary = player_value
			if player["waiting"]:
				continue
			if candidate.distance_to(player["pos"]) < 310.0:
				far_enough = false
				break
		if far_enough:
			return candidate
	return _room_rect(room_keys[0]).get_center() + Vector2(180.0, 120.0)


func _random_wander_point() -> Vector2:
	var room_keys := rooms.keys()
	var coord: Vector2i = room_keys[rng.randi_range(0, room_keys.size() - 1)]
	return _random_point_in_room(coord, 52.0, rng.randi())


func _random_point_in_room(room_coord: Vector2i, clearance: float, salt: int) -> Vector2:
	var rect := _room_rect(room_coord).grow(-GameConfig.ROOM_MARGIN - clearance)
	var local_rng := RandomNumberGenerator.new()
	local_rng.seed = hash("%s:%s:%s" % [rng.seed, room_coord, salt])
	for _attempt in range(80):
		var point := Vector2(
			local_rng.randf_range(rect.position.x, rect.end.x),
			local_rng.randf_range(rect.position.y, rect.end.y)
		)
		if _is_point_clear_of_walls(point, clearance):
			return point
	return rect.get_center()


func _point_inside_any_room(point: Vector2) -> bool:
	for room_key in rooms.keys():
		var rect := _room_rect(room_key).grow(-GameConfig.ROOM_MARGIN)
		if rect.has_point(point):
			return true
	for corridor in corridors:
		if corridor.has_point(point):
			return true
	return false


func _is_point_clear_of_walls(point: Vector2, clearance: float) -> bool:
	for wall in _all_wall_segments():
		var nearest := Geometry2D.get_closest_point_to_segment(point, wall[0], wall[1])
		if nearest.distance_to(point) < clearance:
			return false
	return true


func _add_room(room_coord: Vector2i, template: int) -> void:
	rooms[room_coord] = {
		"coord": room_coord,
		"template": template,
	}
	_rebuild_map_geometry()
	# Keep the four approaches connected before this room becomes part of a route.
	var layout: Array = rooms[room_coord].furniture
	var center := _room_rect(room_coord).get_center()
	while not layout.is_empty() and not _approaches_connected(center):
		layout.pop_back()
		_rebuild_map_geometry()


func _approaches_connected(center: Vector2) -> bool:
	var half := GameConfig.TILE_SIZE * 0.5 - Vector2.ONE * 60.0
	for side in [Vector2.UP, Vector2.DOWN, Vector2.LEFT, Vector2.RIGHT]:
		if _find_nav_path(center, center + side * half).is_empty():
			return false
	return true


func _room_rect(room_coord: Vector2i) -> Rect2:
	return Rect2(Vector2(room_coord) * GameConfig.ROOM_STRIDE, GameConfig.TILE_SIZE)


func _add_corridor(entrance: Vector2, outward: Vector2) -> void:
	var edge := outward.orthogonal() * GameConfig.DOOR_WIDTH * 0.5
	var span := outward * GameConfig.CORRIDOR_LENGTH
	_add_segment(entrance - edge, entrance - edge + span)
	_add_segment(entrance + edge, entrance + edge + span)
	corridors.append(Rect2(entrance - edge, span + edge * 2.0).abs())


func _rebuild_map_geometry() -> void:
	corridors.clear()
	next_map_object_id = 1
	wall_segments.clear()
	wall_group_ids.clear()
	doors.clear()
	obstacles.clear()
	for room_key in rooms.keys():
		var coord: Vector2i = room_key
		var room: Dictionary = rooms[coord]
		_build_room_walls(coord, int(room["template"]))
	for room_key in rooms.keys():
		var coord: Vector2i = room_key
		var room: Dictionary = rooms[coord]
		_ensure_room_furniture(coord, int(room["template"]))
	for room_key in rooms.keys():
		var room: Dictionary = rooms[room_key]
		for furniture_value in room["furniture"]:
			var furniture: Dictionary = furniture_value
			_add_obstacle_rect(
				furniture["center"],
				furniture["size"],
				str(furniture["kind"])
			)
	_rebuild_navigation()
	map_revision += 1


func _build_room_walls(coord: Vector2i, template: int) -> void:
	var rect := _room_rect(coord).grow(-GameConfig.ROOM_MARGIN)
	var x0 := rect.position.x
	var x1 := rect.end.x
	var y0 := rect.position.y
	var y1 := rect.end.y
	var center_x := rect.get_center().x
	var center_y := rect.get_center().y
	var half_door := GameConfig.DOOR_WIDTH * 0.5

	if rooms.has(coord + Vector2i(0, -1)):
		_add_segment(Vector2(x0, y0), Vector2(center_x - half_door, y0))
		_add_segment(Vector2(center_x + half_door, y0), Vector2(x1, y0))
	else:
		_add_segment(Vector2(x0, y0), Vector2(x1, y0))

	if rooms.has(coord + Vector2i(0, 1)):
		_add_segment(Vector2(x0, y1), Vector2(center_x - half_door, y1))
		_add_segment(Vector2(center_x + half_door, y1), Vector2(x1, y1))
		_add_corridor(Vector2(center_x, y1), Vector2.DOWN)
		_add_door(
			Vector2(center_x, y1),
			"horizontal",
			GameConfig.DOOR_WIDTH,
			Vector2.DOWN
		)
	else:
		_add_segment(Vector2(x0, y1), Vector2(x1, y1))

	if rooms.has(coord + Vector2i(-1, 0)):
		_add_segment(Vector2(x0, y0), Vector2(x0, center_y - half_door))
		_add_segment(Vector2(x0, center_y + half_door), Vector2(x0, y1))
	else:
		_add_segment(Vector2(x0, y0), Vector2(x0, y1))

	if rooms.has(coord + Vector2i(1, 0)):
		_add_segment(Vector2(x1, y0), Vector2(x1, center_y - half_door))
		_add_segment(Vector2(x1, center_y + half_door), Vector2(x1, y1))
		_add_corridor(Vector2(x1, center_y), Vector2.RIGHT)
		_add_door(
			Vector2(x1, center_y),
			"vertical",
			GameConfig.DOOR_WIDTH,
			Vector2.RIGHT
		)
	else:
		_add_segment(Vector2(x1, y0), Vector2(x1, y1))

	match template:
		0:
			_add_segment(
				Vector2(x0, center_y - 92.0),
				Vector2(center_x - 206.0, center_y - 92.0)
			)
			_add_segment(
				Vector2(center_x - 206.0, center_y - 92.0),
				Vector2(center_x - 206.0, center_y - 10.0)
			)
			_add_segment(
				Vector2(center_x + 206.0, center_y + 88.0),
				Vector2(x1, center_y + 88.0)
			)
			_add_segment(
				Vector2(center_x + 206.0, center_y + 10.0),
				Vector2(center_x + 206.0, center_y + 88.0)
			)
		1:
			var pillar_offsets := [
				Vector2(-230.0, -150.0),
				Vector2(230.0, -150.0),
				Vector2(-230.0, 150.0),
				Vector2(230.0, 150.0),
				Vector2(0.0, 220.0),
			]
			var center := rect.get_center()
			for offset_value in pillar_offsets:
				var offset: Vector2 = offset_value
				_add_segment(center + offset + Vector2(-42, -32), center + offset + Vector2(42, -32))
				_add_segment(center + offset + Vector2(42, -32), center + offset + Vector2(42, 32))
				_add_segment(center + offset + Vector2(42, 32), center + offset + Vector2(-42, 32))
				_add_segment(center + offset + Vector2(-42, 32), center + offset + Vector2(-42, -32))
		2:
			_add_segment(
				Vector2(center_x - 104.0, y0 + 108.0),
				Vector2(center_x - 104.0, center_y - 118.0)
			)
			_add_segment(
				Vector2(center_x + 104.0, center_y + 118.0),
				Vector2(center_x + 104.0, y1 - 108.0)
			)
			_add_segment(
				Vector2(x0 + 112.0, center_y + 22.0),
				Vector2(center_x - 168.0, center_y + 22.0)
			)
			_add_segment(
				Vector2(center_x + 168.0, center_y - 22.0),
				Vector2(x1 - 112.0, center_y - 22.0)
			)
		3:
			_add_segment(
				Vector2(x0 + 72.0, y0 + 180.0),
				Vector2(center_x - 72.0, y0 + 180.0)
			)
			_add_segment(
				Vector2(center_x - 72.0, y0 + 180.0),
				Vector2(center_x - 72.0, center_y - 22.0)
			)
			_add_segment(
				Vector2(center_x - 72.0, center_y - 22.0),
				Vector2(center_x + 214.0, center_y - 22.0)
			)
			_add_segment(
				Vector2(center_x + 214.0, center_y - 22.0),
				Vector2(center_x + 214.0, y1 - 150.0)
			)
			_add_segment(
				Vector2(center_x - 164.0, y1 - 150.0),
				Vector2(x1 - 72.0, y1 - 150.0)
			)
		4:
			_add_segment(
				Vector2(center_x - 228.0, center_y - 178.0),
				Vector2(center_x + 76.0, center_y - 178.0)
			)
			_add_segment(
				Vector2(center_x - 228.0, center_y - 178.0),
				Vector2(center_x - 228.0, center_y + 178.0)
			)
			_add_segment(
				Vector2(center_x - 228.0, center_y + 178.0),
				Vector2(center_x + 228.0, center_y + 178.0)
			)
			_add_segment(
				Vector2(center_x + 228.0, center_y + 178.0),
				Vector2(center_x + 228.0, center_y + 28.0)
			)
		5:
			_add_segment(
				Vector2(x0 + 92.0, center_y - 184.0),
				Vector2(center_x - 152.0, center_y - 184.0)
			)
			_add_segment(
				Vector2(center_x - 118.0, center_y - 76.0),
				Vector2(center_x + 126.0, center_y - 76.0)
			)
			_add_segment(
				Vector2(center_x + 188.0, center_y + 24.0),
				Vector2(x1 - 92.0, center_y + 24.0)
			)
			_add_segment(
				Vector2(x0 + 164.0, center_y + 142.0),
				Vector2(center_x - 54.0, center_y + 142.0)
			)
			_add_segment(
				Vector2(center_x + 112.0, center_y + 132.0),
				Vector2(center_x + 112.0, y1 - 118.0)
			)
			_add_segment(
				Vector2(center_x - 264.0, center_y - 184.0),
				Vector2(center_x - 264.0, center_y + 38.0)
			)
		6:
			_add_partition_with_door(
				Vector2(x0, center_y - 104.0),
				Vector2(x1, center_y - 104.0),
				Vector2(center_x - 148.0, center_y - 104.0),
				124.0,
				Vector2.DOWN
			)
			_add_partition_with_door(
				Vector2(x0, center_y + 104.0),
				Vector2(x1, center_y + 104.0),
				Vector2(center_x + 148.0, center_y + 104.0),
				124.0,
				Vector2.UP
			)
			_add_segment(
				Vector2(x0 + 236.0, y0),
				Vector2(x0 + 236.0, center_y - 168.0)
			)
			_add_segment(
				Vector2(x1 - 236.0, center_y + 168.0),
				Vector2(x1 - 236.0, y1)
			)
		7:
			_add_partition_with_door(
				Vector2(center_x, y0 + 46.0),
				Vector2(center_x, center_y - 42.0),
				Vector2(center_x, center_y - 158.0),
				112.0,
				Vector2.LEFT
			)
			_add_partition_with_door(
				Vector2(center_x, center_y + 42.0),
				Vector2(center_x, y1 - 46.0),
				Vector2(center_x, center_y + 158.0),
				112.0,
				Vector2.RIGHT
			)
			_add_partition_with_door(
				Vector2(x0 + 48.0, center_y - 56.0),
				Vector2(center_x - 54.0, center_y - 56.0),
				Vector2(x0 + 292.0, center_y - 56.0),
				108.0,
				Vector2.DOWN
			)
			_add_partition_with_door(
				Vector2(center_x + 54.0, center_y + 56.0),
				Vector2(x1 - 48.0, center_y + 56.0),
				Vector2(x1 - 292.0, center_y + 56.0),
				108.0,
				Vector2.UP
			)
		8:
			_add_segment(
				Vector2(center_x - 244.0, center_y - 150.0),
				Vector2(center_x + 38.0, center_y - 150.0)
			)
			_add_segment(
				Vector2(center_x - 244.0, center_y - 150.0),
				Vector2(center_x - 244.0, center_y + 72.0)
			)
			_add_segment(
				Vector2(center_x - 44.0, center_y + 154.0),
				Vector2(center_x + 254.0, center_y + 154.0)
			)
			_add_segment(
				Vector2(center_x + 254.0, center_y - 126.0),
				Vector2(center_x + 254.0, center_y + 154.0)
			)


func _add_partition_with_door(
	a: Vector2,
	b: Vector2,
	door_center: Vector2,
	door_width: float,
	inward_direction: Vector2
) -> void:
	var direction := a.direction_to(b)
	var gap_start := door_center - direction * door_width * 0.5
	var gap_end := door_center + direction * door_width * 0.5
	if a.distance_to(gap_start) > 1.0:
		_add_segment(a, gap_start)
	if gap_end.distance_to(b) > 1.0:
		_add_segment(gap_end, b)
	var orientation := "horizontal" if absf(direction.x) >= absf(direction.y) else "vertical"
	_add_door(door_center, orientation, door_width, inward_direction)


func _add_door(
	position: Vector2,
	orientation: String,
	width: float,
	inward_direction: Vector2
) -> void:
	var door_id := next_map_object_id
	next_map_object_id += 1
	var group_id := "door:%d" % door_id
	var closed_direction := Vector2.RIGHT if orientation == "horizontal" else Vector2.DOWN
	var half_width := width * 0.5
	var hinge := position - closed_direction * half_width
	var frame_end := position + closed_direction * half_width
	var turn_sign := 1.0 if closed_direction.angle_to(inward_direction) >= 0.0 else -1.0
	var panel_direction := closed_direction.rotated(
		turn_sign * deg_to_rad(GameConfig.DOOR_PANEL_OPEN_ANGLE)
	)
	var open_end := hinge + panel_direction * width * 0.94
	var state_key := "%.2f:%.2f:%s" % [position.x, position.y, orientation]
	var is_open := bool(door_states.get(state_key, true))
	var panel_end := open_end if is_open else frame_end
	_add_segment(hinge, panel_end, group_id)
	doors.append({
		"id": door_id,
		"group_id": group_id,
		"pos": position,
		"orientation": orientation,
		"frame_a": hinge,
		"frame_b": frame_end,
		"closed_panel_b": frame_end,
		"open_panel_b": open_end,
		"panel_a": hinge,
		"panel_b": panel_end,
		"inward": inward_direction.normalized(),
		"state_key": state_key,
		"open": is_open,
	})


func _ensure_room_furniture(room_coord: Vector2i, template: int) -> void:
	var room: Dictionary = rooms[room_coord]
	if room.has("furniture"):
		return
	var room_rect := _room_rect(room_coord)
	var room_center := room_rect.get_center()
	var border_centers := [
		Vector2(room_center.x, room_rect.position.y),
		Vector2(room_center.x, room_rect.end.y),
		Vector2(room_rect.position.x, room_center.y),
		Vector2(room_rect.end.x, room_center.y),
	]
	var furniture_specs := [
		{"kind": "Dining Table", "size": Vector2(94, 44)},
		{"kind": "Box Table", "size": Vector2(78, 48)},
	]
	var props := [
		{"kind": "Crate", "size": Vector2(58, 58)},
		{"kind": "Vent Fan", "size": Vector2(62, 62)},
		{"kind": "Barrier", "size": Vector2(104, 24)},
		{"kind": "Cabinet", "size": Vector2(64, 148)},
		{"kind": "Bench", "size": Vector2(164, 54)},
		{"kind": "Equipment", "size": Vector2(86, 92)},
	]
	for index in range(3):
		furniture_specs.append(props[(template + index) % props.size()])
	var layout: Array = []
	for furniture_index in range(furniture_specs.size()):
		var spec: Dictionary = furniture_specs[furniture_index]
		var size: Vector2 = spec["size"]
		if furniture_index % 2 == 1:
			size = Vector2(size.y, size.x)
		var clearance := maxf(size.x, size.y) * 0.62 + 22.0
		var position := Vector2.INF
		for _attempt in range(40):
			var candidate := _random_point_in_room(
				room_coord,
				clearance,
				400 + template * 10 + furniture_index + _attempt * 17
			)
			if candidate.distance_to(room_center) < 112.0:
				continue
			var near_future_door := false
			for border_center_value in border_centers:
				var border_center: Vector2 = border_center_value
				# Reserve the approach even before the neighboring room exists.
				var approach_end := border_center.move_toward(room_center, 330.0)
				var nearest := Geometry2D.get_closest_point_to_segment(candidate, border_center, approach_end)
				if candidate.distance_to(nearest) < clearance + 32.0:
					near_future_door = true
					break
			if near_future_door:
				continue
			var too_close_to_door := false
			for door_value in doors:
				var door: Dictionary = door_value
				if candidate.distance_to(door["pos"]) < 122.0:
					too_close_to_door = true
					break
			if too_close_to_door:
				continue
			var overlaps_furniture := false
			for existing_value in layout:
				var existing: Dictionary = existing_value
				var existing_size: Vector2 = existing["size"]
				var min_spacing := (size.length() + existing_size.length()) * 0.5 + 44.0
				if candidate.distance_to(existing["center"]) < min_spacing:
					overlaps_furniture = true
					break
			if overlaps_furniture:
				continue
			position = candidate
			break
		if position == Vector2.INF:
			continue
		layout.append({
			"center": position,
			"size": size,
			"kind": str(spec["kind"]),
		})
	room["furniture"] = layout


func _add_obstacle_rect(center: Vector2, size: Vector2, kind: String) -> void:
	var obstacle_id := next_map_object_id
	next_map_object_id += 1
	var group_id := "obstacle:%d" % obstacle_id
	var state_key := "%.2f:%.2f:%s" % [center.x, center.y, kind]
	var interactive := kind in ["Dining Table", "Box Table"]
	var flipped := bool(furniture_states.get(state_key, false))
	var half := size * 0.5
	var points := PackedVector2Array([
		center + Vector2(-half.x, -half.y),
		center + Vector2(half.x, -half.y),
		center + Vector2(half.x, half.y),
		center + Vector2(-half.x, half.y),
	])
	for point_index in range(4):
		_add_segment(points[point_index], points[(point_index + 1) % 4], group_id)
	obstacles.append({
		"id": obstacle_id,
		"group_id": group_id,
		"kind": kind,
		"center": center,
		"size": size,
		"points": points,
		"state_key": state_key,
		"interactive": interactive,
		"flipped": flipped,
	})


func _add_segment(a: Vector2, b: Vector2, group_id: String = "wall") -> void:
	wall_segments.append(PackedVector2Array([a, b]))
	wall_group_ids.append(group_id)


func _all_wall_segments() -> Array[PackedVector2Array]:
	var result: Array[PackedVector2Array] = []
	result.append_array(wall_segments)
	for wall_value in temporary_walls.values():
		var wall: Dictionary = wall_value
		result.append(wall["segment"])
	return result


func _rebuild_navigation() -> void:
	if rooms.is_empty():
		return
	var min_x := 2147483647
	var min_y := 2147483647
	var max_x := -2147483648
	var max_y := -2147483648
	for room_key in rooms.keys():
		var rect := _room_rect(room_key)
		min_x = mini(min_x, floori(rect.position.x / nav_cell_size))
		min_y = mini(min_y, floori(rect.position.y / nav_cell_size))
		max_x = maxi(max_x, ceili(rect.end.x / nav_cell_size))
		max_y = maxi(max_y, ceili(rect.end.y / nav_cell_size))

	nav_region = Rect2i(Vector2i(min_x, min_y), Vector2i(max_x - min_x + 1, max_y - min_y + 1))
	nav.region = nav_region
	nav.cell_size = Vector2(nav_cell_size, nav_cell_size)
	nav.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_NEVER
	nav.update()
	nav.fill_solid_region(nav_region, true)

	# Rasterize floor and wall bounds separately to avoid testing every wall at every cell.
	for coord in rooms:
		_mark_floor(_room_rect(coord).grow(-GameConfig.ROOM_MARGIN))
	for corridor in corridors:
		_mark_floor(corridor)
	var clearance := GameConfig.PLAYER_RADIUS + 1.0
	for wall in _all_wall_segments():
		var bounds := Rect2(wall[0], wall[1] - wall[0]).abs().grow(clearance)
		var cells := _cell_bounds(bounds)
		for y in range(cells.position.y, cells.end.y):
			for x in range(cells.position.x, cells.end.x):
				var point := Vector2(x + 0.5, y + 0.5) * nav_cell_size
				var nearest := Geometry2D.get_closest_point_to_segment(point, wall[0], wall[1])
				if nearest.distance_to(point) < clearance:
					nav.set_point_solid(Vector2i(x, y), true)


func _cell_bounds(rect: Rect2) -> Rect2i:
	var first := Vector2i((rect.position / nav_cell_size - Vector2.ONE * 0.5).ceil())
	var last := Vector2i((rect.end / nav_cell_size - Vector2.ONE * 0.5).ceil())
	return Rect2i(first, last - first).intersection(nav_region)


func _mark_floor(rect: Rect2) -> void:
	var cells := _cell_bounds(rect)
	if cells.has_area():
		nav.fill_solid_region(cells, false)


func _find_nav_path(from: Vector2, to: Vector2) -> PackedVector2Array:
	var from_cell := _nearest_open_cell(Vector2i(floori(from.x / nav_cell_size), floori(from.y / nav_cell_size)))
	var to_cell := _nearest_open_cell(Vector2i(floori(to.x / nav_cell_size), floori(to.y / nav_cell_size)))
	if from_cell == Vector2i(-2147483648, -2147483648) or to_cell == Vector2i(-2147483648, -2147483648):
		return PackedVector2Array()
	var id_path := nav.get_id_path(from_cell, to_cell)
	var result := PackedVector2Array()
	for cell_value in id_path:
		var cell: Vector2i = cell_value
		var world_point := Vector2(cell) * nav_cell_size + Vector2.ONE * nav_cell_size * 0.5
		if not result.is_empty() and result[result.size() - 1].distance_to(world_point) < 2.0:
			continue
		result.append(world_point)
	if not result.is_empty():
		result[result.size() - 1] = to
	return result


func _nearest_open_cell(start: Vector2i) -> Vector2i:
	if nav_region.has_point(start) and not nav.is_point_solid(start):
		return start
	for radius in range(1, 7):
		for y in range(-radius, radius + 1):
			for x in range(-radius, radius + 1):
				if absi(x) != radius and absi(y) != radius:
					continue
				var candidate := start + Vector2i(x, y)
				if nav_region.has_point(candidate) and not nav.is_point_solid(candidate):
					return candidate
	return Vector2i(-2147483648, -2147483648)


func _move_circle(start: Vector2, movement: Vector2, radius: float) -> Vector2:
	var position := start + movement
	var all_walls := _all_wall_segments()
	for _iteration in range(3):
		var adjusted := false
		for wall in all_walls:
			var nearest := Geometry2D.get_closest_point_to_segment(position, wall[0], wall[1])
			var distance := position.distance_to(nearest)
			if distance >= radius:
				continue
			var normal := (position - nearest).normalized()
			if normal == Vector2.ZERO:
				var wall_direction := wall[0].direction_to(wall[1])
				normal = Vector2(-wall_direction.y, wall_direction.x)
			position = nearest + normal * (radius + 0.6)
			adjusted = true
		if not adjusted:
			break
	return position


func _add_pulse_event(position: Vector2, radius: float, lifetime: float, color: Color) -> void:
	pulse_events.append({
		"id": next_effect_id,
		"pos": position,
		"radius": radius,
		"life": lifetime,
		"max_life": lifetime,
		"color": color,
	})
	next_effect_id += 1


func _prune_events(delta: float) -> void:
	for index in range(shot_events.size() - 1, -1, -1):
		shot_events[index]["life"] = float(shot_events[index]["life"]) - delta
		if float(shot_events[index]["life"]) <= 0.0:
			shot_events.remove_at(index)
	for index in range(pulse_events.size() - 1, -1, -1):
		pulse_events[index]["life"] = float(pulse_events[index]["life"]) - delta
		if float(pulse_events[index]["life"]) <= 0.0:
			pulse_events.remove_at(index)
	for index in range(interaction_events.size() - 1, -1, -1):
		interaction_events[index]["life"] = float(interaction_events[index]["life"]) - delta
		if float(interaction_events[index]["life"]) <= 0.0:
			interaction_events.remove_at(index)


func _shuffle_array(values: Array) -> void:
	for index in range(values.size() - 1, 0, -1):
		var swap_index := rng.randi_range(0, index)
		var temporary = values[index]
		values[index] = values[swap_index]
		values[swap_index] = temporary

