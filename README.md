# SideMap

Feeds the SideMap app (github.com/slgoodrich-dev/SideMapApp), which draws your map on a side monitor while the game stays fullscreen. For the WoW: Forever client.

## Use

The addon draws a strip of colored blocks along the top edge of the screen (1,456 x 4 px, from the top left), ten times a second. The app reads it off the screen. Nothing goes back into the game.

- `/sidemap`: strip on or off. Off, the app loses you.
- `/sidemap info`: what the strip is sending.
- `/sidemap unexplored`: the app shows unexplored land too, shaded. Game's map only; OpenMap has its own setting.
- `/sidemap questie`, `/sidemap handynotes` (or `hn`), `/sidemap openmap`: switch each off in the app, as if it weren't installed. On by default.

Settings are saved for the account. Alt+Z doesn't hide the strip.

## What it pins

- Questie's pins as its world map shows them, townsfolk included, with your icon choices.
- Blizzard's quest marker where Questie has no pin for a quest, by Questie's hide rules. With Questie off, for every quest.
- HandyNotes: the plugins you have on in HandyNotes, with their tooltips.
- Flight points (gray until learned), your map pin, your corpse.

## What the strip sends

364 blocks of 4x4 px: 4 sync (white, black, white, black), 4 grays (0, 85, 170, 255), then 356 data blocks at 2 bits per color channel, 267 bytes:

| Byte | |
|---|---|
| 0 | version (8) |
| 1 | counter |
| 2-3 | your map |
| 4-7 | x, y (0 to 65535) |
| 8 | facing, in 256ths of a turn |
| 9 | flags: 1 combat, 2 dead, 4 instance, 8 no position, 16 position hidden, 32 no facing, 64 no Questie, 128 no OpenMap |
| 10-264 | five slots of 51 bytes |
| 265-266 | Fletcher checksum, both sums |

Each slot is about one map:

| Byte | |
|---|---|
| 0-1 | map |
| 2 | pin set: random at load, +1 when the pins change |
| 3-4 | first pin's index; 65535: text in place of pins |
| 5-6 | pins in the set, up to 1,000 |
| 7-30 | three pins of 8 bytes (x, y, icon with overlay in the top 2 bits, color 5-6-5, tip number), or 24 bytes of text |
| 31-34 | tip number, tips in the set (up to 255), where the piece starts (a multiple of 8, +4 if it holds the end), stamp |
| 35-50 | 16 bytes of text |

Order: your map's pins and changed tips, then the lists below, then your map's other tips, then other maps with something new. Then your map every other slot and the rest in turn.

Icons: 1-24 Questie's, 31 your corpse, 32-61 a picture (number: icon - 32 + 30 x overlay), 62 and 63 Blizzard's marker, unfinished and finished. Questie's overlay: 1 bag, 2 cog.

A tip is a quest and its progress, a HandyNotes tooltip, or a name. At most 240 bytes.

Lists, sent as the tips of a map with no pins:

- 65535: Questie's icon choices, `<type> <file>`.
- 65534: pictures by number: `q:` Questie icon, `g:` game texture, `f:` file ID, `a:` atlas, `h:` HandyNotes picture. Numbers never change; kept in SideMapDB.
- 65533: `level <n>`, `fishing <n>`, `unexplored 1`; `doors 1` and `travel 1` while a HandyNotes plugin you have on shows dungeon doors (DungeonRaidLocations, WoW Forever), or boats, zeppelins, trams and portals (Traveler).
- 65532: explored pieces, `<map> <w.h.x.y> ...` in base 36.
- 65531: the dungeon you're in, from ForeverDungeonJournal's map of it: `dungeon <name>`, `start <floor>`, per floor `floor <n> tiles <stem>` (the game's `<stem>1` to `12`) or `floor <n> picture <right> <bottom> <path>`, `patch <n> <x0> <y0> <x1> <y1> <alpha> <path>`, `boss <n> <x> <y> <picture> <name>` (the journal's portrait for it, a path with no ending, or `-` where it only draws one live), `entrance <n> <x> <y>`. Places are shares of the 3:2 floor. Empty out of one.

HandyNotes picture: `h:<scale>;<layer>;...`, each layer `<file>,<left>,<right>,<top>,<bottom>,<rrggbbaa>,<size>,<n|r|a>` (as is, round, glow).

## Limits

- No position in instances.
- The strip has to be visible, and the screen at least 1,456 px wide.
- Over 1,000 pins on a map, the busiest objectives are thinned. Past 255 tips, the rest lose theirs.

## Install

Unzip the release into `World of Warcraft\_forever_\Interface\AddOns`. From the repo: run `install.sh`, then `/reload` in game.

## Tests

From the addon folder: `lua tests/harness.lua`

## Release

1. Bump `## Version` in `SideMap.toc`. Commit and push.
2. Tag it, with what changed as the message, and push the tag: `git tag -a v0.2.0 -m "What changed"`, then `git push origin v0.2.0`.

The Release workflow (`.github/workflows/release.yml`) checks the tag matches the version, runs the tests, zips the addon and publishes a release with the tag's message as its notes. Run it by hand (Actions, Release, Run workflow) to zip without releasing; the zip is kept on the run.

A change to the strip's layout (`VERSION` in `SideMap.lua`) needs a release of both this and the app together, and both notes say to update both.

## License

MIT
