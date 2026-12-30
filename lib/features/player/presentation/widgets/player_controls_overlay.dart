import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import 'package:aniku/features/player/data/playback_engine.dart';

import 'package:aniku/core/gamepad/gamepad_controller.dart';
import 'package:aniku/shared/widgets/kaori_icon.dart';
import 'package:aniku/shared/widgets/user_avatar.dart';

/// Per-person progress colors inside a room: host cyan, guest amber.
const _kHostBarColor = Color(0xFF00E5FF);
const _kGuestBarColor = Color(0xFFFFB300);

/// Custom player controls overlay (fullscreen-native).
///
/// No fullscreen toggle: the player page is always fullscreen on Android.
/// Shows episode title, previous/next episode buttons, play/pause, seek bar,
/// autoplay toggle, aspect-ratio toggle and the server/language selector.
///
/// Desktop: moving the mouse reveals the controls (and the 3.5s auto-hide
/// timer restarts). TV: when the controls appear and focus is on the page's
/// shortcut root (or nowhere), focus moves to the play/pause button so the
/// D-pad center press toggles playback.
class PlayerControlsOverlay extends StatefulWidget {
  const PlayerControlsOverlay({
    super.key,
    required this.player,
    required this.title,
    required this.subtitle,
    required this.hasPrevious,
    required this.hasNext,
    required this.autoPlayNext,
    required this.onPrevious,
    required this.onNext,
    required this.onSeekBackward,
    required this.onSeekForward,
    required this.onToggleAutoPlay,
    required this.onOpenServers,
    required this.onToggleAspect,
    required this.aspectFilled,
    required this.shortcutFocusNode,
    this.onToggleFullscreen,
    this.isFullscreen = false,
    this.onOpenSyncRoom,
    this.progressColor,
    this.remoteListenable,
    this.remoteIsHost = false,
    this.onToggleSideCams,
    this.sideCamsActive = false,
    this.compact = false,
    this.controlsLocked = false,
    this.waitButtonLabel,
    this.onWaitButtonTap,
    this.waitButtonColor,
    this.flashOn = false,
    this.flashColor,
    this.onToggleFlash,
    this.onFlashColorPick,
    this.onSwitchServer,
    this.onDownloadEpisode,
    this.hostWaitingLabel,
    this.onHostWaitingTap,
    this.showTitle = false,
    this.onSyncNow,
    this.showVolume = true,
    this.volume = 100,
    this.onVolumeChanged,
    this.remoteTimes,
    this.remoteTimeColor,
  });

  final KaoriPlayer player;
  final String title;
  final String subtitle;
  final bool hasPrevious;
  final bool hasNext;
  final bool autoPlayNext;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onSeekBackward;
  final VoidCallback onSeekForward;
  final VoidCallback onToggleAutoPlay;
  final VoidCallback onOpenServers;
  final VoidCallback onToggleAspect;
  final bool aspectFilled;

  /// Focus node of the page-level shortcut scope. When it (or nothing) has
  /// focus and the controls are shown, focus moves to the play/pause button.
  final FocusNode shortcutFocusNode;

  /// Desktop only: toggles the window fullscreen. Null on mobile/TV (the
  /// player page is always fullscreen there), which hides the toggle button.
  final VoidCallback? onToggleFullscreen;
  final bool isFullscreen;

  /// Opens the "Ver juntos" room panel (sync playback + chat + call).
  /// Null hides the button.
  final VoidCallback? onOpenSyncRoom;

  /// My progress-bar color inside a room (host cyan / guest amber);
  /// null outside rooms (theme default).
  final Color? progressColor;

  /// The other participant's (position, playing, receivedAt, name,
  /// avatarUrl), for their avatar marker on my bar. Null outside rooms.
  final ValueListenable<
    ({
      Duration position,
      bool playing,
      DateTime at,
      String? name,
      String? avatarUrl,
    })?
  >?
  remoteListenable;

  /// Whether the remote marker belongs to the host (cyan) or the guest
  /// (amber) — always the opposite role from mine.
  final bool remoteIsHost;

  /// Toggles the landscape side-cameras layout (in-room only).
  final VoidCallback? onToggleSideCams;
  final bool sideCamsActive;

  /// Portrait (vertical) layout: centered transport controls + slim
  /// progress row only, like YouTube portrait — no top icon cluster,
  /// no bottom button row.
  final bool compact;

