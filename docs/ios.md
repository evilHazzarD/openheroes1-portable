# How to install OpenHeroes1 on iPhone and iPad

You need your own copy of HOMM1 or the free 1995 demo: the game data is built from it and is not included in this repository.

There are two ways to play. The first needs only Safari. The second builds a native app and needs a Mac with Xcode.

---

## 1. Install the web app (easiest)

1. Open the [web converter](https://evilhazzard.github.io/openheroes1-portable/) in **Safari** on your iPhone or iPad.
2. Tap **Choose HOMM1 folder** and select your copy of HoMM1 (the folder with `HEROES.AGG` and the `.MAP` and `.CMP` files), for example a copy in the **Files** app or iCloud Drive.
3. Wait for the converter to prepare the game data.
4. Tap **Share** → **Add to Home Screen**.

Open **OpenHeroes1** from the Home Screen. The game data and saves are kept by Safari on that device. **Remove local game data** clears the data but keeps the saves.

Nothing is uploaded: the converter works entirely in your browser.

---

## 2. Build a native app on a Mac

Use this if you want a native app. You need a Mac, **Xcode** from the Mac App Store and an Apple ID. A free Apple ID is enough to play on your own device.

1. Follow sections 1 to 3 of the [macOS guide](mac.md) to get Godot, the project and the game data.
2. Install the export templates (section 5.1 of the macOS guide).
3. Export the Xcode project and install it on your device as in section 5.4 of the macOS guide:
   ```bash
   tools/build_ios.sh
   open build/homm1-ios/homm1.xcodeproj
   ```
   In Xcode, choose your Apple ID as the **Team** under **Signing & Capabilities**, plug in the device and click **Run**.
4. The first time, iOS says the developer is untrusted. Open **Settings** → **General** → **VPN & Device Management**, tap your Apple ID and tap **Trust**.

With a free Apple ID, the app stops opening after seven days. Run it from Xcode again to renew it. Saves are kept.

---

## 3. Play

On the adventure map, drag with one finger to scroll, tap to select, and hold still for the right-click information.

Browser play supports local hot seat. Direct IP multiplayer needs the native app.

---

## 4. Troubleshooting

- **There is no Add to Home Screen**
  - Use Safari. Other browsers on iOS may not offer it.

- **The web app lost its game data**
  - iOS may clear website data it thinks is unused. Choose the HOMM1 folder again. Adding the app to the Home Screen makes this less likely.

- **Xcode reports a bundle identifier conflict**
  - Change the **Bundle Identifier** under **Signing & Capabilities** to one of your own, such as `com.yourname.openheroes1`.
