import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../models/console_system.dart';
import '../models/emulator_models.dart';
import '../services/app_controller.dart';
import '../services/core_download_service.dart';
import '../services/gamepad_input_service.dart';
import '../services/lan_transfer_service.dart';
import '../services/libretro_ffi_service.dart';

/// Interactive Keyboard & Bluetooth/USB Gamepad mapper.
/// When [game] is null -> edits the GLOBAL shared profile used by all games.
/// When [game] is non-null -> edits a PER-GAME custom override profile.
class ControlMappingScreen extends StatefulWidget {
  const ControlMappingScreen({
    super.key,
    required this.controller,
    this.game,
  });

  final AppController controller;
  final GameEntry? game;

  @override
  State<ControlMappingScreen> createState() => _ControlMappingScreenState();
}

class _ControlMappingScreenState extends State<ControlMappingScreen> {
  final FocusNode _captureFocus = FocusNode();
  StreamSubscription<GamepadButtonEvent>? _gamepadSub;
  late ControlMappingProfile _profile;
  String? _listeningActionKey;

  bool get _isPerGame => widget.game != null;

  @override
  void initState() {
    super.initState();
    _profile = _isPerGame
        ? widget.controller.getGameControlProfileOrDefault(widget.game!.romHash).copy()
        : widget.controller.globalControlProfile.copy();
    unawaited(GamepadInputService.instance.acquireCapture(ffi: widget.controller.ffiService));
    _gamepadSub = GamepadInputService.instance.events.listen((ev) {
      if (!mounted || !ev.down || _listeningActionKey == null) return;
      final targetAction = _listeningActionKey!;
      setState(() {
        _profile.actionToGamepadButton.removeWhere((k, v) => k != targetAction && v == ev.button);
        _profile.actionToGamepadButton[targetAction] = ev.button;
        _listeningActionKey = null;
      });
    });
  }

  @override
  void dispose() {
    _gamepadSub?.cancel();
    unawaited(GamepadInputService.instance.releaseCapture());
    _captureFocus.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_isPerGame) {
      await widget.controller.saveGameControlProfile(widget.game!.romHash, _profile);
    } else {
      await widget.controller.saveGlobalControlProfile(_profile);
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _isPerGame
                ? '已儲存「${widget.game!.title}」個別手把／鍵盤設定'
                : '已儲存全遊戲共同手把／鍵盤設定',
          ),
        ),
      );
      Navigator.pop(context);
    }
  }

  List<MacroCombo> _collectAvailableMacros() {
    final seen = <String>{};
    final result = <MacroCombo>[];
    for (final cfg in widget.controller.padConfigs.values) {
      for (final m in cfg.macros) {
        final sig = '${m.name}|${m.buttonIds.join(",")}';
        if (seen.add(sig)) {
          result.add(m);
        }
      }
    }
    return result;
  }

  Future<void> _openCustomMacroForButtonDialog(
    BuildContext sheetCtx,
    String actionKey,
    String actionLabel,
  ) async {
    final existingTarget = _profile.targetForAction(actionKey);
    final nameCtrl = TextEditingController(
      text: existingTarget.type == ButtonOutputTargetType.macro &&
              existingTarget.macroName.isNotEmpty
          ? existingTarget.macroName
          : '波動拳 (↓→A)',
    );
    final selected = existingTarget.type == ButtonOutputTargetType.macro &&
            existingTarget.macroButtonIds.isNotEmpty
        ? List<int>.from(existingTarget.macroButtonIds)
        : <int>[RetroButton.down, RetroButton.right, RetroButton.a];
    var intervalMs = existingTarget.type == ButtonOutputTargetType.macro
        ? existingTarget.macroIntervalMs.clamp(30, 200)
        : 60;

    final saved = await showDialog<bool>(
      context: context,
      builder: (dlgCtx) => StatefulBuilder(
        builder: (dlgCtx, setDlgState) => AlertDialog(
          title: Text('綁定一鍵大招至「$actionLabel」'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: '招式名稱（例如：波動拳、昇龍拳）'),
                ),
                const SizedBox(height: 12),
                Text(
                  '組合鍵順序：${selected.isEmpty ? "（尚未選取）" : selected.map((b) => RetroButton.labels[b] ?? "$b").join(" → ")}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: RetroButton.labels.entries.map((e) {
                    return ActionChip(
                      label: Text(e.value),
                      onPressed: () => setDlgState(() => selected.add(e.key)),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    TextButton.icon(
                      onPressed: selected.isEmpty
                          ? null
                          : () => setDlgState(() => selected.removeLast()),
                      icon: const Icon(Icons.backspace_outlined, size: 16),
                      label: const Text('退回一步'),
                    ),
                    TextButton.icon(
                      onPressed: selected.isEmpty
                          ? null
                          : () => setDlgState(() => selected.clear()),
                      icon: const Icon(Icons.clear_all, size: 16),
                      label: const Text('清空'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text('按鍵間隔：$intervalMs ms'),
                Slider(
                  value: intervalMs.toDouble(),
                  min: 30,
                  max: 200,
                  divisions: 17,
                  onChanged: (v) => setDlgState(() => intervalMs = v.round()),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dlgCtx, false),
              child: Text(widget.controller.strings.t('cancel')),
            ),
            FilledButton(
              onPressed: selected.isEmpty
                  ? null
                  : () {
                      setState(() {
                        _profile.outputTargets[actionKey] = GamepadOutputTarget.macro(
                          macroName: nameCtrl.text.trim().isEmpty
                              ? '自訂大招'
                              : nameCtrl.text.trim(),
                          macroButtonIds: List<int>.from(selected),
                          macroIntervalMs: intervalMs,
                        );
                      });
                      Navigator.pop(dlgCtx, true);
                    },
              child: Text(widget.controller.strings.t('save')),
            ),
          ],
        ),
      ),
    );
    if (saved == true && sheetCtx.mounted) {
      Navigator.pop(sheetCtx);
    }
  }

  Future<void> _pickOutputTarget(String actionKey, String actionLabel) async {
    final current = _profile.targetForAction(actionKey);
    final savedMacros = _collectAvailableMacros();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: DraggableScrollableSheet(
          initialChildSize: 0.78,
          minChildSize: 0.45,
          maxChildSize: 0.92,
          expand: false,
          builder: (_, scrollCtrl) => ListView(
            controller: scrollCtrl,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              Text(
                '設定「$actionLabel」對映目標',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              const SizedBox(height: 6),
              const Text(
                '可維持預設手把按鍵，或將此按鍵對映成「一鍵大招組合鍵（例如 R1 出招）」、「DOS／電腦虛擬鍵盤（例如 Y＝鍵盤 Y、X＝ESC）」或「虛擬滑鼠動作」。',
                style: TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.gamepad_rounded),
                  title: const Text('預設手把按鍵（Joypad）'),
                  trailing: current.type == ButtonOutputTargetType.joypad
                      ? const Icon(Icons.check_circle_rounded, color: Colors.green)
                      : null,
                  onTap: () {
                    setState(() => _profile.outputTargets.remove(actionKey));
                    Navigator.pop(ctx);
                  },
                ),
              ),
              const SizedBox(height: 12),
              Text(
                '對映至一鍵大招（單鍵觸發組合鍵）',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              const SizedBox(height: 6),
              FilledButton.tonalIcon(
                onPressed: () => _openCustomMacroForButtonDialog(ctx, actionKey, actionLabel),
                icon: const Icon(Icons.flash_on_rounded),
                label: const Text('自訂一鍵大招並綁定至此按鍵'),
              ),
              if (savedMacros.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: savedMacros.map((m) {
                    final sel = current.type == ButtonOutputTargetType.macro &&
                        current.macroName == m.name;
                    final seq = m.buttonIds.map((b) => RetroButton.labels[b] ?? '$b').join('→');
                    return ChoiceChip(
                      avatar: const Icon(Icons.flash_on_rounded, size: 16),
                      label: Text('${m.name} ($seq)'),
                      selected: sel,
                      onSelected: (_) {
                        setState(() {
                          _profile.outputTargets[actionKey] = GamepadOutputTarget.macro(
                            macroName: m.name,
                            macroButtonIds: List<int>.from(m.buttonIds),
                            macroIntervalMs: m.intervalMs,
                          );
                        });
                        Navigator.pop(ctx);
                      },
                    );
                  }).toList(),
                ),
              ],
              const SizedBox(height: 16),
              Text(
                '對映至虛擬鍵盤按鍵（DOS / 電腦遊戲適用，如 Y、ESC、ENTER）',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: RetroKey.quickPickKeys.map((k) {
                  final sel = current.type == ButtonOutputTargetType.keyboard &&
                      current.retroKeyCode == k.$2;
                  return ChoiceChip(
                    label: Text(k.$1),
                    selected: sel,
                    onSelected: (_) {
                      setState(() {
                        _profile.outputTargets[actionKey] =
                            GamepadOutputTarget.keyboard(k.$2);
                      });
                      Navigator.pop(ctx);
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 16),
              Text(
                '對映至虛擬滑鼠動作',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: GamepadOutputTarget.mouseActions.map((m) {
                  final sel = current.type == ButtonOutputTargetType.mouse &&
                      current.mouseAction == m.$1;
                  return ChoiceChip(
                    avatar: const Icon(Icons.mouse_rounded, size: 16),
                    label: Text(m.$2),
                    selected: sel,
                    onSelected: (_) {
                      setState(() {
                        _profile.outputTargets[actionKey] =
                            GamepadOutputTarget.mouse(m.$1);
                      });
                      Navigator.pop(ctx);
                    },
                  );
                }).toList(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.controller.strings;
    final title = _isPerGame
        ? '${s.t('per_game_controls')} · ${widget.game!.title}'
        : s.t('global_controls');
    final enabled = !_isPerGame || _profile.useCustomOverride;
    final hz = (1000 / (_profile.turboIntervalMs * 2)).round();

    return Scaffold(
      appBar: AppBar(
        title: Text(title, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: '恢復預設按鍵',
            icon: const Icon(Icons.restart_alt_rounded),
            onPressed: () {
              setState(() {
                _profile = ControlMappingProfile(
                  useCustomOverride: _profile.useCustomOverride,
                );
              });
            },
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(
              onPressed: _save,
              child: Text(s.t('save')),
            ),
          ),
        ],
      ),
      body: KeyboardListener(
        focusNode: _captureFocus,
        autofocus: true,
        onKeyEvent: (event) {
          if (_listeningActionKey != null && event is KeyDownEvent) {
            final targetAction = _listeningActionKey!;
            final padBtn = GamepadInputService.buttonFromFlutterKey(event.logicalKey);
            setState(() {
              if (padBtn != null) {
                _profile.actionToGamepadButton.removeWhere((k, v) => k != targetAction && v == padBtn);
                _profile.actionToGamepadButton[targetAction] = padBtn;
              } else {
                final keyId = event.logicalKey.keyId;
                _profile.actionToKeyId.removeWhere((k, v) => k != targetAction && v == keyId);
                _profile.actionToKeyId[targetAction] = keyId;
              }
              _listeningActionKey = null;
            });
          }
        },
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_isPerGame) ...[
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          '啟用此遊戲專屬鍵盤／手把設定',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                        subtitle: const Text('關閉時將自動沿用「全遊戲共同手把／鍵盤設定」。'),
                        value: _profile.useCustomOverride,
                        onChanged: (v) => setState(() => _profile.useCustomOverride = v),
                      ),
                      if (_profile.useCustomOverride)
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            onPressed: () {
                              setState(() {
                                _profile = widget.controller.globalControlProfile
                                    .copy(useCustomOverride: true);
                              });
                            },
                            icon: const Icon(Icons.copy_rounded, size: 16),
                            label: const Text('從共同設定複製一份來改'),
                          ),
                        ),
                    ] else
                      const Text(
                        '此處設定套用於全部遊戲（單一遊戲可個別覆寫）。已預先支援 Logitech F310／Xbox／藍牙手把即插即用。\n'
                        '每個按鍵皆可設定：① 實體手把／鍵盤綁定、② 對映至鍵盤按鍵（如 Y／ESC）、滑鼠或一鍵大招（如 R1）、③ 單發／連發模式。',
                      ),
                    const Divider(height: 20),
                    Row(
                      children: [
                        const Icon(Icons.speed_rounded, size: 18),
                        const SizedBox(width: 8),
                        Text('連發頻率：約 $hz 次/秒（間隔 ${_profile.turboIntervalMs} ms）'),
                      ],
                    ),
                    Slider(
                      value: _profile.turboIntervalMs.toDouble().clamp(35, 150),
                      min: 35,
                      max: 150,
                      divisions: 23,
                      onChanged: enabled
                          ? (v) => setState(() => _profile.turboIntervalMs = v.round())
                          : null,
                    ),
                  ],
                ),
              ),
            ),
            if (_listeningActionKey != null) ...[
              const SizedBox(height: 12),
              Card(
                color: Theme.of(context).colorScheme.primaryContainer,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      const Icon(Icons.sensors_rounded),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          '正在等待輸入：請按下實體手把按鍵或鍵盤按鍵以綁定「${ControlMappingProfile.actionDefs.firstWhere((e) => e.$1 == _listeningActionKey).$2}」...',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                      TextButton(
                        onPressed: () => setState(() => _listeningActionKey = null),
                        child: Text(s.t('cancel')),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            ...ControlMappingProfile.actionDefs.map((def) {
              final actionKey = def.$1;
              final actionLabel = def.$2;
              final isGamepadAction = def.$3 != null;
              final keyId = _profile.actionToKeyId[actionKey];
              final padBtn = _profile.actionToGamepadButton[actionKey];
              final isListening = _listeningActionKey == actionKey;
              final target = _profile.targetForAction(actionKey);
              final isTurbo = _profile.isTurbo(actionKey);

              return Card(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  actionLabel,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    color: enabled ? null : Colors.grey,
                                  ),
                                ),
                                if (padBtn != null && padBtn.isNotEmpty)
                                  Text(
                                    '實體手把：${GamepadInputService.displayLabelForButton(padBtn)} · 鍵盤：${ControlMappingProfile.keyLabelForId(keyId)}',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          FilledButton.tonal(
                            onPressed: enabled
                                ? () {
                                    _captureFocus.requestFocus();
                                    setState(() => _listeningActionKey = actionKey);
                                  }
                                : null,
                            child: Text(
                              isListening
                                  ? '請按鍵...'
                                  : (padBtn != null && padBtn.isNotEmpty
                                      ? GamepadInputService.displayLabelForButton(padBtn)
                                      : ControlMappingProfile.keyLabelForId(keyId)),
                            ),
                          ),
                        ],
                      ),
                      if (isGamepadAction) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            // Single vs Turbo pill
                            ChoiceChip(
                              label: const Text('單發'),
                              selected: !isTurbo,
                              onSelected: enabled
                                  ? (_) => setState(() => _profile.turboActions.remove(actionKey))
                                  : null,
                            ),
                            ChoiceChip(
                              label: const Text('連發'),
                              selected: isTurbo,
                              onSelected: enabled
                                  ? (_) => setState(() => _profile.turboActions.add(actionKey))
                                  : null,
                            ),
                            // Gamepad -> Virtual Keyboard / Mouse / One-Tap Macro target
                            ActionChip(
                              avatar: Icon(
                                target.type == ButtonOutputTargetType.macro
                                    ? Icons.flash_on_rounded
                                    : target.type == ButtonOutputTargetType.mouse
                                        ? Icons.mouse_rounded
                                        : target.type == ButtonOutputTargetType.keyboard
                                            ? Icons.keyboard_rounded
                                            : Icons.gamepad_rounded,
                                size: 16,
                              ),
                              label: Text('對映：${target.displayLabel}'),
                              onPressed: enabled
                                  ? () => _pickOutputTarget(actionKey, actionLabel)
                                  : null,
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              );
            }),
          ],
        ),
      ),
    );
  }
}

