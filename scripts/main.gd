extends Control

const HOST_PORT := 7777
const MAX_PLAYERS := 4
const SNAPSHOT_INTERVAL := 1.0 / 12.0
const INPUT_INTERVAL := 1.0 / 30.0
const SNAPSHOT_CHUNK_SIZE := 900

var menu_backdrop: MenuBackdrop
var world_view: EchoWorldView
var voice_chat: VoiceChat
var ui_layer: CanvasLayer
var ui_root: Control
var modal_root: Control
var theme_font: Font

var current_screen := "menu"
var is_host := false
var solo_mode := false
var solo_paused := false
var difficulty_index := 0
var in_game := false
var local_player_id := 0
var local_player_name := ""
var lobby_players: Dictionary = {}
var current_room_code := ""
var lan_room_code := ""
var has_public_room_code := false
var current_connect_ip := ""
var current_connect_port := HOST_PORT
var game_sim: GameSimulation
var current_snapshot: Dictionary = {}
var snapshot_send_accumulator := 0.0
var input_send_accumulator := 0.0
var last_sent_map_revision := -1
var last_received_map_revision := -1
var outbound_snapshot_sequence := 0
var inbound_snapshot_sequence := -1
var inbound_snapshot_chunks: Array[PackedByteArray] = []
var inbound_snapshot_received := 0

var hud_level_label: Label
var hud_objective_label: Label
var hud_room_label: Label
var hud_mic_label: Label
var hud_health_label: Label
var hud_ammo_label: Label
var hud_abilities_label: Label
var hud_prompt_label: Label
var hud_controls_label: Label

var overlays: Control
var intermission_key := ""
var map_choice_buttons: Array[Button] = []
var upgrade_choice_buttons: Array[Button] = []
var intermission_timer_label: Label
var end_overlay_key := ""

var sound_players: Dictionary = {}
var previous_node_states: Dictionary = {}
var previous_interaction_ids: Dictionary = {}
var previous_shot_count := 0
var previous_local_health := 100.0
var previous_phase := ""
var voice_smoke_sent := false
var debug_last_snapshot_level := -1


func _ready() -> void:
	set_process(true)
	local_player_name = _make_player_name()
	_setup_input_map()
	_setup_theme()

	menu_backdrop = MenuBackdrop.new()
	menu_backdrop.z_index = -10
	add_child(menu_backdrop)

	world_view = EchoWorldView.new()
	world_view.z_index = 0
	add_child(world_view)
	world_view.set_active(false)

	voice_chat = VoiceChat.new()
	add_child(voice_chat)
	voice_chat.microphone_changed.connect(_on_microphone_changed)

	ui_layer = CanvasLayer.new()
	ui_layer.layer = 10
	add_child(ui_layer)
	ui_root = Control.new()
	ui_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	ui_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui_layer.add_child(ui_root)
	ui_root.theme = theme
	modal_root = Control.new()
	modal_root.z_index = 5
	modal_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	modal_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	modal_root.theme = theme
	ui_root.add_child(modal_root)

	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)

	_setup_audio()
	_show_main_menu()
	var arguments := OS.get_cmdline_user_args()
	if arguments.has("--host-smoke"):
		call_deferred("_debug_start_host")
	elif arguments.has("--client-smoke"):
		call_deferred("_debug_join_local")
	elif arguments.has("--solo-smoke"):
		call_deferred("_create_host", true)


func _unhandled_input(event: InputEvent) -> void:
	if solo_mode and in_game and current_snapshot.get("phase") in ["playing", "extraction"]:
		if event.is_action_pressed("ui_cancel"):
			_toggle_pause()
			get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	if not in_game or solo_paused:
		return

	if is_host and game_sim != null:
		game_sim.tick(delta)
		snapshot_send_accumulator += delta
		if snapshot_send_accumulator >= SNAPSHOT_INTERVAL:
			snapshot_send_accumulator = 0.0
			var new_snapshot := game_sim.snapshot()
			_sync_map_to_clients()
			_apply_snapshot(new_snapshot)
			if not multiplayer.get_peers().is_empty():
				_send_snapshot_chunks(new_snapshot)

	if current_snapshot.is_empty():
		return

	_send_local_input(delta)
	_handle_game_input()
	_send_voice_smoke_packet()
	_update_hud()


func _setup_input_map() -> void:
	_bind_key("move_up", KEY_W)
	_bind_key("move_down", KEY_S)
	_bind_key("move_left", KEY_A)
	_bind_key("move_right", KEY_D)
	_bind_key("sprint", KEY_SHIFT)
	_bind_key("sonar", KEY_SPACE)
	_bind_key("breath", KEY_F)
	_bind_key("guide", KEY_Q)
	_bind_key("reload", KEY_R)
	_bind_key("interact", KEY_E)
	_bind_key("mic_toggle", KEY_V)
	_bind_key("ability_1", KEY_1)
	_bind_key("ability_2", KEY_2)
	_bind_key("ability_3", KEY_3)
	_bind_key("ability_4", KEY_4)
	_bind_mouse_button("zoom_out", MOUSE_BUTTON_WHEEL_DOWN)
	_bind_mouse_button("zoom_in", MOUSE_BUTTON_WHEEL_UP)
	if not InputMap.has_action("fire"):
		InputMap.add_action("fire")
	var mouse_event := InputEventMouseButton.new()
	mouse_event.button_index = MOUSE_BUTTON_LEFT
	InputMap.action_add_event("fire", mouse_event)


func _bind_key(action: String, keycode: Key) -> void:
	if not InputMap.has_action(action):
		InputMap.add_action(action)
	var key_event := InputEventKey.new()
	key_event.physical_keycode = keycode
	InputMap.action_add_event(action, key_event)


func _bind_mouse_button(action: String, button_index: MouseButton) -> void:
	if not InputMap.has_action(action):
		InputMap.add_action(action)
	var mouse_event := InputEventMouseButton.new()
	mouse_event.button_index = button_index
	InputMap.action_add_event(action, mouse_event)


func _setup_theme() -> void:
	var system_font := SystemFont.new()
	system_font.font_names = PackedStringArray([
		"PingFang SC",
		"Microsoft YaHei",
		"Noto Sans CJK SC",
		"Arial Unicode MS",
		"Arial",
	])
	system_font.antialiasing = TextServer.FONT_ANTIALIASING_GRAY
	theme_font = system_font

	var app_theme := Theme.new()
	app_theme.default_font = system_font
	app_theme.default_font_size = 17

	var button_normal := _style(Color(0.025, 0.035, 0.048, 0.94), Color(0.26, 0.38, 0.47, 0.74), 1, 7)
	var button_hover := _style(Color(0.045, 0.075, 0.095, 0.98), Color(0.52, 0.78, 0.9, 0.92), 1, 7)
	var button_pressed := _style(Color(0.08, 0.16, 0.2, 1.0), Color(0.68, 0.9, 1.0, 1.0), 1, 7)
	var button_disabled := _style(Color(0.018, 0.022, 0.03, 0.82), Color(0.16, 0.2, 0.24, 0.6), 1, 7)
	var panel_style := _style(Color(0.018, 0.025, 0.036, 0.94), Color(0.18, 0.27, 0.34, 0.75), 1, 12)
	var line_edit_style := _style(Color(0.012, 0.018, 0.025, 1.0), Color(0.3, 0.45, 0.52, 0.8), 1, 6)

	app_theme.set_stylebox("normal", "Button", button_normal)
	app_theme.set_stylebox("hover", "Button", button_hover)
	app_theme.set_stylebox("pressed", "Button", button_pressed)
	app_theme.set_stylebox("disabled", "Button", button_disabled)
	app_theme.set_stylebox("focus", "Button", button_hover)
	app_theme.set_color("font_color", "Button", Color("#d7e5ec"))
	app_theme.set_color("font_hover_color", "Button", Color.WHITE)
	app_theme.set_color("font_pressed_color", "Button", Color.WHITE)
	app_theme.set_color("font_disabled_color", "Button", Color(0.42, 0.47, 0.51, 0.8))
	app_theme.set_constant("outline_size", "Button", 0)
	app_theme.set_stylebox("panel", "PanelContainer", panel_style)
	app_theme.set_stylebox("normal", "LineEdit", line_edit_style)
	app_theme.set_stylebox("focus", "LineEdit", button_hover)
	app_theme.set_color("font_color", "LineEdit", Color("#e8f4f8"))
	app_theme.set_color("font_placeholder_color", "LineEdit", Color(0.43, 0.51, 0.56, 0.8))
	app_theme.set_color("font_color", "Label", Color("#cddce4"))
	theme = app_theme


