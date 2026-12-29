# SP Map Tools

A Godot editor plugin for `.pck` maps. It turns a TrenchBroom `.map` into a ready map folder with one menu
item, and keeps the level scene and the `.map` in step afterwards, in both directions: edit in TrenchBroom and
sync, or move things in Godot and write them back.

`FuncGodotMap` builds the brushes and props. This plugin places the kit's gameplay entities
(`CustomMapLoader.fgd`): spawnpoints, objectives, cameras, phones, objects, doors, lights and sounds. They
end up where the Custom Map Loader puts them when the same `.map` is played.

## Install

1. Copy `addons/sp_map_tools/` into your Godot project (the decompiled game), next to `addons/func_godot/`.
   If you have the older `addons/spml_map_sync/`, disable that plugin and delete its folder.
2. *Project > Project Settings > Plugins*: enable **SP Map Tools**.

## Use

Everything is in the **SP Map** dock (top right of the editor). Reports open in the **SP Map report** panel at
the bottom; click a blue line there to move the 3D view to that place.

| Button | What it does |
|---|---|
| **New Godot map from .map...** | Makes a new map folder from the template, builds the brushes and props, syncs the entities, bakes the occluder, saves and opens the scene |
| **Sync Godot map <- .map** | Syncs the level scene you have open with its `.map`: entities, brushes, props and occluder. Asks for the `.map` the first time |
| **Write Godot map -> .map...** | The other way: writes the spawns, objectives, cameras, objects, doors, lights and sounds you changed in Godot back to the `.map`. Shows the changes first |
| **Check Godot map** | Tests the level scene you have open: can players get everywhere, do the security cameras see them, and which team gets where first? Takes a few seconds and changes nothing |
| **Clear check colours** | Removes the colours the check puts in the 3D view |
| **Edit map.json** | Opens the **Map settings** dock: a form for the loader's `map.json`, shown in the 3D view |
| **Save thumbnail from 3D view...** | Saves the middle square of the 3D view as the map's 64 x 64 picture |
| **Export Godot map as .pck...** | Packs the open map into a `.pck` file that you choose the place for |
| **Textured props Godot -> TrenchBroom...** | Gives the prop models in TrenchBroom the textures and colours they have in the game |

### Textured props Godot -> TrenchBroom

The game sets most prop materials in its scenes, not in the models TrenchBroom shows, so many props look
untextured there. Press the button, then TrenchBroom's `games/Standard Procedures` folder, and restart
TrenchBroom. It is also useful if you only make `.map` maps.

- TrenchBroom's **Game Path** must be the project you ran it in.
- The textured copies go in `res://tb_preview/`, which Godot neither imports nor exports. They contain game
  assets, so don't share them.
- The installed `.fgd` files are pointed at the copies; the originals are kept as `.fgd.bak`.
- Run it again after a game update or after reinstalling the kit's TrenchBroom profile.

### New Godot map from .map

Picking `yard.map` makes:

```
yard/
├── yard.tscn               the level, built and synced
├── yard_REF.tres           LevelReference: name, level path and thumbnail filled in
├── yard_environment.tres   this map's own environment
├── yard.png                thumbnail
├── yard.occ                baked occluder
└── yard.map                a copy of your .map
```

- An existing folder is never touched. Delete or rename it to start over. Creating a map can't be undone
  with Ctrl+Z; delete the folder instead.
- `is_vip` is turned on when the map has at least 6 phones, 2 of them usable as spawns. The other mode
  settings come from the template.
- func_godot prints `No entity definition found for "bandit_spawnpoint"` and similar while building. That's
  expected: this plugin places those entities.

### The template

New maps are always made in `res://CustomMaps/`, apart from the game's own levels. The template is the first of
these that exists:

1. the folder in *Project Settings > SP Map Tools > Template Folder*
2. `res://modding/custom_levels/TemplateMap`
3. `res://levels/maps/template`
4. the plugin's own basic template

