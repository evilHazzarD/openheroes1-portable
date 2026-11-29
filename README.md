# OpenHeroes1

> This project is a fork of [sonchau-dev/openheroes1](https://github.com/sonchau-dev/openheroes1).
> Credit for the original project goes to its authors.

A reimplementation of **Heroes of Might and Magic I** (1995) in **Godot 4.7**
(4.7.2 tested).

![The adventure map at the start of the Knight campaign's first scenario, Gateway](docs/screenshot.png)

Playable modes: Standard scenarios, the four original campaigns, local 2 to 4
player hot seat, and two-player network play over IP.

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
