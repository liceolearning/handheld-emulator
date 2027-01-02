import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../models/console_system.dart';
import '../models/emulator_models.dart';
import '../services/app_controller.dart';
import '../services/core_download_service.dart';
import 'game_play_screen.dart';
import 'pc_translation_screen.dart';

Widget buildGameStatusBadge(
  BuildContext context,
  AppController controller,
  GameEntry game,
) {
  final sys = ConsoleCatalog.byId(game.consoleId);
  final diag = controller.diagnoseGame(game);
  final s = controller.strings;
  final (label, color) = diag.missingRom
      ? (s.t('status_missing_rom'), Colors.red)
      : sys.isPcTranslationLayer
          ? (Platform.isWindows ? 'Win11 原生' : 'PC 轉譯層', const Color(0xFF0EA5E9))
          : diag.missingCore
              ? (s.t('status_missing_core'), Colors.orange)
              : (s.t('status_ready'), Colors.green);

  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.16),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Text(
      label,
      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color),
    ),
  );
}

/// Shows the Pre-Launch Compliant Core Picker & Diagnostics sheet before launching a ROM.
/// If [forcePicker] is false and the game has `skipCorePicker == true` with valid ROM & Core,
/// it launches directly into GamePlayScreen.
/// For PC Translation Layer games (`pc_win`), launches directly via Windows native or Android Wine+Box64 bridge.
Future<void> launchGameWithDiagnostics(
  BuildContext context,
  AppController controller,
  GameEntry game, {
  bool forcePicker = false,
}) async {
  final sys = ConsoleCatalog.byId(game.consoleId);
  if (sys.isPcTranslationLayer) {
    await controller.markGameLaunched(game);
    final res = await controller.pcTranslationService.launchPcGame(
      game: game,
      config: controller.pcConfig,
    );
    if (!context.mounted) return;
    if (res.ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(res.message), duration: const Duration(seconds: 4)),
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.window_rounded, size: 32, color: Color(0xFF0EA5E9)),
        title: const Text('PC 轉譯層啟動提示'),
        content: Text(res.message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(controller.strings.t('close')),
          ),
          FilledButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => PcTranslationScreen(controller: controller),
                ),
              );
            },
            icon: const Icon(Icons.settings_applications_rounded, size: 18),
            label: const Text('前往 PC 轉譯層設定'),
          ),
        ],
      ),
    );
    return;
  }

  final diag = controller.diagnoseGame(game);
  if (!forcePicker && game.skipCorePicker && !diag.hasBlockingIssue) {
    if (!context.mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => GamePlayScreen(controller: controller, game: game),
      ),
    );
    return;
  }

  if (!context.mounted) return;
  await showPreLaunchCorePickerSheet(context, controller, game);
}

