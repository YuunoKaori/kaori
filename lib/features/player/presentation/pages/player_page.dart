import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:window_manager/window_manager.dart';

import 'package:aniku/app/window_title_bar.dart';
import 'package:aniku/core/gamepad/gamepad_controller.dart';
import 'package:aniku/core/networking/api_client.dart';
import 'package:aniku/features/history/data/history_repository.dart';
import 'package:aniku/features/player/data/anime_language_store.dart';
import 'package:aniku/features/player/data/download_service.dart';
import 'package:aniku/features/player/data/exo_player_engine.dart';
import 'package:aniku/features/player/data/hls_proxy.dart';
import 'package:aniku/features/player/data/mpv_player_engine.dart';
import 'package:aniku/features/player/data/playback_engine.dart';
import 'package:aniku/features/player/data/video_proxy.dart';
import 'package:aniku/core/account/account_service.dart';
import 'package:aniku/features/player/data/sync_room_service.dart';
import 'package:aniku/features/player/presentation/widgets/player_controls_overlay.dart';
import 'package:aniku/features/player/presentation/widgets/sync_room_panel.dart';
import 'package:aniku/features/settings/data/settings_repository.dart';
import 'package:aniku/shared/domain/entities/anime.dart';
import 'package:aniku/shared/domain/entities/episode.dart';
import 'package:aniku/shared/domain/entities/video_source.dart';
import 'package:aniku/shared/widgets/kaori_icon.dart';
import 'package:aniku/shared/widgets/sao_panel.dart';

const _kUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

/// Servers we know how to extract a playable URL from. 'HLS' is the
/// site's old name for the Zilla server (kept for stored preferences).
const _kSupportedServers = {
  'MP4UPLOAD',
  'ZILLA',
  'HLS',
  'UPNSHARE',
  'TRANSFERIT',
};

/// Full-screen native video player.
///
/// Extraction strategy:
/// - MP4Upload: HTTP extraction â†’ direct .mp4 URL â†’ media_kit via local proxy
/// - HLS: HTTP extraction â†’ .m3u8 URL â†’ media_kit
/// - UPNShare/others: Hidden WebView â†’ JS polls video src â†’ media_kit
class PlayerPage extends StatefulWidget {
  final String slug;
  final int episodeNumber;

  /// Local downloaded file: when set, this page plays the file with
  /// the SAME rules/controls as streamed playback (vertical =
  /// windowed, horizontal = fullscreen, room gate bypassed).
  final String? filePath;
  final String? offlineTitle;
  final String? offlineCoverUrl;
  final String? offlineLanguage;

  const PlayerPage({
    super.key,
    required this.slug,
    required this.episodeNumber,
    this.filePath,
    this.offlineTitle,
    this.offlineCoverUrl,
    this.offlineLanguage,
  });

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  final ApiClient _apiClient = ApiClient.shared;
  final SettingsRepository _settings = SettingsRepository();

  KaoriPlayer? _player;
  Future<void>? _engineReady;
  VideoProxy? _activeProxy;
  HlsProxy? _activeHlsProxy;

  /// Android plays EVERYTHING through ExoPlayer (Ukiku-style); desktop
  /// keeps mpv/media_kit. (A mid-playback engine switcher was tried
  /// and removed per user request — the ⇄ button switches SERVER at
  /// the same position instead, which is also the audio-desync fix
  /// the tips recommend.)
  bool get _useExo => Platform.isAndroid;

  /// The engine actually loaded right now (ExoPlayer on Android, mpv
  /// on desktop).
  bool _engineIsExo = false;

  // --- First-time player tutorial -------------------------------------------
  bool _showPlayerTutorial = false;
  int _tutorialStep = 0;
  bool _tutorialCheckDone = false;

  static const _tutorialSteps = [
    (
      Icons.touch_app_outlined,
      'Toca para mostrar los controles',
      'Un toque muestra u oculta play/pausa, anterior/siguiente, '
          'retroceder/avanzar unos segundos, pantalla completa y más.',
    ),
    (
      Icons.dns_outlined,
      'Servidor e idioma',
      'Elige servidor y Subtitulado/Doblado. TransferIt y MP4Upload son '
          'los más estables; Zilla va al final de la lista.',
    ),
    (
      Icons.swap_horiz,
      '¿Audio desincronizado?',
      'Si el sonido no coincide con el video, cambia de servidor: toca '
          'el botón ⇄ en la barra superior y pasarás al siguiente '
          'servidor en el mismo minuto.',
    ),
    (
      Icons.people_outline,
      'Salas con amigos',
      'En una sala, el anfitrión decide si compartes su servidor y '
          'puede llevarte a su episodio. El chat y la llamada están en '
          'el botón de personas.',
    ),
  ];

  // Zilla (HLS) is played DIRECTLY (Ukiku-style); on desktop the local
  // proxy is only used if the direct start stalls, via the watchdog.
  bool _directHls = false;
  String? _hlsFallbackUrl;
  bool _hlsFallbackUsed = false;

  // mp4upload is played DIRECTLY too: it only needs Referer + User-Agent,
  // and mpv streams the mp4 natively. The local VideoProxy (needed for mpv's
  // mbedtls limitation with some servers) is only a fallback.
  bool _mp4Direct = false;
  String? _mp4FallbackUrl;
  bool _mp4FallbackUsed = false;

  // Last video URL handed to the player (for re-extraction comparisons).
  String? _lastVideoUrl;

  String _lastReferer = 'https://animeav1.com/';

  // Hidden webview for JS-based extraction (Ukiku-style request
  // interception via InAppWebViewClient callbacks).
  InAppWebViewController? _extractorWebView;
  HeadlessInAppWebView? _extractorHeadless;
  Timer? _pollTimer;
  bool _webViewNeeded = false;
  bool _extractionDone = false;
  String _extractorEmbedUrl = '';
  String _extractorLoadUrl = '';
  Map<String, String> _extractorHeaders = const {};
  int _playbackId = 0;
  String? _lastEmbedUrl;

  // Meta (title + episode list for prev/next navigation)
  String? _animeTitle;
  String? _animeCoverUrl;
  List<Episode> _episodes = [];
  late int _currentEpisode = widget.episodeNumber;

  // Player settings
  String _aspectRatioMode = SettingsRepository.defaultAspectRatio;
  bool _autoPlayNext = true;

  List<VideoSource> _sources = [];
  String? _activeServer;
  String? _activeLang;
  String? _error;
  bool _loading = true;
  bool _playing = false;

  /// Keyboard/D-pad shortcut scope. While it holds focus, Space/Enter toggle
  /// playback, arrow keys seek/change volume and M mutes. When a control
  /// button has focus (D-pad navigation), the buttons handle the keys.
  final FocusNode _shortcutsFocus = FocusNode();
  final GlobalKey<PlayerControlsOverlayState> _overlayKey =
      GlobalKey<PlayerControlsOverlayState>();

  // --- Ver juntos (sync room) ---
  SyncRoomController? _syncRoom;

  /// Binding token for the shared room controller. force-episode
  /// replaces this page: the new page binds first, then this page's
  /// dispose runs — the token stops the old dispose from clobbering
  /// the new page's room bindings (floating-button rules, presence).
  Object? _roomBinding;

  /// Last guest server-follow switch (debounce against host thrash).
  DateTime? _lastGuestServerSwitch;

  /// Last MANUAL server pick by this user: the host-follow watchdog
  /// stays out of the way for a minute so a guest's own choice is not
  /// immediately overridden.
  DateTime? _manualServerPickAt;
  StreamSubscription<bool>? _syncPlayingSub;
  StreamSubscription<Duration>? _syncPositionSub;
  Timer? _syncHeartbeat;
  Timer? _syncSeekDebounce;
  bool _applyingRemoteSync = false;
  Duration? _lastSyncPos;
  DateTime? _lastSyncPosAt;
  bool? _lastSyncPlaying;
  // Guest entry via "Ver ahora": open the episode AT the host's position
  // (Media.start) instead of at 0 + a racing seek (froze guests on one
  // frame). Null for normal opens. Consumed by the first _loadAndPlay.
  int? _pendingStartPositionMs;
  bool? _pendingStartPlaying;
  // Position this playback is EXPECTED to start at (0 normally, host
  // position for guests). The startup watchdog must not "fix" a guest
  // start back to 0.
  Duration _expectedStart = Duration.zero;
  // Latest remote sync received before the surface was verified; applied
  // once (loosely) after startup instead of seeking mid-load.
  Map<String, dynamic>? _queuedRemoteSync;
  // "Esperar a {name}" flow: NO automatic sync. If I'm >10s ahead of
  // the other person, the overlay offers to wait; tapping pauses me
  // until they catch up to my minute, then playback resumes alone.
  bool _waitingForOther = false;
  Duration _waitTargetPos = Duration.zero;
  bool _showWaitButton = false;
  // Guest control lock: for 3s after the host starts playback, guest
  // input is absorbed so the order lands cleanly first.
  bool _controlsLocked = false;
  Timer? _controlLockTimer;
  bool _uiPortraitApplied = false;
  String? _lastOverlayAlertLabel;
  // Landscape side-cameras mode (optional, in-room only): the player
  // shrinks to the left and both cameras stack on the right edge.
  // ON by default inside a room (toggle in the controls turns it off).
  bool _sideCams = true;
  bool _hideRemoteTile = false;
  // Mobile fullscreen toggle (the overlay's fullscreen button): false
  // unlocks orientation + system bars (windowed/portrait-friendly).
  bool _mobileFullscreen = true;
  Timer? _syncWatchdog;
  bool _lastRoomJoined = false;
  bool _wasGamepadConnected = false;

  static const _hostBarColor = Color(0xFF00E5FF);
  static const _guestBarColor = Color(0xFFFFB300);

  static const _barStyle = SystemUiOverlayStyle(
    systemNavigationBarColor: Color(0xFF00000000),
    systemNavigationBarIconBrightness: Brightness.light,
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
  );

  void _applyBarStyle() {
    if (Platform.isAndroid) SystemChrome.setSystemUIOverlayStyle(_barStyle);
  }

  void _applyOrientations() {
    if (!_mobileFullscreen) {
      // Windowed mode IS vertical (chat below the video in a room).
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
      return;
    }
    final inRoom =
        (_syncRoom?.joined ?? false) ||
        _pendingStartPositionMs != null ||
        _pendingStartPlaying != null;
    SystemChrome.setPreferredOrientations(
      inRoom
          ? [
              DeviceOrientation.portraitUp,
              DeviceOrientation.portraitDown,
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ]
          : [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight],
    );
  }

  void _onReturnToFullscreen() {
    if (!mounted || _isDesktop || _mobileFullscreen) return;
    unawaited(_togglePlayerFullscreen());
  }

  bool _ringPauseApplied = false;
  bool _ringWasPlaying = false;

  void _onRoomChanged() {
    // Ringing (incoming or outgoing call): pause BOTH videos until the
    // call is answered or rejected, then resume if we were playing.
    final roomNow = _syncRoom;
    if (roomNow != null) {
      final ringing = roomNow.incomingCall != null || roomNow.outgoingRing;
      if (ringing && !_ringPauseApplied) {
        _ringPauseApplied = true;
        _ringWasPlaying = _player?.state.playing ?? false;
        unawaited(_player?.pause() ?? Future<void>.value());
      } else if (!ringing && _ringPauseApplied) {
        _ringPauseApplied = false;
        if (_ringWasPlaying && !roomNow.syncedPaused) {
          unawaited(_player?.play() ?? Future<void>.value());
        }
      }
    }
    final joined = _syncRoom?.joined ?? false;
    if (joined != _lastRoomJoined) {
      _lastRoomJoined = joined;
      _applyOrientations();
      if (joined && _sideCams) {
        _syncRoom?.setPlayerOwnsCameras(true, binding: _roomBinding);
      }
    }
    // Any room/call change (presence, camera, ready…) may affect the
    // overlay (host-waiting chip, side cameras): rebuild so it appears.
    if (mounted) setState(() {});
  }

  bool get _shortcutsOwnFocus =>
      FocusManager.instance.primaryFocus == _shortcutsFocus;

  /// True when the TV interface is active: a game controller is connected
  /// and the user did not choose the desktop interface. In TV mode the
  /// arrows drive D-pad navigation instead of seeking.
  bool get _tvMode {
    final gp = GamepadController.instance;
    return gp.connected && !gp.desktopMode;
  }

  /// Game controller connection event: reveal the controls so the user can
  /// immediately see (and D-pad into) the playback bar.
  void _onGamepadChanged() {
    final gp = GamepadController.instance;
    if (gp.connected && !_wasGamepadConnected) {
      _wasGamepadConnected = true;
      _overlayKey.currentState?.show();
    }
  }

  // ---------------------------------------------------------------------------
  // Fullscreen (desktop): the player opens fullscreen, Esc/F toggle it, and
  // a short corner toast explains the keys (3.5s).
  // ---------------------------------------------------------------------------

  static final bool _isDesktop =
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  bool _fullscreen = false;
  // Windows: setFullScreen() on a maximized window glitches (decorations
  // stuck, restore size wrong). Remember the state, unmaximize before
  // entering and restore it when leaving.
  bool _wasMaximizedBeforeFullscreen = false;
  String? _hintText;
  bool _hintVisible = false;
  Timer? _hintTimer;

  Future<void> _enterFullscreen() async {
    try {
      _wasMaximizedBeforeFullscreen = await windowManager.isMaximized();
      if (_wasMaximizedBeforeFullscreen) {
        await windowManager.unmaximize();
      }
      await windowManager.setFullScreen(true);
      // Hide the custom title bar (the OS fullscreen event is unreliable).
      WindowTitleBar.fullscreenNotifier.value = true;
      if (mounted) setState(() => _fullscreen = true);
      if (mounted) _showHint('Pulsa ESC para salir de pantalla completa');
    } catch (e) {
      debugPrint('Kaori: fullscreen enter failed: $e');
    }
  }

  Future<void> _exitFullscreen() async {
    try {
      await windowManager.setFullScreen(false);
      WindowTitleBar.fullscreenNotifier.value = false;
      if (_wasMaximizedBeforeFullscreen) {
        _wasMaximizedBeforeFullscreen = false;
        await windowManager.maximize();
      }
      if (mounted) setState(() => _fullscreen = false);
      if (mounted) _showHint('Pulsa F para entrar en pantalla completa');
    } catch (e) {
      debugPrint('Kaori: fullscreen exit failed: $e');
    }
  }

  /// Fullscreen toggle â€” the same action as the overlay button. Esc and F
  /// both trigger it.
  void _toggleFullscreen() {
    if (_fullscreen) {
      unawaited(_exitFullscreen());
    } else {
      unawaited(_enterFullscreen());
    }
  }

  /// Corner toast used for the fullscreen hints; lasts 3.5 seconds.
  void _showHint(String text) {
    _hintTimer?.cancel();
    setState(() {
      _hintText = text;
      _hintVisible = true;
    });
    _hintTimer = Timer(const Duration(milliseconds: 3500), () {
      if (mounted) setState(() => _hintVisible = false);
    });
  }

  BoxFit get _videoFit => _aspectRatioMode == SettingsRepository.aspectRatioFill
      ? BoxFit.fill
      : BoxFit.contain;

