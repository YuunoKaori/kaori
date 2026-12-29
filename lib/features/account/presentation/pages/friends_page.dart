import 'dart:async';

import 'package:flutter/material.dart';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:aniku/core/account/account_service.dart';

import '../../data/friends_service.dart';
import '../widgets/profile_face.dart';

/// Friends: search by username (live, as you type), incoming
/// requests, accepted friends — all refreshing in real time while
/// the page is open (Postgres changes + polling fallback). In
/// [inviteMode] (opened from “creating a room”), every friend gets a
/// + button that invites them into the current room.
class FriendsPage extends StatefulWidget {
  final bool inviteMode;
  final ValueChanged<FriendCandidate>? onInviteFriend;

  const FriendsPage({super.key, this.inviteMode = false, this.onInviteFriend});

  @override
  State<FriendsPage> createState() => _FriendsPageState();
}

class _FriendsPageState extends State<FriendsPage> {
  final _searchCtrl = TextEditingController();
  List<FriendCandidate> _results = const [];
  List<FriendRequest> _requests = const [];
  List<FriendCandidate> _friends = const [];
  bool _busy = false;
  String? _error;
  Timer? _debounce;
  Timer? _poll;
  RealtimeChannel? _rtChannel;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
    _subscribeRealtime();
    _poll = Timer.periodic(const Duration(seconds: 6), (_) {
      unawaited(_reloadQuiet());
    });
  }

  void _subscribeRealtime() {
    try {
      final channel = Supabase.instance.client.channel('friendships-live');
      channel.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'friendships',
        callback: (_) => unawaited(_reloadQuiet()),
      );
      _rtChannel = channel;
      channel.subscribe();
    } catch (_) {
      // Realtime may not be enabled for the table yet: the 6s poll
      // above still keeps the page live.
    }
  }

  Future<void> _reloadQuiet() async {
    if (!mounted || _busy) return;
    try {
      final req = await FriendsService.instance.incomingRequests().catchError((
        _,
      ) {
        return const <FriendRequest>[];
      });
      final fr = await FriendsService.instance.friends().catchError((_) {
        return const <FriendCandidate>[];
      });
      if (!mounted) return;
      setState(() {
        _requests = req;
        _friends = fr;
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _poll?.cancel();
    if (_rtChannel != null) {
      unawaited(Supabase.instance.client.removeChannel(_rtChannel!));
    }
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    setState(() => _busy = true);
    try {
      final req = await FriendsService.instance.incomingRequests().catchError((
        _,
      ) {
        return const <FriendRequest>[];
      });
      final fr = await FriendsService.instance.friends().catchError((_) {
        return const <FriendCandidate>[];
      });
      if (!mounted) return;
      setState(() {
        _requests = req;
        _friends = fr;
        _busy = false;
      });
    } catch (_) {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _search() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final found = await FriendsService.instance.search(_searchCtrl.text);
      if (!mounted) return;
      setState(() {
        _results = found;
        _busy = false;
        if (found.isEmpty) {
          _error =
              'Sin resultados. Busca por el nombre de usuario '
              'exacto o parcial.';
        }
      });
    } catch (e) {
      debugPrint('Kaori: friends search failed -> $e');
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e is PostgrestException
            ? 'Error al buscar: ${e.message}'
            : 'No se pudo buscar ahora. Revisa tu conexión.';
      });
    }
  }

  Future<void> _send(String userId) async {
    final err = await FriendsService.instance.sendRequest(userId);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(err ?? 'Solicitud enviada ✓')));
    if (err == null) setState(() => _results = const []);
  }

  Future<void> _respond(String requesterId, bool accept) async {
    await FriendsService.instance.respond(requesterId, accept: accept);
    if (!mounted) return;
    unawaited(_reload());
  }

  int _faceFor(String id) =>
      id.codeUnits.fold<int>(0, (a, c) => a + c) % profileFacePresets.length;

  Widget _tile(String title, Widget? trailing) {
    return ListTile(
      leading: ProfileFaceAvatar(faceIndex: _faceFor(title), size: 40),
      title: Text(title),
      trailing: trailing,
    );
  }

  @override
  Widget build(BuildContext context) {
    final me = AccountService.instance.sessionUsername;
    return Scaffold(
      appBar: AppBar(title: const Text('Amigos')),
      body: RefreshIndicator(
        onRefresh: _reload,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            Text(
              widget.inviteMode
                  ? 'Tus amigos aparecen aquí en tiempo real. Toca + '
                        'para invitarlos a tu sala.'
                  : (me == null
                        ? 'Inicia sesión para agregar amigos con tu '
                              'nombre de usuario.'
                        : 'Tu nombre de usuario es «$me». Pásaselo a '
                              'tus amigos para que te encuentren.'),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Buscar por nombre de usuario',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) {
                      // Live search: results appear as you type.
                      _debounce?.cancel();
                      if (v.trim().length < 2) {
                        setState(() {
                          _results = const [];
                          _error = null;
                        });
                        return;
                      }
                      _debounce = Timer(const Duration(milliseconds: 350), () {
                        unawaited(_search());
                      });
                    },
                    onSubmitted: (_) => unawaited(_search()),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _busy ? null : () => unawaited(_search()),
                  child: const Text('Buscar'),
                ),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            if (_results.isNotEmpty) ...[
              const SizedBox(height: 16),
              const Text(
                'Resultados',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              for (final c in _results)
                _tile(
                  c.username,
                  FilledButton.tonal(
                    onPressed: () => unawaited(_send(c.id)),
                    child: const Text('Agregar'),
                  ),
                ),
            ],
            const SizedBox(height: 20),
            const Text(
              'Solicitudes recibidas',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            if (_requests.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('Ninguna solicitud pendiente.'),
              )
            else
              for (final r in _requests)
                _tile(
                  r.username,
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Aceptar',
                        icon: const Icon(Icons.check),
                        onPressed: () =>
                            unawaited(_respond(r.requesterId, true)),
                      ),
                      IconButton(
                        tooltip: 'Rechazar',
                        icon: const Icon(Icons.close),
                        onPressed: () =>
                            unawaited(_respond(r.requesterId, false)),
                      ),
                    ],
                  ),
                ),
            const SizedBox(height: 20),
            const Text(
              'Tus amigos',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            if (_friends.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'Aún no tienes amigos. Busca a alguien por su nombre '
                  'de usuario y agrégalo; luego comparte en el chat el '
                  'código de tu sala de Ver juntos.',
                ),
              )
            else
              for (final f in _friends)
                _tile(
                  f.username,
                  widget.inviteMode && widget.onInviteFriend != null
                      ? IconButton.filledTonal(
                          tooltip: 'Invitar a la sala',
                          icon: const Icon(Icons.add),
                          onPressed: () => widget.onInviteFriend!(f),
                        )
                      : null,
                ),
          ],
        ),
      ),
    );
  }
}