func _style(
	background: Color,
	border: Color,
	border_width: int,
	radius: int
) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = background
	style.border_color = border
	style.border_width_left = border_width
	style.border_width_top = border_width
	style.border_width_right = border_width
	style.border_width_bottom = border_width
	style.corner_radius_top_left = radius
	style.corner_radius_top_right = radius
	style.corner_radius_bottom_left = radius
	style.corner_radius_bottom_right = radius
	style.content_margin_left = 14.0
	style.content_margin_top = 11.0
	style.content_margin_right = 14.0
	style.content_margin_bottom = 11.0
	return style


func _setup_audio() -> void:
	sound_players["rain"] = _make_audio_player(AudioSynth.downpour(), -16.0)
	sound_players["alarm"] = _make_audio_player(AudioSynth.alarm(), -5.0)
	sound_players["gasp"] = _make_audio_player(AudioSynth.gasp(), -3.0)
	sound_players["walk"] = _make_audio_player(AudioSynth.footstep(false), -13.0)
	sound_players["run"] = _make_audio_player(AudioSynth.footstep(true), -5.0)
	sound_players["sonar"] = _make_audio_player(AudioSynth.sonar_ping(), -4.0)
	sound_players["shot"] = _make_audio_player(AudioSynth.gunshot(), -3.0)
	sound_players["node"] = _make_audio_player(AudioSynth.node_activation(), -2.0)
	sound_players["hurt"] = _make_audio_player(AudioSynth.hurt(), -1.0)
	sound_players["rescue"] = _make_audio_player(AudioSynth.rescue(), -2.0)
	sound_players["door_open"] = _make_audio_player(AudioSynth.door_open(), -2.0)
	sound_players["door_close"] = _make_audio_player(AudioSynth.door_close(), -1.0)
	sound_players["table_restore"] = _make_audio_player(AudioSynth.table_restore(), -4.0)
	sound_players["table_flip"] = _make_audio_player(AudioSynth.table_flip(), -1.0)
	sound_players["click"] = _make_audio_player(AudioSynth.ui_click(), -7.0)
	sound_players["victory"] = _make_audio_player(AudioSynth.victory(), -3.0)


func _make_audio_player(stream: AudioStream, volume_db: float) -> AudioStreamPlayer:
	var player := AudioStreamPlayer.new()
	player.stream = stream
	player.volume_db = volume_db
	add_child(player)
	return player


func _play_sound(sound_name: String) -> void:
	var player: AudioStreamPlayer = sound_players.get(sound_name)
	if player == null:
		return
	player.stop()
	player.play()


func _show_main_menu(message: String = "") -> void:
	_reset_session()
	current_screen = "menu"
	menu_backdrop.visible = true
	world_view.set_active(false)

	var body := _screen_shell(470.0)
	var title := _label("Echo Expansion", 42, Color("#eef9ff"))
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_constant_override("outline_size", 8)
	title.add_theme_color_override("font_outline_color", Color(0.1, 0.3, 0.4, 0.28))
	body.add_child(title)

	var subtitle := _label("Find your way through the dark by listening to echoes.", 15, Color(0.58, 0.72, 0.79, 0.86))
	subtitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body.add_child(subtitle)
	body.add_child(_spacer(18))

	var difficulty_label := _label("Difficulty   /   Solo & Host", 15, Color("#92e9ff"))
	difficulty_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body.add_child(difficulty_label)
	var choices := HBoxContainer.new()
	body.add_child(choices)
	var details := _label("", 14)
	details.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body.add_child(details)
	var group := ButtonGroup.new()
	for index in range(GameConfig.DIFFICULTIES.size()):
		var preset: Dictionary = GameConfig.DIFFICULTIES[index]
		var choice := _button(preset.name, func() -> void:
			difficulty_index = index
			details.text = _difficulty_details(preset)
		)
		choice.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		choice.toggle_mode = true
		choice.button_group = group
		choice.add_theme_color_override("font_pressed_color", Color("#66e0ff"))
		choice.button_pressed = index == difficulty_index
		choices.add_child(choice)
	details.text = _difficulty_details(GameConfig.DIFFICULTIES[difficulty_index])
	body.add_child(_button("Solo", _on_solo_pressed))
	body.add_child(_button("Host Game", _on_host_pressed))
	body.add_child(_button("Join with Code", _show_join_screen))

	var steam_button := _button("Steam Lobby  /  App ID Required", Callable(), true)
	steam_button.disabled = true
	steam_button.tooltip_text = SteamBridge.status_text()
	body.add_child(steam_button)
	body.add_child(_spacer(8))
	body.add_child(_button("Quit", func() -> void: get_tree().quit()))

	if not message.is_empty():
		var status := _label(message, 14, Color("#ff8b9d"))
		status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		body.add_child(status)

	var footer := _label(
		"For internet play, forward UDP port %d to the host." % HOST_PORT,
		12,
		Color(0.42, 0.5, 0.55, 0.74)
	)
	footer.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	footer.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.add_child(footer)


func _difficulty_details(preset: Dictionary) -> String:
	return "%s   •   %d HP   •   Noise %d%%   •   Breath checks %d" % [
		preset.name, preset.hp, roundi(preset.noise * 100.0), preset.checks
	]


func _show_join_screen(message: String = "") -> void:
	if current_screen != "join":
		_reset_session()
	current_screen = "join"
	menu_backdrop.visible = true
	world_view.set_active(false)

	var body := _screen_shell(520.0)
	var title := _label("Join a Team", 30, Color("#eef9ff"))
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body.add_child(title)
	var hint := _label("Enter the host's room code, e.g. AB3CD-EF4GH.", 14, Color(0.58, 0.7, 0.77, 0.85))
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body.add_child(hint)
	body.add_child(_spacer(8))

	var code_input := LineEdit.new()
	code_input.placeholder_text = "XXXXX-XXXXX"
	code_input.alignment = HORIZONTAL_ALIGNMENT_CENTER
	code_input.max_length = 11
	code_input.custom_minimum_size = Vector2(0, 48)
	body.add_child(code_input)
	code_input.text_submitted.connect(func(_text: String) -> void: _join_from_code(code_input.text))

	if not message.is_empty():
		var error_label := _label(message, 14, Color("#ff8b9d"))
		error_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		error_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		body.add_child(error_label)

	body.add_child(_button("Connect", func() -> void: _join_from_code(code_input.text)))
	body.add_child(_button("Back", _show_main_menu))
	code_input.call_deferred("grab_focus")


func _show_connecting_screen(ip_address: String, port: int) -> void:
	current_screen = "connecting"
	menu_backdrop.visible = true
	world_view.set_active(false)
	_clear_ui()
	var body := _screen_shell(500.0)
	var title := _label("Connecting", 30, Color("#eef9ff"))
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body.add_child(title)
	var details := _label(
		"Host %s:%d\nIf the connection fails, check the host's UDP port." % [ip_address, port],
		14,
		Color(0.62, 0.73, 0.79, 0.9)
	)
	details.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	details.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.add_child(details)
	body.add_child(_button("Cancel", _show_main_menu))