  @override
  void initState() {
    super.initState();
    _wasGamepadConnected = GamepadController.instance.connected;
    GamepadController.instance.addListener(_onGamepadChanged);
    _initPlayer();
    _initSyncRoom();
    _loadMeta();
    _loadSettings();

    // Entering a room in vertical: start WINDOWED (vertical + chat)
    // so the fullscreen button shows the correct icon and the first
    // press enters fullscreen. Outside a room always fullscreen.
    final enteringRoom =
        (_syncRoom?.joined ?? false) ||
        _pendingStartPositionMs != null ||
        _pendingStartPlaying != null;
    if (enteringRoom && !_isDesktop) {
      final view = WidgetsBinding.instance.platformDispatcher.views.first;
      final sz = view.physicalSize;
      _mobileFullscreen = sz.width > sz.height;
    }

    // In a room the player may go vertical (video on top, chat below);
    // otherwise it stays landscape-fullscreen as always. The room
    // listener re-applies this if a room is joined while watching.
    _applyOrientations();
    _lastRoomJoined = _syncRoom?.joined ?? false;
    SystemChrome.setEnabledSystemUIMode(
      _mobileFullscreen
          ? SystemUiMode.immersiveSticky
          : SystemUiMode.edgeToEdge,
    );
    _applyBarStyle();

    if (_isDesktop) {
      // Windows/Linux/macOS: the player opens in fullscreen.
      unawaited(_enterFullscreen());
    }

    _loadAndPlay();
  }

  void _initPlayer() {
    if (_useExo) {
      // ExoPlayer creation crosses to native (surface texture); playback
      // awaits this future before opening anything.
      _engineReady = ExoKaoriPlayer.create().then((p) {
        if (!mounted) {
          p.dispose();
          return;
        }
        _player = p;
        _engineIsExo = true;
        // Re-apply a room /audio shift received earlier (e.g. sent
        // from the lobby, where no player existed to apply it).
        final pendingDelay = _syncRoom?.audioDelay;
        if (pendingDelay != null && pendingDelay != Duration.zero) {
          unawaited(p.setAudioDelay(pendingDelay));
        }
        _attachEngineStreams(p);
        _setPipActive(false);
        if (mounted) setState(() {});
      });
    } else {
      _player = MpvKaoriPlayer();
      _engineIsExo = false;
      final pendingDelay = _syncRoom?.audioDelay;
      if (pendingDelay != null && pendingDelay != Duration.zero) {
        unawaited(_player!.setAudioDelay(pendingDelay));
      }
      _attachEngineStreams(_player!);
      _setPipActive(false);
      _engineReady = Future<void>.value();
    }
  }

  StreamSubscription<void>? _completedSub;
  StreamSubscription<bool>? _pipSub;

  void _attachEngineStreams(KaoriPlayer p) {
    _completedSub?.cancel();
    _pipSub?.cancel();
    _syncPlayingSub?.cancel();
    _syncPositionSub?.cancel();
    _completedSub = p.stream.completed.listen((_) => _onPlaybackCompleted());
    _pipSub = p.stream.playing.listen(_setPipActive);
    _syncPlayingSub = p.stream.playing.listen(_onSyncPlayingChanged);
    _syncPositionSub = p.stream.position.listen(_onSyncPositionChanged);
  }

  // (Engine switching for dubbed AV1 was tried and reverted: it made
  // startup late without fixing lip-sync. The audio fix lives in the
  // ExoPlayer audio sink instead — see MainActivity.kt.)

  static const MethodChannel _pipChannel = MethodChannel('com.kaori.yd/pip');

  /// Informs the native side whether a video is actively playing, so PIP
  /// engages when the user leaves the app (Home/Recents press).
  void _setPipActive(bool playing) {
    _pipChannel.invokeMethod('setActive', playing).catchError((Object _) {});
  }

  Future<void> _loadMeta() async {
    try {
      final results = await Future.wait([
        _apiClient.getAnimeDetails(widget.slug),
        _apiClient.getAnimeEpisodes(widget.slug),
      ]);
      if (!mounted) return;
      setState(() {
        _animeTitle = (results[0] as Anime?)?.title;
        _animeCoverUrl = (results[0] as Anime?)?.coverUrl;
        _episodes = results[1] as List<Episode>;
      });
      // Record the current episode in the watch history as soon as the meta is
      // available (covers the first load; next-episode is marked in
      // _loadAndPlay once its number is known).
      unawaited(_markWatched());
    } catch (e) {
      debugPrint('Kaori: meta load error: $e');
    }
  }

  int _waitMarginSecs = SettingsRepository.defaultWaitMarginSecs;
  int _waitButtonColorValue = SettingsRepository.defaultWaitButtonColor;

  Future<void> _loadSettings() async {
    final results = await Future.wait([
      _settings.getAspectRatio(),
      _settings.getAutoPlayNext(),
      _settings.getWaitMarginSecs(),
      _settings.getWaitButtonColor(),
    ]);
    if (!mounted) return;
    setState(() {
      _aspectRatioMode = results[0] as String;
      _autoPlayNext = results[1] as bool;
      _waitMarginSecs = results[2] as int;
      _waitButtonColorValue = results[3] as int;
    });
  }

  /// Records the current episode in the watch history. Called from [_loadMeta]
  /// (first load) and [_loadAndPlay] (every episode, including autoplay-next),
  /// so history is kept no matter how the user opened the player (home, detail
  /// or "siguiente episodio"). Idempotent: re-watching bumps watchedAt.
  Future<void> _markWatched() async {
    if (_animeTitle == null) return;
    await HistoryRepository.instance.markWatched(
      animeSlug: widget.slug,
      animeTitle: _animeTitle!,
      episodeNumber: _currentEpisode,
      coverUrl: _animeCoverUrl,
    );
  }

  // ---------------------------------------------------------------------------
  // Playback flow
  bool _playbackInFlight = false;
  DateTime? _lastStopAt;
  // Last URL+headers handed to the engine (watchdog reopen source).
  String? _lastOpenUrl;
  Map<String, String> _lastOpenHeaders = const {};
  // True once the startup watchdog has confirmed the playhead is genuinely
  // advancing from 0. Until then the video surface stays hidden and only the
  // loading overlay is shown, so any late-start jump gets fixed invisibly.
  bool _startVerified = false;
  // True while the player is muted to hide the pre-start audio leak.
  bool _mutedForStartup = false;
  DateTime _extractT0 = DateTime.now();
  // ---------------------------------------------------------------------------

  Future<void> _loadAndPlay({int? episodeNumber}) async {
    // Downloaded file: same engine/controls/orientation rules as
    // streamed playback, but straight from disk (fully offline).
    if (widget.filePath != null) {
      _currentEpisode = widget.episodeNumber;
      _animeTitle ??= widget.offlineTitle;
      _animeCoverUrl ??= widget.offlineCoverUrl;
      _activeServer = 'Descarga';
      _activeLang = widget.offlineLanguage;
      setState(() {
        _loading = true;
        _error = null;
        _playing = true;
      });
      unawaited(_markWatched());
      await _startNativePlayback(
        Uri.file(widget.filePath!).toString(),
        startPaused: false,
      );
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
      _playing = false;
    });

