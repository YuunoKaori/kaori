import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:aniku/core/account/account_service.dart';

/// One incoming "join my room" invitation.
class RoomInvite {
  final String fromId;
  final String fromName;
  final String roomCode;
  final String? slug;
  final int? episode;
  final DateTime at;

  const RoomInvite({
    required this.fromId,
    required this.fromName,
    required this.roomCode,
    this.slug,
    this.episode,
    required this.at,
  });
}

/// App-wide room invitations over Supabase Realtime broadcast: every
/// signed-in user listens on their own channel (`kaori-user-<id>`);
/// inviting a friend sends one broadcast there. No extra tables —
/// the invited app shows a floating accept card over any screen.
class RoomInviteService {
  RoomInviteService._() {
    Supabase.instance.client.auth.onAuthStateChange.listen((_) {
      unawaited(_resubscribe());
    });
  }

  static final RoomInviteService instance = RoomInviteService._();

  final StreamController<RoomInvite> _controller =
      StreamController<RoomInvite>.broadcast();
  Stream<RoomInvite> get invites => _controller.stream;

  RealtimeChannel? _channel;
  String? _subscribedUserId;
  final Map<String, DateTime> _seen = {};

  Future<void> start() => _resubscribe();

  Future<void> _resubscribe() async {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    if (uid == null || uid == _subscribedUserId) return;
    final old = _channel;
    _channel = null;
    if (old != null) {
      try {
        await Supabase.instance.client.removeChannel(old);
      } catch (_) {}
    }
    _subscribedUserId = uid;
    final channel = Supabase.instance.client.channel('kaori-user-$uid');
    channel.onBroadcast(
      event: 'room-invite',
      callback: (payload) {
        final fromId = payload['fromId'] as String? ?? '';
        final code = payload['roomCode'] as String? ?? '';
        if (fromId.isEmpty || code.isEmpty || fromId == uid) return;
        final key = '$fromId|$code';
        final last = _seen[key];
        final now = DateTime.now();
        if (last != null && now.difference(last).inSeconds < 30) return;
        _seen[key] = now;
        _controller.add(
          RoomInvite(
            fromId: fromId,
            fromName: payload['fromName'] as String? ?? 'Un amigo',
            roomCode: code,
            slug: payload['slug'] as String?,
            episode: (payload['episode'] as num?)?.toInt(),
            at: now,
          ),
        );
      },
    );
    _channel = channel;
    channel.subscribe();
  }

  /// Sends an invitation to [toUserId]'s personal channel. True when
  /// the broadcast was handed to Realtime.
  Future<bool> sendInvite(
    String toUserId, {
    required String roomCode,
    String? slug,
    int? episode,
  }) async {
    final client = Supabase.instance.client;
    final me = client.auth.currentUser;
    if (me == null || toUserId.isEmpty) return false;
    final channel = client.channel('kaori-user-$toUserId');
    try {
      final subscribed = Completer<bool>();
      channel.subscribe((status, _) {
        if (status == RealtimeSubscribeStatus.subscribed &&
            !subscribed.isCompleted) {
          subscribed.complete(true);
        } else if ((status == RealtimeSubscribeStatus.channelError ||
                status == RealtimeSubscribeStatus.timedOut) &&
            !subscribed.isCompleted) {
          subscribed.complete(false);
        }
      });
      final ok = await subscribed.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () => false,
      );
      if (!ok) return false;
      await channel.sendBroadcastMessage(
        event: 'room-invite',
        payload: {
          'fromId': me.id,
          'fromName': AccountService.instance.sessionUsername ?? 'Un amigo',
          'roomCode': roomCode,
          'slug': slug,
          'episode': episode,
        },
      );
      return true;
    } catch (e) {
      debugPrint('Kaori: room invite send failed -> $e');
      return false;
    } finally {
      try {
        await client.removeChannel(channel);
      } catch (_) {}
    }
  }
}