A template is an ordinary map folder: one level scene made from `res://levels/level.tscn` with a
`FuncGodotMap` and a `WorldEnvironment` under `map`, a LevelReference, and anything else you want in every
map. Files named after the scene are renamed after the map (`template_REF.tres` becomes `yard_REF.tres`),
and references between the template's files point at the new copies.

Don't export your template folder with a map: the game would list it as a map.

### Sync Godot map <- .map

Keep editing your original `.map`. **Sync Godot map <- .map** updates the copy in the map folder, syncs the entities,
rebuilds the brushes and props if the `.map` changed, and bakes the occluder. Then save the scene.

A rebuild replaces everything under `FuncGodotMap`, like **Build Map** does, so changes made to those nodes
are lost. Put your own meshes in `map/objects`. If the tool sees nodes you added under `FuncGodotMap`, it
doesn't rebuild and lists them. It can't tell when their names start with `entity_`, `group_` or `layer_`,
like those of duplicated props.

In a scene that wasn't made with **New Godot map**, the brushes are only rebuilt if `FuncGodotMap` builds the
`.map` you sync, or an identical copy. The report says so if it doesn't.

If you edited the copy instead, it's used and not replaced. If both changed, neither is replaced and the
report says which one was used.

The report starts with the scene and `.map` it used. If you moved the `.map` or picked the wrong one, press
**Use a different .map...** there.

Undo reverts the entity sync, but not the rebuild or the occluder file. Save the scene to keep it.

If you changed synced things in Godot and didn't write them to the `.map`, a sync puts them back where the
`.map` has them. The report lists what it undid; press Ctrl+Z to get it back.

### Write Godot map -> .map

Move, turn, copy, add or delete the things in the table under *What goes where*, or change their settings, and
write them to the `.map`. So you can place things in Godot and still have a `.map` version of the map.

1. You get a list of the changes. Nothing is written until you press **Write to .map**.
2. The version from before is kept as `<name>.map.bak`. Only the changed entities are edited; brushes and
   everything else stay as they are.
3. The scene is synced, which also brings in anything new from TrenchBroom. Save the scene.

**If the `.map` is open in TrenchBroom**, save it there before you write, and open it again afterwards.
TrenchBroom would otherwise save its old version over the changes.

- It writes to the `.map` that **Sync Godot map <- .map** uses. **Use a different .map...** picks another one, or makes a
  new one if you type a new name. A new `.map` has the entities, but no brushes.
- Only nodes in the places from the table are written. A door you want in the `.map` goes in `map/doors`, a lamp in
  `map/lights/marker_lights`, a sound in `map/ambience`, an object under a respawner in `map/respawners`.
  Doors, phones and respawners in other places are listed as not written.
- What is written: position, rotation, camera name, lamp colour, brightness, range and shadows, sound file, volume
  and distance, door type, object, respawner group, "all or one random", and whether a phone is a spawn.
- **Not written:** brushes, meshes, and the props under `FuncGodotMap`. Change those in TrenchBroom.
- If you changed something in Godot and the same thing also changed in the `.map`, it's listed and not written, and the
  scene isn't synced. **Sync Godot map <- .map** then takes the `.map`'s version.
- A deleted node's entity is deleted from the `.map` too. If an extra slot repeats that position (see *Rules*), it
  still counts as there; delete that one as well.
- The first time with a scene from an older version of this plugin, nodes and entities are matched by position,
  and nothing is deleted from the `.map`.

### Occluder

Every sync bakes `map/OccluderInstance3D` from the level as it is then, replacing the `.occ` it had. It uses
the node's bake mask and simplification distance and gives the same result as Godot's **Bake Occluders**
button, minus the things that would wrongly keep hiding what's behind them: movable objects, door leaves and
see-through shaders. After moving walls or static props by hand, sync again.

### Export Godot map as .pck