  /// Guest control lock for the first 3s after the host starts
  /// playback: input is absorbed until it expires.
  final bool controlsLocked;

  /// "Esperar a {name}" manual-wait button (shown when I'm >10s ahead
  /// of the other person, or while actively waiting for them).
  final String? waitButtonLabel;
  final VoidCallback? onWaitButtonTap;
  final Color? waitButtonColor;

  /// Frontal flash frame around the video (synced room-wide):
  /// tap the bulb to toggle, long-press to pick its color.
  final bool flashOn;
  final Color? flashColor;
  final VoidCallback? onToggleFlash;
  final ValueChanged<Color>? onFlashColorPick;

  /// ⇄ button: switch to the next server at the same position (the
  /// audio-desync / dead-server escape hatch).
  final VoidCallback? onSwitchServer;

  /// Download button next to the server selector (UI-for-now confirm
  /// dialog lives in the player page).
  final VoidCallback? onDownloadEpisode;

  /// Discreet "host is waiting for you on another episode" notice.
  final String? hostWaitingLabel;
  final VoidCallback? onHostWaitingTap;

  /// Show anime title + episode (fullscreen only; in portrait the
  /// room chat card already carries the title and episode).
  final bool showTitle;

  /// Sincronizar button (in-room only). Null hides it.
  final VoidCallback? onSyncNow;

  /// Volume cluster visibility (hidden on Android TV).
  final bool showVolume;

  /// Current volume 0..100.
  final double volume;
  final ValueChanged<double>? onVolumeChanged;

  /// Other participants' last sync snapshots (host view): the overlay
  /// extrapolates each position to "now" on every tick so the times
  /// move in real time between sync broadcasts.
  final List<
    ({String name, int positionMs, bool playing, DateTime receivedAt})
  >?
  remoteTimes;
  final Color? remoteTimeColor;

  @override
  State<PlayerControlsOverlay> createState() => PlayerControlsOverlayState();
}

class PlayerControlsOverlayState extends State<PlayerControlsOverlay> {
  bool _visible = true;
  Timer? _hideTimer;
  bool _volumeOpen = false;
  bool _volumeDragging = false;
  double _sliderVolume = 100;
  late Duration _position;
  late Duration _duration;
  late bool _playing;
  late bool _buffering;
  double? _dragSeconds;
  List<StreamSubscription<dynamic>> _subs = [];
  final FocusNode _playFocusNode = FocusNode();
  final FocusNode _progressFocusNode = FocusNode();

  /// Whether the controls are currently shown.
  bool get isVisible => _visible;

  /// Whether the seek slider holds keyboard/D-pad focus (the player page
  /// turns left/right arrows into large seeks while it does).
  bool get progressSliderFocused => _progressFocusNode.hasFocus;

  void _subscribeToPlayer() {
    for (final s in _subs) {
      s.cancel();
    }
    final p = widget.player;
    _position = p.state.position;
    _duration = p.state.duration;
    _playing = p.state.playing;
    _buffering = p.state.buffering;
    _dragSeconds = null;
    _subs = [
      p.stream.position.listen((v) => setState(() => _position = v)),
      p.stream.duration.listen((v) => setState(() => _duration = v)),
      p.stream.playing.listen((v) {
        setState(() => _playing = v);
        if (v) _scheduleHide();
      }),
      p.stream.buffering.listen((v) => setState(() => _buffering = v)),
    ];
  }

