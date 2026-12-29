import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Global controller detection for game controllers (PS4/PS5, Xbox, generic).
///
/// Flutter does not expose analog sticks or triggers — only buttons, and only
/// as synthetic key events (Android KEYCODE_BUTTON_* → [LogicalKeyboardKey]
/// `gameButton*`). Any button press from a controller marks it as connected
/// (sticky for the session), which switches the UI to show controller button
/// hints (e.g. "Pulsa (✕) para entrar" on focused cards).
class GamepadController extends ChangeNotifier {
  GamepadController._() {
    HardwareKeyboard.instance.addHandler(_handleKey);
  }

  static final GamepadController instance = GamepadController._();

  bool _connected = false;

  /// Desktop platforms always run the mouse/keyboard (desktop) interface:
  /// only mobile/TV builds switch to the D-pad TV interface when a controller
  /// is connected.
  final bool _desktopMode =
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  /// Whether a game controller has been seen this session.
  bool get connected => _connected;

  /// Whether the desktop (mouse/keyboard) interface is active. Always true on
  /// desktop platforms and false on Android/TV (where a connected
  /// controller drives the D-pad TV interface).
  bool get desktopMode => _desktopMode;

  bool _handleKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    if (GamepadKeyHelper.isGamepadKey(event.logicalKey)) {
      _connected = true;
      notifyListeners();
    }
    // Always let the event continue to the normal key handling: the same
    // controller buttons also drive Shortcuts/CallbackShortcuts.
    return false;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKey);
    super.dispose();
  }
}

/// Keys that only exist on game controllers (the `gameButton*` plane:
/// KEYCODE_BUTTON_A/B/X/Y, shoulders, triggers, start/select, thumbs...).
abstract final class GamepadKeyHelper {
  static const int _gameButtonFirst = 0x00200000301; // gameButton1
  static const int _gameButtonLast = 0x0020000031f; // gameButtonZ

  static bool isGamepadKey(LogicalKeyboardKey key) {
    final id = key.keyId;
    return id >= _gameButtonFirst && id <= _gameButtonLast;
  }
}

/// Inherited scope exposing the [GamepadController] to the widget tree.
/// Cards and the player overlay read [GamepadScope.of] to decide whether to
/// paint controller button hints.
class GamepadScope extends InheritedNotifier<GamepadController> {
  const GamepadScope({
    super.key,
    required GamepadController super.notifier,
    required super.child,
  });

  static GamepadController of(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<GamepadScope>()
            ?.notifier ??
        GamepadController.instance;
  }
}

/// Small colored face-button glyph used in hints. `A` is the generic bottom
/// face button (PS ✕ / Xbox A); `B` the right one (PS ○ / Xbox B).
class GamepadButtonGlyph extends StatelessWidget {
  const GamepadButtonGlyph({super.key, required this.button, this.size = 18});

  /// Which face button to draw: 'A', 'B', 'X' or 'Y'.
  final String button;
  final double size;

  static const _icons = {
    'A': Icons.close,
    'B': Icons.circle,
    'X': Icons.stop,
    'Y': Icons.change_history,
  };
  static const _colors = {
    'A': Color(0xFF2E7D32),
    'B': Color(0xFFC62828),
    'Y': Color(0xFFF9A825),
    'X': Color(0xFF1565C0),
  };

  @override
  Widget build(BuildContext context) {
    final icon = _icons[button] ?? Icons.adjust;
    final color = _colors[button] ?? Colors.blueGrey;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      child: Icon(icon, size: size * 0.72, color: Colors.white),
    );
  }
}
