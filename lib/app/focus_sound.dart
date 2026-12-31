import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';

import '../shared/widgets/focusable_card.dart';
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
  static Element? _lastAnchor;
  static DateTime _lastBlipAt = DateTime(2000);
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
    // Mobile taps focus on finger-down and often again on release
    // (usually a different node inside the same control), which made
    // every tap sound twice. Dedupe by control: if this focus landed
    // inside the same button/card that just blipped, stay silent.
    // Distinct controls always blip, however fast the D-pad moves.
    final ctx = node.context;
    final anchor = ctx == null ? null : _anchorFor(ctx);
    final now = DateTime.now();
    if (anchor != null &&
        identical(anchor, _lastAnchor) &&
        now.difference(_lastBlipAt) < const Duration(milliseconds: 800)) {
      return;
    }
    _lastAnchor = anchor;
    _lastBlipAt = now;
    final style = ThemeController.instance.focusSoundStyle;
    final pool = _pools[style * 4 + _variantFor(node)];
    if (pool != null) {
      unawaited(pool.start(volume: 0.5));
    }
  }

  /// Nearest enclosing tappable control (button / focusable card) of
  /// [ctx], used to tell "same control re-focused" from real moves.
  static Element? _anchorFor(BuildContext ctx) {
    Element? found;
    ctx.visitAncestorElements((el) {
      final w = el.widget;
      if (w is FocusableCard ||
          w is FilledButton ||
          w is ElevatedButton ||
          w is OutlinedButton ||
          w is TextButton ||
          w is IconButton) {
        found = el;
        return false;
      }
      return true;
    });
    return found ?? (ctx as Element);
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
