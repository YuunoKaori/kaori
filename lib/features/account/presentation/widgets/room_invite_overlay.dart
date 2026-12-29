import 'dart:async';

import 'package:flutter/material.dart';

import 'package:aniku/features/player/data/sync_room_service.dart';
import 'package:aniku/features/player/presentation/pages/ver_juntos_page.dart';
import 'package:aniku/shared/widgets/kaori_icon.dart';
import 'package:aniku/shared/widgets/sao_panel.dart';

import '../../data/room_invite_service.dart';

/// Floating incoming room-invite cards, over every screen (mounted
/// in MaterialApp.builder): "X te invita a su sala" with
/// Aceptar/Rechazar. Accepting joins the room and opens the lobby.
class RoomInviteOverlay extends StatefulWidget {
  final Widget child;

  const RoomInviteOverlay({super.key, required this.child});

  @override
  State<RoomInviteOverlay> createState() => _RoomInviteOverlayState();
}

class _RoomInviteOverlayState extends State<RoomInviteOverlay> {
  final List<RoomInvite> _pending = [];
  StreamSubscription<RoomInvite>? _sub;
  Timer? _expireTimer;

  @override
  void initState() {
    super.initState();
    unawaited(RoomInviteService.instance.start());
    _sub = RoomInviteService.instance.invites.listen((invite) {
      if (!mounted) return;
      setState(() {
        _pending.removeWhere((i) => i.fromId == invite.fromId);
        _pending.add(invite);
      });
      _armExpiry();
    });
  }

  void _armExpiry() {
    _expireTimer?.cancel();
    _expireTimer = Timer(const Duration(seconds: 45), () {
      if (!mounted) return;
      setState(() {
        final cutoff = DateTime.now().subtract(const Duration(seconds: 45));
        _pending.removeWhere((i) => i.at.isBefore(cutoff));
      });
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _expireTimer?.cancel();
    super.dispose();
  }

  Future<void> _accept(RoomInvite invite) async {
    setState(() => _pending.remove(invite));
    final room = SyncRoomController.shared;
    await room.joinRoom(
      invite.roomCode,
      slug: invite.slug,
      episode: invite.episode,
    );
    if (!mounted) return;
    final nav = Navigator.of(context, rootNavigator: true);
    unawaited(
      nav.push(MaterialPageRoute<void>(builder: (_) => const VerJuntosPage())),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        if (_pending.isNotEmpty)
          Positioned(
            left: 12,
            right: 12,
            bottom: 96,
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final invite in _pending)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: ClipPath(
                        clipper: const ChamferClipper(tr: 14, bl: 10),
                        child: Container(
                          color: const Color(0xFF141B29),
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                          child: Row(
                            children: [
                              const KaoriIcon(
                                KaoriIconKind.people,
                                size: 30,
                                color: Color(0xFF22D3EE),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      '${invite.fromName} te invita a su sala',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white,
                                      ),
                                    ),
                                    Text(
                                      invite.slug == null
                                          ? 'Sala ${invite.roomCode}'
                                          : 'Sala ${invite.roomCode} · '
                                                '${invite.slug!.replaceAll('-', ' ')}'
                                                '${invite.episode != null ? ' · Ep. ${invite.episode}' : ''}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: Colors.white.withValues(
                                          alpha: 0.65,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              TextButton(
                                onPressed: () =>
                                    setState(() => _pending.remove(invite)),
                                child: const Text('Rechazar'),
                              ),
                              FilledButton(
                                onPressed: () => unawaited(_accept(invite)),
                                child: const Text('Aceptar'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
