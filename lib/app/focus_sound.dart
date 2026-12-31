import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';

import '../shared/widgets/focusable_card.dart';
import 'theme_controller.dart';

/// Brief blips while moving focus with D-pad/keys/taps, so navigation
/// doesn't feel silent. Pitch varies by app section (intro / settings /
/// home / player-detail); timbre by the style chosen in Ajustes
/// (0 Clásico, 1 Burbuja, 2 Olas, 3 Ping). Toggleable in
/// Ajustes → "Sonidos al navegar".
///
/// Sounds come from pre-warmed low-latency [AudioPool]s (one per
/// style×pitch): one blip per CONTROL. Entering a control focuses a
/// node, and tapping/clicking it later focuses another node inside
/// the same control — the second landing stays silent (matched by
/// the outermost tappable ancestor, no time window). Every decision
/// is logged (`KaoriSound ...`) for logcat diagnosis.
class FocusSound {
  FocusSound._();

  static bool _attached = false;
  static bool? _supported;

  /// Focus sounds exist on desktop and Android TV only. On Android
  /// phones/tablets the system is fully off (the tap double-blip
  /// lived there and the user asked to remove it): no listener, no
  /// pools, and Ajustes hides the sound rows.
  static bool get supported {
    _supported ??= _computeSupported();
    return _supported!;
  }

  static bool _computeSupported() {
    try {
      if (Platform.isAndroid) {
        final view = WidgetsBinding.instance.platformDispatcher.views.first;
        final size = view.physicalSize / view.devicePixelRatio;
        final shortest = math.min(size.width, size.height);
        final tvLike = size.width >= 1280 && shortest >= 600;
        debugPrint('KaoriSound supported=$tvLike (android tvLike)');
        return tvLike;
      }
    } catch (_) {}
    return true;
  }

  static FocusNode? _lastNode;
  static Element? _lastAnchor;
  static DateTime _lastBlipAt = DateTime(2000);
  static final Map<int, AudioPool> _pools = {};

  static const List<String> stylePrefixes = ['focus', 'bubble', 'olas', 'ping'];

  static void attach() {
    if (_attached) return;
    _attached = true;
    if (!supported) {
      debugPrint('KaoriSound disabled on this platform');
      return;
    }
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
      } catch (e) {
        debugPrint('KaoriSound warm failed style=$style v=$v: $e');
      }
    }
  }

  /// Plays one blip of the current style (used to preview a style
  /// right after picking it in Ajustes).
  static Future<void> preview() async {
    if (!supported) return;
    final style = ThemeController.instance.focusSoundStyle;
    await warmStyle(style);
    final pool = _pools[style * 4 + 2];
    debugPrint('KaoriSound preview style=$style pool=${pool != null}');
    if (pool != null) {
      unawaited(pool.start(volume: 0.5));
    }
  }

  static void _onFocusChange() {
    final node = FocusManager.instance.primaryFocus;
    if (node == null || identical(node, _lastNode)) return;
    _lastNode = node;
    if (!ThemeController.instance.focusSounds) return;

    final ctx = node.context;
    final anchor = ctx == null ? null : _outermostAnchor(ctx);
    final anchorName = anchor?.widget.runtimeType.toString() ?? 'none';
    final now = DateTime.now();

    // Same control as the last blip (another node inside it gained
    // focus on tap/click/hover): stay silent, at any later time.
    if (anchor != null && identical(anchor, _lastAnchor)) {
      debugPrint('KaoriSound SKIP same-control anchor=$anchorName');
      return;
    }
    // No context yet (focus moved mid-build): swallow only immediate
    // repeats, which are the focus-settling double-fires.
    if (anchor == null &&
        now.difference(_lastBlipAt) < const Duration(milliseconds: 150)) {
      debugPrint('KaoriSound SKIP null-context burst');
      return;
    }

    _lastAnchor = anchor;
    _lastBlipAt = now;
    final style = ThemeController.instance.focusSoundStyle;
    final variant = _variantFor(node);
    final pool = _pools[style * 4 + variant];
    debugPrint(
      'KaoriSound BLIP style=$style variant=$variant anchor=$anchorName '
      'pool=${pool != null}',
    );
    if (pool != null) {
      unawaited(pool.start(volume: 0.5));
    }
  }

  /// The OUTERMOST tappable ancestor (button / focusable card) of
  /// [ctx]. Using the outermost (not nearest) matters: a button inside
  /// a focusable card must dedupe against the card's own focus node,
  /// or taps on it blip twice (once per node).
  static Element? _outermostAnchor(BuildContext ctx) {
    Element? found;
    ctx.visitAncestorElements((el) {
      final w = el.widget;
      if (w is FocusableCard ||
          w is FilledButton ||
          w is ElevatedButton ||
          w is OutlinedButton ||
          w is TextButton ||
          w is IconButton) {
        found = el; // keep walking: the highest match wins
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
