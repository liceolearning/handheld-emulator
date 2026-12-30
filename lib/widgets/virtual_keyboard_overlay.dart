import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../services/libretro_ffi_service.dart';

/// Compact, responsive on-screen Virtual Keyboard + Virtual Mouse Touchpad
/// designed for DOSBox-Pure, DOSBox-SVN, DOSBox-core, ScummVM, and retro computer cores.
///
/// Features sticky-toggleable SHIFT / CTRL / ALT modifiers, pressed visual highlights,
/// and proper scancode forwarding backed by the native C++ multi-frame key-hold queue.
class VirtualKeyboardOverlay extends StatefulWidget {
  const VirtualKeyboardOverlay({
    super.key,
    required this.onKeyEvent,
    required this.onMouseMove,
    required this.onMouseButton,
    required this.onHide,
  });

  final void Function(bool down, int retroKeyCode, int charCode) onKeyEvent;
  final void Function(int dx, int dy) onMouseMove;
  final void Function({int left, int right, int middle}) onMouseButton;
  final VoidCallback onHide;

  @override
  State<VirtualKeyboardOverlay> createState() => _VirtualKeyboardOverlayState();
}

class _VirtualKeyboardOverlayState extends State<VirtualKeyboardOverlay> {
  final Set<int> _pressedKeys = <int>{};
  bool _shiftLocked = false;
  bool _ctrlLocked = false;
  bool _altLocked = false;

  static const List<List<(String, int, int)>> _rows = [
    [
      ('ESC', RetroKey.escape, 27),
      ('F1', RetroKey.f1, 0),
      ('F2', RetroKey.f2, 0),
      ('F3', RetroKey.f3, 0),
      ('F4', RetroKey.f4, 0),
      ('F5', RetroKey.f5, 0),
      ('F6', RetroKey.f6, 0),
      ('F7', RetroKey.f7, 0),
      ('F8', RetroKey.f8, 0),
      ('F10', RetroKey.f10, 0),
      ('DEL', RetroKey.delete, 127),
    ],
    [
      ('1', 49, 49),
      ('2', 50, 50),
      ('3', 51, 51),
      ('4', 52, 52),
      ('5', 53, 53),
      ('6', 54, 54),
      ('7', 55, 55),
      ('8', 56, 56),
      ('9', 57, 57),
      ('0', 48, 48),
      ('⌫', RetroKey.backspace, 8),
    ],
    [
      ('TAB', RetroKey.tab, 9),
      ('Q', 113, 113),
      ('W', 119, 119),
      ('E', 101, 101),
      ('R', 114, 114),
      ('T', 116, 116),
      ('Y', 121, 121),
      ('U', 117, 117),
      ('I', 105, 105),
      ('O', 111, 111),
      ('P', 112, 112),
    ],
    [
      ('CTRL', RetroKey.lctrl, 0),
      ('A', 97, 97),
      ('S', 115, 115),
      ('D', 100, 100),
      ('F', 102, 102),
      ('G', 103, 103),
      ('H', 104, 104),
      ('J', 106, 106),
      ('K', 107, 107),
      ('L', 108, 108),
      ('↵', RetroKey.enter, 13),
    ],
    [
      ('SHFT', RetroKey.lshift, 0),
      ('Z', 122, 122),
      ('X', 120, 120),
      ('C', 99, 99),
      ('V', 118, 118),
      ('B', 98, 98),
      ('N', 110, 110),
      ('M', 109, 109),
      ('ALT', RetroKey.lalt, 0),
      ('SPACE', RetroKey.space, 32),
      ('↑', RetroKey.up, 0),
    ],
    [
      ('-', RetroKey.minus, 45),
      ('=', RetroKey.equals, 61),
      ('/', 47, 47),
      ('.', 46, 46),
      (':', 58, 58),
      ('\\', 92, 92),
      ('←', RetroKey.left, 0),
      ('↓', RetroKey.down, 0),
      ('→', RetroKey.right, 0),
    ],
  ];

  bool _isModifierKey(int code) =>
      code == RetroKey.lshift || code == RetroKey.lctrl || code == RetroKey.lalt;

  bool _isModifierActive(int code) {
    if (code == RetroKey.lshift) return _shiftLocked;
    if (code == RetroKey.lctrl) return _ctrlLocked;
    if (code == RetroKey.lalt) return _altLocked;
    return false;
  }

