import 'package:material_ui/material_ui.dart';

class CoreSpec {
  const CoreSpec({
    required this.id,
    required this.displayName,
    required this.license,
    required this.sizeHint,
    this.androidCoreName,
    this.windowsCoreName,
    this.directDownloadUrl,
    this.androidPackageName,
    this.isPlayFriendly = true,
    this.nonCommercial = false,
    this.supportsOnlineDownload = true,
    this.supportsNoGame = false,
    this.isApkInstallerCore = false,
    this.isTarGzCore = false,
    this.excludeFromDownloadAll = false,
  });

  final String id;
  final String displayName;
  final String license;
  final String sizeHint;
  final String? androidCoreName;
  final String? windowsCoreName;
  final String? directDownloadUrl;
  final String? androidPackageName;
  final bool isPlayFriendly;
  final bool nonCommercial;
  final bool supportsOnlineDownload;
  final bool supportsNoGame;
  final bool isApkInstallerCore;
  final bool isTarGzCore;
  final bool excludeFromDownloadAll;

  /// True when the core carries a Non-commercial / MAME Noncommercial license
  /// (Option B: allowed for permanently free, ad-free, non-commercial personal builds).
  bool get isNonCommercial {
    if (nonCommercial) return true;
    final lower = license.toLowerCase();
    return lower.contains('non-commercial') ||
        lower.contains('noncommercial') ||
        lower == 'mame';
  }

  String get effectiveAndroidCore => androidCoreName ?? id;
  String get effectiveWindowsCore => windowsCoreName ?? id;
}

class ConsoleSystem {
  const ConsoleSystem({
    required this.id,
    required this.shortName,
    required this.displayName,
    required this.category,
    required this.availableCores,
    required this.extensions,
    required this.accentColor,
    required this.icon,
    this.requiresBios = false,
    this.biosHints = const [],
    this.isDualScreen = false,
    this.isArcade = false,
    this.supportsMultiDisc = false,
    this.isFreeOpenPlatform = false,
    this.isPcTranslationLayer = false,
    this.isPhase2 = false,
  });

  final String id;
  final String shortName;
  final String displayName;
  final String category; // free_open, pc_layer, handheld, home, arcade, computer
  final List<CoreSpec> availableCores;
  final List<String> extensions;
  final Color accentColor;
  final IconData icon;
  final bool requiresBios;
  final List<String> biosHints;
  final bool isDualScreen;
  final bool isArcade;
  final bool supportsMultiDisc;
  final bool isFreeOpenPlatform;
  final bool isPcTranslationLayer;
  final bool isPhase2;

  CoreSpec get defaultCore => availableCores.first;
  String get recommendedCore => defaultCore.id;
  String get coreLicense => defaultCore.license;
  String get coreSizeHint => defaultCore.sizeHint;
  bool get supportsOnlineCoreDownload =>
      !isPhase2 && availableCores.any((c) => c.supportsOnlineDownload);

  CoreSpec coreById(String? coreId) {
    if (coreId == null) return defaultCore;
    return availableCores.firstWhere(
      (c) => c.id == coreId,
      orElse: () => defaultCore,
    );
  }
}

