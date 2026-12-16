extends SceneTree

var failures: Array[String] = []


func _initialize() -> void:
	_test_late_game()
	_test_breath_difficulty()
	_test_room_codes()
	_test_player_scaling()
	_test_combat_and_rescue()
	_test_voice_downsampling()
	_test_sonar_reflection_and_zoom()
	_test_ambient_visibility_clip()
	_test_sonar_reveal_expiry()
	_test_enemy_hears_sonar()
	_test_door_and_table_interactions()
	_test_corridors()
	_test_full_campaign()
	if failures.is_empty():
		print("SMOKE_TEST_OK")
		quit(0)
	else:
		for failure in failures:
			push_error(failure)
		print("SMOKE_TEST_FAILED: %d" % failures.size())
		quit(1)


func _expect(condition: bool, message: String) -> void:
	if not condition:
		failures.append(message)


func _test_late_game() -> void:
	var sim := GameSimulation.new()
	sim.start_game([{"id": 1, "name": "Scout"}], 4458, 1)
	var seen := []
	for floor_number in range(2, 8):
		sim.level = floor_number
		sim._begin_level()
		if floor_number <= 5:
			_expect(not seen.has(sim.environment), "Events must rotate before repeating")
			seen.append(sim.environment)
	var player: Dictionary = sim.players[1]
	var tracker: Dictionary = sim.enemies[4]
	var sleeper: Dictionary = sim.enemies[6]
	_expect(tracker.kind == "Tracker" and sleeper.sleeping, "Specialists must join the campaign")
	sim.enemies[5].pos = player.pos
	_expect(sim.snapshot().players[0].jammed, "Nearby Devourer must disrupt scans")
	sim.server_time = 1.0
	sleeper.pos = player.pos
	tracker.pos = player.pos + Vector2(180, 0)
	sim._emit_noise(player.pos, 105.0, 1)
	_expect(sleeper.sleeping, "Quiet steps must leave Sleepers asleep")
	sim._update_enemies(0.01)
	_expect(tracker.noise_source == 1, "Tracker must acquire recent sounds outside normal range")
	sim.environment = "Blackout Alarm"
	sim.server_time = 9.0
	sim.next_alarm = 8.0
	sim._update_environment()
	_expect(sim.trail.is_empty() and not sleeper.sleeping and sim.alarm_count == 1, "Alarm wakes sleepers after traces expire")
	_disable_enemy_threat(sim)
	sim.set_player_input(1, Vector2.RIGHT, 0.0, true)
	player.upgrades = {"ghost_run": 1, "passive": 1}
	sim._update_players(0.05)
	sim.request_sonar(1, Vector2.RIGHT)
	_expect(sim.trail.is_empty() and sim.pending_sonar_alerts.is_empty(), "Ghost Run disables footsteps and active scans")
	_expect(GameConfig.sonar_cooldown(player.upgrades) == 2.0 * GameConfig.SONAR_COOLDOWN, "Passive scans double cooldown")
	for event in ["Downpour", "Absolute Silence"]:
		sim.environment = event
		player.upgrades = {}
		player.noise_timer = 0.0
		sim._update_players(0.02)
		var factor := 0.45 if event == "Downpour" else 1.5
		_expect(is_equal_approx(sim.trail.back().radius, GameConfig.RUN_NOISE_RADIUS * factor), "Apply event noise modifiers")


