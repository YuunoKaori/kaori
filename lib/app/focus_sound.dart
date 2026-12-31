import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';

import 'theme_controller.dart';

/// Brief blips while moving focus with D-pad/keys, so TV and keyboard
/// navigation doesn't feel silent. The pitch varies by app section
/// (intro / settings / home / player-detail). Toggleable in
/// Ajustes → Fondo decorativo → "Sonidos al navegar".
class FocusSound {
  FocusSound._();

  static bool _attached = false;
  static FocusNode? _lastNode;
  static DateTime _lastPlay = DateTime(2000);
  static final AudioPlayer _player = AudioPlayer();

  static void attach() {
    if (_attached) return;
    _attached = true;
    FocusManager.instance.addListener(_onFocusChange);
  }

  static void _onFocusChange() {
    final node = FocusManager.instance.primaryFocus;
    if (node == null || identical(node, _lastNode)) return;
    _lastNode = node;
    if (!ThemeController.instance.focusSounds) return;
    final now = DateTime.now();
    if (now.difference(_lastPlay) < const Duration(milliseconds: 80)) return;
    _lastPlay = now;
    final variant = _variantFor(node);
    unawaited(
      _player.play(AssetSource('sounds/focus$variant.wav'), volume: 0.5),
    );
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