func _show_lobby(message: String = "") -> void:
	if current_screen != "lobby":
		current_screen = "lobby"
	menu_backdrop.visible = true
	world_view.set_active(false)
	_clear_ui()

	var body := _screen_shell(720.0)
	var title_text := "Lobby  /  Host" if is_host else "Lobby"
	var title := _label(title_text, 30, Color("#eef9ff"))
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body.add_child(title)

	if is_host:
		var code_box := VBoxContainer.new()
		code_box.add_theme_constant_override("separation", 6)
		var code_title_text := "Public Code" if has_public_room_code else "LAN Code"
		var public_title := _label(code_title_text, 12, Color(0.52, 0.64, 0.71, 0.9))
		code_box.add_child(public_title)
		var code_text := current_room_code
		if code_text.is_empty():
			code_text = "Looking up public IP…"
		var public_code := _label(code_text, 25, Color.WHITE)
		public_code.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		code_box.add_child(public_code)
		var copy_button_text := "Copy Public Code" if has_public_room_code else "Copy LAN Code"
		var copy_public := _button(copy_button_text, func() -> void:
			if not current_room_code.is_empty():
				DisplayServer.clipboard_set(current_room_code)
		)
		if current_room_code.is_empty():
			copy_public.disabled = true
		code_box.add_child(copy_public)
		if has_public_room_code and not lan_room_code.is_empty():
			var lan_label := _label("LAN code  %s" % lan_room_code, 13, Color(0.55, 0.67, 0.73, 0.85))
			lan_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			code_box.add_child(lan_label)
		var port_label := _label("Forward UDP port %d to this device for internet play." % HOST_PORT, 12, Color(0.45, 0.55, 0.6, 0.8))
		port_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		port_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		code_box.add_child(port_label)
		body.add_child(code_box)
	else:
		var code_label := _label("Room  %s" % current_room_code, 17, Color(0.72, 0.88, 0.95))
		code_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		body.add_child(code_label)

	body.add_child(_divider())
	var list_title := _label("Team  %d / %d" % [lobby_players.size(), MAX_PLAYERS], 15, Color(0.62, 0.74, 0.8))
	body.add_child(list_title)
	var sorted_ids := lobby_players.keys()
	sorted_ids.sort()
	for peer_id_value in sorted_ids:
		var peer_id := int(peer_id_value)
		var marker := "◆" if peer_id == 1 else "◇"
		var suffix := "  /  Host" if peer_id == 1 else ""
		body.add_child(_label("%s  %s%s" % [marker, lobby_players[peer_id], suffix], 16, Color("#cfdee5")))

	var steam_label := _label("Steam invites require Steamworks integration.", 12, Color(0.42, 0.52, 0.57, 0.75))
	steam_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	steam_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body.add_child(steam_label)

	if not message.is_empty():
		var status := _label(message, 13, Color("#ffcf6a"))
		status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		body.add_child(status)

	if is_host:
		body.add_child(_button("Start Game", _start_server_game))
		body.add_child(_button("Close Room", _show_main_menu))
	else:
		var waiting := _label("Waiting for the host…", 15, Color(0.65, 0.8, 0.86))
		waiting.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		body.add_child(waiting)
		body.add_child(_button("Leave Room", _show_main_menu))


func _screen_shell(minimum_width: float) -> VBoxContainer:
	_clear_ui()
	menu_backdrop.visible = true
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	ui_root.add_child(center)
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(minimum_width, 0)
	center.add_child(panel)
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 24)
	margin.add_theme_constant_override("margin_right", 24)
	margin.add_theme_constant_override("margin_top", 24)
	margin.add_theme_constant_override("margin_bottom", 24)
	panel.add_child(margin)
	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", 10)
	margin.add_child(body)
	return body


func _clear_ui() -> void:
	for child in ui_root.get_children():
		if child == modal_root:
			continue
		child.queue_free()
	_clear_modal()


func _clear_modal() -> void:
	for child in modal_root.get_children():
		child.queue_free()
	intermission_key = ""
	end_overlay_key = ""
	map_choice_buttons.clear()
	upgrade_choice_buttons.clear()
	intermission_timer_label = null


func _label(text: String, font_size: int = 17, color: Color = Color("#cddce4")) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	return label


func _button(text: String, callback: Callable, disabled: bool = false) -> Button:
	var button := Button.new()
	button.text = text
	button.disabled = disabled
	button.custom_minimum_size = Vector2(0, 44)
	button.focus_mode = Control.FOCUS_ALL
	if callback.is_valid():
		button.pressed.connect(func() -> void:
			_play_sound("click")
			callback.call()
		)
	return button


func _spacer(height: float) -> Control:
	var spacer := Control.new()
	spacer.custom_minimum_size = Vector2(0, height)
	return spacer


func _divider() -> HSeparator:
	var divider := HSeparator.new()
	divider.add_theme_constant_override("separation", 12)
	return divider


func _make_player_name() -> String:
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	return "Scout%02d" % rng.randi_range(10, 99)


func _on_solo_pressed() -> void:
	_create_host(true)


func _on_host_pressed() -> void:
	_create_host(false)


func _debug_start_host() -> void:
	_create_host(false)
	if is_host:
		print("NETWORK_SMOKE_HOST_LISTENING")


func _debug_join_local() -> void:
	_join_from_code(RoomCode.encode("127.0.0.1", HOST_PORT))


func _create_host(hosting_solo: bool) -> void:
	_reset_session()
	local_player_name = "Host"
	solo_mode = hosting_solo
	if not hosting_solo:
		var peer := ENetMultiplayerPeer.new()
		var error := peer.create_server(HOST_PORT, MAX_PLAYERS - 1)
		if error != OK:
			_show_main_menu("Could not open UDP port %d. It may be in use." % HOST_PORT)
			return
		multiplayer.multiplayer_peer = peer
		var local_ip := _get_local_ipv4()
		lan_room_code = RoomCode.encode(local_ip, HOST_PORT)
		current_room_code = lan_room_code

	is_host = true
	local_player_id = 1
	lobby_players = {1: local_player_name}
	current_screen = "lobby"

	if hosting_solo:
		_start_server_game()
		if (
			OS.get_cmdline_user_args().has("--intermission-demo")
			or OS.get_cmdline_user_args().has("--advance-demo")
			or OS.get_cmdline_user_args().has("--ambient-demo")
		):
			var timer := get_tree().create_timer(0.7)
			timer.timeout.connect(_debug_complete_solo_objective)
		return

	_show_lobby()
	_request_public_ip()


func _request_public_ip() -> void:
	var request := HTTPRequest.new()
	request.timeout = 6.0
	add_child(request)
	request.request_completed.connect(_on_public_ip_resolved.bind(request))
	var error := request.request("https://api.ipify.org")
	if error != OK:
		request.queue_free()


func _on_public_ip_resolved(
	_result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray,
	request: HTTPRequest
) -> void:
	request.queue_free()
	if not is_host or response_code != 200:
		return
	var public_ip := body.get_string_from_utf8().strip_edges()
	var decoded := RoomCode.decode(RoomCode.encode(public_ip, HOST_PORT))
	if not decoded.get("ok", false):
		return
	var public_code := RoomCode.encode(public_ip, HOST_PORT)
	if public_code.is_empty():
		return
	current_room_code = public_code
	has_public_room_code = true
	if current_screen == "lobby":
		_show_lobby()


func _get_local_ipv4() -> String:
	for address in IP.get_local_addresses():
		if address.contains(":") or address.begins_with("127.") or address.begins_with("169.254."):
			continue
		return address
	return "127.0.0.1"


func _join_from_code(raw_code: String) -> void:
	var decoded := RoomCode.decode(raw_code)
	if not decoded.get("ok", false):
		_show_join_screen(str(decoded.get("error", "Unrecognized room code")))
		return
	_reset_session()
	local_player_name = _make_player_name()
	current_room_code = str(decoded["code"])
	has_public_room_code = false
	current_connect_ip = str(decoded["ip"])
	current_connect_port = int(decoded["port"])
	var peer := ENetMultiplayerPeer.new()
	var error := peer.create_client(current_connect_ip, current_connect_port)
	if OS.get_cmdline_user_args().has("--client-smoke"):
		print("NETWORK_SMOKE_CLIENT_CREATE error=", error, " target=", current_connect_ip, ":", current_connect_port)
	if error != OK:
		_show_main_menu("Could not connect (error %d)." % error)
		return
	multiplayer.multiplayer_peer = peer
	is_host = false
	_show_connecting_screen(current_connect_ip, current_connect_port)


