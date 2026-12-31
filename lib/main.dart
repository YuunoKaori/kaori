import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'app/app.dart';
import 'app/focus_sound.dart';
import 'app/theme_controller.dart';
import 'core/gamepad/windows_gamepad_input.dart';
import 'core/account/account_service.dart';
import 'features/radio/data/radio_service.dart';
import 'features/updates/presentation/start_update.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Bound the decoded-image cache: hero backdrops decode large, and
  // an unbounded cache grows until GC pressure janks scrolling.
  PaintingBinding.instance.imageCache.maximumSize = 400;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 120 * 1024 * 1024;
  // Dark system bars everywhere (transparent nav bar, light icons) —
  // the default white nav icons look broken on our dark UI (HyperOS).
  if (Platform.isAndroid) {
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        systemNavigationBarColor: Color(0xFF00000000),
        systemNavigationBarIconBrightness: Brightness.light,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
    );
  }
  MediaKit.ensureInitialized();
  // Do NOT block the first frame on account restore: silent Google
  // re-auth usually resolves quickly, but StartupGate shows a branded
  // splash until the service reports ready either way.
  unawaited(AccountService.instance.init());
  // Personalization (accent, light/dark, background) loads from disk without
  // blocking the first frame either; the theme rebuilds when it's ready.
  unawaited(ThemeController.instance.load());
  FocusSound.attach();
  unawaited(RadioService.instance.init());
  unawaited(restoreDownloadedUpdate());
  // Desktop window management (fullscreen on the player page). window_manager
  // has no mobile implementation — never call it on Android/iOS.
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    await windowManager.ensureInitialized();
  }
  // Windows: Flutter has no native gamepad support; XInput polling feeds the
  // same gameButton* key events Android produces. Also the window title (the
  // default is "Kaori"; the user can customize it in Ajustes → Ventana) and
  // "always start maximized".
  if (Platform.isWindows) {
    WindowsGamepadInput.instance.start();
    // Hide the native title bar: the app draws its own (WindowTitleBar),
    // styled to match the app theme.
    await windowManager.setTitleBarStyle(
      TitleBarStyle.hidden,
      windowButtonVisibility: false,
    );
    final prefs = await SharedPreferences.getInstance();
    final windowTitle = prefs.getString('window_title') ?? 'Kaori';
    await windowManager.setTitle(windowTitle);
    await windowManager.setMinimumSize(const Size(900, 600));
    await windowManager.maximize();
  }
  // Never leave a silent black/white screen: build errors render a readable
  // card, async crashes are logged (and reported via onError below) instead
  // of killing the UI silently.
  FlutterError.onError = (details) {
    debugPrint('Kaori error: ${details.exceptionAsString()}');
  };
  ErrorWidget.builder = (details) => Material(
    color: const Color(0xFF131018),
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, size: 42, color: Colors.redAccent),
            const SizedBox(height: 12),
            const Text(
              'Algo salió mal al dibujar esta pantalla.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16),
            ),
            const SizedBox(height: 8),
            Text(
              details.exceptionAsString(),
              textAlign: TextAlign.center,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: Colors.white54),
            ),
          ],
        ),
      ),
    ),
  );
  // Any exception that escapes the widget tree is logged with the full stack
  // so the next report can be diagnosed (and the app keeps running instead of
  // going blank).
  runZonedGuarded(
    () {
      PlatformDispatcher.instance.onError = (error, stack) {
        debugPrint('Kaori isolate error: $error\n$stack');
        return true;
      };
      runApp(AnimeApp());
    },
    (error, stack) {
      debugPrint('Kaori zone error: $error\n$stack');
    },
  );
}
