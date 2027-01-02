import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/console_system.dart';
import '../models/emulator_models.dart';
import '../services/app_controller.dart';
import '../services/core_download_service.dart';
import '../services/pc_translation_service.dart';
import 'game_actions_helper.dart';
import 'tools_screens.dart';

class PcTranslationScreen extends StatefulWidget {
  const PcTranslationScreen({super.key, required this.controller});
  final AppController controller;

  @override
  State<PcTranslationScreen> createState() => _PcTranslationScreenState();
}

class _PcTranslationScreenState extends State<PcTranslationScreen> {
  List<String> _installedRuntimes = const [];
  bool _checkingRuntimes = false;
  final Map<String, double> _coreDlProgress = {};
  final Map<String, String> _coreDlStatus = {};
  late TextEditingController _customPkgCtrl;

  @override
  void initState() {
    super.initState();
    _customPkgCtrl = TextEditingController(text: widget.controller.pcConfig.customPackage);
    _refreshRuntimes();
  }

  @override
  void dispose() {
    _customPkgCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshRuntimes() async {
    setState(() => _checkingRuntimes = true);
    await widget.controller.refreshInstalledPcRuntimes();
    final found = widget.controller.installedAndroidPcPackages.toList();
    if (!mounted) return;
    setState(() {
      _installedRuntimes = found;
      _checkingRuntimes = false;
    });
  }

  Future<void> _downloadPcCore(CoreSpec core) async {
    if (_coreDlProgress.containsKey(core.id)) return;
    setState(() {
      _coreDlProgress[core.id] = 0.02;
      _coreDlStatus[core.id] = '連線至官方開源伺服器...';
    });
    final res = await widget.controller.downloadOfficialCoreSpec(
      core,
      onProgress: (p, status) {
        if (!mounted) return;
        setState(() {
          _coreDlProgress[core.id] = p;
          _coreDlStatus[core.id] = status;
        });
      },
    );
    if (!mounted) return;
    setState(() {
      _coreDlProgress.remove(core.id);
      _coreDlStatus.remove(core.id);
    });
    await _refreshRuntimes();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(res.message), duration: const Duration(seconds: 4)),
    );
  }

  Future<void> _importPcExecutable() async {
    final files = await FilePicker.pickFiles(
      dialogTitle: '選擇 Windows PC 遊戲執行檔 (.exe / .bat / .msi)',
    );
    if (files.isEmpty) return;
    var count = 0;
    for (final f in files) {
      if (f.path != null) {
        await widget.controller.importRomFile(
          File(f.path!),
          forcedConsoleId: 'pc_win',
        );
        count++;
      }
    }
    if (mounted && count > 0) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已匯入 $count 款 PC 遊戲')),
      );
    }
  }

  Future<void> _launchPcGame(GameEntry game) async {
    final c = widget.controller;
    final res = await c.pcTranslationService.launchPcGame(
      game: game,
      config: c.pcConfig,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(res.message),
        duration: Duration(seconds: res.ok ? 4 : 5),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final cfg = c.pcConfig;
    final pcSys = ConsoleCatalog.byId('pc_win');
    final pcGames = c.games.where((g) => g.consoleId == 'pc_win').toList();
    final isWin = Platform.isWindows;
    final isAndroid = Platform.isAndroid;

    return Scaffold(
      appBar: AppBar(
        title: const Text('PC 轉譯層 (Wine + Box64 + DXVK)'),
        actions: [
          IconButton(
            tooltip: '開啟核心管理',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => CoreBiosManagerScreen(
                    controller: c,
                    highlightConsoleId: 'pc_win',
                  ),
                ),
              );
            },
            icon: const Icon(Icons.download_for_offline_outlined),
          ),
          if (isAndroid)
            IconButton(
              tooltip: '重新偵測已安裝轉譯層',
              onPressed: _checkingRuntimes ? null : _refreshRuntimes,
              icon: const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
        children: [
          // 1. Runtime & Compliant Core Status Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      CircleAvatar(
                        backgroundColor: const Color(0xFF0EA5E9).withValues(alpha: 0.16),
                        child: const Icon(Icons.window_rounded, color: Color(0xFF0EA5E9)),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isWin
                                  ? 'Windows 11 原生執行模式已就緒'
                                  : isAndroid
                                      ? (_installedRuntimes.isNotEmpty
                                          ? '已偵測到 ${_installedRuntimes.length} 個 PC 轉譯層核心'
                                          : '尚未安裝 Wine + Box64 + DXVK 核心')
                                      : 'PC 轉譯層管理中心',
                              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.bold,
                                  ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              isWin
                                  ? 'Windows 11 本機可直接原生啟動 .exe／.bat 遊戲，亦可下載官方 DXVK 3.2.1 轉 Vulkan 模組。'
                                  : '可直接於程式內下載官方開源 Wine + Box64 + DXVK 核心（MIT / LGPL / Zlib）並一鍵呼叫安裝程式。',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (_checkingRuntimes) ...[
                    const SizedBox(height: 12),
                    const LinearProgressIndicator(),
                  ],
                  const SizedBox(height: 12),
                  const Text(
                    '官方開源合規核心（可直接於程式內下載安裝）：',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  ...pcSys.availableCores.map((core) {
                    final installed = c.isCoreInstalled(core.id);
                    final downloadedFile = c.getDownloadedCoreFile(core.id);
                    final pendingInstall =
                        core.isApkInstallerCore && !installed && downloadedFile != null;
                    final prog = _coreDlProgress[core.id];
                    final status = _coreDlStatus[core.id];

                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          color: installed
                              ? Colors.green.withValues(alpha: 0.12)
                              : Theme.of(context)
                                  .colorScheme
                                  .surfaceContainerHighest
                                  .withValues(alpha: 0.5),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  installed
                                      ? Icons.check_circle_rounded
                                      : Icons.download_for_offline_outlined,
                                  size: 20,
                                  color: installed ? Colors.green : const Color(0xFF0EA5E9),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        core.displayName,
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      Text(
                                        '授權：${core.license} · ${core.sizeHint}',
                                        style: Theme.of(context).textTheme.bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                                if (installed)
                                  const Text(
                                    '已就緒',
                                    style: TextStyle(
                                      color: Colors.green,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12,
                                    ),
                                  ),
                              ],
                            ),
                            if (prog != null) ...[
                              const SizedBox(height: 8),
                              LinearProgressIndicator(value: prog),
                              const SizedBox(height: 3),
                              Text(status ?? '', style: Theme.of(context).textTheme.bodySmall),
                            ],
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                if (!kGooglePlayBuild && core.supportsOnlineDownload)
                                  FilledButton.icon(
                                    onPressed: prog != null ? null : () => _downloadPcCore(core),
                                    icon: const Icon(Icons.download_rounded, size: 16),
                                    label: Text(
                                      installed
                                          ? '重新下載'
                                          : core.isApkInstallerCore
                                              ? '程式內下載並安裝'
                                              : '下載 DXVK 模組',
                                    ),
                                  ),
                                if (pendingInstall && isAndroid)
                                  FilledButton.tonalIcon(
                                    onPressed: () async {
                                      await c.pcTranslationService.installDownloadedApk(
                                        downloadedFile,
                                        expectedPackage: core.androidPackageName,
                                      );
                                      await _refreshRuntimes();
                                    },
                                    icon: const Icon(Icons.install_mobile_rounded, size: 16),
                                    label: const Text('開啟系統安裝器'),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
          ),

          const SizedBox(height: 14),

          // 2. Container & Translation Parameters Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '轉譯層容器參數預設（Wine + Box64 + DXVK）',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '啟動 Android 轉譯層時將自動套用並傳遞以下參數，亦可於啟動後在轉譯層內微調。',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  _buildDropdownRow(
                    label: '預設解析度',
                    value: cfg.resolution,
                    options: PcTranslationConfig.resolutions,
                    onChanged: (v) async {
                      cfg.resolution = v;
                      await c.updatePcConfig(cfg);
                      setState(() {});
                    },
                  ),
                  _buildDropdownRow(
                    label: '圖形驅動 (Vulkan)',
                    value: cfg.graphicsDriver,
                    options: PcTranslationConfig.drivers,
                    onChanged: (v) async {
                      cfg.graphicsDriver = v;
                      await c.updatePcConfig(cfg);
                      setState(() {});
                    },
                  ),
                  _buildDropdownRow(
                    label: 'DirectX 轉譯器',
                    value: cfg.dxWrapper,
                    options: PcTranslationConfig.dxWrappers,
                    onChanged: (v) async {
                      cfg.dxWrapper = v;
                      await c.updatePcConfig(cfg);
                      setState(() {});
                    },
                  ),
                  _buildDropdownRow(
                    label: 'Box64 執行模式',
                    value: cfg.box64Preset,
                    options: PcTranslationConfig.box64Presets,
                    onChanged: (v) async {
                      cfg.box64Preset = v;
                      await c.updatePcConfig(cfg);
                      setState(() {});
                    },
                  ),
                  _buildDropdownRow(
                    label: '音效輸出驅動',
                    value: cfg.audioDriver,
                    options: PcTranslationConfig.audioDrivers,
                    onChanged: (v) async {
                      cfg.audioDriver = v;
                      await c.updatePcConfig(cfg);
                      setState(() {});
                    },
                  ),
                  const Divider(height: 20),
                  _buildDropdownRow(
                    label: '優先啟動引擎',
                    value: PcTranslationService.knownAndroidRuntimes
                            .any((r) => r.packageName == cfg.preferredPackage)
                        ? cfg.preferredPackage
                        : 'com.winlator',
                    options: PcTranslationService.knownAndroidRuntimes
                        .map((r) => r.packageName)
                        .toList(),
                    onChanged: (v) async {
                      cfg.preferredPackage = v;
                      await c.updatePcConfig(cfg);
                      setState(() {});
                    },
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _customPkgCtrl,
                          decoration: const InputDecoration(
                            labelText: '自訂 Android 轉譯層套件名（選填）',
                            hintText: '例如：com.winlator.cmod 或其他分支套件名',
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonal(
                        onPressed: () async {
                          cfg.customPackage = _customPkgCtrl.text.trim();
                          await c.updatePcConfig(cfg);
                          await _refreshRuntimes();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('已儲存 PC 轉譯層設定')),
                            );
                          }
                        },
                        child: const Text('套用'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 16),

          // 3. PC Games Library
          Row(
            children: [
              Expanded(
                child: Text(
                  'PC 遊戲清單 (${pcGames.length})',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
              ),
              FilledButton.icon(
                onPressed: _importPcExecutable,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('匯入 .exe'),
              ),
            ],
          ),
          const SizedBox(height: 8),

          if (pcGames.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    const Icon(Icons.desktop_windows_outlined, size: 46, color: Colors.grey),
                    const SizedBox(height: 10),
                    const Text(
                      '尚未匯入 Windows PC 遊戲',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '點擊右上角「匯入 .exe」加入您的 Windows PC 遊戲執行檔（.exe / .bat / .msi）。\n'
                      '在 Windows 11 將以原生全速啟動；在 Android 將透過開源 Wine + Box64 + DXVK 轉譯層開啟。',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            )
          else
            ...pcGames.map((g) {
              return Card(
                child: ListTile(
                  leading: CircleAvatar(
                    backgroundColor: const Color(0xFF0EA5E9).withValues(alpha: 0.16),
                    child: const Icon(Icons.window_rounded, color: Color(0xFF0EA5E9)),
                  ),
                  title: Text(g.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                    '${isWin ? "Win11 原生" : "${cfg.dxWrapper} · ${cfg.resolution}"}\n${g.romPath}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  isThreeLine: true,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FilledButton(
                        onPressed: () => _launchPcGame(g),
                        child: const Text('啟動'),
                      ),
                      PopupMenuButton<String>(
                        onSelected: (action) async {
                          switch (action) {
                            case 'rename':
                              await showRenameGameDialog(context, c, g);
                              if (mounted) setState(() {});
                            case 'controls':
                              await Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => ControlMappingScreen(controller: c, game: g),
                                ),
                              );
                            case 'copy':
                              await Clipboard.setData(ClipboardData(text: g.romPath));
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('已複製 PC 遊戲路徑到剪貼簿')),
                                );
                              }
                            case 'delete':
                              await showDeleteGameDialog(context, c, g);
                              if (mounted) setState(() {});
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'rename', child: Text('修改顯示名稱')),
                          PopupMenuItem(value: 'controls', child: Text('專屬手把／鍵鼠設定')),
                          PopupMenuItem(value: 'copy', child: Text('複製執行檔路徑')),
                          PopupMenuItem(value: 'delete', child: Text('刪除遊戲')),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _buildDropdownRow({
    required String label,
    required String value,
    required List<String> options,
    required ValueChanged<String> onChanged,
  }) {
    final safeValue = options.contains(value) ? value : options.first;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text(label, style: const TextStyle(fontSize: 13.5))),
          DropdownButton<String>(
            value: safeValue,
            underline: const SizedBox.shrink(),
            items: options
                .map((opt) => DropdownMenuItem(value: opt, child: Text(opt)))
                .toList(),
            onChanged: (v) {
              if (v != null) onChanged(v);
            },
          ),
        ],
      ),
    );
  }
}