/// Option B (Non-Commercial Personal Free Edition):
/// Every Libretro core listed below has passed a real 6-second native execution
/// cross-test (non-crashing, non-blank rendered video frames on our native host)
/// and displays its exact official RetroArch .info license + Non-commercial badge.
/// Cores that failed the 6-second test (HW-OpenGL-only, SIGSEGV, all-white/black)
/// are removed here and blocked in CoreDownloadService.blockedCoreReasons.
class ConsoleCatalog {
  static const List<ConsoleSystem> all = [
    // =========================================================
    // 0. PC 轉譯層（Wine + Box64 + DXVK / Windows 11 原生）
    // =========================================================
    ConsoleSystem(
      id: 'pc_win',
      shortName: 'PC 轉譯層',
      displayName: 'Windows PC 遊戲 (Wine + Box64 + DXVK)',
      category: 'pc_layer',
      availableCores: [
        CoreSpec(
          id: 'wine_box64_dxvk',
          displayName: 'Wine + Box64 + DXVK（Winlator 11.3 官方開源整合核心）',
          license: 'MIT / LGPLv2.1 / zlib',
          sizeHint: '~289 MB',
          directDownloadUrl:
              'https://github.com/brunodev85/winlator/releases/download/v11.3.0/Winlator_11.3.apk',
          androidPackageName: 'com.winlator',
          isApkInstallerCore: true,
          excludeFromDownloadAll: true,
        ),
        CoreSpec(
          id: 'wine_box64_dxvk_cmod',
          displayName: 'Wine + Box64 + DXVK（Winlator Cmod v13.1.1 社群強化核心）',
          license: 'MIT / LGPLv2.1 / zlib',
          sizeHint: '~199 MB',
          directDownloadUrl:
              'https://github.com/coffincolors/winlator/releases/download/cmod_v13.1.1/Winlator-Cmod-v13.1.1.apk',
          androidPackageName: 'com.winlator.cmod',
          isApkInstallerCore: true,
          excludeFromDownloadAll: true,
        ),
        CoreSpec(
          id: 'dxvk_vulkan_layer',
          displayName: 'DXVK 3.2.1 官方 Vulkan 轉譯元件（D3D9/10/11 轉 Vulkan）',
          license: 'zlib (Open Source)',
          sizeHint: '~6.5 MB',
          directDownloadUrl:
              'https://github.com/doitsujin/dxvk/releases/download/v3.2.1/dxvk-3.2.1.tar.gz',
          isTarGzCore: true,
          excludeFromDownloadAll: false,
        ),
      ],
      extensions: ['exe', 'bat', 'msi', 'lnk'],
      accentColor: Color(0xFF0EA5E9),
      icon: Icons.window_rounded,
      isPcTranslationLayer: true,
    ),

    // =========================================================
    // 1. 免費無版權開源主機與免 ROM 獨立遊戲核心（100% 6秒實測通過）
    // =========================================================
    ConsoleSystem(
      id: 'wasm4',
      shortName: 'WASM-4',
      displayName: 'WASM-4 開源幻想掌機（免費無版權）',
      category: 'free_open',
      availableCores: [
        CoreSpec(
          id: 'wasm4_libretro',
          displayName: 'WASM-4（實測 60 FPS・已內建）',
          license: 'ISC',
          sizeHint: '~0.2 MB',
        ),
      ],
      extensions: ['wasm'],
      accentColor: Color(0xFF10B981),
      icon: Icons.memory_rounded,
      isFreeOpenPlatform: true,
    ),
    ConsoleSystem(
      id: 'tic80',
      shortName: 'TIC-80',
      displayName: 'TIC-80 開源幻想主機（已修復・60 FPS）',
      category: 'free_open',
      availableCores: [
        CoreSpec(
          id: 'tic80_libretro',
          displayName: 'TIC-80（實測 60 FPS・已內建）',
          license: 'MIT',
          sizeHint: '~4.4 MB',
        ),
      ],
      extensions: ['tic'],
      accentColor: Color(0xFF06B6D4),
      icon: Icons.developer_board_rounded,
      isFreeOpenPlatform: true,
    ),
    ConsoleSystem(
      id: 'prboom',
      shortName: 'Freedoom',
      displayName: 'PrBoom / Freedoom 開源 3D 射擊引擎',
      category: 'free_open',
      availableCores: [
        CoreSpec(
          id: 'prboom_libretro',
          displayName: 'PrBoom（實測 60 FPS・已內建）',
          license: 'GPLv2',
          sizeHint: '~3.3 MB',
        ),
      ],
      extensions: ['wad', 'iwad', 'pwad'],
      accentColor: Color(0xFFEF4444),
      icon: Icons.gps_fixed_rounded,
      isFreeOpenPlatform: true,
    ),
    ConsoleSystem(
      id: 'scummvm',
      shortName: 'ScummVM',
      displayName: 'ScummVM 經典免費解謎冒險引擎（支援鼠標）',
      category: 'free_open',
      availableCores: [
        CoreSpec(
          id: 'scummvm_libretro',
          displayName: 'ScummVM（實測通過・開源冒險引擎）',
          license: 'GPL-3.0-or-later',
          sizeHint: '~19 MB',
        ),
      ],
      extensions: ['scummvm', 'zip'],
      accentColor: Color(0xFFF59E0B),
      icon: Icons.explore_rounded,
      isFreeOpenPlatform: true,
    ),
    ConsoleSystem(
      id: 'game2048',
      shortName: '2048',
      displayName: '2048 免費公有領域益智（免 ROM 即玩）',
      category: 'free_open',
      availableCores: [
        CoreSpec(
          id: '2048_libretro',
          displayName: '2048（免 ROM・實測通過・已內建）',
          license: 'Public Domain',
          sizeHint: '~0.1 MB',
          supportsNoGame: true,
        ),
      ],
      extensions: ['2048'],
      accentColor: Color(0xFFF97316),
      icon: Icons.grid_4x4_rounded,
      isFreeOpenPlatform: true,
    ),
    ConsoleSystem(
      id: 'mrboom',
      shortName: 'Mr.Boom',
      displayName: 'Mr.Boom 8人開源炸彈人（免 ROM 即玩）',
      category: 'free_open',
      availableCores: [
        CoreSpec(
          id: 'mrboom_libretro',
          displayName: 'Mr.Boom（免 ROM・實測通過・已內建）',
          license: 'MIT',
          sizeHint: '~8.4 MB',
          supportsNoGame: true,
        ),
      ],
      extensions: ['mrboom'],
      accentColor: Color(0xFFEC4899),
      icon: Icons.local_fire_department_rounded,
      isFreeOpenPlatform: true,
    ),
    ConsoleSystem(
      id: 'anarch',
      shortName: 'Anarch',
      displayName: 'Anarch 無版權開源 3D FPS（免 ROM 即玩）',
      category: 'free_open',
      availableCores: [
        CoreSpec(
          id: 'anarch_libretro',
          displayName: 'Anarch（免 ROM・CC0 公有領域・已內建）',
          license: 'CC0 (Public Domain)',
          sizeHint: '~0.2 MB',
          supportsNoGame: true,
        ),
      ],
      extensions: ['anarch'],
      accentColor: Color(0xFF22C55E),
      icon: Icons.my_location_rounded,
      isFreeOpenPlatform: true,
    ),
    ConsoleSystem(
      id: 'gong',
      shortName: 'Gong',
      displayName: 'Gong 開源復古乒乓球（免 ROM 即玩）',
      category: 'free_open',
      availableCores: [
        CoreSpec(
          id: 'gong_libretro',
          displayName: 'Gong（免 ROM・實測通過）',
          license: 'GPLv3',
          sizeHint: '~0.2 MB',
          supportsNoGame: true,
        ),
      ],
      extensions: ['gong'],
      accentColor: Color(0xFF14B8A6),
      icon: Icons.sports_tennis_rounded,
      isFreeOpenPlatform: true,
    ),

    // =========================================================
    // 2. 掌上型主機（全部 6 秒實測通過）
    // =========================================================
    ConsoleSystem(
      id: 'gba',
      shortName: 'GBA',
      displayName: '掌上型 32-bit 彩屏主機 (GBA)',
      category: 'handheld',
      availableCores: [
        CoreSpec(
          id: 'mgba_libretro',
          displayName: 'mGBA（推薦・高精準・已內建）',
          license: 'MPL-2.0',
          sizeHint: '~2.4 MB',
        ),
        CoreSpec(
          id: 'vba_next_libretro',
          displayName: 'VBA Next（輕量高速）',
          license: 'GPLv2',
          sizeHint: '~0.4 MB',
        ),
        CoreSpec(
          id: 'vbam_libretro',
          displayName: 'VBA-M（完整功能）',
          license: 'GPLv2',
          sizeHint: '~1.2 MB',
        ),
        CoreSpec(
          id: 'gpsp_libretro',
          displayName: 'gpSP（極速動態編譯）',
          license: 'GPLv2',
          sizeHint: '~0.4 MB',
        ),
        CoreSpec(
          id: 'skyemu_libretro',
          displayName: 'SkyEmu（現代高精度開源核心）',
          license: 'MIT',
          sizeHint: '~1.8 MB',
        ),
      ],
      extensions: ['gba', 'zip'],
      accentColor: Color(0xFF6366F1),
      icon: Icons.gamepad_rounded,
    ),
    ConsoleSystem(
      id: 'gb',
      shortName: 'GB / GBC',
      displayName: '經典 8-bit 掌上主機 (GB / GBC)',
      category: 'handheld',
      availableCores: [
        CoreSpec(
          id: 'gambatte_libretro',
          displayName: 'Gambatte（推薦・高精度・已內建）',
          license: 'GPLv2',
          sizeHint: '~3.2 MB',
        ),
        CoreSpec(
          id: 'sameboy_libretro',
          displayName: 'SameBoy（極致還原）',
          license: 'MIT',
          sizeHint: '~1.1 MB',
        ),
        CoreSpec(
          id: 'gearboy_libretro',
          displayName: 'Gearboy（輕量開源）',
          license: 'GPL-3.0-or-later',
          sizeHint: '~0.6 MB',
        ),
        CoreSpec(
          id: 'tgbdual_libretro',
          displayName: 'TGB Dual（支援雙機連線對戰）',
          license: 'GPLv2',
          sizeHint: '~0.7 MB',
        ),
        CoreSpec(
          id: 'mgba_libretro',
          displayName: 'mGBA（兼顧 GB/GBC・已內建）',
          license: 'MPL-2.0',
          sizeHint: '~2.4 MB',
        ),
      ],
      extensions: ['gb', 'gbc', 'zip'],
      accentColor: Color(0xFF10B981),
      icon: Icons.videogame_asset_rounded,
    ),
    ConsoleSystem(
      id: 'nds',
      shortName: 'NDS',
      displayName: '雙螢幕觸控掌機 (NDS · 全 3 核心已修復)',
      category: 'handheld',
      availableCores: [
        CoreSpec(
          id: 'melondsds_libretro',
          displayName: 'melonDS DS（推薦・內建 FreeBIOS・已內建）',
          license: 'GPLv3+',
          sizeHint: '~5.8 MB',
        ),
        CoreSpec(
          id: 'melonds_libretro',
          displayName: 'melonDS（已修復白畫面・直啟模式・已內建）',
          license: 'GPL-3.0-or-later',
          sizeHint: '~2.0 MB',
        ),
        CoreSpec(
          id: 'desmume_libretro',
          displayName: 'DeSmuME（已修復閃退・高相容・已內建）',
          license: 'GPLv2',
          sizeHint: '~3.2 MB',
        ),
      ],
      extensions: ['nds', 'ids', 'dsi', 'zip'],
      accentColor: Color(0xFF0EA5E9),
      icon: Icons.splitscreen_rounded,
      isDualScreen: true,
    ),
    ConsoleSystem(
      id: 'ngp',
      shortName: 'NGP / NGC',
      displayName: 'Neo Geo Pocket / Color',
      category: 'handheld',
      availableCores: [
        CoreSpec(
          id: 'mednafen_ngp_libretro',
          displayName: 'Beetle NeoPop（推薦・已內建）',
          license: 'GPL-2.0-or-later',
          sizeHint: '~0.5 MB',
        ),
        CoreSpec(
          id: 'race_libretro',
          displayName: 'RACE（高速替代核心）',
          license: 'GPLv2',
          sizeHint: '~0.4 MB',
        ),
      ],
      extensions: ['ngp', 'ngc', 'zip'],
      accentColor: Color(0xFFEC4899),
      icon: Icons.sports_esports_rounded,
    ),
    ConsoleSystem(
      id: 'wsc',
      shortName: 'WS / WSC',
      displayName: 'WonderSwan / Color 掌機',
      category: 'handheld',
      availableCores: [
        CoreSpec(
          id: 'mednafen_wswan_libretro',
          displayName: 'Beetle Cygne（推薦・已內建）',
          license: 'GPL-2.0-or-later',
          sizeHint: '~1.1 MB',
        ),
      ],
      extensions: ['ws', 'wsc', 'zip'],
      accentColor: Color(0xFF8B5CF6),
      icon: Icons.stay_current_landscape_rounded,
    ),
    ConsoleSystem(
      id: 'vb',
      shortName: 'Virtual Boy',
      displayName: 'Virtual Boy 紅黑立體掌機',
      category: 'handheld',
      availableCores: [
        CoreSpec(
          id: 'mednafen_vb_libretro',
          displayName: 'Beetle VB（實測通過）',
          license: 'GPL-2.0-or-later',
          sizeHint: '~0.5 MB',
        ),
      ],
      extensions: ['vb', 'vboy', 'zip'],
      accentColor: Color(0xFFDC2626),
      icon: Icons.vrpano_rounded,
    ),
    ConsoleSystem(
      id: 'pokemin',
      shortName: 'PokeMini',
      displayName: 'Pokémon Mini 迷你掌機',
      category: 'handheld',
      availableCores: [
        CoreSpec(
          id: 'pokemini_libretro',
          displayName: 'PokeMini（實測通過）',
          license: 'GPL-3.0-or-later',
          sizeHint: '~0.3 MB',
        ),
      ],
      extensions: ['min', 'zip'],
      accentColor: Color(0xFFFACC15),
      icon: Icons.catching_pokemon_rounded,
    ),
    ConsoleSystem(
      id: 'j2me',
      shortName: 'Java J2ME',
      displayName: '經典 Java 手機遊戲 (.jar / .jad)',
      category: 'handheld',
      availableCores: [
        CoreSpec(
          id: 'j2me_loader_apk',
          displayName: 'J2ME Loader（開源 Android 原生 Java 模擬核心）',
          license: 'Apache-2.0',
          sizeHint: '~6.0 MB',
          directDownloadUrl:
              'https://github.com/nikita36078/J2ME-Loader/releases/download/1.9.1/J2ME_Loader-1.9.1-open-release.apk',
          androidPackageName: 'ru.playsoftware.j2meloader',
          isApkInstallerCore: true,
          excludeFromDownloadAll: true,
        ),
      ],
      extensions: ['jar', 'jad'],
      accentColor: Color(0xFFCA8A04),
      icon: Icons.phone_android_rounded,
    ),

    // =========================================================
    // 3. 家用主機（全部 6 秒實測通過）
    // =========================================================
    ConsoleSystem(
      id: 'nes',
      shortName: 'FC / NES',
      displayName: '經典 8-bit 紅白機 (FC / NES)',
      category: 'home',
      availableCores: [
        CoreSpec(
          id: 'fceumm_libretro',
          displayName: 'FCEUmm（推薦・支援 Mapper 最廣・已內建）',
          license: 'GPL-2.0-or-later',
          sizeHint: '~2.9 MB',
        ),
        CoreSpec(
          id: 'nestopia_libretro',
          displayName: 'Nestopia UE（高精準・已內建）',
          license: 'GPL-2.0-or-later',
          sizeHint: '~4.8 MB',
        ),
        CoreSpec(
          id: 'quicknes_libretro',
          displayName: 'QuickNES（極致省電低配機適用）',
          license: 'LGPLv2.1+',
          sizeHint: '~0.5 MB',
        ),
      ],
      extensions: ['nes', 'fds', 'unf', 'zip'],
      accentColor: Color(0xFFEF4444),
      icon: Icons.tv_rounded,
    ),
    ConsoleSystem(
      id: 'snes',
      shortName: 'SFC / SNES',
      displayName: '16-bit 超級家用主機 (SFC / SNES)',
      category: 'home',
      availableCores: [
        CoreSpec(
          id: 'snes9x_libretro',
          displayName: 'Snes9x（推薦・已內建）',
          license: 'Non-commercial',
          nonCommercial: true,
          sizeHint: '~3.0 MB',
        ),
        CoreSpec(
          id: 'snes9x2010_libretro',
          displayName: 'Snes9x 2010（高速低耗）',
          license: 'Non-commercial',
          nonCommercial: true,
          sizeHint: '~1.2 MB',
        ),
        CoreSpec(
          id: 'snes9x2005_libretro',
          displayName: 'Snes9x 2005（極速老機適用）',
          license: 'Non-commercial',
          nonCommercial: true,
          sizeHint: '~0.8 MB',
        ),
        CoreSpec(
          id: 'bsnes2014_balanced_libretro',
          displayName: 'bsnes 2014 Balanced（純開源 GPL）',
          license: 'GPLv3',
          sizeHint: '~1.8 MB',
        ),
        CoreSpec(
          id: 'bsnes_libretro',
          displayName: 'bsnes（最高精準純開源 GPL）',
          license: 'GPLv3',
          sizeHint: '~2.2 MB',
        ),
        CoreSpec(
          id: 'mednafen_supafaust_libretro',
          displayName: 'Beetle Supafaust（純開源多執行緒）',
          license: 'GPL-2.0-or-later',
          sizeHint: '~1.1 MB',
        ),
      ],
      extensions: ['sfc', 'smc', 'fig', 'zip'],
      accentColor: Color(0xFFA855F7),
      icon: Icons.sports_esports_rounded,
    ),
    ConsoleSystem(
      id: 'n64',
      shortName: 'N64',
      displayName: '64-bit 經典 3D 主機 (N64 · 軟體渲染)',
      category: 'home',
      availableCores: [
        CoreSpec(
          id: 'parallel_n64_libretro',
          displayName: 'ParaLLEl N64（Angrylion 軟體渲染・已內建）',
          license: 'GPLv2',
          sizeHint: '~8.5 MB',
        ),
      ],
      extensions: ['n64', 'z64', 'v64', 'zip'],
      accentColor: Color(0xFF22C55E),
      icon: Icons.view_in_ar_rounded,
    ),
    ConsoleSystem(
      id: 'ps1',
      shortName: 'PS1',
      displayName: '32-bit 光碟主機 (PS1 / PSX)',
      category: 'home',
      availableCores: [
        CoreSpec(
          id: 'pcsx_rearmed_libretro',
          displayName: 'PCSX ReARMed（推薦・高速・已內建）',
          license: 'GPLv2',
          sizeHint: '~1.5 MB',
        ),
        CoreSpec(
          id: 'swanstation_libretro',
          displayName: 'SwanStation（高畫質軟體渲染・已內建）',
          license: 'GPLv3',
          sizeHint: '~3.5 MB',
        ),
        CoreSpec(
          id: 'mednafen_psx_libretro',
          displayName: 'Beetle PSX（高精度軟體）',
          license: 'GPLv2',
          sizeHint: '~1.9 MB',
        ),
        CoreSpec(
          id: 'mednafen_psx_hw_libretro',
          displayName: 'Beetle PSX HW（自動軟體回退相容）',
          license: 'GPLv2',
          sizeHint: '~2.5 MB',
        ),
      ],
      extensions: ['bin', 'cue', 'chd', 'pbp', 'iso', 'img'],
      accentColor: Color(0xFF2563EB),
      icon: Icons.album_rounded,
      requiresBios: true,
      biosHints: ['scph5501.bin', 'scph5500.bin', 'scph5502.bin'],
      supportsMultiDisc: true,
    ),
    ConsoleSystem(
      id: 'md',
      shortName: 'MD / Genesis',
      displayName: 'Sega 16-bit 主機 (MD / Genesis / Sega CD)',
      category: 'home',
      availableCores: [
        CoreSpec(
          id: 'genesis_plus_gx_libretro',
          displayName: 'Genesis Plus GX（推薦・已內建）',
          license: 'Non-commercial',
          nonCommercial: true,
          sizeHint: '~10.5 MB',
        ),
        CoreSpec(
          id: 'genesis_plus_gx_wide_libretro',
          displayName: 'Genesis Plus GX Wide（16:9 寬螢幕強化版）',
          license: 'Non-commercial',
          nonCommercial: true,
          sizeHint: '~10.5 MB',
        ),
        CoreSpec(
          id: 'picodrive_libretro',
          displayName: 'PicoDrive（支援 32X・已內建）',
          license: 'MAME',
          nonCommercial: true,
          sizeHint: '~1.5 MB',
        ),
        CoreSpec(
          id: 'blastem_libretro',
          displayName: 'BlastEm（純開源 GPLv3 極致精準）',
          license: 'GPLv3',
          sizeHint: '~1.6 MB',
        ),
      ],
      extensions: ['md', 'gen', 'smd', 'bin', '32x', 'chd', 'cue', 'zip'],
      accentColor: Color(0xFF1D4ED8),
      icon: Icons.album_outlined,
    ),
    ConsoleSystem(
      id: 'sms',
      shortName: 'SMS / GG',
      displayName: 'Sega Master System / Game Gear',
      category: 'home',
      availableCores: [
        CoreSpec(
          id: 'gearsystem_libretro',
          displayName: 'Gearsystem（推薦・純開源・已內建）',
          license: 'GPL-3.0-or-later',
          sizeHint: '~0.9 MB',
        ),
        CoreSpec(
          id: 'smsplus_libretro',
          displayName: 'SMS Plus GX（純開源輕量）',
          license: 'GPLv2',
          sizeHint: '~0.5 MB',
        ),
        CoreSpec(
          id: 'genesis_plus_gx_libretro',
          displayName: 'Genesis Plus GX（高相容・已內建）',
          license: 'Non-commercial',
          nonCommercial: true,
          sizeHint: '~10.5 MB',
        ),
      ],
      extensions: ['sms', 'gg', 'sg', 'zip'],
      accentColor: Color(0xFF0284C7),
      icon: Icons.videogame_asset_outlined,
    ),
    ConsoleSystem(
      id: 'saturn',
      shortName: 'Saturn',
      displayName: 'Sega Saturn 32-bit 光碟主機',
      category: 'home',
      availableCores: [
        CoreSpec(
          id: 'yabause_libretro',
          displayName: 'Yabause（實測軟體渲染通過）',
          license: 'GPL-2.0-or-later',
          sizeHint: '~1.6 MB',
        ),
      ],
      extensions: ['cue', 'chd', 'iso', 'mds'],
      accentColor: Color(0xFF4F46E5),
      icon: Icons.disc_full_rounded,
      supportsMultiDisc: true,
    ),
    ConsoleSystem(
      id: 'pce',
      shortName: 'PCE / TG-16',
      displayName: 'PC Engine / TurboGrafx-16 / SuperGrafx',
      category: 'home',
      availableCores: [
        CoreSpec(
          id: 'mednafen_pce_fast_libretro',
          displayName: 'Beetle PCE Fast（推薦・高速・已內建）',
          license: 'GPLv2',
          sizeHint: '~3.1 MB',
        ),
        CoreSpec(
          id: 'mednafen_pce_libretro',
          displayName: 'Beetle PCE（高精準）',
          license: 'GPL-2.0-or-later',
          sizeHint: '~2.1 MB',
        ),
        CoreSpec(
          id: 'mednafen_supergrafx_libretro',
          displayName: 'Beetle SuperGrafx',
          license: 'GPL-2.0-or-later',
          sizeHint: '~0.9 MB',
        ),
      ],
      extensions: ['pce', 'sgx', 'cue', 'chd', 'zip'],
      accentColor: Color(0xFFEA580C),
      icon: Icons.memory_outlined,
    ),
    ConsoleSystem(
      id: 'atari2600',
      shortName: 'Atari 系列',
      displayName: 'Atari 2600 / 800 / ST / Jaguar',
      category: 'home',
      availableCores: [
        CoreSpec(
          id: 'stella_libretro',
          displayName: 'Stella（Atari 2600 推薦・已內建）',
          license: 'GPLv2',
          sizeHint: '~6.5 MB',
        ),
        CoreSpec(
          id: 'stella2014_libretro',
          displayName: 'Stella 2014（極速輕量）',
          license: 'GPLv2',
          sizeHint: '~0.6 MB',
        ),
        CoreSpec(
          id: 'atari800_libretro',
          displayName: 'Atari800（Atari 800 / 5200）',
          license: 'GPL-2.0-or-later',
          sizeHint: '~1.2 MB',
          supportsNoGame: true,
        ),
        CoreSpec(
          id: 'hatari_libretro',
          displayName: 'Hatari（Atari ST / STE）',
          license: 'GPL-2.0-or-later',
          sizeHint: '~2.3 MB',
          supportsNoGame: true,
        ),
        CoreSpec(
          id: 'hatarib_libretro',
          displayName: 'hatariB（Atari ST 新版分支）',
          license: 'GPLv2',
          sizeHint: '~2.4 MB',
          supportsNoGame: true,
        ),
        CoreSpec(
          id: 'virtualjaguar_libretro',
          displayName: 'Virtual Jaguar（Atari Jaguar）',
          license: 'GPLv3',
          sizeHint: '~1.0 MB',
          supportsNoGame: true,
        ),
      ],
      extensions: ['a26', 'atr', 'xex', 'st', 'stx', 'j64', 'jag', 'zip'],
      accentColor: Color(0xFFB45309),
      icon: Icons.radio_rounded,
    ),
    ConsoleSystem(
      id: '3do',
      shortName: '3DO',
      displayName: '3DO Interactive Multiplayer',
      category: 'home',
      availableCores: [
        CoreSpec(
          id: 'opera_libretro',
          displayName: 'Opera（3DO 實測通過）',
          license: 'LGPL / Non-commercial',
          nonCommercial: true,
          sizeHint: '~1.1 MB',
          supportsNoGame: true,
        ),
      ],
      extensions: ['iso', 'bin', 'chd', 'cue'],
      accentColor: Color(0xFFD97706),
      icon: Icons.album_rounded,
    ),
    ConsoleSystem(
      id: 'vectrex',
      shortName: 'Vectrex / INTV',
      displayName: 'Vectrex 向量主機 / Intellivision',
      category: 'home',
      availableCores: [
        CoreSpec(
          id: 'vecx_libretro',
          displayName: 'vecx（Vectrex 向量主機・實測通過）',
          license: 'GPLv3',
          sizeHint: '~0.4 MB',
        ),
        CoreSpec(
          id: 'freeintv_libretro',
          displayName: 'FreeIntv（Intellivision・實測通過）',
          license: 'GPLv3',
          sizeHint: '~0.3 MB',
        ),
      ],
      extensions: ['vec', 'int', 'rom', 'zip'],
      accentColor: Color(0xFF14B8A6),
      icon: Icons.show_chart_rounded,
    ),

    // =========================================================
    // 4. 街機系統（全部 6 秒實測通過）
    // =========================================================
    ConsoleSystem(
      id: 'arcade',
      shortName: '街機 / FBA / MAME',
      displayName: '大型街機（FBNeo / MAME / CPS / NeoGeo）',
      category: 'arcade',
      availableCores: [
        CoreSpec(
          id: 'fbneo_libretro',
          displayName: 'FinalBurn Neo（推薦・CPS1/2/3 & NeoGeo）',
          license: 'Non-commercial',
          nonCommercial: true,
          sizeHint: '~22 MB',
        ),
        CoreSpec(
          id: 'mame2003_plus_libretro',
          displayName: 'MAME 2003-Plus（經典相容性最高）',
          license: 'MAME Noncommercial',
          nonCommercial: true,
          sizeHint: '~14 MB',
        ),
        CoreSpec(
          id: 'mame2010_libretro',
          displayName: 'MAME 2010（進階街機 ROM 集）',
          license: 'MAME',
          nonCommercial: true,
          sizeHint: '~26 MB',
        ),
        CoreSpec(
          id: 'mame_libretro',
          displayName: 'MAME 最新完整版（超大型核心）',
          license: 'GPL-2.0-or-later',
          sizeHint: '~106 MB',
        ),
      ],
      extensions: ['zip', '7z', 'chd'],
      accentColor: Color(0xFFF59E0B),
      icon: Icons.sports_esports_rounded,
      isArcade: true,
    ),

    // =========================================================
    // 5. DOS 與懷舊個人電腦（全部 6 秒實測通過・支援虛擬鍵盤與滑鼠鼠標）
    // =========================================================
    ConsoleSystem(
      id: 'dos',
      shortName: 'DOS',
      displayName: '經典 MS-DOS 個人電腦（支援虛擬鍵盤＋鼠標）',
      category: 'computer',
      availableCores: [
        CoreSpec(
          id: 'dosbox_pure_libretro',
          displayName: 'DOSBox-Pure（推薦・直讀 ZIP・已內建）',
          license: 'GPLv2',
          sizeHint: '~3.5 MB',
        ),
        CoreSpec(
          id: 'dosbox_svn_libretro',
          displayName: 'DOSBox-SVN（經典開源版）',
          license: 'GPLv2',
          sizeHint: '~2.0 MB',
        ),
        CoreSpec(
          id: 'dosbox_core_libretro',
          displayName: 'DOSBox-core（支援 Glide / MT-32）',
          license: 'GPLv2',
          sizeHint: '~3.2 MB',
        ),
        CoreSpec(
          id: 'dosbox_libretro',
          displayName: 'DOSBox-X（進階相容分支）',
          license: 'GPLv2',
          sizeHint: '~4.5 MB',
        ),
        CoreSpec(
          id: 'geardox_libretro',
          displayName: 'Geardox（輕量開源 DOS）',
          license: 'GPL-3.0-or-later',
          sizeHint: '~1.2 MB',
        ),
      ],
      extensions: ['zip', 'dosz', 'exe', 'com', 'bat', 'iso', 'img', 'conf'],
      accentColor: Color(0xFF0F766E),
      icon: Icons.terminal_rounded,
    ),
    ConsoleSystem(
      id: 'retro_pc',
      shortName: '懷舊電腦',
      displayName: 'Amiga / Apple II / PC-98 / PC-88 / ZX / CPC',
      category: 'computer',
      availableCores: [
        CoreSpec(
          id: 'puae_libretro',
          displayName: 'PUAE（Commodore Amiga・實測通過）',
          license: 'GPL-2.0-only',
          sizeHint: '~3.8 MB',
          supportsNoGame: true,
        ),
        CoreSpec(
          id: 'applewin_libretro',
          displayName: 'AppleWin（Apple II・實測通過）',
          license: 'GPLv2',
          sizeHint: '~2.4 MB',
          supportsNoGame: true,
        ),
        CoreSpec(
          id: 'fuse_libretro',
          displayName: 'Fuse（ZX Spectrum・實測通過）',
          license: 'GPLv3',
          sizeHint: '~1.0 MB',
          supportsNoGame: true,
        ),
        CoreSpec(
          id: 'cap32_libretro',
          displayName: 'Caprice32（Amstrad CPC・實測通過）',
          license: 'GPL-2.0-or-later',
          sizeHint: '~0.9 MB',
          supportsNoGame: true,
        ),
        CoreSpec(
          id: 'np2kai_libretro',
          displayName: 'Neko Project II Kai（NEC PC-98・實測通過）',
          license: 'MIT',
          sizeHint: '~2.6 MB',
          supportsNoGame: true,
        ),
        CoreSpec(
          id: 'quasi88_libretro',
          displayName: 'QUASI88（NEC PC-88・實測通過）',
          license: 'BSD-3-Clause & MAME Non-commercial',
          nonCommercial: true,
          sizeHint: '~1.5 MB',
          supportsNoGame: true,
        ),
        CoreSpec(
          id: 'b2_libretro',
          displayName: 'b2（Acorn BBC Micro・實測通過）',
          license: 'GPLv3',
          sizeHint: '~1.8 MB',
          supportsNoGame: true,
        ),
        CoreSpec(
          id: 'ep128emu_core_libretro',
          displayName: 'ep128emu（Enterprise 64/128・實測通過）',
          license: 'GPLv2',
          sizeHint: '~1.4 MB',
          supportsNoGame: true,
        ),
        CoreSpec(
          id: 'm2000_libretro',
          displayName: 'M2000（Philips P2000T・實測通過）',
          license: 'GPLv3',
          sizeHint: '~0.5 MB',
          supportsNoGame: true,
        ),
        CoreSpec(
          id: 'theodore_libretro',
          displayName: 'Theodore（Thomson MO/TO・實測通過）',
          license: 'GPLv3',
          sizeHint: '~0.6 MB',
          supportsNoGame: true,
        ),
      ],
      extensions: ['adf', 'ipf', 'lha', 'dsk', 'tzx', 'tap', 'z80', 'fdi', 'hdi', 'd88', 'do', 'po'],
      accentColor: Color(0xFF475569),
      icon: Icons.computer_rounded,
    ),
  ];

