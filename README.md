# Centuryplay + Shizuku One-Tap Setup

Automated setup script for [Centuryplay](https://github.com/g8row/centuryplay) and [Shizuku](https://github.com/RikkaApps/Shizuku) over USB ADB—no manual APK hunting, Platform Tools extraction, or typing long `adb shell` paths.

## Before you run

On your Android phone (one-time prep):
1. Enable **Settings → About phone → tap Build number 7 times** (if Developer Options isn't enabled yet).
2. Enable **Settings → System → Developer options → USB debugging**.
3. Plug your phone into your computer with a USB cable (and tap **Allow** if an *Allow USB debugging* prompt appears).

## One-Line Setup

### Windows (PowerShell)

Open PowerShell (`Win + X` → **Terminal** or **PowerShell**) and paste:

```powershell
irm https://raw.githubusercontent.com/ArafatBabar/centuryplay-shizuku-setup/main/setup.ps1 | iex
```

Or download this repository and double-click **`setup.bat`**.

### macOS / Linux

Open Terminal and run:

```bash
curl -fsSL https://raw.githubusercontent.com/ArafatBabar/centuryplay-shizuku-setup/main/setup.sh | bash
```

## What it does automatically

1. **Finds or downloads ADB**: Uses your existing `adb` / `platform-tools` if available, or automatically downloads official Google Android Platform Tools.
2. **Waits for your phone**: Prompts you if USB debugging isn't enabled or authorized yet.
3. **Installs latest APKs (if missing)**: Fetches the latest official releases of **Shizuku** (`RikkaApps/Shizuku`) and **Centuryplay** (`g8row/centuryplay`) from GitHub and installs them.
4. **Starts Shizuku**: Automatically resolves Shizuku's `libshizuku.so` path (Shizuku v13.6+) or falls back to `start.sh` on older versions, and verifies `shizuku_server` is running.
5. **Configures & launches Centuryplay**: Pre-grants audio, notification, nearby devices, notification listener, and battery optimization exemptions, then opens Centuryplay so you can tap **Set up** on the Shizuku card.

## Options

- **Force update / reinstall latest APKs** (even if already installed):
  - Windows: `.\setup.ps1 -Force` (or `setup.bat -Force`)
  - macOS / Linux: `./setup.sh --force`
- **Skip pre-granting Centuryplay permissions**:
  - Windows: `.\setup.ps1 -SkipPermissions`
  - macOS / Linux: `./setup.sh --skip-permissions`

## After a phone reboot

Shizuku stops whenever your phone reboots. Simply re-run the same one-liner (or double-click `setup.bat`)—since both apps are already installed, it skips downloading and restarts Shizuku in a couple of seconds.
