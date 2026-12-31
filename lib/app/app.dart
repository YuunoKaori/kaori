import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:aniku/core/config/app_config.dart';
import 'package:aniku/core/gamepad/gamepad_controller.dart';
import 'package:aniku/core/account/account_service.dart';
import 'package:aniku/core/account/profile_service.dart';
import 'package:aniku/core/networking/api_client.dart';
import 'package:aniku/features/account/presentation/pages/profile_picker_page.dart';
import 'package:aniku/features/account/presentation/widgets/room_invite_overlay.dart';
import 'package:aniku/features/account/presentation/widgets/set_password_dialog.dart';
import 'package:api_animeav1_scrapper/api_animeav1_scrapper.dart'
    show ScheduleDto;

import 'package:aniku/shared/widgets/kaori_image.dart';
import 'package:aniku/features/anime_details/presentation/pages/anime_detail_page.dart';
import 'package:aniku/features/anime_directory/presentation/pages/anime_directory_page.dart';
import 'package:aniku/features/history/data/history_repository.dart';
import 'package:aniku/features/player/data/anime_language_store.dart';
import 'package:aniku/features/player/data/download_service.dart';
import 'package:aniku/features/player/data/offline_anime_cache.dart';
import 'package:aniku/features/home/presentation/pages/home_page.dart';
import 'package:aniku/features/player/presentation/widgets/floating_room_layer.dart';
import 'package:aniku/features/player/presentation/pages/player_page.dart';
import 'package:aniku/features/schedule/presentation/pages/schedule_page.dart';
import 'package:aniku/features/settings/data/settings_repository.dart';
import 'package:aniku/features/settings/presentation/pages/settings_page.dart';
import 'package:aniku/features/updates/data/update_checker.dart';
import 'package:aniku/features/updates/presentation/start_update.dart';
import 'package:aniku/shared/widgets/adsterra_banner_tile.dart';
import 'package:aniku/shared/widgets/animated_background.dart';
import 'package:aniku/shared/widgets/kaori_icon.dart';

import 'startup.dart';
import 'theme.dart';
import 'theme_controller.dart';
import 'route_observer.dart';
import 'window_title_bar.dart';

class AnimeApp extends StatelessWidget {
  AnimeApp({super.key}) : _navigatorKey = GlobalKey<NavigatorState>();

  final GlobalKey<NavigatorState> _navigatorKey;

