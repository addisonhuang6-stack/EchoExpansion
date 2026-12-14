class_name SteamBridge
extends RefCounted


static func is_available() -> bool:
	return Engine.has_singleton("Steam")


static func status_text() -> String:
	if is_available():
		return "Steam detected. App ID and lobby integration pending."
	return "Steam requires an App ID and GodotSteam. Use a room code to join."