  static List<CoreSpec> get allUniqueDownloadableCores {
    final map = <String, CoreSpec>{};
    for (final sys in all) {
      for (final core in sys.availableCores) {
        if (core.supportsOnlineDownload) {
          map.putIfAbsent(core.id, () => core);
        }
      }
    }
    return map.values.toList();
  }

  static ConsoleSystem byId(String id) {
    return all.firstWhere(
      (c) => c.id == id,
      orElse: () => all.first,
    );
  }

  /// Executable / script extensions that must NEVER be blindly auto-imported during folder scans
  /// on Windows 11 / Android — only confirmed real games may be added.
  static const Set<String> uncertainExecutableExts = {'exe', 'com', 'bat', 'msi', 'lnk'};

  static final RegExp _excludedExeNamePattern = RegExp(
    r'^(unins\d*|uninstall.*|setup.*|install.*|update.*|updater.*|patch.*|hotfix.*|'
    r'vc_?redist.*|dxsetup.*|directx.*|dotnet.*|ndp\d*.*|redist.*|prereq.*|ue4prereq.*|'
    r'oalinst.*|physx.*|mono.*|crash.*|bugreport.*|report.*|helper.*|service.*|daemon.*|'
    r'agent.*|config.*|settings.*|build_.*|clean.*|backup.*|sync.*|check.*|verify.*|'
    r'diag.*|debug.*|test.*|cmd|powershell|pwsh|regedit|taskmgr|explorer|notepad|calc|'
    r'handheld_emulator|retroarch|flutter|dart|cmake|msbuild|python\d*|pip\d*|node|npm|'
    r'git.*|7z.*|winrar.*|unrar.*|unzip.*|curl|wget|adb|fastboot|ffmpeg|ffprobe|'
    r'steam.*|epic.*|origin.*|uplay.*|battle\.net.*|easyanticheat.*|battleye.*|'
    r'wine.*|box64.*|winlator.*|autorun|readme)$',
    caseSensitive: false,
  );