  @override
  Widget build(BuildContext context) {
    // Personalization (accent, light/dark, background) is live: any change
    // in Settings rebuilds theme + background instantly.
    return ListenableBuilder(
      listenable: ThemeController.instance,
      builder: (context, _) {
        final c = ThemeController.instance;
        return MaterialApp(
          title: 'Kaori',
          debugShowCheckedModeBanner: false,
          navigatorKey: _navigatorKey,
          theme: buildAppTheme(accent: c.accent, brightness: Brightness.light),
          darkTheme: buildAppTheme(
            accent: c.accent,
            brightness: Brightness.dark,
          ),
          themeMode: switch (c.themeMode) {
            AppThemeMode.system => ThemeMode.system,
            AppThemeMode.light => ThemeMode.light,
            AppThemeMode.dark => ThemeMode.dark,
          },
          // Pattern + colors painted BEHIND the navigator, everywhere.
          // Scaffolds use a transparent background so it shows through.
          builder: (context, child) => Stack(
            fit: StackFit.expand,
            children: [
              // RepaintBoundary: the static background paints once
              // into its own layer instead of repainting with every
              // frame of the whole screen (biggest jank source while
              // just scrolling/browsing on modest phones).
              const RepaintBoundary(child: AnimatedBackground()),
              Column(
                children: [
                  // Windows: the native title bar is hidden; this custom bar
                  // (drag area + min/max/close) blends with the app theme and
                  // disappears in fullscreen (video player).
                  if (!kIsWeb && Platform.isWindows) const WindowTitleBar(),
                  Expanded(
                    child: GamepadScope(
                      notifier: GamepadController.instance,
                      child: CallbackShortcuts(
                        bindings: {
                          // A face button (PS ✕ / Xbox A / generic bottom button)
                          // activates whatever is focused: cards, buttons, tiles...
                          const SingleActivator(LogicalKeyboardKey.gameButtonA):
                              _activateFocused,
                          // Android TV D-pad center + keyboard "select".
                          const SingleActivator(LogicalKeyboardKey.select):
                              _activateFocused,
                          // B face button (PS ○ / Xbox B): go back.
                          const SingleActivator(LogicalKeyboardKey.gameButtonB):
                              _navigateBack,
                          // Escape: drop keyboard focus (e.g. leave a search field).
                          const SingleActivator(LogicalKeyboardKey.escape):
                              _unfocusOrClose,
                        },
                        child: child ?? const SizedBox.shrink(),
                      ),
                    ),
                  ),
                ],
              ),
              // Room floating controls (mic/cam/chat + camera window):
              // above every route while joined to a "Ver juntos" room.
              FloatingRoomLayer(navigatorKey: _navigatorKey),
              // Incoming room invitations (friends): floating accept
              // cards over every screen.
              const RoomInviteOverlay(child: SizedBox.shrink()),
            ],
          ),
          home: const StartupGate(),
          navigatorObservers: [appRouteObserver],
          onGenerateRoute: _onGenerateRoute,
          // Any route we don't know falls back to the catalog instead of
          // leaving the user on a dead screen.
          onUnknownRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => const AnimeDirectoryPage(),
          ),
        );
      },
    );
  }

  void _activateFocused() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx != null && ctx.mounted) {
      // InkWell/IconButton/etc. register ActivateIntent handlers; invoking
      // from the focused node's own context reaches them.
      Actions.maybeInvoke(ctx, const ActivateIntent());
    }
  }

  void _navigateBack() {
    // A focused text field traps input; B behaves as "leave the field"
    // before popping the page.
    if (_unfocusTextFields()) return;
    _navigatorKey.currentState?.maybePop();
  }

  /// Escape drops the keyboard focus without popping the route.
  void _unfocusOrClose() {
    if (_unfocusTextFields()) return;
    _navigatorKey.currentState?.maybePop();
  }

  /// Unfocuses a focused text field. Returns true when one was unfocused.
  bool _unfocusTextFields() {
    final node = FocusManager.instance.primaryFocus;
    if (node == null || !node.context!.mounted) return false;
    final editable = node.context?.findAncestorStateOfType<EditableTextState>();
    if (editable != null) {
      node.unfocus();
      return true;
    }
    return false;
  }

  Route<dynamic>? _onGenerateRoute(RouteSettings settings) {
    final uri = Uri.parse(settings.name ?? '');
    final segments = uri.pathSegments;

    // /anime/{slug}. Always resolve (even for an empty slug) so tapping a
    // malformed link can never silently fail; the page shows an error.
    if (segments.length == 2 && segments[0] == 'anime') {
      return MaterialPageRoute(
        builder: (_) => AnimeDetailPage(slug: segments[1]),
        settings: settings,
      );
    }

    // /anime/{slug}/episode/{number}
    if (segments.length == 4 &&
        segments[0] == 'anime' &&
        segments[2] == 'episode') {
      final slug = segments[1];
      final number = int.tryParse(segments[3]);
      if (number != null) {
        return MaterialPageRoute(
          builder: (_) => PlayerPage(slug: slug, episodeNumber: number),
          settings: settings,
        );
      }
    }

    return null;
  }
}

/// Startup gate: branded splash while the account service finishes
/// restoring the Google session, then the
/// first-launch welcome wizard or the main shell.
class StartupGate extends StatefulWidget {
  const StartupGate({super.key});

  @override
  State<StartupGate> createState() => _StartupGateState();
}

/// Shared prefs key: user chose "No volver a recordar" on the startup update
/// prompt (revertible in Ajustes → Actualizaciones).
const _updatePromptDisabledKey = SettingsRepository.updatePromptDisabledKey;

/// Margin guides around the ad strip (build 2083 diagnostic: the
/// layout was flush — the gap lived INSIDE the strip's WebView box).
/// Off since build 2084: the strip now sizes to the iframe's real
/// height. Flip to true to re-measure.
const bool _kDebugAdMargins = false;

