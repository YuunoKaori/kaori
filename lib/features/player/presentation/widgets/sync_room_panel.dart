import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'package:api_animeav1_scrapper/api_animeav1_scrapper.dart'
    show CatalogAnimeDto;

import 'package:aniku/core/account/account_service.dart';
import 'package:aniku/core/networking/api_client.dart';
import 'package:aniku/features/account/data/friends_service.dart';
import 'package:aniku/features/account/data/room_invite_service.dart';
import 'package:aniku/features/account/presentation/pages/friends_page.dart';
import 'package:aniku/features/player/data/sync_room_service.dart';
import 'package:aniku/shared/domain/entities/anime.dart';
import 'package:aniku/shared/widgets/focusable_card.dart';
import 'package:aniku/shared/widgets/kaori_icon.dart';
import 'package:aniku/shared/widgets/kaori_image.dart';
import 'package:aniku/shared/widgets/sao_panel.dart';
import 'package:aniku/shared/widgets/user_avatar.dart';

/// Dialog wrapper used from inside the player.
class SyncRoomPanel extends StatelessWidget {
  final SyncRoomController controller;
  final String? slug;
  final int? episode;
  final VoidCallback onGoToHostEpisode;

  const SyncRoomPanel({
    super.key,
    required this.controller,
    required this.slug,
    required this.episode,
    required this.onGoToHostEpisode,
  });

  @override
  Widget build(BuildContext context) {
    return Dialog(
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600, maxHeight: 720),
        child: SyncRoomBody(
          controller: controller,
          slug: slug,
          episode: episode,
          onGoToHostEpisode: onGoToHostEpisode,
          onClose: () => Navigator.of(context).pop(),
        ),
      ),
    );
  }
}

/// Room body shared by the player dialog and the full-page lobby
/// (Inicio → Ver juntos). The room lives in the shared controller, so it
/// survives navigating away from the player: guests can chat/call while
/// the host is still choosing what to watch.
class SyncRoomBody extends StatefulWidget {
  final SyncRoomController controller;
  final String? slug;
  final int? episode;
  final VoidCallback onGoToHostEpisode;
  final VoidCallback? onClose;

  /// Portrait player layout: chat-first (no camera tiles/toggles — the
  /// floating layer already covers calls), slim anime header.
  final bool compact;

  /// Opens a suggested anime's detail page (host side; null hides the
  /// suggestion actions).
  final ValueChanged<String>? onOpenSuggestion;

  /// Show participants (avatar + first name) in the panel title line.
  /// The lobby page turns this off and shows them in its AppBar instead.
  final bool participantsInTitleLine;

  const SyncRoomBody({
    super.key,
    required this.controller,
    required this.slug,
    required this.episode,
    required this.onGoToHostEpisode,
    this.onClose,
    this.compact = false,
    this.onOpenSuggestion,
    this.participantsInTitleLine = true,
  });

  @override
  State<SyncRoomBody> createState() => _SyncRoomBodyState();
}

class _SyncRoomBodyState extends State<SyncRoomBody> {
  final TextEditingController _codeController = TextEditingController();
  final TextEditingController _chatController = TextEditingController();
  final ScrollController _chatScroll = ScrollController();
  bool _makePublic = false;
  late Future<List<PublicRoom>> _publicRoomsFuture;
  Timer? _latencyTimer;
  int? _callLatencyMs;
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;
  List<CatalogAnimeDto> _searchResults = [];
  bool _searchingAnimes = false;
  final FocusNode _chatFocus = FocusNode();

  static const _kEmojis = [
    '😀',
    '😂',
    '😍',
    '😎',
    '🔥',
    '❤️',
    '👍',
    '👏',
    '😮',
    '😢',
    '🤔',
    '🙏',
    '💯',
    '🎉',
    '⚡',
    '🌸',
    '👀',
    '💀',
    '✨',
    '🫡',
    '😴',
    '🤣',
    '🥹',
    '👌',
  ];

  void _focusChat() {
    if (mounted) _chatFocus.requestFocus();
  }