/// Pre-launch bottom sheet allowing the user to pick/download/import ANY compliant
/// core for this ROM before starting, and displaying exact diagnostic causes if missing.
Future<void> showPreLaunchCorePickerSheet(
  BuildContext context,
  AppController controller,
  GameEntry game,
) async {
  final sys = ConsoleCatalog.byId(game.consoleId);
  var chosenCoreId = controller.resolveSelectedCoreSpec(game).id;
  var skipNextTime = game.skipCorePicker;
  final dlProgress = <String, double>{};
  final dlStatus = <String, String>{};

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheetState) {
        final selectedSpec = sys.coreById(chosenCoreId);
        final selectedInstalled = controller.isCoreInstalled(selectedSpec.id) ||
            (game.customCorePath != null && File(game.customCorePath!).existsSync());
        final romMissing = !selectedSpec.supportsNoGame &&
            (!File(game.romPath).existsSync() || File(game.romPath).lengthSync() == 0);

        return SafeArea(
          child: DraggableScrollableSheet(
            initialChildSize: 0.78,
            minChildSize: 0.5,
            maxChildSize: 0.94,
            expand: false,
            builder: (_, scrollCtrl) => ListView(
              controller: scrollCtrl,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: sys.accentColor.withValues(alpha: 0.18),
                      child: Icon(sys.icon, color: sys.accentColor),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            game.title,
                            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                          ),
                          Text(
                            '${sys.shortName} · 啟動前合規核心設定（長按遊戲 ROM 可重置）',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // Clear diagnostic banner when ROM or Core is missing
                if (romMissing)
                  Card(
                    color: Theme.of(context).colorScheme.errorContainer.withValues(alpha: 0.55),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '問題原因：找不到遊戲 ROM 檔案',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '路徑：${game.romPath}\n原檔案可能已被刪除或移動，請重新匯入 ROM 後再啟動。',
                            style: const TextStyle(fontSize: 12, height: 1.4),
                          ),
                          const SizedBox(height: 8),
                          FilledButton.tonalIcon(
                            onPressed: () async {
                              final files = await FilePicker.pickFiles();
                              if (files.isNotEmpty && files.first.path != null) {
                                await controller.importRomFile(
                                  File(files.first.path!),
                                  forcedConsoleId: game.consoleId,
                                );
                                setSheetState(() {});
                              }
                            },
                            icon: const Icon(Icons.folder_open_rounded, size: 16),
                            label: const Text('重新匯入 ROM'),
                          ),
                        ],
                      ),
                    ),
                  ),

                if (!selectedInstalled)
                  Card(
                    color: Colors.orange.withValues(alpha: 0.14),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        '尚未安裝目前選取的合規核心（${selectedSpec.displayName}）。\n'
                        '請直接在下方點「下載」，或切換成其他已安裝核心，亦可匯入本機 .so／.dll 核心檔。',
                        style: const TextStyle(fontSize: 12.5, height: 1.4),
                      ),
                    ),
                  ),

                if (sys.requiresBios)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 4),
                    child: Text(
                      'BIOS 提醒：${sys.biosHints.join("、")}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),

                const SizedBox(height: 10),
                Text(
                  '選擇此遊戲的合規開源核心（共 ${CoreDownloadService.allowedCoresFor(sys).length} 個可用）',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 8),

                ...CoreDownloadService.allowedCoresFor(sys).map((core) {
                  final installed = controller.isCoreInstalled(core.id);
                  final isSelected = chosenCoreId == core.id && game.customCorePath == null;
                  final prog = dlProgress[core.id];
                  final st = dlStatus[core.id];

                  return Card(
                    shape: isSelected
                        ? RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: BorderSide(color: sys.accentColor, width: 2),
                          )
                        : null,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () {
                        setSheetState(() {
                          chosenCoreId = core.id;
                          game.customCorePath = null;
                        });
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  isSelected
                                      ? Icons.radio_button_checked_rounded
                                      : Icons.radio_button_unchecked_rounded,
                                  color: isSelected ? sys.accentColor : null,
                                  size: 20,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        core.displayName,
                                        style: const TextStyle(fontWeight: FontWeight.bold),
                                      ),
                                      Text(
                                        '${core.id} · 授權：${core.license}${core.isNonCommercial ? "（Non-commercial 非商業限定）" : ""} · ${core.sizeHint}',
                                        style: Theme.of(context).textTheme.bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                                Container(
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: installed
                                        ? Colors.green.withValues(alpha: 0.16)
                                        : Colors.orange.withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    installed ? '已安裝' : '未下載',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: installed ? Colors.green : Colors.orange,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (prog != null) ...[
                              const SizedBox(height: 8),
                              LinearProgressIndicator(value: prog),
                              const SizedBox(height: 4),
                              Text(st ?? '', style: Theme.of(context).textTheme.bodySmall),
                            ],
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                if (!kGooglePlayBuild && core.supportsOnlineDownload)
                                  FilledButton.tonalIcon(
                                    onPressed: prog != null
                                        ? null
                                        : () async {
                                            setSheetState(() {
                                              chosenCoreId = core.id;
                                              dlProgress[core.id] = 0.05;
                                              dlStatus[core.id] = '連線中...';
                                            });
                                            final res =
                                                await controller.downloadOfficialCoreSpec(
                                              core,
                                              onProgress: (v, msg) {
                                                setSheetState(() {
                                                  dlProgress[core.id] = v;
                                                  dlStatus[core.id] = msg;
                                                });
                                              },
                                            );
                                            setSheetState(() {
                                              dlProgress.remove(core.id);
                                              dlStatus.remove(core.id);
                                            });
                                            if (ctx.mounted) {
                                              ScaffoldMessenger.of(ctx).showSnackBar(
                                                SnackBar(content: Text(res.message)),
                                              );
                                            }
                                          },
                                    icon: const Icon(Icons.download_rounded, size: 16),
                                    label: Text(installed ? '重新下載' : '手動下載核心'),
                                  ),
                                if (!kGooglePlayBuild)
                                  OutlinedButton.icon(
                                    onPressed: () async {
                                      final files = await FilePicker.pickFiles(
                                        dialogTitle: '匯入 ${core.displayName} (.so / .dll)',
                                      );
                                      if (files.isNotEmpty && files.first.path != null) {
                                        await controller.importCoreFileForId(
                                          core.id,
                                          File(files.first.path!),
                                        );
                                        setSheetState(() => chosenCoreId = core.id);
                                      }
                                    },
                                    icon: const Icon(Icons.folder_open_rounded, size: 16),
                                    label: const Text('本機匯入'),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),

                if (game.customCorePath != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '目前綁定自訂核心檔案：${p.basename(game.customCorePath!)}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),

                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: skipNextTime,
                  onChanged: (v) => setSheetState(() => skipNextTime = v ?? false),
                  title: const Text('下次啟動直接套用此核心（不再詢問）'),
                  subtitle: const Text('之後若想更換核心，長按遊戲 ROM 即可重置。'),
                ),

                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: (!romMissing && selectedInstalled)
                            ? () async {
                                await controller.setGameCoreSelection(
                                  game,
                                  coreId: chosenCoreId,
                                  skipCorePicker: skipNextTime,
                                );
                                if (!ctx.mounted) return;
                                Navigator.pop(ctx);
                                await Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        GamePlayScreen(controller: controller, game: game),
                                  ),
                                );
                              }
                            : null,
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: Text('使用 ${selectedSpec.displayName.split("（").first} 啟動'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    TextButton.icon(
                      onPressed: () async {
                        await controller.resetGameCoreSelection(game);
                        setSheetState(() {
                          chosenCoreId = sys.defaultCore.id;
                          skipNextTime = false;
                        });
                        if (ctx.mounted) {
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            SnackBar(content: Text('【${game.title}】合規核心已重置為預設值')),
                          );
                        }
                      },
                      icon: const Icon(Icons.restart_alt_rounded, size: 18),
                      label: const Text('重置核心'),
                    ),
                    TextButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => GamePlayScreen(
                              controller: controller,
                              game: game,
                              allowDemoFallback: true,
                            ),
                          ),
                        );
                      },
                      child: const Text('僅預覽測試畫面'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// Long-press handler on any Game ROM card to reset its bound compliant core.
Future<void> showResetGameCoreDialog(
  BuildContext context,
  AppController controller,
  GameEntry game,
) async {
  HapticFeedback.mediumImpact();
  final sys = ConsoleCatalog.byId(game.consoleId);
  final currentSpec = controller.resolveSelectedCoreSpec(game);

  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.restart_alt_rounded, size: 32),
      title: const Text('重置遊戲合規核心'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('遊戲：${game.title}（${sys.shortName}）',
              style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text('目前設定核心：${game.customCorePath != null ? p.basename(game.customCorePath!) : currentSpec.displayName}'),
          Text('預設推薦核心：${sys.defaultCore.displayName}'),
          const SizedBox(height: 10),
          const Text(
            '重置後將清除此遊戲的個別核心綁定與略過詢問狀態，恢復為預設合規核心（不會影響遊戲存檔）。',
            style: TextStyle(fontSize: 12.5, height: 1.4),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(controller.strings.t('cancel')),
        ),
        OutlinedButton(
          onPressed: () async {
            await controller.resetGameCoreSelection(game);
            if (!ctx.mounted) return;
            Navigator.pop(ctx);
            await showPreLaunchCorePickerSheet(context, controller, game);
          },
          child: const Text('重置並重新選擇'),
        ),
        FilledButton(
          onPressed: () async {
            await controller.resetGameCoreSelection(game);
            if (ctx.mounted) {
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('【${game.title}】合規核心已重置為 ${sys.defaultCore.displayName}')),
              );
            }
          },
          child: const Text('確認重置'),
        ),
      ],
    ),
  );
}

