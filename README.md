# Handheld Emulator (`掌機模擬器`) v2.2.0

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
- **Per-Game Cover Thumbnails**: Every game displays a 54×54 cover thumbnail on the left. Tap any thumbnail (or open the `...` menu → **設定／更換遊戲縮圖**) to auto-fetch boxart/screenshots from Libretro Thumbnails CDN, paste any image URL, or pick a local PNG/JPG/WebP image.
- **Bidirectional Wi-Fi File Transfer (Android Phone ↔ Windows 11 PC)**: Built-in LAN web manager + App-to-App direct push & pull with automatic UDP peer discovery (ports `8099` / `8100`), plus a Bluetooth transfer guide.
- **Multiplayer Netplay (LAN / Direct IP)**: Cross-device 1P–4P sync between Android and Windows 11.
- **Native Low-Latency Audio**: OpenSL ES (Android) & WinMM `waveOut` (Windows 11).
- **DOS & PC Controls**: Toggleable virtual keyboard, bottom-right mouse cursor & Left/Right buttons, gamepad-to-keyboard/mouse mapping, per-key single/turbo fire.
- **Themes & 5 Languages**: Dark / Light / System; 繁體中文, 简体中文, English, 日本語, 한국어.

---

## Transferring Files Between Windows 11 PC and Android Phone

### Method 1: Built-in Wi-Fi Bidirectional Transfer (Recommended — 20–40× Faster than Bluetooth)
Ensure your phone and Windows 11 PC are on the **same Wi-Fi network**.

1. **Browser Mode (No PC Emulator required)**:
   - On your phone, open **Settings → Wi-Fi LAN File Transfer** and tap **Start LAN Server**.
   - Open the displayed address (e.g., `http://192.168.1.25:8099`) in Chrome/Edge on your Windows 11 PC.
   - **PC → Phone**: Choose category (ROM / Save / BIOS / Core), select one or multiple files, and click **Upload**. Uploaded ROMs are automatically added to **My Games**.
   - **Phone → PC**: Use section ② on the web page to browse and download any ROM, Save, BIOS, or Core from the phone directly to your PC.
2. **App-to-App Direct Transfer (Android ↔ Windows 11 Emulator)**:
   - Open **Wi-Fi LAN File Transfer** on Device A and tap **Start LAN Server**.
   - Open **Wi-Fi LAN File Transfer** on Device B — Device A appears automatically under **Device-to-Device Transfer** (zero IP typing!).
   - Tap Device A's chip, then choose **Send Files to Peer** or **Browse & Pull Peer Files**.

### Method 2: Bluetooth Transfer (When No Wi-Fi Is Available)
1. Pair your Android phone and Windows 11 PC under **Windows Settings → Bluetooth & devices**.
2. **PC → Phone**: Right-click the Bluetooth tray icon on Windows 11 → **Send a file** → select your phone and ROM file. After receiving (typically in `Download/Bluetooth`), tap **Scan Folder** in the emulator to import automatically.
3. **Phone → PC**: Click **Receive a file** in the Windows 11 Bluetooth tray icon, then share the save/ROM file from your Android file manager via Bluetooth.

---

## Running & Building on Windows 11 (x64)

### Beginner Mode (Zero Developer Tools Needed)
1. Download the pre-built Cloud EXE package (`handheld-emu-v2.2.0-win11-x64.zip`) into your `Downloads` folder (or unzip it anywhere).
2. Double-click **`build_win11.bat`** (or `dist_win11\handheld_emulator.exe` directly) — `build_win11.bat` automatically detects an existing `dist_win11\handheld_emulator.exe` or downloaded cloud ZIP, extracts it, and launches immediately!

### Local Compilation Mode (If You Have Flutter + Visual Studio 2022 C++)
1. Install [Flutter SDK](https://docs.flutter.dev/get-started/install/windows) (e.g., `C:\flutter`) and [Visual Studio 2022 Community](https://visualstudio.microsoft.com/downloads/) with **"Desktop development with C++"**.
2. Double-click **`build_win11.bat`** to compile `dist_win11\handheld_emulator.exe` + `libretro_host.dll`.