Pick where to save the file. The scene is saved, then the level's folder, and what it uses from elsewhere in the
project, is packed into the `.pck`. The `.map` is left out.

Files the game already has are left out too, if the game is in the usual Steam folder. If it isn't, the report
says so: that pack holds game assets, so don't share it.

To play it, put the `.pck` in the game's `CustomMaps` folder.

### Map settings (map.json)

A form for the file the Custom Map Loader reads next to a map: name, description, modes, download link, time,
date, lighting and the lighting presets offered in the lobby. **Open...** edits an existing file and keeps settings the
form doesn't show; **Save** keeps the version from before as `map.json.bak`.

- **Start from a ready-made look:** Day, Sunset, Overcast, Fog, Night or Red sky. It replaces the lighting and
  time of the preset you're editing; the sun's direction and shadow distance stay.
- A ticked setting is written to the file. Unticked ones show what the chosen base environment has.
- **Lighting presets:** the first is the map as it is. The others get their own look when you change them.
- **Show in the 3D view** previews on the open level, as a `.map` map (built-in environment and the loader's
  sun) or as a `.pck` map (the scene's own look, changed by the chosen preset). Nothing in the scene changes.

The preview uses copies of the loader's lighting code (`loader_*.gd`), so change both together. It isn't the
game: lamps, occlusion and your graphics settings can make it look different there.

### Save thumbnail from 3D view

Fly to the view you want and press the button. What's in the middle square of the 3D view is saved at 64 x 64,
without grid, icons, gizmos or check colours. With **Show in the 3D view** on in Map settings, it gets that look.

The file name offered is the thumbnail a map made by this plugin already uses, `<map>.png` in its folder. For a
`.map` map, save it as `thumbnail.png` next to the `.map`.

### Check Godot map

Sync first, then check. It reads the collision in the scene, so meshes and props you added in Godot count too
(their collision shapes; not CSG nodes and GridMaps). Positions in the report are TrenchBroom's.

**Walking.** A player-sized body walks from the spawns over every 25 cm of floor, with steps up to 20 units and
doors open. The report lists:

- `NO WAY`: a spawn, phone or objective that can't be reached on foot
- `NO ROOM`: one where a player can't stand
- `one way`: one that needs a drop, or that you can't walk back to
- places you can fall into but not walk out of. That can be on purpose, like the street below a roof map

**Cameras.** Spectators get the camera that is nearest to a player and has a clear line to their head, and the
game turns it to them. So move a camera rather than turning it. A view is *poor* when most of the body is
hidden, the player is over 20 m away, or the camera looks almost straight down. Up to 5% of the floor out of
view and 20% poor is a good aim, but it's advice: some of the game's own maps don't reach it. If more than a few
percent isn't in good view, the report suggests places for more cameras. Look at each one before you use it.

**Faults.** Brushes are read from the `.map`, prop shapes from the built scene. Only places a player can get
near are listed, the 8 worst of each kind, with orange posts in the 3D view:

| Line | Meaning |
|---|---|
| `SETUP` | Fewer than 4 spawns a team, an objective without its drop-off, no cameras, 1-5 phones |
| `TRIP` | A solid thing 3-26 units high standing in the open |
| `CLIP` | A prop more than 4 units into a brush or another prop |
| `HANGING`, `LOOSE` | Brushes joined to nothing that leads to the ground (16 units or more off, or less) |
| `FLOATING` | A prop off its floor, its wall (radiators, fuse boxes, signs) or its ceiling (lamps) |
| `FLICKER` | Two faces with different textures in the same plane, or less than 2 units apart |

Some of these can be on purpose. Look before you change anything.

**Teams.** How far the police and the bandits have to walk, and who is first where. Less than 4 m apart is a tie.

- *Hostage, TDM, Skirmish:* measured from everywhere a team can be behind its setup barriers, because that is where
  it can wait for the round to start. You get a warning if the barriers don't keep the teams apart. For the hostage
  and the cash you also see how far the drop-off is from there. In the game's own maps the hostage and the cash
  drop-off are behind the bandits' barriers, the cash and the hostage drop-off behind the police's.
- *VIP:* the team spawnpoints aren't used. Bandits start at a random phone and police at one of the two furthest from
  it, so the report goes through all possible starts and counts who is closer to the first phone. The boss can't run
  as fast as the others, so a tie is a small advantage for the police.

**Show team colours** in the report switches the 3D view from the cameras to the teams, and back.

| Colour in the 3D view | Meaning |
|---|---|
| Green, yellow, red floor | good, poor, no camera view |
| Purple floor | you can get in but not out |
| Pink pillar | can't be reached |
| Orange post | a fault |
| Blue cube | suggested camera |
| Team colours: blue, red, yellow floor | police first, bandits first, a tie |
| Team colours: green pillar | hostage, cash or drop-off |

The colours are never saved. They go away with **Clear check colours**, the next sync, or closing the scene.

Not checked: jumping, climbing and vaulting; dropping down doesn't count as a way for the teams; movable objects in the way; invisible (clip) brushes count as
hiding a player.

## What goes where

| Kit entity | In the scene |
|---|---|
| `bandit_spawnpoint`, `police_spawnpoint`, `random_spawnpoint` | The children of `bandit_spawnpoints`, `police_spawnpoints`, `random_spawnpoints`; more are added if needed |
| `hostage_spawnpoint`, `duffel_spawnpoint`, `wallet_spawnpoint` | The node `Level.hostage_spawnpoint` etc. points to, or a new `map/hostage_spawnpoint` etc. |
| `hostage_depot`, `duffel_depot` | The node `Level.hostage_depot` / `duffel_depot` points to, or a new `map/hostage_depot` / `map/duffel_depot` |
| `level_camera` | `level_camera_base` |
| `security_camera` | `security_cameras/<camera_name>` (or `camera_1`, `camera_2`...) |
| `capture_point` | `map/capture_points/capture_point_N`, and `Level.vip_capture_points` |
| `object_spawn` | `map/respawners/<respawner group>/<object>_N` |
| `door` | `map/doors/door_N` |
| `light` | `map/lights/marker_lights/light_N` |
| `ambient_sound` | `map/ambience/ambient_sound_N` (restarts when it finishes) |

Scenes synced with the first version keep their `spml_*` node names and still update.

## Rules

- **Nodes are never removed.** Extra slots reuse the map's positions in turn, for example the template's 8
  bandit spawnpoints with 5 `bandit_spawnpoint` entities.
- **A node keeps its entity between syncs**, as long as that entity is unchanged in the `.map`. The rest are filled in
  map order, so which node gets which position can change. This includes phones, doors, lights and sounds you add by hand inside the groups above; keep your own ones
  outside them (for example directly under `map/lights`).
- **The loader's fallbacks apply.** With no police spawns the police use the bandit spawns, and the other
  way round. With no random spawns, all team spawns are used.
- **Several hostage or duffel spots:** a small node, `objective_randomizer`, picks one every round, like the
  loader. Its script is saved inside the scene, so there's nothing extra to export.

Maps with the old SP Map Loader 1.0.0 names (`sp_bandit_spawn` and so on) sync and check like the others.
Their entities keep those names when you write back.

## Not handled

- `func_tdm_barrier` needs the loader's entity definition, so it's reported and skipped. Use
  `func_setup_barrier`.
- `map.json` only applies to `.map` maps. Set the environment, sun and date in your scene.

## Without the editor

```
godot --headless --path <project> -s res://addons/sp_map_tools/sync_cli.gd -- <file.map> <level.tscn> [--out <other.tscn>] [--write-back] [--dry-run]
```

`--write-back` first writes the scene's changes to the `.map`. This only syncs an existing scene. New maps and occluders need the editor.