  Future<void> _showEmojiInsert() async {
    final emoji = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Emojis'),
        content: SizedBox(
          width: 320,
          child: GridView.count(
            crossAxisCount: 6,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              for (final e in _kEmojis)
                InkWell(
                  onTap: () => Navigator.pop(ctx, e),
                  child: Center(
                    child: Text(e, style: const TextStyle(fontSize: 24)),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (emoji == null || !mounted) return;
    final text = _chatController.text;
    final sel = _chatController.selection;
    final start = sel.start < 0 ? text.length : sel.start;
    final end = sel.end < 0 ? text.length : sel.end;
    final next = text.replaceRange(start, end, emoji);
    _chatController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + emoji.length),
    );
    _chatFocus.requestFocus();
  }

  SyncRoomController get _room => widget.controller;

  @override
  void initState() {
    super.initState();
    _room.chatFocusRequest.addListener(_focusChat);
    _publicRoomsFuture = SyncRoomController.fetchPublicRooms();
    // Call latency (WebRTC round-trip) refreshed while in a call.
    _latencyTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (!mounted || !_room.joined || !_room.callReady) return;
      final ms = await _room.call.getCallLatencyMs();
      if (mounted && ms != _callLatencyMs) {
        setState(() => _callLatencyMs = ms);
      }
    });
  }

  @override
  void dispose() {
    _latencyTimer?.cancel();
    _searchDebounce?.cancel();
    _room.chatFocusRequest.removeListener(_focusChat);
    _chatFocus.dispose();
    _searchController.dispose();
    _codeController.dispose();
    _chatController.dispose();
    _chatScroll.dispose();
    super.dispose();
  }

