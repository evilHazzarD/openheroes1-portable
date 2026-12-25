# OpenHeroes1

> This project is a fork of [sonchau-dev/openheroes1](https://github.com/sonchau-dev/openheroes1).
> Credit for the original project goes to its authors.

What this fork adds:

- **Android and iOS/iPadOS**: an ARM64 APK with the game data built in, and
  an installable web app for iPhone and iPad (see the
  [Android](docs/android.md) and [iOS](docs/ios.md) guides).
- **Widescreen support** for modern wide displays.
- **Random map generator**: new maps from templates, with zones, guarded
  passages, towns, treasures and scenery learned from the original
  scenarios (see [Random maps](#random-maps)).
- **Touch controls**: drag to scroll the map, tap to select, and hold for
  the right-click information, on phones, tablets and touchscreens.
- **Web version**: play in the browser, or install it as a web app.
- **Converter**: picks up your copy of the game in the browser and makes an
  application for your platform (Windows, Linux, macOS, Android) with the
  game data built in. Nothing is uploaded.

**[Open the web converter](https://evilhazzard.github.io/openheroes1-portable/)**

A reimplementation of **Heroes of Might and Magic I** (1995) in Godot.

**Supported version: Godot 4.8** (the Standard build, not .NET).

![The adventure map at the start of the Knight campaign's first scenario, Gateway](docs/screenshot.png)

Playable modes: Standard scenarios, the four original campaigns, local 2 to 4
player hot seat, and two-player network play over IP.

## Random maps

New Game → click the scenario name → **Random Map...** (the first line of the
list) opens the generator. Click a line to change it and right-click to go
back. You can also use the arrow keys, and type digits on the seed line.

- **Template**: the layout of zones and the guarded ways between them.
  Choose Classic (a ring of starts around treasure zones) or one of 16 more
  (duel, ring, star, labyrinth, treasury...).
- **Players**: 2 to 4.
- **Size**: Small 36×36, Medium 54×54 or Large 72×72.
- **Water**: none, lakes (a few in each zone with room for them, never
  cutting it in two), a coast with lakes, or sea. Sea maps are about 45%
  water, as the standard scenarios are: each player starts on a land of
  their own, with no passage to another player's land, and most of the other
  zones are islands; all of them are reached by boat;
  towns on the shore with room for a shipyard, and buoys, whirlpools,
  shipwrecks and lighthouses.
- **Monsters**: weak, normal or strong guards.
- **Seed**: the map's number. The same settings and seed make the same map.

**OKAY** makes the map and selects it. Generated maps sit at the top of the
scenario list; select one and press the cross (or the Delete key) to remove
it. They are saved in the
game's user data folder (`random_maps/`), and saved games that use them
load like any other scenario. In network play the host's map, random or
not, is sent to the other player when the game starts, so they do not need
a copy.

The generator works in these steps:

1. Lay zones out from the template.
2. Wall the zones off.
3. Join them with passages, each with a guard.
4. Place the towns, then mines, dwellings and treasures by each zone's riches.
5. Route paths to everything and guard the valuables.
6. Close the walls with scenery.
7. Check that every town is reachable and that no start zone can be left
   without a fight.

A map that fails a check is made again from another seed. A large map takes
about five seconds.

**Terrain.** Terrains are mixed as the original scenarios mix them: mostly
grass, with dirt patches and one to three other terrains per map. One zone's
ground spills over the wall into its neighbour's, so terrains meet on open
ground, not under the scenery. The border tiles are picked from those the
scenarios use for each shape. Shapes those tiles cannot draw are smoothed
away.

**Scenery.** The generator learns from the scenarios which scenery tiles
stand next to which. It then draws the walls between zones, and blobs of
range and grove inside the zones, tile by tile with wave function collapse.
So mountains and forests join into ranges, and every seam is one a scenario
has. The learned tiles include a range's walkable edges: the foot of a
mountain, the trunks along a forest's edge, the crowns above. So a range is
ringed by them as in the scenarios. Scenery covers about half the land, as it
does in the scenarios. About a third of the land is scenery you can walk over,
and about a sixth is blocked by it. A wall stays closed: a tile you could
walk over in the scenarios is opened only where that joins no zone to
another. Every blocked cell shows scenery, so there are no invisible walls.

Each stretch of wall is one range, mountains or forest, in each terrain's
share from the scenarios. On desert and lava, trees grow only within the
ranges. The same piece is not repeated in rows. No mountain piece stands
alone, and the same whole hill or grove comes at most four times per map.
Where a stretch cannot be drawn, whole masses lifted off the scenarios fill
in. Sawmills get a forest beside them and ore mines a range. Open ground left
bare (by a town, most often) now and then gets a rock, a bush or a lone tree,
or flowers and stones by the ways.

Objects come at the standard scenarios' density, type by type, counted from
the converted maps. That includes windmills, watermills, oases, genie lamps,
stone liths and signposts. Most mines have monsters at their entrance: weak ones
at wood and ore mines (some of which, in the weaker zones, stand unguarded as
a third of the scenarios' mines do), stronger ones at the rare resources, and
the strongest at gold. Guard strength follows the scenarios' mix: mostly
weak and middling, few of the strongest. Small maps get a step weaker
strongest guards and a little less in each zone, as their zones are small. All scenery (mountains, trees, decals, dwelling buildings) and the
tile neighbourhoods are learned from the scenarios converted from your own
copy of the game. Nothing of the original is carried in the project.

Templates are plain text files; `data/rmg/templates.json` holds the
shipped ones. Put your own `.txt` templates in `random_maps/templates/` in the
user data folder. HOMM1 has four players at most, so variants for more are
skipped. To test the generator over every template:
`godot --headless --path . --script tools/rmg_smoke.gd`.

## Play or generate a build

[Open the web converter](https://evilhazzard.github.io/openheroes1-portable/).
The converter packages your copy of HoMM1 entirely in your
browser, without uploading your files or requiring you to install Godot.

1. Click **Choose HOMM1 folder** and select your installed or unpacked copy of
   HoMM1. The converter finds `HEROES.AGG` and the `.MAP` and `.CMP` files.
2. Wait for the converter to prepare the game data. Standard maps enable
   scenarios, and campaign files enable campaigns.
3. Click **Play in browser** or pick a platform to generate a download.

| Platform | What you get | How to run it |
| --- | --- | --- |
| Windows (x86-64) | One EXE with the game data built in | Run the EXE. |
| Linux (x86-64) | ZIP with a single executable and built-in game data | Extract the ZIP and run the executable. |
| macOS | ZIP containing the ad-hoc signed app with built-in game data | Extract the ZIP and open the app. |
| Android (ARM64) | APK with built-in game data, signed with a key generated and stored in your browser | Install the APK. Use the same browser profile for updates to keep the same signing key. |
| iOS and iPadOS | Installable web app | In Safari, choose **Share → Add to Home Screen**. |

Generated downloads contain data from your copy of the game. Keep them for
personal use.

The browser stores the imported data and saves on that site. **Remove local
game data** clears the imported data while keeping saves. Browser saves do
not transfer automatically between the local preview, GitHub Pages, or
native builds.

Browser play supports local hot seat. Direct IP multiplayer requires a native
build. On touchscreens, drag the adventure map with one finger to scroll, tap
to select, or hold still for right-click information. **Install web app** is
available over HTTPS or localhost in browsers that support installation.

## Host the converter or run it locally

To publish it, set **Settings → Pages → Source** to **GitHub Actions** and run
the [Publish browser converter](.github/workflows/pages.yml) workflow from the
repository's Actions tab. The workflow builds the converter and base runtimes
and publishes `build/homm1-web`. Original art, audio, and scenarios are
excluded from the published files.

For a local preview, install the matching Godot export templates and run:

```bash
tools/build_web.sh
python3 -m http.server 8000 --bind 127.0.0.1 --directory build/homm1-web
```

Open <http://localhost:8000> in a browser with WebGL 2 support. To also
enable native downloads in the local preview, run
`tools/build_native_downloads.sh` on a Mac with the Android SDK and the
matching Godot templates. It stages the runtimes next to the local web export.

## Build from source

The platform guides cover installing Godot, building the game data from
your own copy or the 1995 demo, and running the game:

- [Windows](docs/windows.md)
- [Ubuntu](docs/linux.md)
- [Steam Deck](docs/steamdeck.md)
- [macOS](docs/mac.md)
- [Android](docs/android.md)
- [iOS and iPadOS](docs/ios.md)

After setting up the original assets locally, use `tools/build_macos.sh`
or `tools/build_android.sh` for builds with the data embedded. The
`tools/build_ios.sh` script exports an Xcode project that you can sign and
deploy with your Apple team.

## Reporting problems

Bug reports and questions are welcome as GitHub issues.

## License and trademarks

The code and documentation in this repository are released under the MIT
license, see [`LICENSE`](LICENSE).

*Heroes of Might and Magic is a trademark of Ubisoft Entertainment. This project
is not affiliated with or endorsed by Ubisoft, New World Computing or The 3DO
Company. Quotations of in-game text remain the copyright of their owners.*
