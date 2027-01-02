# Handheld Emulator (`掌機模擬器`) v2.4.7

> **Language / 語言**：English ([README.md](./README.md)) | **[繁體中文說明書 (README.zh-TW.md)](./README.zh-TW.md)**

An ad-free, watermark-free, permanently free cross-platform game emulator for **Android Phones**, **Android Tablets**, and **Windows 11 (x64)** — built with Flutter and a custom native C++ Libretro host (`libretro_host`).

- **Zero Ads / Zero Watermarks / Zero WeChat or QQ SDKs**
- **Non-Commercial Personal Free Edition**: Permanently free with transparent per-core license & `Non-commercial` badges.
- **Android Architecture Scope (`arm64-v8a` Out-of-the-Box)**: To keep APK size compact (~112 MB), the personal APK intentionally bundles 25 pre-installed 16 KB-aligned cores **only for `arm64-v8a`** (64-bit ARM phones/tablets such as Samsung A57 and Realme C71). `armeabi-v7a` and `x86_64` do not bundle pre-installed cores (users on those ABIs can download or import cores in-app).
- **Dual-Copy Saves (Local + Google Drive)**: Keep 1 copy locally on your device + 1 backup copy via Google Drive, with automatic atomic SRAM saving on back-button exit, backgrounding, 30-second periodic checkpoints, and game unload.

---

## What's new in v2.4.7 (full audit fixes)

- **DOS save safety**: the extracted ZIP cache is never wiped when archive file sizes change; in-game `.SAV/.DAT/.CFG` progress survives, only missing files are extracted. Long/CJK file names get an 8.3 launcher alias.
- **Wi-Fi transfer**: pairing-code brute-force lockout (HTTP 429: 5 failures per IP / 15 global / 5 min), anonymous requests no longer extend the idle timer, long transfers are not killed as "idle", pulls ask before overwriting (this file / all / skip) and a failed pull never damages the original. Transport is plain HTTP on the LAN: use trusted Wi-Fi only.
- **Netplay**: 6-digit pairing code shown by the host and required by joiners; message size limits; repeated failures are blocked.
- **Core downloads**: ELF/PE header + CPU architecture check, SHA-256 ledger (trust-on-first-use; a change is reported), APK signature/package check before install. The Google Play flavor (`--flavor play`) automatically disables runtime core downloads.
- **Credentials**: Google Drive tokens and client_secret moved to Android Keystore / Windows DPAPI (legacy plaintext is migrated then deleted).
- **Input & play**: dual analog sticks, per-controller isolation, all inputs released on background/menu, rewind memory cap, IPS patches require a valid EOF, save-file write errors are reported, atomic save replacement.
- See `THIRD_PARTY_NOTICES.md` for per-core licenses (Non-commercial cores are flagged). Core counts: the personal APK bundles 25 cores, the `play` flavor 15.

## Key Features

- **60+ Cross-Tested Verified RetroArch Cores**: Every core passed a 6-second native execution check; 40 unusable / OpenGL-only / crashing cores are removed and blocked.
- **25 Pre-Bundled 16 KB-Aligned Android `arm64-v8a` Cores**: Ready out of the box on modern 64-bit Android 15/16 devices.
- **18 Verified Free & Copyright-Free Games**: Individual or one-tap batch download with size indicators, Scoped Storage auto-fallback, and 3x retry.
- **Multi-File ROM ZIP Support**: Safely extracts all files (e.g., `.cue` + multi-`.bin`, `.m3u` playlists) with ZIP-slip protection and completeness caching.
- **Per-Game Cover Thumbnails + One-Tap Wi-Fi Batch Download**: Every game and console supports online thumbnail download, image URL, or local PNG/JPG/WebP.
- **Actual ROM File Rename**: Open a game's `...` menu → **修改遊戲檔案名稱** to rename the actual ROM file on disk without losing saves or bindings.
- **Secured Bidirectional Wi-Fi Folder & File Transfer (Android ↔ Windows 11)**: Protected by a one-time 6-digit pairing code on all APIs, no wildcard CORS, remote core upload blocked (`403`), overwrite confirmation (`409`), and 15-minute idle auto-shutdown. Preserves special filenames (`100%.zip`, `a%20b.zip`, CJK names).
- **Multiplayer Netplay (LAN / Direct IP)**: Cross-device 1P–4P sync between Android and Windows 11.
- **Native Low-Latency Audio**: OpenSL ES (Android) & WinMM `waveOut` (Windows 11) with full UTF-16 Unicode path support on Windows 11.
- **DOS & PC Controls**: Toggleable virtual keyboard, bottom-right mouse cursor & Left/Right buttons, gamepad-to-keyboard/mouse mapping, per-key single/turbo fire.
- **Themes & 5 Languages**: Dark / Light / System; 繁體中文, 简体中文, English, 日本語, 한국어.

