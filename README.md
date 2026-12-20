# Standard Procedures – TrenchBroom Map Kit

Make custom maps for **Standard Procedures** in [TrenchBroom](https://trenchbroom.github.io/), the same way
the game's developers build theirs, and play them with the **Custom Map Loader** mod.

The kit is a starting point: a TrenchBroom game profile, entity definitions, a starter map and
documentation. It contains **no game assets**. Textures and models come from your own decompiled copy of
the game.

## Features

- **The developers' own TrenchBroom setup:** same game profile, textures, 448 props and brush entities.
- **Gameplay entities** named after the game's own objects: team and random spawnpoints, hostage /
  duffel / wallet spawns and drop-offs, VIP phones, security and overview cameras, lamps, ambient sounds,
  and weapon / item spawners that respawn every round.
- **A starter map:** floor, 8 spawnpoints per team, overview camera and a lamp.
- **Two ways to make maps:**
  - **`.map` maps:** TrenchBroom only. The loader builds them when the level loads, using only the
    game's own resources, so they look and play like the built-in maps.
  - **`.pck` maps:** draw the geometry in TrenchBroom, finish the level in Godot with anything you like
    (your own models, textures, sounds, shaders, baked occlusion), and export it as a pack.
- **Multiplayer-safe:** the loader keeps every player's map list in sync and sends players who are
  missing a map back to the menu with an explanation instead of loading the wrong one.

## Requirements

- [Standard Procedures](https://store.steampowered.com/) with the **Custom Map Loader** mod installed
- [TrenchBroom](https://trenchbroom.github.io/) 2025.x or newer
- [GDRE Tools](https://github.com/GDRETools/gdsdecomp) to decompile the game into a Godot project
  (made with v2.7.4)
- For `.pck` maps only: the [Godot editor](https://godotengine.org/), the same version as the game

## Quick start

1. **Install the mod:** get the [Custom Map Loader](https://www.nexusmods.com/standardprocedures/mods/48)
   from Nexus Mods and follow its install instructions.
2. **Decompile the game:** in GDRE Tools, use *RE Tools > Recover project...* on
   `steamapps\common\Standard Procedures\Standard_Procedures.pck` (Full Recovery) into an empty folder.
3. **Install the profile:** copy `TrenchBroom\games\Standard Procedures\` into
   `%APPDATA%\TrenchBroom\games\`.
4. **Point TrenchBroom at the game:** *Preferences > Games > Standard Procedures*, and set
   *Game Path* to your decompiled project folder (the one containing `project.godot`).
5. **Make a map:** *New map > Standard Procedures > Valve*.
6. **Play it:** save it as `<game folder>\CustomMaps\my_map\my_map.map`, start the game and host a lobby.

## Documentation

| File | What it covers |
|---|---|
| [`MAPPING_GUIDE.md`](MAPPING_GUIDE.md) | Making `.map` maps: setup, units, every entity, `map.json`, game modes, testing |
| [`PCK_MAP_GUIDE.md`](PCK_MAP_GUIDE.md) | Making `.pck` maps: TrenchBroom geometry finished and exported in Godot |
| [`HOW_THE_KIT_WORKS.md`](HOW_THE_KIT_WORKS.md) | How the profile, entity files and the `.map` pipeline fit together |
| [`CONVERSION_PROMPTS.md`](CONVERSION_PROMPTS.md) | AI-agent prompts for converting maps made for older loaders |

## Kit contents

```
├── README.md
├── MAPPING_GUIDE.md
├── PCK_MAP_GUIDE.md
├── HOW_THE_KIT_WORKS.md
├── CONVERSION_PROMPTS.md
└── TrenchBroom/games/Standard Procedures/
    ├── GameConfig.cfg           the developers' TrenchBroom profile (+ CustomMapLoader.fgd)
    ├── StandardProcedures.fgd   the game's entity definitions
    ├── CustomMapLoader.fgd      spawnpoints, objectives, cameras, lights, sounds, object spawners
    └── initial_valve.map        starter map
```

## Safety

`.map` maps are plain data. `.pck` maps can contain scripts that run on your computer, so only install
packs from people you trust.

## Credits

- The game's developers, for Standard Procedures and its TrenchBroom / func_godot setup
- Ckyrus, for the original `.map` loader this builds on
- [func_godot](https://github.com/func-godot/func_godot_plugin), the TrenchBroom importer the game uses

This is a fan-made project and isn't affiliated with or endorsed by the developers of Standard Procedures.