func _test_breath_difficulty() -> void:
	for index in range(GameConfig.DIFFICULTIES.size()):
		var sim := GameSimulation.new()
		sim.start_game([{"id": 1, "name": "Scout"}], 4458, 1, index)
		var player: Dictionary = sim.players[1]
		var enemy: Dictionary = sim.enemies.values()[0]
		var preset: Dictionary = GameConfig.DIFFICULTIES[index]
		_expect(player.health == preset.hp, "Difficulty should set starting HP")
		enemy.pos = player.pos + Vector2(32, 0)
		sim.set_player_input(1, Vector2.RIGHT, 0.0, false)
		sim._update_players(0.02)
		_expect(is_equal_approx(sim.pulse_events.back().radius, 105.0 * preset.noise), "Scale footstep rings")
		_expect(sim._is_hidden(player), "Walking into range immediately triggers protection")
		var first_round: int = player.breath.round
		sim.set_player_input(1, Vector2.RIGHT, 0.0, true)
		sim._update_breath(player)
		_expect(player.breath.round == first_round, "Sprinting must not restart the check")
		for number in range(preset.checks):
			sim._update_breath(player)
			_expect(enemy.noise_source == -1, "Breathing must clear prior tracking")
			sim._emit_noise(player.pos, 300.0, 1)
			_expect(enemy.path_target == Vector2.INF, "Hidden players cannot attract enemies")
			_expect(sim._closest_attackable_player(enemy.pos) == -1, "Skip hidden targets")
			sim._damage_player(1, 25.0)
			_expect(player.health == preset.hp, "Protect players during the check")
			sim.server_time = player.breath.start + player.breath.target
			sim.request_breath(1, player.breath.round)
			_expect(player.breath.completed == number + 1, "Count each successful check once")
			sim.server_time += 0.9
		sim.server_time += 5.0
		sim._update_breath(player)
		_expect(sim._is_hidden(player) and player.breath.success, "Stay hidden after the final check")
		sim.set_player_input(1, Vector2.RIGHT, 0.0, false)
		sim._update_breath(player)
		_expect(sim._closest_attackable_player(enemy.pos) == -1, "Movement preserves protection")
		for other in sim.enemies.values():
			other.pos = player.pos + Vector2(400, 0)
		sim._update_breath(player)
		_expect(player.breath.is_empty(), "Leaving range resets the encounter")
		enemy.pos = player.pos + Vector2(32, 0)
		sim.set_player_input(1, Vector2.RIGHT, 0.0, true)
		sim._update_breath(player)
		sim.request_breath(1, player.breath.round)
		_expect(not sim._is_hidden(player) and enemy.path_target == player.pos, "A missed check reveals the player")


func _test_room_codes() -> void:
	var code := RoomCode.encode("203.114.87.29", 7777)
	var decoded := RoomCode.decode(code)
	_expect(not code.is_empty(), "Room code should encode")
	_expect(bool(decoded.get("ok", false)), "Room code should decode")
	_expect(str(decoded.get("ip", "")) == "203.114.87.29", "Room code should preserve IPv4")
	_expect(int(decoded.get("port", 0)) == 7777, "Room code should preserve UDP port")


func _test_player_scaling() -> void:
	var expected := {1: 3, 2: 3, 3: 3, 4: 3}
	for player_count in expected.keys():
		var simulation := GameSimulation.new()
		var player_data: Array = []
		for index in range(player_count):
			player_data.append({"id": index + 1, "name": "P%d" % index})
		simulation.start_game(player_data, 1000 + player_count, 1)
		_expect(
			simulation.enemies.size() == expected[player_count],
			"Player count %d should start with %d enemies" % [player_count, expected[player_count]]
		)


func _test_combat_and_rescue() -> void:
	var simulation := GameSimulation.new()
	simulation.start_game([
		{"id": 1, "name": "A"},
		{"id": 2, "name": "B"},
	], 88421, 1)
	_disable_enemy_threat(simulation)
	simulation.nodes.clear()
	simulation.players[2]["pos"] = simulation.players[1]["pos"] + Vector2(30, 0)
	simulation._damage_player(2, 200.0)
	_expect(simulation.players[2]["downed"], "Lethal contact should down a player")
	simulation.request_interact(1)
	_expect(not simulation.players[2]["downed"], "A nearby teammate should be able to rescue")
	simulation._damage_player(1, 200.0)
	simulation._damage_player(2, 200.0)
	_expect(simulation.phase == "failed", "All players down should fail immediately")

	var gun_simulation := GameSimulation.new()
	gun_simulation.start_game([{"id": 1, "name": "G"}], 4458, 1)
	var gun_player: Dictionary = gun_simulation.players[1]
	gun_player["pos"] = gun_simulation._room_rect(Vector2i.ZERO).get_center()
	gun_player["facing"] = 0.0
	var target_enemy: Dictionary = gun_simulation.enemies.values()[0]
	target_enemy["pos"] = gun_player["pos"] + Vector2(180, 0)
	gun_simulation.request_shoot(1)
	gun_player["shot_ready_at"] = 0.0
	gun_simulation.request_shoot(1)
	_expect(not target_enemy["alive"], "Two pistol hits should kill a basic enemy")
	_expect(gun_player["ammo"] == GameConfig.GUN_MAGAZINE - 2, "Shooting should consume limited ammunition")


