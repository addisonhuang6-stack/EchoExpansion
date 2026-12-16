class_name GameConfig
extends RefCounted

const TILE_SIZE := Vector2(960.0, 720.0)
const ROOM_MARGIN := 26.0
const CORRIDOR_LENGTH := 244.0
const ROOM_STRIDE := TILE_SIZE + Vector2.ONE * (CORRIDOR_LENGTH - 2.0 * ROOM_MARGIN)
const WALL_COLLISION_RADIUS := 18.0
const DOOR_WIDTH := 148.0
const DOOR_PANEL_OPEN_ANGLE := 72.0
const DOOR_INTERACT_RADIUS := 86.0
const DOOR_NOISE_RADIUS := 430.0
const TABLE_INTERACT_RADIUS := 86.0
const TABLE_NOISE_RADIUS := 360.0

const PLAYER_RADIUS := 17.0
const PLAYER_WALK_SPEED := 155.0
const PLAYER_RUN_SPEED := 250.0
const DIFFICULTIES := [
	{"name": "Easy", "hp": 150.0, "noise": 0.65, "checks": 1},
	{"name": "Normal", "hp": 100.0, "noise": 1.0, "checks": 2},
	{"name": "Hard", "hp": 80.0, "noise": 1.2, "checks": 3},
]
const WALK_NOISE_RADIUS := 105.0
const RUN_NOISE_RADIUS := 235.0
const WALK_NOISE_INTERVAL := 0.48
const RUN_NOISE_INTERVAL := 0.30

const EVENTS := ["Downpour", "Blackout Alarm", "Echo Storm", "Absolute Silence"]
const EVENT_HINTS := {
	"Downpour": "Quieter steps • muffled sound",
	"Blackout Alarm": "Alarm every 8s draws enemies",
	"Echo Storm": "Extra reflections",
	"Absolute Silence": "Noise radius +50%",
}
const SONAR_ANGLE_DEG := 60.0
const SONAR_COOLDOWN := 0.86
const SONAR_SPEED := 1080.0
const SONAR_MAX_TRAVEL := 20000.0
const SONAR_MAX_BOUNCES := 4
const SONAR_RAY_COUNT := 31
const SONAR_FADE_TAIL := 0.65
const SONAR_REVEAL_LINGER := 2.0

const ENEMY_RADIUS := 15.0
const ENEMY_SPEED := PLAYER_WALK_SPEED * 1.2
const BREATH_RADIUS := 285.0
const BREATH_DURATION := 1.8
const BREATH_WINDOW := 0.21
const ENEMY_HEALTH := 100.0
const ENEMY_DAMAGE := 25.0
const ENEMY_ATTACK_INTERVAL := 1.05
const ENEMY_RESPAWN_DELAY := 5.5
const ENEMY_ARROW_RADIUS := 285.0

const GUN_DAMAGE := 50.0
const GUN_RANGE := 760.0
const GUN_FIRE_INTERVAL := 0.34
const GUN_MAGAZINE := 6
const GUN_RESERVE := 24
const GUN_RELOAD_TIME := 1.35

const DOWNED_RESCUE_TIME := 50.0
const RESCUE_RADIUS := 62.0
const NODE_RADIUS := 19.0
const NODE_INTERACT_RADIUS := 58.0
const NODE_ALERT_RADIUS := 520.0
const EXTRACTION_RADIUS := 76.0
const AMBIENT_CLEAR_RADIUS := 30.0
const AMBIENT_REVEAL_RADIUS := 82.0
const MAX_LEVEL := 10
const INTERMISSION_TIMEOUT := 25.0

const ROOM_TEMPLATE_NAMES := [
	"Offset Halls",
	"Pillar Field",
	"Split Axis",
	"Blind Corners",
	"Broken Ring",
	"Fragments",
	"Central Hall",
	"Twin Suites",
	"Lounge",
]

const ROOM_TEMPLATE_DESCRIPTIONS := [
	"Staggered walls force detours",
	"Pillars break up returning echoes",
	"Detour around the central wall",
	"Angled walls hide the next turn",
	"Circle the inner courtyard",
	"Short walls create tight switchbacks",
	"A spine links rooms on both sides",
	"A divider splits two rows of suites",
	"Furniture breaks up an open room",
]