Future<void> showRenameGameDialog(
  BuildContext context,
  AppController controller,
  GameEntry game,
) async {
  final s = controller.strings;
  final ctrl = TextEditingController(text: game.title);

  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(s.t('rename_game')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: ctrl,
            autofocus: true,
            decoration: const InputDecoration(labelText: '新顯示名稱'),
          ),
          const SizedBox(height: 8),
          const Text(
            '僅修改清單與存檔顯示名稱，不會影響本機 ROM 與 Google 雲端硬碟存檔關聯。',
            style: TextStyle(fontSize: 12),
          ),
          if (!game.isBuiltInDemo) ...[
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                showRenameGameFileDialog(context, controller, game);
              },
              icon: const Icon(Icons.drive_file_rename_outline_rounded, size: 18),
              label: const Text('改為修改本機實際 ROM 檔案名稱'),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(s.t('cancel')),
        ),
        FilledButton(
          onPressed: () async {
            if (ctrl.text.trim().isNotEmpty) {
              await controller.renameGame(game, ctrl.text);
            }
            if (ctx.mounted) Navigator.pop(ctx);
          },
          child: Text(s.t('save')),
        ),
      ],
    ),
  );
}

/// Renames the actual ROM file on disk (keeping saves, hash, core binding, and thumbnail intact).
Future<void> showRenameGameFileDialog(
  BuildContext context,
  AppController controller,
  GameEntry game,
) async {
  final s = controller.strings;
  final oldFileName = p.basename(game.romPath);
  final oldExt = p.extension(game.romPath);
  final oldStem = p.basenameWithoutExtension(game.romPath);
  final ctrl = TextEditingController(text: oldStem);
  var preserveExt = true;
  var alsoSyncTitle = true;
  String? errorText;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlgState) => AlertDialog(
        icon: const Icon(Icons.drive_file_rename_outline_rounded, size: 30),
        title: const Text('修改遊戲檔案名稱'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '目前檔名：$oldFileName',
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              ),
              const SizedBox(height: 2),
              Text(
                '檔案路徑：${game.romPath}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: preserveExt ? '新檔案名稱（自動保留 $oldExt）' : '完整新檔案名稱（含副檔名）',
                  suffixText: preserveExt && oldExt.isNotEmpty ? oldExt : null,
                  errorText: errorText,
                ),
                onChanged: (_) {
                  if (errorText != null) setDlgState(() => errorText = null);
                },
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: preserveExt,
                onChanged: (v) {
                  setDlgState(() {
                    preserveExt = v ?? true;
                    if (!preserveExt &&
                        oldExt.isNotEmpty &&
                        !ctrl.text.toLowerCase().endsWith(oldExt.toLowerCase())) {
                      ctrl.text = '${ctrl.text}$oldExt';
                    } else if (preserveExt &&
                        oldExt.isNotEmpty &&
                        ctrl.text.toLowerCase().endsWith(oldExt.toLowerCase())) {
                      ctrl.text = ctrl.text.substring(0, ctrl.text.length - oldExt.length);
                    }
                  });
                },
                title: Text('自動保留副檔名（$oldExt）'),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: alsoSyncTitle,
                onChanged: (v) => setDlgState(() => alsoSyncTitle = v ?? true),
                title: const Text('同時更新遊戲清單顯示名稱'),
              ),
              const SizedBox(height: 4),
              const Text(
                '說明：此功能會直接修改本機磁碟上的實際 ROM 檔名，原本的本機存檔、雲端硬碟存檔、合規核心與遊戲縮圖均會完整保留。',
                style: TextStyle(fontSize: 12, height: 1.4),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(s.t('cancel')),
          ),
          FilledButton.icon(
            onPressed: () async {
              final res = await controller.renameGameFile(
                game,
                ctrl.text,
                preserveExtension: preserveExt,
                alsoSyncTitle: alsoSyncTitle,
              );
              if (!ctx.mounted) return;
              if (!res.ok) {
                setDlgState(() => errorText = res.message);
                return;
              }
              Navigator.pop(ctx);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(res.message)),
                );
              }
            },
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('確認改名'),
          ),
        ],
      ),
    ),
  );
}

