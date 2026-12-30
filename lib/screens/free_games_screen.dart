import 'dart:io';
import 'package:material_ui/material_ui.dart';

import '../models/console_system.dart';
import '../models/emulator_models.dart';
import '../services/app_controller.dart';
import '../services/free_games_service.dart';
import 'game_actions_helper.dart';

class FreeGamesStoreScreen extends StatefulWidget {
  const FreeGamesStoreScreen({super.key, required this.controller});
  final AppController controller;

  @override
  State<FreeGamesStoreScreen> createState() => _FreeGamesStoreScreenState();
}

class _FreeGamesStoreScreenState extends State<FreeGamesStoreScreen> {
  final Map<String, double> _progress = {};
  final Map<String, String> _status = {};
  String _filterConsole = 'all';

  bool _batchRunning = false;
  bool _batchCancel = false;
  int _batchDone = 0;
  int _batchTotal = 0;
  String _batchLabel = '';

  GameEntry? _findInstalledGame(FreeGameSpec spec) {
    final targetName = spec.fileName.toLowerCase();
    for (final g in widget.controller.games) {
      if (g.consoleId == spec.consoleId &&
          (g.romPath.toLowerCase().endsWith(targetName) || g.title == spec.title)) {
        final f = File(g.romPath);
        if (f.existsSync() && f.lengthSync() > 0) {
          return g;
        }
      }
    }
    return null;
  }

