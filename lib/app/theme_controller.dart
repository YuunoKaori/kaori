import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Theme of the app (light/dark/system).
enum AppThemeMode { system, light, dark }

/// Background animation pattern behind the UI.
enum BgPattern { waves, rain, sakura, stars, bubbles }

/// Live app personalization: accent color, light/dark mode, and the animated
/// background (on/off, pattern and colors).
///
/// Singleton that loads from SharedPreferences at startup and notifies every
/// listener when a setting changes, so MaterialApp's theme and the painted
/// background rebuild instantly.
class ThemeController extends ChangeNotifier {
  ThemeController._();

  static final ThemeController instance = ThemeController._();

  static const _kAccent = 'personalization_accent';
  static const _kThemeMode = 'personalization_theme_mode';
  static const _kBgAnimations = 'bg_animations';
  static const _kBgPattern = 'bg_pattern';
  static const _kBgColorA = 'bg_color_a';
  static const _kBgColorB = 'bg_color_b';
  static const _kFocusSounds = 'focus_sounds';
  static const _kFocusSoundStyle = 'focus_sound_style';

  /// Default accent: SAO cyan (the new interface identity).
  static const Color defaultAccent = Color(0xFF00C2D8);

  /// Presets offered in Settings for the accent and the waves colors.
  static const List<Color> accentChoices = [
    Color(0xFF00C2D8), // Cyan SAO
    Color(0xFF3F51B5), // Indigo
    Color(0xFF7E57C2), // Deep purple
    Color(0xFFAB47BC), // Purple
    Color(0xFFEC407A), // Pink
    Color(0xFFE53935), // Red
    Color(0xFFFB8C00), // Orange
    Color(0xFFFDD835), // Yellow
    Color(0xFF43A047), // Green
    Color(0xFF26A69A), // Teal
    Color(0xFF29B6F6), // Light blue
    Color(0xFF5C6BC0), // Indigo claro
    Color(0xFF78909C), // Blue grey
  ];

  static const List<Color> waveChoices = [
    Color(0xFF3F51B5), // Indigo
    Color(0xFF7E57C2), // Deep purple
    Color(0xFFEC407A), // Pink
    Color(0xFFE53935), // Red
    Color(0xFFFB8C00), // Orange
    Color(0xFF43A047), // Green
    Color(0xFF26A69A), // Teal
    Color(0xFF29B6F6), // Light blue
    Color(0xFFF06292), // Pink claro
    Color(0xFFFFD54F), // Amber claro
    Color(0xFFFFFFFF), // Blanco
    Color(0xFFB0BEC5), // Gris claro
  ];

  Color _accent = defaultAccent;
  AppThemeMode _themeMode = AppThemeMode.system;
  // Background motion (only the sakura/stars patterns animate).
  // ON by default; the Ajustes toggle can turn it off.
  bool _bgAnimations = true;
  BgPattern _bgPattern = BgPattern.sakura;
  Color _bgColorA = const Color(0xFF00C2D8);
  Color _bgColorB = const Color(0xFFFF5DA2);

  Color get accent => _accent;
  AppThemeMode get themeMode => _themeMode;
  bool get bgAnimations => _bgAnimations;

  // OFF by default (mobile had the double-blip, and quiet is the
  // safer default everywhere); users can enable them in Ajustes.
  bool _focusSounds = false;
  bool get focusSounds => _focusSounds;

  /// Focus-blip timbre: 0 Clásico, 1 Burbuja, 2 Olas, 3 Ping suave.
  int _focusSoundStyle = 0;
  int get focusSoundStyle => _focusSoundStyle;
  BgPattern get bgPattern => _bgPattern;
  Color get bgColorA => _bgColorA;
  Color get bgColorB => _bgColorB;

  Brightness get brightness => switch (_themeMode) {
    AppThemeMode.light => Brightness.light,
    AppThemeMode.dark => Brightness.dark,
    AppThemeMode.system =>
      WidgetsBinding.instance.platformDispatcher.platformBrightness,
  };

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _accent = _readColor(prefs.getString(_kAccent), defaultAccent);
    _themeMode =
        AppThemeMode.values.asNameMap()[prefs.getString(_kThemeMode)] ??
        AppThemeMode.system;
    _bgAnimations = prefs.getBool(_kBgAnimations) ?? true;
    _focusSounds = prefs.getBool(_kFocusSounds) ?? false;
    _focusSoundStyle = (prefs.getInt(_kFocusSoundStyle) ?? 0).clamp(0, 3);
    final pattern = prefs.getString(_kBgPattern);
    _bgPattern = BgPattern.values.asNameMap()[pattern] ?? BgPattern.sakura;
    _bgColorA = _readColor(prefs.getString(_kBgColorA), _bgColorA);
    _bgColorB = _readColor(prefs.getString(_kBgColorB), _bgColorB);
    // 0.3.3 one-time forced customization: sakura background with
    // animations on. Runs once only — later updates always respect
    // whatever background the user has configured.
    const forcedKey = 'bg_forced_033_done';
    if (!(prefs.getBool(forcedKey) ?? false)) {
      _bgPattern = BgPattern.sakura;
      _bgAnimations = true;
      await prefs.setString(_kBgPattern, _bgPattern.name);
      await prefs.setBool(_kBgAnimations, true);
      await prefs.setBool(forcedKey, true);
    }
    notifyListeners();
  }

  Future<void> setAccent(Color color) async {
    _accent = color;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kAccent, color.toARGB32().toString());
  }

  Future<void> setThemeMode(AppThemeMode mode) async {
    _themeMode = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kThemeMode, mode.name);
  }

  Future<void> setBgAnimations(bool enabled) async {
    _bgAnimations = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kBgAnimations, enabled);
  }

  Future<void> setFocusSounds(bool enabled) async {
    _focusSounds = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kFocusSounds, enabled);
  }

  Future<void> setFocusSoundStyle(int style) async {
    _focusSoundStyle = style.clamp(0, 3);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kFocusSoundStyle, _focusSoundStyle);
  }

  Future<void> setBgPattern(BgPattern pattern) async {
    _bgPattern = pattern;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBgPattern, pattern.name);
  }

  Future<void> setBgColorA(Color color) async {
    _bgColorA = color;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBgColorA, color.toARGB32().toString());
  }

  Future<void> setBgColorB(Color color) async {
    _bgColorB = color;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBgColorB, color.toARGB32().toString());
  }

  Color _readColor(String? value, Color fallback) {
    if (value == null) return fallback;
    final parsed = int.tryParse(value);
    return parsed == null ? fallback : Color(parsed);
  }
}