  Widget _circleIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.black.withValues(alpha: 0.45),
      ),
      child: IconButton(
        padding: const EdgeInsets.all(8),
        constraints: const BoxConstraints(),
        icon: Icon(icon, color: Colors.white, size: 22),
        tooltip: tooltip,
        onPressed: () {
          _userInteracted();
          onPressed();
        },
      ),
    );
  }

  IconData _volumeIcon() {
    final v = _volumeOpen ? _sliderVolume : widget.volume;
    if (v <= 0) return Icons.volume_off;
    if (v < 50) return Icons.volume_down;
    return Icons.volume_up;
  }

  @override
  void initState() {
    super.initState();
    _sliderVolume = widget.volume;
    _subscribeToPlayer();
    widget.remoteListenable?.addListener(_onRemoteChanged);
    _scheduleHide();
  }

  void _onRemoteChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(PlayerControlsOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The engine instance can change under the same overlay state
    // (surface rebuilds): resubscribe or the bar/times freeze at 0:00
    // and the play icon never flips.
    if (!identical(oldWidget.player, widget.player)) {
      _subscribeToPlayer();
      if (mounted) setState(() {});
    }
    if (!identical(oldWidget.remoteListenable, widget.remoteListenable)) {
      oldWidget.remoteListenable?.removeListener(_onRemoteChanged);
      widget.remoteListenable?.addListener(_onRemoteChanged);
    }
    if (!_volumeDragging) _sliderVolume = widget.volume;
  }

  /// Other participant's position extrapolated to now (they may be
  /// ahead or behind me; their diamond sits on my bar).
  Duration? get _remotePos {
    final s = widget.remoteListenable?.value;
    if (s == null) return null;
    var ms = s.position.inMilliseconds;
    if (s.playing) {
      ms += DateTime.now().difference(s.at).inMilliseconds;
    }
    if (ms < 0) ms = 0;
    final maxMs = _duration.inMilliseconds;
    if (maxMs > 0 && ms > maxMs) ms = maxMs;
    return Duration(milliseconds: ms);
  }

  @override
  void dispose() {
    widget.remoteListenable?.removeListener(_onRemoteChanged);
    _hideTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _playFocusNode.dispose();
    _progressFocusNode.dispose();
    super.dispose();
  }

  /// Reveals the controls (used by the player page's keyboard shortcuts).
  void show() {
    if (!mounted || _visible) return;
    setState(() => _visible = true);
    _scheduleHide();
    _maybeFocusPlay();
  }

  void _maybeFocusPlay() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_visible) return;
      final pf = FocusManager.instance.primaryFocus;
      // Only steal focus from the page's shortcut scope: if the user is
      // already on a control (mouse click / D-pad), leave focus alone.
      if (pf == null ||
          pf == widget.shortcutFocusNode ||
          !(pf.context?.mounted ?? false)) {
        _playFocusNode.requestFocus();
      }
    });
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(milliseconds: 3400), () {
      if (!mounted) return;
      if (_playing && !_buffering) {
        setState(() => _visible = false);
      } else if (_visible && _playing) {
        // Momentarily buffering at the deadline: retry shortly instead
        // of leaving the controls stuck on screen forever.
        _scheduleHide();
      }
      // Paused: controls stay (YouTube-like); the playing listener
      // reschedules as soon as playback resumes.
    });
  }

  Future<void> _showFlashColors(BuildContext context) async {
    final pick = widget.onFlashColorPick;
    if (pick == null) return;
    const colors = <(String, Color)>[
      ('Blanco', Color(0xFFFFFFFF)),
      ('Cálido', Color(0xFFFFD9A0)),
      ('Cyan', Color(0xFF00E5FF)),
      ('Rosa', Color(0xFFFF5C8A)),
      ('Lima', Color(0xFFB6FF00)),
      ('Violeta', Color(0xFF9D7BFF)),
    ];
    var picked = widget.flashColor ?? Colors.white;
    final chosen = await showDialog<Color>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          final hsv = HSVColor.fromColor(picked);
          Widget spectrumSlider({
            required double value,
            required double min,
            required double max,
            required Gradient gradient,
            required ValueChanged<double> onChanged,
          }) {
            return Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  height: 12,
                  decoration: BoxDecoration(
                    gradient: gradient,
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
                SliderTheme(
                  data: SliderTheme.of(ctx).copyWith(
                    trackHeight: 12,
                    activeTrackColor: Colors.transparent,
                    inactiveTrackColor: Colors.transparent,
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 10,
                      elevation: 2,
                    ),
                    overlayShape: const RoundSliderOverlayShape(
                      overlayRadius: 14,
                    ),
                  ),
                  child: Slider(
                    value: value,
                    min: min,
                    max: max,
                    onChanged: onChanged,
                  ),
                ),
              ],
            );
          }

          final rainbow = LinearGradient(
            colors: [
              for (var h = 0; h <= 360; h += 30)
                HSVColor.fromAHSV(1, h.toDouble(), 1, 1).toColor(),
            ],
          );
          return AlertDialog(
            title: const Text('Color del flash'),
            content: SizedBox(
              width: 320,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Free spectrum line: hue / saturation / brightness.
                  spectrumSlider(
                    value: hsv.hue,
                    min: 0,
                    max: 360,
                    gradient: rainbow,
                    onChanged: (v) =>
                        setD(() => picked = hsv.withHue(v).toColor()),
                  ),
                  const SizedBox(height: 4),
                  spectrumSlider(
                    value: hsv.saturation,
                    min: 0,
                    max: 1,
                    gradient: LinearGradient(
                      colors: [
                        HSVColor.fromAHSV(1, hsv.hue, 0, hsv.value).toColor(),
                        HSVColor.fromAHSV(1, hsv.hue, 1, hsv.value).toColor(),
                      ],
                    ),
                    onChanged: (v) =>
                        setD(() => picked = hsv.withSaturation(v).toColor()),
                  ),
                  const SizedBox(height: 4),
                  spectrumSlider(
                    value: hsv.value,
                    min: 0,
                    max: 1,
                    gradient: LinearGradient(
                      colors: [
                        Colors.black,
                        HSVColor.fromAHSV(
                          1,
                          hsv.hue,
                          hsv.saturation,
                          1,
                        ).toColor(),
                      ],
                    ),
                    onChanged: (v) =>
                        setD(() => picked = hsv.withValue(v).toColor()),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: picked,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white24),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        '#${picked.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}',
                        style: const TextStyle(
                          fontFamily: 'Rajdhani',
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'Atajos',
                    style: TextStyle(fontSize: 12, color: Colors.white54),
                  ),
                  const SizedBox(height: 6),
                  GridView.count(
                    crossAxisCount: 3,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    children: [
                      for (final (name, color) in colors)
                        InkWell(
                          onTap: () => setD(() => picked = color),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: color,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.white24),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(name, style: const TextStyle(fontSize: 11)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, picked),
                child: const Text('Elegir'),
              ),
            ],
          );
        },
      ),
    );
    if (chosen != null) pick(chosen);
  }

  void _toggleVisibility() {
    setState(() => _visible = !_visible);
    if (_visible) {
      _scheduleHide();
      _maybeFocusPlay();
    }
  }

  /// Schedules the hide timer from a user interaction (button press, seek
  /// drag, ...) so the overlay stays up while the user is using it.
  void _userInteracted() {
    if (_visible) _scheduleHide();
  }

  /// Extrapolates a remote participant's last sync snapshot to now
  /// (advances while they play) so their time moves in real time
  /// between room heartbeats instead of jumping every few seconds.
  Duration _projectRemote(
    ({String name, int positionMs, bool playing, DateTime receivedAt}) rt,
  ) {
    var ms = rt.positionMs;
    if (rt.playing) {
      ms += DateTime.now().difference(rt.receivedAt).inMilliseconds;
    }
    if (ms < 0) ms = 0;
    return Duration(milliseconds: ms);
  }

  String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes % 60;
    final s = d.inSeconds % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  double get _maxSeconds =>
      (_duration.inMilliseconds / 1000).clamp(0.0, double.infinity);

  double get _sliderValue =>
      (_dragSeconds ?? _position.inMilliseconds / 1000).clamp(0.0, _maxSeconds);

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      // Desktop: any mouse movement reveals the controls and restarts the
      // auto-hide countdown. On TV there is no mouse, so this is a no-op.
      onHover: (_) {
        if (!_visible) setState(() => _visible = true);
        _scheduleHide();
      },
      child: AbsorbPointer(
        absorbing: widget.controlsLocked,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggleVisibility,
          child: Stack(
            children: [
              if (widget.waitButtonLabel != null &&
                  widget.onWaitButtonTap != null &&
                  _visible)
                Positioned(
                  bottom: widget.compact ? 64 : 96,
                  left: 16,
                  child: FilledButton.tonalIcon(
                    onPressed: () {
                      _userInteracted();
                      widget.onWaitButtonTap!();
                    },
                    icon: const Icon(Icons.hourglass_top, size: 17),
                    label: Text(widget.waitButtonLabel!),
                    style: FilledButton.styleFrom(
                      backgroundColor:
                          widget.waitButtonColor ?? const Color(0xFFFFB300),
                      foregroundColor: const Color(0xFF1A1200),
                      textStyle: const TextStyle(
                        fontFamily: 'Rajdhani',
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              if (widget.hostWaitingLabel != null &&
                  widget.onHostWaitingTap != null &&
                  _visible)
                Positioned(
                  top: 64,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 430),
                      child: FilledButton.tonalIcon(
                        onPressed: () {
                          _userInteracted();
                          widget.onHostWaitingTap!();
                        },
                        icon: const Icon(Icons.people_outline, size: 16),
                        label: Text(
                          widget.hostWaitingLabel!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.black.withValues(alpha: 0.7),
                          foregroundColor: Colors.white,
                          textStyle: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                  ),
                ),
              if (widget.controlsLocked && _visible)
                Positioned(
                  top: 70,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      color: Colors.black.withValues(alpha: 0.65),
                      child: const Text(
                        'El anfitrión inició la reproducción…',
                        style: TextStyle(fontSize: 12, color: Colors.white),
                      ),
                    ),
                  ),
                ),
              if (_buffering)
                const Center(
                  child: SizedBox(
                    width: 40,
                    height: 40,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  ),
                ),
              if (_visible) ...[
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.black87, Colors.transparent],
                      ),
                    ),
                    child: SafeArea(
                      bottom: false,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 4,
                        ),
                        child: Row(
                          children: [
                            IconButton(
                              icon: const Icon(
                                Icons.keyboard_arrow_down,
                                color: Colors.white,
                              ),
                              onPressed: () {
                                _userInteracted();
                                Navigator.of(context).maybePop();
                              },
                            ),
                            if (widget.showTitle)
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      widget.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                        shadows: [
                                          Shadow(
                                            blurRadius: 4,
                                            color: Colors.black,
                                          ),
                                        ],
                                      ),
                                    ),
                                    Text(
                                      widget.subtitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white70,
                                        fontSize: 12,
                                        shadows: [
                                          Shadow(
                                            blurRadius: 4,
                                            color: Colors.black,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            else
                              const Spacer(),
                            if (!widget.compact)
                              IconButton(
                                icon: Icon(
                                  widget.autoPlayNext
                                      ? Icons.playlist_play
                                      : Icons.playlist_play_outlined,
                                  color: widget.autoPlayNext
                                      ? Colors.indigoAccent
                                      : Colors.white70,
                                ),
                                tooltip: 'Reproducción automática',
                                onPressed: () {
                                  _userInteracted();
                                  widget.onToggleAutoPlay();
                                },
                              ),
                            IconButton(
                              icon: const Icon(
                                Icons.aspect_ratio,
                                color: Colors.white,
                              ),
                              tooltip: widget.aspectFilled
                                  ? 'Relación de aspecto: estirar'
                                  : 'Relación de aspecto: original',
                              onPressed: () {
                                _userInteracted();
                                widget.onToggleAspect();
                              },
                            ),
                            IconButton(
                              icon: const Icon(Icons.dns, color: Colors.white),
                              tooltip: 'Servidor e idioma',
                              onPressed: () {
                                _userInteracted();
                                widget.onOpenServers();
                              },
                            ),
                            if (widget.onDownloadEpisode != null)
                              IconButton(
                                icon: const Icon(
                                  Icons.download,
                                  color: Colors.white,
                                ),
                                tooltip: 'Descargar episodio',
                                onPressed: () {
                                  _userInteracted();
                                  widget.onDownloadEpisode!();
                                },
                              ),
                            if (widget.onSwitchServer != null)
                              IconButton(
                                icon: const Icon(
                                  Icons.swap_horiz,
                                  color: Colors.white,
                                ),
                                tooltip:
                                    'Cambiar de servidor (misma posición) '
                                    '— úsalo si el audio va desincronizado',
                                onPressed: () {
                                  _userInteracted();
                                  widget.onSwitchServer!();
                                },
                              ),
                            if (widget.onOpenSyncRoom != null)
                              IconButton(
                                icon: const KaoriIcon(
                                  KaoriIconKind.people,
                                  color: Colors.white,
                                  size: 22,
                                ),
                                tooltip: 'Ver juntos (sala simultánea)',
                                onPressed: () {
                                  _userInteracted();
                                  widget.onOpenSyncRoom!();
                                },
                              ),
                            if (widget.onToggleSideCams != null &&
                                !widget.compact)
                              IconButton(
                                icon: Icon(
                                  Icons.videocam_outlined,
                                  color: widget.sideCamsActive
                                      ? const Color(0xFF00E5FF)
                                      : Colors.white,
                                ),
                                tooltip: widget.sideCamsActive
                                    ? 'Ocultar cámaras laterales'
                                    : 'Cámaras a un lado del video',
                                onPressed: () {
                                  _userInteracted();
                                  widget.onToggleSideCams!();
                                },
                              ),
                            if (widget.onToggleFlash != null)
                              IconButton(
                                icon: Icon(
                                  widget.flashOn
                                      ? Icons.lightbulb
                                      : Icons.lightbulb_outline,
                                  color: widget.flashOn
                                      ? (widget.flashColor ?? Colors.white)
                                      : Colors.white,
                                ),
                                tooltip: 'Flash frontal (mantén para el color)',
                                onPressed: () {
                                  _userInteracted();
                                  widget.onToggleFlash!();
                                },
                                onLongPress: () => _showFlashColors(context),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                // Center transport (YouTube-style, both orientations):
                // translucent circles — previous / ±7s / play / next.
                Positioned.fill(
                  child: Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _ControlButton(
                          icon: Icons.skip_previous,
                          label: '',
                          onPressed: widget.hasPrevious
                              ? () {
                                  _userInteracted();
                                  widget.onPrevious();
                                }
                              : null,
                        ),
                        _ControlButton(
                          icon: Icons.replay_10,
                          label: '',
                          onPressed: () {
                            _userInteracted();
                            widget.onSeekBackward();
                          },
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: Container(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.black.withValues(alpha: 0.45),
                            ),
                            child: IconButton(
                              iconSize: 32,
                              padding: const EdgeInsets.all(10),
                              constraints: const BoxConstraints(),
                              focusNode: _playFocusNode,
                              icon: Icon(
                                _playing ? Icons.pause : Icons.play_arrow,
                                color: Colors.white,
                              ),
                              onPressed: () async {
                                _userInteracted();
                                if (widget.player.state.playing) {
                                  await widget.player.pause();
                                } else {
                                  await widget.player.play();
                                }
                                _scheduleHide();
                              },
                            ),
                          ),
                        ),
                        _ControlButton(
                          icon: Icons.forward_10,
                          label: '',
                          onPressed: () {
                            _userInteracted();
                            widget.onSeekForward();
                          },
                        ),
                        _ControlButton(
                          icon: Icons.skip_next,
                          label: '',
                          onPressed: widget.hasNext
                              ? () {
                                  _userInteracted();
                                  widget.onNext();
                                }
                              : null,
                        ),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        colors: [Colors.black87, Colors.transparent],
                      ),
                    ),
                    // In compact (portrait box) the video isn't at the
                    // screen bottom: no nav-bar inset pushing the bar up.
                    child: SafeArea(
                      top: false,
                      bottom: !widget.compact,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '${_fmt(Duration(milliseconds: (_sliderValue * 1000).round()))} / ${_fmt(_duration)}',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                    ),
                                  ),
                                  if (widget.remoteTimes != null)
                                    for (final rt in widget.remoteTimes!)
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          left: 10,
                                        ),
                                        child: Text(
                                          '${rt.name.split(' ').first} ${_fmt(_projectRemote(rt))}',
                                          style: TextStyle(
                                            color:
                                                widget.remoteTimeColor ??
                                                const Color(0xFF00C2D8),
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                ],
                              ),
                            ),
                          ),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final w = constraints.maxWidth;
                              const inset = 6.0; // thumb travel inset
                              final remote = _remotePos;
                              final frac =
                                  (remote != null &&
                                      _duration.inMilliseconds > 0)
                                  ? (remote.inMilliseconds /
                                            _duration.inMilliseconds)
                                        .clamp(0.0, 1.0)
                                  : null;
                              final remoteColor = widget.remoteIsHost
                                  ? _kHostBarColor
                                  : _kGuestBarColor;
                              return Stack(
                                alignment: Alignment.centerLeft,
                                children: [
                                  // Other person's minute: colored
                                  // segment + diamond marker.
                                  if (frac != null && frac > 0)
                                    Positioned(
                                      left: inset,
                                      top: 0,
                                      bottom: 0,
                                      child: Center(
                                        child: Container(
                                          width: frac * (w - 2 * inset),
                                          height: 5,
                                          decoration: BoxDecoration(
                                            color: remoteColor.withValues(
                                              alpha: 0.85,
                                            ),
                                            borderRadius: BorderRadius.circular(
                                              2,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  SliderTheme(
                                    data: SliderTheme.of(context).copyWith(
                                      trackHeight: 2,
                                      activeTrackColor: widget.progressColor,
                                      thumbColor: widget.progressColor,
                                      thumbShape: const RoundSliderThumbShape(
                                        enabledThumbRadius: 6,
                                      ),
                                    ),
                                    child: Slider(
                                      focusNode: _progressFocusNode,
                                      value: _sliderValue.clamp(
                                        0.0,
                                        _maxSeconds,
                                      ),
                                      max: _maxSeconds > 0 ? _maxSeconds : 1.0,
                                      onChanged: _maxSeconds <= 0
                                          ? null
                                          : (v) {
                                              _userInteracted();
                                              setState(() => _dragSeconds = v);
                                            },
                                      onChangeEnd: (v) async {
                                        _userInteracted();
                                        setState(() => _dragSeconds = null);
                                        await widget.player.seek(
                                          Duration(
                                            milliseconds: (v * 1000).round(),
                                          ),
                                        );
                                        _scheduleHide();
                                      },
                                    ),
                                  ),
                                  if (frac != null)
                                    Positioned(
                                      left: inset + frac * (w - 2 * inset) - 10,
                                      top: 0,
                                      bottom: 0,
                                      child: Center(
                                        child: Container(
                                          width: 20,
                                          height: 20,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: remoteColor,
                                            border: Border.all(
                                              color: remoteColor,
                                              width: 2,
                                            ),
                                          ),
                                          child: UserAvatar(
                                            name: widget
                                                .remoteListenable
                                                ?.value
                                                ?.name,
                                            url: widget
                                                .remoteListenable
                                                ?.value
                                                ?.avatarUrl,
                                            size: 16,
                                            fallbackColor: remoteColor,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: 2),
                        ],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  right: 12,
                  bottom: widget.compact ? 44 : 52,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.showVolume) ...[
                        if (_volumeOpen)
                          Container(
                            width: 120,
                            margin: const EdgeInsets.only(right: 8),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.45),
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: Slider(
                              value: _sliderVolume.clamp(0.0, 100.0),
                              min: 0,
                              max: 100,
                              activeColor: const Color(0xFF00C2D8),
                              inactiveColor: Colors.white24,
                              onChangeStart: (_) => _volumeDragging = true,
                              onChangeEnd: (_) => _volumeDragging = false,
                              onChanged: (v) {
                                setState(() => _sliderVolume = v);
                                widget.onVolumeChanged?.call(v);
                              },
                            ),
                          ),
                        _circleIconButton(
                          icon: _volumeIcon(),
                          tooltip: 'Volumen',
                          onPressed: () =>
                              setState(() => _volumeOpen = !_volumeOpen),
                        ),
                        const SizedBox(width: 8),
                      ],
                      if (widget.onSyncNow != null) ...[
                        _circleIconButton(
                          icon: Icons.sync_alt,
                          tooltip: 'Sincronizar',
                          onPressed: widget.onSyncNow!,
                        ),
                        const SizedBox(width: 8),
                      ],
                      if (widget.onToggleFullscreen != null)
                        _circleIconButton(
                          icon: widget.isFullscreen
                              ? Icons.fullscreen_exit
                              : Icons.fullscreen,
                          tooltip: widget.isFullscreen
                              ? 'Salir de pantalla completa'
                              : 'Pantalla completa',
                          onPressed: widget.onToggleFullscreen!,
                        ),
                    ],
                  ),
                ),
              ],
              // Gamepad hint, tucked in the corner so it never blocks the
              // center of the screen.
              if (_visible && GamepadScope.of(context).connected)
                Positioned(
                  right: 16,
                  bottom: 16,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        GamepadButtonGlyph(button: 'B', size: 14),
                        SizedBox(width: 6),
                        Text(
                          'Para volver',
                          style: TextStyle(color: Colors.white70, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ControlButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  const _ControlButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final color = enabled ? Colors.white : Colors.white24;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Container(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.black.withValues(alpha: enabled ? 0.45 : 0.25),
        ),
        child: IconButton(
          iconSize: 20,
          padding: const EdgeInsets.all(8),
          constraints: const BoxConstraints(),
          icon: Icon(icon, color: color),
          onPressed: onPressed,
        ),
      ),
    );
  }
}