  Future<({bool ok, String message})> _installOne(
    FreeGameSpec spec, {
    bool showSnack = true,
  }) async {
    if (_progress.containsKey(spec.id)) {
      return (ok: false, message: '此遊戲正在下載中...');
    }
    setState(() {
      _progress[spec.id] = 0.02;
      _status[spec.id] = '準備下載...';
    });
    ({bool ok, GameEntry? game, String message}) res;
    try {
      res = await widget.controller.downloadAndInstallFreeGame(
        spec,
        onProgress: (p, msg) {
          if (!mounted) return;
          setState(() {
            _progress[spec.id] = p;
            _status[spec.id] = msg;
          });
        },
      );
    } catch (e) {
      res = (ok: false, game: null, message: '下載安裝發生例外：$e');
    }
    if (!mounted) return (ok: res.ok, message: res.message);
    setState(() {
      _progress.remove(spec.id);
      _status.remove(spec.id);
    });
    if (showSnack) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(res.message),
          duration: Duration(seconds: res.ok ? 4 : 6),
        ),
      );
    }
    return (ok: res.ok, message: res.message);
  }

  Future<void> _installAllMissing() async {
    if (_batchRunning) return;
    final missing = FreeGamesCatalog.all.where((g) => _findInstalledGame(g) == null).toList();
    if (missing.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('全部免費無版權遊戲均已安裝完成！')),
      );
      return;
    }

    setState(() {
      _batchRunning = true;
      _batchCancel = false;
      _batchDone = 0;
      _batchTotal = missing.length;
      _batchLabel = '開始一鍵安裝...';
    });

    var okCount = 0;
    var failCount = 0;
    String? firstFailReason;
    for (final spec in missing) {
      if (_batchCancel || !mounted) break;
      setState(() => _batchLabel = '${spec.title} (${spec.sizeLabel})');
      final res = await _installOne(spec, showSnack: false);
      if (res.ok) {
        okCount++;
      } else {
        failCount++;
        firstFailReason ??= '${spec.title}：${res.message}';
      }
      if (!mounted) break;
      setState(() => _batchDone++);
    }

    if (!mounted) return;
    final canceled = _batchCancel;
    setState(() {
      _batchRunning = false;
      _batchCancel = false;
      _batchLabel = '';
    });
    final summary = canceled
        ? '已停止一鍵下載（成功 $okCount 款${failCount > 0 ? '，失敗 $failCount 款' : ''}）'
        : failCount == 0
            ? '一鍵安裝完成！共新增 $okCount 款免費無版權遊戲至「我的遊戲」'
            : '一鍵安裝結束：成功 $okCount 款、失敗 $failCount 款（$firstFailReason）';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(summary),
        duration: Duration(seconds: failCount > 0 ? 6 : 4),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final missing = FreeGamesCatalog.all.where((g) => _findInstalledGame(g) == null).toList();
        final remainingBytes = missing.fold<int>(0, (s, g) => s + g.sizeBytes);
        final list = FreeGamesCatalog.all.where((g) {
          if (_filterConsole == 'all') return true;
          return g.consoleId == _filterConsole;
        }).toList();

        return Scaffold(
          appBar: AppBar(
            title: const Text('免費無版權遊戲庫'),
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // TOP CARD: One-Tap Install All + Total Required Storage Size
              Card(
                color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.35),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '精選免費／開源無版權遊戲（共 ${FreeGamesCatalog.all.length} 款 · 已安裝 ${FreeGamesCatalog.all.length - missing.length} 款）',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '• 全數來源合法（MIT / BSD 開源與官方免費分享版），安裝後自動加入「我的遊戲」。\n'
                        '• 全部遊戲總容量：${FreeGamesCatalog.formatBytes(FreeGamesCatalog.totalBytes)}'
                        '${missing.isNotEmpty ? " · 尚餘 ${missing.length} 款約需 ${FreeGamesCatalog.formatBytes(remainingBytes)}" : " · 已全部安裝完成"}',
                        style: const TextStyle(fontSize: 12.5, height: 1.5),
                      ),
                      const SizedBox(height: 12),
                      if (_batchRunning) ...[
                        LinearProgressIndicator(
                          value: _batchTotal > 0 ? _batchDone / _batchTotal : null,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '進度：$_batchDone / $_batchTotal · 正在安裝：$_batchLabel',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: () => setState(() => _batchCancel = true),
                            icon: const Icon(Icons.stop_circle_outlined),
                            label: const Text('停止一鍵下載'),
                          ),
                        ),
                      ] else
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: missing.isNotEmpty ? _installAllMissing : null,
                            icon: const Icon(Icons.download_for_offline_rounded),
                            label: Text(
                              missing.isNotEmpty
                                  ? '一鍵全部下載安裝（尚餘 ${missing.length} 款 · 約需 ${FreeGamesCatalog.formatBytes(remainingBytes)}）'
                                  : '全部免費遊戲均已下載安裝',
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: const [
                    ('all', '全部'),
                    ('wasm4', 'WASM-4'),
                    ('tic80', 'TIC-80'),
                    ('nes', 'NES'),
                    ('gb', 'GB'),
                    ('gba', 'GBA'),
                    ('snes', 'SNES'),
                    ('dos', 'DOS'),
                    ('prboom', 'DOOM'),
                  ].map((item) {
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(item.$2),
                        selected: _filterConsole == item.$1,
                        onSelected: (_) => setState(() => _filterConsole = item.$1),
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 12),
              ...list.map((spec) {
                final sys = ConsoleCatalog.byId(spec.consoleId);
                final installed = _findInstalledGame(spec);
                final prog = _progress[spec.id];
                final st = _status[spec.id];

                return Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            CircleAvatar(
                              backgroundColor: sys.accentColor.withValues(alpha: 0.16),
                              child: Icon(sys.icon, color: sys.accentColor),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    spec.title,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14.5,
                                    ),
                                  ),
                                  Text(
                                    '${sys.shortName} · 所需容量：${spec.sizeLabel} · ${spec.license}',
                                    style: Theme.of(context).textTheme.bodySmall,
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: installed != null
                                    ? Colors.green.withValues(alpha: 0.16)
                                    : Colors.blue.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                installed != null ? '已安裝' : spec.sizeLabel,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  color: installed != null ? Colors.green : Colors.blue,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(spec.description, style: const TextStyle(fontSize: 12.5)),
                        if (prog != null) ...[
                          const SizedBox(height: 8),
                          LinearProgressIndicator(value: prog),
                          const SizedBox(height: 3),
                          Text(st ?? '', style: Theme.of(context).textTheme.bodySmall),
                        ],
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            if (installed != null)
                              FilledButton.icon(
                                onPressed: () => launchGameWithDiagnostics(
                                  context,
                                  widget.controller,
                                  installed,
                                ),
                                icon: const Icon(Icons.play_arrow_rounded, size: 18),
                                label: const Text('立即遊玩'),
                              ),
                            FilledButton.tonalIcon(
                              onPressed: prog != null ? null : () => _installOne(spec),
                              icon: const Icon(Icons.download_rounded, size: 16),
                              label: Text(
                                installed != null
                                    ? '重新下載 (${spec.sizeLabel})'
                                    : '個別下載安裝 (${spec.sizeLabel})',
                              ),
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
        );
      },
    );
  }
}
