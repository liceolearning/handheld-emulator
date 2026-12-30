# Handheld Emulator (`掌機模擬器`) v2.4.1

> **Language / 語言**：English ([README.md](./README.md)) | **[繁體中文說明書 (README.zh-TW.md)](./README.zh-TW.md)**

An ad-free, watermark-free, permanently free cross-platform game emulator for **Android Phones**, **Android Tablets**, and **Windows 11 (x64)** — built with Flutter and a custom native C++ Libretro host (`libretro_host`).

- **Zero Ads / Zero Watermarks / Zero WeChat or QQ SDKs**
- **Option B (Non-Commercial Personal Free Edition)**: Permanently free with transparent per-core license & `Non-commercial` badges.
- **Dual-Copy Saves (Local + Google Drive)**: Keep 1 copy locally on your device + 1 backup copy via Google Drive.

---

## Key Features

- **60+ Cross-Tested Verified RetroArch Cores**: Every core passed a 6-second native execution check; 40 unusable / OpenGL-only / crashing cores are removed and blocked.
- **25 Pre-Bundled 16 KB-Aligned Android Cores**: Ready out of the box on Android 15/16 (`arm64-v8a`).
- **18 Verified Free & Copyright-Free Games**: Individual or one-tap batch download with size indicators.
- **Per-Game Cover Thumbnails + One-Tap Wi-Fi Batch Download**: Every game shows a 54×54 cover thumbnail on the left. Tap any thumbnail (or tap **Wi-Fi 一鍵下載縮圖**) to batch-download missing covers over Wi-Fi from Libretro Thumbnails CDN, paste any image URL, or pick a local PNG/JPG/WebP image.
- **Actual ROM File Rename**: Open a game's `...` menu → **修改遊戲檔案名稱** to rename the actual ROM file on disk (preserving its extension by default) without losing local/cloud saves, core binding, or thumbnails.
- **Bidirectional Wi-Fi Folder & File Transfer (Android Phone ↔ Windows 11 PC)**: Send or pull **entire folders (including nested subfolders)** in one tap via App-to-App LAN discovery (ports `8099` / `8100`) or the built-in browser UI (`webkitdirectory`), plus a Bluetooth transfer guide.
- **Multiplayer Netplay (LAN / Direct IP)**: Cross-device 1P–4P sync between Android and Windows 11.
- **Native Low-Latency Audio**: OpenSL ES (Android) & WinMM `waveOut` (Windows 11).
- **DOS & PC Controls**: Toggleable virtual keyboard, bottom-right mouse cursor & Left/Right buttons, gamepad-to-keyboard/mouse mapping, per-key single/turbo fire.
- **Themes & 5 Languages**: Dark / Light / System; 繁體中文, 简体中文, English, 日本語, 한국어.

---

## Transferring Files & Folders Between Windows 11 PC and Android Phone

### Method 1: Built-in Wi-Fi Bidirectional Folder Transfer (Recommended — 20–40× Faster than Bluetooth)
Ensure your phone and Windows 11 PC are on the **same Wi-Fi network**.

1. **Browser Mode (Entire Folder Upload & Download)**:
   - On your phone, open **Settings → Wi-Fi LAN File Transfer** and tap **Start LAN Server**.
   - Open the displayed address (e.g., `http://192.168.1.25:8099`) in Chrome/Edge on your Windows 11 PC.
   - **PC → Phone**: Choose category (ROM / Save / BIOS / Core), use **Option A: Select Entire Folder** (or Option B for individual files), and click upload. Subfolders are preserved and uploaded ROMs are automatically added to **My Games**.
   - **Phone → PC**: Use section ② on the web page to batch-download an entire folder or all files from the phone back to your PC.
2. **App-to-App Direct Folder Transfer (Android ↔ Windows 11 Emulator)**:
   - Open **Wi-Fi LAN File Transfer** on Device A and tap **Start LAN Server**.
   - Open **Wi-Fi LAN File Transfer** on Device B — Device A appears automatically under **Device-to-Device Transfer** (zero IP typing!).
   - Tap Device A's chip, then choose **Send Entire Folder (with subfolders)**, **Send Files**, or **Browse & Pull Peer Folders/Files** (supports one-tap folder pull or pull-all).

### Method 2: Bluetooth Transfer (When No Wi-Fi Is Available)
1. Pair your Android phone and Windows 11 PC under **Windows Settings → Bluetooth & devices**.
2. **PC → Phone**: Right-click the Bluetooth tray icon on Windows 11 → **Send a file** → select your phone and ROM file. After receiving (typically in `Download/Bluetooth`), tap **Scan Folder** in the emulator to import automatically.
3. **Phone → PC**: Click **Receive a file** in the Windows 11 Bluetooth tray icon, then share the save/ROM file from your Android file manager via Bluetooth.

---

## Running & Building on Windows 11 (x64)

### Beginner Mode (Zero Developer Tools Needed)
1. Download the pre-built Cloud EXE package (`handheld-emu-v2.4.1-win11-x64.zip`) and double-click `handheld_emulator.exe` — OR download standalone **`build_win11.bat`** and double-click it to auto-download `v2.4.1` from GitHub Releases, extract to `dist_win11`, and launch immediately!

### Local Compilation Mode (If You Have Flutter + Visual Studio 2022 C++)
1. Install [Flutter SDK](https://docs.flutter.dev/get-started/install/windows) (e.g., `C:\flutter`) and [Visual Studio 2022 Community](https://visualstudio.microsoft.com/downloads/) with **"Desktop development with C++"**.
2. Double-click **`build_win11.bat`** to compile `dist_win11\handheld_emulator.exe` + `libretro_host.dll`.
