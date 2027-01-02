# Third-Party Notices / 第三方授權聲明

掌機模擬器 (Handheld Emulator) is a personal, permanently free, ad-free, non-commercial application.
It loads third-party **Libretro cores** (separate native libraries). Each core keeps its **own upstream
license**; this app does not relicense them. Authoritative license text for each core is the
`<core>_libretro.info` file and the upstream repository linked from the Libretro buildbot / GitHub.

Cores marked **Non-commercial = YES** may NOT be redistributed commercially (no sale, no ads, no in-app
purchases). They are acceptable for this free personal build, and must be removed before any
commercial or Google Play distribution.

> The core binaries themselves (`android/app/src/*/jniLibs/`) are build inputs fetched from the
> official Libretro buildbot and are **not committed to this repository**. Downloaded cores are checked
> for a valid ELF/PE header and their SHA-256 is recorded in `cores/.he_core_hashes.json`
> (trust-on-first-use; buildbot `nightly/latest` URLs are floating, so hashes cannot be pinned globally).

## Bundled in the personal `arm64-v8a` APK (25 cores)

| Core id | License | Non-commercial |
|---|---|---|
| `2048_libretro` | Public Domain | no |
| `anarch_libretro` | CC0 (Public Domain) | no |
| `desmume_libretro` | GPLv2 | no |
| `dosbox_pure_libretro` | GPLv2 | no |
| `fceumm_libretro` | GPL-2.0-or-later | no |
| `gambatte_libretro` | GPLv2 | no |
| `gearsystem_libretro` | GPL-3.0-or-later | no |
| `genesis_plus_gx_libretro` | Non-commercial | **YES** |
| `mednafen_ngp_libretro` | GPL-2.0-or-later | no |
| `mednafen_pce_fast_libretro` | GPLv2 | no |
| `mednafen_wswan_libretro` | GPL-2.0-or-later | no |
| `melonds_libretro` | GPL-3.0-or-later | no |
| `melondsds_libretro` | GPLv3+ | no |
| `mgba_libretro` | MPL-2.0 | no |
| `mrboom_libretro` | MIT | no |
| `nestopia_libretro` | GPL-2.0-or-later | no |
| `parallel_n64_libretro` | GPLv2 | no |
| `pcsx_rearmed_libretro` | GPLv2 | no |
| `picodrive_libretro` | MAME | **YES** |
| `prboom_libretro` | GPLv2 | no |
| `snes9x_libretro` | Non-commercial | **YES** |
| `stella_libretro` | GPLv2 | no |
| `swanstation_libretro` | GPLv3 | no |
| `tic80_libretro` | MIT | no |
| `wasm4_libretro` | ISC | no |

## Bundled in the `play` flavor (15 cores)

| Core id | License | Non-commercial |
|---|---|---|
| `2048_libretro` | Public Domain | no |
| `dosbox_pure_libretro` | GPLv2 | no |
| `fceumm_libretro` | GPL-2.0-or-later | no |
| `gambatte_libretro` | GPLv2 | no |
| `genesis_plus_gx_libretro` | Non-commercial | **YES** |
| `mame2003_plus_libretro` | MAME Noncommercial | **YES** |
| `mednafen_pce_fast_libretro` | GPLv2 | no |
| `melonds_libretro` | GPL-3.0-or-later | no |
| `mgba_libretro` | MPL-2.0 | no |
| `mupen64plus_next_libretro` | see upstream .info | no |
| `pcsx_rearmed_libretro` | GPLv2 | no |
| `ppsspp_libretro` | see upstream .info | no |
| `snes9x_libretro` | Non-commercial | **YES** |
| `tic80_libretro` | MIT | no |
| `wasm4_libretro` | ISC | no |

> Review note: the `play` flavor currently bundles cores marked Non-commercial above. Google Play
> publication is on hold; resolve this (replace those cores) before any Play submission.

## Other components

- Flutter / Dart SDK and pub packages: BSD-3-Clause / MIT / Apache-2.0 per package (see `pubspec.lock`, run
  `flutter pub deps` or the in-app licenses page).
- Winlator (Wine + Box64 + DXVK bundle, optional download, personal flavor only): MIT / LGPL-2.1 / zlib.
- Game ROMs and BIOS files are NOT included and are the user's responsibility.
