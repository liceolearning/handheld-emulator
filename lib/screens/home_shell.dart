import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../models/console_system.dart';
import '../models/emulator_models.dart';
import '../services/app_controller.dart';
import '../services/core_download_service.dart';
import 'console_detail_screen.dart';
import 'free_games_screen.dart';
import 'game_actions_helper.dart';
import 'game_play_screen.dart';
import 'netplay_screen.dart';
import 'pc_translation_screen.dart';
import 'tools_screens.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.controller});
  final AppController controller;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _selectedTab = 0;
  String _consoleCategory = 'all';
  String _gameSearch = '';
  bool _favoritesOnly = false;
  bool _busyZipTransfer = false;
  bool _isScanningFolder = false;

  Future<void> _importRoms() async {
    final files = await FilePicker.pickFiles();
    if (files.isEmpty) return;
    var count = 0;
    for (final f in files) {
      if (f.path != null) {
        await widget.controller.importRomFile(File(f.path!));
        count++;
      }
    }
    if (mounted && count > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已匯入 $count 款遊戲')),
      );
    }
  }

  Future<void> _scanFolder() async {
    if (_isScanningFolder) return;
    final uri = await FilePicker.pickDirectory(
      dialogTitle: '選擇要深度掃描（含全部子資料夾）的遊戲資料夾',
    );
    if (uri == null) return;
    setState(() => _isScanningFolder = true);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('正在自動掃描資料夾與全部子資料夾（非遊戲執行檔會自動排除），請稍候...'),
          duration: Duration(seconds: 2),
        ),
      );
    }
    try {
      final res = await widget.controller.scanUriForRoms(uri);
      if (!mounted) return;
      var confirmedExeCount = 0;
      if (res.pendingExecutables.isNotEmpty) {
        confirmedExeCount = await showConfirmExecutablesDialog(
          context,
          widget.controller,
          res.pendingExecutables,
        );
      }
      if (!mounted) return;
      final summary = confirmedExeCount > 0
          ? '${res.message} · 已加入您確認的 $confirmedExeCount 款執行檔遊戲'
          : res.message;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(summary), duration: const Duration(seconds: 4)),
      );
    } finally {
      if (mounted) setState(() => _isScanningFolder = false);
    }
  }

  Future<void> _openCustomRomsDirDialog() async {
    final c = widget.controller;
    final ctrl = TextEditingController(
      text: c.settings.customRomsDirPath.isNotEmpty
          ? c.settings.customRomsDirPath
          : c.settings.customRomsTreeUri,
    );
    String? pickedTreeUri = c.settings.customRomsTreeUri.isNotEmpty
        ? c.settings.customRomsTreeUri
        : null;

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('自訂遊戲所在資料夾'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '目前使用資料夾：\n${c.displayRomsDirPath}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                decoration: const InputDecoration(
                  labelText: '遊戲資料夾路徑（留空則恢復預設）',
                  hintText: '例：/storage/emulated/0/Games 或 D:\\ROMs',
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: () async {
                      final uri = await FilePicker.pickDirectory(
                        dialogTitle: '選擇預設遊戲資料夾',
                      );
                      if (uri == null) return;
                      if (uri.scheme == 'content') {
                        pickedTreeUri = uri.toString();
                        final decoded =
                            await c.pcTranslationService.persistAndroidTreeUri(pickedTreeUri!) ??
                                AppController.decodeAndroidTreeUri(pickedTreeUri!);
                        ctrl.text = decoded;
                      } else {
                        pickedTreeUri = null;
                        ctrl.text = uri.scheme == 'file' ? uri.toFilePath() : uri.toString();
                      }
                    },
                    icon: const Icon(Icons.folder_open_rounded, size: 18),
                    label: const Text('瀏覽資料夾'),
                  ),
                  OutlinedButton(
                    onPressed: () {
                      pickedTreeUri = null;
                      ctrl.clear();
                    },
                    child: const Text('恢復預設路徑'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '說明：變更路徑後僅儲存設定，不會自動掃描遊戲；如需匯入遊戲請手動點「掃描資料夾」。',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(c.strings.t('cancel')),
          ),
          FilledButton(
            onPressed: () async {
              final val = ctrl.text.trim();
              final treeToSave = val.isEmpty
                  ? ''
                  : (val.startsWith('content://') ? val : (pickedTreeUri ?? ''));
              await c.setCustomRomsDirectory(val, treeUri: treeToSave);
              if (!ctx.mounted) return;
              Navigator.pop(ctx);
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      val.isNotEmpty
                          ? '已儲存遊戲資料夾路徑：${c.displayRomsDirPath}（未自動掃描）'
                          : '已恢復為預設遊戲資料夾路徑',
                    ),
                  ),
                );
              }
            },
            child: const Text('儲存路徑'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDeleteSaveSlot(SaveSlotRecord rec) async {
    final c = widget.controller;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('刪除本機遊戲存檔'),
        content: Text(
          '確定要刪除「${rec.gameTitle}」的本機存檔（${rec.slotFileName}）嗎？\n'
          '（僅刪除本機檔案，不會影響您已備份在 Google 雲端硬碟的檔案。）',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(c.strings.t('cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('確認刪除'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await c.deleteSaveSlot(rec);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已刪除本機存檔：${rec.gameTitle} (${rec.slotFileName})')),
        );
      }
    }
  }

  Future<void> _exportSavesToZip() async {
    if (_busyZipTransfer) return;
    setState(() => _busyZipTransfer = true);
    try {
      final bytes = await widget.controller.exportAllSavesToZipBytes();
      final now = DateTime.now();
      final stamp =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
      final savedUri = await FilePicker.saveFile(
        dialogTitle: '選擇儲存位置（可直接點左側「Google 雲端硬碟」）',
        fileName: 'handheld_emu_saves_$stamp.zip',
        bytes: bytes,
        mimeType: 'application/zip',
      );
      if (mounted) {
        if (savedUri != null) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('存檔壓縮備份 (.zip) 已匯出完成！無需任何 Google Cloud 設定。'),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('打包匯出存檔失敗：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyZipTransfer = false);
    }
  }

  Future<void> _importSavesFromZip() async {
    if (_busyZipTransfer) return;
    setState(() => _busyZipTransfer = true);
    try {
      final files = await FilePicker.pickFiles(
        dialogTitle: '從 Google 雲端硬碟或本機選擇備份 .zip',
        type: FileType.custom,
        allowedExtensions: ['zip'],
      );
      if (files.isEmpty || files.first.path == null) return;
      final res = await widget.controller.importSavesFromZipFile(File(files.first.path!));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(res.message)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('匯入還原存檔失敗：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyZipTransfer = false);
    }
  }

  Future<void> _pickCloudSyncFolder() async {
    final uri = await FilePicker.pickDirectory(
      dialogTitle: '選擇自動同步資料夾（如 Win11 Google 雲端硬碟資料夾或 FolderSync 資料夾）',
    );
    if (uri == null) return;
    final raw = uri.scheme == 'file' ? uri.toFilePath() : uri.toString();
    final path = AppController.decodeAndroidTreeUri(raw);
    await widget.controller.setCloudSyncFolder(path);
    final res = await widget.controller.syncAllWithMirrorFolder();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(res.message)));
    }
  }

  Future<void> _importOAuthJson() async {
    final files = await FilePicker.pickFiles(
      dialogTitle: '選擇 Google Cloud 下載的 client_secret.json',
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (files.isEmpty || files.first.path == null) return;
    final res = await widget.controller.importGoogleOAuthJsonFile(File(files.first.path!));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(res.message)));
    }
  }

  void _openOAuthSetupDialog() {
    final c = widget.controller;
    final idCtrl = TextEditingController(text: c.settings.oauthClientId);
    final secretCtrl = TextEditingController(text: c.settings.oauthClientSecret);

    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(c.strings.t('drive_oauth_config')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                c.strings.t('drive_scope_note'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                onPressed: () async {
                  Navigator.pop(ctx);
                  await _importOAuthJson();
                },
                icon: const Icon(Icons.upload_file_rounded, size: 18),
                label: const Text('一鍵匯入 client_secret.json（免手動複製）'),
              ),
              const SizedBox(height: 12),
              const Text(
                '或手動貼上 Google Cloud「電腦版應用程式」憑證：\n'
                '1. 開啟 Google Cloud Console → 啟用 Google Drive API\n'
                '2. Google 驗證平台選「外部」，將自己的 Gmail 加入「測試使用者」\n'
                '3. 建立「電腦版應用程式」OAuth 用戶端，下載 JSON 一鍵匯入或貼至下方',
                style: TextStyle(fontSize: 12, height: 1.5),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: idCtrl,
                decoration: const InputDecoration(labelText: 'Google OAuth Client ID'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: secretCtrl,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Client Secret（用戶端密鑰）',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(c.strings.t('cancel')),
          ),
          FilledButton(
            onPressed: () async {
              await c.updateOAuthConfig(idCtrl.text, secretCtrl.text);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: Text(c.strings.t('save')),
          ),
        ],
      ),
    );
  }

  Future<void> _signInGoogleDrive() async {
    final c = widget.controller;
    if (c.settings.oauthClientId.trim().isEmpty) {
      _openOAuthSetupDialog();
      return;
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('正在開啟 Google 授權頁面，授權後請立即切回「掌機模擬器」完成連線...'),
          duration: Duration(seconds: 4),
        ),
      );
    }
    final res = await c.driveService.signInWithOAuth(
      clientId: c.settings.oauthClientId,
      clientSecret: c.settings.oauthClientSecret,
      onAuthCodeReceived: () => c.pcTranslationService.bringAppToForeground(),
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(res.message), duration: const Duration(seconds: 5)),
      );
      setState(() {});
    }
    if (res.ok) {
      await c.syncAllWithGoogleDrive();
    }
  }

  void _showConflictDialog(SaveSlotRecord record) {
    final s = widget.controller.strings;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('resolve_conflict')),
        content: Text(
          '${record.gameTitle} (${record.slotFileName})\n\n'
          '本機更新時間：${record.localUpdatedAt.toLocal().toString().substring(0, 16)}\n'
          '雲端更新時間：${record.cloudUpdatedAt?.toLocal().toString().substring(0, 16) ?? "-"}\n\n'
          '請選擇要保留哪一份存檔，避免覆蓋重要進度：',
        ),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await widget.controller.resolveConflictUseCloud(record);
            },
            child: Text(s.t('use_cloud')),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await widget.controller.resolveConflictKeepLocal(record);
            },
            child: Text(s.t('keep_local')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final s = c.strings;
    final isWide = MediaQuery.of(context).size.width >= 760;

    final pages = [
      _buildConsolesTab(context),
      _buildLibraryTab(context),
      _buildCloudSavesTab(context),
      _buildSettingsTab(context),
    ];

    final destinations = [
      (Icons.grid_view_rounded, s.t('tab_consoles')),
      (Icons.sports_esports_rounded, s.t('tab_library')),
      (Icons.cloud_sync_rounded, s.t('tab_saves')),
      (Icons.settings_rounded, s.t('tab_settings')),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Icon(Icons.gamepad_rounded, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                s.t('app_name'),
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '免費無版權遊戲庫',
            icon: const Icon(Icons.card_giftcard_rounded),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => FreeGamesStoreScreen(controller: c)),
              );
            },
          ),
          IconButton(
            tooltip: '多人聯網對戰',
            icon: const Icon(Icons.hub_rounded),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => NetplayScreen(controller: c)),
              );
            },
          ),
          IconButton(
            tooltip: s.t('core_manager'),
            icon: const Icon(Icons.download_for_offline_outlined),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => CoreBiosManagerScreen(controller: c)),
              );
            },
          ),
          IconButton(
            tooltip: s.t('theme_mode'),
            icon: Icon(
              c.settings.themeMode == ThemeMode.dark
                  ? Icons.light_mode_rounded
                  : Icons.dark_mode_rounded,
            ),
            onPressed: () {
              final next = c.settings.themeMode == ThemeMode.dark
                  ? ThemeMode.light
                  : ThemeMode.dark;
              c.setThemeMode(next);
            },
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Row(
        children: [
          if (isWide)
            NavigationRail(
              selectedIndex: _selectedTab,
              onDestinationSelected: (i) => setState(() => _selectedTab = i),
              labelType: NavigationRailLabelType.all,
              destinations: destinations
                  .map((d) => NavigationRailDestination(
                        icon: Icon(d.$1),
                        label: Text(d.$2),
                      ))
                  .toList(),
            ),
          Expanded(child: pages[_selectedTab]),
        ],
      ),
      bottomNavigationBar: isWide
          ? null
          : NavigationBar(
              selectedIndex: _selectedTab,
              onDestinationSelected: (i) => setState(() => _selectedTab = i),
              destinations: destinations
                  .map((d) => NavigationDestination(icon: Icon(d.$1), label: d.$2))
                  .toList(),
            ),
      floatingActionButton: _selectedTab == 1
          ? FloatingActionButton.extended(
              onPressed: _importRoms,
              icon: const Icon(Icons.add_rounded),
              label: Text(s.t('import_rom')),
            )
          : null,
    );
  }

  // --- Tab 1: Consoles ---
  Widget _buildConsolesTab(BuildContext context) {
    final c = widget.controller;
    final s = c.strings;
    final width = MediaQuery.of(context).size.width;
    // Requirement #6: On Windows 11 / 1920x1080 displays, shrink console tiles to HALF size
    // (8 columns on 1920x1080 instead of 4 = ~50% width & ~50% height per tile).
    final isCompactDesktop = Platform.isWindows || width >= 720;
    final crossAxisCount = width >= 1500
        ? 8
        : width >= 1200
            ? 7
            : width >= 960
                ? 6
                : width >= 720
                    ? 4
                    : 2;

    final allVisibleConsoles = ConsoleCatalog.all.where((sys) {
      if (kGooglePlayBuild && !Platform.isWindows && sys.isPcTranslationLayer) {
        return false;
      }
      return true;
    }).toList();

    final filtered = allVisibleConsoles.where((sys) {
      if (_consoleCategory == 'all') return true;
      return sys.category == _consoleCategory;
    }).toList();

    return ListView(
      padding: EdgeInsets.all(isCompactDesktop ? 12 : 16),
      children: [
        Card(
          child: Padding(
            padding: EdgeInsets.all(isCompactDesktop ? 12 : 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: isCompactDesktop ? 18 : 22,
                      backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                      child: Icon(
                        Icons.verified_user_rounded,
                        size: isCompactDesktop ? 20 : 24,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(s.t('app_name'), style: Theme.of(context).textTheme.titleMedium),
                          const SizedBox(height: 2),
                          Text(s.t('app_subtitle'), style: Theme.of(context).textTheme.bodySmall),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => CoreBiosManagerScreen(controller: c)),
                        );
                      },
                      icon: Icon(
                        kGooglePlayBuild
                            ? Icons.verified_rounded
                            : Icons.download_rounded,
                        size: 18,
                      ),
                      label: Text(
                        kGooglePlayBuild
                            ? '內建合規核心 (${c.bundledCoresById.length})'
                            : s.t('download_core'),
                      ),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => FreeGamesStoreScreen(controller: c)),
                        );
                      },
                      icon: const Icon(Icons.card_giftcard_rounded, size: 18),
                      label: const Text('免費無版權遊戲'),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: () => showBatchConsoleCoverDownloadDialog(context, c),
                      icon: const Icon(Icons.image_search_rounded, size: 18),
                      label: const Text('下載全部主機縮圖'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => NetplayScreen(controller: c)),
                        );
                      },
                      icon: const Icon(Icons.hub_rounded, size: 18),
                      label: const Text('多人聯網'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              ('all', '全部主機 (${allVisibleConsoles.length})'),
              if (!kGooglePlayBuild || Platform.isWindows) ('pc_layer', 'PC 轉譯層'),
              ('free_open', '免費無版權開源 (8)'),
              ('handheld', '掌機'),
              ('home', '家用機'),
              ('arcade', '街機'),
              ('computer', '懷舊電腦'),
            ].map((item) {
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(item.$2),
                  selected: _consoleCategory == item.$1,
                  onSelected: (_) => setState(() => _consoleCategory = item.$1),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '提示：點擊各主機卡片右上角相機圖示（或長按卡片），即可網路下載或自訂該主機縮圖。',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 10),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: filtered.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            mainAxisSpacing: isCompactDesktop ? 8 : 12,
            crossAxisSpacing: isCompactDesktop ? 8 : 12,
            childAspectRatio: isCompactDesktop ? 1.15 : 1.22,
          ),
          itemBuilder: (context, idx) {
            final sys = filtered[idx];
            final gameCount = c.games.where((g) => g.consoleId == sys.id).length;
            final coreReady = c.hasAnyCoreForConsole(sys);

            return Card(
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => sys.isPcTranslationLayer
                          ? PcTranslationScreen(controller: c)
                          : ConsoleDetailScreen(controller: c, console: sys),
                    ),
                  );
                },
                onLongPress: () => showConsoleCoverDialog(context, c, sys),
                child: Padding(
                  padding: EdgeInsets.all(isCompactDesktop ? 8 : 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          buildConsoleThumbnail(
                            context,
                            c,
                            sys,
                            size: isCompactDesktop ? 32 : 40,
                            interactive: true,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Flexible(
                                      child: Container(
                                        padding: EdgeInsets.symmetric(
                                          horizontal: isCompactDesktop ? 5 : 7,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: sys.isPcTranslationLayer
                                              ? const Color(0xFF0EA5E9).withValues(alpha: 0.18)
                                              : sys.isPhase2
                                                  ? Colors.orange.withValues(alpha: 0.18)
                                                  : coreReady
                                                      ? Colors.green.withValues(alpha: 0.18)
                                                      : Theme.of(context)
                                                          .colorScheme
                                                          .surfaceContainerHighest,
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          sys.isPcTranslationLayer
                                              ? (Platform.isWindows ? 'Win11' : 'Wine')
                                              : sys.isPhase2
                                                  ? s.t('phase2_badge')
                                                  : coreReady
                                                      ? s.t('core_ready')
                                                      : '$gameCount',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: isCompactDesktop ? 9.5 : 11,
                                            fontWeight: FontWeight.w600,
                                            color: sys.isPcTranslationLayer
                                                ? const Color(0xFF0EA5E9)
                                                : sys.isPhase2
                                                    ? Colors.orange
                                                    : coreReady
                                                        ? Colors.green
                                                        : null,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 2),
                                    InkWell(
                                      borderRadius: BorderRadius.circular(8),
                                      onTap: () => showConsoleCoverDialog(context, c, sys),
                                      child: Padding(
                                        padding: const EdgeInsets.all(2),
                                        child: Icon(
                                          Icons.photo_camera_outlined,
                                          size: isCompactDesktop ? 13 : 16,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurfaceVariant
                                              .withValues(alpha: 0.75),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const Spacer(),
                      Text(
                        sys.shortName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: isCompactDesktop ? 13 : 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        sys.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              fontSize: isCompactDesktop ? 10.5 : 12,
                            ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  // --- Tab 2: My Games Library ---
  Widget _buildLibraryTab(BuildContext context) {
    final c = widget.controller;
    final s = c.strings;

    // Requirement #9: Most recently launched game is ALWAYS at the very top
    final list = c.sortedGamesByRecent.where((g) {
      if (_favoritesOnly && !g.isFavorite) return false;
      if (_gameSearch.isNotEmpty) {
        final q = _gameSearch.toLowerCase();
        if (!g.title.toLowerCase().contains(q) && !g.consoleId.toLowerCase().contains(q)) {
          return false;
        }
      }
      return true;
    }).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search_rounded),
                  hintText: s.t('search_games'),
                ),
                onChanged: (v) => setState(() => _gameSearch = v),
              ),
            ),
            const SizedBox(width: 8),
            FilterChip(
              label: Text(s.t('favorites_only')),
              selected: _favoritesOnly,
              onSelected: (v) => setState(() => _favoritesOnly = v),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: _isScanningFolder ? null : _scanFolder,
              icon: _isScanningFolder
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.folder_copy_rounded, size: 18),
              label: Text(_isScanningFolder ? '深度掃描中...' : s.t('scan_folder')),
            ),
            FilledButton.tonalIcon(
              onPressed: _openCustomRomsDirDialog,
              icon: const Icon(Icons.create_new_folder_outlined, size: 18),
              label: const Text('遊戲資料夾'),
            ),
            FilledButton.tonalIcon(
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => FreeGamesStoreScreen(controller: c)),
                );
              },
              icon: const Icon(Icons.card_giftcard_rounded, size: 18),
              label: const Text('免費無版權遊戲'),
            ),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => WifiTransferScreen(controller: c)),
                );
              },
              icon: const Icon(Icons.wifi_tethering_rounded, size: 18),
              label: Text(s.t('wifi_transfer')),
            ),
            OutlinedButton.icon(
              onPressed: () => showBatchWifiCoverDownloadDialog(context, c),
              icon: const Icon(Icons.wifi_rounded, size: 18),
              label: const Text('Wi-Fi 一鍵下載縮圖'),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
              onPressed: c.games.isEmpty ? null : () => showRemoveAllGamesDialog(context, c),
              icon: const Icon(Icons.delete_sweep_rounded, size: 18),
              label: const Text('一鍵移除全部遊戲'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '排序：最近／最新啟動的遊戲自動置頂 · 掃描資料夾會遞迴掃描全部子資料夾。',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 10),
        if (list.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                children: [
                  const Icon(Icons.sports_esports_outlined, size: 52, color: Colors.grey),
                  const SizedBox(height: 12),
                  Text(s.t('no_games_title'), style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 6),
                  Text(s.t('no_games_desc'), textAlign: TextAlign.center),
                ],
              ),
            ),
          )
        else
          ...list.map((g) {
            final sys = ConsoleCatalog.byId(g.consoleId);
            final activeCore = c.resolveSelectedCoreSpec(g);
            final hasCustomCtrl =
                c.gameControlProfiles[g.romHash]?.useCustomOverride ?? false;
            return Card(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => launchGameWithDiagnostics(context, c, g),
                onLongPress: () => showResetGameCoreDialog(context, c, g),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: buildGameThumbnail(context, c, g),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      g.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                        height: 1.25,
                                      ),
                                    ),
                                  ),
                                ),
                                PopupMenuButton<String>(
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                  onSelected: (action) async {
                                    switch (action) {
                                      case 'cover':
                                        await showGameCoverDialog(context, c, g);
                                      case 'core':
                                        await showPreLaunchCorePickerSheet(context, c, g);
                                      case 'reset_core':
                                        await showResetGameCoreDialog(context, c, g);
                                      case 'rename':
                                        await showRenameGameDialog(context, c, g);
                                      case 'rename_file':
                                        await showRenameGameFileDialog(context, c, g);
                                      case 'controls':
                                        await Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (_) =>
                                                ControlMappingScreen(controller: c, game: g),
                                          ),
                                        );
                                      case 'fav':
                                        await c.toggleFavorite(g);
                                      case 'delete':
                                        await showDeleteGameDialog(context, c, g);
                                    }
                                  },
                                  itemBuilder: (_) => [
                                    const PopupMenuItem(value: 'cover', child: Text('設定／更換遊戲縮圖')),
                                    const PopupMenuItem(value: 'core', child: Text('設定合規核心')),
                                    const PopupMenuItem(value: 'reset_core', child: Text('重置合規核心')),
                                    PopupMenuItem(value: 'rename', child: Text(s.t('rename_game'))),
                                    if (!g.isBuiltInDemo)
                                      const PopupMenuItem(
                                        value: 'rename_file',
                                        child: Text('修改遊戲檔案名稱（實際 ROM 檔名）'),
                                      ),
                                    PopupMenuItem(
                                      value: 'controls',
                                      child: Text(s.t('per_game_controls')),
                                    ),
                                    PopupMenuItem(
                                      value: 'fav',
                                      child: Text(g.isFavorite ? '取消收藏' : s.t('favorite')),
                                    ),
                                    PopupMenuItem(value: 'delete', child: Text(s.t('delete_game'))),
                                  ],
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Expanded(
                                  child: Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Text(sys.shortName, style: const TextStyle(fontSize: 12)),
                                      buildGameStatusBadge(context, c, g),
                                      if (g.lastPlayedAt != null)
                                        Text(
                                          '最近 ${g.lastPlayedAt!.toLocal().toString().substring(5, 16)}',
                                          style: const TextStyle(fontSize: 11, color: Colors.amber),
                                        ),
                                      Text(
                                        '核心：${activeCore.displayName.split("（").first}',
                                        style: const TextStyle(fontSize: 11),
                                      ),
                                      if (hasCustomCtrl)
                                        const Text(
                                          '專屬按鍵',
                                          style: TextStyle(fontSize: 11, color: Colors.cyan),
                                        ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: FilledButton(
                                    style: FilledButton.styleFrom(
                                      minimumSize: const Size(0, 32),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 4,
                                      ),
                                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                      textStyle: const TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    onPressed: () => launchGameWithDiagnostics(context, c, g),
                                    child: Text(s.t('play_now')),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }),
      ],
    );
  }

  // --- Tab 3: Simplified Cloud Saves (Zero-OAuth ZIP / Mirror Folder / Advanced Drive API) ---
  Widget _buildCloudSavesTab(BuildContext context) {
    final c = widget.controller;
    final s = c.strings;
    final signedIn = c.driveService.isSignedIn;
    final hasMirrorFolder = c.settings.cloudSyncFolderPath.trim().isNotEmpty;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (c.lastSyncBanner != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Card(
              color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.45),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  children: [
                    Icon(Icons.check_circle_outline_rounded,
                        size: 18, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        c.lastSyncBanner!,
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

        // Tier 1: Simplest — Zero-OAuth Direct ZIP Save/Restore to Google Drive
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: Colors.green.withValues(alpha: 0.16),
                      child: const Icon(Icons.bolt_rounded, color: Colors.green),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '方式一：免設定！一鍵打包備份到 Google 雲端硬碟（推薦）',
                            style: Theme.of(context).textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '完全不用開 Google Cloud、不用申請金鑰、永不過期。點「匯出存檔包」後直接選取手機／電腦內建的「Google 雲端硬碟」即可！',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _busyZipTransfer ? null : _exportSavesToZip,
                      icon: const Icon(Icons.cloud_upload_rounded, size: 18),
                      label: const Text('匯出存檔包 (.zip) 到雲端硬碟'),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: _busyZipTransfer ? null : _importSavesFromZip,
                      icon: const Icon(Icons.cloud_download_rounded, size: 18),
                      label: const Text('從雲端硬碟選取 .zip 還原'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // Tier 2: Zero-OAuth Automatic Dual-Copy Sync Folder
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: Colors.blue.withValues(alpha: 0.16),
                      child: const Icon(Icons.folder_shared_rounded, color: Colors.blue),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '方式二：免 OAuth 自動雙份同步資料夾',
                            style: Theme.of(context).textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Win11 可直接指定桌面版 Google 雲端硬碟資料夾（如 G:\\我的雲端硬碟\\掌機模擬器存檔）；Android 可指定 FolderSync／DriveSync 同步資料夾，每次存檔自動雙份寫入。',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (hasMirrorFolder) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      color: Colors.blue.withValues(alpha: 0.10),
                    ),
                    child: Text(
                      '目前同步資料夾：${AppController.decodeAndroidTreeUri(c.settings.cloudSyncFolderPath)}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: _pickCloudSyncFolder,
                      icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                      label: Text(hasMirrorFolder ? '更換同步資料夾' : '選擇同步資料夾'),
                    ),
                    if (hasMirrorFolder) ...[
                      FilledButton.icon(
                        onPressed: () async {
                          final res = await c.syncAllWithMirrorFolder();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(res.message)),
                            );
                          }
                        },
                        icon: const Icon(Icons.sync_rounded, size: 18),
                        label: const Text('立即雙向同步'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => c.setCloudSyncFolder(''),
                        icon: const Icon(Icons.link_off_rounded, size: 18),
                        label: const Text('取消連結'),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // Tier 3: Advanced — Google Drive API Direct Sync (Collapsed by default + 1-tap JSON import)
        Card(
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            leading: Icon(
              signedIn ? Icons.cloud_done_rounded : Icons.cloud_queue_rounded,
              color: signedIn ? Colors.green : Theme.of(context).colorScheme.primary,
            ),
            title: Text(
              '方式三（進階）：Google Drive API 背景直連',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
            ),
            subtitle: Text(
              signedIn
                  ? '${s.t('drive_connected')} · ${c.driveService.userEmail ?? ""}'
                  : '進階玩家專用（支援一鍵匯入 client_secret.json）',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            initiallyExpanded: signedIn,
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              Text(s.t('drive_scope_note'), style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (!signedIn)
                    FilledButton.icon(
                      onPressed: _signInGoogleDrive,
                      icon: const Icon(Icons.login_rounded),
                      label: Text(s.t('drive_login')),
                    )
                  else ...[
                    FilledButton.icon(
                      onPressed: c.isSyncing ? null : () => c.syncAllWithGoogleDrive(),
                      icon: c.isSyncing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.sync_rounded),
                      label: Text(s.t('drive_sync_now')),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        await c.driveService.signOut();
                        setState(() {});
                      },
                      icon: const Icon(Icons.logout_rounded),
                      label: Text(s.t('drive_logout')),
                    ),
                  ],
                  FilledButton.tonalIcon(
                    onPressed: _importOAuthJson,
                    icon: const Icon(Icons.upload_file_rounded, size: 18),
                    label: const Text('一鍵匯入 client_secret.json'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _openOAuthSetupDialog,
                    icon: const Icon(Icons.key_rounded, size: 18),
                    label: Text(s.t('drive_oauth_config')),
                  ),
                ],
              ),
            ],
          ),
        ),

        const SizedBox(height: 16),
        Text(
          '${s.t('dual_copy_badge')} (${c.saveSlots.length})',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        if (c.saveSlots.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                '目前尚未建立遊戲存檔。\n在遊戲中點「快存／暫存」時，系統會於本機儲存一份，並可透過上方任一方式備份至雲端硬碟。',
                textAlign: TextAlign.center,
              ),
            ),
          )
        else
          ...c.saveSlots.map((rec) {
            final sys = ConsoleCatalog.byId(rec.consoleId);
            final (badgeText, badgeColor) = switch (rec.syncStatus) {
              SyncStatus.synced => (s.t('status_synced'), Colors.green),
              SyncStatus.localOnly => (s.t('status_local_only'), Colors.orange),
              SyncStatus.cloudOnly => (s.t('status_cloud_only'), Colors.blue),
              SyncStatus.conflict => (s.t('status_conflict'), Colors.red),
              SyncStatus.uploading => ('上傳中...', Colors.cyan),
            };
            final slotTitle = rec.slotIndex == SaveSlotRecord.sramSlot
                ? s.t('sram_label')
                : rec.slotIndex == SaveSlotRecord.quickSlot
                    ? s.t('quick_slot_label')
                    : '${s.t('slot_label')} #${rec.slotIndex}';
            return Card(
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: sys.accentColor.withValues(alpha: 0.16),
                  child: Icon(sys.icon, color: sys.accentColor),
                ),
                title: Text('${rec.gameTitle} · $slotTitle'),
                subtitle: Text(
                  '本機：${rec.localUpdatedAt.toLocal().toString().substring(0, 16)}\n狀態：$badgeText',
                ),
                isThreeLine: true,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (rec.syncStatus == SyncStatus.conflict)
                      FilledButton(
                        onPressed: () => _showConflictDialog(rec),
                        child: Text(s.t('resolve_conflict')),
                      )
                    else
                      IconButton(
                        tooltip: signedIn
                            ? '手動上傳至 Google Drive API'
                            : hasMirrorFolder
                                ? '手動備份至同步資料夾'
                                : '請使用上方方式一匯出 .zip',
                        icon: Icon(Icons.cloud_upload_outlined, color: badgeColor),
                        onPressed: signedIn
                            ? () => c.uploadRecordToDrive(rec)
                            : hasMirrorFolder
                                ? () => c.mirrorRecordToSyncFolder(rec)
                                : null,
                      ),
                    IconButton(
                      tooltip: '刪除本機存檔',
                      icon: const Icon(Icons.delete_outline_rounded, color: Colors.redAccent),
                      onPressed: () => _confirmDeleteSaveSlot(rec),
                    ),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }

  // --- Tab 4: Settings Center ---
  Widget _buildSettingsTab(BuildContext context) {
    final c = widget.controller;
    final s = c.strings;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(s.t('sec_appearance'), style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.palette_outlined),
                title: Text(s.t('theme_mode')),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: SegmentedButton<ThemeMode>(
                    segments: [
                      ButtonSegment(
                        value: ThemeMode.dark,
                        icon: const Icon(Icons.dark_mode_rounded, size: 16),
                        label: Text(s.t('theme_dark')),
                      ),
                      ButtonSegment(
                        value: ThemeMode.light,
                        icon: const Icon(Icons.light_mode_rounded, size: 16),
                        label: Text(s.t('theme_light')),
                      ),
                      ButtonSegment(
                        value: ThemeMode.system,
                        icon: const Icon(Icons.brightness_auto_rounded, size: 16),
                        label: Text(s.t('theme_system')),
                      ),
                    ],
                    selected: {c.settings.themeMode},
                    onSelectionChanged: (set) => c.setThemeMode(set.first),
                  ),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.translate_rounded),
                title: Text(s.t('language_label')),
                trailing: DropdownButton<AppLanguage>(
                  value: c.settings.language,
                  underline: const SizedBox.shrink(),
                  items: AppLanguage.values
                      .map((l) => DropdownMenuItem(value: l, child: Text(l.nativeName)))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) c.setLanguage(v);
                  },
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.screen_rotation_rounded),
                title: Text(s.t('orientation_mode')),
                subtitle: Text(c.settings.orientationMode.label),
                trailing: DropdownButton<ScreenOrientationMode>(
                  value: c.settings.orientationMode,
                  underline: const SizedBox.shrink(),
                  items: ScreenOrientationMode.values
                      .map((m) => DropdownMenuItem(
                            value: m,
                            child: Text(
                              m == ScreenOrientationMode.autoSensor
                                  ? '自動感應'
                                  : m == ScreenOrientationMode.landscapeOnly
                                      ? '鎖定橫屏'
                                      : '鎖定豎屏',
                            ),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) c.setOrientationMode(v);
                  },
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Text(s.t('sec_emulation'), style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.folder_special_rounded, color: Colors.amber),
                title: Text(s.t('custom_roms_folder')),
                subtitle: Text(
                  c.displayRomsDirPath,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _openCustomRomsDirDialog,
              ),
              if (Platform.isAndroid && !kGooglePlayBuild) ...[
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.admin_panel_settings_outlined, color: Colors.amber),
                  title: const Text('授權寫入自訂資料夾（所有檔案存取權）'),
                  subtitle: const Text(
                    '開啟後，下載免費遊戲與 Wi-Fi 傳檔可直接寫入 /storage/emulated/0/... 自訂資料夾',
                  ),
                  trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                  onTap: () async {
                    await c.pcTranslationService.requestAllFilesPermission();
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('請在系統設定頁開啟「允許管理所有檔案」後返回本 App。'),
                      ),
                    );
                  },
                ),
              ],
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.folder_delete_outlined, color: Colors.orangeAccent),
                title: const Text('管理／刪除內建預設 ROM 檔案（部分／全部）'),
                subtitle: Text(
                  c.defaultRomsDir.path,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => InternalRomFilesManagerScreen(controller: c),
                  ),
                ),
              ),
              const Divider(height: 1),
              SwitchListTile(
                secondary: const Icon(Icons.cloud_sync_outlined),
                title: Text(s.t('auto_sync')),
                value: c.settings.autoSyncDrive,
                onChanged: (v) => c.updateEmulationSettings(autoSyncDrive: v),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.fast_rewind_rounded),
                title: Text(s.t('enable_rewind')),
                value: c.settings.enableRewind,
                onChanged: (v) => c.updateEmulationSettings(enableRewind: v),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.vibration_rounded),
                title: Text(s.t('vibrate_feedback')),
                value: c.settings.vibrateFeedback,
                onChanged: (v) => c.updateEmulationSettings(vibrateFeedback: v),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.speed_rounded),
                title: Text(s.t('show_fps_default')),
                value: c.settings.showFps,
                onChanged: (v) => c.updateEmulationSettings(showFps: v),
              ),
              ListTile(
                leading: const Icon(Icons.auto_fix_high_rounded),
                title: Text(s.t('default_shader')),
                trailing: DropdownButton<VideoFilterMode>(
                  value: c.settings.videoFilter,
                  underline: const SizedBox.shrink(),
                  items: VideoFilterMode.values
                      .map((m) => DropdownMenuItem(value: m, child: Text(m.label)))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) c.updateEmulationSettings(videoFilter: v);
                  },
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Text(s.t('sec_tools'), style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.storefront_rounded, color: Colors.teal),
                title: Text(s.t('free_games_store')),
                subtitle: const Text('18 款無版權免費遊戲（標示容量、單個下載或一鍵全下載）'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => FreeGamesStoreScreen(controller: c)),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.public_rounded, color: Colors.indigoAccent),
                title: Text(s.t('netplay_title')),
                subtitle: const Text('同區網自動探索／直連 IP（手機與 Win11 跨機 1P–4P 聯網對戰）'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => NetplayScreen(controller: c)),
                ),
              ),
              const Divider(height: 1),
              if (!kGooglePlayBuild || Platform.isWindows) ...[
                ListTile(
                  leading: const Icon(Icons.window_rounded, color: Color(0xFF0EA5E9)),
                  title: const Text('PC 轉譯層管理中心 (Wine + Box64 + DXVK)'),
                  subtitle: const Text('管理 Windows PC 遊戲 (.exe)、容器參數與開源轉譯引擎'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => PcTranslationScreen(controller: c)),
                  ),
                ),
                const Divider(height: 1),
              ],
              ListTile(
                leading: const Icon(Icons.download_rounded),
                title: Text(s.t('core_manager')),
                subtitle: Text(
                  kGooglePlayBuild
                      ? '檢視內建 16 KB 對齊合規核心與管理 BIOS'
                      : '方案 B 非商業免費版：內建 25 核心＋RetroArch 實測通過核心與授權標示',
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => CoreBiosManagerScreen(controller: c)),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.keyboard_rounded),
                title: Text(s.t('global_controls')),
                subtitle: const Text('全遊戲共用鍵盤／藍牙手把按鍵配置（單一遊戲可個別覆寫）'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => ControlMappingScreen(controller: c)),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.tune_rounded),
                title: Text(s.t('pad_editor_title')),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => VirtualPadEditorScreen(controller: c, consoleId: 'gba'),
                  ),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.sports_esports_rounded),
                title: Text(s.t('gamepad_diag_title')),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => GamepadDiagnosticScreen(controller: c)),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.wifi_tethering_rounded),
                title: Text(s.t('wifi_title')),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => WifiTransferScreen(controller: c)),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.play_circle_outline_rounded, color: Colors.deepPurpleAccent),
                title: Text(s.t('launch_demo')),
                subtitle: const Text('免 ROM 測試手把、觸控按鈕、連發、滑鼠鼠標與快捷存讀檔'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => GamePlayScreen(
                      controller: c,
                      game: c.createDemoGame(consoleId: 'gba'),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Text(s.t('sec_compliance'), style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.description_outlined),
                title: Text(s.t('open_source_licenses')),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: s.t('app_name'),
                  applicationVersion: kGooglePlayBuild ? '2.4.4 (Google Play)' : '2.4.4',
                  applicationLegalese: '方案 B 永久免費非商業版：不含廣告、浮水印或任何商業追蹤 SDK；支援標準開源 Libretro 核心介面並標示各核心授權。',
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.privacy_tip_outlined),
                title: Text(s.t('privacy_policy')),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => showDialog<void>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: Text(s.t('privacy_policy')),
                    content: const Text(
                      '1. 零廣告與零追蹤：本程式未內嵌任何廣告 SDK、分析追蹤套件、微信或 QQ SDK。\n'
                      '2. 存檔資料主權：所有遊戲存檔僅儲存在您的本機裝置，以及經您本人授權後的個人 Google 雲端硬碟專屬資料夾（drive.file 權限）。\n'
                      '3. 版權合規：本程式不包含任何受版權保護之遊戲 ROM 或主機 BIOS，請僅遊玩您合法擁有之備份檔。',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: Text(s.t('close')),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