func _on_connected_to_server() -> void:
	if OS.get_cmdline_user_args().has("--client-smoke"):
		print("NETWORK_SMOKE_CLIENT_CONNECTED id=", multiplayer.get_unique_id())
	local_player_id = multiplayer.get_unique_id()
	rpc_id(1, "register_player", local_player_name)
	_show_lobby("Syncing team…")


func _on_connection_failed() -> void:
	if OS.get_cmdline_user_args().has("--client-smoke"):
		print("NETWORK_SMOKE_CLIENT_FAILED")
	_show_main_menu("Connection failed. Check the code, host and UDP port.")


func _on_server_disconnected() -> void:
	if not in_game and current_screen in ["menu", "join"]:
		return
	_show_main_menu("Disconnected from the host.")


func _on_peer_connected(peer_id: int) -> void:
	if OS.get_cmdline_user_args().has("--host-smoke"):
		print("NETWORK_SMOKE_HOST_PEER_CONNECTED id=", peer_id)
	if is_host and in_game and game_sim != null:
		rpc_id(peer_id, "client_rejected", "Game in progress. Wait for the next round.")


func _on_peer_disconnected(peer_id: int) -> void:
	if lobby_players.has(peer_id):
		lobby_players.erase(peer_id)
	voice_chat.remove_peer(peer_id)
	if is_host and game_sim != null:
		game_sim.remove_player(peer_id)
	if is_host and current_screen == "lobby":
		_broadcast_lobby()


func _broadcast_lobby() -> void:
	if not is_host:
		return
	if not multiplayer.get_peers().is_empty():
		rpc("client_update_lobby", lobby_players)
	if current_screen == "lobby":
		_show_lobby()


@rpc("any_peer", "call_remote", "reliable")
func register_player(player_name: String) -> void:
	if not multiplayer.is_server():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if in_game:
		rpc_id(sender_id, "client_rejected", "Game already in progress.")
		return
	if not lobby_players.has(sender_id) and lobby_players.size() >= MAX_PLAYERS:
		rpc_id(sender_id, "client_rejected", "Room full.")
		return
	var cleaned := player_name.strip_edges()
	if cleaned.is_empty():
		cleaned = "Scout"
	cleaned = cleaned.substr(0, mini(cleaned.length(), 16))
	lobby_players[sender_id] = cleaned
	_broadcast_lobby()
	if OS.get_cmdline_user_args().has("--host-smoke") and current_screen == "lobby":
		var start_timer := get_tree().create_timer(0.45)
		start_timer.timeout.connect(func() -> void:
			if is_host and current_screen == "lobby":
				_start_server_game()
		)


@rpc("authority", "call_remote", "reliable")
func client_update_lobby(new_lobby: Dictionary) -> void:
	lobby_players = new_lobby.duplicate(true)
	if current_screen == "game":
		return
	_show_lobby()


@rpc("authority", "call_remote", "reliable")
func client_rejected(reason: String) -> void:
	_show_main_menu(reason)


@rpc("authority", "call_remote", "reliable")
func client_begin_game(player_data: Array) -> void:
	if multiplayer.is_server():
		return
	if OS.get_cmdline_user_args().has("--client-smoke"):
		print("NETWORK_SMOKE_CLIENT_GAME players=", player_data.size())
	local_player_id = multiplayer.get_unique_id()
	lobby_players.clear()
	for entry_value in player_data:
		var entry: Dictionary = entry_value
		lobby_players[int(entry["id"])] = str(entry["name"])
	_enter_game_mode()


func _start_server_game() -> void:
	if not is_host:
		return
	var player_ids := lobby_players.keys()
	player_ids.sort()
	var player_data: Array = []
	for peer_id_value in player_ids:
		player_data.append({
			"id": int(peer_id_value),
			"name": str(lobby_players[peer_id_value]),
		})
	if player_data.is_empty():
		player_data.append({"id": 1, "name": local_player_name})
	var game_seed := randi()
	game_sim = GameSimulation.new()
	game_sim.start_game(player_data, game_seed, 1, difficulty_index)
	if OS.get_cmdline_user_args().has("--host-smoke"):
		print("NETWORK_SMOKE_HOST_START players=", player_data.size())
	if OS.get_cmdline_user_args().has("--advance-smoke"):
		var advance_timer := get_tree().create_timer(1.2)
		advance_timer.timeout.connect(_debug_advance_network_level)
	if not multiplayer.get_peers().is_empty():
		rpc("client_begin_game", player_data)
	_enter_game_mode()
	last_sent_map_revision = -1
	_sync_map_to_clients()
	_apply_snapshot(game_sim.snapshot())


func _enter_game_mode() -> void:
	in_game = true
	current_screen = "game"
	menu_backdrop.visible = false
	world_view.set_active(true)
	world_view.setup(local_player_id, theme_font)
	world_view.clear()
	current_snapshot = {}
	snapshot_send_accumulator = 0.0
	input_send_accumulator = 0.0
	previous_node_states.clear()
	previous_interaction_ids.clear()
	previous_shot_count = 0
	previous_local_health = 0.0
	previous_phase = ""
	intermission_key = ""
	end_overlay_key = ""
	last_received_map_revision = -1
	_build_game_hud()
	if OS.get_cmdline_user_args().has("--zoom-demo"):
		world_view.adjust_zoom(4)


func _build_game_hud() -> void:
	for child in ui_root.get_children():
		if child != modal_root:
			child.queue_free()
	_clear_modal()

	var top_left := PanelContainer.new()
	top_left.set_anchors_preset(Control.PRESET_TOP_LEFT)
	top_left.offset_left = 22.0
	top_left.offset_top = 22.0
	top_left.offset_right = 340.0
	top_left.offset_bottom = 132.0
	ui_root.add_child(top_left)
	var top_left_box := VBoxContainer.new()
	top_left_box.add_theme_constant_override("separation", 4)
	top_left.add_child(top_left_box)
	hud_level_label = _label("Level 1", 23, Color.WHITE)
	hud_objective_label = _label("Nodes 0 / 3", 15, Color("#ffcf6a"))
	hud_controls_label = _label("WASD Move   Shift Run   Mouse Aim   Wheel Zoom", 12, Color(0.48, 0.59, 0.64, 0.85))
	top_left_box.add_child(hud_level_label)
	top_left_box.add_child(hud_objective_label)
	top_left_box.add_child(hud_controls_label)

	var top_right := PanelContainer.new()
	top_right.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	top_right.offset_left = -300.0
	top_right.offset_top = 22.0
	top_right.offset_right = -22.0
	top_right.offset_bottom = 108.0
	ui_root.add_child(top_right)
	var top_right_box := VBoxContainer.new()
	top_right_box.alignment = BoxContainer.ALIGNMENT_BEGIN
	top_right.add_child(top_right_box)
	hud_room_label = _label("Room %s" % current_room_code, 13, Color(0.55, 0.72, 0.8, 0.9))
	hud_room_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	hud_mic_label = _label("V  Mic off", 14, Color("#9fb3bd"))
	hud_mic_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	top_right_box.add_child(hud_room_label)
	top_right_box.add_child(hud_mic_label)

	var bottom_left := PanelContainer.new()
	bottom_left.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	bottom_left.offset_left = 22.0
	bottom_left.offset_top = -132.0
	bottom_left.offset_right = 300.0
	bottom_left.offset_bottom = -22.0
	ui_root.add_child(bottom_left)
	var status_box := VBoxContainer.new()
	bottom_left.add_child(status_box)
	hud_health_label = _label("HP 100", 17, Color("#dceaf0"))
	hud_ammo_label = _label("Ammo 6 / 24", 19, Color.WHITE)
	var action_hint := _label("LMB Fire   R Reload   E Use   Space Sonar", 12, Color(0.48, 0.59, 0.64, 0.86))
	status_box.add_child(hud_health_label)
	status_box.add_child(hud_ammo_label)
	status_box.add_child(action_hint)

	var bottom_right := PanelContainer.new()
	bottom_right.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	bottom_right.offset_left = -380.0
	bottom_right.offset_top = -168.0
	bottom_right.offset_right = -22.0
	bottom_right.offset_bottom = -22.0
	ui_root.add_child(bottom_right)
	hud_abilities_label = _label("Defense modules\nNone unlocked", 13, Color(0.66, 0.78, 0.84))
	hud_abilities_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	bottom_right.add_child(hud_abilities_label)

	hud_prompt_label = _label("", 19, Color.WHITE)
	hud_prompt_label.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	hud_prompt_label.offset_left = -320.0
	hud_prompt_label.offset_top = -104.0
	hud_prompt_label.offset_right = 320.0
	hud_prompt_label.offset_bottom = -70.0
	hud_prompt_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hud_prompt_label.add_theme_constant_override("outline_size", 6)
	hud_prompt_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	ui_root.add_child(hud_prompt_label)