Future<void> showDeleteGameDialog(
  BuildContext context,
  AppController controller,
  GameEntry game,
) async {
  final s = controller.strings;
  var deleteRomFile = true;
  var deleteLocalSaves = false;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) => AlertDialog(
        title: Text(s.t('delete_game')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('確定要刪除「${game.title}」嗎？'),
            const SizedBox(height: 12),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: deleteRomFile,
              onChanged: (v) => setDialogState(() => deleteRomFile = v ?? false),
              title: Text(s.t('delete_rom_option')),
              subtitle: Text(
                game.romPath,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11),
              ),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: deleteLocalSaves,
              onChanged: (v) => setDialogState(() => deleteLocalSaves = v ?? false),
              title: const Text('同時刪除本機存檔（雲端硬碟備份保留）'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(s.t('cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () async {
              await controller.deleteGame(
                game,
                deleteRomFile: deleteRomFile,
                deleteLocalSaves: deleteLocalSaves,
              );
              if (ctx.mounted) {
                Navigator.pop(ctx);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      deleteRomFile
                          ? '已刪除「${game.title}」及本機 ROM 檔案'
                          : '已從清單移除「${game.title}」',
                    ),
                  ),
                );
              }
            },
            child: Text(s.t('confirm')),
          ),
        ],
      ),
    ),
  );
}

/// Renders a 54x54 rounded game cover thumbnail on the left side of each game card.
/// Supports local custom/cached cover image, network cover URL, and console icon fallback.
/// Tapping the thumbnail directly opens [showGameCoverDialog] to fetch or change the cover.
Widget buildGameThumbnail(
  BuildContext context,
  AppController controller,
  GameEntry game, {
  double size = 54,
  bool interactive = true,
}) {
  final sys = ConsoleCatalog.byId(game.consoleId);
  final localPath = game.coverPath;
  final hasLocal = localPath != null && localPath.isNotEmpty && File(localPath).existsSync();
  final netUrl = game.coverUrl;
  final hasNet = netUrl != null && netUrl.isNotEmpty;

  Widget fallbackIcon() => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: sys.accentColor.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: sys.accentColor.withValues(alpha: 0.35)),
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Icon(sys.icon, color: sys.accentColor, size: size * 0.48),
            if (interactive)
              Positioned(
                right: 3,
                bottom: 3,
                child: Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Icon(Icons.photo_camera_outlined, size: 11, color: Colors.white70),
                ),
              ),
          ],
        ),
      );

  Widget inner;
  if (hasLocal) {
    inner = ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Image.file(
        File(localPath),
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallbackIcon(),
      ),
    );
  } else if (hasNet) {
    inner = ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Image.network(
        netUrl,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallbackIcon(),
      ),
    );
  } else {
    inner = fallbackIcon();
  }

  if (!interactive) return inner;
  return Tooltip(
    message: '點擊設定或更換遊戲縮圖（支援網路抓取／網址／本機圖片）',
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => showGameCoverDialog(context, controller, game),
      child: inner,
    ),
  );
}