    try {
      final sources = await _apiClient.getEpisodeSources(
        widget.slug,
        episodeNumber ?? _currentEpisode,
      );
      if (!mounted) return;
      setState(() => _currentEpisode = episodeNumber ?? _currentEpisode);
      // Keep history in sync for this episode (first load and "siguiente").
      unawaited(_markWatched());

      final prefServer = await _settings.getPreferredServer();
      final prefLang = await _settings.getPreferredLanguage();

      debugPrint('Kaori: Got ${sources.length} sources');
      for (final s in sources) {
        debugPrint('Kaori:   ${s.languageType} ${s.name} â†’ ${s.playerUrl}');
      }

      // MP4Upload is the install default and the fastest server: order it
      // first (stable partition) so the selector lists it on top and the
      // _sources.first fallback also lands on it. Zilla always goes LAST
      // in the server options (user request).
      final supported = sources.where(_isSupportedServer).toList();
      bool isZilla(VideoSource s) {
        final n = s.name.toUpperCase();
        return n == 'ZILLA' || n == 'HLS';
      }

      final mp4First = <VideoSource>[
        ...supported.where(
          (s) => s.name.toUpperCase() == 'MP4UPLOAD' && !isZilla(s),
        ),
        ...supported.where(
          (s) => s.name.toUpperCase() != 'MP4UPLOAD' && !isZilla(s),
        ),
        ...supported.where(isZilla),
      ];
      setState(() {
        _sources = mp4First;
      });

      if (_sources.isEmpty) {
        setState(() {
          _loading = false;
          _error = 'No hay servidores disponibles';
        });
        return;
      }

      // Find preferred source among supported ones. Stored preferences
      // may still say 'HLS' (the server's old name; now 'Zilla').
      final prefServerNorm = prefServer == 'HLS' ? 'Zilla' : prefServer;
      VideoSource? target;
      for (final s in _sources) {
        if (s.languageType == prefLang && s.name == prefServerNorm) {
          target = s;
          break;
        }
      }
      target ??= _sources
          .where((s) => s.name == prefServerNorm)
          .cast<VideoSource?>()
          .firstWhere((_) => true, orElse: () => null);
      target ??= _sources
          .where((s) => s.languageType == prefLang)
          .cast<VideoSource?>()
          .firstWhere((_) => true, orElse: () => null);
      target ??= _sources.first;

      // Per-anime remembered language (kaori_anime_languages.json)
      // beats the global Ajustes preference for THIS anime.
      final langStore = AnimeLanguageStore.instance;
      await langStore.load();
      final storedLang = langStore.languageFor(widget.slug);
      if (storedLang != null) {
        for (final s in _sources) {
          if (s.languageType == storedLang && s.name == prefServerNorm) {
            target = s;
            break;
          }
        }
        if (target == null || target.languageType != storedLang) {
          for (final s in _sources) {
            if (s.languageType == storedLang) {
              target = s;
              break;
            }
          }
        }
      }

      // Guest joining a room: enter with the HOST's current server
      // (when the host enabled server following) instead of my own
      // preference, locked so the extraction race cannot drift away.
      var lockToHostServer = false;
      final roomForTarget = SyncRoomController.shared;
      if (roomForTarget.joined &&
          !roomForTarget.isHost &&
          roomForTarget.hostFollowServer) {
        final hostP = roomForTarget.hostParticipant;
        if (hostP != null &&
            hostP.slug == widget.slug &&
            hostP.episode == _currentEpisode &&
            (hostP.server != null || hostP.serverUrl != null)) {
          final hostTarget = _findMatchingSource(
            server: hostP.server,
            lang: hostP.serverLang,
            serverUrl: hostP.serverUrl,
          );
          if (hostTarget != null) {
            target = hostTarget;
            lockToHostServer = true;
          }
        }
      }

      // First time on an anime that has BOTH languages and no saved
      // decision yet (and the host isn't dictating the server): ask
      // which language to remember for this anime.
      if (!lockToHostServer &&
          !langStore.dialogDismissed &&
          storedLang == null &&
          _sources.any((s) => s.languageType == 'DUB') &&
          _sources.any((s) => s.languageType == 'SUB')) {
        final answer = await _showAnimeLanguageDialog(initial: true);
        if (answer != null) {
          if (answer.noShow) {
            await langStore.setDialogDismissed(true);
          }
          final lang = answer.lang;
          if (lang != null) {
            await langStore.remember(
              widget.slug,
              lang,
              applyAll: answer.applyAll,
            );
            var picked = false;
            for (final s in _sources) {
              if (s.languageType == lang && s.name == prefServerNorm) {
                target = s;
                picked = true;
                break;
              }
            }
            if (!picked) {
              for (final s in _sources) {
                if (s.languageType == lang) {
                  target = s;
                  break;
                }
              }
            }
          }
        }
      }

      target ??= _sources.first;
      debugPrint('Kaori: Selected ${target.languageType} ${target.name}');

      // Guest entry ("Ver ahora"): start AT the host's position via
      // Media.start (consumed once, only on this first load). If the host
      // is paused, stay paused at that spot.
      final guestStartMs = _pendingStartPositionMs;
      final guestPlaying = _pendingStartPlaying;
      final wasPendingJoin =
          _pendingStartPositionMs != null || _pendingStartPlaying != null;
      _pendingStartPositionMs = null;
      _pendingStartPlaying = null;
      // Room start gate: inside a room, playback does NOT auto-start —
      // the host presses play when everyone is ready (guests signal
      // 'ready'; the host sees it in the panel). Exceptions: a guest
      // catching up to a host who is ALREADY playing joins in motion.
      final roomNow = SyncRoomController.shared;
      final catchUp = guestPlaying == true && !roomNow.isHost;
      final gatePaused =
          (roomNow.joined && roomNow.isHost) ||
          (roomNow.joined && !wasPendingJoin) ||
          (wasPendingJoin && !catchUp);
      if (roomNow.isHost) roomNow.clearGuestReady();
      await _playSource(
        target,
        alternatives: _sources,
        startPaused: guestPlaying == false || gatePaused,
        startPositionMs: guestStartMs,
        lockSource: lockToHostServer,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '$e';
        });
      }
    }
  }

  bool _isSupportedServer(VideoSource s) {
    final normalized = s.name.toUpperCase().replaceAll(
      RegExp(r'[^A-Z0-9]'),
      '',
    );
    return _kSupportedServers.contains(normalized) ||
        _kSupportedServers.contains(s.name.toUpperCase());
  }

  Future<void> _playSource(
    VideoSource source, {
    bool startPaused = false,
    List<VideoSource> alternatives = const [],
    int? startPositionMs,
    bool lockSource = false,
  }) async {
    // Guard: ignore re-entry while a load is already in flight. A stop()
    // while loading makes mpv emit 'completed', which used to trigger a
    // second load racing the first one; that double-open made mpv resume
    // from its pre-fetched cache offset (the "0 -> 4/12/21s jump").
    if (_playbackInFlight) {
      debugPrint('Kaori: ignoring re-entrant _playSource call');
      return;
    }
    _playbackInFlight = true;
    try {
      await _playSourceInner(
        source,
        startPaused: startPaused,
        alternatives: alternatives,
        startPositionMs: startPositionMs,
        lockSource: lockSource,
      );
    } finally {
      _playbackInFlight = false;
    }
  }

  Future<void> _playSourceInner(
    VideoSource source, {
    bool startPaused = false,
    List<VideoSource> alternatives = const [],
    int? startPositionMs,
    bool lockSource = false,
  }) async {
    _extractionDone = false;
    _playbackId++;
    _lastEmbedUrl = source.playerUrl;
    _directHls = false;
    _hlsFallbackUrl = null;
    _hlsFallbackUsed = false;
    _mp4Direct = false;
    _mp4FallbackUrl = null;
    _mp4FallbackUsed = false;
    _stopPolling();
    _lastStopAt = DateTime.now();
    // Fire the HTTP extraction BEFORE the player stop: the network
    // round-trip runs in parallel with mpv tearing down (which takes
    // time on Android), shaving a full extraction off the total load.
    _extractT0 = DateTime.now();

    // Race the preferred server against the next-best ones (up to 4) in
    // parallel: extractors vary wildly in latency and the first success
    // wins, instead of waiting out a slow server's full timeout. When
    // locked (guest following the host's server), race ONLY that one so
    // a faster different server cannot win and break the follow.
    final candidates = lockSource
        ? <VideoSource>[source]
        : <VideoSource>[
            source,
            for (final s in alternatives)
              if (!identical(s, source)) s,
          ].take(4).toList();
    final extractionCompleter =
        Completer<({String url, VideoSource source})?>();
    final skipHttp = source.name.toLowerCase().contains('transferit');
    var pendingExtractions = skipHttp ? 0 : candidates.length;
    for (final candidate in skipHttp ? <VideoSource>[] : candidates) {
      unawaited(
        _apiClient
            .extractVideoUrl(candidate.playerUrl, candidate.name)
            .timeout(const Duration(seconds: 12))
            .then((url) {
              if (url != null && !extractionCompleter.isCompleted) {
                extractionCompleter.complete((url: url, source: candidate));
              }
            })
            .catchError((Object e) {
              debugPrint(
                'Kaori: HTTP extraction error (${candidate.name}): $e',
              );
              return null;
            })
            .whenComplete(() {
              pendingExtractions--;
              if (pendingExtractions <= 0 && !extractionCompleter.isCompleted) {
                extractionCompleter.complete(null);
              }
            }),
      );
    }

    if (skipHttp && !extractionCompleter.isCompleted) {
      extractionCompleter.complete(null);
    }

    // ExoPlayer creation is async (native surface); make sure the engine
    // exists before stop/open. mpv is ready synchronously.
    await _engineReady;
    await _player?.stop();

    setState(() {
      _loading = true;
      // Mount the video surface NOW, before open(): if the surface is
      // attached while mpv is already decoding (it is, by the time the
      // post-open setState ran), mpv restarts the video track â€” the
      // demuxer re-opens the HLS stream from its read-ahead offset and
      // starves for seconds (the "0 -> 4/8/14s jump"). With the surface
      // ready from the start, the loading overlay covers it until the
      // watchdog reveals a clean start from 0.
      _playing = true;
      _startVerified = false;
      _activeServer = source.name;
      _activeLang = source.languageType;
      _error = null;
      _webViewNeeded = false;
    });

    // Step 1: HTTP extraction (fast). Only if it fails do we fall back to
    // the JS-based WebView sniffing â€” running the embed page in parallel
    // makes its hidden <video> play the episode with audio, which steals
    // audio focus and disrupts mpv's startup.
    final extraction = await extractionCompleter.future;
    final videoUrl = extraction?.url;
    final extractMs = DateTime.now().difference(_extractT0).inMilliseconds;
    debugPrint(
      'Kaori: HTTP extraction result: ${videoUrl ?? 'null'} '
      'via ${extraction?.source.name ?? '-'} (took ${extractMs}ms)',
    );
    if (videoUrl != null && extraction != null) {
      if (!mounted) return;
      _extractionDone = true;
      _lastEmbedUrl = extraction.source.playerUrl;
      setState(() {
        _activeServer = extraction.source.name;
        _activeLang = extraction.source.languageType;
      });
      await _startNativePlayback(
        videoUrl,
        referer: extraction.source.playerUrl,
        startPaused: startPaused,
        startPositionMs: startPositionMs,
      );
      return;
    }
    if (!mounted) return;
    debugPrint('Kaori: HTTP extraction failed, falling back to WebView');
    _startWebViewExtraction(source.playerUrl);
  }

  Future<void> _startNativePlayback(
    String url, {
    String? referer,
    bool startPaused = false,
    int? startPositionMs,
  }) async {
    debugPrint(
      'Kaori: Playing URL: $url${startPaused ? ' (starts paused)' : ''}',
    );
    try {
      // Determine the correct Referer for the video server.
      String refererHeader = 'https://animeav1.com/';
      if (url.contains('mp4upload')) {
        refererHeader = 'https://www.mp4upload.com/';
      } else if (referer != null) {
        final uri = Uri.tryParse(referer);
        if (uri != null) {
          refererHeader = uri.replace(fragment: '', query: '').toString();
          if (!refererHeader.endsWith('/')) refererHeader += '/';
        }
      }
      _lastReferer = refererHeader;
      _lastVideoUrl = url;
      // Expected start: 0 normally; the host's position for a guest
      // entering via "Ver ahora". Proxy fallbacks and the watchdog use
      // this so a guest start is never "corrected" back to 0.
      _expectedStart = (startPositionMs != null && startPositionMs > 0)
          ? Duration(milliseconds: startPositionMs)
          : Duration.zero;

      String playUrl = url;
      final isMp4Upload = url.contains('mp4upload');
      if (isMp4Upload && !_engineIsExo) {
        // Direct-first (mpv/desktop): hand the real URL to mpv â€” it only
        // needs Referer+UA and streams the mp4 natively. The local proxy
        // is only a fallback if the direct start stalls. On Android,
        // ExoPlayer plays it directly (Ukiku-style) with the same headers.
        _mp4Direct = true;
        _mp4FallbackUrl = url;
        _mp4FallbackUsed = false;
        playUrl = url;
        debugPrint('Kaori: mp4upload direct: $playUrl');
      }

      // Zilla playlist URLs are …/m3u8/<token> (no .m3u8 suffix).
      final isHls =
          url.toLowerCase().contains('.m3u8') ||
          url.toLowerCase().contains('/m3u8/');
      if (isHls) {
        _hlsFallbackUrl = url;
        _hlsFallbackUsed = false;
        if (_engineIsExo) {
          // Android/ExoPlayer (Ukiku): hand the playlist URL straight to
          // HlsMediaSource. ExoPlayer's seek map presents from segment 0
          // — no proxy, no prefetch wait, no mpv read-ahead jump.
          _directHls = true; // watchdog may reopen once on a dead start
          playUrl = url;
          debugPrint('Kaori: Zilla direct to ExoPlayer: $playUrl');
        } else {
          // Desktop/mpv: proxy-FIRST (direct mpv demuxing dropped opening
          // frames on slow segment downloads — the 13.9s/24.5s jumps).
          final proxyUrl = await _startHlsProxyFallback(url);
          if (proxyUrl != null) {
            _directHls = false;
            _hlsFallbackUsed = true;
            playUrl = proxyUrl;
            debugPrint('Kaori: Zilla via local proxy: $playUrl');
          } else {
            _directHls = true;
            playUrl = url;
            debugPrint('Kaori: Zilla direct to mpv (proxy failed): $playUrl');
          }
        }
      }

      final id = _playbackId;
      // Ask the engine itself to start at _expectedStart during load
      // (mpv Media.start / ExoPlayer seekTo-before-ready): seeks issued
      // after open race startup and produced the 13s/51s/67s jumps.
      // Guests start at the host's spot the same way.
      final headers = <String, String>{
        'Referer': refererHeader,
        'User-Agent': _kUserAgent,
        if (url.contains('zilla-networks')) ...{
          'Sec-Fetch-Site': 'same-origin',
          'Sec-Fetch-Dest': 'video',
          'Sec-Fetch-Mode': 'no-cors',
        },
      };
      _lastOpenUrl = playUrl;
      _lastOpenHeaders = headers;
      await _engineReady;
      final engine = _player;
      if (engine == null) throw StateError('player engine not ready');
      // Mute until startup is verified, so no audio leaks before picture.
      // mpv desync during startup only (no-op on ExoPlayer).
      await engine.setMuted(true);
      await engine.setVideoSyncDesync(true);
      _mutedForStartup = true;
      // Always open paused, then play once a duration exists: a seek
      // issued while a player is still starting races its demuxer.
      await engine.open(
        playUrl,
        httpHeaders: headers,
        start: _expectedStart,
        play: false,
      );
      _lastStopAt = null;

      // Unified start (ALL modes): open paused, wait for the demuxer to
      // report a duration (6s cap — beyond that the watchdog's reopen /
      // proxy fallback treats it as failing), then play. NOTE: a seek(0)
      // issued here, while the demuxer is still initializing, is ignored
      // by mpv and the first presented position becomes wherever the
      // demuxer read ahead to (the "starts at second 13/24/51" jumps,
      // worse with larger readahead). The watchdog (_ensureStartAtZero)
      // performs the corrective seek once the demuxer is established and
      // the first frame has actually presented.
      final p = _player;
      if (p != null) {
        var waited = 0;
        while (waited < 24 &&
            p.state.duration <= Duration.zero &&
            mounted &&
            id == _playbackId) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          waited++;
        }
      }

      if (mounted && id == _playbackId) {
        setState(() {
          _loading = false;
          _playing = true;
          _startVerified = true;
        });
        if (_mutedForStartup) {
          await _player?.setMuted(false);
          _mutedForStartup = false;
        }
        if (!startPaused) await p?.play();
        // Room server following: announce what is actually playing
        // (presence always; broadcast when I'm the host).
        _announceRoomServer();
        // First time in the player: offer the quick guide (skippable).
        unawaited(_maybeShowPlayerTutorial());
      }

      // Remote sync that arrived DURING startup was queued (seeking a
      // still-loading demuxer froze guests on a single frame). Apply the
      // latest one now that playback is established — with the loose
      // thresholds it is usually a no-op seek-wise.
      final queued = _queuedRemoteSync;
      if (queued != null && mounted && id == _playbackId) {
        _queuedRemoteSync = null;
        unawaited(_applyRemoteSyncNow(queued));
      }

      // Room start gate: a guest who loaded PAUSED tells the host "I'm
      // ready" so the host can press play knowing we are loaded.
      final roomNow = _syncRoom;
      if (startPaused &&
          roomNow != null &&
          roomNow.joined &&
          !roomNow.isHost &&
          mounted &&
          id == _playbackId) {
        final pos = p?.state.position ?? Duration.zero;
        final readyPos = pos > _expectedStart ? pos : _expectedStart;
        unawaited(
          roomNow.sendSync(
            'ready',
            positionMs: readyPos.inMilliseconds,
            playing: false,
          ),
        );
        // If the host is ALREADY playing (started while we loaded),
        // join the motion instead of sitting paused forever.
        if (roomNow.lastHostPlaying == true && p != null) {
          await p.play();
        }
      }

      if (isMp4Upload && !_engineIsExo) {
        unawaited(_watchMp4Upload());
      }
      // Watchdog still guards late jumps (live-edge/PTS-shifted streams).
      unawaited(_ensureStartAtZero(id));
      unawaited(_traceStartup());
    } catch (e) {
      debugPrint('Kaori: Playback error: $e');
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Error: $e';
        });
      }
    }
  }

  /// TEMPORARY: logs position vs time for the first 20s of playback so we can
  /// see exactly when a late-start jump happens on the device.
  Future<void> _traceStartup() async {
    final id = _playbackId;
    final t0 = DateTime.now();
    for (var i = 0; i < 40; i++) {
      if (!mounted || id != _playbackId) return;
      final s = _player?.state;
      if (s != null) {
        debugPrint(
          'Kaori-DBG +${DateTime.now().difference(t0).inMilliseconds}ms '
          'pos=${s.position.inMilliseconds}ms '
          'dur=${s.duration.inMilliseconds}ms playing=${s.playing}',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  /// Full-control watchdog: watches for a genuine START JUMP â€” the playhead
  /// moving >= 4s between two 250ms ticks (late starts, resumed caches,
  /// live-edge offsets). The jump can arrive while paused (mpv's internal
  /// restart pauses the player), so playing state is not required. Normal
  /// playback advances ~0.25s per tick and never triggers.
  ///
  /// The video surface is revealed as soon as the playhead moves at all
  /// (any positive position with a known duration) â€” direct HLS can start
  /// at a read-ahead offset, and waiting for a specific position window
  /// used to leave the loading overlay up for the whole 30s window.
  ///
  /// Also watches for a DEAD START â€” the player claims to be playing and
  /// the duration is known, but the playhead never leaves 0 within 6s
  /// (mpv demuxer restart loops, starved HLS re-opens). That state used to
  /// leave the user staring at a black screen until they exited the page;
  /// now it triggers a single reopen. In DIRECT mode, a failing start
  /// (no duration within 8s) reopens through the local proxy once â€” mpv's
  /// bundled TLS (mbedtls) cannot handshake with every server.
  Future<void> _ensureStartAtZero(int id) async {
    final player = _player;
    if (player == null) return;
    var reopened = false;
    var jumpFixes = 0;
    final watchdogStart = DateTime.now();
    var revealed = false;
    var lastPos = Duration.zero;
    var haveLast = false;
    var stuckTicks = 0;
    var noDurTicks = 0;

    Future<void> reopen(String reason) async {
      // A newer playback may have started while we were deciding (e.g. the
      // re-extraction path bumped _playbackId): do not fight it.
      if (!mounted || id != _playbackId) return;
      reopened = true;
      // Hide the (wrong) frame while the fix runs, so the reopen is
      // invisible to the user.
      if (mounted) setState(() => _startVerified = false);
      String? openUrl = _lastOpenUrl;
      var switched = false;
      if (!_engineIsExo) {
        // mpv only: direct Zilla stalled -> local proxy once.
        if (_directHls && _hlsFallbackUrl != null && !_hlsFallbackUsed) {
          _hlsFallbackUsed = true;
          final fb = await _startHlsProxyFallback(_hlsFallbackUrl!);
          if (fb != null) {
            openUrl = fb;
            switched = true;
          }
        }
        // Same for a stalled mp4upload direct start.
        if (!switched &&
            _mp4Direct &&
            _mp4FallbackUrl != null &&
            !_mp4FallbackUsed) {
          _mp4FallbackUsed = true;
          final fb = await _startMp4ProxyFallback(_mp4FallbackUrl!);
          if (fb != null) {
            openUrl = fb;
            switched = true;
          }
        }
      }
      if (openUrl == null || (!switched && !_engineIsExo)) {
        // Nothing new to switch to (fallback already used, or there is no
        // fallback): reopening the same dead media would loop forever â€”
        // reveal whatever is on screen instead.
        if (mounted) setState(() => _startVerified = true);
        if (_mutedForStartup) {
          await player.setMuted(false);
          _mutedForStartup = false;
        }
        return;
      }
      debugPrint('Kaori-DBG REOPEN: $reason');
      // A newer playback may have started while the fallback was building
      // (e.g. the re-extraction path bumped _playbackId): do not fight it.
      if (!mounted || id != _playbackId) return;
      // Record the stop so the completed event it raises is ignored by
      // the autoplay-next handler (3s window in _onCompleted).
      _lastStopAt = DateTime.now();
      await player.stop();
      await player.open(
        openUrl,
        httpHeaders: _lastOpenHeaders,
        start: _expectedStart,
        play: false,
      );
      // Wait for the demuxer to come up before touching the playhead: a
      // seek right after open restarts the demuxer, which re-opens the
      // HLS stream from mpv's read-ahead offset and starves â€” the very
      // bug this function exists to fix.
      var waited = 0;
      while (waited < 24 &&
          player.state.duration <= Duration.zero &&
          mounted &&
          id == _playbackId) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        waited++;
      }
      if ((player.state.position - _expectedStart).abs() >
          const Duration(milliseconds: 500)) {
        await player.seek(_expectedStart);
      }
      if (mounted && id == _playbackId) await player.play();
      lastPos = Duration.zero;
      haveLast = false;
      stuckTicks = 0;
      noDurTicks = 0;
    }

    for (var i = 0; i < 120; i++) {
      if (!mounted || id != _playbackId) return;
      final s = player.state;
      if (s.duration <= Duration.zero) {
        haveLast = false;
        noDurTicks++;
        // Direct mode that cannot produce a duration within 10s is failing
        // (TLS handshake, 403, dead link): fail fast to the proxy path.
        // HLS needs master + media playlist + init + first segment, so a
        // slow cellular link legitimately takes several seconds; 10s keeps
        // that window without giving up a working stream.
        if (!reopened && (_directHls || _mp4Direct) && noDurTicks >= 40) {
          await reopen('no duration for 10s @ tick $i');
          continue;
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
        continue;
      }
      noDurTicks = 0;
      final pos = s.position;
      if (!haveLast) {
        lastPos = pos;
        haveLast = true;
        await Future<void>.delayed(const Duration(milliseconds: 250));
        continue;
      }
      final delta = pos - lastPos;
      // Reveal as soon as the playhead is moving: any positive position with
      // a known duration. Direct HLS can legitimately start at a read-ahead
      // offset (position > 1.5s from the first tick); insisting on the first
      // 1.5s kept the loading overlay up for the whole watchdog window on
      // such streams â€” the "preparing video for 15-20s" the user saw.
      if (!revealed && pos > Duration.zero) {
        revealed = true;
        if (mounted) setState(() => _startVerified = true);
        if (_mutedForStartup) {
          await player.setMuted(false);
          _mutedForStartup = false;
        }
        // Startup verified moving: restore normal A/V sync (mpv only).
        await player.setVideoSyncDesync(false);
      }
      // A genuine start jump only ever originates near 0, within the first
      // seconds of the window (a user seek later is never touched).
      if (DateTime.now().difference(watchdogStart) <
              const Duration(seconds: 30) &&
          !reopened &&
          // Guests legitimately start at the host's position: a big
          // first position is EXPECTED there, never a jump to fix.
          _expectedStart <= const Duration(milliseconds: 1500) &&
          lastPos < const Duration(milliseconds: 1500) &&
          pos >= const Duration(milliseconds: 1500) &&
          delta >= const Duration(seconds: 4)) {
        // Jumps in ANY mode: corrective seek back to 0 (the demuxer is
        // established by now, unlike a seek right after open). Accepting
        // the jump was the old "starts at second 10/12/20" bug. Up to 3
        // corrective seeks (the demuxer may need a couple of passes on
        // slow networks); after that, reopen().
        if (jumpFixes < 3) {
          jumpFixes++;
          await player.seek(_expectedStart);
          lastPos = _expectedStart;
          haveLast = false;
          await Future<void>.delayed(const Duration(milliseconds: 250));
          continue;
        }
        await reopen('jump was ${pos.inMilliseconds} ms @ tick $i');
        continue;
      }
      // Dead start: playing, duration known, but the playhead never left 0
      // for 6s (demuxer restart loops, starved HLS re-opens). Force one
      // reopen so the user is never left staring at a black screen.
      // (Proxy playback gets a longer grace period: throttled mp4upload
      // nodes legitimately take a while to deliver the first bytes.)
      if (!reopened &&
          !revealed &&
          _activeProxy == null &&
          s.playing &&
          pos <= const Duration(milliseconds: 500)) {
        stuckTicks++;
        // ExoPlayer on phones without hardware AV1 can legitimately need
        // >6s of software decode for the first frame: a reopen there
        // only resets the clock. Give it 20s before calling it dead.
        final stuckLimit = player.isExo ? 80 : 24;
        if (stuckTicks >= stuckLimit) {
          await reopen('stalled at 0 for 6s @ tick $i');
          continue;
        }
      } else {
        stuckTicks = 0;
      }
      lastPos = pos;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    // Window exhausted: whatever is on screen now is what we get (dead
    // streams included) â€” reveal so the user isn't left staring at a spinner.
    if (!revealed) {
      if (mounted) setState(() => _startVerified = true);
      if (_mutedForStartup) {
        await player.setMuted(false);
        _mutedForStartup = false;
      }
    }
  }

  /// Builds the local HLS proxy for a direct-play fallback: if mpv's bundled
  /// TLS (mbedtls) cannot talk to the server, the proxy tunnels the stream
  /// over Dart's BoringSSL stack instead. Returns a Media pointing at the
  /// loopback URL, or null on failure.
  Future<String?> _startHlsProxyFallback(String playlistUrl) async {
    try {
      await _activeHlsProxy?.dispose();
      final proxy = HlsProxy(
        playlistUrl: playlistUrl,
        embedUrl: _lastEmbedUrl,
        extraHeaders: {
          'Referer': _lastReferer,
          'User-Agent': _kUserAgent,
          if (playlistUrl.contains('zilla-networks')) ...{
            'Sec-Fetch-Site': 'same-origin',
            'Sec-Fetch-Dest': 'video',
            'Sec-Fetch-Mode': 'no-cors',
          },
        },
      );
      await proxy.start();
      await proxy.waitUntilReady(timeout: const Duration(seconds: 15));
      // Wait for the first segments to land locally so mpv's first frame
      // is instant (no late-frame dropping to catch up to the audio clock).
      try {
        await proxy.waitUntilPrefetched(timeout: const Duration(seconds: 10));
      } catch (_) {
        // Prefetch timed out: play anyway, watchdog guards the start.
      }
      _activeHlsProxy = proxy;
      final localUrl = proxy.localUrl;
      debugPrint('Kaori: HLS direct failed, falling back to proxy: $localUrl');
      return localUrl;
    } catch (e) {
      debugPrint('Kaori: HLS proxy fallback failed: $e');
      return null;
    }
  }

  /// Builds the local VideoProxy for a direct-play fallback: mpv's bundled
  /// TLS (mbedtls) rejects the ClientHello of some servers (mp4upload);
  /// the proxy tunnels the mp4 over Dart's BoringSSL stack instead.
  Future<String?> _startMp4ProxyFallback(String url) async {
    try {
      await _activeProxy?.dispose();
      final proxy = VideoProxy(
        url,
        extraHeaders: {'Referer': _lastReferer, 'User-Agent': _kUserAgent},
      );
      await proxy.start();
      _activeProxy = proxy;
      final localUrl = proxy.localUrl;
      debugPrint(
        'Kaori: mp4upload direct failed, falling back to proxy: '
        '$localUrl',
      );
      return localUrl;
    } catch (e) {
      debugPrint('Kaori: mp4upload proxy fallback failed: $e');
      return null;
    }
  }

  /// mp4upload URLs are time-limited and occasionally fail to demux.
  /// If the duration never appears within 12 seconds, re-extract a fresh
  /// URL from the embed page and reopen the video.
  Future<void> _watchMp4Upload() async {
    final player = _player;
    final embed = _lastEmbedUrl;
    final server = _activeServer;
    final id = _playbackId;
    if (player == null || embed == null || server == null) return;

    for (var i = 0; i < 24; i++) {
      if (!mounted || id != _playbackId) return;
      if (player.state.duration > Duration.zero) return;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    if (!mounted || id != _playbackId) return;
    if (player.state.duration > Duration.zero) return;

    debugPrint('Kaori: mp4upload stalled (no duration), re-extracting...');
    // If the watchdog's reopen already switched to the local proxy, the
    // video is (or is about to be) playing â€” nothing more to do here.
    if (_mp4FallbackUsed && _activeProxy != null) {
      debugPrint('Kaori: mp4upload fallback proxy already active');
      return;
    }
    try {
      // forceRefresh: the cached extraction is the same dead link â€” a fresh
      // network extraction is required for time-limited mp4upload URLs.
      final fresh = await _apiClient.extractVideoUrl(
        embed,
        server,
        forceRefresh: true,
      );
      if (!mounted || id != _playbackId || fresh == null) return;
      if (fresh == _lastVideoUrl) {
        debugPrint(
          'Kaori: mp4upload re-extracted the same dead URL, giving up',
        );
        return;
      }
      debugPrint('Kaori: mp4upload retry with fresh URL: $fresh');
      // The direct start already failed on this node (mpv's bundled TLS
      // rejects its handshake â€” it varies per CDN node/port). A fresh URL
      // lands on the same node, so retry through the local proxy, which
      // speaks Dart's BoringSSL and has been verified to connect to these
      // nodes in ~2s.
      final newId = ++_playbackId;
      final proxy = await _startMp4ProxyFallback(fresh);
      if (!mounted || newId != _playbackId || proxy == null) {
        if (proxy == null) {
          debugPrint('Kaori: mp4upload proxy retry failed, giving up');
        }
        return;
      }
      _mp4Direct = false;
      _mp4FallbackUsed = true;
      await _startNativePlayback(
        proxy,
        referer: embed,
        startPaused: !player.state.playing,
      );
    } catch (e) {
      debugPrint('Kaori: mp4upload re-extraction failed: $e');
    }
  }

  void _startWebViewExtraction(String embedUrl) {
    // InAppWebView extraction fallback only exists on mobile. On
    // desktop the HTTP extractors are the only path (and they cover
    // all supported servers).
    if (Platform.isWindows || Platform.isLinux) {
      if (mounted) {
        setState(() {
          _loading = false;
          _webViewNeeded = false;
          _error = 'No se pudo extraer el video de $_activeServer';
        });
      }
      return;
    }
    _extractorEmbedUrl = embedUrl;
    final isUpn = embedUrl.contains('uns.bio');
    // Current UPNShare player: NO &dl=1 (it breaks the resolve id);
    // the page calls /api/public/resolve and redirects to TurboEmbed,
    // whose playlist request the interceptor below captures.
    _extractorLoadUrl = embedUrl;
    // transfer.it rejects foreign referers/bot UAs: load it plain,
    // like Ukiku does (Ukiku passes its generated UA only).
    _extractorHeaders = embedUrl.contains('transfer.it')
        ? const {}
        : {
            'Referer': isUpn
                ? 'https://animeav1.uns.bio/'
                : 'https://animeav1.com/',
          };
    setState(() => _webViewNeeded = true);

    // (Extractor WebView is built in-tree, invisible but full-size.)

    final isTransfer = embedUrl.contains('transfer.it');
    int attempts = 0;
    _pollTimer = Timer.periodic(Duration(milliseconds: isTransfer ? 500 : 1000), (
      timer,
    ) async {
      attempts++;
      if (_extractionDone) {
        timer.cancel();
        return;
      }
      if (attempts > (isTransfer ? 30 : 15) || !mounted) {
        timer.cancel();
        if (mounted && !_extractionDone) {
          setState(() {
            _loading = false;
            _webViewNeeded = false;
            _error = 'No se pudo extraer el video de $_activeServer';
          });
        }
        return;
      }
      final controller = _extractorWebView;
      if (controller == null) return;
      try {
        // Click fallbacks (the same clicks are also injected on page
        // load, Ukiku-style setInterval): TransferIt throttled to 5s,
        // UPNShare every poll.
        if (embedUrl.contains('transfer.it')) {
          await controller.evaluateJavascript(
            source:
                'window.__kClick=window.__kClick||0;'
                'if(Date.now()-window.__kClick>2000){'
                'window.__kClick=Date.now();'
                'var el=document.getElementsByClassName("js-download")[0];'
                'if(el)el.click();}',
          );
        }
        if (embedUrl.contains('uns.bio')) {
          // TurboEmbed player (mapped via probe): its play control is
          // BUTTON.tvp-poster-play inside .netflix-play-button /
          // .tvp-preplay. Click THAT (full pointer sequence), not the
          // first [class*=play] overlay (ad float layer).
          await controller.evaluateJavascript(
            source:
                'var v=document.querySelector("video");'
                'if(v&&v.paused){v.muted=true;try{var p=v.play();if(p&&p.catch)p.catch(function(){});}catch(e){}}'
                'var b=document.querySelector("button.tvp-poster-play")||document.querySelector(".netflix-play-button")||document.querySelector(".tvp-preplay");'
                'if(b){var r=b.getBoundingClientRect();var cx=r.left+r.width/2,cy=r.top+r.height/2;["pointerdown","mousedown","pointerup","mouseup","click"].forEach(function(t){try{b.dispatchEvent(new MouseEvent(t,{bubbles:true,cancelable:true,view:window,clientX:cx,clientY:cy,screenX:cx,screenY:cy}));}catch(e){}});try{b.click();}catch(e){}}',
          );
          // Real tap via native MotionEvent (synthetic JS clicks
          // are untrusted and TurboEmbed ignores them).
          try {
            final center = await controller.evaluateJavascript(
              source:
                  '(function(){var b=document.querySelector("button.tvp-poster-play")||document.querySelector(".netflix-play-button")||document.querySelector(".tvp-preplay");if(!b)return "";var r=b.getBoundingClientRect();return (r.left+r.width/2)+","+(r.top+r.height/2);})()',
            );
            final parts = center?.toString().split(',') ?? const [];
            if (parts.length == 2) {
              final cx = double.tryParse(parts[0].trim());
              final cy = double.tryParse(parts[1].trim());
              if (cx != null && cy != null) {
                await const MethodChannel(
                  'com.kaori.yd/extractor_touch',
                ).invokeMethod<void>('tapAt', {'x': cx, 'y': cy});
              }
            }
          } catch (_) {}
          try {
            final probe = await controller.evaluateJavascript(
              source:
                  '(function(){var v=document.querySelector("video");'
                  'var all=document.querySelectorAll("[class*=play],button,[role=button],canvas");'
                  'var list=[];for(var i=0;i<Math.min(all.length,8);i++){list.push(all[i].tagName+"."+String(all[i].className||"").slice(0,40));}'
                  'return location.href+" | title="+document.title+'
                  '" | video="+(v?("src="+(v.src||"").slice(0,100)+" paused="+v.paused):"none")+'
                  '" | jw="+!!document.querySelector(".jwplayer")+" vis="+document.visibilityState+" hidden="+document.hidden+'
                  '" | els="+list.join(",");})()',
            );
            debugPrint('Kaori: WebView probe #$attempts: $probe');
          } catch (_) {}
        }
        final result = await controller.evaluateJavascript(
          source:
              '(function(){'
              'var entries=performance.getEntriesByType("resource");'
              'for(var i=entries.length-1;i>=0;i--){'
              'var n=entries[i].name;'
              'if(n.indexOf("api.mega.co.nz")>-1&&(n.indexOf("mp4")>-1||n.indexOf("/dl/")>-1))return n;'
              'if(n.indexOf(".m3u8")>-1||n.indexOf("/m3u8/")>-1)return n;'
              'if(n.indexOf(".mp4")>-1&&n.indexOf("mp4upload")<0&&n.indexOf(".mp4upload.")<0)return n;'
              'if(n.indexOf("/hls/")>-1||n.indexOf("/master")>-1)return n;'
              '}'
              'var v=document.querySelector("video");'
              'if(v&&v.src&&v.src.length>10&&v.src.indexOf("blob:")<0)return v.src;'
              'return"";})()',
        );
        final url =
            result?.toString().replaceAll('"', '').replaceAll("'", '') ?? '';
        debugPrint('Kaori: WebView poll #$attempts result: $url');
        if (url.isNotEmpty && url.startsWith('http') && mounted) {
          await _onExtractedUrl(url);
        }
      } catch (e) {
        debugPrint('Kaori: WebView poll error: $e');
      }
    });
  }

  Future<void> _onExtractedUrl(String url) async {
    if (_extractionDone || !mounted) return;
    _extractionDone = true;
    _pollTimer?.cancel();
    _extractorHeadless?.dispose();
    _extractorHeadless = null;
    setState(() => _webViewNeeded = false);
    await _startNativePlayback(url, referer: _extractorEmbedUrl);
  }

  /// Ukiku's capture rules (WebJS.listenResources): the direct link
  /// only exists as a network request, so capture it in the
  /// WebViewClient instead of relying on performance entries alone.
  bool _isCapturableUrl(String url) {
    final embed = _extractorEmbedUrl;
    if (embed.contains('transfer.it')) {
      return url.contains('api.mega.co.nz') &&
          (url.contains('mp4') || url.contains('/dl/'));
    }
    if (embed.contains('uns.bio')) {
      // TurboEmbed playlists are served as master.txt (HLS content).
      return url.contains('master.m3u8') ||
          url.contains('master.txt') ||
          url.contains('.m3u8') ||
          RegExp(r'^https?://\d+\.\d+\.\d+\.\d+.*\.mp4').hasMatch(url);
    }
    if (url.contains('.m3u8') ||
        url.contains('/m3u8/') ||
        url.contains('/master')) {
      return true;
    }
    if (url.contains('.mp4') && !url.contains('mp4upload')) return true;
    return false;
  }

  /// Ukiku injects its click loops when the page finishes loading.
  Future<void> _injectExtractorClicks(InAppWebViewController controller) async {
    try {
      if (_extractorEmbedUrl.contains('transfer.it')) {
        await controller.evaluateJavascript(
          source:
              "setInterval(function(){var el=document.getElementsByClassName('js-download')[0];if(el)el.click();},5000);",
        );
      } else if (_extractorEmbedUrl.contains('uns.bio')) {
        // TurboEmbed: click its poster play button (mapped via
        // probe) with a full pointer sequence so it fetches its
        // playlist, which the interceptor then captures.
        await controller.evaluateJavascript(
          source:
              "if(!window.__kOpenStub){window.__kOpenStub=1;window.open=function(){return{closed:false,close:function(){},focus:function(){}};};}setInterval(function(){var v=document.querySelector('video');if(v&&v.paused){v.muted=true;try{var p=v.play();if(p&&p.catch)p.catch(function(){});}catch(e){}}var b=document.querySelector('button.tvp-poster-play')||document.querySelector('.netflix-play-button')||document.querySelector('.tvp-preplay');if(b){var r=b.getBoundingClientRect();var cx=r.left+r.width/2,cy=r.top+r.height/2;['pointerdown','mousedown','pointerup','mouseup','click'].forEach(function(t){try{b.dispatchEvent(new MouseEvent(t,{bubbles:true,cancelable:true,view:window,clientX:cx,clientY:cy,screenX:cx,screenY:cy}));}catch(e){}});try{b.click();}catch(e){}}},1000);",
        );
      }
    } catch (_) {}
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _extractorWebView = null;
    _extractorHeadless?.dispose();
    _extractorHeadless = null;
  }

  // ---------------------------------------------------------------------------
  // Episode navigation & autoplay
  // ---------------------------------------------------------------------------

  int get _currentIndex =>
      _episodes.indexWhere((e) => e.number == _currentEpisode);

  bool get _hasPrevious => _currentIndex > 0;

  bool get _hasNext =>
      _currentIndex >= 0 && _currentIndex < _episodes.length - 1;

  void _goToPrevious() {
    if (!_hasPrevious) return;
    _loadAndPlay(episodeNumber: _episodes[_currentIndex - 1].number);
  }

  void _goToNext() {
    if (!_hasNext) return;
    _loadAndPlay(episodeNumber: _episodes[_currentIndex + 1].number);
  }

  void _onPlaybackCompleted() {
    debugPrint('Kaori: playback completed');
    // A stop() issued while a file was loading makes mpv report
    // end-of-file. Ignore that artifact so autoplay-next does not race
    // the load we just started.
    if (_lastStopAt != null &&
        DateTime.now().difference(_lastStopAt!) < const Duration(seconds: 3)) {
      debugPrint('Kaori: completed ignored (caused by our own stop)');
      return;
    }
    if (!_autoPlayNext || !_hasNext) return;
    _goToNext();
  }

  void _toggleAutoPlay() {
    setState(() => _autoPlayNext = !_autoPlayNext);
    unawaited(_settings.setAutoPlayNext(_autoPlayNext));
  }

  void _toggleAspectRatio() {
    setState(() {
      _aspectRatioMode = _aspectRatioMode == SettingsRepository.aspectRatioFill
          ? SettingsRepository.aspectRatioOriginal
          : SettingsRepository.aspectRatioFill;
    });
    debugPrint('Kaori: aspect -> $_aspectRatioMode fit=${_videoFit}');
    unawaited(_settings.setAspectRatio(_aspectRatioMode));
  }

  Future<void> _showServerSelector() async {
    final selected = await showModalBottomSheet<VideoSource>(
      context: context,
      backgroundColor: const Color(0xFF141414),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) {
        final subs = <VideoSource>[];
        final dubs = <VideoSource>[];
        for (final s in _sources) {
          (s.languageType == 'DUB' ? dubs : subs).add(s);
        }
        return SafeArea(
          child: ConstrainedBox(
            // Never taller than the screen: the sheet scrolls instead of
            // overflowing when there are many servers.
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(sheetContext).size.height * 0.7,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.dns_outlined,
                          size: 18,
                          color: Colors.white54,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Servidores',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (_activeServer != null)
                          Text(
                            '$_activeServer · $_langLabel',
                            style: const TextStyle(
                              color: Colors.white38,
                              fontSize: 12,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (subs.isNotEmpty)
                    _serverSection(
                      sheetContext,
                      'Subtitulado',
                      Icons.subtitles_outlined,
                      subs,
                    ),
                  if (dubs.isNotEmpty)
                    _serverSection(
                      sheetContext,
                      'Doblaje Latino',
                      Icons.record_voice_over_outlined,
                      dubs,
                    ),
                  if (subs.isEmpty && dubs.isEmpty)
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
                      child: Text(
                        'No hay servidores disponibles para este episodio',
                        style: TextStyle(color: Colors.white54),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
    if (selected == null || !mounted) return;

    // The same server name can exist in several languages (e.g. UPNShare
    // in SUB and DUB), so the sheet returns the source itself; matching by
    // name alone would always pick the first (SUB) entry.
    unawaited(_settings.setPreferredServer(selected.name));
    unawaited(_settings.setPreferredLanguage(selected.languageType));
    _manualServerPickAt = DateTime.now();
    // If this manual pick changes the anime's language vs what was
    // remembered, offer to save it for the whole anime afterwards.
    final langStore = AnimeLanguageStore.instance;
    await langStore.load();
    final rememberedLang = langStore.languageFor(widget.slug);
    await _playSource(selected);
    // Only ask when this anime actually offers BOTH languages: with
    // a single language there is nothing to choose between.
    final hasBothLanguages =
        _sources.any((s) => s.languageType == 'DUB') &&
        _sources.any((s) => s.languageType == 'SUB');
    if (mounted &&
        hasBothLanguages &&
        !langStore.dialogDismissed &&
        rememberedLang != selected.languageType) {
      final answer = await _showAnimeLanguageDialog(
        initial: false,
        chosenLang: selected.languageType,
      );
      if (answer != null) {
        if (answer.noShow) {
          await langStore.setDialogDismissed(true);
        }
        if (answer.lang != null) {
          await langStore.remember(
            widget.slug,
            answer.lang!,
            applyAll: answer.applyAll,
          );
        }
      }
    }
  }

  /// Minimal language picker: two big option cards (Español latino /
  /// Japonés subtitulado) + two quiet toggles. Initial mode saves the
  /// tapped language for this anime; manual mode highlights the
  /// current one (tapping it = only this once, tapping the other =
  /// save it). Returns null when closed without choosing.
  Future<({String? lang, bool applyAll, bool noShow})?>
  _showAnimeLanguageDialog({required bool initial, String? chosenLang}) async {
    var applyAll = false;
    var noShow = false;
    const lime = Color(0xFFC8F23A);
    const cyan = Color(0xFF22D3EE);

    Widget optionCard({
      required String badge,
      required String label,
      required String sub,
      required Color accent,
      required String lang,
      required VoidCallback onTap,
    }) {
      final selected = !initial && chosenLang == lang;
      return ClipPath(
        clipper: const ChamferClipper(tr: 12, bl: 10),
        child: Material(
          color: selected
              ? accent.withValues(alpha: 0.16)
              : const Color(0xFF1A2130),
          child: InkWell(
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 10),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: accent, width: 3),
                  left: BorderSide(
                    color: selected ? accent : Colors.transparent,
                    width: 3,
                  ),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    color: accent,
                    child: Text(
                      badge,
                      style: const TextStyle(
                        fontFamily: 'Rajdhani',
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.5,
                        color: Color(0xFF0B0F16),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    label,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    sub,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: Colors.white.withValues(alpha: 0.55),
                    ),
                  ),
                  if (selected) ...[
                    const SizedBox(height: 8),
                    const Icon(Icons.check, size: 16, color: lime),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    }

    Widget toggleRow(String label, bool value, ValueChanged<bool> onChanged) {
      return InkWell(
        onTap: () => onChanged(!value),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Row(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                width: 38,
                height: 21,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: value ? lime : const Color(0xFF2A3348),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: AnimatedAlign(
                  duration: const Duration(milliseconds: 160),
                  alignment: value
                      ? Alignment.centerRight
                      : Alignment.centerLeft,
                  child: Container(
                    width: 15,
                    height: 15,
                    decoration: BoxDecoration(
                      color: value ? const Color(0xFF0B0F16) : Colors.white70,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 13.5,
                    color: Colors.white.withValues(alpha: 0.85),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    void popWith(String? lang) {
      Navigator.pop(context, (lang: lang, applyAll: applyAll, noShow: noShow));
    }

    return showDialog<({String? lang, bool applyAll, bool noShow})>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(horizontal: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: ClipPath(
              clipper: const ChamferClipper(tr: 18, bl: 14),
              child: Container(
                color: const Color(0xFF11161F),
                padding: const EdgeInsets.fromLTRB(22, 22, 22, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const KaoriIcon(
                          KaoriIconKind.globe,
                          size: 26,
                          color: cyan,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                initial
                                    ? 'Seleccionar idioma'
                                    : 'Guardar idioma',
                                style: const TextStyle(
                                  fontFamily: 'Rajdhani',
                                  fontSize: 22,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                              Text(
                                initial
                                    ? '¿Cómo quieres verlo?'
                                    : 'Toca una opción para guardarla',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: Colors.white.withValues(alpha: 0.6),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: optionCard(
                            badge: 'ES',
                            label: 'Español latino',
                            sub: 'Audio en español',
                            accent: lime,
                            lang: 'DUB',
                            onTap: () => popWith(
                              initial || chosenLang != 'DUB' ? 'DUB' : null,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: optionCard(
                            badge: 'JP',
                            label: 'Japonés subtitulado',
                            sub: 'Audio original · subtítulos',
                            accent: cyan,
                            lang: 'SUB',
                            onTap: () => popWith(
                              initial || chosenLang != 'SUB' ? 'SUB' : null,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    toggleRow(
                      'Aplicar a todos los animes con doblaje',
                      applyAll,
                      (v) => setDialogState(() => applyAll = v),
                    ),
                    toggleRow(
                      'No mostrar otra vez',
                      noShow,
                      (v) => setDialogState(() => noShow = v),
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: () => popWith(null),
                        child: Text(
                          initial ? 'Ahora no' : 'Solo esta vez',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.65),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// One group of the server picker: subtitle or dub servers as chips, so it
  /// never overflows and stays readable on TV/desktop.
  Widget _serverSection(
    BuildContext sheetContext,
    String title,
    IconData icon,
    List<VideoSource> servers,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
          child: Row(
            children: [
              Icon(icon, size: 16, color: Colors.white54),
              const SizedBox(width: 6),
              Text(
                title,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final s in servers)
                ChoiceChip(
                  label: Text(s.name),
                  selected: _isActiveServer(s),
                  onSelected: (_) => Navigator.of(sheetContext).pop(s),
                  showCheckmark: false,
                  selectedColor: const Color(0xFF8B5CF6),
                  backgroundColor: const Color(0xFF2A2A2A),
                  side: BorderSide(
                    color: _isActiveServer(s)
                        ? Colors.transparent
                        : Colors.white24,
                  ),
                  labelStyle: TextStyle(
                    color: _isActiveServer(s) ? Colors.black87 : Colors.white,
                    fontWeight: _isActiveServer(s)
                        ? FontWeight.w600
                        : FontWeight.normal,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// Normalizes a server name for matching ('HLS' is Zilla's old label).
  String _normServerName(String? n) {
    final v = (n ?? '').toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    return v == 'HLS' ? 'ZILLA' : v;
  }

  /// Finds the source in this episode matching a room-announced server
  /// (exact embed URL first, then name+language, then name alone).
  VideoSource? _findMatchingSource({
    String? server,
    String? lang,
    String? serverUrl,
  }) {
    if (serverUrl != null && serverUrl.isNotEmpty) {
      for (final s in _sources) {
        if (s.playerUrl == serverUrl) return s;
      }
    }
    if (server == null || server.isEmpty) return null;
    final want = _normServerName(server);
    if (lang != null && lang.isNotEmpty) {
      for (final s in _sources) {
        if (_normServerName(s.name) == want && s.languageType == lang) {
          return s;
        }
      }
    }
    for (final s in _sources) {
      if (_normServerName(s.name) == want) return s;
    }
    return null;
  }

  /// Announces (presence) and — for the host with following enabled —
  /// broadcasts the server now actually playing, so guests join/follow
  /// onto the same one.
  void _announceRoomServer() {
    final room = _syncRoom;
    if (room == null || !room.joined) return;
    final embed = _lastEmbedUrl;
    final cleanEmbed = embed == null
        ? null
        : Uri.tryParse(embed)?.replace(fragment: '').toString();
    unawaited(
      room.setPresenceState(
        slug: widget.slug,
        episode: _currentEpisode,
        state: 'playing',
        server: _activeServer,
        serverLang: _activeLang,
        serverUrl: cleanEmbed,
      ),
    );
    if (room.isHost && room.followServer && _activeServer != null) {
      unawaited(
        room.sendSync(
          'server-switch',
          positionMs: _player?.state.position.inMilliseconds ?? 0,
          playing: _player?.state.playing ?? false,
          extra: {
            'server': _activeServer,
            'serverLang': _activeLang,
            'serverUrl': cleanEmbed,
            'slug': widget.slug,
            'episode': _currentEpisode,
            'follow': true,
          },
        ),
      );
    }
  }

  /// Guest side of server following: if the host (presence or a
  /// 'server-switch' event) is on another server for THIS episode and
  /// following is on, switch onto it at the current position, keeping
  /// the playing/paused state. Debounced; manual guest picks win for
  /// a minute.
  Future<void> _maybeFollowHostServer({
    String? server,
    String? lang,
    String? serverUrl,
  }) async {
    final room = _syncRoom;
    if (room == null || !room.joined || room.isHost) return;
    if (!room.hostFollowServer) return;
    if (_playbackInFlight || !_startVerified) return;
    final host = room.hostParticipant;
    if (host == null) return;
    if (host.slug != widget.slug || host.episode != _currentEpisode) return;
    final manualAt = _manualServerPickAt;
    if (manualAt != null &&
        DateTime.now().difference(manualAt) < const Duration(seconds: 60)) {
      return;
    }
    final target = _findMatchingSource(
      server: server ?? host.server,
      lang: lang ?? host.serverLang,
      serverUrl: serverUrl ?? host.serverUrl,
    );
    if (target == null || _isActiveServer(target)) return;
    final now = DateTime.now();
    final last = _lastGuestServerSwitch;
    if (last != null && now.difference(last) < const Duration(seconds: 10)) {
      return;
    }
    final player = _player;
    if (player == null) return;
    _lastGuestServerSwitch = now;
    final pos = player.state.position;
    final wasPlaying = player.state.playing;
    debugPrint(
      'Kaori: following host server -> ${target.name}/${target.languageType} '
      'at ${pos.inSeconds}s (wasPlaying=$wasPlaying)',
    );
    await _playSource(
      target,
      alternatives: _sources,
      lockSource: true,
      startPositionMs: pos.inMilliseconds,
      startPaused: !wasPlaying,
    );
  }

  /// True when the source is the one currently active. Language matters:
  /// two sources can share a name (UPNShare SUB vs UPNShare DUB).
  bool _isActiveServer(VideoSource s) =>
      s.name == _activeServer &&
      (s.languageType == _activeLang || _activeLang == null);

  Future<void> _seekBy(Duration offset) async {
    final player = _player;
    if (player == null) return;
    final dur = player.state.duration;
    var target = player.state.position + offset;
    if (dur > Duration.zero && target >= dur - const Duration(seconds: 1)) {
      target = dur - const Duration(seconds: 1);
    }
    if (target < Duration.zero) target = Duration.zero;
    await player.seek(target);
  }

  // ---------------------------------------------------------------------------
  // Ver juntos (sync room): shared playback + chat + optional call
  // ---------------------------------------------------------------------------

  void _initSyncRoom() {
    final name = AccountService.instance.currentUsername ?? 'Invitado';
    // Shared controller: the room (chat/call/presence) survives leaving
    // the player; this page only binds playback sync while it is alive.
    final room = SyncRoomController.shared;
    _roomBinding = room.beginPlayerBinding();
    room.setLocalName(name);
    room.onRemoteSync = _applyRemoteSync;
    room.onForceSync = _forceSyncToRemote;
    room.onRequestVertical = () {
      if (!mounted || _isDesktop || !_mobileFullscreen) return;
      _mobileFullscreen = false;
      _uiPortraitApplied = false;
      _applyOrientations();
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      if (mounted) setState(() {});
    };
    room.onRequestFullscreen = () {
      if (!mounted || _isDesktop || _mobileFullscreen) return;
      unawaited(_togglePlayerFullscreen());
    };
    room.returnToFullscreen.addListener(_onReturnToFullscreen);
    room.addListener(_onRoomChanged);
    room.call.addListener(_onRoomChanged);
    room.onNotice = (message) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    };
    _syncRoom = room;
    room.setPlayerActive(true, binding: _roomBinding);
    if (room.joined && _sideCams) {
      room.setPlayerOwnsCameras(true, binding: _roomBinding);
    }
    unawaited(
      room.setPresenceState(
        slug: widget.slug,
        episode: widget.episodeNumber,
        state: 'playing',
      ),
    );
    // BOTH roles heartbeat their state: the host needs the guest's
    // position (their progress-bar marker + pause-on-disconnect), and
    // the guest needs the host's.
    _syncHeartbeat = Timer.periodic(const Duration(seconds: 5), (_) {
      final player = _player;
      if (room.joined && player != null) {
        unawaited(
          room.sendSync(
            'state',
            positionMs: player.state.position.inMilliseconds,
            playing: player.state.playing,
          ),
        );
      }
    });
    // No automatic sync: this watchdog only drives the manual
    // "Esperar a {name}" flow. If I'm >10s AHEAD of the other person,
    // the overlay shows the wait button; once tapped, I stay paused
    // until their projected position reaches my minute, then resume.
    _syncWatchdog = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !room.joined) return;
      final player = _player;
      if (player == null) return;
      // Guest server following (presence-driven; debounced inside).
      unawaited(_maybeFollowHostServer());
      final otherId = room.otherUserId;
      if (_waitingForOther) {
        if (otherId == null) return;
        final projected = room.projectedPositionMsFor(otherId);
        if (projected != null &&
            projected >= _waitTargetPos.inMilliseconds - 1000) {
          _waitingForOther = false;
          _showWaitButton = false;
          unawaited(player.play());
          if (mounted) setState(() {});
        }
        return;
      }
      if (otherId == null) {
        if (_showWaitButton) {
          _showWaitButton = false;
          if (mounted) setState(() {});
        }
        return;
      }
      final st = room.stateFor(otherId);
      if (st == null) return;
      // Stale remote state (they disconnected): projection would run
      // away, so only trust fresh states for the drift check.
      if (DateTime.now().difference(st.receivedAt) >
          const Duration(seconds: 15)) {
        if (_showWaitButton) {
          _showWaitButton = false;
          if (mounted) setState(() {});
        }
        return;
      }
      final projected = room.projectedPositionMsFor(otherId) ?? st.positionMs;
      final aheadMs = player.state.position.inMilliseconds - projected;
      // Only while THEY are playing too: if they are paused at minute
      // 0 (still loading), "ahead" is meaningless and no button shows.
      final show =
          player.state.playing &&
          st.playing &&
          aheadMs > _waitMarginSecs * 1000;
      if (show != _showWaitButton) {
        _showWaitButton = show;
        if (mounted) setState(() {});
      }
    });
    final pending = SyncRoomController.pendingJoinCode;
    if (pending != null) {
      SyncRoomController.pendingJoinCode = null;
      _pendingStartPositionMs = SyncRoomController.pendingJoinPositionMs;
      _pendingStartPlaying = SyncRoomController.pendingJoinPlaying;
      SyncRoomController.pendingJoinPositionMs = null;
      SyncRoomController.pendingJoinPlaying = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(
          room.joinRoom(
            pending,
            slug: widget.slug,
            episode: widget.episodeNumber,
          ),
        );
      });
    }
  }

  void _onSyncPlayingChanged(bool playing) {
    final previous = _lastSyncPlaying;
    _lastSyncPlaying = playing;
    if (widget.filePath != null) return; // local file: never broadcast
    final room = _syncRoom;
    final player = _player;
    if (room == null || player == null || !room.joined) return;
    if (_applyingRemoteSync || previous == playing) return;
    if (playing && room.syncedPaused && !room.isHost) {
      // After a Sincronizar pause, only the HOST may resume playback.
      unawaited(player.pause());
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(content: Text('Espera a que el anfitrión reanude')),
          );
      }
      return;
    }
    if (playing && room.isHost) {
      // The host giving the order consumes the guest-ready handshake
      // and lifts a Sincronizar pause on BOTH devices.
      room.clearGuestReady();
      if (room.syncedPaused) room.setSyncedPaused(false);
    }
    unawaited(
      room.sendSync(
        playing ? 'play' : 'pause',
        positionMs: player.state.position.inMilliseconds,
        playing: playing,
      ),
    );
  }

  void _onSyncPositionChanged(Duration pos) {
    final now = DateTime.now();
    final lastPos = _lastSyncPos;
    final lastAt = _lastSyncPosAt;
    _lastSyncPos = pos;
    _lastSyncPosAt = now;
    final room = _syncRoom;
    final player = _player;
    if (room == null || player == null || !room.joined) return;
    if (_applyingRemoteSync || lastPos == null || lastAt == null) return;
    final expected =
        lastPos +
        Duration(
          milliseconds: player.state.playing
              ? now.difference(lastAt).inMilliseconds
              : 0,
        );
    // Loose on purpose: poor-internet devices buffer/seek slowly, and
    // broadcasting every small drift made guests seek-storm (frozen
    // frames). Only genuine seeks (>8s off) are announced.
    if ((pos - expected).abs() > const Duration(milliseconds: 8000)) {
      _syncSeekDebounce?.cancel();
      _syncSeekDebounce = Timer(const Duration(milliseconds: 600), () {
        if (_applyingRemoteSync || !room.joined) return;
        unawaited(
          room.sendSync(
            'seek',
            positionMs: pos.inMilliseconds,
            playing: player.state.playing,
          ),
        );
      });
    }
  }

  Future<void> _applyRemoteSync(Map<String, dynamic> event) async {
    if (widget.filePath != null) return; // local file: ignore room control
    final player = _player;
    if (player == null) return;
    if (event['action'] == 'state-request') {
      final room = _syncRoom;
      if (room != null && room.isHost) {
        unawaited(
          room.sendSync(
            'state',
            positionMs: player.state.position.inMilliseconds,
            playing: player.state.playing,
          ),
        );
      }
      return;
    }
    if (event['action'] == 'suggest') {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('Te sugieren: ${event['title'] ?? 'un anime'}'),
            ),
          );
      }
      return;
    }
    debugPrint(
      'Kaori: sync action=${event['action']} '
      'pos=${event['positionMs']} playing=${event['playing']}',
    );
    if (event['action'] == 'audio-shift') {
      final secs = (event['seconds'] as num?)?.toDouble() ?? 0;
      unawaited(
        _player?.setAudioDelay(Duration(milliseconds: (secs * 1000).round())),
      );
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text('Audio movido ${secs}s')));
      }
      return;
    }
    if (event['action'] == 'call-reject' && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Llamada rechazada')));
      return;
    }
    if (event['action'] == 'server-switch') {
      // Host changed (or reaffirmed) their server: follow it now when
      // enabled. Event fields win over presence (which may lag).
      if (event['follow'] == false) return;
      unawaited(
        _maybeFollowHostServer(
          server: event['server'] as String?,
          lang: event['serverLang'] as String?,
          serverUrl: event['serverUrl'] as String?,
        ),
      );
      return;
    }
    if (event['action'] == 'force-episode') {
      // Host forced the episode switch (optional host action).
      final room = _syncRoom;
      final slug = event['slug'] as String?;
      final ep = (event['episode'] as num?)?.toInt();
      if (room != null &&
          room.joined &&
          mounted &&
          slug != null &&
          ep != null &&
          !(slug == widget.slug && ep == _currentEpisode)) {
        SyncRoomController.pendingJoinCode = room.code;
        SyncRoomController.pendingJoinName = room.localName;
        SyncRoomController.pendingJoinPositionMs = room.projectedHostPositionMs;
        SyncRoomController.pendingJoinPlaying = room.lastHostPlaying;
        Navigator.pushReplacementNamed(context, '/anime/$slug/episode/$ep');
      }
      return;
    }
    if (event['action'] == 'ready') {
      // Guest finished loading and waits for the host's play order.
      // (room.guestReady already gates this to the SAME episode.)
      final room = _syncRoom;
      if (room != null && room.isHost && room.guestReady && mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(content: Text('El invitado está listo ✓')),
          );
      }
      return;
    }
    // While startup is unverified (loading / first frames), SEEKING is
    // what froze guests on a single frame: mpv restarts the demuxer and
    // the surface stops advancing while position keeps counting. Queue
    // the latest event and apply it once playback is established.
    if (!_startVerified || player.state.duration <= Duration.zero) {
      _queuedRemoteSync = event;
      return;
    }
    await _applyRemoteSyncNow(event);
  }

  /// Loose sync by design: play/pause are cheap and always applied;
  /// seeks are expensive HLS demux restarts, so position is only forced
  /// when drift is LARGE (>10s) and at most once every 15s from
  /// heartbeats. Explicit host seeks (>2.5s off) always apply. On a
  /// poor-internet device a few seconds of drift is fine — a frozen
  /// picture from seek-storms is not.
  Future<void> _applyRemoteSyncNow(Map<String, dynamic> event) async {
    final player = _player;
    if (player == null || !mounted) return;
    final action = event['action'] as String? ?? 'state';
    final posMs = (event['positionMs'] as num?)?.toInt() ?? 0;
    if (action == 'ready') return; // handled in _applyRemoteSync
    // NO automatic sync: remote pause/seek/state never moves my
    // playhead. The only automatic action is the host's explicit PLAY
    // order starting a paused guest (the gate). Catching up is manual
    // via the "Esperar a {name}" button / Sincronizar.
    // Only the CURRENT host's play order may start me: after a
    // /seranfitrión takeover the ex-host is a guest, and their play
    // presses must no longer drive the new host (and vice versa the
    // new host's play now drives the ex-host).
    if (action == 'play') {
      final room = _syncRoom;
      final senderId = event['senderId'] as String?;
      final hostId = room?.hostParticipant?.id;
      if (room != null &&
          room.joined &&
          hostId != null &&
          senderId != null &&
          senderId != room.localUserId &&
          senderId != hostId) {
        debugPrint('Kaori: ignoring play from non-host $senderId');
        return;
      }
    }
    _applyingRemoteSync = true;
    try {
      switch (action) {
        case 'sync-pause':
          // Sincronizar: jump to the presser's minute and pause HERE.
          // Resuming is the host's job alone (see _onSyncPlayingChanged).
          _syncRoom?.setSyncedPaused(true);
          await player.seek(Duration(milliseconds: posMs));
          await player.pause();
        case 'play':
          // Host's play order starts a PAUSED guest (the gate) and
          // lifts a Sincronizar pause. If I'm already playing, nothing
          // changes (no seek, no re-lock) — reconnects must not
          // teleport me to the host's minute.
          _syncRoom?.setSyncedPaused(false);
          if (!player.state.playing) {
            _lockGuestControls();
            await player.play();
          }
        case 'pause':
          break; // no auto-pause (manual Esperar flow instead)
        case 'seek':
          break; // no auto-seek (manual Sincronizar/Esperar instead)
        case 'call-hangup':
          // The other person hung up the call: end mine too (mic/cam
          // off, no re-broadcast).
          await _syncRoom?.hangUpCall(notifyPeers: false);
        case 'volume':
          // Host volume order: only the current host may drive it.
          final roomV = _syncRoom;
          final senderV = event['senderId'] as String?;
          final hostV = roomV?.hostParticipant?.id;
          final vol = (event['volume'] as num?)?.toDouble();
          if (roomV != null &&
              vol != null &&
              senderV != null &&
              senderV == hostV &&
              senderV != roomV.localUserId) {
            _volume = vol.clamp(0.0, 100.0);
            await player.setVolume(_volume);
          }
        default: // 'state' heartbeat: no auto play/pause/seek.
          break;
      }
    } catch (e) {
      debugPrint('Kaori: remote sync apply failed -> $e');
    } finally {
      Future<void>.delayed(const Duration(milliseconds: 800), () {
        _applyingRemoteSync = false;
      });
    }
  }

  /// "Esperar a {name}" button: pause here until the other person
  /// reaches my minute (the watchdog resumes automatically). Tapping
  /// again cancels the wait and resumes immediately.
  Future<void> _onWaitButtonTap() async {
    final player = _player;
    if (player == null) return;
    if (_waitingForOther) {
      _waitingForOther = false;
      _showWaitButton = false;
      await player.play();
    } else {
      _waitTargetPos = player.state.position;
      _waitingForOther = true;
      _showWaitButton = false;
      await player.pause();
    }
    if (mounted) setState(() {});
  }

  /// Other participants' latest sync snapshots for the host's
  /// overlay; the overlay extrapolates them to "now" every tick so
  /// the times move in real time between room heartbeats.
  List<({String name, int positionMs, bool playing, DateTime receivedAt})>?
  _remoteTimesList() {
    final room = _syncRoom;
    if (room == null || !room.joined) return null;
    final list =
        <({String name, int positionMs, bool playing, DateTime receivedAt})>[];
    for (final p in room.participants) {
      if (p.id == room.localUserId) continue;
      final st = room.stateFor(p.id);
      if (st == null) continue;
      list.add((
        name: room.nameFor(p.id),
        positionMs: st.positionMs,
        playing: st.playing,
        receivedAt: st.receivedAt,
      ));
    }
    return list.isEmpty ? null : list;
  }

  /// "Sincronizar" button: EVERYONE pauses at the presser's current
  /// minute (the other side seeks there and pauses too). Playback only
  /// resumes when the HOST presses play (see _onSyncPlayingChanged).
  Future<void> _forceSyncToRemote() async {
    final player = _player;
    final room = _syncRoom;
    if (player == null || room == null || !room.joined) return;
    final posMs = player.state.position.inMilliseconds;
    room.setSyncedPaused(true);
    _waitingForOther = false;
    _showWaitButton = false;
    await room.sendSync('sync-pause', positionMs: posMs, playing: false);
    await player.pause();
    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('Sincronizado: ambos en pausa en tu minuto'),
          ),
        );
    }
  }

  /// Download button (next to the server selector): asks before
  /// downloading this episode. UI only for now — the download
  /// engine arrives in a later build.
  Future<void> _confirmDownloadEpisode() async {
    final lang = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Descargar episodio'),
        content: const Text(
          '¿Deseas descargar este episodio?\nElige el idioma:',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'SUB'),
            child: const Text('Japonés subtitulado'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'DUB'),
            child: const Text('Español latino'),
          ),
        ],
      ),
    );
    if (lang == null || !mounted) return;
    await DownloadService.instance.enqueue(
      slug: widget.slug,
      title: _mediaTitle.isNotEmpty ? _mediaTitle : widget.slug,
      episode: _currentEpisode,
      coverUrl: _animeCoverUrl,
      languageType: lang,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text(
            'Episodio en la cola de descarga (Ajustes → Descargas).',
          ),
        ),
      );
  }

  /// ⇄ button: jump to the NEXT server of this episode at the exact
  /// same position (the audio-desync fix the tips recommend, and the
  /// quick way off a slow/dead server). Cycles ONLY within the
  /// current language — it never jumps to another language. Keeps
  /// play/pause state. As the host, guests follow via server-switch.
  Future<void> _switchToNextServer() async {
    if (_playbackInFlight || _sources.isEmpty) return;
    final player = _player;
    if (player == null) return;
    final active = _findMatchingSource(
      server: _activeServer,
      lang: _activeLang,
      serverUrl: _lastEmbedUrl,
    );
    final lang = _activeLang ?? active?.languageType;
    final sameLang = lang == null
        ? _sources
        : _sources.where((s) => s.languageType == lang).toList();
    if (sameLang.isEmpty) return;
    final activeIndex = active == null ? -1 : sameLang.indexOf(active);
    final next = sameLang[(activeIndex + 1) % sameLang.length];
    if (identical(next, active)) return;
    final pos = player.state.position;
    final wasPlaying = player.state.playing;
    _manualServerPickAt = DateTime.now();
    debugPrint(
      'Kaori: switch server -> ${next.name}/${next.languageType} '
      'at ${pos.inSeconds}s',
    );
    await _playSource(
      next,
      alternatives: _sources,
      startPositionMs: pos.inMilliseconds,
      startPaused: !wasPlaying,
    );
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Servidor: ${next.name} · ${next.languageType}'),
          ),
        );
    }
  }

  /// Shows the first-time player guide once playback is verified. In a
  /// room, the other side gets a bell notice that I'm new/in the guide.
  Future<void> _maybeShowPlayerTutorial() async {
    if (_tutorialCheckDone) return;
    _tutorialCheckDone = true;
    final done = await SettingsRepository().getPlayerTutorialDone();
    if (done || !mounted) return;
    setState(() {
      _showPlayerTutorial = true;
      _tutorialStep = 0;
    });
    _notifyRoomTutorial('start');
  }

  void _notifyRoomTutorial(String state) {
    final room = _syncRoom;
    if (room == null || !room.joined) return;
    unawaited(
      room.sendSync(
        'player-tutorial',
        positionMs: 0,
        playing: false,
        extra: {'state': state, 'name': room.localName},
      ),
    );
  }

  Future<void> _finishPlayerTutorial({required bool skipped}) async {
    await SettingsRepository().setPlayerTutorialDone(true);
    if (!mounted) return;
    setState(() => _showPlayerTutorial = false);
    _notifyRoomTutorial(skipped ? 'skip' : 'done');
  }

  /// First-time coach card over the video (skippable, 4 short steps).
  Widget _buildPlayerTutorial() {
    final step = _tutorialSteps[_tutorialStep];
    final isLast = _tutorialStep == _tutorialSteps.length - 1;
    return Positioned.fill(
      child: Container(
        color: Colors.black.withValues(alpha: 0.66),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: ClipPath(
                clipper: const ChamferClipper(tr: 16, bl: 12),
                child: Container(
                  color: const Color(0xFF131926),
                  padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'GUÍA RÁPIDA · ${_tutorialStep + 1}/${_tutorialSteps.length}',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 2,
                          color: Color(0xFF7FD7FF),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Icon(step.$1, size: 44, color: Colors.white),
                      const SizedBox(height: 12),
                      Text(
                        step.$2,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontFamily: 'Rajdhani',
                          fontSize: 24,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        step.$3,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.4,
                          color: Colors.white.withValues(alpha: 0.82),
                        ),
                      ),
                      const SizedBox(height: 18),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          for (var i = 0; i < _tutorialSteps.length; i++)
                            Container(
                              width: i == _tutorialStep ? 22 : 8,
                              height: 6,
                              margin: EdgeInsets.symmetric(
                                horizontal: i == 0 ? 0 : 4,
                              ),
                              decoration: BoxDecoration(
                                color: i == _tutorialStep
                                    ? const Color(0xFFC8F23A)
                                    : Colors.white24,
                                borderRadius: BorderRadius.circular(3),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          TextButton(
                            onPressed: () =>
                                _finishPlayerTutorial(skipped: true),
                            child: const Text(
                              'Omitir',
                              style: TextStyle(color: Colors.white70),
                            ),
                          ),
                          const Spacer(),
                          FilledButton(
                            onPressed: () {
                              if (isLast) {
                                _finishPlayerTutorial(skipped: false);
                              } else {
                                setState(() => _tutorialStep++);
                              }
                            },
                            child: Text(isLast ? '¡Entendido!' : 'Siguiente'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Optional landscape side-cameras mode: player shrinks left, both
  /// cameras stack on the right edge so they never cover the video.
  void _toggleSideCams() {
    final room = _syncRoom;
    if (room == null || !room.joined) return;
    setState(() => _sideCams = !_sideCams);
    room.setPlayerOwnsCameras(_sideCams, binding: _roomBinding);
  }

  void _lockGuestControls() {
    final room = _syncRoom;
    if (room == null || room.isHost || !room.joined) return;
    _controlsLocked = true;
    if (mounted) setState(() {});
    _controlLockTimer?.cancel();
    _controlLockTimer = Timer(const Duration(seconds: 3), () {
      _controlsLocked = false;
      if (mounted) setState(() {});
    });
  }

  /// Overlay fullscreen button: desktop toggles the window; mobile
  /// toggles immersive landscape vs windowed (all orientations + bars).
  Future<void> _togglePlayerFullscreen() async {
    if (_isDesktop) {
      _toggleFullscreen();
      return;
    }
    _mobileFullscreen = !_mobileFullscreen;
    if (_mobileFullscreen) {
      // Fullscreen = horizontal immersive.
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      // Windowed = vertical (room chat below the video).
      _applyOrientations();
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    _applyBarStyle();
    if (mounted) setState(() {});
  }

  /// Right-edge camera column for side-cams mode (remote + local).
  Widget _buildSideCamsColumn() {
    final room = _syncRoom!;
    final otherId = room.otherUserId;
    final remoteRenderer =
        (!_hideRemoteTile && room.callReady && otherId != null)
        ? room.call.remoteRendererFor(otherId)
        : null;

    // Small corner toggles that live INSIDE each tile (no floating
    // mic/cam buttons in this mode, and they never cover much).
    Widget cornerBtn(IconData icon, bool active, VoidCallback onTap) {
      return Container(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: active
              ? const Color(0xFF00E5FF)
              : Colors.black.withValues(alpha: 0.55),
        ),
        child: IconButton(
          padding: const EdgeInsets.all(5),
          constraints: const BoxConstraints(),
          iconSize: 15,
          icon: Icon(
            icon,
            color: active ? const Color(0xFF00222B) : Colors.white,
          ),
          onPressed: onTap,
        ),
      );
    }

    Widget tile({
      required RTCVideoRenderer? renderer,
      required String label,
      bool mirror = false,
      List<Widget> actions = const [],
    }) {
      return Expanded(
        child: ColoredBox(
          color: const Color(0xFF0A0F1E),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (renderer != null)
                RTCVideoView(
                  renderer,
                  mirror: mirror,
                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                )
              else
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.person_outline,
                        size: 30,
                        color: Colors.white38,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        label,
                        style: const TextStyle(
                          fontSize: 11,
                          color: Colors.white54,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              Positioned(
                left: 0,
                bottom: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  color: Colors.black.withValues(alpha: 0.65),
                  child: Text(
                    label,
                    style: const TextStyle(fontSize: 10, color: Colors.white),
                  ),
                ),
              ),
              if (actions.isNotEmpty)
                Positioned(
                  right: 6,
                  bottom: 6,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final a in actions) ...[a, const SizedBox(width: 6)],
                    ],
                  ),
                ),
            ],
          ),
        ),
      );
    }

    final otherName = room.participants
        .where((p) => p.id == otherId)
        .firstOrNull
        ?.name;
    return ColoredBox(
      color: const Color(0xFF05070D),
      child: Column(
        children: [
          // Incoming/outgoing call controls live here in side mode.
          if (room.incomingCall != null)
            Container(
              width: double.infinity,
              color: const Color(0xFF1A2338),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '${room.incomingCall!.fromName} (${room.incomingCall!.kind})',
                    style: const TextStyle(fontSize: 12),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () => room.acceptCall(),
                          icon: const Icon(Icons.call, size: 15),
                          label: const Text('Contestar'),
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF2E7D32),
                            padding: EdgeInsets.zero,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => room.rejectCall(),
                          icon: const Icon(Icons.call_end, size: 15),
                          label: const Text('Rechazar'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFFFF5252),
                            side: const BorderSide(color: Color(0xFFFF5252)),
                            padding: EdgeInsets.zero,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            )
          else if (room.outgoingRing)
            Container(
              width: double.infinity,
              color: const Color(0xFF1A2338),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Llamando…',
                      style: TextStyle(fontSize: 12, color: Colors.amber),
                    ),
                  ),
                  TextButton(
                    onPressed: () => room.cancelOutgoingCall(),
                    style: TextButton.styleFrom(
                      foregroundColor: const Color(0xFFFF5252),
                      padding: EdgeInsets.zero,
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('Cancelar'),
                  ),
                ],
              ),
            ),
          tile(
            renderer: remoteRenderer,
            label: otherName ?? 'La otra persona',
            actions: [
              cornerBtn(
                _hideRemoteTile
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                _hideRemoteTile,
                () => setState(() => _hideRemoteTile = !_hideRemoteTile),
              ),
            ],
          ),
          const Divider(height: 1, color: Colors.white12),
          tile(
            renderer: room.camOn ? room.call.localRenderer : null,
            label: 'Tú',
            mirror: true,
            actions: [
              cornerBtn(
                room.micOn ? Icons.mic : Icons.mic_off,
                room.micOn,
                () => room.setMic(!room.micOn),
              ),
              cornerBtn(
                room.camOn ? Icons.videocam : Icons.videocam_off,
                room.camOn,
                () => room.setCam(!room.camOn),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _openSyncRoomPanel() {
    final room = _syncRoom;
    if (room == null) return;
    showDialog<void>(
      context: context,
      builder: (_) => SyncRoomPanel(
        controller: room,
        slug: widget.slug,
        episode: widget.episodeNumber,
        onGoToHostEpisode: () {
          Navigator.of(context).pop();
          _goToHostEpisodeFromRoom();
        },
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Keyboard shortcuts (desktop) / D-pad (TV)
  // ---------------------------------------------------------------------------

  Future<void> _togglePlay() async {
    if (_controlsLocked) return;
    final p = _player;
    if (p == null) return;
    if (p.state.playing) {
      await p.pause();
    } else {
      await p.play();
    }
  }

  void _onPlayPauseShortcut() {
    // Space/Enter pressed while a control button has focus (D-pad
    // navigation): select that control instead of toggling playback.
    if (!_shortcutsOwnFocus) {
      _activateFocused();
      return;
    }
    _overlayKey.currentState?.show();
    unawaited(_togglePlay());
  }

  /// Game controller A / D-pad center. With focus on the page root: toggle
  /// playback. With focus on a control (D-pad navigation): activate it.
  void _onGamepadActivate() {
    if (_shortcutsOwnFocus) {
      _overlayKey.currentState?.show();
      unawaited(_togglePlay());
      return;
    }
    _activateFocused();
  }

  void _activateFocused() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx != null && ctx.mounted) {
      // Buttons register ActivateIntent handlers; invoking from the focused
      // node's own context reaches them.
      Actions.maybeInvoke(ctx, const ActivateIntent());
    }
  }

  void _onSeekShortcut(Duration offset) {
    if (!_shortcutsOwnFocus) return;
    _overlayKey.currentState?.show();
    unawaited(_seekBy(offset));
  }

  double _volume = 100;
  Timer? _volumeBroadcastTimer;

  Future<void> _setVolumeFromUi(double v) async {
    final p = _player;
    if (p == null) return;
    _volume = v.clamp(0.0, 100.0);
    await p.setVolume(_volume);
    final room = _syncRoom;
    // The host drives everyone's volume in the room (throttled).
    if (room != null && room.joined && room.isHost) {
      _volumeBroadcastTimer?.cancel();
      _volumeBroadcastTimer = Timer(const Duration(milliseconds: 200), () {
        unawaited(
          room.sendSync(
            'volume',
            positionMs: 0,
            playing: false,
            extra: {'volume': _volume},
          ),
        );
      });
    }
  }

  Future<void> _changeVolume(double delta) async {
    final p = _player;
    if (p == null) return;
    await _setVolumeFromUi((p.state.volume + delta).clamp(0.0, 100.0));
  }

  void _onVolumeShortcut(double delta) {
    if (!_shortcutsOwnFocus) return;
    unawaited(_changeVolume(delta));
  }

  Future<void> _toggleMute() async {
    try {
      await _player?.toggleMute();
    } catch (e) {
      debugPrint('Kaori: mute toggle failed: $e');
    }
  }

  void _onMuteShortcut() {
    if (!_shortcutsOwnFocus) return;
    unawaited(_toggleMute());
  }

  /// Arrow keys: seek / volume on desktop (and with a mouse), D-pad
  /// navigation on TV. Handled here (not via CallbackShortcuts) so TV mode
  /// can let the arrows fall through to focus traversal.
  KeyEventResult _onArrowKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final isArrow =
        key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown;
    if (!isArrow) return KeyEventResult.ignored;

    // Focus on the progress bar: left/right jump in large steps (30s), up/
    // down fall through to focus traversal. This is the TV way of seeking.
    if (_overlayKey.currentState?.progressSliderFocused ?? false) {
      switch (key) {
        case LogicalKeyboardKey.arrowLeft:
          _overlayKey.currentState?.show();
          unawaited(_seekBy(const Duration(seconds: -30)));
          return KeyEventResult.handled;
        case LogicalKeyboardKey.arrowRight:
          _overlayKey.currentState?.show();
          unawaited(_seekBy(const Duration(seconds: 30)));
          return KeyEventResult.handled;
        default:
          return KeyEventResult.ignored;
      }
    }

    if (_tvMode) {
      // TV: arrows drive focus navigation. The only special case is the
      // first press with the page root focused and the controls hidden:
      // it reveals the bar (and focuses play/pause), so the next press
      // navigates it.
      if (_shortcutsOwnFocus &&
          !(_overlayKey.currentState?.isVisible ?? false)) {
        _overlayKey.currentState?.show();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    switch (key) {
      case LogicalKeyboardKey.arrowLeft:
        _onSeekShortcut(const Duration(seconds: -7));
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowRight:
        _onSeekShortcut(const Duration(seconds: 7));
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp:
        _onVolumeShortcut(5);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowDown:
        _onVolumeShortcut(-5);
        return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _onEscShortcut() {
    if (!_isDesktop) return;
    // Windows: Esc acts as Back (leaves the player) instead of just
    // exiting fullscreen. Other desktops keep Esc = fullscreen toggle.
    if (defaultTargetPlatform == TargetPlatform.windows) {
      Navigator.of(context).maybePop();
      return;
    }
    _toggleFullscreen();
  }

  void _onFShortcut() {
    if (!_isDesktop) return;
    _toggleFullscreen();
  }

  void _onBackShortcut() {
    // Works from any focus state: back leaves the player.
    Navigator.of(context).maybePop();
  }

  String get _mediaTitle => _animeTitle ?? '';

  String get _mediaSubtitle {
    final parts = <String>['Ep. $_currentEpisode'];
    if (_activeLang != null) parts.add(_langLabel);
    if (_activeServer != null) parts.add(_activeServer!);
    return parts.join(' · ');
  }

  String get _langLabel {
    if (_activeLang == 'DUB') return 'Doblaje Latino';
    if (_activeLang == 'SUB') return 'Subtitulado';
    return _activeLang ?? '';
  }

  // ---------------------------------------------------------------------------
  // UI
  // ---------------------------------------------------------------------------

  @override
  void dispose() {
    _hintTimer?.cancel();
    if (_isDesktop) {
      unawaited(_exitFullscreen());
    }
    _stopPolling();
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _applyBarStyle();
    final p = _player;
    _player = null;
    if (p != null) {
      // Each engine defers its own teardown safely (mpv pauses before
      // releasing its core; ExoPlayer releases on the platform thread).
      p.dispose();
    }
    _activeProxy?.dispose();
    _activeHlsProxy?.dispose();
    _syncPlayingSub?.cancel();
    _syncPositionSub?.cancel();
    _syncHeartbeat?.cancel();
    _volumeBroadcastTimer?.cancel();
    _syncWatchdog?.cancel();
    _controlLockTimer?.cancel();
    _syncSeekDebounce?.cancel();
    // The room itself lives on (lobby/chat/call keep working outside the
    // player); just unbind playback and report "browsing" again.
    // BUT: on a force-episode page replacement the NEW page has already
    // bound itself (fresh token) by the time this dispose runs — skip
    // the unbind entirely so its floating-button rules, callbacks and
    // presence survive (that clobber was the force-episode float bug).
    final room = _syncRoom;
    if (room != null) {
      room.removeListener(_onRoomChanged);
      room.call.removeListener(_onRoomChanged);
      room.returnToFullscreen.removeListener(_onReturnToFullscreen);
      if (room.isCurrentPlayerBinding(_roomBinding)) {
        room.onRemoteSync = null;
        room.onForceSync = null;
        room.onRequestVertical = null;
        room.onRequestFullscreen = null;
        room.onNotice = null;
        room.setPlayerOwnsCameras(false, binding: _roomBinding);
        room.setPlayerActive(false, binding: _roomBinding);
        unawaited(room.setPresenceState(state: 'browsing'));
      }
    }
    _apiClient.dispose();
    GamepadController.instance.removeListener(_onGamepadChanged);
    _shortcutsFocus.dispose();
    super.dispose();
  }

  /// The engine surface + controls overlay. Shared by the fullscreen
  /// (landscape) layout and the portrait room layout (video on top).
  Widget _buildVideoSurface({bool compact = false}) {
    final room = _syncRoom;
    final inRoom = room != null && room.joined;
    final isHost = room?.isHost ?? false;
    String? waitLabel;
    if (inRoom) {
      final otherId = room.otherUserId;
      final firstName = otherId == null
          ? 'la otra persona'
          : (room.nameFor(otherId).split(' ').firstOrNull ??
                room.nameFor(otherId));
      if (_waitingForOther) {
        waitLabel = 'Esperando a $firstName… (toca para seguir)';
      } else if (_showWaitButton) {
        waitLabel = 'Esperar a $firstName';
      }
    }
    // Discreet notice when the host moved to another episode: finish
    // mine or tap to switch (never a blocking popup).
    String? hostWaitingLabel;
    if (inRoom && !isHost) {
      final host = room.participants.where((p) => p.isHost).firstOrNull;
      if (host != null &&
          host.state == 'playing' &&
          host.slug != null &&
          (host.slug != widget.slug || host.episode != widget.episodeNumber)) {
        hostWaitingLabel =
            'El anfitrión te está esperando, finaliza el episodio o presiona aquí para cambiar';
      }
    }
    // A newly-appearing alert (host waiting / Esperar button) reveals
    // the overlay by itself; it auto-hides again after 3.4s idle.
    final alertLabel = hostWaitingLabel ?? waitLabel;
    if (alertLabel != null && _lastOverlayAlertLabel == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _overlayKey.currentState?.show();
      });
    }
    _lastOverlayAlertLabel = alertLabel;
    // Android TV heuristic: large landscape Android screens hide the
    // volume cluster (TVs use their own receiver volume).
    final isTv =
        defaultTargetPlatform == TargetPlatform.android &&
        MediaQuery.sizeOf(context).shortestSide >= 600 &&
        MediaQuery.sizeOf(context).width >= 1280;
    final surface = _player!.buildSurface(
      fit: _videoFit,
      controls: (context) => PlayerControlsOverlay(
        key: _overlayKey,
        player: _player!,
        title: _mediaTitle,
        subtitle: _mediaSubtitle,
        hasPrevious: _hasPrevious,
        hasNext: _hasNext,
        autoPlayNext: _autoPlayNext,
        onPrevious: _goToPrevious,
        onNext: _goToNext,
        onSeekBackward: () => _seekBy(const Duration(seconds: -7)),
        onSeekForward: () => _seekBy(const Duration(seconds: 7)),
        onToggleAutoPlay: _toggleAutoPlay,
        onOpenServers: _showServerSelector,
        onToggleAspect: _toggleAspectRatio,
        aspectFilled: _aspectRatioMode == SettingsRepository.aspectRatioFill,
        shortcutFocusNode: _shortcutsFocus,
        onOpenSyncRoom: _openSyncRoomPanel,
        onToggleFullscreen: _togglePlayerFullscreen,
        isFullscreen: _isDesktop ? _fullscreen : _mobileFullscreen,
        onSyncNow: inRoom ? _forceSyncToRemote : null,
        showVolume: !isTv,
        volume: _player!.state.volume,
        onVolumeChanged: (v) => unawaited(_setVolumeFromUi(v)),
        remoteTimes: inRoom && isHost ? _remoteTimesList() : null,
        remoteTimeColor: inRoom
            ? (isHost ? _hostBarColor : _guestBarColor)
            : null,
        onToggleSideCams: inRoom ? _toggleSideCams : null,
        sideCamsActive: _sideCams,
        compact: compact,
        controlsLocked: _controlsLocked,
        waitButtonLabel: waitLabel,
        onWaitButtonTap: _onWaitButtonTap,
        waitButtonColor: Color(_waitButtonColorValue),
        // In vertical the notice lives in the chat panel instead.
        hostWaitingLabel: compact ? null : hostWaitingLabel,
        onHostWaitingTap: inRoom && !isHost ? _goToHostEpisodeFromRoom : null,
        showTitle: !compact,
        // Per-person progress bar: my fill in my role color, the other
        // person's minute in theirs (host cyan / guest amber).
        progressColor: inRoom
            ? (isHost ? _hostBarColor : _guestBarColor)
            : null,
        remoteListenable: inRoom ? room.remoteBarState : null,
        remoteIsHost: !isHost,
        flashOn: inRoom && room.flashOn,
        flashColor: inRoom ? Color(room.flashColor) : null,
        onToggleFlash: inRoom ? () => room.toggleFlash() : null,
        onFlashColorPick: inRoom ? (c) => room.setFlashColor(c.value) : null,
        onSwitchServer: _switchToNextServer,
        // Local file already downloaded: no download button.
        onDownloadEpisode: widget.filePath != null
            ? null
            : _confirmDownloadEpisode,
      ),
    );
    return surface;
  }

  void _goToHostEpisodeFromRoom() {
    final room = _syncRoom;
    if (room == null) return;
    final code = room.code;
    final hostSlug = room.slugFromPresence;
    final hostEpisode = room.episodeFromPresence;
    if (code == null || hostSlug == null || hostEpisode == null) return;
    SyncRoomController.pendingJoinCode = code;
    SyncRoomController.pendingJoinName = room.localName;
    SyncRoomController.pendingJoinPositionMs = room.projectedHostPositionMs;
    SyncRoomController.pendingJoinPlaying = room.lastHostPlaying;
    Navigator.pushReplacementNamed(
      context,
      '/anime/$hostSlug/episode/$hostEpisode',
    );
  }

  @override
  Widget build(BuildContext context) {
    // Vertical room mode is NOT fullscreen: system bars stay visible.
    // Horizontal goes back to immersive. Applied once per transition.
    final portraitRoomMode =
        MediaQuery.of(context).orientation == Orientation.portrait &&
        (_syncRoom?.joined ?? false);
    final immersiveMode =
        MediaQuery.of(context).orientation == Orientation.landscape &&
        (_isDesktop ? _fullscreen : _mobileFullscreen);
    if (_mobileFullscreen && portraitRoomMode != _uiPortraitApplied) {
      _uiPortraitApplied = portraitRoomMode;
      final toPortrait = portraitRoomMode;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        SystemChrome.setEnabledSystemUIMode(
          toPortrait ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky,
        );
        _applyBarStyle();
      });
    }
    // The shortcuts scope must wrap the focused subtree: CallbackShortcuts
    // only fires when the focused node is INSIDE it. With the Focus as the
    // parent, root-focus keys (Esc/F/Space when no control has focus) never
    // reached the bindings.
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.space): _onPlayPauseShortcut,
        // Windows: Enter activates the focused control only (e.g. the
        // floating pencil opens chat) — Space alone toggles playback.
        if (defaultTargetPlatform != TargetPlatform.windows)
          const SingleActivator(LogicalKeyboardKey.enter): _onPlayPauseShortcut,
        // Game controller: A toggles playback (also when a control has
        // focus â€” the overlay hints it), B leaves the player.
        const SingleActivator(LogicalKeyboardKey.gameButtonA):
            _onGamepadActivate,
        const SingleActivator(LogicalKeyboardKey.select): _onGamepadActivate,
        const SingleActivator(LogicalKeyboardKey.gameButtonB): _onBackShortcut,
        const SingleActivator(LogicalKeyboardKey.keyM): _onMuteShortcut,
        const SingleActivator(LogicalKeyboardKey.escape): _onEscShortcut,
        const SingleActivator(LogicalKeyboardKey.keyF): _onFShortcut,
      },
      child: Focus(
        autofocus: true,
        focusNode: _shortcutsFocus,
        onKeyEvent: (_, event) => _onArrowKeyEvent(event),
        child: Scaffold(
          backgroundColor: Colors.black,
          // Outside immersive fullscreen, keep the player above the
          // Android navigation bar instead of sliding underneath it.
          body: SafeArea(
            top: false,
            bottom: !immersiveMode,
            child: Stack(
              children: [
                // Mount the surface as soon as playback starts (the opaque
                // loading overlay above covers it until verified): hardware
                // decoders (av1_mediacodec) fail with "surface NULL" when
                // open() runs before the surface exists, forcing slow
                // software decode and frame-dropping to catch up (jumps).
                // Portrait + in a room (YouTube-style): video on top, the
                // room chat/call panel filling the rest of the screen.
                if (portraitRoomMode)
                  Positioned.fill(
                    child: Column(
                      children: [
                        SizedBox(
                          width: double.infinity,
                          height: MediaQuery.of(context).size.width * 9 / 16,
                          child: (_playing && _player != null)
                              ? _buildVideoSurface(compact: true)
                              : const ColoredBox(color: Colors.black),
                        ),
                        Expanded(
                          child: SyncRoomBody(
                            controller: _syncRoom!,
                            slug: widget.slug,
                            episode: widget.episodeNumber,
                            onGoToHostEpisode: _goToHostEpisodeFromRoom,
                            compact: true,
                            onOpenSuggestion: (slug) =>
                                Navigator.pushNamed(context, '/anime/$slug'),
                          ),
                        ),
                      ],
                    ),
                  )
                // Landscape + side-cams ON (optional, in room): video
                // shrinks left, both cameras live on the right edge.
                else if (_sideCams &&
                    (_syncRoom?.joined ?? false) &&
                    MediaQuery.of(context).orientation == Orientation.landscape)
                  Positioned.fill(
                    child: Row(
                      children: [
                        Expanded(
                          child: (_playing && _player != null)
                              ? _buildVideoSurface()
                              : const ColoredBox(color: Colors.black),
                        ),
                        SizedBox(width: 190, child: _buildSideCamsColumn()),
                      ],
                    ),
                  )
                else if (_playing && _player != null)
                  _buildVideoSurface(),

                // Fullscreen hint toast (desktop): bottom-right corner, fades in/out.
                if (_hintText != null)
                  Positioned(
                    right: 24,
                    bottom: 96,
                    child: SafeArea(
                      top: false,
                      child: AnimatedOpacity(
                        opacity: _hintVisible ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 250),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.75),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: Colors.white12),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.fullscreen,
                                color: Colors.white70,
                                size: 16,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                _hintText!,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                // Extractor WebView: invisible but FULL-SIZE surfaces
                // (a 1x1/headless page never initializes TurboEmbed's
                // player, so no playlist request is ever made).
                if (_webViewNeeded)
                  Positioned.fill(
                    child: Opacity(
                      opacity: 0,
                      child: InAppWebView(
                        key: ValueKey(_extractorLoadUrl),
                        initialUrlRequest: URLRequest(
                          url: WebUri(_extractorLoadUrl),
                          headers: _extractorHeaders,
                        ),
                        initialSettings: InAppWebViewSettings(
                          javaScriptEnabled: true,
                          userAgent: _kUserAgent,
                          transparentBackground: true,
                          mediaPlaybackRequiresUserGesture: false,
                          useShouldOverrideUrlLoading: true,
                          useShouldInterceptRequest: true,
                          cacheEnabled: false,
                          useWideViewPort: true,
                          loadWithOverviewMode: true,
                        ),
                        onWebViewCreated: (controller) =>
                            _extractorWebView = controller,
                        onLoadStop: (controller, url) =>
                            _injectExtractorClicks(controller),
                        shouldInterceptRequest: (controller, request) async {
                          final u = request.url.toString();
                          if (_extractorEmbedUrl.contains('uns.bio')) {
                            debugPrint('Kaori: WebView req: $u');
                          }
                          if (!_extractionDone && _isCapturableUrl(u)) {
                            debugPrint('Kaori: WebView intercepted: $u');
                            unawaited(_onExtractedUrl(u));
                          }
                          return null;
                        },
                        shouldOverrideUrlLoading:
                            (controller, navigationAction) async {
                              final u =
                                  navigationAction.request.url?.toString() ??
                                  '';
                              if (!_extractionDone && _isCapturableUrl(u)) {
                                debugPrint(
                                  'Kaori: WebView intercepted nav: $u',
                                );
                                unawaited(_onExtractedUrl(u));
                                return NavigationActionPolicy.CANCEL;
                              }
                              return NavigationActionPolicy.ALLOW;
                            },
                      ),
                    ),
                  ),

                // Loading overlay: stays up until the startup watchdog confirms a
                // clean start from 0, so late-start fixes happen behind it.
                if (_loading || !_startVerified)
                  Container(
                    color: Colors.black,
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(color: Colors.white),
                          const SizedBox(height: 16),
                          Text(
                            _loading
                                ? (_activeServer != null
                                      ? 'Extrayendo de $_activeServer...'
                                      : 'Cargando...')
                                : 'Preparando video...',
                            style: const TextStyle(color: Colors.white),
                          ),
                          if (_sources.isNotEmpty) ...[
                            const SizedBox(height: 18),
                            TextButton.icon(
                              onPressed: _showServerSelector,
                              icon: const Icon(
                                Icons.dns_outlined,
                                color: Colors.white70,
                              ),
                              label: const Text(
                                'Cambiar servidor',
                                style: TextStyle(color: Colors.white70),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),

                // Error overlay
                if (_error != null && !_loading)
                  Container(
                    color: Colors.black,
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.error_outline,
                            color: Colors.white,
                            size: 48,
                          ),
                          const SizedBox(height: 16),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 32),
                            child: Text(
                              _error!,
                              style: const TextStyle(color: Colors.white),
                              textAlign: TextAlign.center,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ElevatedButton(
                                onPressed: _loadAndPlay,
                                child: const Text('Reintentar'),
                              ),
                              if (_sources.isNotEmpty) ...[
                                const SizedBox(width: 10),
                                OutlinedButton(
                                  onPressed: _showServerSelector,
                                  child: const Text('Cambiar servidor'),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                // First-time player guide (skippable; replays from
                // Ajustes → Ayuda y sugerencias).
                if (_showPlayerTutorial) _buildPlayerTutorial(),
                // Frontal flash: border around the WHOLE player screen
                // (video + side cameras area too — that part stays black
                // otherwise; use it as the flash surface).
                if (_syncRoom?.joined == true && _syncRoom!.flashOn)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: Container(
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: Color(_syncRoom!.flashColor),
                            width: 4,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