  void _onSearchChanged(String query) {
    _searchDebounce?.cancel();
    final q = query.trim();
    if (q.length < 2) {
      if (_searchResults.isNotEmpty) {
        setState(() => _searchResults = []);
      }
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 350), () async {
      if (!mounted) return;
      setState(() => _searchingAnimes = true);
      try {
        final page = await ApiClient.shared.searchAnime(q);
        if (!mounted) return;
        setState(() {
          _searchResults = page.animes;
          _searchingAnimes = false;
        });
      } catch (_) {
        if (mounted) setState(() => _searchingAnimes = false);
      }
    });
  }

  /// True when the keyboard OVERLAYS the window (pan mode, e.g.
  /// HyperOS) instead of resizing it: detected by comparing
  /// size+insets against the real view height. In pan mode the chat
  /// input is rendered as an overlay floating above the keyboard.
  bool _keyboardPans(BuildContext context) {
    final mq = MediaQuery.of(context);
    final kb = mq.viewInsets.bottom;
    if (kb <= 0) return false;
    final view = View.of(context);
    final realH = view.physicalSize.height / view.devicePixelRatio;
    final resized = (mq.size.height + kb) <= realH + 2;
    return !resized;
  }

  String _fmtMs(int ms) {
    final d = Duration(milliseconds: ms);
    final m = d.inMinutes;
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Color _latencyColor(int ms) {
    if (ms < 150) return const Color(0xFF69F0AE);
    if (ms < 400) return const Color(0xFFFFB300);
    return const Color(0xFFFF5252);
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Amigos window from the room screen: friends/search live, and in
  /// invite mode each friend's + sends them this room's code (they
  /// get a floating accept card on their device).
  void _openFriends({bool inviteMode = false}) {
    unawaited(
      Navigator.push<void>(
        context,
        MaterialPageRoute<void>(
          builder: (_) => FriendsPage(
            inviteMode: inviteMode,
            onInviteFriend: inviteMode ? _inviteFriendToRoom : null,
          ),
        ),
      ),
    );
  }

  Future<void> _inviteFriendToRoom(FriendCandidate friend) async {
    final code = _room.code;
    if (code == null || !_room.joined) {
      _snack('Crea tu sala primero y luego invítalos desde el código.');
      return;
    }
    final ok = await RoomInviteService.instance.sendInvite(
      friend.id,
      roomCode: code,
      slug: widget.slug,
      episode: widget.episode,
    );
    if (!mounted) return;
    _snack(
      ok
          ? 'Invitación enviada a ${friend.username} ✓'
          : 'No se pudo enviar la invitación a ${friend.username}',
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_room, _room.call]),
      builder: (context, _) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.participantsInTitleLine || widget.onClose != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 4),
              child: Row(
                children: [
                  // Participants live IN the title line (WhatsApp-style):
                  // avatar + first name for each person in the room.
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final p in _room.participants) ...[
                            UserAvatar(
                              name: p.name,
                              url: p.id == _room.localUserId
                                  ? _room.avatarUrlFor(p.id)
                                  : p.avatarUrl,
                              localPath: p.id == _room.localUserId
                                  ? AccountService.instance.localAvatarPath
                                  : null,
                              size: 22,
                              fallbackColor: p.isHost
                                  ? const Color(0xFF00E5FF)
                                  : const Color(0xFFFFB300),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              p.id == _room.localUserId
                                  ? '${p.name.split(' ').firstOrNull ?? p.name} (tú)'
                                  : (p.name.split(' ').firstOrNull ?? p.name),
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (_room.isHost &&
                                _room.guestReady &&
                                p.id != _room.localUserId) ...[
                              const SizedBox(width: 4),
                              const Text(
                                '✓ Listo',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFFB6FF00),
                                ),
                              ),
                            ],
                            const SizedBox(width: 12),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (widget.onClose != null)
                    IconButton(
                      tooltip: 'Cerrar',
                      icon: const KaoriIcon(KaoriIconKind.close, size: 20),
                      onPressed: widget.onClose,
                    ),
                ],
              ),
            ),
          if (widget.participantsInTitleLine || widget.onClose != null)
            const Divider(height: 1),
          if (!_room.joined)
            Flexible(child: SingleChildScrollView(child: _buildLobby()))
          else
            _buildRoom(),
        ],
      ),
    );
  }

  Widget _buildLobby() {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_room.joining) ...[
            const LinearProgressIndicator(
              color: Color(0xFF00E5FF),
              backgroundColor: Color(0xFF1A2338),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Conectando a la sala… (reintenta solo si falla)',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => _room.retryNow(),
                  child: const Text('Reintentar ahora'),
                ),
              ],
            ),
            const SizedBox(height: 10),
          ],
          const Text(
            'Conéctate a un anfitrión y espera con él mientras elige qué '
            'ver: podrán chatear y hacer llamada de voz/video desde ahora. '
            'Cuando reproduzca un episodio, podrás unirte a verlo con un toque.',
            style: TextStyle(fontSize: 13.5),
          ),
          // The anime being shared (when creating/joining from it):
          // cover, synopsis and full details for the other person.
          if (widget.slug != null) ...[
            const SizedBox(height: 14),
            _HostAnimeCard(slug: widget.slug!, episode: widget.episode),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Sala pública'),
                    Text(
                      'Aparece en la lista para que cualquiera pueda unirse con un toque',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              _PanelToggle(
                value: _makePublic,
                onChanged: (v) => setState(() => _makePublic = v),
              ),
            ],
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: () async {
              await _room.createRoom(
                slug: widget.slug,
                episode: widget.episode,
                publicRoom: _makePublic,
              );
              if (mounted) {
                _snack(
                  'Sala creada: ${_room.code}. Pásale el código a tu amigo.',
                );
              }
            },
            icon: const KaoriIcon(KaoriIconKind.plus, size: 18),
            label: const Text('Crear sala'),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: () => _openFriends(),
                icon: const KaoriIcon(KaoriIconKind.people, size: 17),
                label: const Text('Amigos'),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _codeController,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'Código de la sala',
                    hintText: 'ABC123',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: () async {
                  final code = _codeController.text.trim();
                  if (code.isEmpty) return;
                  await _room.joinRoom(
                    code,
                    slug: widget.slug,
                    episode: widget.episode,
                  );
                },
                child: const Text('Unirse'),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'SALAS PÚBLICAS AHORA',
                  style: TextStyle(
                    fontFamily: 'Rajdhani',
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.1,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Actualizar',
                icon: const KaoriIcon(KaoriIconKind.refresh, size: 18),
                onPressed: () => setState(() {
                  _publicRoomsFuture = SyncRoomController.fetchPublicRooms();
                }),
              ),
            ],
          ),
          FutureBuilder<List<PublicRoom>>(
            future: _publicRoomsFuture,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Center(
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                );
              }
              final rooms = snapshot.data ?? [];
              if (rooms.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    'No hay salas públicas ahora. Crea la tuya y actívala arriba.',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                );
              }
              return ListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                padding: EdgeInsets.zero,
                itemCount: rooms.length,
                itemBuilder: (context, index) {
                  final room = rooms[index];
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: FocusableCard(
                      chamfer: 8,
                      onTap: () async {
                        await _room.joinRoom(
                          room.code,
                          slug: widget.slug,
                          episode: widget.episode,
                        );
                        if (mounted) {
                          _snack('Te uniste a la sala de ${room.hostName}.');
                        }
                      },
                      child: Container(
                        color: const Color(0xFF0D1428),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    room.displayTitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontFamily: 'Rajdhani',
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                                  Text(
                                    'Ep. ${room.episode} · de ${room.hostName}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Colors.white54,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Text(
                              'Unirse',
                              style: TextStyle(
                                fontFamily: 'Rajdhani',
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF00E5FF),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildRoom() {
    final host = _room.participants.where((p) => p.isHost).firstOrNull;
    final hostPlaying =
        host != null && host.state == 'playing' && host.slug != null;
    final mismatch =
        hostPlaying &&
        (widget.slug == null ||
            host.slug != widget.slug ||
            host.episode != widget.episode);
    final remoteStreams = _room.call.remoteStreams;
    final pans = _keyboardPans(context);
    final showForceEpisode =
        _room.isHost &&
        widget.slug != null &&
        _room.participants.any(
          (p) =>
              p.id != _room.localUserId &&
              !p.isHost &&
              p.state == 'playing' &&
              (p.slug != widget.slug || p.episode != widget.episode),
        );
    // One-line status of the OTHER person (playing/paused/waiting).
    String? statusText;
    final otherP = _room.participants
        .where((p) => p.id != _room.localUserId)
        .firstOrNull;
    if (otherP != null) {
      final first = otherP.name.split(' ').firstOrNull ?? otherP.name;
      final st = _room.stateFor(otherP.id);
      if (st != null && st.playing) {
        statusText = '$first está reproduciendo';
      } else if (st != null) {
        final proj = _room.projectedPositionMsFor(otherP.id) ?? st.positionMs;
        statusText = proj < 5000
            ? 'esperándote para comenzar'
            : 'pausado en ${_fmtMs(proj)}';
      } else {
        statusText = otherP.state == 'playing'
            ? '$first está viendo algo'
            : '$first está buscando anime…';
      }
    }

    return Flexible(
      child: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                child: Row(
                  children: [
                    Text(
                      'Sala ',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    // Full code, never ellipsized.
                    Text(
                      _room.code ?? '',
                      style: TextStyle(
                        fontFamily: 'Rajdhani',
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 2,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 2),
                    IconButton(
                      tooltip: 'Copiar código',
                      icon: const KaoriIcon(KaoriIconKind.layers, size: 16),
                      onPressed: () async {
                        await Clipboard.setData(
                          ClipboardData(text: _room.code ?? ''),
                        );
                        _snack('Código copiado: ${_room.code}');
                      },
                    ),
                    TextButton.icon(
                      onPressed: () => _openFriends(inviteMode: true),
                      icon: const KaoriIcon(KaoriIconKind.people, size: 17),
                      label: const Text('Amigos'),
                    ),
                    const Spacer(),
                    // Latencies + status + Sincronizar share the code
                    // line at a legible size (cluster scales if tight).
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_room.lastSyncAgeMs != null)
                              Text(
                                '${_room.lastSyncAgeMs} ms',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: _latencyColor(_room.lastSyncAgeMs!),
                                ),
                              ),
                            if (_room.callReady) ...[
                              const SizedBox(width: 6),
                              Text(
                                _room.call.callStatusText,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: _room.call.callStatus == 'connected'
                                      ? const Color(0xFF69F0AE)
                                      : _room.call.callStatus == 'failed'
                                      ? const Color(0xFFFF5252)
                                      : const Color(0xFFFFB300),
                                ),
                              ),
                              if (_callLatencyMs != null) ...[
                                const SizedBox(width: 6),
                                Text(
                                  '${_callLatencyMs} ms',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: _latencyColor(_callLatencyMs!),
                                  ),
                                ),
                              ],
                            ],
                            TextButton.icon(
                              onPressed: () => _room.forceSyncNow(),
                              icon: const Icon(Icons.sync_alt, size: 14),
                              label: const Text(
                                'Sincronizar',
                                style: TextStyle(fontSize: 12.5),
                              ),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                ),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const Text(
                      'Salir',
                      style: TextStyle(fontSize: 12, color: Color(0xFFFF5252)),
                    ),
                    IconButton(
                      tooltip: 'Salir de la sala',
                      icon: const Icon(
                        Icons.exit_to_app,
                        color: Color(0xFFFF5252),
                        size: 20,
                      ),
                      onPressed: () async {
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('¿Salir de la sala?'),
                            content: const Text(
                              'Dejarás de estar sincronizado y la llamada se cortará.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: const Text('Cancelar'),
                              ),
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, true),
                                style: TextButton.styleFrom(
                                  foregroundColor: const Color(0xFFFF5252),
                                ),
                                child: const Text('Salir'),
                              ),
                            ],
                          ),
                        );
                        if (ok == true) await _room.leave();
                      },
                    ),
                  ],
                ),
              ),
              // Discreet reconnection strip (replaces the old popup).
              if (_room.joining && _room.wantRoom)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Reconectando a la sala…',
                          style: TextStyle(fontSize: 11, color: Colors.amber),
                        ),
                      ),
                      TextButton(
                        onPressed: () => _room.retryNow(),
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text(
                          'Reintentar',
                          style: TextStyle(fontSize: 11),
                        ),
                      ),
                    ],
                  ),
                ),
              // Incoming/outgoing call controls.
              if (_room.incomingCall != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
                  child: Container(
                    color: const Color(0xFF1A2338),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.call_received, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${_room.incomingCall!.fromName} (${_room.incomingCall!.kind})',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                        FilledButton.icon(
                          onPressed: () => _room.acceptCall(),
                          icon: const Icon(Icons.call, size: 15),
                          label: const Text('Contestar'),
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF2E7D32),
                          ),
                        ),
                        const SizedBox(width: 6),
                        OutlinedButton.icon(
                          onPressed: () => _room.rejectCall(),
                          icon: const Icon(Icons.call_end, size: 15),
                          label: const Text('Rechazar'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFFFF5252),
                            side: const BorderSide(color: Color(0xFFFF5252)),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else if (_room.outgoingRing)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Llamando… esperando respuesta',
                          style: TextStyle(fontSize: 11.5, color: Colors.amber),
                        ),
                      ),
                      TextButton(
                        onPressed: () => _room.cancelOutgoingCall(),
                        style: TextButton.styleFrom(
                          foregroundColor: const Color(0xFFFF5252),
                        ),
                        child: const Text('Cancelar'),
                      ),
                    ],
                  ),
                ),
              // (Host status text removed: the anime card below already
              // says what the host is watching, with its episode.)
              // (The old big mismatch banner was redundant with the
              // status line under the anime card — removed.)
              // What the host is watching: cover + synopsis + full details.
              if (hostPlaying)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
                  child: _HostAnimeCard(
                    slug: host.slug!,
                    compact: widget.compact,
                    episode: host.episode,
                  ),
                ),
              // Other person's live status, right under the anime details
              // (prominent, with the join action when episodes differ).
              if (statusText != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        statusText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (mismatch && !_room.isHost) ...[
                        const SizedBox(height: 8),
                        FilledButton.icon(
                          onPressed: widget.onGoToHostEpisode,
                          icon: const Icon(Icons.play_arrow, size: 18),
                          label: const Text('Unirse a ver'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(40),
                            textStyle: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              // Guest suggestion arriving at the host.
              if (_room.pendingSuggestion != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
                  child: Container(
                    color: const Color(0xFF0D2B1E),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.lightbulb_outline,
                          size: 18,
                          color: Color(0xFFB6FF00),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${_room.pendingSuggestion!.fromName} sugiere: ${_room.pendingSuggestion!.title}',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                        TextButton(
                          onPressed: () {
                            final slug = _room.pendingSuggestion!.slug;
                            _room.clearSuggestion();
                            if (widget.onOpenSuggestion != null) {
                              widget.onOpenSuggestion!(slug);
                            } else {
                              _snack(
                                'Sugerencia: ${_room.pendingSuggestion?.title ?? ''}',
                              );
                            }
                          },
                          child: const Text('Ver'),
                        ),
                        TextButton(
                          onPressed: () => _room.clearSuggestion(),
                          child: const Text('Descartar'),
                        ),
                      ],
                    ),
                  ),
                ),
              // Guest real-time search: suggest an anime to the host.
              // Only in the lobby room screen — never while watching.
              if (!_room.isHost && widget.slug == null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _searchController,
                        onChanged: _onSearchChanged,
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: 'Buscar anime para sugerir al anfitrión…',
                          prefixIcon: const Icon(Icons.search, size: 18),
                          suffixIcon: _searchingAnimes
                              ? const Padding(
                                  padding: EdgeInsets.all(10),
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : null,
                        ),
                      ),
                      if (_searchResults.isNotEmpty)
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 190),
                          child: ListView.builder(
                            shrinkWrap: true,
                            itemCount: _searchResults.length,
                            itemBuilder: (context, i) {
                              final a = _searchResults[i];
                              return ListTile(
                                dense: true,
                                leading: a.coverUrl != null
                                    ? SizedBox(
                                        width: 34,
                                        height: 48,
                                        child: KaoriImage(
                                          url: a.coverUrl!,
                                          placeholderIcon: KaoriIconKind.image,
                                        ),
                                      )
                                    : const Icon(Icons.image_outlined),
                                title: Text(
                                  a.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  (a.type ?? '') +
                                      (a.status != null
                                          ? ' · ${a.status}'
                                          : ''),
                                  style: const TextStyle(fontSize: 11),
                                ),
                                trailing: const Text(
                                  'Sugerir',
                                  style: TextStyle(
                                    color: Color(0xFF00E5FF),
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12,
                                  ),
                                ),
                                onTap: () async {
                                  await _room.sendSuggest(a.slug, a.title);
                                  _searchController.clear();
                                  setState(() => _searchResults = []);
                                  _snack('Sugerencia enviada al anfitrión');
                                },
                              );
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              // (Status line lives under the anime card now.)
              // Only the rare rows remain here (latencies/sync moved to
              // the code line above): guest-ready + force episode.
              if ((_room.isHost && _room.guestReady) || showForceEpisode)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 2,
                  ),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (showForceEpisode)
                        FilledButton.tonalIcon(
                          onPressed: () => _room.forceGuestToEpisode(
                            widget.slug!,
                            widget.episode ?? 0,
                          ),
                          icon: const Icon(Icons.swap_horiz, size: 16),
                          label: const Text('Forzar episodio al invitado'),
                        ),
                    ],
                  ),
                ),
              // Host decision: guests join and follow with my server.
              if (_room.isHost)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Invitados con mi servidor'),
                            Text(
                              _room.announcedServer == null
                                  ? 'Al unirse y cuando cambie de servidor, ellos también cambian al mismo'
                                  : 'Al unirse y cuando cambie de servidor, ellos también cambian al mismo (ahora: ${_room.announcedServer})',
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      _PanelToggle(
                        value: _room.followServer,
                        onChanged: (v) => unawaited(_room.setFollowServer(v)),
                      ),
                    ],
                  ),
                )
              else if (_room.hostParticipant?.server != null &&
                  _room.hostParticipant?.slug == widget.slug)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
                  child: Row(
                    children: [
                      Icon(
                        Icons.dns_outlined,
                        size: 14,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _room.hostFollowServer
                              ? 'Siguiendo el servidor del anfitrión: ${_room.hostParticipant!.server}'
                              : 'El anfitrión no sigue su servidor (el tuyo es libre)',
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              if (_room.callReady && !widget.compact)
                SizedBox(
                  height: 132,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    children: [
                      _VideoTile(
                        label: 'Tú',
                        stream: _room.call.localStream,
                        renderer: _room.call.localRenderer,
                        mirror: true,
                        camOn: _room.camOn,
                      ),
                      for (final entry in remoteStreams.entries)
                        _VideoTile(
                          label: _nameFor(entry.key),
                          stream: entry.value,
                          renderer: _room.call.remoteRendererFor(entry.key),
                        ),
                    ],
                  ),
                ),
              if (!widget.compact)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Row(
                    children: [
                      _CallToggle(
                        label: _room.micOn ? 'Micrófono' : 'Sin micrófono',
                        icon: KaoriIconKind.layers,
                        active: _room.micOn,
                        onTap: () => _room.setMic(!_room.micOn),
                      ),
                      const SizedBox(width: 8),
                      _CallToggle(
                        label: _room.camOn ? 'Cámara' : 'Sin cámara',
                        icon: KaoriIconKind.eye,
                        active: _room.camOn,
                        onTap: () => _room.setCam(!_room.camOn),
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'La llamada es opcional: sin activarla solo hay sincronización y chat.',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Colors.white54,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  controller: _chatScroll,
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                  itemCount: _room.messages.length,
                  itemBuilder: (context, index) {
                    final m = _room.messages[index];
                    final mine = m.senderId == _room.localUserId;
                    final service = AccountService.instance;
                    final senderName = mine
                        ? 'Tú'
                        : (m.senderName.split(' ').firstOrNull ?? m.senderName);
                    final avatar = UserAvatar(
                      name: mine ? _room.localName : m.senderName,
                      url: _room.avatarUrlFor(m.senderId),
                      localPath: mine ? service.localAvatarPath : null,
                      size: 26,
                      fallbackColor: mine
                          ? const Color(0xFF00E5FF)
                          : const Color(0xFFFFB300),
                    );
                    final bubble = ClipPath(
                      clipper: const ChamferClipper(tr: 8, bl: 6),
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 300),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 7,
                        ),
                        color: mine
                            ? const Color(0xFF00B8D4)
                            : const Color(0xFF131B33),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              senderName,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                decoration: TextDecoration.none,
                                color: mine
                                    ? const Color(0xFF00333D)
                                    : const Color(0xFF00E5FF),
                              ),
                            ),
                            Text(
                              m.text,
                              style: TextStyle(
                                fontSize: 13,
                                decoration: TextDecoration.none,
                                color: mine
                                    ? const Color(0xFF00222B)
                                    : Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                    return Align(
                      alignment: mine
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                      child: IntrinsicHeight(
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: mine
                                ? [
                                    Flexible(child: bubble),
                                    const SizedBox(width: 6),
                                    avatar,
                                  ]
                                : [
                                    avatar,
                                    const SizedBox(width: 6),
                                    Flexible(child: bubble),
                                  ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              if (!pans) _chatInputRow(context, overlay: false),
            ],
          ),
          // Pan-mode devices (HyperOS): the input floats ABOVE the
          // keyboard, over everything, instead of hiding under it.
          if (pans)
            Positioned(
              left: 0,
              right: 0,
              bottom: MediaQuery.of(context).viewInsets.bottom,
              child: ColoredBox(
                color: const Color(0xFF0D1428),
                child: _chatInputRow(context, overlay: true),
              ),
            ),
        ],
      ),
    );
  }

  Widget _chatInputRow(BuildContext context, {required bool overlay}) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        12,
        4,
        12,
        overlay ? 12 : 12 + MediaQuery.of(context).viewPadding.bottom,
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _chatController,
              focusNode: _chatFocus,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              minLines: 1,
              maxLines: 4,
              decoration: const InputDecoration(
                hintText: 'Escribe un mensaje…',
                isDense: true,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Emojis',
            icon: const Icon(Icons.emoji_emotions_outlined, size: 20),
            onPressed: _showEmojiInsert,
          ),
          FilledButton(onPressed: _sendChat, child: const Text('Enviar')),
        ],
      ),
    );
  }

  String _nameFor(String userId) {
    for (final p in _room.participants) {
      if (p.id == userId) return p.name;
    }
    return 'Invitado';
  }

  void _sendChat() {
    final text = _chatController.text;
    if (text.trim().isEmpty) return;
    _chatController.clear();
    _room.sendChat(text);
    // Came from the floating write button? Back to fullscreen now.
    if (_room.consumeReturnArmed()) {
      _room.returnToFullscreen.value++;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_chatScroll.hasClients) {
        _chatScroll.animateTo(
          _chatScroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }
}

/// The anime being shared in the room: cover, synopsis and full
/// details (episodes, type, status, score, genres) so the other
/// person can read what the host is watching/choosing.
class _HostAnimeCard extends StatefulWidget {
  final String slug;
  final bool compact;
  final int? episode;

  const _HostAnimeCard({
    required this.slug,
    this.compact = false,
    this.episode,
  });

  @override
  State<_HostAnimeCard> createState() => _HostAnimeCardState();
}

class _HostAnimeCardState extends State<_HostAnimeCard> {
  Anime? _anime;
  int _episodes = 0;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_HostAnimeCard old) {
    super.didUpdateWidget(old);
    if (old.slug != widget.slug) _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _anime = null;
    });
    try {
      final results = await Future.wait([
        ApiClient.shared.getAnimeDetails(widget.slug),
        ApiClient.shared.getAnimeEpisodes(widget.slug),
      ]);
      if (!mounted) return;
      final anime = results[0] as Anime?;
      final eps = results[1] as List;
      setState(() {
        _anime = anime;
        _episodes = eps.length;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Widget _metaChip(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      color: const Color(0xFF131B33),
      child: Text(
        text,
        style: const TextStyle(fontSize: 10.5, color: Colors.white70),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 10),
        child: LinearProgressIndicator(
          color: Color(0xFF00E5FF),
          backgroundColor: Color(0xFF1A2338),
        ),
      );
    }
    final a = _anime;
    if (a == null) return const SizedBox.shrink();
    final meta = [
      if (a.category != null) a.category!.name,
      a.status.displayName,
      if (a.score != null) '★ ${a.score!.toStringAsFixed(1)}',
      if (_episodes > 0) '$_episodes episodios',
      if (widget.episode != null) 'Ep. ${widget.episode}',
      if (a.year != null) a.year!,
      if (a.season != null) a.season!,
    ];
    if (widget.compact) {
      // Lobby-minimal: cover, title, EPISODE (bold, prominent), then
      // just type + score last.
      final typeScore = [
        if (a.category != null) a.category!.name,
        if (a.score != null) '★ ${a.score!.toStringAsFixed(1)}',
      ].join(' · ');
      return Row(
        children: [
          SizedBox(
            width: 40,
            height: 56,
            child: KaoriImage(
              url: a.coverUrl,
              placeholderIcon: KaoriIconKind.image,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  a.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: 'Rajdhani',
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (widget.episode != null)
                  Text(
                    'Episodio ${widget.episode}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF00E5FF),
                    ),
                  ),
                if (typeScore.isNotEmpty)
                  Text(
                    typeScore,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: Colors.white54),
                  ),
              ],
            ),
          ),
        ],
      );
    }
    return Container(
      color: const Color(0xFF0D1428),
      padding: const EdgeInsets.all(10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipPath(
            clipper: const ChamferClipper(tr: 8, bl: 6),
            child: SizedBox(
              width: 64,
              height: 92,
              child: KaoriImage(
                url: a.coverUrl,
                placeholderIcon: KaoriIconKind.image,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  a.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: 'Rajdhani',
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [for (final m in meta) _metaChip(m)],
                ),
                if (a.genres.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      for (final g in a.genres)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          color: const Color(
                            0xFF00E5FF,
                          ).withValues(alpha: 0.18),
                          child: Text(
                            g.name,
                            style: const TextStyle(
                              fontSize: 10.5,
                              color: Color(0xFF00E5FF),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
                if (a.synopsis != null && a.synopsis!.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    a.synopsis!,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Square chamfer toggle (matches the app's cut-corner language).
class _PanelToggle extends StatelessWidget {
  final bool value;
  final ValueChanged<bool> onChanged;

  const _PanelToggle({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return FocusableCard(
      chamfer: 6,
      onTap: () => onChanged(!value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 48,
        height: 26,
        color: value
            ? const Color(0xFF00E5FF).withValues(alpha: 0.35)
            : const Color(0xFF1A2338),
        child: Stack(
          children: [
            AnimatedPositioned(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              left: value ? 26 : 4,
              top: 4,
              width: 18,
              height: 18,
              child: ClipPath(
                clipper: const ChamferClipper(tr: 5, bl: 4),
                child: Container(
                  color: value ? const Color(0xFF00E5FF) : Colors.white54,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CallToggle extends StatelessWidget {
  final String label;
  final KaoriIconKind icon;
  final bool active;
  final VoidCallback onTap;

  const _CallToggle({
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return FocusableCard(
      chamfer: 8,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        color: active ? const Color(0xFF00E5FF) : const Color(0xFF131B33),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            KaoriIcon(
              icon,
              size: 17,
              color: active ? const Color(0xFF00222B) : Colors.white,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontFamily: 'Rajdhani',
                fontWeight: FontWeight.w700,
                fontSize: 13.5,
                color: active ? const Color(0xFF00222B) : Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VideoTile extends StatelessWidget {
  final String label;
  final MediaStream? stream;
  final RTCVideoRenderer? renderer;
  final bool mirror;
  final bool camOn;

  const _VideoTile({
    required this.label,
    required this.stream,
    required this.renderer,
    this.mirror = false,
    this.camOn = true,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ClipPath(
        clipper: const ChamferClipper(tr: 10, bl: 8),
        child: Container(
          width: 170,
          color: const Color(0xFF0D1428),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (stream != null && camOn && renderer != null) ...[
                RTCVideoView(
                  renderer!,
                  mirror: mirror,
                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                ),
              ] else
                const Center(
                  child: KaoriIcon(
                    KaoriIconKind.user,
                    size: 34,
                    color: Colors.white38,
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
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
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

// Remote video surfaces are owned by RoomCallService (one renderer per
// peer, created once when its stream arrives) and passed into _VideoTile
// as `renderer`. Widgets never create/dispose native renderers anymore:
// panel rebuilds used to dispose surfaces mid-call, which crashed the
// WebRTC stack when mic/cam toggled.