func _test_voice_downsampling() -> void:
	var voice := VoiceChat.new()
	var frames := PackedVector2Array()
	frames.resize(4410)
	for index in range(frames.size()):
		var sample := sin(TAU * 440.0 * float(index) / 44100.0) * 0.2
		frames[index] = Vector2(sample, sample)
	voice._append_frames(frames)
	_expect(voice.pending_voice_bytes.size() >= 2000, "Voice capture should downsample into PCM packets")
	voice.free()


func _test_sonar_reflection_and_zoom() -> void:
	var view := EchoWorldView.new()
	view.walls = [
		PackedVector2Array([Vector2(-100, -100), Vector2(-100, 100)]),
		PackedVector2Array([Vector2(100, -100), Vector2(100, 100)]),
		PackedVector2Array([Vector2(-100, -100), Vector2(100, -100)]),
		PackedVector2Array([Vector2(-100, 100), Vector2(100, 100)]),
	]
	var ray := view._trace_sonar_ray(Vector2.ZERO, Vector2.RIGHT)
	var hits: Array = ray["hits"]
	var segments: Array = ray["segments"]
	_expect(hits.size() >= 2, "A sonar ray should reflect from walls more than once")
	_expect(segments.size() >= 3, "A reflected sonar ray should contain multiple travel segments")
	view.zoom_target = 1.0
	view.adjust_zoom(1)
	_expect(view.zoom_target > 1.0, "Mouse wheel zoom should increase the camera scale")
	view.adjust_zoom(-20)
	_expect(view.zoom_target >= 0.55, "Camera zoom should clamp at its minimum")
	view.free()


func _test_ambient_visibility_clip() -> void:
	var view := EchoWorldView.new()
	view.local_peer_id = 1
	view.snapshot = {
		"players": [{"id": 1, "pos": Vector2.ZERO}],
	}
	var near_alpha := view._ambient_alpha_at(Vector2(28, 0))
	var faint_alpha := view._ambient_alpha_at(Vector2(68, 0))
	_expect(near_alpha > 0.85 and faint_alpha > 0.0 and faint_alpha < 0.25, "Nearby outlines should fade with distance")
	_expect(view._ambient_alpha_at(Vector2(90, 0)) == 0.0, "Distant objects require sonar")
	view.walls = [PackedVector2Array([Vector2(32, -16), Vector2(32, 16)])]
	_expect(view._ambient_alpha_at(Vector2(32, 0)) > 0.0, "The facing wall must remain visible")
	_expect(view._ambient_alpha_at(Vector2(48, 0)) == 0.0, "Walls must hide nearby objects")
	view.walls.clear()
	var near_wall_start := Vector2(-1000, 50)
	var near_wall_end := Vector2(1000, 50)
	var span := view._ambient_visible_line_span(near_wall_start, near_wall_end)
	_expect(not span.is_empty(), "A nearby long wall should expose only its ambient segment")
	if not span.is_empty():
		var direction: Vector2 = span["direction"]
		var visible_start: Vector2 = near_wall_start + direction * float(span["start"])
		var visible_end: Vector2 = near_wall_start + direction * float(span["end"])
		_expect(
			visible_start.distance_to(Vector2.ZERO) <= GameConfig.AMBIENT_REVEAL_RADIUS + 0.1,
			"Ambient wall clipping must not expose geometry before the fixed reveal radius"
		)
		_expect(
			visible_end.distance_to(Vector2.ZERO) <= GameConfig.AMBIENT_REVEAL_RADIUS + 0.1,
			"Ambient wall clipping must not expose geometry beyond the fixed reveal radius"
		)
		_expect(
			visible_start.distance_to(visible_end) <= GameConfig.AMBIENT_REVEAL_RADIUS * 2.0,
			"An entire long wall must not be displayed when only its nearest part is in range"
		)
	var far_span := view._ambient_visible_line_span(Vector2(-1000, 500), Vector2(1000, 500))
	_expect(far_span.is_empty(), "Walls outside the fixed ambient radius must remain hidden")
	view.free()


