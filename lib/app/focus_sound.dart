import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';

import 'theme_controller.dart';

/// Brief blips while moving focus with D-pad/keys, so TV and keyboard
/// navigation doesn't feel silent. The pitch varies by app section
/// (intro / settings / home / player-detail) and the timbre by the
/// sound style chosen in Ajustes (0 Clásico, 1 Burbuja, 2 8-bit,
/// 3 Ping suave). Toggleable in Ajustes → "Sonidos al navegar".
///
/// Sounds come from pre-warmed low-latency [AudioPool]s: a single
/// shared player re-loading the asset on every move made the blip lag
/// behind the key press and swallow most sounds when moving fast.
/// Pools play instantly and polyphonically, so every focused item
/// gets its own blip, on the key press itself.
class FocusSound {
  FocusSound._();

  static bool _attached = false;
  static FocusNode? _lastNode;
  static final Map<int, AudioPool> _pools = {};

  static const List<String> stylePrefixes = ['focus', 'bubble', 'chip', 'ping'];

  static void attach() {
    if (_attached) return;
    _attached = true;
    FocusManager.instance.addListener(_onFocusChange);
    unawaited(warmStyle(ThemeController.instance.focusSoundStyle));
  }

  /// Pre-creates the four section pools of a style (idempotent).
  static Future<void> warmStyle(int style) async {
    for (var v = 0; v < 4; v++) {
      final key = style * 4 + v;
      if (_pools.containsKey(key)) continue;
      try {
        _pools[key] = await AudioPool.createFromAsset(
          path: 'sounds/${stylePrefixes[style]}$v.wav',
          maxPlayers: 8,
          minPlayers: 2,
          playerMode: PlayerMode.lowLatency,
        );
      } catch (_) {}
    }
  }

  /// Plays one blip of the current style (used to preview a style
  /// right after picking it in Ajustes).
  static Future<void> preview() async {
    final style = ThemeController.instance.focusSoundStyle;
    await warmStyle(style);
    final pool = _pools[style * 4 + 2];
    if (pool != null) {
      unawaited(pool.start(volume: 0.5));
    }
  }

  static void _onFocusChange() {
    final node = FocusManager.instance.primaryFocus;
    if (node == null || identical(node, _lastNode)) return;
    _lastNode = node;
    if (!ThemeController.instance.focusSounds) return;
    final style = ThemeController.instance.focusSoundStyle;
    final pool = _pools[style * 4 + _variantFor(node)];
    if (pool != null) {
      unawaited(pool.start(volume: 0.5));
    }
  }

  /// Section pitch by walking the focused element's ancestors.
  static int _variantFor(FocusNode node) {
    final ctx = node.context;
    if (ctx == null) return 2;
    var found = 2; // home/default
    ctx.visitAncestorElements((el) {
      final name = el.widget.runtimeType.toString();
      if (name == 'PlayerPage') {
        found = 3;
        return false;
      }
      if (name == 'AnimeDetailPage') {
        found = 3;
        return false;
      }
      if (name == 'SettingsPage') {
        found = 1;
        return false;
      }
      if (name == 'ProfilePickerPage' || name == 'WelcomeWizardPage') {
        found = 0;
        return false;
      }
      return true;
    });
    return found;
  }
}
