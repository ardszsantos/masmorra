# Pull requests

Every pull request description is an update log: a raw list of what changed. Use the template in `.github/pull_request_template.md`, which GitHub fills in automatically.

## Before opening

1. Bring `main` into your branch: `git pull origin main`. A plain `git pull` only updates your own branch and leaves out what was merged into `main`.
2. Open Godot once so changed assets are reimported, and check that the project starts.
3. Do not commit builds or generated output: `apk/`, `.godot/`, and test logs or captures.

## Writing the description

- One change per line, in the form `- Area: change`.
- State what changed, not why or how. No paragraphs, reasons, or implementation notes.
- Use present-tense, short entries: `- Enemies: Corvo Pombo enemy`, not `- I added a new enemy because...`.
- Put each entry in one section: **Added** (new things), **Changed** (existing things that behave or look different), **Removed** (things that no longer exist), **Fixed** (bugs that no longer happen).
- Delete empty sections.
- List every player-visible change, including art swaps, balance values, and UI text.
- Group related files into one entry. Do not list files one by one.

## Areas

| Area | Covers |
| --- | --- |
| Gameplay | Run flow, health, economy, consumables, checkpoints |
| Enemies | Enemy types, behavior, spawning |
| Abilities | Character moves and gestures |
| Upgrades | Passive upgrades and their effects |
| Rooms | Room generation, exits, transitions, piece libraries |
| UI | Menus, HUD, minimap |
| Art | Sprites, tiles, shaders, visual effects |
| Tools | RoomBuilder and other project tools |
| Build | Export presets, project settings |
| Tests | Test scripts |
| Docs | README, AGENTS.md, docs/ |

## Example

```markdown
## Added

- Enemies: Corvo Pombo enemy
- UI: Consumable slots HUD

## Changed

- Art: Floor, wall and corner tiles

## Removed

- UI: On-screen reward guides
```