---

## Transferring Files & Folders Between Windows 11 PC and Android Phone

### Method 1: Built-in Wi-Fi Bidirectional Folder Transfer (Recommended — 20–40× Faster than Bluetooth)
Ensure your phone and Windows 11 PC are on the **same Wi-Fi network**.

1. **Browser Mode (Entire Folder Upload & Download)**:
   - On your phone, open **Settings → Wi-Fi LAN File Transfer** and tap **Start LAN Server**. Note the URL (e.g., `http://192.168.1.25:8099`) and the **one-time 6-digit pairing code** (auto-closes after 15 minutes idle).
   - Open the URL in Chrome/Edge on your Windows 11 PC and enter the **6-digit pairing code**.
   - **PC → Phone**: Choose category (ROM / Save / BIOS; remote core upload is disabled for security), select a folder or files, and confirm if overwriting any existing file.
   - **Phone → PC**: Use section ② to batch-download an entire folder or all files back to your PC.
2. **App-to-App Direct Folder Transfer (Android ↔ Windows 11 Emulator)**:
   - Start the LAN server on Device A and note its **6-digit pairing code**.
   - On Device B, tap Device A's auto-discovered chip, enter the **6-digit pairing code**, and send or pull entire folders.

### Method 2: Bluetooth Transfer (When No Wi-Fi Is Available)
1. Pair your Android phone and Windows 11 PC under **Windows Settings → Bluetooth & devices**.
2. **PC → Phone**: Right-click the Bluetooth tray icon on Windows 11 → **Send a file** → select your phone and ROM file. After receiving (typically in `Download/Bluetooth`), tap **Scan Folder** in the emulator to import automatically.
3. **Phone → PC**: Click **Receive a file** in the Windows 11 Bluetooth tray icon, then share the save/ROM file from your Android file manager via Bluetooth.

---

## Running & Building on Windows 11 (x64)

### Beginner Mode (Zero Developer Tools Needed)
1. Download the pre-built Cloud EXE package (`handheld-emu-v2.4.7-win11-x64.zip`) and double-click `handheld_emulator.exe` — OR download standalone **`build_win11.bat`** and double-click it to auto-download `v2.4.7`, **verify its SHA-256 checksum**, extract to `dist_win11`, and launch immediately!
2. **VC++ Runtime**: Starting in v2.4.3, the portable ZIP bundles official Microsoft Visual C++ 2015–2022 x64 CRT DLLs (`msvcp140.dll`, `vcruntime140.dll`, `vcruntime140_1.dll`, `concrt140.dll`) for clean Windows 11 machines. If needed on stripped-down systems, you can also install the official [Microsoft Visual C++ Redistributable (x64)](https://aka.ms/vs/17/release/vc_redist.x64.exe).

### Local Compilation Mode (Requires Source Archive `handheld-emu-v2.4.7-src.zip`)
1. Install [Flutter SDK](https://docs.flutter.dev/get-started/install/windows) (e.g., `C:\flutter`) and [Visual Studio 2022 Community](https://visualstudio.microsoft.com/downloads/) with **"Desktop development with C++"**.
2. Extract the full source archive (`handheld-emu-v2.4.7-src.zip`, containing `lib/`, `android/`, `windows/`, `native/`, `pubspec.yaml`) and double-click **`build_win11.bat`** to compile `dist_win11\handheld_emulator.exe` + `libretro_host.dll`.
