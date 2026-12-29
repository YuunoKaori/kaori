import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// A searchable public profile (from the `profiles` table).
class FriendCandidate {
  final String id;
  final String username;

  const FriendCandidate({required this.id, required this.username});
}

/// A pending incoming friend request.
class FriendRequest {
  final String requesterId;
  final String username;

  const FriendRequest({required this.requesterId, required this.username});
}

/// Friends over Supabase: search people by username (`profiles`),
/// send/accept requests (`friendships`). The simplest shape that
/// works with the existing accounts: no new auth, usernames are the
/// Google display name or the name chosen at sign-up.
///
/// Requires the `friendships` table from REGISTRO §21; every call
/// degrades to an explanatory error until it exists.
class FriendsService {
  FriendsService._();
  static final FriendsService instance = FriendsService._();

  SupabaseClient get _client => Supabase.instance.client;

  String? get _myId => _client.auth.currentUser?.id;

  /// Users whose username contains [query] (case-insensitive).
  /// Requires SELECT on `profiles` for authenticated users (RLS):
  /// without it this silently returns zero rows.
  Future<List<FriendCandidate>> search(String query) async {
    final q = query.trim();
    if (q.length < 2) return const [];
    final rows = await _client
        .from('profiles')
        .select('id, username')
        .ilike('username', '%$q%')
        .limit(20);
    debugPrint('Kaori: friends search "$q" -> ${(rows as List).length} rows');
    final me = _myId;
    return (rows as List<dynamic>)
        .cast<Map<String, dynamic>>()
        .map(
          (r) => FriendCandidate(
            id: r['id'] as String? ?? '',
            username: r['username'] as String? ?? 'Sin nombre',
          ),
        )
        .where((c) => c.id.isNotEmpty && c.id != me)
        .toList();
  }

  /// Sends a pending request to [toUserId]. Null on success.
  Future<String?> sendRequest(String toUserId) async {
    final me = _myId;
    if (me == null) return 'Inicia sesión para agregar amigos.';
    try {
      await _client.from('friendships').insert({
        'requester_id': me,
        'addressee_id': toUserId,
        'status': 'pending',
      });
      return null;
    } catch (e) {
      debugPrint('Kaori: friend request failed -> $e');
      return _friendlyError(e);
    }
  }

  /// Incoming pending requests with usernames.
  Future<List<FriendRequest>> incomingRequests() async {
    final me = _myId;
    if (me == null) return const [];
    try {
      final rows = await _client
          .from('friendships')
          .select('requester_id')
          .eq('addressee_id', me)
          .eq('status', 'pending');
      final list = (rows as List<dynamic>).cast<Map<String, dynamic>>();
      final out = <FriendRequest>[];
      for (final r in list) {
        final id = r['requester_id'] as String? ?? '';
        if (id.isEmpty) continue;
        out.add(FriendRequest(requesterId: id, username: await _nameOf(id)));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Accepted friends (either direction) with usernames.
  Future<List<FriendCandidate>> friends() async {
    final me = _myId;
    if (me == null) return const [];
    try {
      final asRequester = await _client
          .from('friendships')
          .select('addressee_id')
          .eq('requester_id', me)
          .eq('status', 'accepted');
      final asAddressee = await _client
          .from('friendships')
          .select('requester_id')
          .eq('addressee_id', me)
          .eq('status', 'accepted');
      final ids = <String>{
        for (final r
            in (asRequester as List<dynamic>).cast<Map<String, dynamic>>())
          r['addressee_id'] as String? ?? '',
        for (final r
            in (asAddressee as List<dynamic>).cast<Map<String, dynamic>>())
          r['requester_id'] as String? ?? '',
      }..removeWhere((e) => e.isEmpty);
      final out = <FriendCandidate>[];
      for (final id in ids) {
        out.add(FriendCandidate(id: id, username: await _nameOf(id)));
      }
      out.sort((a, b) => a.username.compareTo(b.username));
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<void> respond(String requesterId, {required bool accept}) async {
    final me = _myId;
    if (me == null) return;
    try {
      if (accept) {
        await _client
            .from('friendships')
            .update({'status': 'accepted'})
            .eq('requester_id', requesterId)
            .eq('addressee_id', me);
      } else {
        await _client
            .from('friendships')
            .delete()
            .eq('requester_id', requesterId)
            .eq('addressee_id', me);
      }
    } catch (e) {
      debugPrint('Kaori: friend respond failed -> $e');
    }
  }

  Future<String> _nameOf(String id) async {
    try {
      final row = await _client
          .from('profiles')
          .select('username')
          .eq('id', id)
          .maybeSingle();
      return row?['username'] as String? ?? 'Sin nombre';
    } catch (_) {
      return 'Sin nombre';
    }
  }

  String _friendlyError(Object e) {
    final s = e.toString();
    if (s.contains('friendships') || s.contains('schema cache')) {
      return 'Los amigos aún no están activados en el servidor (falta '
          'crear la tabla friendships; ver REGISTRO §21).';
    }
    if (s.contains('duplicate') || s.contains('23505')) {
      return 'Ya le enviaste solicitud a esa persona.';
    }
    return 'No se pudo enviar la solicitud. Inténtalo de nuevo.';
  }
}