func _test_sonar_reveal_expiry() -> void:
	var view := EchoWorldView.new()
	view.walls = [
		PackedVector2Array([Vector2(-100, -100), Vector2(-100, 100)]),
		PackedVector2Array([Vector2(100, -100), Vector2(100, 100)]),
		PackedVector2Array([Vector2(-100, -100), Vector2(100, -100)]),
		PackedVector2Array([Vector2(-100, 100), Vector2(100, 100)]),
	]
	view.local_clock = 10.0
	view.wall_seen_until = {0: 9.9}
	view.enemy_seen_until = {2: 9.9}
	view.node_seen_until = {3: 9.9}
	view.decoy_seen_until = {4: 10.1}
	view.mine_seen_until = {5: 10.1}
	view._update_reveals()
	_expect(view.wall_seen_until.is_empty(), "Expired wall images must disappear with no active pulse")
	_expect(view.enemy_seen_until.is_empty(), "Expired enemy images must disappear with no active pulse")
	_expect(view.node_seen_until.is_empty(), "Expired node images must disappear with no active pulse")
	_expect(view.decoy_seen_until.has(4), "Unexpired images must remain until their timer ends")
	_expect(view.mine_seen_until.has(5), "Each revealed object must expire independently")

	var ray := view._trace_sonar_ray(Vector2.ZERO, Vector2.RIGHT)
	var pulse := {
		"origin": Vector2.ZERO,
		"direction": Vector2.RIGHT,
		"age": 0.1,
		"speed": 1000.0,
		"max_travel": 1000.0,
		"duration": 4.0,
		"half_angle": 0.5,
		"color": Color.WHITE,
		"rays": [ray],
		"revealed_walls": {},
		"revealed_enemies": {},
		"revealed_nodes": {},
		"revealed_decoys": {},
		"revealed_mines": {},
		"revealed_extraction": false,
	}
	view.snapshot = {
		"phase": "playing",
		"enemies": [{"id": 2, "pos": Vector2(50, 0), "alive": true}],
		"nodes": [],
		"decoys": [],
		"mines": [],
	}
	view.sonar_pulses = [pulse]
	view.local_clock = 0.1
	view._update_reveals()
	var first_expiry := float(view.enemy_seen_until[2])
	view.local_clock = 1.1
	pulse["age"] = 1.1
	view._update_reveals()
	var second_expiry := float(view.enemy_seen_until[2])
	_expect(
		is_equal_approx(first_expiry, second_expiry),
		"One sonar pulse must not keep refreshing the same enemy's two-second timer"
	)
	view.free()


func _test_enemy_hears_sonar() -> void:
	var simulation := GameSimulation.new()
	simulation.start_game([{"id": 1, "name": "Listener"}], 99821, 1)
	for enemy_value in simulation.enemies.values():
		var enemy: Dictionary = enemy_value
		enemy["alive"] = false
		enemy["respawn_in"] = 9999.0
	var target_enemy: Dictionary = simulation.enemies.values()[0]
	target_enemy["alive"] = true
	target_enemy["respawn_in"] = 0.0
	target_enemy["pos"] = simulation.players[1]["pos"] + Vector2(320, 0)
	simulation.request_sonar(1, Vector2.RIGHT)
	for _step in range(4):
		simulation.tick(0.08)
	_expect(
		target_enemy["path_target"] == simulation.players[1]["pos"],
		"An enemy directly touched by the sonar wave should investigate the source"
	)
	target_enemy.pos = simulation.players[1].pos + Vector2(220, 0)
	simulation.tick(0.02)
	_expect(simulation._is_hidden(simulation.players[1]), "Approaching enemies trigger breathing at rest")
	_expect(target_enemy.noise_source == -1, "Breathing clears sonar tracking")