enum _UpdateChoice { now, later, never }

class _StartupGateState extends State<StartupGate> {
  bool _ready = false;
  bool _firstRun = false;
  bool _showPicker = false;
  bool _showWelcomeProfile = false;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    await AccountService.instance.initDone;
    final prefs = await SharedPreferences.getInstance();
    final firstRun =
        prefs.getBool(SettingsRepository.onboardingDoneKey) != true;
    // Preload the home carousel images NOW (app open), so no slide
    // ever loads at the moment the carousel shows it.
    unawaited(_preloadCarouselImages());
    // Refresh the cached schedule every launch so Horario still
    // shows the latest week when there's no connection later.
    unawaited(ApiClient.shared.getSchedule().catchError((_) => ScheduleDto()));
    // Local profiles (Netflix-style picker): a pinned default skips
    // the picker; otherwise ask who is watching on every launch.
    var showPicker = false;
    var showWelcomeProfile = false;
    try {
      final svc = ProfileService.instance;
      await svc.load();
      final def = svc.defaultProfileId;
      if (def != null && svc.byId(def) != null) {
        await svc.setActive(def);
        await AccountService.instance.reloadListsForActiveProfile();
        await HistoryRepository.instance.reloadForActiveProfile();
        await SettingsRepository().reloadForActiveProfile();
        await AnimeLanguageStore.instance.reloadForActiveProfile();
        await DownloadService.instance.reloadForActiveProfile();
        await OfflineAnimeCache.instance.reloadForActiveProfile();
        showWelcomeProfile = !(svc.activeProfile?.welcomeSeen ?? true);
      } else if (svc.profiles.isNotEmpty && !firstRun) {
        showPicker = true;
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _ready = true;
      _firstRun = firstRun;
      _showPicker = showPicker;
      _showWelcomeProfile = showWelcomeProfile;
    });
    if (!showPicker && !showWelcomeProfile && !firstRun) {
      _maybePromptPassword();
    }
    // Update reminder: only after onboarding (a brand-new user has nothing to
    // update yet), and never on the web.
    if (!firstRun && !kIsWeb) unawaited(_maybePromptUpdate());
  }

  /// Fetches the home banners early and decodes their images into the
  /// cache (backdrop + latest-episode screenshot + cover) so the
  /// carousel never pops images in during rotation.
  Future<void> _preloadCarouselImages() async {
    try {
      final api = ApiClient.shared;
      final view = PlatformDispatcher.instance.implicitView;
      final dpr = view?.devicePixelRatio ?? 2.0;
      final logicalW = view == null
          ? 400.0
          : view.physicalSize.width / view.devicePixelRatio;
      final memW = ((logicalW - 12) * dpr).round().clamp(48, 1600);
      final urls = <String>{};
      void add(String? u) {
        if (u != null && u.isNotEmpty) urls.add(u);
      }

      final home = await api.getHomePage();
      for (final f in home.featured) {
        add(f.backdropUrl);
      }
      for (final e in home.latestEpisodes) {
        add(e.thumbnailUrl);
      }
      try {
        final popular = await api.getCatalog(
          statuses: ['emision'],
          order: 'score',
        );
        for (final a in popular.animes.take(8)) {
          add(a.coverUrl);
          try {
            final details = await api.getAnimeDetails(a.slug);
            if (details != null) {
              add(details.backdropUrl);
              add(details.coverUrl);
              if (details.episodesCount > 0) {
                add(
                  'https://cdn.animeav1.com/screenshots/'
                  '${details.id}/${details.episodesCount}.jpg',
                );
              }
            }
          } catch (_) {}
        }
      } catch (_) {}
      // Throttled: let the first frames settle, then decode in
      // small batches instead of one burst competing with browsing.
      await Future<void>.delayed(const Duration(seconds: 2));
      var done = 0;
      for (final u in urls) {
        preloadKaoriImage(u, memCacheWidth: memW);
        if (++done % 4 == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }
      }
    } catch (_) {}
  }

  /// Google-only accounts must add a password once (forced dialog).
  void _maybePromptPassword() {
    if (!AccountService.instance.needsPassword) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(showSetPasswordDialog(context, forced: true));
    });
  }

  /// If the wizard ended with an active session on a GUEST profile
  /// (the default profile created at first install, signed in during
  /// the wizard), that guest IS the account now: link it (folder →
  /// `Cuenta(<uid>)`, Google name/photo, cloud lists merged) so the
  /// picker shows the Google profile, not a stranger guest.
  Future<void> _linkActiveGuestIfSignedIn() async {
    try {
      final svc = ProfileService.instance;
      await svc.load();
      final p = svc.activeProfile;
      if (p == null || !p.isGuest) return;
      if (AccountService.instance.currentUser == null) return;
      await AccountService.instance.linkGuestProfileToCurrentSession(p);
    } catch (_) {}
  }

  /// First time THIS profile is selected: run its own welcome
  /// wizard (device onboarding already done), then mark it seen.
  Future<void> _finishProfileWelcome() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(SettingsRepository.onboardingDoneKey, true);
    await _linkActiveGuestIfSignedIn();
    try {
      final svc = ProfileService.instance;
      final p = svc.activeProfile;
      if (p != null && !p.welcomeSeen) {
        p.welcomeSeen = true;
        await svc.updateProfile(p);
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() => _showWelcomeProfile = false);
    _maybePromptPassword();
  }

  Future<void> _finishOnboarding() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(SettingsRepository.onboardingDoneKey, true);
    await _linkActiveGuestIfSignedIn();
    try {
      // This profile just SAW the welcome wizard: never show it again.
      final svc = ProfileService.instance;
      await svc.load();
      final p = svc.activeProfile;
      if (p != null && !p.welcomeSeen) {
        p.welcomeSeen = true;
        await svc.updateProfile(p);
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _firstRun = false;
      _showPicker = ProfileService.instance.profiles.isNotEmpty;
    });
  }

  /// Asks once per launch whether to install a new version. "No volver a
  /// recordar" disables the prompt (revertible in Ajustes); "Más tarde" just
  /// skips this launch.
  Future<void> _maybePromptUpdate() async {
    // Let the UI settle first.
    await Future.delayed(const Duration(seconds: 2));
    if (!mounted) return;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_updatePromptDisabledKey) == true) return;
    await restoreDownloadedUpdate();
    final update = await UpdateChecker().checkLatest();
    if (!mounted || update == null) return;
    if (!update.isNewerThan(AppConfig.appVersion)) return;
    // A previous session may already have downloaded this exact
    // version: offer to install it instead of downloading again.
    final alreadyDownloaded = downloadedForVersion(update.version);
    final choice = await showDialog<_UpdateChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.system_update_alt, size: 36),
        title: const Text('Nueva versión disponible'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              alreadyDownloaded
                  ? 'Kaori ${update.version} ya está descargada '
                        '(tienes v${AppConfig.appVersion}).'
                  : 'Kaori ${update.version} ya está disponible '
                        '(tienes v${AppConfig.appVersion}).',
              style: Theme.of(ctx).textTheme.bodyLarge,
            ),
            const SizedBox(height: 8),
            Text(
              'El registro de cambios está en Ajustes → Actualizaciones.',
              style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                color: Theme.of(ctx).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, _UpdateChoice.never),
            child: const Text('No volver a recordar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, _UpdateChoice.later),
            child: const Text('Más tarde'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, _UpdateChoice.now),
            child: Text(
              alreadyDownloaded ? 'Instalar ahora' : 'Actualizar ahora',
            ),
          ),
        ],
      ),
    );
    if (!mounted || choice == null || choice == _UpdateChoice.later) return;
    if (choice == _UpdateChoice.never) {
      await prefs.setBool(_updatePromptDisabledKey, true);
      return;
    }
    if (alreadyDownloaded && context.mounted) {
      await installDownloaded(context);
      return;
    }
    final asset = !kIsWeb && Platform.isWindows
        ? update.assetFor('.exe')
        : update.assetFor('.apk');
    if (asset != null && context.mounted) {
      await startUpdate(context, asset, version: update.version);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) return const SplashPage();
    if (_firstRun && AccountService.instance.currentUser == null) {
      return WelcomeWizardPage(onFinished: _finishOnboarding);
    }
    if (_showWelcomeProfile) {
      return WelcomeWizardPage(onFinished: _finishProfileWelcome);
    }
    if (_showPicker) {
      return ProfilePickerPage(
        onSelected: (id) async {
          await ProfileService.instance.setActive(id);
          await AccountService.instance.reloadListsForActiveProfile();
          await HistoryRepository.instance.reloadForActiveProfile();
          await SettingsRepository().reloadForActiveProfile();
          await AnimeLanguageStore.instance.reloadForActiveProfile();
          await DownloadService.instance.reloadForActiveProfile();
          await OfflineAnimeCache.instance.reloadForActiveProfile();
          if (!mounted) return;
          final needsWelcome =
              !(ProfileService.instance.activeProfile?.welcomeSeen ?? true);
          setState(() {
            _showPicker = false;
            _showWelcomeProfile = needsWelcome;
          });
          if (!needsWelcome) _maybePromptPassword();
        },
      );
    }
    return const _MainShell();
  }
}