/// Interactive dialog allowing users to set a game's left-side thumbnail via:
/// 0. One-tap Wi-Fi batch download for ALL games missing covers
/// 1. One-tap auto-fetch from official Libretro Thumbnails online database
/// 2. Direct network image URL
/// 3. Local image file from phone gallery or Windows PC
/// 4. Reset to default console icon
Future<void> showGameCoverDialog(
  BuildContext context,
  AppController controller,
  GameEntry game,
) async {
  final queryCtrl = TextEditingController(text: game.title);
  final urlCtrl = TextEditingController(text: game.coverUrl ?? '');
  final initialWifi = await controller.isWifiConnected();
  if (!context.mounted) return;
  var onWifi = initialWifi;
  var busy = false;
  String? statusMsg;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlgState) => AlertDialog(
        title: Text('設定遊戲縮圖 · ${game.title}', maxLines: 1, overflow: TextOverflow.ellipsis),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: buildGameThumbnail(ctx, controller, game, size: 120, interactive: false),
              ),
              const SizedBox(height: 12),
              Card(
                color: (onWifi ? Colors.green : Colors.orange).withValues(alpha: 0.12),
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            onWifi ? Icons.wifi_rounded : Icons.wifi_off_rounded,
                            size: 18,
                            color: onWifi ? Colors.green : Colors.orange,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              onWifi
                                  ? '已連上 Wi-Fi：可一鍵下載全部遊戲縮圖'
                                  : '尚未連上 Wi-Fi（連上 Wi-Fi 後可一鍵補齊全部縮圖）',
                              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: busy
                              ? null
                              : () async {
                                  final wifiNow = await controller.isWifiConnected();
                                  if (!ctx.mounted) return;
                                  setDlgState(() => onWifi = wifiNow);
                                  await showBatchWifiCoverDownloadDialog(ctx, controller);
                                  if (ctx.mounted) setDlgState(() {});
                                },
                          icon: const Icon(Icons.wifi_rounded, size: 18),
                          label: const Text('連上 Wi-Fi 一鍵下載全部遊戲縮圖'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                '方式一：網路自動抓取本遊戲官方封面（Libretro Thumbnails）',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: queryCtrl,
                decoration: const InputDecoration(
                  labelText: '搜尋遊戲英文／官方名稱',
                  hintText: '例：Super Mario World / Pokemon Emerald',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: busy
                      ? null
                      : () async {
                          setDlgState(() {
                            busy = true;
                            statusMsg = '正在從網路搜尋遊戲封面...';
                          });
                          final res = await controller.autoFetchGameCoverFromLibretro(
                            game,
                            customQuery: queryCtrl.text.trim(),
                          );
                          if (!ctx.mounted) return;
                          setDlgState(() {
                            busy = false;
                            statusMsg = res.message;
                          });
                        },
                  icon: const Icon(Icons.travel_explore_rounded, size: 18),
                  label: const Text('網路自動讀取封面縮圖'),
                ),
              ),
              const Divider(height: 22),
              const Text(
                '方式二：貼上任意網路圖片網址 (URL)',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: urlCtrl,
                decoration: const InputDecoration(
                  labelText: '圖片網址 (https://...)',
                  hintText: '支援 PNG / JPG / WebP 圖片連結',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: busy
                      ? null
                      : () async {
                          setDlgState(() {
                            busy = true;
                            statusMsg = '正在下載並套用網路圖片...';
                          });
                          final res = await controller.setGameCoverFromUrl(
                            game,
                            urlCtrl.text.trim(),
                          );
                          if (!ctx.mounted) return;
                          setDlgState(() {
                            busy = false;
                            statusMsg = res.message;
                          });
                        },
                  icon: const Icon(Icons.link_rounded, size: 18),
                  label: const Text('從網址套用縮圖'),
                ),
              ),
              const Divider(height: 22),
              const Text(
                '方式三：從手機相簿／電腦選取自訂圖片',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: busy
                        ? null
                        : () async {
                            final picked = await FilePicker.pickFiles(
                              type: FileType.image,
                              dialogTitle: '選擇遊戲封面圖片 (PNG / JPG / WebP)',
                            );
                            if (picked.isEmpty || picked.first.path == null) return;
                            setDlgState(() => busy = true);
                            final res = await controller.setGameCoverFromLocalFile(
                              game,
                              File(picked.first.path!),
                            );
                            if (!ctx.mounted) return;
                            setDlgState(() {
                              busy = false;
                              statusMsg = res.message;
                            });
                          },
                    icon: const Icon(Icons.photo_library_rounded, size: 18),
                    label: const Text('選擇本機圖片'),
                  ),
                  OutlinedButton.icon(
                    onPressed: busy
                        ? null
                        : () async {
                            await controller.clearGameCover(game);
                            if (!ctx.mounted) return;
                            setDlgState(() => statusMsg = '已恢復預設主機圖示');
                          },
                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                    label: const Text('清除縮圖'),
                  ),
                ],
              ),
              if (busy) ...[
                const SizedBox(height: 10),
                const LinearProgressIndicator(),
              ],
              if (statusMsg != null) ...[
                const SizedBox(height: 10),
                Text(
                  statusMsg!,
                  style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        color: Theme.of(ctx).colorScheme.primary,
                      ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(controller.strings.t('close')),
          ),
        ],
      ),
    ),
  );
}