func _apply_snapshot(new_snapshot: Dictionary) -> void:
	_detect_audio_events(current_snapshot, new_snapshot)
	current_snapshot = new_snapshot
	world_view.apply_snapshot(new_snapshot)
	_update_hud()
	_handle_phase_overlays()


func _detect_audio_events(previous: Dictionary, next: Dictionary) -> void:
	var rain: AudioStreamPlayer = sound_players["rain"]
	var raining: bool = next.environment == "Downpour" and next.phase in ["playing", "extraction"]
	if raining != rain.playing:
		rain.playing = raining
	if next.alarm_count > previous.get("alarm_count", next.alarm_count):
		_play_sound("alarm")
	for node_value in next.get("nodes", []):
		var node: Dictionary = node_value
		var node_id := int(node["id"])
		var was_active := bool(previous_node_states.get(node_id, false))
		if node.get("active", false) and not was_active:
			_play_sound("node")
		previous_node_states[node_id] = bool(node.get("active", false))

	var current_interaction_ids: Dictionary = {}
	for event_value in next.get("interaction_events", []):
		var event: Dictionary = event_value
		var event_id := int(event["id"])
		current_interaction_ids[event_id] = true
		if previous_interaction_ids.has(event_id):
			continue
		if event.get("type", "") == "door":
			_play_sound("door_open" if event.get("open", false) else "door_close")
		elif event.get("type", "") == "table":
			_play_sound("table_flip" if event["flipped"] else "table_restore")
	for pulse in next.get("pulse_events", []):
		if pulse.get("walker", -1) != local_player_id:
			continue
		var step_id := int(pulse["id"])
		current_interaction_ids[step_id] = true
		if not previous_interaction_ids.has(step_id):
			_play_sound(pulse["sound"])
	previous_interaction_ids = current_interaction_ids

	var shot_count: int = next.get("shot_events", []).size()
	if shot_count > previous_shot_count:
		_play_sound("shot")
	previous_shot_count = shot_count

	var local_player := _find_local_player(next)
	if not local_player.is_empty():
		var health := float(local_player.get("health", 100.0))
		if health < previous_local_health - 0.1:
			_play_sound("hurt")
		previous_local_health = health

	var phase_now := str(next.get("phase", ""))
	if phase_now == "victory" and previous_phase != "victory":
		_play_sound("victory")
	previous_phase = phase_now


func _find_local_player(source_snapshot: Dictionary) -> Dictionary:
	for player_value in source_snapshot.get("players", []):
		var player: Dictionary = player_value
		if int(player.get("id", -1)) == local_player_id:
			return player
	return {}


func _send_local_input(delta: float) -> void:
	input_send_accumulator += delta
	if input_send_accumulator < INPUT_INTERVAL:
		return
	input_send_accumulator = 0.0
	var player := _find_local_player(current_snapshot)
	if player.is_empty():
		return
	var phase_now := str(current_snapshot.get("phase", ""))
	var input_vector := Vector2.ZERO
	var sprinting := false
	var facing := float(player.get("facing", 0.0))
	if phase_now in ["playing", "extraction"] and not player.get("downed", false) and not player.get("waiting", false):
		input_vector = Input.get_vector("move_left", "move_right", "move_up", "move_down")
		sprinting = Input.is_action_pressed("sprint")
		var player_position: Vector2 = player["pos"]
		var aim_position := world_view.get_aim_world_position()
		facing = player_position.angle_to_point(aim_position)

	if is_host:
		game_sim.set_player_input(local_player_id, input_vector, facing, sprinting, Input.is_action_pressed("guide"))
	else:
		rpc_id(1, "server_input", input_vector, facing, sprinting, Input.is_action_pressed("guide"))


func _handle_game_input() -> void:
	if not solo_mode and Input.is_action_just_pressed("mic_toggle"):
		voice_chat.toggle_microphone()
	var phase_now := str(current_snapshot.get("phase", ""))
	if phase_now not in ["playing", "extraction"]:
		return
	if Input.is_action_just_pressed("zoom_in"):
		world_view.adjust_zoom(1)
	if Input.is_action_just_pressed("zoom_out"):
		world_view.adjust_zoom(-1)
	var player := _find_local_player(current_snapshot)
	if player.is_empty() or player.get("downed", false) or player.get("waiting", false):
		return

	var check: Dictionary = player.get("breath", {})
	if Input.is_action_just_pressed("breath") and check.has("round") and not check.has("success"):
		if is_host:
			game_sim.request_breath(local_player_id, check.round)
		else:
			rpc_id(1, "server_breath", check.round)

	if OS.get_cmdline_user_args().has("--visual-demo") and world_view.sonar_cooldown_left <= 0.0:
		if world_view.trigger_sonar():
			_play_sound("sonar")
			_request_sonar_from_view()
	elif Input.is_action_just_pressed("sonar"):
		if world_view.trigger_sonar():
			_play_sound("sonar")
			_request_sonar_from_view()

	if phase_now != "playing":
		return
	if Input.is_action_just_pressed("fire"):
		_request_shoot()
	if Input.is_action_just_pressed("reload"):
		_request_reload()
	if Input.is_action_just_pressed("interact"):
		_request_interact()
	for slot in range(1, 5):
		if Input.is_action_just_pressed("ability_%d" % slot):
			_request_ability(slot)


func _request_shoot() -> void:
	if is_host:
		game_sim.request_shoot(local_player_id)
	else:
		rpc_id(1, "server_shoot")


func _request_sonar_from_view() -> void:
	var player := _find_local_player(current_snapshot)
	if player.is_empty():
		return
	var origin: Vector2 = player["pos"]
	var direction := origin.direction_to(world_view.get_aim_world_position())
	if direction == Vector2.ZERO:
		direction = Vector2.from_angle(float(player.get("facing", 0.0)))
	if is_host:
		game_sim.request_sonar(local_player_id, direction)
	else:
		rpc_id(1, "server_sonar", direction)


func _request_reload() -> void:
	if is_host:
		game_sim.request_reload(local_player_id)
	else:
		rpc_id(1, "server_reload")


func _request_interact() -> void:
	if is_host:
		game_sim.request_interact(local_player_id)
	else:
		rpc_id(1, "server_interact")


func _request_ability(slot: int) -> void:
	var target := world_view.get_aim_world_position()
	if is_host:
		game_sim.request_ability(local_player_id, slot, target)
	else:
		rpc_id(1, "server_ability", slot, target)


func _send_voice_smoke_packet() -> void:
	if voice_smoke_sent or is_host or not OS.get_cmdline_user_args().has("--voice-smoke"):
		return
	voice_smoke_sent = true
	var packet := PackedByteArray()
	packet.resize(640)
	voice_chat.rpc_id(1, "upload_voice", packet)


func _debug_complete_solo_objective() -> void:
	if not is_host or game_sim == null or game_sim.players.is_empty():
		return
	var player_id: int = game_sim.players.keys()[0]
	for node_value in game_sim.nodes.values():
		var node: Dictionary = node_value
		game_sim.players[player_id]["pos"] = node["pos"]
		game_sim.request_interact(player_id)
	game_sim.tick(0.02)
	if OS.get_cmdline_user_args().has("--advance-demo") and game_sim.phase == "intermission":
		for upgrade_player_id in game_sim.players.keys():
			var offers: Array = game_sim.players[upgrade_player_id]["upgrade_offers"]
			if not offers.is_empty():
				game_sim.choose_upgrade(upgrade_player_id, str(offers[0]))
	if OS.get_cmdline_user_args().has("--ambient-demo"):
		game_sim.players[player_id]["pos"] = Vector2(
			GameConfig.TILE_SIZE.x * 0.5,
			GameConfig.ROOM_MARGIN + 60.0
		)


