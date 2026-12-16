class_name AudioSynth
extends RefCounted

const SAMPLE_RATE := 22050


static func downpour() -> AudioStreamWAV:
	var rng := RandomNumberGenerator.new()
	rng.seed = 8294
	var rain := _build_stream(2.0, func(_time: float) -> float:
		return rng.randf_range(-0.18, 0.18) + (0.35 if rng.randf() < 0.003 else 0.0)
	)
	rain.loop_mode = AudioStreamWAV.LOOP_FORWARD
	rain.loop_end = rain.data.size() / 2
	return rain


static func alarm() -> AudioStreamWAV:
	return _build_stream(1.2, func(time: float) -> float:
		var beat := fmod(time, 0.6)
		return 0.21 * sin(TAU * 470.0 * time) * sin(PI * beat / 0.6)
	)


static func gasp() -> AudioStreamWAV:
	var rng := RandomNumberGenerator.new()
	rng.seed = 934
	var air := [0.0]
	return _build_stream(0.48, func(time: float) -> float:
		air[0] = lerpf(air[0], rng.randf_range(-1.0, 1.0), 0.32)
		return air[0] * sin(PI * sqrt(time / 0.48)) * 0.65
	)


static func footstep(running: bool) -> AudioStreamWAV:
	var rng := RandomNumberGenerator.new()
	rng.seed = 241 if running else 157
	var pitch := 92.0 if running else 136.0
	return _build_stream(0.20, func(time: float) -> float:
		var impact := sin(TAU * pitch * time) * exp(-time * 29.0)
		var sole := sin(TAU * pitch * 2.3 * time) * exp(-time * 45.0)
		var scuff := rng.randf_range(-1.0, 1.0) * exp(-absf(time - 0.045) * 47.0)
		return (impact * 0.45 + sole * 0.22 + scuff * 0.13) * minf(time * 400.0, 1.0)
	)


static func sonar_ping() -> AudioStreamWAV:
	return _build_stream(0.28, func(time: float) -> float:
		var frequency := lerpf(1180.0, 470.0, clampf(time / 0.28, 0.0, 1.0))
		var envelope := pow(1.0 - clampf(time / 0.28, 0.0, 1.0), 2.1)
		return sin(TAU * frequency * time) * 0.34 * envelope
	)


static func gunshot() -> AudioStreamWAV:
	var rng := RandomNumberGenerator.new()
	rng.seed = 19271
	return _build_stream(0.12, func(time: float) -> float:
		var envelope := pow(1.0 - clampf(time / 0.12, 0.0, 1.0), 3.0)
		var noise := rng.randf_range(-1.0, 1.0)
		var body := sin(TAU * 90.0 * time)
		return (noise * 0.48 + body * 0.18) * envelope
	)


static func node_activation() -> AudioStreamWAV:
	return _build_stream(0.52, func(time: float) -> float:
		var envelope := sin(clampf(time / 0.52, 0.0, 1.0) * PI)
		var tone := sin(TAU * 430.0 * time) + 0.55 * sin(TAU * 645.0 * time)
		return tone * 0.24 * envelope
	)


static func hurt() -> AudioStreamWAV:
	return _build_stream(0.18, func(time: float) -> float:
		var envelope := pow(1.0 - clampf(time / 0.18, 0.0, 1.0), 2.4)
		return sin(TAU * lerpf(150.0, 72.0, time / 0.18) * time) * 0.38 * envelope
	)


static func rescue() -> AudioStreamWAV:
	return _build_stream(0.34, func(time: float) -> float:
		var envelope := sin(clampf(time / 0.34, 0.0, 1.0) * PI)
		var frequency := lerpf(420.0, 880.0, time / 0.34)
		return sin(TAU * frequency * time) * 0.25 * envelope
	)


static func door_open() -> AudioStreamWAV:
	return _build_stream(0.32, func(time: float) -> float:
		var envelope := sin(clampf(time / 0.32, 0.0, 1.0) * PI)
		var creak := sin(TAU * lerpf(95.0, 180.0, time / 0.32) * time)
		var click := sin(TAU * 620.0 * time) * exp(-time * 30.0)
		return (creak * 0.18 + click * 0.13) * envelope
	)


static func door_close() -> AudioStreamWAV:
	return _build_stream(0.24, func(time: float) -> float:
		var envelope := exp(-time * 10.0)
		var thud := sin(TAU * lerpf(82.0, 48.0, time / 0.24) * time)
		var latch := sin(TAU * 270.0 * time) * exp(-time * 34.0)
		return thud * 0.28 * envelope + latch * 0.16
	)


static func table_flip() -> AudioStreamWAV:
	var rng := RandomNumberGenerator.new()
	rng.seed = 44721
	return _build_stream(0.4, func(time: float) -> float:
		var envelope := pow(1.0 - clampf(time / 0.4, 0.0, 1.0), 2.2)
		var wood := sin(TAU * lerpf(180.0, 74.0, time / 0.4) * time)
		var rattle := rng.randf_range(-1.0, 1.0) * 0.16
		return (wood * 0.3 + rattle) * envelope
	)


static func table_restore() -> AudioStreamWAV:
	return _build_stream(0.32, func(time: float) -> float:
		var first := sin(TAU * 158.0 * time) * exp(-time * 24.0)
		var delay := maxf(time - 0.105, 0.0)
		var second := sin(TAU * 112.0 * delay) * exp(-delay * 22.0)
		return first * 0.22 + second * 0.31
	)


static func ui_click() -> AudioStreamWAV:
	return _build_stream(0.07, func(time: float) -> float:
		var envelope := 1.0 - clampf(time / 0.07, 0.0, 1.0)
		return sin(TAU * 740.0 * time) * 0.15 * envelope
	)


static func victory() -> AudioStreamWAV:
	return _build_stream(0.9, func(time: float) -> float:
		var frequencies := [392.0, 523.25, 659.25]
		var segment := int(clampf(time / 0.9, 0.0, 0.999) * 3.0)
		var local_time := fmod(time, 0.3)
		var envelope := sin(clampf(local_time / 0.3, 0.0, 1.0) * PI)
		return sin(TAU * frequencies[segment] * local_time) * 0.22 * envelope
	)


static func _build_stream(duration: float, sample_function: Callable) -> AudioStreamWAV:
	var frame_count := int(duration * SAMPLE_RATE)
	var data := PackedByteArray()
	data.resize(frame_count * 2)
	for index in range(frame_count):
		var time := float(index) / float(SAMPLE_RATE)
		var sample: float = sample_function.call(time)
		var sample_int := int(clampf(sample, -1.0, 1.0) * 32767.0)
		data.encode_s16(index * 2, sample_int)
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = SAMPLE_RATE
	stream.stereo = false
	stream.data = data
	return stream

