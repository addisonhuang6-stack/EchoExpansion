# Echo Expansion

A top-down sonar exploration game for 1–4 players, built with Godot 4.7.2. Find three echo nodes on each floor, expand the map and bring the whole team back to the starting room after level ten.

![A sonar pulse reveals a node and a section of the room](preview_sonar.png)

## Play

Import [project.godot](project.godot) in Godot 4.7.2 and press F5. Choose **Solo** for offline play or **Host Game** to start a multiplayer lobby.

| Input | Action |
| --- | --- |
| WASD / Shift | Walk / run |
| Mouse / wheel | Aim / zoom from 55% to 190% |
| Hold Q | Trace a short path toward the nearest available node or the exit |
| Esc | Pause solo play and view controls |
| Space | Send a sonar pulse |
| F | Steady your breathing when the marker enters the green zone |
| E | Use the nearest door, table or node, or revive a teammate |
| Left click / R | Fire / reload |
| 1–4 | Use an unlocked decoy, sound wall, silent shield or echo mine |
| V | Toggle voice chat in multiplayer |

## Reading the dark

On relay levels 3, 6 and 9, activate A, B and C in order. The next marker appears after the current node is active. Hold Q for a short cyan trail through open passages. Open closed doors to restore a blocked route.

Gold A, B and C markers point to the new nodes on each level. Follow the arrows, scan for a way around walls and press E at a marked ring. Activated markers disappear for everyone. Follow the white EXIT marker back to extraction on level ten.

Close objects appear clearly within 30 units and fade away by 82 units. Walls, doors and furniture block this passive view. Each player has a personal 60° sonar sweep. Waves reflect from walls and reveal surfaces, enemies and nodes for two seconds from the first hit.

Sound rings show how far noise travels. The following radii apply on Normal. Walking makes small blue rings (105 units). Running makes larger amber ones (235). Tables produce orange rings (360) and doors produce gold ones (430). Closing a door blocks movement and sonar. Flipping a table makes a louder impact than setting it upright. Gunfire draws enemies across the map.

Base walking speed is 155 units per second. Enemies move at 186 and running reaches 250.

## Difficulty and breathing

Choose a preset before starting Solo or hosting a game. The host sets the difficulty for the whole team.

| Preset | Player HP | Noise radius | Consecutive checks |
| --- | ---: | ---: | ---: |
| Easy (default) | 150 | 65% | 1 |
| Normal | 100 | 100% | 2 |
| Hard | 80 | 120% | 3 |

Noise scaling affects steps, doors, tables, gasps, rescues and node activation. Enemy speed and health stay the same across presets.

Any living enemy within 285 units immediately triggers a breathing check, even while walking or sprinting. When the breathing meter appears, enemies lose your trail and cannot target or hurt you. Press F as the marker crosses the green zone. Protection continues between checks. After the last success, you remain hidden while moving until all enemies leave range. A new encounter starts a fresh sequence. A miss resets the count, breaks protection and produces a gasp.

## The ten-level run

Each level adds a room linked by a 244 × 148 corridor. Nine layouts combine staggered halls, pillars, suites and open living areas. The generator prioritizes two small tables and places additional obstacles where space permits.

Four players vote on three room options, three players choose between two, and smaller teams get one. Everyone picks an individual upgrade. Three enemies appear on the first floor, with one more for every two rooms added. Revive downed teammates within 50 seconds or they must wait for the next level. The run ends if everyone goes down.

![Room selection and personal upgrades](preview_upgrade.png)

## Late-game encounters

Starting at level 2, each floor draws one event. All four occur before the pool refills.

- **Downpour** masks sound with rain and reduces footstep noise radii by 55%.
- **Blackout Alarm** draws enemies toward the first node every eight seconds.
- **Echo Storm** allows up to eight reflections and extends wave travel.
- **Absolute Silence** increases the noise radius of movement, gasps and interactions by 50%.

The extra enemies at levels 3, 5 and 7 are a **Tracker** that follows four seconds of recent noise, a **Devourer** that limits sonar within 340 units, and a **Sleeper** that waits for a sound with a radius of at least 200 units to reach it. Hidden players remain protected.

Trade-offs appear alongside regular upgrades. Long Echo extends active scans by 50% and attracts nearby enemies. Ghost Run silences sprinting and disables active scans. Calm Focus widens the timing window from ±0.21 to ±0.35 seconds and reduces speed by 15%. Echo Sense sends a passive scan every three seconds and doubles active cooldown. Timed auto-selection avoids trade-offs.

## Multiplayer

The host runs the simulation and sends snapshots to clients. Share the LAN code on a local network. For internet play, forward UDP port 7777 to the host and share the public code. Guests choose **Join with Code**.

Voice chat uses 16 kHz mono PCM in 20 ms packets. The first use may prompt for microphone permission. V works during upgrades and while downed. Returning to the menu switches off capture.

## Development

Install matching Godot export templates and use **Project → Export** for Windows or macOS. To import resources and run the smoke tests from a fresh clone:

```sh
godot --headless --path . --import
godot --headless --path . --script res://tests/simulation_smoke.gd
```

The suite checks room codes, player scaling, rescue, audio processing, sonar reflections, visibility, interaction, corridor access and the full campaign.

See [Steam integration plans](STEAM_INTEGRATION.md) and [floor plan references](FLOORPLAN_REFERENCES.md).

## License

[MIT](LICENSE) © 2026 addisonhuang6-stack