/// Main shell with bottom navigation.
///
/// Desktop (wide screens): a [NavigationRail] on the left so the content can
/// use the full width. Phone/TV: a bottom [NavigationBar]. Both are
/// D-pad/keyboard focusable out of the box.
class _MainShell extends StatefulWidget {
  const _MainShell();

  @override
  State<_MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<_MainShell> {
  int _currentIndex = 0;

  /// Double-press-to-exit: first back arms (with a hint), second
  /// within 2s actually leaves — accidental exits were too easy.
  bool _exitArmed = false;
  Timer? _exitTimer;

  void _onBackPop(bool didPop) {
    if (didPop) return;
    if (_exitArmed) {
      SystemNavigator.pop();
      return;
    }
    _exitArmed = true;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('Presiona de nuevo para salir'),
          duration: Duration(seconds: 2),
        ),
      );
    _exitTimer?.cancel();
    _exitTimer = Timer(const Duration(seconds: 2), () => _exitArmed = false);
  }

  /// Incremented by the rail search action so the catalog page (alive in the
  /// [IndexedStack]) focuses its search field and scrolls to the top.
  final ValueNotifier<int> _focusSearchSignal = ValueNotifier<int>(0);

  /// Incremented on every visit to Inicio/Catálogo so their in-feed
  /// ads move to a new random position each visit.
  final ValueNotifier<int> _visitSignal = ValueNotifier<int>(0);

  /// Whether the Inicio tab is the selected one (pauses its hero
  /// carousel auto-advance while hidden in the IndexedStack).
  final ValueNotifier<bool> _homeVisibleSignal = ValueNotifier<bool>(true);

  /// Lazily-built tab pages: a tab's widget (and its network work:
  /// catalog load, releases fetch, …) only exists after first visit,
  /// then stays alive in the IndexedStack like before.
  final List<Widget?> _builtPages = List<Widget?>.filled(4, null);

  Widget _buildPage(int i) => switch (i) {
    0 => HomePage(visitSignal: _visitSignal, visibleSignal: _homeVisibleSignal),
    1 => AnimeDirectoryPage(
      focusSearchSignal: _focusSearchSignal,
      visitSignal: _visitSignal,
    ),
    2 => const SchedulePage(),
    _ => const SettingsPage(),
  };

  Widget _lazyPage(int i) {
    final built = _builtPages[i];
    if (built != null) return built;
    if (i != _currentIndex) return const SizedBox.shrink();
    return _builtPages[i] = _buildPage(i);
  }

  @override
  void dispose() {
    _focusSearchSignal.dispose();
    _visitSignal.dispose();
    _homeVisibleSignal.dispose();
    _exitTimer?.cancel();
    super.dispose();
  }

  /// Position of the "Buscar" destination in the rail/navbar lists.
  static const int _searchIndex = 4;

  /// Rail magnifier: switch to the catalog tab and focus its search field.
  void _openSearch() {
    setState(() => _currentIndex = 1);
    _homeVisibleSignal.value = false;
    _focusSearchSignal.value++;
    _visitSignal.value++;
  }

  /// Nav handler: "Buscar" is not a persistent tab — it jumps to the catalog
  /// and focuses its search field (and keeps doing so on repeat taps).
  void _onDestinationSelected(int index) {
    if (index == _searchIndex) {
      _openSearch();
      return;
    }
    setState(() => _currentIndex = index);
    _homeVisibleSignal.value = index == 0;
    if (index == 0 || index == 1) _visitSignal.value++;
  }

  /// Strip above the tab bar REMOVED (build 2101, user request):
  /// it was a permanent compositing cost on every screen. Ads
  /// remain as in-feed tiles (and carousel slides on Windows).
  Widget _adStrip() {
    const gated = SizedBox.shrink();
    if (!_kDebugAdMargins) return gated;
    return Container(
      decoration: const BoxDecoration(
        border: Border(
          top: BorderSide(color: Color(0xFFFF00FF), width: 3),
          bottom: BorderSide(color: Colors.limeAccent, width: 3),
        ),
      ),
      child: gated,
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) => _onBackPop(didPop),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 900;
          if (wide) {
            return Scaffold(
              // Desktop layout on tablets/landscape phones: the content must
              // never slide under the Android system navigation bar — the bar
              // is the bottom limit. (NavigationBar handles this inset itself.)
              body: SafeArea(
                top: false,
                bottom: true,
                child: Row(
                  children: [
                    NavigationRail(
                      selectedIndex: _currentIndex,
                      onDestinationSelected: _onDestinationSelected,
                      groupAlignment: -0.9,
                      destinations: const [
                        NavigationRailDestination(
                          icon: KaoriIcon(KaoriIconKind.home),
                          label: Text('Inicio'),
                        ),
                        NavigationRailDestination(
                          icon: KaoriIcon(KaoriIconKind.catalog),
                          label: Text('Catálogo'),
                        ),
                        NavigationRailDestination(
                          icon: KaoriIcon(KaoriIconKind.schedule),
                          label: Text('Horario'),
                        ),
                        NavigationRailDestination(
                          icon: KaoriIcon(KaoriIconKind.settings),
                          label: Text('Ajustes'),
                        ),
                        NavigationRailDestination(
                          icon: KaoriIcon(KaoriIconKind.search),
                          label: Text('Buscar'),
                        ),
                      ],
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: Column(
                        children: [
                          Expanded(
                            child: IndexedStack(
                              index: _currentIndex,
                              children: [
                                for (var i = 0; i < 4; i++)
                                  // Pages hidden in the IndexedStack keep their state
                                  // but must not participate in focus traversal: without
                                  // this, arrow/D-pad navigation wandered into the
                                  // previously visited tab and the focus "got lost".
                                  ExcludeFocus(
                                    excluding: i != _currentIndex,
                                    child: FocusTraversalGroup(
                                      child: _lazyPage(i),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          _adStrip(),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          }
          return Scaffold(
            body: IndexedStack(
              index: _currentIndex,
              children: [
                for (var i = 0; i < 4; i++)
                  ExcludeFocus(
                    excluding: i != _currentIndex,
                    child: FocusTraversalGroup(child: _lazyPage(i)),
                  ),
              ],
            ),
            // Ukiku-style: strip natively right above the tab bar in
            // the same column (adjacent on every device; the 64dp bar
            // leaves almost no top padding between ad and buttons).
            bottomNavigationBar: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _adStrip(),
                if (_kDebugAdMargins)
                  Container(height: 3, color: Colors.cyanAccent),
                NavigationBar(
                  selectedIndex: _currentIndex,
                  onDestinationSelected: _onDestinationSelected,
                  destinations: const [
                    NavigationDestination(
                      icon: KaoriIcon(KaoriIconKind.home),
                      label: 'Inicio',
                    ),
                    NavigationDestination(
                      icon: KaoriIcon(KaoriIconKind.catalog),
                      label: 'Catálogo',
                    ),
                    NavigationDestination(
                      icon: KaoriIcon(KaoriIconKind.schedule),
                      label: 'Horario',
                    ),
                    NavigationDestination(
                      icon: KaoriIcon(KaoriIconKind.settings),
                      label: 'Ajustes',
                    ),
                    NavigationDestination(
                      icon: KaoriIcon(KaoriIconKind.search),
                      label: 'Buscar',
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