  void _toggleModifier(int code) {
    HapticFeedback.selectionClick();
    setState(() {
      if (code == RetroKey.lshift) {
        _shiftLocked = !_shiftLocked;
        widget.onKeyEvent(_shiftLocked, RetroKey.lshift, 0);
      } else if (code == RetroKey.lctrl) {
        _ctrlLocked = !_ctrlLocked;
        widget.onKeyEvent(_ctrlLocked, RetroKey.lctrl, 0);
      } else if (code == RetroKey.lalt) {
        _altLocked = !_altLocked;
        widget.onKeyEvent(_altLocked, RetroKey.lalt, 0);
      }
    });
  }

  void _handleKeyDown(int keyCode, int charCode) {
    if (_isModifierKey(keyCode)) {
      _toggleModifier(keyCode);
      return;
    }
    HapticFeedback.selectionClick();
    setState(() => _pressedKeys.add(keyCode));
    var effectiveChar = charCode;
    if (_shiftLocked && charCode >= 97 && charCode <= 122) {
      effectiveChar = charCode - 32; // Uppercase ASCII when SHIFT locked
    }
    widget.onKeyEvent(true, keyCode, effectiveChar);
  }

  void _handleKeyUp(int keyCode, int charCode) {
    if (_isModifierKey(keyCode)) return;
    setState(() => _pressedKeys.remove(keyCode));
    widget.onKeyEvent(false, keyCode, 0);
  }

  @override
  void dispose() {
    if (_shiftLocked) widget.onKeyEvent(false, RetroKey.lshift, 0);
    if (_ctrlLocked) widget.onKeyEvent(false, RetroKey.lctrl, 0);
    if (_altLocked) widget.onKeyEvent(false, RetroKey.lalt, 0);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xE812161F),
        border: Border(top: BorderSide(color: Colors.white.withValues(alpha: 0.14))),
      ),
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Top bar: Virtual Mouse Touchpad + Left/Right Click + Hide button
          Row(
            children: [
              _mouseBtn('左鍵', (down) => widget.onMouseButton(left: down ? 1 : 0)),
              const SizedBox(width: 6),
              Expanded(
                child: GestureDetector(
                  onPanUpdate: (d) => widget.onMouseMove(
                    (d.delta.dx * 1.8).round(),
                    (d.delta.dy * 1.8).round(),
                  ),
                  child: Container(
                    height: 30,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: const Text(
                      'DOS 虛擬滑鼠觸控區（拖曳移動游標）',
                      style: TextStyle(color: Colors.white70, fontSize: 11),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _mouseBtn('右鍵', (down) => widget.onMouseButton(right: down ? 1 : 0)),
              const SizedBox(width: 6),
              InkWell(
                onTap: widget.onHide,
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.redAccent.withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    '隱藏鍵盤',
                    style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // Compact QWERTY + DOS function keys
          ..._rows.map(
            (row) => Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: row.map((k) {
                  final flex = k.$1 == 'SPACE' ? 2 : 1;
                  final isModActive = _isModifierActive(k.$2);
                  final isPressed = _pressedKeys.contains(k.$2) || isModActive;
                  return Expanded(
                    flex: flex,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 1.5),
                      child: Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: (_) => _handleKeyDown(k.$2, k.$3),
                        onPointerUp: (_) => _handleKeyUp(k.$2, k.$3),
                        onPointerCancel: (_) => _handleKeyUp(k.$2, k.$3),
                        child: Container(
                          height: 30,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: isModActive
                                ? const Color(0xFFEA580C)
                                : isPressed
                                    ? const Color(0xFF3B82F6)
                                    : const Color(0xFF232B3A),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: isPressed ? Colors.white70 : Colors.white12,
                            ),
                          ),
                          child: Text(
                            k.$1,
                            maxLines: 1,
                            overflow: TextOverflow.clip,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _mouseBtn(String label, void Function(bool down) onToggle) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => onToggle(true),
      onPointerUp: (_) => onToggle(false),
      onPointerCancel: (_) => onToggle(false),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFF283347),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.cyanAccent.withValues(alpha: 0.4)),
        ),
        child: Text(
          label,
          style: const TextStyle(color: Colors.cyanAccent, fontSize: 11, fontWeight: FontWeight.bold),
        ),
      ),
    );
  }
}
