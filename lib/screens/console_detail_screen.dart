import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../models/console_system.dart';
import '../models/emulator_models.dart';
import '../services/app_controller.dart';
import 'game_actions_helper.dart';
import 'game_play_screen.dart';
import 'tools_screens.dart';

class ConsoleDetailScreen extends StatefulWidget {
  const ConsoleDetailScreen({
    super.key,
    required this.controller,
    required this.console,
  });

  final AppController controller;
  final ConsoleSystem console;

  @override
  State<ConsoleDetailScreen> createState() => _ConsoleDetailScreenState();
}

class _ConsoleDetailScreenState extends State<ConsoleDetailScreen> {
  String _query = '';

  Future<void> _importRom() async {
    final files = await FilePicker.pickFiles();
    if (files.isEmpty) return;
    var count = 0;
    for (final f in files) {
      if (f.path != null) {
        await widget.controller.importRomFile(
          File(f.path!),
          forcedConsoleId: widget.console.id,
        );
        count++;
      }
    }
    if (mounted && count > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已匯入 $count 款 ${widget.console.shortName} 遊戲')),
      );
    }
  }

  void _launchStandaloneFreeCore() {
    final sys = widget.console;
    final standalone = GameEntry(
      id: 'standalone_${sys.id}',
      title: sys.displayName,
      consoleId: sys.id,
      romPath: '',
      romHash: 'standalone_${sys.id}',
      selectedCoreId: sys.defaultCore.id,
    );
    launchGameWithDiagnostics(context, widget.controller, standalone, forcePicker: true);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.controller.strings;
    final sys = widget.console;

    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final installedCores = sys.availableCores
            .where((c) => widget.controller.isCoreInstalled(c.id))
            .toList();
        final hasCore = installedCores.isNotEmpty;
        final list = widget.controller.games.where((g) {
          if (g.consoleId != sys.id) return false;
          if (_query.isNotEmpty &&
              !g.title.toLowerCase().contains(_query.toLowerCase())) {
            return false;
          }
          return true;
        }).toList();

        return Scaffold(
          appBar: AppBar(
            title: Text('${sys.shortName} · ${sys.displayName}'),
            actions: [
              IconButton(
                tooltip: s.t('pad_editor_title'),
                icon: const Icon(Icons.tune_rounded),
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => VirtualPadEditorScreen(
                        controller: widget.controller,
                        consoleId: sys.id,
                      ),
                    ),
                  );
                },
              ),
              IconButton(
                tooltip: s.t('import_rom'),
                icon: const Icon(Icons.add_circle_outline_rounded),
                onPressed: _importRom,
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          buildConsoleThumbnail(
                            context,
                            widget.controller,
                            sys,
                            size: 48,
                            interactive: true,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${s.t('core_status')}：${hasCore ? "已安裝 ${installedCores.length}/${sys.availableCores.length} 個合規核心" : s.t('core_missing')}',
                                  style: const TextStyle(fontWeight: FontWeight.bold),
                                ),
                                Text(
                                  '可選合規核心：${sys.availableCores.map((e) => e.displayName.split("（").first).join(" / ")}',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                                Text(
                                  '副檔名：${sys.extensions.join(", ")}${sys.requiresBios ? " · 需自備 BIOS (${sys.biosHints.join("、")})" : ""}',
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
                          if (sys.defaultCore.supportsNoGame)
                            FilledButton.icon(
                              onPressed: _launchStandaloneFreeCore,
                              icon: const Icon(Icons.play_circle_filled_rounded, size: 18),
                              label: const Text('免 ROM 直接啟動'),
                            )
                          else
                            FilledButton.icon(
                              onPressed: _importRom,
                              icon: const Icon(Icons.folder_open_rounded, size: 18),
                              label: Text(s.t('import_rom')),
                            ),
                          FilledButton.tonalIcon(
                            onPressed: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => CoreBiosManagerScreen(
                                    controller: widget.controller,
                                    highlightConsoleId: sys.id,
                                  ),
                                ),
                              );
                            },
                            icon: const Icon(Icons.download_rounded, size: 18),
                            label: Text('管理／下載全部核心 (${sys.availableCores.length})'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () =>
                                showConsoleCoverDialog(context, widget.controller, sys),
                            icon: const Icon(Icons.image_outlined, size: 18),
                            label: const Text('下載／修改主機縮圖'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => showBatchWifiCoverDownloadDialog(
                              context,
                              widget.controller,
                              consoleId: sys.id,
                            ),
                            icon: const Icon(Icons.wifi_rounded, size: 18),
                            label: const Text('Wi-Fi 一鍵下載遊戲縮圖'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => GamePlayScreen(
                                    controller: widget.controller,
                                    game: widget.controller.createDemoGame(consoleId: sys.id),
                                  ),
                                ),
                              );
                            },
                            icon: const Icon(Icons.play_arrow_rounded, size: 18),
                            label: Text(s.t('launch_demo')),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search_rounded),
                  hintText: s.t('search_games'),
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
              const SizedBox(height: 6),
              Text(
                '提示：點「開始遊戲」前可設定合規核心；長按任一遊戲 ROM 可重置合規核心。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              if (list.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      children: [
                        Icon(sys.icon, size: 44, color: sys.accentColor.withValues(alpha: 0.6)),
                        const SizedBox(height: 10),
                        Text(s.t('no_games_title'), style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 6),
                        Text(s.t('no_games_desc'), textAlign: TextAlign.center),
                      ],
                    ),
                  ),
                )
              else
                ...list.map((g) {
                  final activeCore = widget.controller.resolveSelectedCoreSpec(g);
                  return Card(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => launchGameWithDiagnostics(context, widget.controller, g),
                      onLongPress: () => showResetGameCoreDialog(context, widget.controller, g),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: buildGameThumbnail(context, widget.controller, g),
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
                                              await showGameCoverDialog(context, widget.controller, g);
                                            case 'core':
                                              await showPreLaunchCorePickerSheet(
                                                  context, widget.controller, g);
                                            case 'reset_core':
                                              await showResetGameCoreDialog(
                                                  context, widget.controller, g);
                                            case 'rename':
                                              await showRenameGameDialog(context, widget.controller, g);
                                            case 'rename_file':
                                              await showRenameGameFileDialog(
                                                  context, widget.controller, g);
                                            case 'controls':
                                              await Navigator.push(
                                                context,
                                                MaterialPageRoute(
                                                  builder: (_) => ControlMappingScreen(
                                                    controller: widget.controller,
                                                    game: g,
                                                  ),
                                                ),
                                              );
                                            case 'fav':
                                              await widget.controller.toggleFavorite(g);
                                            case 'delete':
                                              await showDeleteGameDialog(context, widget.controller, g);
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
                                              value: 'controls', child: Text(s.t('per_game_controls'))),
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
                                            buildGameStatusBadge(context, widget.controller, g),
                                            Text(
                                              '核心：${activeCore.displayName.split("（").first}',
                                              style: const TextStyle(fontSize: 11),
                                            ),
                                            if (g.ipsPatchPath != null)
                                              const Text('IPS', style: TextStyle(fontSize: 11)),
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
                                          onPressed: () => launchGameWithDiagnostics(
                                            context,
                                            widget.controller,
                                            g,
                                          ),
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
          ),
        );
      },
    );
  }
}