/// One-tap Wi-Fi batch thumbnail downloader for all games (or a chosen console).
Future<void> showBatchWifiCoverDownloadDialog(
  BuildContext context,
  AppController controller, {
  String? consoleId,
}) async {
  var onWifi = await controller.isWifiConnected();
  if (!context.mounted) return;
  var forceAll = false;
  var running = false;
  var cancelRequested = false;
  var done = 0;
  var total = 0;
  var currentTitle = '';
  String? summary;

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlgState) {
        final missingCount = controller.games.where((g) {
          if (g.isBuiltInDemo) return false;
          if (consoleId != null && g.consoleId != consoleId) return false;
          final hasLocal =
              g.coverPath != null && g.coverPath!.isNotEmpty && File(g.coverPath!).existsSync();
          return !hasLocal;
        }).length;

        Future<void> startBatch({required bool ignoreWifiCheck}) async {
          setDlgState(() {
            running = true;
            cancelRequested = false;
            done = 0;
            total = 0;
            currentTitle = '檢查網路與遊戲清單中...';
            summary = null;
          });
          final res = await controller.downloadAllMissingCoversOnWifi(
            forceAll: forceAll,
            ignoreWifiCheck: ignoreWifiCheck,
            consoleId: consoleId,
            shouldCancel: () => cancelRequested,
            onProgress: (d, t, title) {
              if (!ctx.mounted) return;
              setDlgState(() {
                done = d;
                total = t;
                currentTitle = title;
              });
            },
          );
          if (!ctx.mounted) return;
          final wifiAgain = await controller.isWifiConnected();
          if (!ctx.mounted) return;
          setDlgState(() {
            running = false;
            onWifi = wifiAgain;
            summary = res.message;
          });
        }

        return AlertDialog(
          icon: Icon(
            onWifi ? Icons.wifi_rounded : Icons.wifi_off_rounded,
            size: 32,
            color: onWifi ? Colors.green : Colors.orange,
          ),
          title: const Text('Wi-Fi 一鍵下載遊戲縮圖'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  onWifi
                      ? '目前狀態：已連上 Wi-Fi／區域網路（可高速批次抓取全部遊戲封面）'
                      : '目前狀態：未偵測到 Wi-Fi 連線（建議連上 Wi-Fi 後再一鍵下載，以節省行動數據）',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                    color: onWifi ? Colors.green : Colors.orange,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '待補齊縮圖遊戲數量：$missingCount 款',
                  style: Theme.of(ctx).textTheme.bodyMedium,
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: forceAll,
                  onChanged: running ? null : (v) => setDlgState(() => forceAll = v ?? false),
                  title: const Text('覆蓋重抓已存在縮圖的遊戲'),
                ),
                if (running) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(value: total > 0 ? done / total : null),
                  const SizedBox(height: 6),
                  Text(
                    total > 0 ? '進度：$done / $total · $currentTitle' : currentTitle,
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                ],
                if (summary != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    summary!,
                    style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                          color: Theme.of(ctx).colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            if (running)
              OutlinedButton.icon(
                onPressed: () => setDlgState(() => cancelRequested = true),
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: const Text('停止下載'),
              )
            else ...[
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(controller.strings.t('close')),
              ),
              if (!onWifi)
                OutlinedButton(
                  onPressed: () => startBatch(ignoreWifiCheck: true),
                  child: const Text('仍強制下載'),
                ),
              FilledButton.icon(
                onPressed: () => startBatch(ignoreWifiCheck: false),
                icon: const Icon(Icons.wifi_rounded, size: 18),
                label: const Text('連上 Wi-Fi 一鍵下載'),
              ),
            ],
          ],
        );
      },
    ),
  );
}

/// Renders a console system thumbnail (local cached image -> network URL -> styled icon fallback).
/// Supports tapping directly to download/edit the console thumbnail when [interactive] is true.
Widget buildConsoleThumbnail(
  BuildContext context,
  AppController controller,
  ConsoleSystem sys, {
  double size = 44,
  bool interactive = false,
}) {
  final localFile = controller.getConsoleCoverFile(sys.id);
  final netUrl = controller.consoleCoverUrls[sys.id];
  final hasNet = netUrl != null && netUrl.isNotEmpty;

  Widget fallback() => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: sys.accentColor.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(size * 0.24),
          border: Border.all(color: sys.accentColor.withValues(alpha: 0.35)),
        ),
        child: Icon(sys.icon, color: sys.accentColor, size: size * 0.54),
      );

  Widget inner;
  if (localFile != null) {
    inner = ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.24),
      child: Container(
        width: size,
        height: size,
        color: sys.accentColor.withValues(alpha: 0.10),
        child: Image.file(
          localFile,
          width: size,
          height: size,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => fallback(),
        ),
      ),
    );
  } else if (hasNet) {
    inner = ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.24),
      child: Container(
        width: size,
        height: size,
        color: sys.accentColor.withValues(alpha: 0.10),
        child: Image.network(
          netUrl,
          width: size,
          height: size,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => fallback(),
        ),
      ),
    );
  } else {
    inner = fallback();
  }

  if (!interactive) return inner;
  return Tooltip(
    message: '點擊下載或修改「${sys.shortName}」主機縮圖',
    child: InkWell(
      borderRadius: BorderRadius.circular(size * 0.24),
      onTap: () => showConsoleCoverDialog(context, controller, sys),
      child: inner,
    ),
  );
}