func _debug_advance_network_level() -> void:
	if not is_host or game_sim == null or game_sim.phase != "playing":
		return
	for enemy_value in game_sim.enemies.values():
		var enemy: Dictionary = enemy_value
		enemy["alive"] = false
		enemy["respawn_in"] = 9999.0
	var player_id: int = game_sim.players.keys()[0]
	for node_value in game_sim.nodes.values():
		var node: Dictionary = node_value
		game_sim.players[player_id]["pos"] = node["pos"]
		game_sim.request_interact(player_id)
	game_sim.tick(0.02)
	if game_sim.phase == "intermission":
		for vote_player_id in game_sim.players.keys():
			if game_sim.map_candidates.size() > 1:
				game_sim.cast_map_vote(vote_player_id, 0)
		for upgrade_player_id in game_sim.players.keys():
			var offers: Array = game_sim.players[upgrade_player_id]["upgrade_offers"]
			if not offers.is_empty():
				game_sim.choose_upgrade(upgrade_player_id, str(offers[0]))
	print("NETWORK_SMOKE_HOST_LEVEL level=", game_sim.level, " phase=", game_sim.phase)


@rpc("any_peer", "call_remote", "unreliable_ordered")
func server_input(move_input: Vector2, facing: float, sprinting: bool, guiding: bool = false) -> void:
	if not multiplayer.is_server() or game_sim == null:
		return
	game_sim.set_player_input(multiplayer.get_remote_sender_id(), move_input, facing, sprinting, guiding)


@rpc("any_peer", "call_remote", "reliable")
func server_breath(round_id: int) -> void:
	if multiplayer.is_server() and game_sim != null:
		game_sim.request_breath(multiplayer.get_remote_sender_id(), round_id)


@rpc("any_peer", "call_remote", "reliable")
func server_shoot() -> void:
	if not multiplayer.is_server() or game_sim == null:
		return
	game_sim.request_shoot(multiplayer.get_remote_sender_id())


@rpc("any_peer", "call_remote", "reliable")
func server_sonar(direction: Vector2) -> void:
	if not multiplayer.is_server() or game_sim == null:
		return
	game_sim.request_sonar(multiplayer.get_remote_sender_id(), direction)


@rpc("any_peer", "call_remote", "reliable")
func server_reload() -> void:
	if not multiplayer.is_server() or game_sim == null:
		return
	game_sim.request_reload(multiplayer.get_remote_sender_id())


@rpc("any_peer", "call_remote", "reliable")
func server_interact() -> void:
	if not multiplayer.is_server() or game_sim == null:
		return
	game_sim.request_interact(multiplayer.get_remote_sender_id())


@rpc("any_peer", "call_remote", "reliable")
func server_ability(slot: int, target: Vector2) -> void:
	if not multiplayer.is_server() or game_sim == null:
		return
	game_sim.request_ability(multiplayer.get_remote_sender_id(), slot, target)


@rpc("any_peer", "call_remote", "reliable")
func server_map_vote(candidate_index: int) -> void:
	if not multiplayer.is_server() or game_sim == null:
		return
	game_sim.cast_map_vote(multiplayer.get_remote_sender_id(), candidate_index)


@rpc("any_peer", "call_remote", "reliable")
func server_choose_upgrade(upgrade_id: String) -> void:
	if not multiplayer.is_server() or game_sim == null:
		return
	game_sim.choose_upgrade(multiplayer.get_remote_sender_id(), upgrade_id)


func _send_snapshot_chunks(new_snapshot: Dictionary) -> void:
	var serialized := var_to_bytes(new_snapshot)
	var chunk_count := ceili(float(serialized.size()) / float(SNAPSHOT_CHUNK_SIZE))
	outbound_snapshot_sequence = (outbound_snapshot_sequence + 1) & 0x7fffffff
	for chunk_index in range(chunk_count):
		var start := chunk_index * SNAPSHOT_CHUNK_SIZE
		var end := mini(start + SNAPSHOT_CHUNK_SIZE, serialized.size())
		rpc(
			"client_receive_snapshot_chunk",
			outbound_snapshot_sequence,
			chunk_index,
			chunk_count,
			serialized.slice(start, end)
		)


@rpc("authority", "call_remote", "unreliable_ordered")
func client_receive_snapshot_chunk(
	sequence_id: int,
	chunk_index: int,
	chunk_count: int,
	chunk_data: PackedByteArray
) -> void:
	if multiplayer.is_server() or chunk_count <= 0:
		return
	if sequence_id != inbound_snapshot_sequence:
		inbound_snapshot_sequence = sequence_id
		inbound_snapshot_chunks.clear()
		inbound_snapshot_chunks.resize(chunk_count)
		inbound_snapshot_received = 0
	if chunk_index < 0 or chunk_index >= inbound_snapshot_chunks.size():
		return
	if not inbound_snapshot_chunks[chunk_index].is_empty():
		return
	inbound_snapshot_chunks[chunk_index] = chunk_data
	inbound_snapshot_received += 1
	if inbound_snapshot_received < inbound_snapshot_chunks.size():
		return
	var complete := PackedByteArray()
	for part in inbound_snapshot_chunks:
		complete.append_array(part)
	var decoded = bytes_to_var(complete)
	if not decoded is Dictionary:
		return
	if OS.get_cmdline_user_args().has("--client-smoke") and previous_phase == "":
		print("NETWORK_SMOKE_CLIENT_SNAPSHOT phase=", decoded.get("phase", ""))
	if OS.get_cmdline_user_args().has("--client-smoke"):
		var incoming_level := int(decoded.get("level", 1))
		if incoming_level != debug_last_snapshot_level:
			debug_last_snapshot_level = incoming_level
			print("NETWORK_SMOKE_CLIENT_LEVEL level=", incoming_level, " phase=", decoded.get("phase", ""))
	_apply_snapshot(decoded)


@rpc("authority", "call_remote", "reliable")
func client_receive_map(
	new_map_revision: int,
	new_walls: Array,
	new_obstacles: Array,
	new_doors: Array,
	new_wall_group_ids: Array
) -> void:
	if multiplayer.is_server():
		return
	last_received_map_revision = new_map_revision
	world_view.apply_map(
		new_map_revision,
		new_walls,
		new_obstacles,
		new_doors,
		new_wall_group_ids
	)


func _sync_map_to_clients() -> void:
	if not is_host or game_sim == null:
		return
	if game_sim.map_revision == last_sent_map_revision:
		return
	var map_data := game_sim.map_snapshot()
	last_sent_map_revision = int(map_data["map_revision"])
	world_view.apply_map(
		last_sent_map_revision,
		map_data["walls"],
		map_data["obstacles"],
		map_data["doors"],
		map_data["wall_group_ids"]
	)
	if not multiplayer.get_peers().is_empty():
		rpc(
			"client_receive_map",
			last_sent_map_revision,
			map_data["walls"],
			map_data["obstacles"],
			map_data["doors"],
			map_data["wall_group_ids"]
		)


