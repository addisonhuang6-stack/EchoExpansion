# Steam integration

The current build uses direct connections and room codes. The Steam lobby button is disabled. A Steamworks App ID identifies a game, separately from a player's Steam account.

## Integration plan

1. Register the game in Steamworks and obtain an App ID.
2. Add a GodotSteam build compatible with Godot 4.7.x.
3. Supply the App ID through a local steam_appid.txt file or the export configuration. Keep local credentials and configuration out of Git.
4. Extend [SteamBridge](scripts/steam_bridge.gd) with lobby creation, invitations, join status and disconnect handling.

Keep the room-code connection path available. Expose the Steam lobby ID when hosting and read the lobby metadata when accepting an invitation. Keep the lobby owner authoritative and carry game snapshots over Steam P2P or the existing transport. Voice sessions can use the current VoiceChat implementation or Steam Voice.
