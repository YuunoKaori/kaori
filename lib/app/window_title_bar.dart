import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import '../shared/widgets/kaori_icon.dart';

/// Custom Windows title bar.
///
/// The native bar is hidden ([TitleBarStyle.hidden]) so this bar can blend
/// with the app instead of showing the OS look: theme-colored background,
/// logo + window title, drag-to-move, double-click to maximize, and the
/// min/max/close controls. It hides itself while the window is fullscreen
/// (the video player), where the OS chrome is already gone.
class WindowTitleBar extends StatefulWidget {
  const WindowTitleBar({super.key});

  /// Live title (kept in sync with Ajustes → Ventana).
  static final ValueNotifier<String> titleNotifier = ValueNotifier('Kaori');

  /// Fullscreen state (set by the video player). The OS event
  /// onWindowEnterFullScreen does not always fire on Windows, so the player
  /// drives this notifier directly — the bar hides itself while fullscreen.
  static final ValueNotifier<bool> fullscreenNotifier = ValueNotifier<bool>(
    false,
  );

  @override
  State<WindowTitleBar> createState() => _WindowTitleBarState();
}

class _WindowTitleBarState extends State<WindowTitleBar> with WindowListener {
  static const double _barHeight = 36;
  static const double _buttonWidth = 46;

  bool _maximized = false;
  bool _fullscreen = false;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    WindowTitleBar.titleNotifier.addListener(_onTitleChanged);
    WindowTitleBar.fullscreenNotifier.addListener(_onFullscreenChanged);
    _syncState();
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    WindowTitleBar.titleNotifier.removeListener(_onTitleChanged);
    WindowTitleBar.fullscreenNotifier.removeListener(_onFullscreenChanged);
    super.dispose();
  }

  void _onTitleChanged() {
    if (mounted) setState(() {});
  }

  void _onFullscreenChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _syncState() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString('window_title') != null) {
      WindowTitleBar.titleNotifier.value =
          prefs.getString('window_title') ?? 'Kaori';
    }
    if (!mounted) return;
    bool max = false;
    bool fs = false;
    try {
      max = await windowManager.isMaximized();
    } catch (_) {}
    try {
      fs = await windowManager.isFullScreen();
    } catch (_) {}
    if (mounted) {
      setState(() {
        _maximized = max;
        _fullscreen = fs;
      });
    }
  }

  // ---------------------------------------------------------------------------
  // WindowListener
  // ---------------------------------------------------------------------------

  @override
  void onWindowMaximize() => setState(() => _maximized = true);

  @override
  void onWindowUnmaximize() => setState(() => _maximized = false);

  @override
  void onWindowEnterFullScreen() {
    WindowTitleBar.fullscreenNotifier.value = true;
    setState(() => _fullscreen = true);
  }

  @override
  void onWindowLeaveFullScreen() {
    WindowTitleBar.fullscreenNotifier.value = false;
    setState(() => _fullscreen = false);
  }

  Future<void> _toggleMaximize() async {
    final max = await windowManager.isMaximized();
    if (max) {
      await windowManager.unmaximize();
    } else {
      await windowManager.maximize();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Fullscreen (player): no bar at all. Driven by the player's notifier
    // (the OS event is unreliable on Windows) plus the window events.
    if (_fullscreen || WindowTitleBar.fullscreenNotifier.value) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    final fg = scheme.onSurface;
    return Material(
      color: scheme.surface,
      child: SizedBox(
        height: _barHeight,
        child: Row(
          children: [
            // Drag + title area (double-click maximizes, like Windows).
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) => windowManager.startDragging(),
                onDoubleTap: _toggleMaximize,
                child: Row(
                  children: [
                    const SizedBox(width: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(5),
                      child: Image.asset(
                        'assets/app_icono.png',
                        width: 18,
                        height: 18,
                        fit: BoxFit.cover,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        WindowTitleBar.titleNotifier.value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: fg.withValues(alpha: 0.85),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _BarButton(
              kind: KaoriIconKind.minus,
              iconSize: 18,
              onTap: () => windowManager.minimize(),
            ),
            _BarButton(
              kind: _maximized
                  ? KaoriIconKind.compactGrid
                  : KaoriIconKind.square,
              iconSize: 15,
              onTap: _toggleMaximize,
            ),
            _BarButton(
              kind: KaoriIconKind.close,
              iconSize: 17,
              close: true,
              onTap: () => windowManager.close(),
            ),
          ],
        ),
      ),
    );
  }
}

class _BarButton extends StatelessWidget {
  const _BarButton({
    required this.kind,
    required this.iconSize,
    required this.onTap,
    this.close = false,
  });

  final KaoriIconKind kind;
  final double iconSize;
  final VoidCallback onTap;

  /// The close button: red hover background, like the native one.
  final bool close;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: _WindowTitleBarState._buttonWidth,
      height: _WindowTitleBarState._barHeight,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          hoverColor: close
              ? Colors.redAccent.shade700
              : scheme.primary.withValues(alpha: 0.08),
          child: Center(
            child: KaoriIcon(
              kind,
              size: iconSize,
              color: scheme.onSurface.withValues(alpha: 0.8),
            ),
          ),
        ),
      ),
    );
  }
}