func _update_hud() -> void:
	if hud_level_label == null or current_snapshot.is_empty():
		return
	var level := int(current_snapshot.get("level", 1))
	var phase_now := str(current_snapshot.get("phase", "playing"))
	var active_nodes := 0
	var total_nodes := 0
	for node_value in current_snapshot.get("nodes", []):
		var node: Dictionary = node_value
		total_nodes += 1
		if node.get("active", false):
			active_nodes += 1

	hud_level_label.text = "Level %d / %d" % [level, GameConfig.MAX_LEVEL]
	hud_controls_label.text = "WASD Move   Shift Run   Mouse Aim   Zoom %d%%" % world_view.get_zoom_percent()
	if phase_now == "extraction":
		hud_objective_label.text = "Extraction  •  Gather in the white zone"
	elif phase_now == "intermission":
		hud_objective_label.text = "Choose a room and an upgrade"
	elif phase_now == "failed":
		hud_objective_label.text = "Team down"
	elif phase_now == "victory":
		hud_objective_label.text = "Extracted"
	else:
		if level % 3 == 0 and active_nodes < total_nodes:
			hud_objective_label.text = "Relay   A → B → C     Activate %s" % String.chr(65 + active_nodes)
		else:
			hud_objective_label.text = "Nodes %d / %d    Follow gold markers" % [active_nodes, total_nodes]

	var player := _find_local_player(current_snapshot)
	var environment: String = current_snapshot.environment
	if not environment.is_empty() and phase_now in ["playing", "extraction"]:
		hud_controls_label.text = "%s • %s" % [environment, GameConfig.EVENT_HINTS[environment]]
	if player.get("upgrades", {}).has("ghost_run"):
		hud_controls_label.text += "\nGhost Run • Active sonar disabled"
	elif player.get("jammed", false):
		hud_controls_label.text += "\nDevourer nearby • Sonar disrupted"
	if not player.is_empty():
		var health := int(ceil(float(player.get("health", 0.0))))
		var ammo := int(player.get("ammo", 0))
		var reserve := int(player.get("reserve", 0))
		hud_health_label.text = "HP %d / %d   %s" % [health, current_snapshot.difficulty.hp, current_snapshot.difficulty.name]
		if player.get("downed", false):
			hud_health_label.text = "Down  %.0f s" % float(player.get("down_timer", 0.0))
			hud_health_label.add_theme_color_override("font_color", Color("#ff657c"))
		else:
			hud_health_label.add_theme_color_override("font_color", Color("#dceaf0"))
		if float(player.get("reload_end_in", 0.0)) > 0.0:
			hud_ammo_label.text = "Reload %.1f s" % float(player.get("reload_end_in", 0.0))
		else:
			hud_ammo_label.text = "Ammo %d / %d" % [ammo, reserve]
		var upgrades: Dictionary = player.get("upgrades", {})
		var cooldowns: Dictionary = player.get("ability_cooldowns", {})
		hud_abilities_label.text = _format_abilities(upgrades, cooldowns)

	hud_room_label.text = "Solo    •    Esc Pause" if solo_mode else "Room %s" % current_room_code
	var scan := "Sonar ready"
	if player.get("upgrades", {}).has("ghost_run"):
		scan = "Sonar offline"
	elif world_view.sonar_cooldown_left > 0.0:
		scan = "Sonar %.1fs" % world_view.sonar_cooldown_left
	hud_room_label.text += "\nHold Q for route    •    " + scan
	hud_mic_label.visible = not solo_mode
	hud_mic_label.text = "V  Mic %s" % ("on" if voice_chat.microphone_enabled else "off")
	hud_mic_label.add_theme_color_override(
		"font_color",
		Color("#66e0ff") if voice_chat.microphone_enabled else Color("#8b9aa2")
	)
	hud_prompt_label.text = _build_interaction_prompt(player)
	if Input.is_action_pressed("guide") and player.get("guiding", false) and player.get("route", []).is_empty() and hud_prompt_label.text.is_empty() and phase_now in ["playing", "extraction"]:
		hud_prompt_label.text = "Route blocked • Check nearby doors"
	_update_intermission_overlay()


func _format_abilities(upgrades: Dictionary, cooldowns: Dictionary) -> String:
	var labels := {
		"decoy": ["1 Decoy", "decoy"],
		"sound_wall": ["2 Wall", "sound_wall"],
		"silence_field": ["3 Silence", "silence_field"],
		"echo_mine": ["4 Mine", "echo_mine"],
	}
	var lines: Array[String] = []
	for ability_id in ["decoy", "sound_wall", "silence_field", "echo_mine"]:
		var entry: Array = labels[ability_id]
		if int(upgrades.get(ability_id, 0)) <= 0:
			lines.append("%s  —" % entry[0])
			continue
		var remaining := float(cooldowns.get(entry[1], 0.0))
		if remaining <= 0.0:
			lines.append("%s  Ready" % entry[0])
		else:
			lines.append("%s  %.1fs" % [entry[0], remaining])
	return "\n".join(lines)


func _build_interaction_prompt(player: Dictionary) -> String:
	if player.is_empty() or player.get("downed", false) or player.get("waiting", false):
		return ""
	var player_position: Vector2 = player["pos"]
	var prompt_type := ""
	var prompt_distance := INF
	var prompt_text := ""
	var nearby_door := world_view.get_nearby_door(player_position, GameConfig.DOOR_INTERACT_RADIUS)
	if not nearby_door.is_empty():
		prompt_type = "door"
		prompt_distance = player_position.distance_to(nearby_door["pos"])
		prompt_text = "[ E ] %s" % ("Close door" if nearby_door.get("open", true) else "Open door")
	var nearby_table := world_view.get_nearby_table(player_position, GameConfig.TABLE_INTERACT_RADIUS)
	if not nearby_table.is_empty():
		var table_distance := world_view.get_obstacle_distance(player_position, nearby_table)
		if table_distance < prompt_distance:
			prompt_type = "table"
			prompt_distance = table_distance
			prompt_text = "[ E ] %s" % ("Set table upright" if nearby_table.get("flipped", false) else "Flip table")
	for node_value in current_snapshot.get("nodes", []):
		var node: Dictionary = node_value
		if node.get("active", false) or node.get("locked", false):
			continue
		var node_distance := player_position.distance_to(node["pos"])
		if node_distance <= GameConfig.NODE_INTERACT_RADIUS and node_distance < prompt_distance:
			prompt_type = "node"
			prompt_distance = node_distance
			prompt_text = "[ E ] Activate node"
	for other_value in current_snapshot.get("players", []):
		var other: Dictionary = other_value
		if int(other["id"]) == local_player_id or not other.get("downed", false):
			continue
		var rescue_distance := player_position.distance_to(other["pos"])
		if rescue_distance <= GameConfig.RESCUE_RADIUS and rescue_distance < prompt_distance:
			prompt_type = "rescue"
			prompt_distance = rescue_distance
			prompt_text = "[ E ] Revive %s" % other.get("name", "teammate")
	return prompt_text


func _handle_phase_overlays() -> void:
	var phase_now := str(current_snapshot.get("phase", ""))
	var level := int(current_snapshot.get("level", 1))
	if phase_now == "intermission":
		var new_key := "%d" % level
		if intermission_key != new_key:
			_build_intermission_overlay()
			intermission_key = new_key
		_update_intermission_overlay()
	elif phase_now in ["failed", "victory"]:
		var overlay_key := "%s:%d" % [phase_now, level]
		if end_overlay_key != overlay_key:
			_build_end_overlay(phase_now)
			end_overlay_key = overlay_key
	else:
		if not intermission_key.is_empty() or not end_overlay_key.is_empty():
			_clear_modal()


