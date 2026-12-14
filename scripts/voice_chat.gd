class_name VoiceChat
extends Node

signal microphone_changed(active: bool)

const TARGET_SAMPLE_RATE := 16000
const BYTES_PER_VOICE_PACKET := 640

var microphone_enabled := false
var capture_bus_index := -1
var capture_effect: AudioEffectCapture
var microphone_player: AudioStreamPlayer
var source_rate := 44100.0
var downsample_accumulator := 0.0
var sum_left := 0.0
var sum_right := 0.0
var sum_frames := 0
var pending_voice_bytes := PackedByteArray()
var playback_players: Dictionary = {}
var playback_streams: Dictionary = {}


func set_microphone_enabled(enabled: bool) -> void:
	if enabled and capture_effect == null:
		_setup_capture()
	if capture_effect == null:
		microphone_enabled = false
		microphone_changed.emit(false)
		return
	microphone_enabled = enabled
	if enabled:
		capture_effect.clear_buffer()
		microphone_player.play()
	else:
		microphone_player.stop()
		capture_effect.clear_buffer()
		pending_voice_bytes.clear()
		downsample_accumulator = 0.0
		sum_left = 0.0
		sum_right = 0.0
		sum_frames = 0
	microphone_changed.emit(microphone_enabled)


func toggle_microphone() -> bool:
	set_microphone_enabled(not microphone_enabled)
	return microphone_enabled


func stop_for_menu() -> void:
	set_microphone_enabled(false)
	for player_value in playback_players.values():
		var player: AudioStreamPlayer = player_value
		player.stop()
		player.queue_free()
	playback_players.clear()
	playback_streams.clear()


func remove_peer(peer_id: int) -> void:
	if not playback_players.has(peer_id):
		return
	var player: AudioStreamPlayer = playback_players[peer_id]
	player.stop()
	player.queue_free()
	playback_players.erase(peer_id)
	playback_streams.erase(peer_id)


func _process(_delta: float) -> void:
	if not microphone_enabled:
		return
	var available := capture_effect.get_frames_available()
	if available <= 0:
		return
	var frames := capture_effect.get_buffer(available)
	_append_frames(frames)
	while pending_voice_bytes.size() >= BYTES_PER_VOICE_PACKET:
		var packet := pending_voice_bytes.slice(0, BYTES_PER_VOICE_PACKET)
		pending_voice_bytes = pending_voice_bytes.slice(BYTES_PER_VOICE_PACKET)
		_send_voice_packet(packet)


func _setup_capture() -> void:
	if capture_bus_index >= 0:
		return
	capture_bus_index = AudioServer.bus_count
	AudioServer.add_bus(capture_bus_index)
	AudioServer.set_bus_name(capture_bus_index, "VoiceCapture")
	AudioServer.set_bus_mute(capture_bus_index, true)
	capture_effect = AudioEffectCapture.new()
	capture_effect.buffer_length = 0.5
	AudioServer.add_bus_effect(capture_bus_index, capture_effect)
	source_rate = AudioServer.get_mix_rate()
	microphone_player = AudioStreamPlayer.new()
	microphone_player.stream = AudioStreamMicrophone.new()
	microphone_player.bus = "VoiceCapture"
	add_child(microphone_player)


func _append_frames(frames: PackedVector2Array) -> void:
	var downsample_ratio := source_rate / float(TARGET_SAMPLE_RATE)
	for frame in frames:
		sum_left += frame.x
		sum_right += frame.y
		sum_frames += 1
		downsample_accumulator += 1.0
		if downsample_accumulator < downsample_ratio:
			continue
		downsample_accumulator -= downsample_ratio
		if sum_frames <= 0:
			continue
		var mono := ((sum_left + sum_right) / float(sum_frames * 2)) * 0.9
		sum_left = 0.0
		sum_right = 0.0
		sum_frames = 0
		var sample_value := int(clampf(mono, -1.0, 1.0) * 32767.0)
		pending_voice_bytes.append(sample_value & 0xff)
		pending_voice_bytes.append((sample_value >> 8) & 0xff)


func _send_voice_packet(packet: PackedByteArray) -> void:
	if packet.is_empty() or multiplayer.multiplayer_peer == null:
		return
	if multiplayer.multiplayer_peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
		return
	if multiplayer.is_server():
		for peer_id in multiplayer.get_peers():
			rpc_id(peer_id, "receive_voice", 1, packet)
	else:
		rpc_id(1, "upload_voice", packet)


@rpc("any_peer", "call_remote", "unreliable", 1)
func upload_voice(packet: PackedByteArray) -> void:
	if not multiplayer.is_server():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 1:
		return
	if OS.get_cmdline_user_args().has("--voice-smoke"):
		print("NETWORK_SMOKE_VOICE_RELAY sender=", sender_id, " bytes=", packet.size())
	_push_playback(sender_id, packet)
	for peer_id in multiplayer.get_peers():
		if peer_id == sender_id:
			continue
		rpc_id(peer_id, "receive_voice", sender_id, packet)


@rpc("any_peer", "call_remote", "unreliable", 1)
func receive_voice(sender_id: int, packet: PackedByteArray) -> void:
	if multiplayer.is_server():
		return
	_push_playback(sender_id, packet)


func _push_playback(sender_id: int, packet: PackedByteArray) -> void:
	if sender_id == multiplayer.get_unique_id():
		return
	if packet.is_empty():
		return
	var playback := _ensure_playback(sender_id)
	var frame_count := packet.size() / 2
	if not playback.can_push_buffer(frame_count):
		return
	var frames := PackedVector2Array()
	frames.resize(frame_count)
	for index in range(frame_count):
		var low := packet[index * 2]
		var high := packet[index * 2 + 1]
		var sample_int := low | (high << 8)
		if sample_int >= 32768:
			sample_int -= 65536
		var sample := float(sample_int) / 32767.0
		frames[index] = Vector2(sample, sample)
	playback.push_buffer(frames)


func _ensure_playback(sender_id: int) -> AudioStreamGeneratorPlayback:
	if playback_players.has(sender_id):
		return playback_players[sender_id].get_stream_playback()
	var player := AudioStreamPlayer.new()
	var generator := AudioStreamGenerator.new()
	generator.mix_rate = TARGET_SAMPLE_RATE
	generator.buffer_length = 0.24
	player.stream = generator
	player.bus = "Master"
	add_child(player)
	player.play()
	playback_players[sender_id] = player
	playback_streams[sender_id] = generator
	return player.get_stream_playback()