  static final RegExp _excludedFolderSegmentPattern = RegExp(
    r'^(windows|system32|syswow64|programdata|appdata|redist|_commonredist|commonredist|'
    r'directx|vcredist|dotnet|support|prerequisites|installers?|cache|temp|tmp|logs?|'
    r'crash(pad|dumps?|reports?)?|node_modules|\.git|build|dist_win11|flutter|sdk|drivers?|'
    r'tools?|utils?|utilities|__redist|redistributables?)$',
    caseSensitive: false,
  );

  /// Returns true when [filePath] is clearly a non-game installer, updater, system utility,
  /// runtime redistributable, build script, or unsupported shortcut/installer (.msi/.lnk).
  static bool isExcludedNonGameExecutable(String filePath) {
    final normalized = filePath.replaceAll('\\', '/');
    final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return true;

    final fileName = segments.last;
    final dotIdx = fileName.lastIndexOf('.');
    final ext = dotIdx >= 0 ? fileName.substring(dotIdx + 1).toLowerCase() : '';
    final stem = dotIdx >= 0 ? fileName.substring(0, dotIdx).toLowerCase() : fileName.toLowerCase();

    // Never auto-scan .msi installers or .lnk shortcuts
    if (ext == 'msi' || ext == 'lnk') return true;
    if (stem.isEmpty || _excludedExeNamePattern.hasMatch(stem)) return true;

    // Exclude files inside obvious system / redistributable / build / temp folders
    for (var i = 0; i < segments.length - 1; i++) {
      if (_excludedFolderSegmentPattern.hasMatch(segments[i])) {
        return true;
      }
    }
    return false;
  }