func _build_intermission_overlay() -> void:
	_clear_modal()
	var dim := ColorRect.new()
	dim.color = Color(0.005, 0.008, 0.012, 0.82)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	modal_root.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	modal_root.add_child(center)
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(1080.0, 610.0)
	center.add_child(panel)
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 28)
	margin.add_theme_constant_override("margin_right", 28)
	margin.add_theme_constant_override("margin_top", 24)
	margin.add_theme_constant_override("margin_bottom", 24)
	panel.add_child(margin)
	var layout := VBoxContainer.new()
	layout.add_theme_constant_override("separation", 12)
	margin.add_child(layout)

	var title := _label("Level %d complete" % int(current_snapshot.get("level", 1)), 28, Color.WHITE)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	layout.add_child(title)
	var subtitle := _label("Vote for the next room and pick your own upgrade.", 14, Color(0.58, 0.71, 0.78))
	subtitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	layout.add_child(subtitle)

	var columns := HBoxContainer.new()
	columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	columns.add_theme_constant_override("separation", 18)
	layout.add_child(columns)

	var map_column := VBoxContainer.new()
	map_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	map_column.add_theme_constant_override("separation", 8)
	columns.add_child(map_column)
	map_column.add_child(_label("Next Room", 19, Color("#ffcf6a")))
	for candidate_value in current_snapshot.get("map_candidates", []):
		var candidate: Dictionary = candidate_value
		var candidate_index := int(candidate["index"])
		var button := Button.new()
		button.custom_minimum_size = Vector2(0, 98)
		button.pressed.connect(func() -> void:
			_play_sound("click")
			if is_host:
				game_sim.cast_map_vote(local_player_id, candidate_index)
			else:
				rpc_id(1, "server_map_vote", candidate_index)
		)
		map_choice_buttons.append(button)
		map_column.add_child(button)

	var upgrade_column := VBoxContainer.new()
	upgrade_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	upgrade_column.add_theme_constant_override("separation", 8)
	columns.add_child(upgrade_column)
	upgrade_column.add_child(_label("Your Upgrade", 19, Color("#66e0ff")))
	var player := _find_local_player(current_snapshot)
	for upgrade_id_value in player.get("upgrade_offers", []):
		var upgrade_id := str(upgrade_id_value)
		var upgrade := GameConfig.upgrade_by_id(upgrade_id)
		var button := Button.new()
		button.custom_minimum_size = Vector2(0, 86)
		button.pressed.connect(func() -> void:
			_play_sound("click")
			if is_host:
				game_sim.choose_upgrade(local_player_id, upgrade_id)
			else:
				rpc_id(1, "server_choose_upgrade", upgrade_id)
		)
		upgrade_choice_buttons.append(button)
		upgrade_column.add_child(button)

	intermission_timer_label = _label("", 13, Color(0.5, 0.61, 0.67))
	intermission_timer_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	layout.add_child(intermission_timer_label)


func _update_intermission_overlay() -> void:
	if current_snapshot.get("phase", "") != "intermission":
		return
	var candidates: Array = current_snapshot.get("map_candidates", [])
	var vote_counts := _count_votes(current_snapshot.get("map_votes", {}))
	for index in range(mini(candidates.size(), map_choice_buttons.size())):
		var candidate: Dictionary = candidates[index]
		var count := int(vote_counts.get(index, 0))
		map_choice_buttons[index].text = "%s\n%s\nVotes  %d" % [
			candidate.get("name", "Room"),
			candidate.get("description", ""),
			count,
		]
		if candidates.size() == 1:
			map_choice_buttons[index].disabled = true
		else:
			map_choice_buttons[index].disabled = current_snapshot.get("map_votes", {}).has(local_player_id)

	var player := _find_local_player(current_snapshot)
	var chosen_upgrade := str(player.get("chosen_upgrade", ""))
	for button in upgrade_choice_buttons:
		button.disabled = not chosen_upgrade.is_empty()
	var offers: Array = player.get("upgrade_offers", [])
	for index in range(mini(offers.size(), upgrade_choice_buttons.size())):
		var upgrade := GameConfig.upgrade_by_id(str(offers[index]))
		var title: String = upgrade.get("title", "Upgrade")
		var description: String = upgrade.get("description", "")
		var tag: String = upgrade.get("tag", "")
		var selected_suffix := "  ✓" if str(offers[index]) == chosen_upgrade else ""
		upgrade_choice_buttons[index].text = "[%s]  %s%s\n%s" % [tag, title, selected_suffix, description]

	if intermission_timer_label != null:
		var phase_time := float(current_snapshot.get("phase_time", 0.0))
		var remaining := maxf(GameConfig.INTERMISSION_TIMEOUT - phase_time, 0.0)
		var voted_count: int = current_snapshot.get("map_votes", {}).size()
		var upgrade_count := 0
		for player_value in current_snapshot.get("players", []):
			var entry: Dictionary = player_value
			if not str(entry.get("chosen_upgrade", "")).is_empty():
				upgrade_count += 1
		if candidates.size() <= 1:
			intermission_timer_label.text = "Auto-pick in %d s    Room locked    Upgrades %d / %d" % [
				int(ceil(remaining)),
				upgrade_count,
				current_snapshot.get("players", []).size(),
			]
		else:
			intermission_timer_label.text = "Auto-pick in %d s    Votes %d / %d    Upgrades %d / %d" % [
				int(ceil(remaining)),
				voted_count,
				current_snapshot.get("players", []).size(),
				upgrade_count,
				current_snapshot.get("players", []).size(),
			]


func _count_votes(raw_votes: Dictionary) -> Dictionary:
	var counts: Dictionary = {}
	for value in raw_votes.values():
		var index := int(value)
		counts[index] = int(counts.get(index, 0)) + 1
	return counts


func _toggle_pause() -> void:
	solo_paused = not solo_paused
	world_view.set_process(not solo_paused)
	for sound in sound_players.values():
		sound.stream_paused = solo_paused
	_clear_modal()
	if not solo_paused:
		return
	var body := _modal_body()
	body.add_child(_label("Paused", 34, Color("#92e9ff")))
	var goal := "Follow gold markers and press E to activate nodes."
	if current_snapshot.phase == "extraction":
		goal = "Return to the white exit zone."
	elif int(current_snapshot.level) % 3 == 0:
		goal = "Relay: use E to activate A, then B, then C."
	body.add_child(_label(goal, 17))
	body.add_child(_label("Hold Q    Trace the next stretch of your route", 16))
	body.add_child(_label("Space     Scan in the direction of the mouse", 16))
	body.add_child(_label("F    Press in the green zone to stay hidden", 16))
	body.add_child(_label("Shift       Run faster and make more noise", 16))
	body.add_child(_button("Resume   /   Esc", _toggle_pause))
	body.add_child(_button("End Run and Return to Menu", _show_main_menu))


func _modal_body() -> VBoxContainer:
	_clear_modal()
	var dim := ColorRect.new()
	dim.color = Color(0.003, 0.005, 0.008, 0.9)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	modal_root.add_child(dim)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	modal_root.add_child(center)
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(560.0, 0)
	center.add_child(panel)
	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", 14)
	panel.add_child(body)
	return body


func _build_end_overlay(phase_now: String) -> void:
	var body := _modal_body()
	var title_text := "Signal Lost" if phase_now == "failed" else "Team Extracted"
	var subtitle_text := "Everyone is down. The run is over." if phase_now == "failed" else "Your team followed the echoes out of the dark."
	var title := _label(title_text, 38, Color("#ff657c") if phase_now == "failed" else Color("#eef9ff"))
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body.add_child(title)
	var subtitle := _label(subtitle_text, 16, Color(0.65, 0.75, 0.8))
	subtitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body.add_child(subtitle)
	if solo_mode:
		body.add_child(_button("Play Again", _on_solo_pressed))
	body.add_child(_button("Main Menu", _show_main_menu))


func _on_microphone_changed(_active: bool) -> void:
	if is_instance_valid(hud_mic_label):
		hud_mic_label.text = "V  Mic %s" % ("on" if voice_chat.microphone_enabled else "off")


func _reset_session() -> void:
	solo_paused = false
	world_view.set_process(true)
	for sound in sound_players.values():
		sound.stream_paused = false
	sound_players["rain"].stop()
	sound_players["alarm"].stop()
	voice_chat.stop_for_menu()
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	is_host = false
	solo_mode = false
	in_game = false
	game_sim = null
	current_snapshot = {}
	lobby_players.clear()
	current_room_code = ""
	lan_room_code = ""
	has_public_room_code = false
	snapshot_send_accumulator = 0.0
	input_send_accumulator = 0.0
	last_sent_map_revision = -1
	last_received_map_revision = -1
	outbound_snapshot_sequence = 0
	inbound_snapshot_sequence = -1
	inbound_snapshot_chunks.clear()
	inbound_snapshot_received = 0
	previous_node_states.clear()
	previous_interaction_ids.clear()
	previous_shot_count = 0
	previous_phase = ""
	voice_smoke_sent = false
	debug_last_snapshot_level = -1
	intermission_key = ""
	end_overlay_key = ""
	if world_view != null:
		world_view.clear()
		world_view.set_active(false)