class VirtualPadEditorScreen extends StatefulWidget {
  const VirtualPadEditorScreen({
    super.key,
    required this.controller,
    required this.consoleId,
  });

  final AppController controller;
  final String consoleId;

  @override
  State<VirtualPadEditorScreen> createState() => _VirtualPadEditorScreenState();
}

class _VirtualPadEditorScreenState extends State<VirtualPadEditorScreen> {
  late VirtualPadConfig _cfg;

  @override
  void initState() {
    super.initState();
    final cur = widget.controller.getPadConfig(widget.consoleId);
    _cfg = VirtualPadConfig(
      showOverlay: cur.showOverlay,
      opacity: cur.opacity,
      scale: cur.scale,
      skin: cur.skin,
      dpadOffset: cur.dpadOffset,
      abxyOffset: cur.abxyOffset,
      turboButtons: Set<int>.from(cur.turboButtons),
      macros: List<MacroCombo>.from(cur.macros),
    );
  }

  Future<void> _save() async {
    await widget.controller.savePadConfig(widget.consoleId, _cfg);
    if (mounted) Navigator.pop(context);
  }

  void _addMacroDialog() {
    final nameCtrl = TextEditingController(text: '波動拳 (↓→A)');
    final selected = <int>[RetroButton.down, RetroButton.right, RetroButton.a];
    String? bindActionKey = 'r'; // Default suggestion: R1

    const bindableGamepadButtons = <(String?, String)>[
      (null, '不綁定實體手把按鍵（僅虛擬按鍵）'),
      ('r', '實體手把 R1（右肩鍵）'),
      ('l', '實體手把 L1（左肩鍵）'),
      ('r2', '實體手把 R2（右扳機）'),
      ('l2', '實體手把 L2（左扳機）'),
      ('x', '實體手把 X'),
      ('y', '實體手把 Y'),
      ('a', '實體手把 A'),
      ('b', '實體手把 B'),
      ('select', '實體手把 SELECT'),
      ('start', '實體手把 START'),
    ];

    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(widget.controller.strings.t('macro_add')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: '招式名稱'),
                ),
                const SizedBox(height: 12),
                Text('組合鍵順序：${selected.map((b) => RetroButton.labels[b] ?? '$b').join(' → ')}'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: RetroButton.labels.entries.map((e) {
                    return ActionChip(
                      label: Text(e.value),
                      onPressed: () {
                        setDialogState(() => selected.add(e.key));
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: () => setDialogState(() => selected.clear()),
                  icon: const Icon(Icons.clear_all, size: 18),
                  label: const Text('清空順序'),
                ),
                const Divider(height: 16),
                const Text(
                  '同時綁定至實體手把按鍵（例如 R1）：',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                DropdownButtonFormField<String?>(
                  initialValue: bindActionKey,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: bindableGamepadButtons
                      .map((item) => DropdownMenuItem<String?>(
                            value: item.$1,
                            child: Text(item.$2, overflow: TextOverflow.ellipsis),
                          ))
                      .toList(),
                  onChanged: (v) => setDialogState(() => bindActionKey = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(widget.controller.strings.t('cancel')),
            ),
            FilledButton(
              onPressed: () async {
                if (nameCtrl.text.trim().isNotEmpty && selected.isNotEmpty) {
                  final macroName = nameCtrl.text.trim();
                  final buttons = List<int>.from(selected);
                  setState(() {
                    _cfg.macros.add(MacroCombo(
                      id: 'm_${DateTime.now().millisecondsSinceEpoch}',
                      name: macroName,
                      buttonIds: buttons,
                    ));
                  });
                  if (bindActionKey != null) {
                    final globalProfile = widget.controller.globalControlProfile.copy();
                    globalProfile.outputTargets[bindActionKey!] = GamepadOutputTarget.macro(
                      macroName: macroName,
                      macroButtonIds: buttons,
                    );
                    await widget.controller.saveGlobalControlProfile(globalProfile);
                  }
                }
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: Text(widget.controller.strings.t('save')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.controller.strings;
    final console = ConsoleCatalog.byId(widget.consoleId);

    return Scaffold(
      appBar: AppBar(
        title: Text('${s.t('pad_editor_title')} · ${console.shortName}'),
        actions: [
          IconButton(
            tooltip: s.t('pad_reset'),
            icon: const Icon(Icons.restart_alt_rounded),
            onPressed: () {
              setState(() {
                _cfg = VirtualPadConfig();
              });
            },
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(
              onPressed: _save,
              child: Text(s.t('save')),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final w = constraints.maxWidth;
                final h = constraints.maxHeight;
                return Container(
                  decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: console.accentColor.withValues(alpha: 0.6)),
                  ),
                  child: Stack(
                    children: [
                      Center(
                        child: Text(
                          '拖曳下方十字鍵與 ABXY 調整橫屏位置\n(${console.shortName})',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white54),
                        ),
                      ),
                      Positioned(
                        left: (_cfg.dpadOffset.dx * w).clamp(0, w - 96),
                        top: (_cfg.dpadOffset.dy * h).clamp(0, h - 96),
                        child: GestureDetector(
                          onPanUpdate: (d) {
                            setState(() {
                              _cfg.dpadOffset = Offset(
                                (_cfg.dpadOffset.dx + d.delta.dx / w).clamp(0.0, 0.8),
                                (_cfg.dpadOffset.dy + d.delta.dy / h).clamp(0.0, 0.75),
                              );
                            });
                          },
                          child: Opacity(
                            opacity: _cfg.opacity,
                            child: Transform.scale(
                              scale: _cfg.scale,
                              child: Container(
                                width: 88,
                                height: 88,
                                decoration: BoxDecoration(
                                  color: _cfg.skin.baseColor,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: _cfg.skin.accentColor, width: 2),
                                ),
                                child: Icon(Icons.gamepad, color: _cfg.skin.accentColor, size: 36),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: (_cfg.abxyOffset.dx * w).clamp(0, w - 96),
                        top: (_cfg.abxyOffset.dy * h).clamp(0, h - 96),
                        child: GestureDetector(
                          onPanUpdate: (d) {
                            setState(() {
                              _cfg.abxyOffset = Offset(
                                (_cfg.abxyOffset.dx + d.delta.dx / w).clamp(0.0, 0.82),
                                (_cfg.abxyOffset.dy + d.delta.dy / h).clamp(0.0, 0.75),
                              );
                            });
                          },
                          child: Opacity(
                            opacity: _cfg.opacity,
                            child: Transform.scale(
                              scale: _cfg.scale,
                              child: Container(
                                width: 88,
                                height: 88,
                                decoration: BoxDecoration(
                                  color: _cfg.skin.baseColor,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: _cfg.skin.accentColor, width: 2),
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  'A B\nX Y',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: _cfg.skin.accentColor,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 16),
          SwitchListTile(
            title: Text(s.t('pad_show_overlay')),
            value: _cfg.showOverlay,
            onChanged: (v) => setState(() => _cfg.showOverlay = v),
          ),
          ListTile(
            title: Text('${s.t('pad_opacity')} (${(_cfg.opacity * 100).round()}%)'),
            subtitle: Slider(
              value: _cfg.opacity,
              min: 0.2,
              max: 1.0,
              onChanged: (v) => setState(() => _cfg.opacity = v),
            ),
          ),
          ListTile(
            title: Text('${s.t('pad_scale')} (${(_cfg.scale * 100).round()}%)'),
            subtitle: Slider(
              value: _cfg.scale,
              min: 0.7,
              max: 1.4,
              onChanged: (v) => setState(() => _cfg.scale = v),
            ),
          ),
          const SizedBox(height: 8),
          Text(s.t('pad_skin'), style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: GamepadSkin.values.map((skin) {
              return ChoiceChip(
                label: Text(skin.label),
                selected: _cfg.skin == skin,
                onSelected: (_) => setState(() => _cfg.skin = skin),
              );
            }).toList(),
          ),
          const Divider(height: 32),
          Text(s.t('turbo_keys'), style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              RetroButton.a,
              RetroButton.b,
              RetroButton.x,
              RetroButton.y,
              RetroButton.l,
              RetroButton.r,
            ].map((btn) {
              final active = _cfg.turboButtons.contains(btn);
              return FilterChip(
                label: Text('${RetroButton.labels[btn]} 連發'),
                selected: active,
                onSelected: (v) {
                  setState(() {
                    if (v) {
                      _cfg.turboButtons.add(btn);
                    } else {
                      _cfg.turboButtons.remove(btn);
                    }
                  });
                },
              );
            }).toList(),
          ),
          const Divider(height: 32),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(s.t('macro_title'), style: Theme.of(context).textTheme.titleMedium),
              ),
              FilledButton.tonalIcon(
                onPressed: _addMacroDialog,
                icon: const Icon(Icons.add),
                label: Text(s.t('macro_add')),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_cfg.macros.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text('尚未設定一鍵大招，點擊上方新增組合鍵序列（例如 ↓ → A）。'),
              ),
            )
          else
            ..._cfg.macros.map((m) => Card(
                  child: ListTile(
                    leading: const Icon(Icons.flash_on_rounded),
                    title: Text(m.name),
                    subtitle: Text(m.buttonIds.map((b) => RetroButton.labels[b] ?? '$b').join(' → ')),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => setState(() => _cfg.macros.removeWhere((x) => x.id == m.id)),
                    ),
                  ),
                )),
        ],
      ),
    );
  }
}

class GamepadDiagnosticScreen extends StatefulWidget {
  const GamepadDiagnosticScreen({super.key, required this.controller});
  final AppController controller;

  @override
  State<GamepadDiagnosticScreen> createState() => _GamepadDiagnosticScreenState();
}

class _GamepadDiagnosticScreenState extends State<GamepadDiagnosticScreen> {
  final FocusNode _focusNode = FocusNode();
  StreamSubscription<GamepadButtonEvent>? _gamepadSub;
  StreamSubscription<GamepadAnalogEvent>? _analogSub;
  // Latest stick values per physical device (libretro range -32767..32767).
  final Map<int, GamepadAnalogEvent> _analogByDevice = {};
  final Set<String> _pressedGamepadButtons = {};
  final Set<String> _pressedKeys = {};
  final List<String> _eventLog = [];
  String _lastDeviceName = '';

  @override
  void initState() {
    super.initState();
    unawaited(GamepadInputService.instance.acquireCapture(ffi: widget.controller.ffiService));
    _analogSub = GamepadInputService.instance.analogEvents.listen((ev) {
      if (!mounted) return;
      setState(() {
        _lastDeviceName = ev.deviceName;
        _analogByDevice[ev.deviceId] = ev;
      });
    });
    _gamepadSub = GamepadInputService.instance.events.listen((ev) {
      if (!mounted) return;
      setState(() {
        _lastDeviceName = ev.deviceName;
        if (ev.down) {
          _pressedGamepadButtons.add(ev.button);
          _eventLog.insert(
            0,
            'GAMEPAD DOWN: ${GamepadInputService.displayLabelForButton(ev.button)} (${ev.label})',
          );
          if (_eventLog.length > 24) _eventLog.removeLast();
        } else {
          _pressedGamepadButtons.remove(ev.button);
        }
      });
    });
  }

  int _stickValue(int Function(GamepadAnalogEvent) pick) {
    var best = 0;
    for (final e in _analogByDevice.values) {
      final v = pick(e);
      if (v.abs() > best.abs()) best = v;
    }
    return best;
  }

  Widget _stickReadout(BuildContext context, String title, String xKey, int x, String yKey, int y) {
    final primary = Theme.of(context).colorScheme.primary;
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text('$xKey: $x', key: ValueKey('stick_$xKey'), style: TextStyle(color: x != 0 ? primary : null)),
          Text('$yKey: $y', key: ValueKey('stick_$yKey'), style: TextStyle(color: y != 0 ? primary : null)),
        ],
      ),
    );
  }

  Widget _buildAnalogStickCard(BuildContext context) {
    final lx = _stickValue((e) => e.lx);
    final ly = _stickValue((e) => e.ly);
    final rx = _stickValue((e) => e.rx);
    final ry = _stickValue((e) => e.ry);
    return Card(
      key: const ValueKey('analog_stick_card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('類比搖桿即時監測', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            Row(
              children: [
                _stickReadout(context, '左搖桿 Left', 'LX', lx, 'LY', ly),
                _stickReadout(context, '右搖桿 Right', 'RX', rx, 'RY', ry),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _gamepadSub?.cancel();
    _analogSub?.cancel();
    unawaited(GamepadInputService.instance.releaseCapture());
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.controller.strings;

    return Scaffold(
      appBar: AppBar(
        title: Text(s.t('gamepad_diag_title')),
        actions: [
          TextButton.icon(
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ControlMappingScreen(controller: widget.controller),
                ),
              );
            },
            icon: const Icon(Icons.tune_rounded),
            label: const Text('前往綁定'),
          ),
        ],
      ),
      body: KeyboardListener(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: (event) {
          final padBtn = GamepadInputService.buttonFromFlutterKey(event.logicalKey);
          final label = event.logicalKey.keyLabel.isNotEmpty
              ? event.logicalKey.keyLabel
              : event.logicalKey.debugName ?? 'Key';
          setState(() {
            if (event is KeyDownEvent) {
              if (padBtn != null) {
                _pressedGamepadButtons.add(padBtn);
                _eventLog.insert(
                  0,
                  'GAMEPAD DOWN: ${GamepadInputService.displayLabelForButton(padBtn)} ($label)',
                );
              } else {
                _pressedKeys.add(label);
                _eventLog.insert(0, 'KEY DOWN: $label (${event.physicalKey.debugName})');
              }
              if (_eventLog.length > 24) _eventLog.removeLast();
            } else if (event is KeyUpEvent) {
              if (padBtn != null) {
                _pressedGamepadButtons.remove(padBtn);
              } else {
                _pressedKeys.remove(label);
              }
            }
          });
        },
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(s.t('gamepad_diag_hint')),
                    if (_lastDeviceName.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        '已偵測裝置：$_lastDeviceName',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    FilledButton.tonalIcon(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => ControlMappingScreen(controller: widget.controller),
                          ),
                        );
                      },
                      icon: const Icon(Icons.keyboard_rounded),
                      label: Text(s.t('global_controls')),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '實體手把按鍵即時監測（Logitech F310 / Xbox / 藍牙手把）',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: GamepadInputService.standardButtons.take(14).map((item) {
                        final isDown = _pressedGamepadButtons.contains(item.$1);
                        return Chip(
                          avatar: Icon(
                            isDown ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                            size: 16,
                            color: isDown ? Theme.of(context).colorScheme.primary : null,
                          ),
                          label: Text(item.$2),
                          backgroundColor: isDown
                              ? Theme.of(context).colorScheme.primaryContainer
                              : null,
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            _buildAnalogStickCard(context),
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('鍵盤按鍵即時監測', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        'Arrow Up', 'Arrow Down', 'Arrow Left', 'Arrow Right',
                        'Z', 'X', 'A', 'S', 'Q', 'E', 'Enter', 'F1', 'F2',
                      ].map((k) {
                        final isDown = _pressedKeys.contains(k) ||
                            _pressedKeys.contains(k.toLowerCase());
                        return Chip(
                          avatar: Icon(
                            isDown ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                            size: 16,
                            color: isDown ? Theme.of(context).colorScheme.primary : null,
                          ),
                          label: Text(k),
                          backgroundColor: isDown
                              ? Theme.of(context).colorScheme.primaryContainer
                              : null,
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('最近輸入事件紀錄', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    if (_eventLog.isEmpty)
                      const Text('請按下實體藍牙／USB 手把（如 Logitech F310）或鍵盤任一按鍵...')
                    else
                      ..._eventLog.map((e) => Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Text(e, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
                          )),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class WifiTransferScreen extends StatefulWidget {
  const WifiTransferScreen({super.key, required this.controller});
  final AppController controller;

  @override
  State<WifiTransferScreen> createState() => _WifiTransferScreenState();
}

class _WifiTransferScreenState extends State<WifiTransferScreen> {
  final TextEditingController _peerUrlCtrl = TextEditingController();
  final TextEditingController _peerPinCtrl = TextEditingController();
  String _transferType = 'rom';
  bool _isBusy = false;
  bool _cancelTransfer = false;
  int _progressDone = 0;
  int _progressTotal = 0;
  String _progressLabel = '';
  List<RemoteTransferFile> _remoteFiles = [];

  @override
  void initState() {
    super.initState();
    widget.controller.lanService.startDiscovery(
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
  }

  @override
  void dispose() {
    widget.controller.lanService.stopDiscovery();
    if (!widget.controller.lanService.isRunning) {
      widget.controller.pcTranslationService.setKeepScreenOn(false);
    }
    _peerUrlCtrl.dispose();
    _peerPinCtrl.dispose();
    super.dispose();
  }

  Directory _destDirForType(String type) => switch (type) {
        'bios' => widget.controller.biosDir,
        'save' => widget.controller.savesDir,
        _ => widget.controller.defaultRomsDir,
      };

  Future<bool> _confirmOverwriteDialog(String relativePath) async {
    if (!mounted) return false;
    final res = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('目標檔案已存在'),
        content: Text('對方裝置已有「$relativePath」，是否確定覆蓋？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('略過'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('確認覆蓋'),
          ),
        ],
      ),
    );
    return res == true;
  }

  bool _overwriteAllLocal = false;

  /// Asked when a pulled file already exists locally: overwrite this / overwrite all / skip.
  Future<bool> _confirmLocalOverwriteDialog(String relativePath) async {
    if (_overwriteAllLocal) return true;
    if (!mounted) return false;
    final res = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('本機已有同名檔案'),
        content: Text('「$relativePath」已存在於本機，是否覆蓋？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'skip'),
            child: const Text('略過'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'all'),
            child: const Text('全部覆蓋'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'one'),
            child: const Text('覆蓋此檔'),
          ),
        ],
      ),
    );
    if (res == 'all') {
      _overwriteAllLocal = true;
      return true;
    }
    return res == 'one';
  }

  Future<void> _toggle() async {
    final lan = widget.controller.lanService;
    if (lan.isRunning) {
      await lan.stop();
      await widget.controller.pcTranslationService.setKeepScreenOn(false);
    } else {
      await widget.controller.pcTranslationService.setKeepScreenOn(true);
      await lan.start(
        romsDir: widget.controller.romsDir,
        fallbackRomsDir: widget.controller.defaultRomsDir,
        biosDir: widget.controller.biosDir,
        coresDir: widget.controller.coresDir,
        savesDir: widget.controller.savesDir,
        onAutoStopped: () {
          widget.controller.pcTranslationService.setKeepScreenOn(false);
          if (mounted) {
            setState(() {});
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Wi-Fi 傳檔伺服器閒置逾時，已自動安全關閉')),
            );
          }
        },
        onFileReceived: (type, file) async {
          if (type == 'rom') {
            final ext = p.extension(file.path).toLowerCase().replaceFirst('.', '');
            final isKnownRom = ConsoleCatalog.detectByExtension(
                  ext,
                  filePath: file.path,
                  allowUncertainExecutables: false,
                ) !=
                null;
            final isConfirmedExe =
                ConsoleCatalog.detectConfirmableExecutableConsole(ext, p.basename(file.path)) !=
                    null;
            if (isKnownRom || isConfirmedExe) {
              try {
                await widget.controller.importRomFile(file, copyToRomsDir: false);
              } catch (_) {}
            }
          }
          if (mounted) setState(() {});
        },
      );
    }
    if (mounted) setState(() {});
  }

  Future<void> _pushFilesToPeer() async {
    final target = _peerUrlCtrl.text.trim();
    final pin = _peerPinCtrl.text.trim();
    if (target.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('請先點選下方自動偵測到的裝置，或輸入對方網址（例：192.168.1.25:8099）')),
      );
      return;
    }
    if (pin.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('請先輸入對方裝置畫面上顯示的 6 位數配對碼')),
      );
      return;
    }
    final picked = await FilePicker.pickFiles(
      dialogTitle: '選擇要傳送到對方裝置的檔案（可多選）',
    );
    if (picked.isEmpty) return;

    setState(() {
      _isBusy = true;
      _cancelTransfer = false;
      _progressDone = 0;
      _progressTotal = picked.length;
      _progressLabel = '準備傳送...';
    });
    var okCount = 0;
    var failCount = 0;
    for (var i = 0; i < picked.length; i++) {
      if (_cancelTransfer || !mounted) break;
      final pf = picked[i];
      if (pf.path == null) continue;
      setState(() {
        _progressDone = i;
        _progressLabel = p.basename(pf.path!);
      });
      final res = await widget.controller.lanService.sendFileToPeer(
        baseUrl: target,
        targetType: _transferType,
        file: File(pf.path!),
        pairingCode: pin,
        onConfirmOverwrite: _confirmOverwriteDialog,
      );
      if (res.ok) {
        okCount++;
      } else {
        failCount++;
      }
      if (mounted) {
        setState(() => _progressDone = i + 1);
      }
    }
    if (!mounted) return;
    setState(() {
      _isBusy = false;
      _progressLabel = '';
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('傳送完成：成功 $okCount 個${failCount > 0 ? "，失敗/略過 $failCount 個" : ""}'),
      ),
    );
  }

  /// Sends an entire local folder (including all nested subfolders & files) to a peer device.
  /// Works on Windows 11 filesystem folders and Android SAF `content://` folders alike.
  Future<void> _pushFolderToPeer() async {
    final target = _peerUrlCtrl.text.trim();
    final pin = _peerPinCtrl.text.trim();
    if (target.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('請先點選下方自動偵測到的裝置，或輸入對方網址（例：192.168.1.25:8099）')),
      );
      return;
    }
    if (pin.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('請先輸入對方裝置畫面上顯示的 6 位數配對碼')),
      );
      return;
    }
    final uri = await FilePicker.pickDirectory(
      dialogTitle: '選擇要整個傳送給對方的資料夾（會自動傳送全部子資料夾與檔案）',
    );
    if (uri == null) return;

    setState(() {
      _isBusy = true;
      _cancelTransfer = false;
      _progressDone = 0;
      _progressTotal = 0;
      _progressLabel = '正在掃描資料夾內全部檔案...';
    });

    ({bool ok, int sent, int failed, int total, String message}) result;
    Directory? safTempDir;
    try {
      if (Platform.isAndroid && uri.scheme == 'content') {
        safTempDir = Directory(
          p.join(
            Directory.systemTemp.path,
            'he_folder_push_${DateTime.now().millisecondsSinceEpoch}',
          ),
        );
        await safTempDir.create(recursive: true);
        final decodedRoot = AppController.decodeAndroidTreeUri(uri.toString());
        final rootFolderName = p.basename(decodedRoot);
        final scanned = await widget.controller.pcTranslationService.scanAndroidSafTree(
          treeUri: uri.toString(),
          extensions: const [],
          destDir: safTempDir.path,
        );
        final items = scanned
            .map((m) {
              final lp = m['localPath'] ?? '';
              final rp = m['relativePath'] ?? p.basename(lp);
              final rel = rootFolderName.isNotEmpty && !rp.startsWith('$rootFolderName/')
                  ? '$rootFolderName/$rp'
                  : rp;
              return (file: File(lp), relativePath: rel);
            })
            .where((e) => e.file.path.isNotEmpty && e.file.existsSync())
            .toList();

        result = await widget.controller.lanService.sendMappedFilesToPeer(
          baseUrl: target,
          targetType: _transferType,
          items: items,
          pairingCode: pin,
          onConfirmOverwrite: _confirmOverwriteDialog,
          shouldCancel: () => _cancelTransfer || !mounted,
          onProgress: (done, total, rel) {
            if (!mounted) return;
            setState(() {
              _progressDone = done;
              _progressTotal = total;
              _progressLabel = rel;
            });
          },
        );
      } else {
        final dirPath = uri.scheme == 'file' ? uri.toFilePath() : uri.toString();
        result = await widget.controller.lanService.sendFolderToPeer(
          baseUrl: target,
          targetType: _transferType,
          folder: Directory(dirPath),
          pairingCode: pin,
          onConfirmOverwrite: _confirmOverwriteDialog,
          includeFolderName: true,
          shouldCancel: () => _cancelTransfer || !mounted,
          onProgress: (done, total, rel) {
            if (!mounted) return;
            setState(() {
              _progressDone = done;
              _progressTotal = total;
              _progressLabel = rel;
            });
          },
        );
      }
    } finally {
      if (safTempDir != null) {
        try {
          if (await safTempDir.exists()) await safTempDir.delete(recursive: true);
        } catch (_) {}
      }
    }

    if (!mounted) return;
    setState(() {
      _isBusy = false;
      _cancelTransfer = false;
      _progressLabel = '';
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(result.message), duration: const Duration(seconds: 4)),
    );
  }

  Future<void> _browsePeerFiles() async {
    final target = _peerUrlCtrl.text.trim();
    final pin = _peerPinCtrl.text.trim();
    if (target.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('請先選擇或輸入對方裝置 IP 網址')),
      );
      return;
    }
    if (pin.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('請先輸入對方裝置畫面上顯示的 6 位數配對碼')),
      );
      return;
    }
    setState(() {
      _isBusy = true;
      _progressTotal = 0;
      _progressLabel = '正在讀取對方檔案與資料夾清單...';
    });
    final res = await widget.controller.lanService.fetchPeerFiles(
      baseUrl: target,
      targetType: _transferType,
      pairingCode: pin,
    );
    if (!mounted) return;
    setState(() {
      _isBusy = false;
      _progressLabel = '';
      _remoteFiles = res.files;
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(res.message)));
  }

  Future<void> _pullSingleFile(RemoteTransferFile rf) async {
    final target = _peerUrlCtrl.text.trim();
    final pin = _peerPinCtrl.text.trim();
    if (target.isEmpty || pin.isEmpty) return;
    setState(() {
      _isBusy = true;
      _progressDone = 0;
      _progressTotal = 1;
      _progressLabel = rf.relativePath;
    });
    final destDir = _destDirForType(rf.type);
    final res = await widget.controller.lanService.pullFileFromPeer(
      baseUrl: target,
      remoteFile: rf,
      destDir: destDir,
      pairingCode: pin,
      preserveSubdirs: true,
      onConfirmOverwrite: _confirmLocalOverwriteDialog,
    );
    if (res.ok && res.file != null && rf.type == 'rom') {
      await widget.controller.importRomFile(res.file!, copyToRomsDir: false);
    }
    if (!mounted) return;
    setState(() {
      _isBusy = false;
      _progressLabel = '';
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(res.message)));
  }

  /// Batch-pulls an entire remote folder (or all remote files) into local storage.
  Future<void> _pullBatchFiles(List<RemoteTransferFile> files, String label) async {
    final target = _peerUrlCtrl.text.trim();
    final pin = _peerPinCtrl.text.trim();
    if (target.isEmpty || pin.isEmpty || files.isEmpty) return;
    setState(() {
      _isBusy = true;
      _cancelTransfer = false;
      _progressDone = 0;
      _progressTotal = files.length;
      _progressLabel = '準備拉取 $label...';
    });

    _overwriteAllLocal = false;
    final destDir = _destDirForType(files.first.type);
    final res = await widget.controller.lanService.pullFilesFromPeer(
      baseUrl: target,
      files: files,
      destDir: destDir,
      pairingCode: pin,
      preserveSubdirs: true,
      shouldCancel: () => _cancelTransfer || !mounted,
      onConfirmOverwrite: _confirmLocalOverwriteDialog,
      onProgress: (done, total, rel) {
        if (!mounted) return;
        setState(() {
          _progressDone = done;
          _progressTotal = total;
          _progressLabel = rel;
        });
      },
      onFilePulled: (rf, savedFile) async {
        if (rf.type == 'rom') {
          await widget.controller.importRomFile(savedFile, copyToRomsDir: false);
        }
      },
    );
    if (!mounted) return;
    setState(() {
      _isBusy = false;
      _cancelTransfer = false;
      _progressLabel = '';
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$label · ${res.message}'), duration: const Duration(seconds: 4)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.controller.strings;
    final lan = widget.controller.lanService;
    final peers = lan.discoveredPeers;
    final remoteFolders = LanTransferService.groupRemoteFolders(_remoteFiles);

    return Scaffold(
      appBar: AppBar(title: Text('${s.t('wifi_title')}（手機 ⇄ 電腦／手機）')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Section 1: Local Receive & Share Server
          Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        lan.isRunning ? Icons.wifi_tethering_rounded : Icons.wifi_off_rounded,
                        size: 30,
                        color: lan.isRunning ? Colors.green : Colors.grey,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              '一、開啟本機 Wi-Fi 雙向傳檔伺服器（支援整個資料夾）',
                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '支援「手機 ⇄ 電腦」與「手機 ⇄ 手機（同 Wi-Fi 或開手機個人熱點）」。啟動後會產生一次性 6 位數配對碼（閒置 15 分鐘自動關閉；已停用遠端上傳核心）。',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  if (lan.serverUrl != null) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: SelectableText(
                                  lan.serverUrl!,
                                  style: const TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.bold,
                                    fontFamily: 'monospace',
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: '複製網址',
                                icon: const Icon(Icons.copy_rounded),
                                onPressed: () {
                                  Clipboard.setData(ClipboardData(text: lan.serverUrl!));
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('已複製區域網網址')),
                                  );
                                },
                              ),
                            ],
                          ),
                          if (lan.pairingCode != null) ...[
                            const Divider(height: 10),
                            Row(
                              children: [
                                const Icon(Icons.lock_rounded, size: 18, color: Colors.amber),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: SelectableText(
                                    '一次性配對碼：${lan.pairingCode!}',
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                      fontFamily: 'monospace',
                                      letterSpacing: 1.5,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: '複製配對碼',
                                  icon: const Icon(Icons.copy_rounded, size: 18),
                                  onPressed: () {
                                    Clipboard.setData(ClipboardData(text: lan.pairingCode!));
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(content: Text('已複製 6 位數配對碼')),
                                    );
                                  },
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _toggle,
                      icon: Icon(lan.isRunning ? Icons.stop_rounded : Icons.play_arrow_rounded),
                      label: Text(lan.isRunning ? s.t('wifi_stop') : s.t('wifi_start')),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (Platform.isAndroid && !kGooglePlayBuild)
                        OutlinedButton.icon(
                          onPressed: () async {
                            await widget.controller.pcTranslationService
                                .requestAllFilesPermission();
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('請在系統設定開啟「允許管理所有檔案」，即可直接寫入自訂遊戲資料夾。'),
                              ),
                            );
                          },
                          icon: const Icon(Icons.admin_panel_settings_outlined, size: 18),
                          label: const Text('授權寫入自訂資料夾'),
                        ),
                      OutlinedButton.icon(
                        onPressed: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) =>
                                InternalRomFilesManagerScreen(controller: widget.controller),
                          ),
                        ),
                        icon: const Icon(Icons.folder_delete_outlined, size: 18),
                        label: const Text('管理／刪除內建預設 ROM 檔案'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),

          // Section 2: Direct App-to-App Push / Pull (Phone <-> PC & Phone <-> Phone)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.devices_rounded, color: Colors.lightBlueAccent),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '二、裝置互傳（手機 ⇄ 電腦 ／ 手機 ⇄ 手機 批次直傳）',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '兩台手機或電腦連同一個 Wi-Fi（或其中一支手機開「個人熱點」給另一支連），在接收端開啟上方「啟動伺服器」，發送端點選下方偵測到的裝置並輸入 6 位數配對碼即可互傳檔案或整個資料夾。',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 10),
                  if (peers.isNotEmpty) ...[
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: peers.map((peer) {
                        return ActionChip(
                          avatar: Icon(
                            peer.platform == 'windows'
                                ? Icons.computer_rounded
                                : Icons.smartphone_rounded,
                            size: 16,
                          ),
                          label: Text('${peer.deviceName} · ${peer.ip}'),
                          onPressed: () {
                            _peerUrlCtrl.text = peer.baseUrl;
                            setState(() {});
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 10),
                  ] else
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Text(
                        '正在自動搜尋同 Wi-Fi 的其他掌機模擬器裝置...（也可手動輸入對方 IP）',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.amber),
                      ),
                    ),
                  TextField(
                    controller: _peerUrlCtrl,
                    decoration: const InputDecoration(
                      labelText: '對方裝置網址或 IP',
                      hintText: '例：192.168.1.25:8099',
                      prefixIcon: Icon(Icons.link_rounded),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _peerPinCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: '對方裝置 6 位數配對碼',
                      hintText: '請輸入對方螢幕上顯示的 6 位數配對碼',
                      prefixIcon: Icon(Icons.lock_outline_rounded),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      ('rom', '遊戲 ROM'),
                      ('save', '遊戲存檔'),
                      ('bios', '主機 BIOS'),
                    ].map((item) {
                      return ChoiceChip(
                        label: Text(item.$2),
                        selected: _transferType == item.$1,
                        onSelected: (_) => setState(() => _transferType = item.$1),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: _isBusy ? null : _pushFolderToPeer,
                        icon: const Icon(Icons.drive_folder_upload_rounded, size: 18),
                        label: const Text('選擇整個資料夾傳送（含子資料夾）'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: _isBusy ? null : _pushFilesToPeer,
                        icon: const Icon(Icons.upload_file_rounded, size: 18),
                        label: const Text('選擇檔案傳送'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: _isBusy ? null : _browsePeerFiles,
                        icon: const Icon(Icons.download_for_offline_rounded, size: 18),
                        label: const Text('瀏覽並拉取對方資料夾／檔案'),
                      ),
                    ],
                  ),
                  if (_isBusy) ...[
                    const SizedBox(height: 12),
                    LinearProgressIndicator(
                      value: _progressTotal > 0 ? _progressDone / _progressTotal : null,
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _progressTotal > 0
                                ? '進度：$_progressDone / $_progressTotal · $_progressLabel'
                                : _progressLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () => setState(() => _cancelTransfer = true),
                          icon: const Icon(Icons.stop_circle_outlined, size: 16),
                          label: const Text('停止'),
                        ),
                      ],
                    ),
                  ],
                  if (_remoteFiles.isNotEmpty) ...[
                    const Divider(height: 20),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '對方裝置資料夾與檔案（共 ${_remoteFiles.length} 個）',
                            style: Theme.of(context).textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                          ),
                        ),
                        FilledButton.icon(
                          onPressed: _isBusy
                              ? null
                              : () => _pullBatchFiles(_remoteFiles, '全部檔案'),
                          icon: const Icon(Icons.downloading_rounded, size: 16),
                          label: Text('全部一鍵拉取 (${_remoteFiles.length})'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ...remoteFolders.map(
                      (folder) => Card(
                        color: Theme.of(context)
                            .colorScheme
                            .surfaceContainerHighest
                            .withValues(alpha: 0.45),
                        margin: const EdgeInsets.only(bottom: 6),
                        child: ListTile(
                          dense: true,
                          leading: const Icon(Icons.folder_rounded, color: Colors.amber),
                          title: Text(
                            folder.displayName,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text('${folder.fileCount} 個檔案 · ${folder.sizeLabel}'),
                          trailing: FilledButton.tonalIcon(
                            onPressed: _isBusy
                                ? null
                                : () => _pullBatchFiles(
                                      folder.files,
                                      '資料夾 ${folder.displayName}',
                                    ),
                            icon: const Icon(Icons.folder_copy_rounded, size: 16),
                            label: const Text('拉取整個資料夾'),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '個別檔案清單（顯示前 50 筆）',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    ..._remoteFiles.take(50).map(
                          (rf) => ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.insert_drive_file_outlined, size: 18),
                            title: Text(rf.relativePath, overflow: TextOverflow.ellipsis),
                            subtitle: Text(rf.sizeLabel),
                            trailing: IconButton(
                              tooltip: '下載至本機',
                              icon: const Icon(Icons.download_rounded, color: Colors.greenAccent),
                              onPressed: _isBusy ? null : () => _pullSingleFile(rf),
                            ),
                          ),
                        ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),

          // Section 3: Bluetooth Guide Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.bluetooth_rounded, color: Colors.blueAccent),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '三、沒有 Wi-Fi 時：使用藍牙傳檔（適合小型 ROM／存檔）',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '1. 先在 Windows 11「設定 → 藍牙與裝置」與手機配對完成。\n'
                    '2. 電腦傳給手機：在 Win11 右下角藍牙圖示按右鍵 →「傳送檔案」→ 選手機與 ROM 檔，手機接收後存在 Download/Bluetooth，再到本 App「掃描資料夾」即可自動匯入。\n'
                    '3. 手機傳給電腦：在 Win11 藍牙圖示選「接收檔案」，再用手機檔案管理員把存檔或 ROM 透過藍牙分享給電腦。\n'
                    '（註：藍牙傳輸速率約 1–2 MB/s，大於 20 MB 的 NDS / PS1 遊戲強烈建議改用上方 Wi-Fi 互傳，速度快 20–40 倍。）',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(height: 1.5),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),

          Text('傳檔紀錄', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          if (lan.logs.isEmpty)
            const Card(child: Padding(padding: EdgeInsets.all(16), child: Text('尚無傳輸紀錄')))
          else
            ...lan.logs.map((line) => Card(
                  child: ListTile(
                    dense: true,
                    leading: const Icon(Icons.swap_horiz_rounded),
                    title: Text(line),
                  ),
                )),
        ],
      ),
    );
  }
}

/// Manages physical ROM files stored inside the App's default internal storage folder
/// (e.g. `/data/user/0/com.handheld.handheld_emulator/files/roms`), supporting both
/// selective (partial) checkbox deletion and one-tap clear-all deletion.
class InternalRomFilesManagerScreen extends StatefulWidget {
  const InternalRomFilesManagerScreen({super.key, required this.controller});
  final AppController controller;

  @override
  State<InternalRomFilesManagerScreen> createState() =>
      _InternalRomFilesManagerScreenState();
}

class _InternalRomFilesManagerScreenState extends State<InternalRomFilesManagerScreen> {
  List<({File file, String relativePath, int sizeBytes})> _files = [];
  final Set<String> _selectedPaths = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    final list = await widget.controller.listInternalDefaultRomFiles();
    if (!mounted) return;
    setState(() {
      _files = list;
      _selectedPaths.removeWhere((p) => !list.any((e) => e.file.path == p));
      _loading = false;
    });
  }

  Future<void> _deleteSelected() async {
    if (_selectedPaths.isEmpty) return;
    final targets = _files.where((e) => _selectedPaths.contains(e.file.path)).toList();
    final totalBytes = targets.fold<int>(0, (s, e) => s + e.sizeBytes);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('刪除已勾選的內建 ROM 檔案'),
        content: Text(
          '確定要永久刪除已勾選的 ${targets.length} 個檔案（約 ${formatTransferBytes(totalBytes)}）嗎？\n'
          '對應的「我的遊戲」清單項目也會一併移除（存檔不受影響）。',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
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
    if (ok != true) return;
    final res = await widget.controller
        .deleteInternalDefaultRomFiles(targets.map((e) => e.file).toList());
    _selectedPaths.clear();
    await _reload();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已刪除 ${res.deletedFiles} 個檔案，釋放 ${formatTransferBytes(res.freedBytes)}',
        ),
      ),
    );
  }

  Future<void> _deleteAll() async {
    if (_files.isEmpty) return;
    final totalBytes = _files.fold<int>(0, (s, e) => s + e.sizeBytes);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空全部內建預設 ROM 檔案'),
        content: Text(
          '確定要永久刪除內建預設資料夾內的全部 ${_files.length} 個檔案（共 ${formatTransferBytes(totalBytes)}）嗎？\n'
          '此動作無法復原（外部自訂資料夾與存檔不受影響）。',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('確認全部刪除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final res = await widget.controller.clearAllInternalDefaultRomFiles();
    _selectedPaths.clear();
    await _reload();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已清空內建 ROM 資料夾：刪除 ${res.deletedFiles} 個檔案，釋放 ${formatTransferBytes(res.freedBytes)}',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final totalBytes = _files.fold<int>(0, (s, e) => s + e.sizeBytes);
    final allSelected = _files.isNotEmpty && _selectedPaths.length == _files.length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('內建預設 ROM 空間檔案管理'),
        actions: [
          IconButton(
            tooltip: '重新整理',
            onPressed: _reload,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'App 內建預設 ROM 存放路徑',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                        ),
                        const SizedBox(height: 4),
                        SelectableText(
                          widget.controller.defaultRomsDir.path,
                          style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '共 ${_files.length} 個檔案 · 合計佔用 ${formatTransferBytes(totalBytes)}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: _files.isEmpty
                                  ? null
                                  : () {
                                      setState(() {
                                        if (allSelected) {
                                          _selectedPaths.clear();
                                        } else {
                                          _selectedPaths
                                            ..clear()
                                            ..addAll(_files.map((e) => e.file.path));
                                        }
                                      });
                                    },
                              icon: Icon(
                                allSelected
                                    ? Icons.deselect_rounded
                                    : Icons.select_all_rounded,
                                size: 18,
                              ),
                              label: Text(allSelected ? '取消全選' : '全選'),
                            ),
                            FilledButton.tonalIcon(
                              onPressed: _selectedPaths.isEmpty ? null : _deleteSelected,
                              icon: const Icon(Icons.delete_outline_rounded, size: 18),
                              label: Text('刪除已勾選 (${_selectedPaths.length})'),
                            ),
                            FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: Theme.of(context).colorScheme.error,
                                foregroundColor: Theme.of(context).colorScheme.onError,
                              ),
                              onPressed: _files.isEmpty ? null : _deleteAll,
                              icon: const Icon(Icons.delete_forever_rounded, size: 18),
                              label: const Text('全部刪除'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                if (_files.isEmpty)
                  const Card(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: Text('內建預設 ROM 資料夾目前沒有任何檔案。')),
                    ),
                  )
                else
                  ..._files.map((item) {
                    final checked = _selectedPaths.contains(item.file.path);
                    return Card(
                      child: CheckboxListTile(
                        value: checked,
                        onChanged: (v) {
                          setState(() {
                            if (v == true) {
                              _selectedPaths.add(item.file.path);
                            } else {
                              _selectedPaths.remove(item.file.path);
                            }
                          });
                        },
                        title: Text(
                          item.relativePath,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13.5),
                        ),
                        subtitle: Text(formatTransferBytes(item.sizeBytes)),
                      ),
                    );
                  }),
              ],
            ),
    );
  }
}