/// Dialog for downloading (online), pasting URL, picking local image, or resetting
/// a console system's thumbnail (available for ALL consoles).
Future<void> showConsoleCoverDialog(
  BuildContext context,
  AppController controller,
  ConsoleSystem sys,
) async {
  final urlCtrl = TextEditingController(
    text: controller.consoleCoverUrls[sys.id] ?? AppController.officialConsoleCoverUrl(sys.id),
  );
  var busy = false;
  String? statusMsg;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlgState) => AlertDialog(
        title: Text('設定主機縮圖 · ${sys.shortName}', maxLines: 1, overflow: TextOverflow.ellipsis),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: buildConsoleThumbnail(ctx, controller, sys, size: 96, interactive: false),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: busy
                      ? null
                      : () async {
                          setDlgState(() {
                            busy = true;
                            statusMsg = '正在從網路下載官方主機縮圖...';
                          });
                          final res = await controller.downloadConsoleCoverOnline(sys.id);
                          if (!ctx.mounted) return;
                          setDlgState(() {
                            busy = false;
                            statusMsg = res.message;
                          });
                        },
                  icon: const Icon(Icons.cloud_download_rounded, size: 18),
                  label: const Text('網路一鍵下載此主機官方縮圖'),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: busy
                      ? null
                      : () async {
                          await showBatchConsoleCoverDownloadDialog(ctx, controller);
                          if (ctx.mounted) setDlgState(() {});
                        },
                  icon: const Icon(Icons.wifi_rounded, size: 18),
                  label: const Text('連上 Wi-Fi 一鍵下載全部主機縮圖'),
                ),
              ),
              const Divider(height: 22),
              const Text(
                '自訂網路圖片網址 (URL)',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: urlCtrl,
                decoration: const InputDecoration(
                  labelText: '主機圖片網址 (https://...)',
                  hintText: '支援 PNG / JPG / WebP',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: busy
                      ? null
                      : () async {
                          setDlgState(() {
                            busy = true;
                            statusMsg = '正在下載並套用自訂網址縮圖...';
                          });
                          final res = await controller.setConsoleCoverFromUrl(
                            sys.id,
                            urlCtrl.text.trim(),
                          );
                          if (!ctx.mounted) return;
                          setDlgState(() {
                            busy = false;
                            statusMsg = res.message;
                          });
                        },
                  icon: const Icon(Icons.link_rounded, size: 18),
                  label: const Text('套用網路網址縮圖'),
                ),
              ),
              const Divider(height: 22),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: busy
                        ? null
                        : () async {
                            final picked = await FilePicker.pickFiles(
                              type: FileType.image,
                              dialogTitle: '選擇「${sys.shortName}」主機圖片',
                            );
                            if (picked.isEmpty || picked.first.path == null) return;
                            setDlgState(() => busy = true);
                            final res = await controller.setConsoleCoverFromLocalFile(
                              sys.id,
                              File(picked.first.path!),
                            );
                            if (!ctx.mounted) return;
                            setDlgState(() {
                              busy = false;
                              statusMsg = res.message;
                            });
                          },
                    icon: const Icon(Icons.photo_library_rounded, size: 18),
                    label: const Text('選擇本機圖片'),
                  ),
                  OutlinedButton.icon(
                    onPressed: busy
                        ? null
                        : () async {
                            await controller.clearConsoleCover(sys.id);
                            if (!ctx.mounted) return;
                            setDlgState(() => statusMsg = '已恢復「${sys.shortName}」預設圖示');
                          },
                    icon: const Icon(Icons.restart_alt_rounded, size: 18),
                    label: const Text('恢復預設圖示'),
                  ),
                ],
              ),
              if (busy) ...[
                const SizedBox(height: 10),
                const LinearProgressIndicator(),
              ],
              if (statusMsg != null) ...[
                const SizedBox(height: 10),
                Text(
                  statusMsg!,
                  style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        color: Theme.of(ctx).colorScheme.primary,
                      ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(controller.strings.t('close')),
          ),
        ],
      ),
    ),
  );
}

/// One-tap Wi-Fi batch downloader for ALL console thumbnails in ConsoleCatalog.
Future<void> showBatchConsoleCoverDownloadDialog(
  BuildContext context,
  AppController controller,
) async {
  var onWifi = await controller.isWifiConnected();
  if (!context.mounted) return;
  var forceAll = false;
  var running = false;
  var cancelRequested = false;
  var done = 0;
  var total = 0;
  var currentName = '';
  String? summary;

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlgState) {
        final missingCount = ConsoleCatalog.all
            .where((s) => controller.getConsoleCoverFile(s.id) == null)
            .length;

        Future<void> startBatch({required bool ignoreWifiCheck}) async {
          setDlgState(() {
            running = true;
            cancelRequested = false;
            done = 0;
            total = 0;
            currentName = '準備下載全部主機官方縮圖...';
            summary = null;
          });
          final res = await controller.downloadAllConsoleCoversOnWifi(
            forceAll: forceAll,
            ignoreWifiCheck: ignoreWifiCheck,
            shouldCancel: () => cancelRequested,
            onProgress: (d, t, name) {
              if (!ctx.mounted) return;
              setDlgState(() {
                done = d;
                total = t;
                currentName = name;
              });
            },
          );
          if (!ctx.mounted) return;
          final wifiNow = await controller.isWifiConnected();
          if (!ctx.mounted) return;
          setDlgState(() {
            running = false;
            onWifi = wifiNow;
            summary = res.message;
          });
        }

        return AlertDialog(
          icon: Icon(
            onWifi ? Icons.wifi_rounded : Icons.wifi_off_rounded,
            size: 32,
            color: onWifi ? Colors.green : Colors.orange,
          ),
          title: const Text('網路一鍵下載全部主機縮圖'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  onWifi
                      ? '已連上 Wi-Fi／區域網路，可一鍵為全部 ${ConsoleCatalog.all.length} 台主機下載官方縮圖。'
                      : '目前未偵測到 Wi-Fi 連線（建議連上 Wi-Fi 後下載以節省行動數據）。',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                    color: onWifi ? Colors.green : Colors.orange,
                  ),
                ),
                const SizedBox(height: 8),
                Text('尚未下載縮圖主機數：$missingCount / ${ConsoleCatalog.all.length} 台'),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: forceAll,
                  onChanged: running ? null : (v) => setDlgState(() => forceAll = v ?? false),
                  title: const Text('覆蓋重抓已存在的主機縮圖'),
                ),
                if (running) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(value: total > 0 ? done / total : null),
                  const SizedBox(height: 6),
                  Text(
                    total > 0 ? '進度：$done / $total · $currentName' : currentName,
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                ],
                if (summary != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    summary!,
                    style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                          color: Theme.of(ctx).colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            if (running)
              OutlinedButton.icon(
                onPressed: () => setDlgState(() => cancelRequested = true),
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: const Text('停止下載'),
              )
            else ...[
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(controller.strings.t('close')),
              ),
              if (!onWifi)
                OutlinedButton(
                  onPressed: () => startBatch(ignoreWifiCheck: true),
                  child: const Text('仍強制下載'),
                ),
              FilledButton.icon(
                onPressed: () => startBatch(ignoreWifiCheck: false),
                icon: const Icon(Icons.cloud_download_rounded, size: 18),
                label: const Text('連上 Wi-Fi 一鍵下載'),
              ),
            ],
          ],
        );
      },
    ),
  );
}

