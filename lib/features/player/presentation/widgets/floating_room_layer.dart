import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'package:aniku/core/account/account_service.dart';
import 'package:aniku/features/player/data/sync_room_service.dart';
import 'package:aniku/shared/widgets/sao_panel.dart';
import 'package:aniku/shared/widgets/user_avatar.dart';

/// Floating room controls shown over the WHOLE app while joined to a
/// "Ver juntos" room: chamfer mic/camera/chat buttons (edge) that fade
/// when idle, plus a draggable/resizable floating camera window pinned
/// to a screen corner. Mounted in MaterialApp.builder, above every
/// route (including the fullscreen player).
class FloatingRoomLayer extends StatefulWidget {
  final GlobalKey<NavigatorState> navigatorKey;

  const FloatingRoomLayer({super.key, required this.navigatorKey});

  @override
  State<FloatingRoomLayer> createState() => _FloatingRoomLayerState();
}

class _FloatingRoomLayerState extends State<FloatingRoomLayer> {
  SyncRoomController get _room => SyncRoomController.shared;

  bool _buttonsActive = true;
  Timer? _idleTimer;
  Offset? _remotePos;
  Offset? _localPos;
  // Floating windows visibility (both cameras). Hiding them never
  // cuts transmission — the camera BUTTON is the on/off switch.
  bool _hideAllWindows = false;
  double _camWidth = 150;
  // Floating game-style chat messages (left edge, 6s transient).
  bool _showAllFloat = false;
  bool _floatMsgVisible = false;
  int _seenMsgCount = 0;
  Timer? _floatMsgTimer;
  final ScrollController _floatScroll = ScrollController();
  final TextEditingController _floatChatController = TextEditingController();

  bool get _isDesktopChat =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  void _sendFloatChat() {
    final text = _floatChatController.text;
    if (text.trim().isEmpty) return;
    _floatChatController.clear();
    _room.sendChat(text);
  }