class CoreBiosManagerScreen extends StatefulWidget {
  const CoreBiosManagerScreen({
    super.key,
    required this.controller,
    this.highlightConsoleId,
  });

  final AppController controller;
  final String? highlightConsoleId;

  @override
  State<CoreBiosManagerScreen> createState() => _CoreBiosManagerScreenState();
}

class _CoreBiosManagerScreenState extends State<CoreBiosManagerScreen> {
  final Map<String, double> _downloadProgress = {};
  final Map<String, String> _downloadStatus = {};
  String _category = 'all';
  String _search = '';

  // Manual Download All batch state (Requirement #1)
  bool _isDownloadingAll = false;
  bool _cancelBatchRequested = false;
  bool _skipHugeMame = false;
  int _batchDone = 0;
  int _batchTotal = 0;
  String _batchCurrentLabel = '';

  @override
  void initState() {
    super.initState();
    widget.controller.refreshInstalledPcRuntimes();
  }

  Future<void> _downloadCore(CoreSpec core) async {
    if (_downloadProgress.containsKey(core.id)) return;
    setState(() {
      _downloadProgress[core.id] = 0.02;
      _downloadStatus[core.id] = '準備下載...';
    });

    final res = await widget.controller.downloadOfficialCoreSpec(
      core,
      onProgress: (p, status) {
        if (!mounted) return;
        setState(() {
          _downloadProgress[core.id] = p;
          _downloadStatus[core.id] = status;
        });
      },
    );

    if (!mounted) return;
    setState(() {
      _downloadProgress.remove(core.id);
      _downloadStatus.remove(core.id);
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(res.message)),
    );
  }