const PLAYER_COLORS := [
	Color("#f5f7ff"),
	Color("#66e0ff"),
	Color("#ffcf6a"),
	Color("#ff7f9f"),
]

const UPGRADE_POOL := [
	{
		"id": "sonar_range",
		"title": "Fast Pulse",
		"description": "Wave speed +120",
		"tag": "Sonar",
	},
	{
		"id": "sonar_angle",
		"title": "Wide Arc",
		"description": "Scan angle +10°",
		"tag": "Sonar",
	},
	{
		"id": "sonar_cooldown",
		"title": "Quick Echo",
		"description": "Sonar cooldown -0.12 s",
		"tag": "Sonar",
	},
	{
		"id": "quiet_step",
		"title": "Soft Steps",
		"description": "Walking noise radius -28",
		"tag": "Stealth",
	},
	{
		"id": "quiet_run",
		"title": "Steady Breathing",
		"description": "Running noise radius -45",
		"tag": "Stealth",
	},
	{
		"id": "move_speed",
		"title": "Light Gear",
		"description": "Base move speed +18",
		"tag": "Survival",
	},
	{
		"id": "gun_damage",
		"title": "Heavy Rounds",
		"description": "Damage +20",
		"tag": "Firepower",
	},
	{
		"id": "gun_mag",
		"title": "Extended Magazine",
		"description": "Capacity +2 and a full refill",
		"tag": "Firepower",
	},
	{
		"id": "reload_speed",
		"title": "Quick Reload",
		"description": "Reload speed +20%",
		"tag": "Firepower",
	},
	{
		"id": "decoy",
		"title": "Decoy",
		"description": "[1] Throw a sound lure",
		"tag": "Defense",
	},
	{
		"id": "sound_wall",
		"title": "Sound Wall",
		"description": "[2] Place a temporary barrier",
		"tag": "Defense",
	},
	{
		"id": "silence_field",
		"title": "Silent Shield",
		"description": "[3] Move silently for a few seconds",
		"tag": "Defense",
	},
	{
		"id": "echo_mine",
		"title": "Echo Mine",
		"description": "[4] Alert, damage and slow enemies",
		"tag": "Defense",
	},
	{"id": "long_echo", "title": "Long Echo", "tag": "Trade-off",
		"description": "+50% sonar reach, alerts nearby enemies"},
	{"id": "ghost_run", "title": "Ghost Run", "tag": "Trade-off",
		"description": "Silent sprint, lose active sonar"},
	{"id": "calm", "title": "Calm Focus", "tag": "Trade-off",
		"description": "Wider breath window, -15% speed"},
	{"id": "passive", "title": "Echo Sense", "tag": "Trade-off",
		"description": "Passive scans, double sonar cooldown"},
]


static func player_color(index: int) -> Color:
	return PLAYER_COLORS[posmod(index, PLAYER_COLORS.size())]


static func base_enemy_count(player_count: int) -> int:
	return 3


static func enemy_count_for_level(player_count: int, level: int) -> int:
	return base_enemy_count(player_count) + int(floor(float(maxi(level - 1, 0)) / 2.0))


static func candidate_count_for_players(player_count: int) -> int:
	if player_count >= 4:
		return 3
	if player_count == 3:
		return 2
	return 1


static func upgrade_by_id(upgrade_id: String) -> Dictionary:
	for upgrade in UPGRADE_POOL:
		if upgrade["id"] == upgrade_id:
			return upgrade.duplicate(true)
	return {}


static func sonar_cooldown(upgrades: Dictionary) -> float:
	var base := maxf(SONAR_COOLDOWN - int(upgrades.get("sonar_cooldown", 0)) * 0.12, 0.34)
	return base * 2.0 if upgrades.has("passive") else base


static func breath_window(upgrades: Dictionary) -> float:
	return 0.35 if upgrades.has("calm") else BREATH_WINDOW