  void _poke() {
    if (!_buttonsActive) setState(() => _buttonsActive = true);
    _idleTimer?.cancel();
    _idleTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _buttonsActive = false);
    });
  }

  @override
  void initState() {
    super.initState();
    _poke();
    _seenMsgCount = _room.messages.length;
    _room.addListener(_onRoomForFloat);
  }

  void _onRoomForFloat() {
    final count = _room.messages.length;
    if (count == _seenMsgCount) return;
    final grew = count > _seenMsgCount;
    _seenMsgCount = count;
    if (grew && mounted) {
      if (_showAllFloat && _floatScroll.hasClients) {
        _floatScroll.animateTo(
          _floatScroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
      setState(() => _floatMsgVisible = true);
      _floatMsgTimer?.cancel();
      _floatMsgTimer = Timer(const Duration(seconds: 6), () {
        if (mounted) setState(() => _floatMsgVisible = false);
      });
    }
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    _floatMsgTimer?.cancel();
    _floatScroll.dispose();
    _floatChatController.dispose();
    _room.removeListener(_onRoomForFloat);
    super.dispose();
  }

  void _openNotificationsDialog() {
    _poke();
    final ctx = widget.navigatorKey.currentContext;
    if (ctx == null) return;
    final room = _room;
    showDialog<void>(
      context: ctx,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Notificaciones de la sala'),
        content: SizedBox(
          width: 360,
          child: room.roomNotifications.isEmpty
              ? const Text('Sin notificaciones todavía.')
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: room.roomNotifications.length,
                  itemBuilder: (context, i) {
                    final n =
                        room.roomNotifications[room.roomNotifications.length -
                            1 -
                            i];
                    final icon = switch (n.kind) {
                      'join' => Icons.person_add_outlined,
                      'ready' => Icons.check_circle_outline,
                      'suggest' => Icons.lightbulb_outline,
                      'host' => Icons.admin_panel_settings_outlined,
                      'reset' => Icons.restart_alt,
                      'force' => Icons.swap_horiz,
                      'audio' => Icons.music_note_outlined,
                      'tutorial' => Icons.school_outlined,
                      'call' => Icons.call_outlined,
                      _ => Icons.info_outline,
                    };
                    final hh = n.at.hour.toString().padLeft(2, '0');
                    final mm = n.at.minute.toString().padLeft(2, '0');
                    return ListTile(
                      dense: true,
                      leading: Icon(icon, size: 20),
                      title: Text(n.text, style: const TextStyle(fontSize: 13)),
                      trailing: Text(
                        '$hh:$mm',
                        style: const TextStyle(
                          fontSize: 11,
                          color: Colors.white54,
                        ),
                      ),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
    room.markNotificationsSeen();
  }

  Widget _floatBubble(SyncChatMessage m) {
    final mine = m.senderId == _room.localUserId;
    final name = mine
        ? 'Tú'
        : (m.senderName.split(' ').firstOrNull ?? m.senderName);
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        UserAvatar(
          name: mine ? _room.localName : m.senderName,
          url: _room.avatarUrlFor(m.senderId),
          localPath: mine ? AccountService.instance.localAvatarPath : null,
          size: 22,
          fallbackColor: mine
              ? const Color(0xFF00E5FF)
              : const Color(0xFFFFB300),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '$name: ',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    decoration: TextDecoration.none,
                    color: mine
                        ? const Color(0xFF00E5FF)
                        : const Color(0xFFFFB300),
                  ),
                ),
                TextSpan(
                  text: m.text,
                  style: const TextStyle(
                    fontSize: 12,
                    color: Colors.white,
                    decoration: TextDecoration.none,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
    // Each bubble carries its own translucent background (no underline
    // strip from a shared container) and slides up on arrival.
    return TweenAnimationBuilder<Offset>(
      key: ValueKey('${m.senderId}-${m.id}'),
      tween: Tween(begin: const Offset(0, 0.6), end: Offset.zero),
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOut,
      builder: (context, offset, child) => Transform.translate(
        offset: Offset(0, offset.dy * 16),
        child: Opacity(opacity: (1 - offset.dy).clamp(0.0, 1.0), child: child),
      ),
      child: ClipPath(
        clipper: const ChamferClipper(tr: 8, bl: 6),
        child: Container(
          color: Colors.black.withValues(alpha: 0.72),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: content,
        ),
      ),
    );
  }

  /// Fullscreen write button: drops to vertical (chat visible, input
  /// focused); sending the message returns to fullscreen landscape.
  void _onWriteTap() {
    _poke();
    final room = _room;
    if (room.onRequestVertical != null) {
      room.armReturnToFullscreen();
      room.onRequestVertical!();
      room.requestChatFocus();
    } else {
      _openChatDialog();
    }
  }

  /// Tap on the other person's camera: offer to hang up the call,
  /// then ask for confirmation before ending it (mic + camera off).
  void _onRemoteCamTap() {
    _poke();
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.call_end, color: Colors.redAccent),
              title: const Text('Colgar videollamada'),
              onTap: () {
                Navigator.pop(context);
                _confirmHangUp();
              },
            ),
            ListTile(
              leading: const Icon(Icons.exit_to_app, color: Colors.redAccent),
              title: const Text('Dejar la sala'),
              onTap: () {
                Navigator.pop(context);
                _confirmLeaveRoom();
              },
            ),
            ListTile(
              leading: const Icon(Icons.close),
              title: const Text('Cancelar'),
              onTap: () => Navigator.pop(context),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmHangUp() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Colgar la videollamada'),
        content: const Text(
          '¿Seguro que quieres colgar? Tu cámara y micrófono se apagarán.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
            ),
            child: const Text('Sí, colgar'),
          ),
        ],
      ),
    );
    if (ok == true) await _room.hangUpCall();
  }

  Future<void> _confirmLeaveRoom() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Dejar la sala'),
        content: const Text(
          '¿Seguro que quieres dejar la sala? Saldrás de la sala y '
          'dejarás de ver el episodio con tus amigos.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
            ),
            child: const Text('Sí, salir'),
          ),
        ],
      ),
    );
    if (ok == true) await _room.leave();
  }

  void _openChatDialog() {
    _poke();
    final ctx = widget.navigatorKey.currentContext;
    if (ctx == null) return;
    showDialog<void>(
      context: ctx,
      builder: (_) => _ChatEmojiDialog(room: _room),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_room, _room.call]),
      builder: (context, _) {
        if (!_room.joined) return const SizedBox.shrink();
        return LayoutBuilder(
          builder: (context, constraints) {
            final size = constraints.biggest;
            final landscape = size.width > size.height;
            // While typing, floating buttons step aside entirely —
            // the chat input is always the top layer (Envia included).
            final kbOpen = MediaQuery.of(context).viewInsets.bottom > 0;
            final hideWindows = _room.playerOwnsCameras;
            final showLocalCam =
                !hideWindows &&
                !_hideAllWindows &&
                _room.camOn &&
                _room.call.localStream != null;
            final remoteEntry = _room.call.remoteStreams.entries.firstOrNull;
            final remoteRenderer = remoteEntry == null
                ? null
                : _room.call.remoteRendererFor(remoteEntry.key);
            final showRemote =
                !hideWindows &&
                !_hideAllWindows &&
                _room.callReady &&
                remoteRenderer != null;

            // Floating buttons (shared by the landscape column and the
            // portrait title-row placement).
            final btnSize = landscape ? 38.0 : 42.0;
            Widget micBtn() => _PillBtn(
              icon: _room.micOn ? Icons.mic : Icons.mic_off,
              active: _room.micOn,
              size: btnSize,
              onTap: () {
                _poke();
                _room.setMic(!_room.micOn);
              },
            );
            Widget camBtn() => _PillBtn(
              icon: _room.camOn ? Icons.videocam : Icons.videocam_off,
              active: _room.camOn,
              size: btnSize,
              onTap: () {
                _poke();
                // THIS button is the real on/off switch.
                if (!_room.camOn) {
                  setState(() => _hideAllWindows = false);
                }
                _room.setCam(!_room.camOn);
              },
            );
            Widget eyeBtn() => _PillBtn(
              icon: _hideAllWindows
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              active: _hideAllWindows,
              size: btnSize,
              onTap: () {
                _poke();
                setState(() => _hideAllWindows = !_hideAllWindows);
              },
            );
            Widget bellBtn() => Stack(
              clipBehavior: Clip.none,
              children: [
                _PillBtn(
                  icon: Icons.notifications_outlined,
                  active: _room.unseenNotifications > 0,
                  size: btnSize,
                  onTap: _openNotificationsDialog,
                ),
                if (_room.unseenNotifications > 0)
                  Positioned(
                    right: -4,
                    top: -4,
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: const BoxDecoration(
                        color: Color(0xFFFF5252),
                        shape: BoxShape.circle,
                      ),
                      child: Text(
                        '${_room.unseenNotifications}',
                        style: const TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
              ],
            );
            Widget chatBtn() => _PillBtn(
              icon: Icons.chat_bubble_outline,
              active: _showAllFloat,
              size: btnSize,
              onTap: () {
                _poke();
                setState(() => _showAllFloat = !_showAllFloat);
              },
            );
            Widget emojiBtn() => _PillBtn(
              icon: Icons.emoji_emotions_outlined,
              active: false,
              size: btnSize,
              onTap: _openChatDialog,
            );

            final camW = _camWidth.clamp(96.0, 340.0);
            final camH = camW * 0.75;
            Offset clampPos(Offset p) => Offset(
              p.dx.clamp(0.0, (size.width - camW).clamp(0.0, size.width)),
              p.dy.clamp(0.0, (size.height - camH).clamp(0.0, size.height)),
            );

            final rPos = clampPos(
              _remotePos ?? Offset(size.width - camW - 12, 84),
            );
            final lPos = clampPos(
              _localPos ??
                  Offset(rPos.dx, showRemote ? rPos.dy + camH + 8 : rPos.dy),
            );

            Widget camWindow(RTCVideoRenderer renderer, {bool mirror = false}) {
              return ClipPath(
                clipper: const ChamferClipper(tr: 10, bl: 8),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    RTCVideoView(
                      renderer,
                      mirror: mirror,
                      objectFit:
                          RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                    ),
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanUpdate: (d) {
                          _poke();
                          setState(
                            () => _camWidth = (_camWidth + d.delta.dx).clamp(
                              96.0,
                              340.0,
                            ),
                          );
                        },
                        child: Container(
                          width: 24,
                          height: 24,
                          color: Colors.black.withValues(alpha: 0.45),
                          child: const Icon(
                            Icons.open_with,
                            size: 14,
                            color: Colors.white70,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }

            return Stack(
              children: [
                // Floating camera windows (edges/corners), draggable by
                // the body, resizable from the corner handle.
                if (showLocalCam)
                  Positioned(
                    left: lPos.dx,
                    top: lPos.dy,
                    width: camW,
                    height: camH,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanStart: (_) => _poke(),
                      onPanUpdate: (d) {
                        _poke();
                        setState(() => _localPos = clampPos(lPos + d.delta));
                      },
                      child: camWindow(_room.call.localRenderer, mirror: true),
                    ),
                  ),
                if (showRemote)
                  Positioned(
                    left: rPos.dx,
                    top: rPos.dy,
                    width: camW,
                    height: camH,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _onRemoteCamTap,
                      onPanStart: (_) => _poke(),
                      onPanUpdate: (d) {
                        _poke();
                        setState(() => _remotePos = clampPos(rPos + d.delta));
                      },
                      child: camWindow(remoteRenderer),
                    ),
                  ),
                // Floating game-style chat (left edge, vertically
                // centered): newest bubble slides up; transient ones
                // fade after 6s, "show all" keeps a scrollable history.
                if (_room.messages.isNotEmpty &&
                    !_room.inLobbyPage &&
                    (_showAllFloat || _floatMsgVisible))
                  Positioned(
                    left: 10,
                    top: size.height * 0.36,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: 250,
                        maxHeight: _showAllFloat ? 210 : 120,
                      ),
                      child: _showAllFloat
                          ? Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: ListView(
                                    controller: _floatScroll,
                                    shrinkWrap: true,
                                    padding: EdgeInsets.zero,
                                    children: [
                                      // Chronological: oldest on top,
                                      // newest at the bottom.
                                      for (final m in _room.messages)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            bottom: 4,
                                          ),
                                          child: _floatBubble(m),
                                        ),
                                    ],
                                  ),
                                ),
                                // On desktop the floating chat is also
                                // writable right there (no dialog hop).
                                if (_isDesktopChat)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 6),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: TextField(
                                            controller: _floatChatController,
                                            decoration: const InputDecoration(
                                              hintText: 'Escribe un mensaje…',
                                              isDense: true,
                                            ),
                                            onSubmitted: (_) =>
                                                _sendFloatChat(),
                                          ),
                                        ),
                                        IconButton(
                                          icon: const Icon(
                                            Icons.send,
                                            size: 18,
                                          ),
                                          onPressed: _sendFloatChat,
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            )
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (final m
                                    in _room.messages.reversed
                                        .take(2)
                                        .toList()
                                        .reversed)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 4),
                                    child: _floatBubble(m),
                                  ),
                              ],
                            ),
                    ),
                  ),
                // Edge buttons: fade to translucent when idle so they
                // don't cover the video (smaller/fainter fullscreen).
                if (landscape && !kbOpen)
                  Positioned(
                    // Landscape: anchored UNDER the player top bar so it
                    // never covers the top-right overlay icons (incl. the
                    // side-cams toggle). Side-cam mode shifts it LEFT of
                    // the 190px camera strip.
                    top: landscape ? 64 : null,
                    bottom: landscape ? null : 176,
                    right: landscape ? (_room.playerOwnsCameras ? 202 : 8) : 12,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (_) => _poke(),
                      child: AnimatedOpacity(
                        opacity: _buttonsActive ? 1 : (landscape ? 0.25 : 0.55),
                        duration: const Duration(milliseconds: 250),
                        child: _PillRail(
                          children: [
                            // In side-cam mode mic/cam toggles live INSIDE
                            // the camera tiles (player page), not floating.
                            if (!_room.playerOwnsCameras) ...[
                              _PillBtn(
                                icon: _room.micOn ? Icons.mic : Icons.mic_off,
                                active: _room.micOn,
                                size: landscape ? 38 : 48,
                                onTap: () {
                                  _poke();
                                  _room.setMic(!_room.micOn);
                                },
                              ),
                              const SizedBox(height: 8),
                              _PillBtn(
                                icon: _room.camOn
                                    ? Icons.videocam
                                    : Icons.videocam_off,
                                active: _room.camOn,
                                size: landscape ? 38 : 48,
                                onTap: () {
                                  _poke();
                                  // THIS button is the real on/off switch.
                                  if (!_room.camOn) {
                                    setState(() => _hideAllWindows = false);
                                  }
                                  _room.setCam(!_room.camOn);
                                },
                              ),
                              const SizedBox(height: 8),
                            ],
                            _PillBtn(
                              icon: _hideAllWindows
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              active: _hideAllWindows,
                              size: landscape ? 38 : 48,
                              onTap: () {
                                _poke();
                                setState(
                                  () => _hideAllWindows = !_hideAllWindows,
                                );
                              },
                            ),
                            const SizedBox(height: 8),
                            Stack(
                              clipBehavior: Clip.none,
                              children: [
                                _PillBtn(
                                  icon: Icons.notifications_outlined,
                                  active: _room.unseenNotifications > 0,
                                  size: landscape ? 38 : 48,
                                  onTap: _openNotificationsDialog,
                                ),
                                if (_room.unseenNotifications > 0)
                                  Positioned(
                                    right: -4,
                                    top: -4,
                                    child: Container(
                                      padding: const EdgeInsets.all(3),
                                      decoration: const BoxDecoration(
                                        color: Color(0xFFFF5252),
                                        shape: BoxShape.circle,
                                      ),
                                      child: Text(
                                        '${_room.unseenNotifications}',
                                        style: const TextStyle(
                                          fontSize: 9,
                                          fontWeight: FontWeight.w700,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            _PillBtn(
                              icon: Icons.chat_bubble_outline,
                              active: _showAllFloat,
                              size: landscape ? 38 : 48,
                              onTap: () {
                                _poke();
                                setState(() => _showAllFloat = !_showAllFloat);
                              },
                            ),
                            const SizedBox(height: 8),
                            _PillBtn(
                              icon: Icons.emoji_emotions_outlined,
                              active: false,
                              size: landscape ? 38 : 48,
                              onTap: _openChatDialog,
                            ),
                            // Fullscreen-only quick write: drops to
                            // vertical chat; sending returns fullscreen.
                            if (landscape) ...[
                              const SizedBox(height: 8),
                              _PillBtn(
                                icon: Icons.edit_outlined,
                                active: false,
                                size: 38,
                                onTap: _onWriteTap,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                // Portrait: slim vertical pill on the right edge,
                // ABOVE the chat input (input always stays uncovered
                // and on top) — same capsule as landscape.
                if (!landscape && !kbOpen)
                  Positioned(
                    right: 8,
                    bottom: 150,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (_) => _poke(),
                      child: AnimatedOpacity(
                        opacity: _buttonsActive ? 1 : 0.55,
                        duration: const Duration(milliseconds: 250),
                        child: _PillRail(
                          children: [
                            micBtn(),
                            camBtn(),
                            eyeBtn(),
                            bellBtn(),
                            chatBtn(),
                            emojiBtn(),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

/// Plain icon button used INSIDE the floating pill rail (the rail
/// itself provides the background; buttons stay minimal so they never
/// shout over the video/chat).
class _PillBtn extends StatelessWidget {
  final IconData icon;
  final bool active;
  final VoidCallback onTap;
  final double size;

  const _PillBtn({
    required this.icon,
    required this.active,
    required this.onTap,
    this.size = 38,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: IconButton(
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(),
        iconSize: 20,
        icon: Icon(
          icon,
          color: active ? const Color(0xFF00E5FF) : Colors.white70,
        ),
        onPressed: onTap,
      ),
    );
  }
}

/// Translucent capsule rail holding the floating buttons.
class _PillRail extends StatelessWidget {
  final List<Widget> children;

  const _PillRail({required this.children});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

/// Quick chat dialog: tap an emoji to send it, or type a message.
class _ChatEmojiDialog extends StatefulWidget {
  final SyncRoomController room;

  const _ChatEmojiDialog({required this.room});

  @override
  State<_ChatEmojiDialog> createState() => _ChatEmojiDialogState();
}

class _ChatEmojiDialogState extends State<_ChatEmojiDialog> {
  final _controller = TextEditingController();

  static const _emojis = [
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

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _sendText() {
    final text = _controller.text;
    if (text.trim().isEmpty) return;
    widget.room.sendChat(text);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            16,
            16,
            16 +
                MediaQuery.of(context).viewPadding.bottom +
                MediaQuery.of(context).viewInsets.bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'ENVIAR A LA SALA',
                style: TextStyle(
                  fontFamily: 'Rajdhani',
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.2,
                ),
              ),
              const SizedBox(height: 12),
              GridView.count(
                crossAxisCount: 6,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                children: [
                  for (final e in _emojis)
                    InkWell(
                      onTap: () {
                        widget.room.sendChat(e);
                        Navigator.of(context).pop();
                      },
                      child: Center(
                        child: Text(e, style: const TextStyle(fontSize: 24)),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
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
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _sendText,
                    child: const Text('Enviar'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