  Future<void> _downloadAllMissingCores() async {
    if (_isDownloadingAll || kGooglePlayBuild) return;
    final allCores = ConsoleCatalog.allUniqueDownloadableCores.where((c) {
      if (c.excludeFromDownloadAll) return false;
      if (widget.controller.isCoreInstalled(c.id)) return false;
      if (_skipHugeMame && c.id == 'mame_libretro') return false;
      return true;
    }).toList();

    if (allCores.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('全部標準合規核心均已下載完成！')),
        );
      }
      return;
    }

    setState(() {
      _isDownloadingAll = true;
      _cancelBatchRequested = false;
      _batchDone = 0;
      _batchTotal = allCores.length;
      _batchCurrentLabel = '準備開始批次下載...';
    });

    var okCount = 0;
    var failCount = 0;

    for (final core in allCores) {
      if (_cancelBatchRequested || !mounted) break;
      setState(() {
        _batchCurrentLabel = '${core.displayName} (${core.sizeHint})';
        _downloadProgress[core.id] = 0.02;
        _downloadStatus[core.id] = '下載中...';
      });
      final res = await widget.controller.downloadOfficialCoreSpec(
        core,
        onProgress: (p, status) {
          if (!mounted) return;
          setState(() {
            _downloadProgress[core.id] = p;
            _downloadStatus[core.id] = status;
          });
        },
      );
      if (res.ok) {
        okCount++;
      } else {
        failCount++;
      }
      if (!mounted) break;
      setState(() {
        _downloadProgress.remove(core.id);
        _downloadStatus.remove(core.id);
        _batchDone++;
      });
    }

    if (!mounted) return;
    final wasCanceled = _cancelBatchRequested;
    setState(() {
      _isDownloadingAll = false;
      _cancelBatchRequested = false;
      _batchCurrentLabel = '';
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          wasCanceled
              ? '已停止一鍵下載（已完成 $okCount 個核心）'
              : '一鍵下載完成：成功 $okCount 個${failCount > 0 ? "，失敗 $failCount 個" : ""}',
        ),
      ),
    );
  }

  Future<void> _pickCore(CoreSpec core) async {
    final files = await FilePicker.pickFiles(
      dialogTitle: core.isApkInstallerCore
          ? '選擇 ${core.displayName} (.apk)'
          : '選擇 ${core.displayName} (.so / .dll)',
    );
    if (files.isNotEmpty && files.first.path != null) {
      final file = File(files.first.path!);
      await widget.controller.importCoreFileForId(core.id, file);
      if (core.isApkInstallerCore && Platform.isAndroid) {
        final stored = widget.controller.getDownloadedCoreFile(core.id) ?? file;
        await widget.controller.pcTranslationService.installDownloadedApk(
          stored,
          expectedPackage: core.androidPackageName,
        );
        await widget.controller.refreshInstalledPcRuntimes();
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已匯入 ${core.displayName}')),
        );
      }
    }
  }

  Future<void> _confirmRemoveAllCores() async {
    final c = widget.controller;
    final hasBundled = c.bundledCoresById.isNotEmpty;
    var alsoDisableBundled = hasBundled;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          icon: Icon(
            Icons.delete_sweep_rounded,
            size: 32,
            color: Theme.of(context).colorScheme.error,
          ),
          title: const Text('一鍵移除全部合規核心'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '確定要移除全部已下載／本機匯入的合規核心檔案（.so / .dll）嗎？\n'
                '（不會影響您的遊戲 ROM 與遊戲存檔，日後隨時可再重新下載。）',
              ),
              if (hasBundled) ...[
                const SizedBox(height: 10),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: alsoDisableBundled,
                  onChanged: (v) => setDlgState(() => alsoDisableBundled = v ?? false),
                  title: Text('同時停用 ${c.bundledCoresById.length} 個 APK 內建核心（之後可一鍵恢復）'),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(c.strings.t('cancel')),
            ),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.delete_forever_rounded, size: 18),
              label: const Text('確認全部移除'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;

    final res = await c.removeAllCompliantCores(alsoDisableBundled: alsoDisableBundled);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(res.message), duration: const Duration(seconds: 4)),
      );
    }
  }

  Future<void> _pickBios() async {
    final files = await FilePicker.pickFiles(dialogTitle: '選擇主機 BIOS 檔案');
    if (files.isNotEmpty) {
      for (final f in files) {
        if (f.path != null) {
          await widget.controller.importBiosFile(File(f.path!));
        }
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已匯入 ${files.length} 個 BIOS 檔案')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.controller.strings;
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final biosFiles = widget.controller.biosDir.existsSync()
            ? widget.controller.biosDir.listSync().whereType<File>().toList()
            : <File>[];

        final allDownloadable = ConsoleCatalog.allUniqueDownloadableCores;
        final totalUnique = allDownloadable.length;
        final installedCount = allDownloadable
            .where((c) => widget.controller.isCoreInstalled(c.id))
            .length;
        final batchRemainingCount = allDownloadable
            .where((c) => !c.excludeFromDownloadAll && !widget.controller.isCoreInstalled(c.id))
            .length;

        final consoles = ConsoleCatalog.all.where((c) {
          if (c.isPhase2) return false;
          if (kGooglePlayBuild && !Platform.isWindows && c.isPcTranslationLayer) {
            return false;
          }
          if (_category != 'all' && c.category != _category) return false;
          if (_search.isNotEmpty) {
            final q = _search.toLowerCase();
            final hitSys = c.shortName.toLowerCase().contains(q) ||
                c.displayName.toLowerCase().contains(q);
            final hitCore = c.availableCores.any(
              (core) =>
                  core.id.toLowerCase().contains(q) ||
                  core.displayName.toLowerCase().contains(q),
            );
            if (!hitSys && !hitCore) return false;
          }
          return true;
        }).toList();

        if (widget.highlightConsoleId != null) {
          consoles.sort((a, b) {
            if (a.id == widget.highlightConsoleId) return -1;
            if (b.id == widget.highlightConsoleId) return 1;
            return 0;
          });
        }

        return Scaffold(
          appBar: AppBar(
            title: Text(s.t('core_manager')),
            actions: [
              if (!kGooglePlayBuild)
                IconButton(
                  tooltip: '重新偵測已安裝核心',
                  onPressed: () => widget.controller.refreshInstalledPcRuntimes(),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              TextButton.icon(
                onPressed: _pickBios,
                icon: const Icon(Icons.memory_rounded),
                label: Text(s.t('import_bios')),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // TOP CARD: Manual One-Tap Download All Cores OR Google Play Bundled Summary
              Card(
                color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.35),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        kGooglePlayBuild
                            ? 'Google Play 合規上架版 · 內建開源核心（已就緒 $installedCount 個）'
                            : '非商業個人免費版 · 實測通過核心（共 $totalUnique 個 · 已就緒 $installedCount 個）',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        kGooglePlayBuild
                            ? '• 本版本完全符合 Google Play 規範：已直接內嵌 16 KB 頁面大小對齊之開源 Libretro 核心，開箱即玩、不從外部下載執行檔。\n'
                              '• 原生 Libretro 宿主引擎：${widget.controller.ffiService.isNativeAvailable ? "已載入原生 C++ 引擎（含 OpenSL ES 立體聲音效）" : "測試／相容模式"} · 已匯入 BIOS：${biosFiles.length}'
                            : '• 永久免費、無廣告、無內購：收錄 RetroArch Android Buildbot 經 6 秒交叉實測可正常執行的免費核心（含 25 個已內建免下載核心），並明確標註每個核心的授權類型與 Non-commercial 註記。\n'
                              '• 原生 Libretro 宿主引擎：${widget.controller.ffiService.isNativeAvailable ? "已載入原生 C++ 引擎（含 OpenSL ES 立體聲音效）" : "測試／相容模式"} · 已匯入 BIOS：${biosFiles.length}',
                        style: const TextStyle(height: 1.5, fontSize: 13),
                      ),
                      if (!kGooglePlayBuild) ...[
                        const SizedBox(height: 10),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: const Text('略過超大型 MAME 最新版（約 106 MB，節省空間與流量）'),
                          value: _skipHugeMame,
                          onChanged: _isDownloadingAll
                              ? null
                              : (v) => setState(() => _skipHugeMame = v),
                        ),
                        if (_isDownloadingAll) ...[
                          const SizedBox(height: 6),
                          LinearProgressIndicator(
                            value: _batchTotal > 0 ? _batchDone / _batchTotal : null,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '進度：$_batchDone / $_batchTotal · 正在下載：$_batchCurrentLabel',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              onPressed: () => setState(() => _cancelBatchRequested = true),
                              icon: const Icon(Icons.stop_circle_outlined),
                              label: const Text('停止一鍵下載'),
                            ),
                          ),
                        ] else ...[
                          const SizedBox(height: 6),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              onPressed:
                                  batchRemainingCount > 0 ? _downloadAllMissingCores : null,
                              icon: const Icon(Icons.download_for_offline_rounded),
                              label: Text(
                                batchRemainingCount > 0
                                    ? '手動全部一鍵下載（尚餘 $batchRemainingCount 個標準核心＋DXVK）'
                                    : '全部標準合規核心皆已就緒',
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Theme.of(context).colorScheme.error,
                                ),
                                onPressed: (installedCount > 0 ||
                                        widget.controller.installedCoresById.isNotEmpty)
                                    ? _confirmRemoveAllCores
                                    : null,
                                icon: const Icon(Icons.delete_sweep_rounded, size: 18),
                                label: const Text('一鍵移除全部合規核心'),
                              ),
                              if (widget.controller.disabledBundledCoreIds.isNotEmpty)
                                FilledButton.tonalIcon(
                                  onPressed: () async {
                                    await widget.controller.restoreBundledCores();
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        const SnackBar(content: Text('已恢復全部 APK 內建核心')),
                                      );
                                    }
                                  },
                                  icon: const Icon(Icons.restore_rounded, size: 18),
                                  label: Text(
                                    '恢復 APK 內建核心 (${widget.controller.disabledBundledCoreIds.length})',
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search_rounded),
                  hintText: kGooglePlayBuild
                      ? '搜尋內建主機或核心名稱（例如 GBA、SNES、PS1、NDS、DOS）...'
                      : '搜尋主機或核心名稱（例如 Wine、NDS、TIC-80、GBA、PS1、N64）...',
                ),
                onChanged: (v) => setState(() => _search = v),
              ),
              const SizedBox(height: 10),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    ('all', '全部'),
                    if (!kGooglePlayBuild || Platform.isWindows) ('pc_layer', 'PC 轉譯層'),
                    ('free_open', '免費無版權開源'),
                    ('handheld', '掌機'),
                    ('home', '家用機'),
                    ('arcade', '街機'),
                    ('computer', '懷舊電腦'),
                  ].map((item) {
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(item.$2),
                        selected: _category == item.$1,
                        onSelected: (_) => setState(() => _category = item.$1),
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 12),
              ...consoles.map((sys) {
                final isHighlighted = sys.id == widget.highlightConsoleId;
                return Card(
                  shape: isHighlighted
                      ? RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                          side: BorderSide(color: sys.accentColor, width: 2),
                        )
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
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
                                    '${sys.shortName} · ${sys.displayName}',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 15,
                                    ),
                                  ),
                                  Text(
                                    '支援副檔名：${sys.extensions.join(", ")}${sys.requiresBios ? " · 需自備 BIOS" : ""}',
                                    style: Theme.of(context).textTheme.bodySmall,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const Divider(height: 18),
                        ...CoreDownloadService.allowedCoresFor(sys).map((core) {
                          final isBundled = widget.controller.isBundledCore(core.id);
                          final isInstalled = widget.controller.isCoreInstalled(core.id);
                          final downloadedFile =
                              widget.controller.getDownloadedCoreFile(core.id);
                          final pendingApkInstall =
                              core.isApkInstallerCore && !isInstalled && downloadedFile != null;
                          final progress = _downloadProgress[core.id];
                          final statusMsg = _downloadStatus[core.id];

                          final (badgeLabel, badgeColor) = isBundled
                              ? ('內建核心就緒', Colors.green)
                              : isInstalled
                                  ? (s.t('core_ready'), Colors.green)
                                  : pendingApkInstall
                                      ? ('已下載（待安裝）', const Color(0xFF0EA5E9))
                                      : (s.t('status_missing_core'), Colors.orange);

                          return Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            core.displayName,
                                            style: const TextStyle(fontWeight: FontWeight.w600),
                                          ),
                                          const SizedBox(height: 3),
                                          Wrap(
                                            spacing: 6,
                                            runSpacing: 4,
                                            crossAxisAlignment: WrapCrossAlignment.center,
                                            children: [
                                              Text(
                                                '${core.id} · ${core.sizeHint}',
                                                style: Theme.of(context).textTheme.bodySmall,
                                              ),
                                              Container(
                                                padding: const EdgeInsets.symmetric(
                                                    horizontal: 6, vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: Colors.blueGrey.withValues(alpha: 0.18),
                                                  borderRadius: BorderRadius.circular(6),
                                                ),
                                                child: Text(
                                                  '授權：${core.license}',
                                                  style: const TextStyle(
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ),
                                              if (core.isNonCommercial)
                                                Container(
                                                  padding: const EdgeInsets.symmetric(
                                                      horizontal: 6, vertical: 2),
                                                  decoration: BoxDecoration(
                                                    color: Colors.deepOrange.withValues(alpha: 0.18),
                                                    borderRadius: BorderRadius.circular(6),
                                                    border: Border.all(
                                                      color: Colors.deepOrange.withValues(alpha: 0.5),
                                                    ),
                                                  ),
                                                  child: const Text(
                                                    'Non-commercial 非商業限定',
                                                    style: TextStyle(
                                                      fontSize: 10.5,
                                                      fontWeight: FontWeight.bold,
                                                      color: Colors.deepOrangeAccent,
                                                    ),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: badgeColor.withValues(alpha: 0.16),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        badgeLabel,
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                          color: badgeColor,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                if (progress != null) ...[
                                  const SizedBox(height: 6),
                                  LinearProgressIndicator(value: progress),
                                  const SizedBox(height: 3),
                                  Text(
                                    statusMsg ?? '',
                                    style: Theme.of(context).textTheme.bodySmall,
                                  ),
                                ],
                                if (!kGooglePlayBuild || !isBundled) ...[
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    children: [
                                      if (!kGooglePlayBuild &&
                                          core.supportsOnlineDownload &&
                                          !isBundled)
                                        FilledButton.icon(
                                          onPressed: progress != null
                                              ? null
                                              : () => _downloadCore(core),
                                          icon: const Icon(Icons.download_rounded, size: 16),
                                          label: Text(
                                            core.isApkInstallerCore
                                                ? (isInstalled || downloadedFile != null
                                                    ? '重新下載核心'
                                                    : '下載並安裝核心')
                                                : (isInstalled ? '重新下載' : s.t('download_core')),
                                          ),
                                        ),
                                      if (!kGooglePlayBuild && pendingApkInstall && Platform.isAndroid)
                                        FilledButton.tonalIcon(
                                          onPressed: () async {
                                            await widget.controller.pcTranslationService
                                                .installDownloadedApk(
                                              downloadedFile,
                                              expectedPackage: core.androidPackageName,
                                            );
                                            await widget.controller.refreshInstalledPcRuntimes();
                                          },
                                          icon: const Icon(Icons.install_mobile_rounded, size: 16),
                                          label: const Text('開啟系統安裝器'),
                                        ),
                                      if (!kGooglePlayBuild)
                                        FilledButton.tonalIcon(
                                          onPressed:
                                              progress != null ? null : () => _pickCore(core),
                                          icon: const Icon(Icons.folder_open_rounded, size: 16),
                                          label: Text(
                                            core.isApkInstallerCore
                                                ? '本機匯入 APK'
                                                : s.t('import_core'),
                                          ),
                                        ),
                                      if (downloadedFile != null && !isBundled)
                                        OutlinedButton.icon(
                                          onPressed: () =>
                                              widget.controller.removeCoreById(core.id),
                                          icon: const Icon(Icons.delete_outline_rounded, size: 16),
                                          label: Text(
                                            core.isApkInstallerCore
                                                ? '刪除暫存檔'
                                                : s.t('remove_core'),
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          );
                        }),
                      ],
                    ),
                  ),
                );
              }),
              const SizedBox(height: 12),
              Card(
                child: ExpansionTile(
                  leading: const Icon(Icons.block_rounded, color: Colors.redAccent),
                  title: Text(
                    '已實測排除並限制下載的不可用核心（${CoreDownloadService.blockedCoreReasons.length} 個）',
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text('以下核心於 6 秒交叉測試中閃退、白畫面、黑畫面或僅支援 OpenGL 硬體渲染，已移除並禁止下載'),
                  children: CoreDownloadService.blockedCoreReasons.entries
                      .map(
                        (e) => ListTile(
                          dense: true,
                          title: Text(
                            e.key,
                            style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
                          ),
                          subtitle: Text(e.value, style: const TextStyle(fontSize: 12)),
                        ),
                      )
                      .toList(),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
