import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../blp/keymap.dart';
import '../blp/mouse_lock.dart';
import '../native/win_cursor.dart';
import '../native/viewer_pipeline.dart';
import '../strings.dart';

/// Game mode: keyboard keys press spots on the phone. Edit: click a spot then
/// press a key; drag to move; × deletes. Three saved profiles.
class GameOverlay extends StatefulWidget {
  const GameOverlay({super.key, required this.viewer, required this.content});
  final ViewerPipeline viewer;
  final (int, int) content;
  @override
  State<GameOverlay> createState() => _GameOverlayState();
}

class _GameOverlayState extends State<GameOverlay> with WidgetsBindingObserver {
  KeyMap _map = KeyMap();
  late final _mapper = KeyMapper(() => _map, () => widget.content.$1 / widget.content.$2)
    ..later = (events) {
      if (mounted) widget.viewer.inject(events);
    };
  List<String> _names = ['', '', ''];
  bool _naming = false; // the keyboard belongs to the text field
  bool _edit = false;
  int _slot = 1;
  Offset? _pending;
  MouseLock? _lock; // non-null while aiming with the mouse

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    _release();
    HardwareKeyboard.instance.removeHandler(_onKey);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // A window that loses focus never sees the key-up: lift everything.
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s != AppLifecycleState.resumed) {
      _release();
      if (mounted) setState(() {});
    }
  }

  void _release() {
    _lock?.stop();
    _lock = null;
    widget.viewer.inject(_mapper.releaseAll());
  }

  void _toggleAim() {
    if (_lock != null) {
      _lock!.stop();
      _lock = null;
      widget.viewer.inject(_mapper.releaseAim());
    } else if (Platform.isWindows && _map.aimX != null) {
      _lock = MouseLock(readCursor, writeCursor, (dx, dy) => widget.viewer.inject(_mapper.look(dx / 1000, dy / 1000)))..start();
    }
    setState(() {});
  }

  Future<void> _rename() async {
    final text = TextEditingController(text: _names[_slot - 1]);
    final slot = _slot;
    _naming = true;
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('game_name')),
        content: TextField(controller: text, autofocus: true, maxLength: 16, onSubmitted: (v) => Navigator.pop(c, v)),
        actions: [TextButton(onPressed: () => Navigator.pop(c, text.text), child: Text(tr('done')))],
      ),
    );
    _naming = false;
    if (name == null || !mounted) return;
    setState(() => _names[slot - 1] = name.trim());
    (await SharedPreferences.getInstance()).setString('keyname$slot', name.trim());
  }

  Future<void> _load() async {
    final slot = _slot;
    final prefs = await SharedPreferences.getInstance();
    _names = [for (var i = 1; i <= 3; i++) prefs.getString('keyname$i') ?? ''];
    final s = (await SharedPreferences.getInstance()).getString('keymap$slot');
    var m = KeyMap();
    try {
      if (s != null) m = KeyMap.fromJson(jsonDecode(s) as Map<String, dynamic>);
    } catch (_) {} // damaged profile: start empty
    if (mounted && slot == _slot) setState(() => _map = m);
  }

  Future<void> _save() async =>
      (await SharedPreferences.getInstance()).setString('keymap$_slot', jsonEncode(_map.toJson()));

  void _change(VoidCallback f) {
    setState(f);
    _save();
  }

  bool _onKey(KeyEvent e) {
    final code = e.physicalKey.usbHidUsage;
    if (_naming) return false;
    if (_edit) {
      final p = _pending;
      if (code == 0x00070029) {
        setState(() => _pending = null); // Esc cancels
      } else if (code == 0x0007003A || (_map.stickX != null && stickKeys.contains(code))) {
        // F1 and the joystick keys are taken
      } else if (e is KeyDownEvent && p != null && _map.binds.length < maxBinds) {
        _change(() {
          _map.binds.removeWhere((b) => b.code == code);
          final label = e.logicalKey.keyLabel.trim();
          _map.binds.add(Bind(code, label.isEmpty ? '␣' : label, p.dx, p.dy));
          _pending = null;
        });
      }
      return true;
    }
    // F1 starts / stops mouse aim, Esc stops it.
    if (code == 0x0007003A || (code == 0x00070029 && _lock != null)) {
      if (e is KeyDownEvent) _toggleAim();
      return true;
    }
    if (e is! KeyRepeatEvent) widget.viewer.inject(_mapper.key(code, e is KeyDownEvent));
    return _map.uses(code);
  }

  Widget _dot(Rect r, double x, double y, String label, double size, void Function(double, double) move, VoidCallback remove, [VoidCallback? tap]) {
    size *= _map.scale;
    final icon = {'🔥': Icons.local_fire_department_rounded, '🎯': Icons.gps_fixed_rounded, 'WASD': Icons.open_with_rounded}[label];
    final tint = label == '🔥' ? const Color(0xFFFF5A6A) : label == '🎯' ? const Color(0xFF00E09A) : Colors.white;
    final dot = Opacity(opacity: _edit ? 1 : _map.alpha, child: Stack(fit: StackFit.expand, children: [
      Container(
        alignment: Alignment.center,
        decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.black38, border: Border.all(color: tint, width: _edit ? 2.5 : 1.5)),
        child: icon != null
            ? Icon(icon, color: tint, size: size * 0.5)
            : Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
      ),
      if (_edit)
        Align(
          alignment: Alignment.topRight,
          child: GestureDetector(
            onTap: () => _change(remove),
            child: const CircleAvatar(radius: 10, backgroundColor: Color(0xFFFF5A6A), child: Icon(Icons.close_rounded, size: 14)),
          ),
        ),
    ]));
    return Positioned(
      left: r.left + x * r.width - size / 2,
      top: r.top + y * r.height - size / 2,
      width: size,
      height: size,
      child: !_edit
          ? IgnorePointer(child: dot)
          : GestureDetector(
              onTap: tap == null ? null : () => _change(tap),
              onPanUpdate: (d) => setState(() =>
                  move(d.delta.dx / r.width, d.delta.dy / r.height)),
              onPanEnd: (_) => _save(),
              child: dot),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        final (w, h) = widget.content;
        final s = min(c.maxWidth / w, c.maxHeight / h);
        final r = Rect.fromLTWH((c.maxWidth - w * s) / 2, (c.maxHeight - h * s) / 2, w * s, h * s);
        return Stack(children: [
          if (_edit)
            Positioned.fill(
                child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) {
                if (!r.contains(d.localPosition)) return;
                setState(() => _pending = Offset((d.localPosition.dx - r.left) / r.width, (d.localPosition.dy - r.top) / r.height));
              },
              child: const ColoredBox(color: Colors.black26),
            )),
          for (final b in _map.binds)
            _dot(r, b.x, b.y, '${b.label}${const ['', '↑', '↓', '←', '→'][b.swipe]}', 44, (x, y) {
              b.x = (b.x + x).clamp(0.0, 1.0);
              b.y = (b.y + y).clamp(0.0, 1.0);
            }, () => _map.binds.remove(b), () => b.swipe = (b.swipe + 1) % 5),
          if (_map.stickX != null)
            _dot(r, _map.stickX!, _map.stickY!, 'WASD', 90, (x, y) {
              _map.stickX = (_map.stickX! + x).clamp(0.0, 1.0);
              _map.stickY = (_map.stickY! + y).clamp(0.0, 1.0);
            }, () => _map.stickX = null),
          if (_map.aimX != null)
            _dot(r, _map.aimX!, _map.aimY!, '🎯', 56, (x, y) {
              _map.aimX = (_map.aimX! + x).clamp(0.0, 1.0);
              _map.aimY = (_map.aimY! + y).clamp(0.0, 1.0);
            }, () => _map.aimX = _map.aimY = _map.fireX = _map.fireY = null),
          if (_map.fireX != null)
            _dot(r, _map.fireX!, _map.fireY!, '🔥', 44, (x, y) {
              _map.fireX = (_map.fireX! + x).clamp(0.0, 1.0);
              _map.fireY = (_map.fireY! + y).clamp(0.0, 1.0);
            }, () => _map.fireX = _map.fireY = null),
          Positioned(
            left: 8,
            right: 8, // bounded width, so the buttons can wrap on a narrow screen
            bottom: 8,
            child: Wrap(spacing: 8, children: [
              FilledButton(
                  onPressed: () {
                    _release();
                    setState(() {
                      _edit = !_edit;
                      _pending = null;
                    });
                  },
                  child: Text(tr(_edit ? 'done' : 'edit_keys'))),
              if (_edit)
                FilledButton(
                    onPressed: () => _change(() {
                          _map.binds.removeWhere((b) => stickKeys.contains(b.code));
                          _map.stickX = 0.2;
                          _map.stickY = 0.7;
                        }),
                    child: Text(tr('joystick'))),
              if (_edit)
                FilledButton(
                    onPressed: () => _change(() {
                          _map.aimX = 0.7;
                          _map.aimY = 0.45;
                          _map.fireX = 0.88;
                          _map.fireY = 0.7;
                        }),
                    child: Text(tr('aim'))),
              if (_edit && _map.aimX != null)
                FilledButton(
                    onPressed: () => _change(() => _map.sens = _map.sens >= 2 ? 0.5 : _map.sens * 2),
                    child: Text('${tr('sens')} ×${_map.sens}')),
              if (!_edit && _map.aimX != null && Platform.isWindows) const Chip(label: Text('F1 🎯')),
              if (_edit)
                FilledButton.tonalIcon(
                    onPressed: () => setState(() => _pending = const Offset(0.5, 0.5)),
                    icon: const Icon(Icons.add_rounded),
                    label: Text(tr('add_key'))),
              if (_edit) ...[
                FilledButton.tonal(onPressed: _rename, child: Text(tr('game_name'))),
                FilledButton.tonal(
                    onPressed: () => _change(() => _map.scale = _map.scale >= 1.3 ? 0.75 : (_map.scale < 1 ? 1 : 1.3)),
                    child: Text('${tr('size')} ×${_map.scale}')),
                FilledButton.tonal(
                    onPressed: () => _change(() => _map.alpha = _map.alpha <= 0.35 ? 1 : (_map.alpha < 1 ? 0.35 : 0.65)),
                    child: Text('${tr('opacity')} ${(_map.alpha * 100).round()}%')),
                Chip(label: Text(tr('swipe_hint'))),
              ],
              for (var i = 1; i <= 3; i++)
                ChoiceChip(
                    label: Text(_names[i - 1].isEmpty ? 'P$i' : _names[i - 1]),
                    selected: _slot == i,
                    onSelected: (_) {
                      _release();
                      setState(() {
                        _slot = i;
                        _pending = null;
                      });
                      _load();
                    }),
              if (_pending != null) Chip(label: Text(tr('press_key'))),
            ]),
          ),
          if (_lock != null)
            Positioned.fill(
              child: MouseRegion(
                cursor: SystemMouseCursors.none,
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (e) {
                    if (e.buttons & kPrimaryButton != 0) widget.viewer.inject(_mapper.fire(true));
                  },
                  onPointerUp: (_) => widget.viewer.inject(_mapper.fire(false)),
                  onPointerCancel: (_) => widget.viewer.inject(_mapper.fire(false)),
                  child: Align(alignment: Alignment.topRight, child: Chip(label: Text(tr('esc_exit')))),
                ),
              ),
            ),
        ]);
      });
}
