# SideMap

Feeds the SideMap app, which draws your map on a side monitor while the game stays fullscreen. For the WoW: Forever client.

## Use

The addon draws a thin strip of colored blocks along the top edge, in the top left corner, ten times a second. The SideMap app (`SideMapApp`, Windows) reads the strip off the screen and draws the map with your arrow, Questie's pins on every map, and the quest each pin belongs to when you hover it. Nothing goes from the app back into the game.

- `/sidemap` hides or shows the strip. While it's hidden, the app loses you.
- `/sidemap info` prints what the strip is sending: map, position, facing, flags, your map's pins and tips, and how many pins there are on how many maps.

Alt+Z doesn't hide the strip.

## What the strip sends

91 blocks, each 4x4 physical pixels (364 px across):

- 4 sync blocks: white, black, white, black.
- 4 calibration grays: 0, 85, 170, 255.
- 83 data blocks, 2 bits per color channel. They carry 62 bytes, plus 2 zero bits:
  - version (5)
  - a counter
  - your map ID (2 bytes)
  - x and y (2 bytes each, 0 to 65535)
  - facing (256ths of a turn)
  - flags
  - the map this update's pins are on (2 bytes): yours or any other
  - that map's pin set number, index of the first pin here (2 bytes), pins in the set (2 bytes)
  - three pins, 8 bytes each: x (2), y (2), Questie's icon number with the overlay in the top 2 bits, color as 5-6-5 bits, tip number
  - tip header: tip number, tips in the set, part number and part count (4 bits each), stamp
  - 16 bytes of tip text, UTF-8, the last part padded with zeros
  - a Fletcher-style checksum

Every map Questie has pins on gets its own pin set, so the app can show other zones too. Each update is about one map: your map while it has something new (a new set, a changed tip), then any other map with something new, one at a time; with nothing new anywhere, your map every other update and the other maps in turn. A map you walk into is sent whole again first.

The pins go round three at a time, so your map's 60 pins take 2 seconds to arrive, and every map's pins come within a minute or two. Your map's pins are reread every half second, every map's every 2 seconds. Blizzard's markers on other maps are asked for 4 maps at a time. A map whose pins are all gone gets an empty set, so the app clears it.

A map carries up to 1000 pins and 255 tips. The Barrens alone has over 255 pins: two loot objectives there have about 100 spots each. Over 1000, the busiest objectives are thinned evenly through their spots, so no quest loses its pins. Over 255 tips, the quests past the 255th by key lose theirs.

Each pin points at a tip: its quest's name, then a line break and its progress line for an objective, like "1/10 Boar Meat". The progress line is the game's own, or Questie's count and description when the game has none. All the spots of one objective share a tip. Tips go 16 bytes per update, round and round; when one changes, it goes next, with a new stamp. So progress reaches the app within a second, and after a zone change a busy map's tips take 5 to 10 seconds. A tip is at most 240 bytes, cut between letters.

Flags: 1 in combat, 2 dead, 4 in an instance, 8 no position, 16 position hidden by the game, 32 no facing, 64 Questie not found.

Pin icons are Questie's `ICON_TYPE` numbers (1-24). 31 is your corpse while you're a ghost: where the game says it is, on your map or one that holds it (then on the zone at that spot), or else where you died. Picture pins (32-61) also carry the flight points the game lists on each map (C_TaxiMap.GetTaxiNodesForMap; your faction's and the neutral ones, gray when not learned) and your map pin (C_Map.GetUserWaypoint), with the game's atlas pictures: the one the game names for each flight point (`flightmaster` when it names none), as EllesmereUI's Map Markers draws them, and `waypoint-mappin-untracked`. Test points ("zz" names) and points off the map are left out. A flight point the game itself calls undiscovered is unlearned too. Learned is what this character's flight masters have listed (TAXIMAP_OPENED; kept in SideMapCharDB): Forever's own "undiscovered" flag lists every flight point as found, as OpenMap found. 32-61 are Questie's townsfolk pins (the vendors, trainers and so on switched on in Questie's map menu, from `QuestieMap.manualFrames`), each with picture number n - 32. Those pictures go out like the icon choices, under map number 65534, one tip each in order: `q:<name>` from Questie's Icons folder, `g:<path>` a game texture, `f:<id>` a game file. Up to 30 pictures; a townsfolk tip is the name, then the role ("Doras", "Wind Rider Master"). 62 and 63 are Blizzard's marker for an unfinished and a finished quest. Blizzard's marker goes only where Questie has no pins for the quest on that map, shown or hidden, and only for a quest Questie shows at all: with Questie's "Hide icons of untracked quests" on, an untracked quest gets no marker either. The addon asks Questie with its own read-only check, `QuestieQuest:ShouldShowQuestNotes`.

Your Questie options can swap the picture for each kind of pin (dots for objectives, say). The addon reads Questie's choices (`Questie.usedIcons`) on each full reread and sends them as if they were a map's tips, under map number 65535: one tip per pin type, `<type> <file>`, like `1 node`. Only pictures from Questie's Icons folder are sent; for any other the app keeps the default. Overlays: 1 a bag (started by an item), 2 a cog (started by an object).

Two more lists go out the same way on each full reread. Under 65533: your level and Fishing rank, `level 23` and `fishing 150` (none without Fishing; the rank by `C_SkillInfo.GetSkillLineInfoByID(356)`, or the skill lines on older clients), for the app's zone levels and fishing on hover. Under 65532: the pieces of each zone's map you've explored (`C_MapExplorationInfo.GetExploredMapTextures`), one tip a zone, `<map> <piece> ...`, each piece its width, height and place on the zone's art in base 36 (`3k.3k.cw.x` is 128, 128, 464, 33); a zone with none explored is just its number, and a long one runs over several tips. They're read again only when the game says you've explored somewhere (MAP_EXPLORATION_UPDATED). The app shades the rest.

## Limits

- Inside instances the game gives no position, so the app shows that you're in an instance.
- The strip has to be visible. Loading screens and full-screen cinematics hide it, and the app marks the map as stale.
- Colors arrive up to 8 off on Forever, which is why it uses only four levels per channel.

## Install

Run `install.sh`, then `/reload` in game. It also removes `SideMapProbe`, the strip test's addon, which draws in the same corner.

## Tests

From the addon folder: `lua tests/harness.lua`

## License

MIT