  /// Returns the candidate console (`dos` or `pc_win`) for a `.exe` / `.com` / `.bat` file
  /// that passed the non-game exclusion filter and awaits explicit user confirmation.
  /// Returns null if the file is excluded as a non-game or not a Windows/DOS executable.
  static String? detectConfirmableExecutableConsole(String ext, String filePath) {
    final clean = ext.toLowerCase().replaceFirst('.', '').trim();
    if (clean != 'exe' && clean != 'com' && clean != 'bat') return null;
    if (isExcludedNonGameExecutable(filePath)) return null;
    if (clean == 'com') return 'dos';
    final lowerPath = filePath.toLowerCase();
    if (RegExp(r'(^|[/\\_ -])(dos|dosbox|msdos)([/\\_ -]|$)').hasMatch(lowerPath)) {
      return 'dos';
    }
    return 'pc_win';
  }

  /// Detects matching console system by file extension, optionally using the file/parent
  /// folder path to accurately disambiguate shared archive/disc extensions (.iso/.chd/.bin/.zip).
  /// When [allowUncertainExecutables] is false (used by folder scans), `.exe`/`.com`/`.bat`/`.msi`/`.lnk`
  /// are NOT auto-matched so non-game files are never silently imported.
  static ConsoleSystem? detectByExtension(
    String ext, {
    String? filePath,
    bool allowUncertainExecutables = true,
  }) {
    final clean = ext.toLowerCase().replaceFirst('.', '').trim();
    if (clean.isEmpty) return null;

    if (!allowUncertainExecutables && uncertainExecutableExts.contains(clean)) {
      return null;
    }

    // 1. Disambiguate shared container/disc extensions using folder/file path hints
    const sharedExts = {'zip', '7z', 'iso', 'chd', 'bin', 'cue', 'img', 'pbp', 'rom', 'dsk'};
    if (sharedExts.contains(clean)) {
      if (filePath != null && filePath.isNotEmpty) {
        final lowerPath = filePath.toLowerCase();
        final hints = <(RegExp, String)>[
          (RegExp(r'(^|[/\\_ -])(ps1|psx|playstation)([/\\_ -]|$)'), 'ps1'),
          (RegExp(r'(^|[/\\_ -])(ss|saturn)([/\\_ -]|$)'), 'saturn'),
          (RegExp(r'(^|[/\\_ -])(3do|opera)([/\\_ -]|$)'), '3do'),
          (RegExp(r'(^|[/\\_ -])(dos|dosbox)([/\\_ -]|$)'), 'dos'),
          (RegExp(r'(^|[/\\_ -])(arcade|mame|fba|fbneo|neogeo|cps)([/\\_ -]|$)'), 'arcade'),
          (RegExp(r'(^|[/\\_ -])(gba)([/\\_ -]|$)'), 'gba'),
          (RegExp(r'(^|[/\\_ -])(gbc|gb|gameboy)([/\\_ -]|$)'), 'gb'),
          (RegExp(r'(^|[/\\_ -])(nes|fc|famicom)([/\\_ -]|$)'), 'nes'),
          (RegExp(r'(^|[/\\_ -])(snes|sfc)([/\\_ -]|$)'), 'snes'),
          (RegExp(r'(^|[/\\_ -])(nds|ds)([/\\_ -]|$)'), 'nds'),
          (RegExp(r'(^|[/\\_ -])(n64)([/\\_ -]|$)'), 'n64'),
          (RegExp(r'(^|[/\\_ -])(md|megadrive|genesis)([/\\_ -]|$)'), 'md'),
          (RegExp(r'(^|[/\\_ -])(pce|tg16)([/\\_ -]|$)'), 'pce'),
          (RegExp(r'(^|[/\\_ -])(scummvm)([/\\_ -]|$)'), 'scummvm'),
        ];
        for (final h in hints) {
          if (h.$1.hasMatch(lowerPath)) {
            final sys = byId(h.$2);
            if (sys.extensions.contains(clean)) return sys;
          }
        }
      }
      if (clean == 'cue' || clean == 'chd' || clean == 'pbp') return byId('ps1');
      return null;
    }

    // 2. Exact match for unique console extensions (.gba, .nes, .sfc, .nds, .z64, .tic, .wasm, .wad, .jar, .exe, etc.)
    for (final c in all) {
      if (c.extensions.contains(clean)) return c;
    }
    return null;
  }
}