/// Interactive confirmation dialog shown after scanning folders containing `.exe` / `.com` / `.bat`.
/// All entries start UNCHECKED by default so uncertain or non-game files are NEVER added accidentally.
Future<int> showConfirmExecutablesDialog(
  BuildContext context,
  AppController controller,
  List<PendingExecutableCandidate> candidates,
) async {
  if (candidates.isEmpty) return 0;
  final selectedIndices = <int>{}; // Default: NONE checked; user confirms real games only!

  final confirmed = await showDialog<List<PendingExecutableCandidate>>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlgState) => AlertDialog(
        icon: const Icon(Icons.verified_outlined, size: 30, color: Color(0xFF0EA5E9)),
        title: Text('確認要加入的遊戲執行檔（共 ${candidates.length} 個候選）'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '系統已自動排除常見安裝程式、解除安裝程式、系統工具與非遊戲執行檔。\n'
                '下方 .exe / .com / .bat 預設皆「不勾選」，請僅勾選您確認是遊戲的主程式（不確定請勿勾選）：',
                style: TextStyle(fontSize: 12.5, height: 1.4),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  TextButton(
                    onPressed: () => setDlgState(() {
                      selectedIndices
                        ..clear()
                        ..addAll(List.generate(candidates.length, (i) => i));
                    }),
                    child: const Text('全選'),
                  ),
                  TextButton(
                    onPressed: () => setDlgState(() => selectedIndices.clear()),
                    child: const Text('全部取消'),
                  ),
                  const Spacer(),
                  Text(
                    '已確認：${selectedIndices.length} 個',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                ],
              ),
              const Divider(height: 8),
              Flexible(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: candidates.length,
                    itemBuilder: (_, idx) {
                      final item = candidates[idx];
                      final checked = selectedIndices.contains(idx);
                      final kb = item.sizeBytes < 1048576
                          ? '${(item.sizeBytes / 1024).toStringAsFixed(1)} KB'
                          : '${(item.sizeBytes / 1048576).toStringAsFixed(1)} MB';
                      final tag = item.consoleId == 'dos' ? 'DOS' : 'Win11 PC';
                      return CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: checked,
                        onChanged: (v) {
                          setDlgState(() {
                            if (v == true) {
                              selectedIndices.add(idx);
                            } else {
                              selectedIndices.remove(idx);
                            }
                          });
                        },
                        title: Text(
                          p.basename(item.file.path),
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                        ),
                        subtitle: Text(
                          '[$tag · $kb] ${item.relativePath}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, const <PendingExecutableCandidate>[]),
            child: const Text('全部略過（不加入）'),
          ),
          FilledButton.icon(
            onPressed: selectedIndices.isEmpty
                ? null
                : () {
                    final picked = selectedIndices.map((i) => candidates[i]).toList();
                    Navigator.pop(ctx, picked);
                  },
            icon: const Icon(Icons.check_rounded, size: 18),
            label: Text('加入已確認的 ${selectedIndices.length} 款遊戲'),
          ),
        ],
      ),
    ),
  );

  if (confirmed == null || confirmed.isEmpty) return 0;
  return controller.importConfirmedExecutables(confirmed);
}

/// One-tap confirmation dialog to remove ALL games (both Android & Windows 11).
Future<void> showRemoveAllGamesDialog(
  BuildContext context,
  AppController controller,
) async {
  if (controller.games.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('目前「我的遊戲」清單中沒有任何遊戲')),
    );
    return;
  }
  final total = controller.games.length;
  var deleteRomFiles = false;
  var deleteLocalSaves = false;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlgState) => AlertDialog(
        icon: Icon(
          Icons.delete_sweep_rounded,
          size: 32,
          color: Theme.of(context).colorScheme.error,
        ),
        title: Text('一鍵移除全部遊戲（共 $total 款）'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('確定要一次清空清單中的全部遊戲嗎？'),
            const SizedBox(height: 10),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: deleteRomFiles,
              onChanged: (v) => setDlgState(() => deleteRomFiles = v ?? false),
              title: const Text('同時刪除本機 ROM 實體檔案（不可復原）'),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: deleteLocalSaves,
              onChanged: (v) => setDlgState(() => deleteLocalSaves = v ?? false),
              title: const Text('同時刪除本機遊戲存檔（Google 雲端硬碟備份保留）'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(controller.strings.t('cancel')),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () async {
              final res = await controller.removeAllGames(
                deleteRomFiles: deleteRomFiles,
                deleteLocalSaves: deleteLocalSaves,
              );
              if (ctx.mounted) Navigator.pop(ctx);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      '已一鍵移除全部 ${res.removedGames} 款遊戲'
                      '${res.deletedRomFiles > 0 ? "（同時刪除 ${res.deletedRomFiles} 個 ROM 檔）" : ""}',
                    ),
                  ),
                );
              }
            },
            icon: const Icon(Icons.delete_forever_rounded, size: 18),
            label: const Text('確認全部移除'),
          ),
        ],
      ),
    ),
  );
}
