import 'package:flutter/material.dart';

import 'package:aniku/core/account/account_service.dart';
import 'package:aniku/features/player/data/sync_room_service.dart';
import 'package:aniku/features/player/presentation/widgets/sync_room_panel.dart';
import 'package:aniku/shared/widgets/user_avatar.dart';

/// Lobby page for "Ver juntos" rooms, reachable from Home (outside the
/// player). Connect to a host first: chat and call while they browse,
/// then jump straight into whatever episode they start playing.
class VerJuntosPage extends StatefulWidget {
  const VerJuntosPage({super.key});

  @override
  State<VerJuntosPage> createState() => _VerJuntosPageState();
}

class _VerJuntosPageState extends State<VerJuntosPage> {
  late final SyncRoomController _room;

  @override
  void initState() {
    super.initState();
    _room = SyncRoomController.shared;
    _room.setInLobbyPage(true);
    _room.setLocalName(AccountService.instance.currentUsername ?? 'Invitado');
    _room.onNotice = (message) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    };
  }

  @override
  void dispose() {
    _room.setInLobbyPage(false);
    super.dispose();
  }

  void _goToHostEpisode() {
    final code = _room.code;
    final hostSlug = _room.slugFromPresence;
    final hostEpisode = _room.episodeFromPresence;
    if (code == null || hostSlug == null || hostEpisode == null) return;
    SyncRoomController.pendingJoinCode = code;
    SyncRoomController.pendingJoinName = _room.localName;
    // Open straight at the host's position (mpv Media.start), not at 0
    // followed by a racing seek — that froze the guest on the first frame.
    SyncRoomController.pendingJoinPositionMs = _room.projectedHostPositionMs;
    SyncRoomController.pendingJoinPlaying = _room.lastHostPlaying;
    Navigator.pushNamed(context, '/anime/$hostSlug/episode/$hostEpisode');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Ver juntos'),
        // Participants live IN the title line (right side, in front):
        // avatar + first name for each person in the room.
        actions: [
          ListenableBuilder(
            listenable: Listenable.merge([_room, _room.call]),
            builder: (context, _) => Row(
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
                    size: 24,
                    fallbackColor: p.isHost
                        ? const Color(0xFF00E5FF)
                        : const Color(0xFFFFB300),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    p.id == _room.localUserId
                        ? '${p.name.split(' ').firstOrNull ?? p.name} (tú)'
                        : (p.name.split(' ').firstOrNull ?? p.name),
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
              ],
            ),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: SyncRoomBody(
            controller: _room,
            slug: null,
            episode: null,
            onGoToHostEpisode: _goToHostEpisode,
            // Lobby/chat-first: slim card, no tiles/toggles taking
            // vertical space (floating layer covers the call).
            compact: true,
            participantsInTitleLine: false,
            onOpenSuggestion: (slug) =>
                Navigator.pushNamed(context, '/anime/$slug'),
          ),
        ),
      ),
    );
  }
}