func _test_door_and_table_interactions() -> void:
	var table_simulation := GameSimulation.new()
	table_simulation.start_game([{"id": 1, "name": "Interactor"}], 55211, 1)
	table_simulation.nodes.clear()
	_disable_enemy_threat(table_simulation)
	var table: Dictionary = table_simulation.obstacles[0]
	var table_size: Vector2 = table["size"]
	table_simulation.players[1]["pos"] = table["center"] + Vector2(0, table_size.y * 0.5 + 20.0)
	table_simulation.request_interact(1)
	_expect(not table_simulation.furniture_states.is_empty(), "A table should be flippable with E")
	_expect(
		table_simulation.interaction_events.any(func(event: Dictionary) -> bool: return event["type"] == "table"),
		"Flipping a table should emit an interaction sound event"
	)

	var door_simulation := GameSimulation.new()
	door_simulation.start_game([{"id": 1, "name": "DoorUser"}], 71229, 1)
	_disable_enemy_threat(door_simulation)
	door_simulation.nodes.clear()
	door_simulation._add_room(Vector2i(1, 0), 6)
	var first_door: Dictionary = door_simulation.doors[0]
	door_simulation.players[1]["pos"] = first_door["pos"] + first_door["inward"] * 55.0
	door_simulation.request_interact(1)
	_expect(not bool(door_simulation.doors[0]["open"]), "A door should close with E")
	_expect(
		door_simulation.interaction_events.any(func(event: Dictionary) -> bool: return event["type"] == "door"),
		"Opening or closing a door should emit an interaction sound event"
	)
	door_simulation.request_interact(1)
	_expect(bool(door_simulation.doors[0]["open"]), "A closed door should open with E")


func _test_corridors() -> void:
	for direction in [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]:
		var sim := GameSimulation.new()
		sim.start_game([{"id": 1, "name": "Walker"}], 71229, 1)
		_disable_enemy_threat(sim)
		sim._add_room(direction, 0)
		_expect(sim.corridors.size() == 1, "Each shared border needs exactly one corridor")
		var door: Dictionary = sim.doors[0]
		var entrance: Vector2 = door["pos"]
		var inward := sim.corridors[0].get_center().direction_to(entrance)
		var start := entrance + inward * 56.0
		var end := entrance - inward * (GameConfig.CORRIDOR_LENGTH + 56.0)
		var middle := start.lerp(end, 0.5)
		_expect(sim._point_inside_any_room(middle), "Corridor floor must be playable")
		for side in [-1.0, 1.0]:
			var edge := middle + inward.orthogonal() * GameConfig.DOOR_WIDTH * 0.5 * float(side)
			_expect(not sim._is_point_clear_of_walls(edge, 1.0), "Both corridor sides need walls")
		_expect(not sim._find_nav_path(start, end).is_empty(), "Open corridor must connect rooms")
		sim._toggle_door(door, start)
		_expect(sim._find_nav_path(start, end).is_empty(), "Closed doors must seal corridors")


