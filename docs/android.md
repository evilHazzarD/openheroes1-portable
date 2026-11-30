# How to install OpenHeroes1 on Android

The game runs on 64-bit ARM phones and tablets (`arm64-v8a`), which covers nearly every Android device from the last several years. You need your own copy of HOMM1 or the free 1995 demo: the game data is built from it and is not included in this repository.

There are two ways to get the `.apk`. The first needs only a browser.

---

## 1. Generate the APK in your browser (easiest)

1. On a computer, open the [web converter](https://evilhazzard.github.io/openheroes1-portable/).
2. Click **Choose HOMM1 folder** and select your installed or unpacked copy of HoMM1 (the folder with `HEROES.AGG` and the `.MAP` and `.CMP` files).
3. Wait for the converter to prepare the game data, then pick **Android (ARM64)**.

You get an APK with the game data built in. The converter signs it with a key it generates and keeps in your browser. To update the game later without uninstalling it (and losing its saves), generate the new APK in the **same browser profile**: Android only accepts an update signed with the same key.

Nothing is uploaded: the converter works entirely in your browser.

---

## 2. Build the APK from source

Use this if you want to change the game or build it yourself. It needs a computer with Windows, Linux or macOS.

1. Follow sections 1 to 3 of the guide for your computer to get Godot, the project and the game data:
   [Windows](windows.md), [Ubuntu](linux.md) or [macOS](mac.md).
2. Install the export templates (section 5.1 of that guide).
3. Install Java 17 and the Android SDK, then run `tools/build_android.sh` (section 5.3 of that guide).

The script writes `build/homm1-debug.apk`. For a release build signed with your own key, set `GODOT_ANDROID_KEYSTORE_RELEASE_PATH`, `GODOT_ANDROID_KEYSTORE_RELEASE_USER` and `GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD` and run `tools/build_android.sh --release`, which writes `build/homm1.apk`.

---

## 3. Install it

Do **one** of these:

- **Copy it over.** Copy the APK to your phone (by cable, cloud storage or e-mail to yourself), open it there in the **Files** app, and allow the install when Android asks to let that app install unknown apps.
- **Use a USB cable** (when building from source). Turn on **Developer options** → **USB debugging** on the phone, plug it in and run:
  ```bash
  tools/build_android.sh --install
  ```

---

## 4. Play

Open **OpenHeroes1** from the app drawer. On the adventure map, drag with one finger to scroll, tap to select, and hold still for the right-click information.

Saves stay on the device. Uninstalling the app deletes them.

---

## 5. Troubleshooting

- **"App not installed" when updating**
  - The new APK is signed with a different key than the installed one. Generate it in the same browser profile as before (or build it with the same keystore), or uninstall the old app first. Uninstalling deletes its saves.

- **"There was a problem parsing the package"**
  - The device is not 64-bit ARM, or the download is incomplete. Download the APK again.

- **The build script says `Android export templates missing` or `JDK 17 not found`**
  - See sections 5.1 and 5.3 of the guide for your computer.
