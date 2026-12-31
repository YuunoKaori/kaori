import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';

import 'theme_controller.dart';

/// Brief blips while moving focus with D-pad/keys, so TV and keyboard
/// navigation doesn't feel silent. The pitch varies by app section
/// (intro / settings / home / player-detail). Toggleable in
/// Ajustes → "Sonidos al navegar".
///
/// Sounds come from pre-warmed low-latency [AudioPool]s (one per
/// pitch): a single shared player re-loading the asset on every move
/// made the blip lag behind the key press and swallow most sounds
/// when moving fast. Pools play instantly and polyphonically, so
/// every focused item gets its own blip, on the key press itself.
class FocusSound {
  FocusSound._();

  static bool _attached = false;
  static FocusNode? _lastNode;
  static final List<AudioPool?> _pools = List<AudioPool?>.filled(4, null);

  static void attach() {
    if (_attached) return;
    _attached = true;
    FocusManager.instance.addListener(_onFocusChange);
    for (var i = 0; i < 4; i++) {
      unawaited(_warm(i));
    }
  }

  static Future<void> _warm(int variant) async {
    try {
      _pools[variant] = await AudioPool.createFromAsset(
        path: 'sounds/focus$variant.wav',
        maxPlayers: 8,
        minPlayers: 2,
        playerMode: PlayerMode.lowLatency,
      );
    } catch (_) {}
  }

  static void _onFocusChange() {
    final node = FocusManager.instance.primaryFocus;
    if (node == null || identical(node, _lastNode)) return;
    _lastNode = node;
    if (!ThemeController.instance.focusSounds) return;
    final pool = _pools[_variantFor(node)];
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
