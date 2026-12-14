class_name RoomCode
extends RefCounted

const ALPHABET := "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"
const IP_PORT_BYTES := 6


static func encode(ip_address: String, port: int) -> String:
	var octets := _parse_ipv4(ip_address)
	if octets.is_empty() or port <= 0 or port > 65535:
		return ""

	var bytes := PackedByteArray()
	bytes.append_array(octets)
	bytes.append((port >> 8) & 0xff)
	bytes.append(port & 0xff)

	var bits: Array[int] = []
	for byte in bytes:
		for shift in range(7, -1, -1):
			bits.append((byte >> shift) & 1)
	while bits.size() % 5 != 0:
		bits.append(0)

	var raw := ""
	for offset in range(0, bits.size(), 5):
		var value := 0
		for bit_index in range(5):
			value = (value << 1) | bits[offset + bit_index]
		raw += ALPHABET[value]

	return raw.substr(0, 5) + "-" + raw.substr(5)


static func decode(code: String) -> Dictionary:
	var raw := code.strip_edges().to_upper().replace("-", "").replace(" ", "")
	if raw.length() != 10:
		return {"ok": false, "error": "Invalid room code length"}

	var bits: Array[int] = []
	for character in raw:
		var value := ALPHABET.find(character)
		if value < 0:
			return {"ok": false, "error": "Invalid character in room code"}
		for shift in range(4, -1, -1):
			bits.append((value >> shift) & 1)

	var bytes := PackedByteArray()
	for byte_index in range(IP_PORT_BYTES):
		var value := 0
		for bit_index in range(8):
			value = (value << 1) | bits[byte_index * 8 + bit_index]
		bytes.append(value)

	var ip_address := "%d.%d.%d.%d" % [bytes[0], bytes[1], bytes[2], bytes[3]]
	var port := (bytes[4] << 8) | bytes[5]
	if port == 0:
		return {"ok": false, "error": "Invalid port in room code"}

	return {
		"ok": true,
		"ip": ip_address,
		"port": port,
		"code": encode(ip_address, port),
	}


static func _parse_ipv4(ip_address: String) -> PackedByteArray:
	var parts := ip_address.strip_edges().split(".")
	if parts.size() != 4:
		return PackedByteArray()
	var bytes := PackedByteArray()
	for part in parts:
		if not part.is_valid_int():
			return PackedByteArray()
		var value := int(part)
		if value < 0 or value > 255:
			return PackedByteArray()
		bytes.append(value)
	return bytes