func _test_full_campaign() -> void:
	var simulation := GameSimulation.new()
	var player_data := [
		{"id": 1, "name": "A"},
		{"id": 2, "name": "B"},
		{"id": 3, "name": "C"},
		{"id": 4, "name": "D"},
	]
	simulation.start_game(player_data, 771337, 1)
	_expect(simulation.players.size() == 4, "Four players should spawn")
	_expect(simulation.enemies.size() == 3, "Four-player game should start with three enemies")
	_expect(simulation.nodes.size() == 3, "Each level should contain three echo nodes")
	_expect(simulation.rooms.size() == 1, "Campaign should start with one room")
	_expect(not simulation.obstacles.is_empty(), "Rooms should contain collidable floor-plan obstacles")
	_expect(
		simulation.wall_segments.size() == simulation.wall_group_ids.size(),
		"Every collision segment should keep its architectural group id"
	)
	var initial_furniture: Array = simulation.rooms[Vector2i.ZERO]["furniture"].duplicate(true)

	while simulation.phase != "extraction" and simulation.level <= GameConfig.MAX_LEVEL:
		_disable_enemy_threat(simulation)
		var interactive_id: int = simulation.players.keys()[0]
		var node_ids := simulation.nodes.keys()
		if simulation.level % 3 == 0:
			simulation._activate_node(node_ids[1], interactive_id)
			_expect(not simulation.nodes[node_ids[1]].active, "Relay must reject B before A")
		simulation.set_player_input(interactive_id, Vector2.ZERO, 0.0, false, true)
		var route: PackedVector2Array = simulation.snapshot().players[0].route
		_expect(not route.is_empty() and route.size() <= 16, "Guide must show a short playable route")
		for node_id_value in node_ids:
			var path_probe: Dictionary = simulation.nodes[node_id_value]
			var path := simulation._find_nav_path(
				simulation.players[interactive_id]["pos"],
				path_probe["pos"]
			)
			_expect(not path.is_empty(), "Every generated objective node should remain navigable")
		for node_id_value in node_ids:
			var node: Dictionary = simulation.nodes[node_id_value]
			simulation.players[interactive_id]["pos"] = node["pos"]
			simulation.request_interact(interactive_id)
		simulation.tick(0.01)
		if simulation.level >= GameConfig.MAX_LEVEL:
			_expect(simulation.phase == "extraction", "Finishing level ten should begin extraction")
			break
		_expect(simulation.phase == "intermission", "Activating all nodes should enter intermission")
		if simulation.phase != "intermission":
			break

		var expected_candidates := GameConfig.candidate_count_for_players(4)
		_expect(
			simulation.map_candidates.size() == expected_candidates,
			"Four-player map vote should offer three tiles"
		)
		for player_id in simulation.players.keys():
			simulation.cast_map_vote(player_id, 0)
		for player_id in simulation.players.keys():
			var offers: Array = simulation.players[player_id]["upgrade_offers"]
			_expect(not offers.is_empty(), "Every player should receive upgrade offers")
			simulation.choose_upgrade(player_id, str(offers[0]))
		if simulation.level < GameConfig.MAX_LEVEL:
			_expect(simulation.phase == "playing", "Choosing all upgrades should start the next level")
			_expect(not simulation.doors.is_empty(), "Connected rooms should contain visible doorway geometry")
			_expect(
				simulation.rooms[Vector2i.ZERO]["furniture"] == initial_furniture,
				"Expanding the map must not rearrange furniture in existing rooms"
			)

	_expect(simulation.level == GameConfig.MAX_LEVEL, "Campaign should reach level ten")
	_expect(simulation.phase == "extraction", "Finishing level ten should begin extraction")
	_expect(simulation.rooms.size() == GameConfig.MAX_LEVEL, "Each level after the first should add one room")
	_expect(
		simulation.enemies.size() == GameConfig.enemy_count_for_level(4, GameConfig.MAX_LEVEL),
		"Enemy count should grow every two rooms"
	)

	_disable_enemy_threat(simulation)
	for player_value in simulation.players.values():
		var player: Dictionary = player_value
		player["waiting"] = false
		player["downed"] = false
		player["health"] = 100.0
		player["pos"] = simulation.extraction_position
	simulation.tick(0.05)
	_expect(simulation.phase == "victory", "All living players at extraction should win")


func _disable_enemy_threat(simulation: GameSimulation) -> void:
	for enemy_value in simulation.enemies.values():
		var enemy: Dictionary = enemy_value
		enemy["alive"] = false
		enemy["respawn_in"] = 9999.0

