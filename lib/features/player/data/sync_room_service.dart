import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:aniku/core/account/account_service.dart';

import 'room_call_service.dart';

/// A room announced in the public directory (Supabase `sync_rooms`).
class PublicRoom {
  final String code;
  final String hostName;
  final String slug;
  final int episode;
  final DateTime updatedAt;

  const PublicRoom({
    required this.code,
    required this.hostName,
    required this.slug,
    required this.episode,
    required this.updatedAt,
  });

  /// Prettified title from the slug ("sword-art-online" → "Sword Art Online").
  String get displayTitle {
    if (slug.isEmpty) return 'Buscando anime…';
    return slug
        .split('-')
        .map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
        .join(' ');
  }
}

/// One participant inside a sync room (from Realtime presence).
class SyncParticipant {
  final String id;
  final String name;
  final bool isHost;
  final String? slug;
  final int? episode;

  /// 'browsing' (in the lobby / choosing) or 'playing' (watching [slug]).
  final String state;

  /// Whether this participant has voice/video capture ready.
  final bool callReady;

  /// Public avatar URL (this participant's URL avatar, if any). Local
  /// file avatars never leave their device, so they arrive here as null.
  final String? avatarUrl;

  /// True only for the ORIGINAL room creator (survives host succession:
  /// a promoted replacement host has origHost=false).
  final bool origHost;

  final bool isPublic;

  /// Video server this participant is currently playing (e.g.
  /// 'Zilla', 'MP4Upload', 'UPNShare'); null while browsing.
  final String? server;

  /// Language variant of [server] ('SUB'/'DUB'): two sources can share
  /// a server name, so matching needs both.
  final String? serverLang;

  /// Embed URL of the playing source (exact guest-side match).
  final String? serverUrl;

  /// Host-owned: whether guests follow the host's server switches.
  /// Null on old payloads (treated as on).
  final bool? followServer;

  const SyncParticipant({
    required this.id,
    required this.name,
    this.isHost = false,
    this.slug,
    this.episode,
    this.state = 'browsing',
    this.callReady = false,
    this.avatarUrl,
    this.origHost = false,
    this.isPublic = false,
    this.server,
    this.serverLang,
    this.serverUrl,
    this.followServer,
  });

  factory SyncParticipant.fromPresence(Map<String, dynamic> payload) {
    return SyncParticipant(
      id: payload['userId'] as String? ?? '',
      name: payload['name'] as String? ?? 'Invitado',
      isHost: payload['isHost'] as bool? ?? false,
      slug: payload['slug'] as String?,
      episode: (payload['episode'] as num?)?.toInt(),
      state: payload['state'] as String? ?? 'browsing',
      callReady: payload['callReady'] as bool? ?? false,
      avatarUrl: payload['avatarUrl'] as String?,
      origHost: payload['origHost'] as bool? ?? false,
      isPublic: payload['isPublic'] as bool? ?? false,
      server: payload['server'] as String?,
      serverLang: payload['serverLang'] as String?,
      serverUrl: payload['serverUrl'] as String?,
      followServer: payload['followServer'] as bool?,
    );
  }
}

/// One chat message inside a room.
class SyncChatMessage {
  final String id;
  final String senderId;
  final String senderName;
  final String text;
  final DateTime createdAt;

  const SyncChatMessage({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.text,
    required this.createdAt,
  });
}

/// "Ver juntos" room: synchronized playback + text chat + optional
/// voice/video call, all signaling through Supabase Realtime
/// (broadcast + presence on a per-room channel). No extra server.
///
/// Playback model: shared control. Whoever plays/pauses/seeks broadcasts
/// the action; the host additionally heartbeats its state every 5s and
/// receivers correct drift over ~1.5–2.5s.
///
/// Call model: WebRTC P2P audio/video (mesh). The host creates an offer
/// per guest; media toggles are optional and off by default.
class SyncRoomController extends ChangeNotifier {
  static const String _alphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';

  /// When navigating to the host's episode, the new player page consumes
  /// this code and re-joins automatically.
  static String? pendingJoinCode;
  static String? pendingJoinName;

  /// Where the host currently is (cached from sync broadcasts) so a guest
  /// pressing "Ver ahora" opens the episode AT the host's position —
  /// mpv starts there via Media.start instead of racing a post-open seek
  /// (which froze the guest on a single frame).
  static int? pendingJoinPositionMs;
  static bool? pendingJoinPlaying;

  /// Latest host state seen on the 'sync' broadcast, kept even while no
  /// player page is alive (guest waiting in the lobby).
  int? lastHostPositionMs;
  bool? lastHostPlaying;
  DateTime? lastHostReceivedAt;

  /// Host position projected to "now" (advances while they play).
  int? get projectedHostPositionMs {
    final pos = lastHostPositionMs;
    final at = lastHostReceivedAt;
    if (pos == null || at == null) return pos;
    if (lastHostPlaying == true) {
      return pos + DateTime.now().difference(at).inMilliseconds;
    }
    return pos;
  }

  /// Latest sync state FOR ANY participant (id -> snapshot). Powers the
  /// per-person progress bars and the pause-on-disconnect logic.
  final Map<String, ({int positionMs, bool playing, DateTime receivedAt})>
  remoteStates = {};

  /// (position, playing, receivedAt, name, avatarUrl) of the OTHER
  /// participant, for painting their avatar marker on my progress bar.
  /// Updated on every sync broadcast from them and on presence changes;
  /// the overlay extrapolates while they play.
  final ValueNotifier<
    ({
      Duration position,
      bool playing,
      DateTime at,
      String? name,
      String? avatarUrl,
    })?
  >
  remoteBarState = ValueNotifier(null);

  /// Age (ms) of the last received sync message: the one-way sync
  /// latency display. Negative (clock skew) clamps to 0.
  int? lastSyncAgeMs;

  /// Guest signalled "my video finished loading, waiting for the host
  /// to press play". Host UI surfaces this; cleared on play/new episode.
  bool guestReady = false;
  String? guestReadyFrom;

  void clearGuestReady() {
    if (!guestReady) return;
    guestReady = false;
    guestReadyFrom = null;
    notifyListeners();
  }

  ({int positionMs, bool playing, DateTime receivedAt})? stateFor(
    String userId,
  ) => remoteStates[userId];

  /// Projected current position of a participant (advances while playing).
  int? projectedPositionMsFor(String userId) {
    final s = remoteStates[userId];
    if (s == null) return null;
    if (s.playing) {
      return s.positionMs +
          DateTime.now().difference(s.receivedAt).inMilliseconds;
    }
    return s.positionMs;
  }

  String? get otherUserId {
    for (final p in participants) {
      if (p.id != localUserId) return p.id;
    }
    return null;
  }

  /// Set by the player page: seeks this player to the remote position
  /// immediately (the manual "Sincronizar" button).
  Future<void> Function()? onForceSync;

  /// Player page hooks for the floating "write" button: go vertical
  /// (chat) / return to fullscreen landscape.
  VoidCallback? onRequestVertical;
  VoidCallback? onRequestFullscreen;

  /// Incremented to ask the room panel to focus its chat input.
  final ValueNotifier<int> chatFocusRequest = ValueNotifier(0);

  void requestChatFocus() => chatFocusRequest.value++;

  /// Incremented by the panel after sending a message that was armed
  /// by the floating write button (return to fullscreen).
  final ValueNotifier<int> returnToFullscreen = ValueNotifier(0);
  bool _returnArmed = false;

  void armReturnToFullscreen() => _returnArmed = true;

  bool consumeReturnArmed() {
    final v = _returnArmed;
    _returnArmed = false;
    return v;
  }

  /// True while the player page shows both cameras in its side column
  /// (landscape side-cams mode): the floating layer then hides its own
  /// camera windows to avoid duplicates.
  bool playerOwnsCameras = false;

  // --- Player binding token -------------------------------------------------
  // force-episode replaces the player page: the NEW page binds first,
  // then the OLD page is disposed. Without a token the old dispose
  // clobbered the new page's bindings (playerOwnsCameras=false,
  // callbacks=null, presence=browsing), leaving floating buttons with
  // wrong visibility rules. Each player page takes a fresh token in
  // _initSyncRoom and only unbinds while it still holds the token.
  Object? _playerBinding;

  Object get playerBindingToken => _playerBinding ??= Object();

  Object beginPlayerBinding() {
    final token = Object();
    _playerBinding = token;
    return token;
  }

  bool isCurrentPlayerBinding(Object? token) =>
      token != null && identical(token, _playerBinding);

  bool _bindingOk(Object? binding) =>
      binding == null || isCurrentPlayerBinding(binding);

  void setPlayerOwnsCameras(bool v, {Object? binding}) {
    if (!_bindingOk(binding)) return;
    if (playerOwnsCameras == v) return;
    playerOwnsCameras = v;
    notifyListeners();
  }

  /// True while a player page is alive (floating layer uses it to
  /// place its buttons: title row in the lobby vs under the video
  /// top bar inside the player).
  bool playerActive = false;

  void setPlayerActive(bool v, {Object? binding}) {
    if (!_bindingOk(binding)) return;
    if (playerActive == v) return;
    playerActive = v;
    notifyListeners();
  }

  // --- Host server following --------------------------------------------------
  // Host-owned switch: when on, guests join with the host's current
  // server and follow its server switches for the shared episode.
  bool _followServer = true;
  bool get followServer => _followServer;

  /// The host participant (by presence), if any.
  SyncParticipant? get hostParticipant {
    for (final p in participants) {
      if (p.isHost) return p;
    }
    return null;
  }

  /// Whether guests should follow the host's server (host's own flag on
  /// this device; the host participant's flag when I'm a guest).
  bool get hostFollowServer =>
      _isHost ? _followServer : (hostParticipant?.followServer ?? true);

  String? _announcedServer;
  String? _announcedServerLang;
  String? _announcedServerUrl;

  String? get announcedServer => _announcedServer;

  /// Host toggles "guests use my server". Turning it ON immediately
  /// pulls guests onto the host's current server (player-side).
  Future<void> setFollowServer(bool v) async {
    _followServer = v;
    notifyListeners();
    await setPresenceState(
      slug: _announcedSlug,
      episode: _announcedEpisode,
      state: _announcedSlug != null ? 'playing' : 'browsing',
    );
    if (_isHost) {
      await sendSync(
        'server-follow',
        positionMs: 0,
        playing: false,
        extra: {
          'on': v,
          'server': _announcedServer,
          'serverLang': _announcedServerLang,
          'serverUrl': _announcedServerUrl,
          'slug': _announcedSlug,
          'episode': _announcedEpisode,
        },
      );
      if (v && _announcedServer != null) {
        _pushNotification('Los invitados siguen tu servidor', 'host');
      }
    }
  }

  // --- Reconnection + room notifications ----------------------------------

  /// True while the user intends to be in a room (set by _join, cleared
  /// by leave()): the subscribe loop keeps retrying with backoff until
  /// the channel is back or the user leaves manually.
  bool _wantRoom = false;
  bool get wantRoom => _wantRoom;

  /// Room activity feed for the bell button (joins, ready, suggestions).
  final List<({String text, DateTime at, String kind})> roomNotifications = [];
  int unseenNotifications = 0;

  void _pushNotification(String text, String kind) {
    roomNotifications.add((text: text, at: DateTime.now(), kind: kind));
    if (roomNotifications.length > 50) roomNotifications.removeAt(0);
    unseenNotifications++;
    notifyListeners();
  }

  void markNotificationsSeen() {
    if (unseenNotifications == 0) return;
    unseenNotifications = 0;
    notifyListeners();
  }

  /// Latest guest suggestion (anime to watch next), shown to the host.
  ({String slug, String title, String fromName})? pendingSuggestion;

  void clearSuggestion() {
    if (pendingSuggestion == null) return;
    pendingSuggestion = null;
    notifyListeners();
  }

  /// Avatar URL of any participant (by user id), for chat avatars.
  String? avatarUrlFor(String userId) {
    final mine = userId == localUserId;
    if (mine) return AccountService.instance.effectiveAvatarUrl;
    for (final p in participants) {
      if (p.id == userId) return p.avatarUrl;
    }
    return null;
  }

  String nameFor(String userId) {
    if (userId == localUserId) return localName;
    for (final p in participants) {
      if (p.id == userId) return p.name;
    }
    return 'Invitado';
  }

  /// True after a "Sincronizar" press: both players are paused at the
  /// presser's minute and ONLY the host pressing play resumes them.
  bool syncedPaused = false;

  void setSyncedPaused(bool v) {
    if (syncedPaused == v) return;
    syncedPaused = v;
    notifyListeners();
  }

  // --- Call signaling (incoming/outgoing ringing) -------------------------
  // Enabling mic/cam STARTS a call: the other side must answer before
  // media flows (like a phone call). While ringing, both players are
  // paused (handled in the player page). Accepting connects the PCs;
  // rejecting turns the caller's devices back off.

  bool callAccepted = false;
  bool outgoingRing = false;
  ({String fromId, String fromName, String kind})? incomingCall;

  String get _callKind => camOn && micOn
      ? 'video y voz'
      : camOn
      ? 'video'
      : 'voz';

  Future<void> _sendCallOffer() async {
    outgoingRing = true;
    notifyListeners();
    await sendSync(
      'call-offer',
      positionMs: 0,
      playing: false,
      extra: {'kind': _callKind},
    );
  }

  Future<void> acceptCall() async {
    final incoming = incomingCall;
    if (incoming == null) return;
    incomingCall = null;
    callAccepted = true;
    notifyListeners();
    await sendSync('call-accept', positionMs: 0, playing: false);
    // Answering joins LISTENING ONLY: capture the mic but start muted
    // and keep OUR camera OFF — we watch the caller's video; turning
    // our camera on later is a deliberate tap (which now also works
    // thanks to the receiver-side renderer rebind).
    try {
      if (await _ensurePermissions(wantVideo: false)) {
        await call.startLocal(audio: true, video: camOn);
        callReady = true;
        micOn = false;
        await call.setMicEnabled(false);
        if (camOn) await call.setCamEnabled(true);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Kaori: accept capture failed -> $e');
    }
    _connectPeersIfNeeded();
  }

  Future<void> rejectCall() async {
    if (incomingCall == null) return;
    incomingCall = null;
    notifyListeners();
    await sendSync('call-reject', positionMs: 0, playing: false);
  }

  Future<void> cancelOutgoingCall() async {
    if (!outgoingRing) return;
    outgoingRing = false;
    notifyListeners();
    await sendSync('call-cancel', positionMs: 0, playing: false);
    await _turnOffDevices();
  }

  Future<void> _turnOffDevices() async {
    if (micOn) await setMic(false);
    if (camOn) await setCam(false);
    callReady = false;
    notifyListeners();
  }

  // --- Frontal flash (white borders around the video) ---------------------
  // Toggling it on either device applies it on BOTH (room-wide), long
  // press changes the color (also synced).
  bool flashOn = false;
  int flashColor = 0xFFFFFFFF;

  Future<void> toggleFlash() async {
    flashOn = !flashOn;
    notifyListeners();
    await sendSync(
      'flash',
      positionMs: 0,
      playing: false,
      extra: {'on': flashOn, 'color': flashColor},
    );
  }

  Future<void> setFlashColor(int argb) async {
    flashColor = argb;
    notifyListeners();
    await sendSync(
      'flash',
      positionMs: 0,
      playing: false,
      extra: {'on': flashOn, 'color': flashColor},
    );
  }

  /// Host forces guests onto their current episode (optional).
  Future<void> forceGuestToEpisode(String slug, int episode) async {
    await sendSync(
      'force-episode',
      positionMs: 0,
      playing: false,
      extra: {'slug': slug, 'episode': episode},
    );
  }

  /// Sends an anime suggestion to the room (guest -> host).
  Future<void> sendSuggest(String slug, String title) async {
    await sendSync(
      'suggest',
      positionMs: 0,
      playing: false,
      extra: {'slug': slug, 'title': title, 'fromName': localName},
    );
  }

  /// Forces an immediate reconnection attempt (panel "Reintentar").
  void retryNow() {
    if (!_wantRoom || _joined) return;
    _subscribeRetries = 0;
    joining = true;
    notifyListeners();
    unawaited(_reconnectChannel());
  }

  Future<void> forceSyncNow() async {
    final cb = onForceSync;
    if (cb != null) {
      await cb();
      return;
    }
    if (!_isHost) {
      await sendSync('state-request', positionMs: 0, playing: false);
    }
  }

  final String localUserId;
  String _localName;
  String get localName => _localName;

  /// App-wide shared controller: the room survives navigating away from
  /// the player (lobby first, playback later).
  static SyncRoomController? _shared;
  static SyncRoomController get shared =>
      _shared ??= SyncRoomController(localName: 'Invitado');

  void setLocalName(String name) {
    if (name.trim().isNotEmpty) _localName = name.trim();
  }

  RealtimeChannel? _channel;
  String? _code;

  bool _isOriginalHost = false;
  bool _lastKnownHostPublic = false;
  Timer? _hostElectionTimer;

  /// True while the lobby page (VerJuntosPage) is in front: floating
  /// chat bubbles stay out of the lobby (chat lives in the panel).
  bool inLobbyPage = false;

  void setInLobbyPage(bool v) {
    if (inLobbyPage == v) return;
    inLobbyPage = v;
    notifyListeners();
  }

  /// Grace timers before dropping a peer on presence-leave: presence
  /// key churn makes peers flicker leave+join within milliseconds,
  /// and dropping the PC then killed live calls instantly.
  final Map<String, Timer> _peerLeaveTimers = {};

  /// Last real activity (sync/signal/chat broadcast) per peer. Presence
  /// is only display data and flickers badly (Supabase key churn): a
  /// peer that keeps broadcasting sync heartbeats is ALIVE even when
  /// presence says "left". The leave grace must not kill its call.
  final Map<String, DateTime> _peerLastSeen = {};

  /// Peer ids ever seen (presence or broadcasts), so call recovery can
  /// re-add a peer whose presence entry went stale.
  final Set<String> _knownPeerIds = {};
  String? _knownHostId;
  Timer? _callRecoveryTimer;

  /// This device's audio shift applied via /audio (0 = in sync).
  /// Stored here (not only in the player) so a command received while
  /// in the lobby still applies when the episode player opens.
  Duration audioDelay = Duration.zero;

  void _notePeerActivity(String id) {
    if (id.isEmpty || id == localUserId) return;
    _peerLastSeen[id] = DateTime.now();
    _knownPeerIds.add(id);
  }

  /// Arms (or re-arms) the presence-leave grace check for [id]. On
  /// expiry the peer is dropped ONLY if it also stopped broadcasting
  /// and its PC is not connected; otherwise the check repeats. (The
  /// old fixed 4s drop tore down a healthy connected call the moment
  /// presence flickered — the host camera died ~5s after connecting.)
  void _armPeerLeaveCheck(String id) {
    _peerLeaveTimers[id]?.cancel();
    _peerLeaveTimers[id] = Timer(const Duration(seconds: 4), () {
      _peerLeaveTimers.remove(id);
      final seen = _peerLastSeen[id];
      final fresh =
          seen != null &&
          DateTime.now().difference(seen) < const Duration(seconds: 25);
      if (fresh || call.isPeerConnected(id)) {
        debugPrint(
          'Kaori: peer $id presence gone but still active '
          '(${seen == null ? 'never seen' : '${DateTime.now().difference(seen).inSeconds}s ago'}, '
          'connected=${call.isPeerConnected(id)}), keeping call',
        );
        _armPeerLeaveCheck(id);
        return;
      }
      debugPrint('Kaori: peer $id gone for good, removing');
      call.removePeer(id);
    });
  }

  /// Periodic safety net: while a call is accepted and devices are
  /// ready, re-add any known peer whose PC vanished (presence churn,
  /// stale removal). Without this, a dropped peer never came back
  /// because every reconnect path was presence-event-driven.
  void _ensurePeersRecovered() {
    if (!callReady || !callAccepted || !_joined) return;
    if (_isHost) {
      for (final id in _knownPeerIds.toList()) {
        if (id != localUserId && !call.hasPeer(id)) {
          debugPrint('Kaori: call recovery re-adding peer $id (host)');
          unawaited(
            call.addPeer(id, initiator: true, polite: false, send: _sendSignal),
          );
        }
      }
    } else {
      final hostId = _knownHostId;
      if (hostId != null && hostId != localUserId && !call.hasPeer(hostId)) {
        debugPrint('Kaori: call recovery re-adding host $hostId (guest)');
        unawaited(
          call.addPeer(
            hostId,
            initiator: true,
            polite: true,
            send: _sendSignal,
          ),
        );
      }
    }
  }

  void _startCallRecoveryTimer() {
    _callRecoveryTimer?.cancel();
    _callRecoveryTimer = Timer.periodic(const Duration(seconds: 8), (_) {
      _ensurePeersRecovered();
    });
  }

  bool _isHost = false;
  bool _joined = false;
  bool _isPublic = false;
  Timer? _publicHeartbeat;

  /// True between _join() and the channel reaching 'subscribed'
  /// (or final failure): the lobby shows "Conectando…" meanwhile.
  bool joining = false;
  int _subscribeRetries = 0;

  final List<SyncChatMessage> messages = [];
  List<SyncParticipant> participants = [];

  bool micOn = false;
  bool camOn = false;
  bool callReady = false;

  final RoomCallService call = RoomCallService();

  /// Set by the player page: applies a remote sync event to media_kit.
  Future<void> Function(Map<String, dynamic> event)? onRemoteSync;

  /// Set by the panel: surfaces transient messages (permissions, errors).
  ValueChanged<String>? onNotice;

  SyncRoomController({required String localName})
    : _localName = localName,
      localUserId = _randomId(12);

  static String _randomId(int length) {
    final rng = math.Random.secure();
    return List.generate(
      length,
      (_) => _alphabet[rng.nextInt(_alphabet.length)],
    ).join();
  }

  static String generateCode() => _randomId(6);

  String? get code => _code;
  bool get isHost => _isHost;
  bool get joined => _joined;
  bool get isPublic => _isPublic;

  /// Lists currently announced public rooms (fresh in the last 3 min).
  /// Also opportunistically deletes stale announcements.
  static Future<List<PublicRoom>> fetchPublicRooms() async {
    try {
      final client = Supabase.instance.client;
      final now = DateTime.now();
      unawaited(
        client
            .from('sync_rooms')
            .delete()
            .lt(
              'updated_at',
              now.subtract(const Duration(minutes: 10)).toIso8601String(),
            )
            .then((_) {})
            .catchError((_) {}),
      );
      final rows = await client
          .from('sync_rooms')
          .select('code, host_name, slug, episode, updated_at')
          .order('updated_at', ascending: false)
          .limit(20);
      final rooms = <PublicRoom>[];
      for (final row in (rows as List<dynamic>).cast<Map<String, dynamic>>()) {
        final updated = DateTime.tryParse(row['updated_at'] as String? ?? '');
        if (updated == null) continue;
        if (now.difference(updated) > const Duration(minutes: 3)) continue;
        rooms.add(
          PublicRoom(
            code: row['code'] as String? ?? '',
            hostName: row['host_name'] as String? ?? 'Invitado',
            slug: row['slug'] as String? ?? '',
            episode: (row['episode'] as num?)?.toInt() ?? 0,
            updatedAt: updated,
          ),
        );
      }
      return rooms;
    } catch (e) {
      debugPrint('Kaori: fetch public rooms failed -> $e');
      return [];
    }
  }

  /// Updates this user's presence state (browsing ↔ playing an episode).
  /// The host announces/refreshes its public row when it starts playing,
  /// so lobby guests see "watching X · Ep. N" and can jump in.
  Future<void> setPresenceState({
    String? slug,
    int? episode,
    required String state,
    String? server,
    String? serverLang,
    String? serverUrl,
  }) async {
    _announcedSlug = slug;
    _announcedEpisode = episode;
    if (server != null) _announcedServer = server;
    if (serverLang != null) _announcedServerLang = serverLang;
    if (serverUrl != null) _announcedServerUrl = serverUrl;
    final channel = _channel;
    if (channel != null && _joined) {
      try {
        await channel.track({
          'userId': localUserId,
          'name': localName,
          'isHost': _isHost,
          'slug': slug,
          'episode': episode,
          'state': state,
          'callReady': callReady,
          'avatarUrl': AccountService.instance.effectiveAvatarUrl,
          'origHost': _isOriginalHost,
          'isPublic': _isPublic,
          'server': _announcedServer,
          'serverLang': _announcedServerLang,
          'serverUrl': _announcedServerUrl,
          'followServer': _followServer,
        });
      } catch (_) {}
    }
    if (_isHost && _isPublic) {
      await _announcePublicRoom();
    }
    _refreshParticipants();
  }

  Future<void> _announcePublicRoom() async {
    final code = _code;
    if (code == null || !_isHost || !_isPublic) return;
    // Announce even while browsing (slug '' = "still choosing"): rooms
    // created from the lobby used to stay invisible in the public list
    // until the host pressed play on something.
    try {
      await _client.from('sync_rooms').upsert({
        'code': code,
        'host_name': localName,
        'slug': _announcedSlug ?? '',
        'episode': _announcedEpisode ?? 0,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
    } catch (e) {
      debugPrint('Kaori: announce room failed -> $e');
    }
  }

  String? _announcedSlug;
  int? _announcedEpisode;

  void _startPublicHeartbeat() {
    unawaited(_announcePublicRoom());
    _publicHeartbeat?.cancel();
    _publicHeartbeat = Timer.periodic(
      const Duration(seconds: 30),
      (_) => unawaited(_announcePublicRoom()),
    );
  }

  SupabaseClient get _client => Supabase.instance.client;

  String? get slugFromPresence {
    for (final p in participants) {
      if (p.isHost && p.slug != null) return p.slug;
    }
    return null;
  }

  int? get episodeFromPresence {
    for (final p in participants) {
      if (p.isHost && p.episode != null) return p.episode;
    }
    return null;
  }

  /// Creates a room and returns its code. [publicRoom] announces it in the
  /// public directory so anyone can find and join it with one tap.
  /// [slug]/[episode] may be null when creating from the lobby (the host
  /// is still browsing); they are announced once playback starts.
  Future<String> createRoom({
    String? slug,
    int? episode,
    bool publicRoom = false,
  }) async {
    final code = generateCode();
    await _join(
      code,
      isHost: true,
      slug: slug,
      episode: episode,
      publicRoom: publicRoom,
    );
    return code;
  }

  Future<void> joinRoom(String code, {String? slug, int? episode}) => _join(
    code.trim().toUpperCase(),
    isHost: false,
    slug: slug,
    episode: episode,
  );

  Future<void> _join(
    String code, {
    required bool isHost,
    required String? slug,
    required int? episode,
    bool publicRoom = false,
  }) async {
    // Already connected to THIS room (guest pressing "Ver ahora", or
    // re-entering the player): stay put. The old path called leave()
    // here, which stopped the call tracks — mic/camera died every time
    // anyone entered the episode from the lobby.
    if (_joined && _code == code && _channel != null) {
      unawaited(
        setPresenceState(
          slug: slug,
          episode: episode,
          state: slug != null ? 'playing' : 'browsing',
        ),
      );
      return;
    }
    await leave();
    // leave() clears _isPublic, so it is (re)set only AFTER leaving.
    _wantRoom = true;
    _isPublic = publicRoom;
    _code = code;
    _isHost = isHost;
    _isOriginalHost = isHost;
    _announcedSlug = slug;
    _announcedEpisode = episode;
    _announcedServer = null;
    _announcedServerLang = null;
    _announcedServerUrl = null;
    _followServer = true;
    messages.clear();
    participants = [];
    remoteStates.clear();
    remoteBarState.value = null;
    guestReady = false;
    guestReadyFrom = null;
    lastSyncAgeMs = null;
    joining = true;
    _subscribeRetries = 0;
    notifyListeners();

    _channel = _setupChannel(code);
    _channel!.subscribe(_handleSubscribeStatus);
  }

  /// Builds a fresh Realtime channel with every room handler bound.
  /// Reconnection recreates the channel object: resubscribing a
  /// 'closed' channel in place silently never rejoins (the old
  /// "room had a connection problem and never came back" bug).
  RealtimeChannel _setupChannel(String code) {
    final channel = _client.channel('room-$code');
    channel
        .onBroadcast(
          event: 'sync',
          callback: (payload) {
            final senderId = payload['senderId'] as String? ?? '';
            if (senderId == localUserId) return;
            // Any sync broadcast proves the sender is alive, whatever
            // presence currently claims.
            _notePeerActivity(senderId);
            _peerLeaveTimers.remove(senderId)?.cancel();
            final action = payload['action'] as String? ?? '';
            final now = DateTime.now();
            // Sync latency (one-way age of the message) for the UI chip.
            final serverNow = (payload['serverNow'] as num?)?.toInt();
            if (serverNow != null) {
              final age = now.millisecondsSinceEpoch - serverNow;
              lastSyncAgeMs = age.clamp(0, 60000);
            }
            final posMs = (payload['positionMs'] as num?)?.toInt();
            final playing = payload['playing'] as bool? ?? false;
            if (action == 'state' ||
                action == 'play' ||
                action == 'pause' ||
                action == 'seek' ||
                action == 'ready') {
              if (posMs != null && senderId.isNotEmpty) {
                remoteStates[senderId] = (
                  positionMs: posMs,
                  playing: playing,
                  receivedAt: now,
                );
                // Per-person progress bar marker (extrapolated by the
                // overlay while they play).
                SyncParticipant? sender;
                for (final p in participants) {
                  if (p.id == senderId) sender = p;
                }
                remoteBarState.value = (
                  position: Duration(milliseconds: posMs),
                  playing: playing,
                  at: now,
                  name: sender?.name,
                  avatarUrl: sender?.avatarUrl,
                );
              }
              // Host cache (for guest catch-up): only the HOST's states
              // count, so guests' heartbeats don't pollute it.
              final hostId = participants
                  .where((p) => p.isHost)
                  .firstOrNull
                  ?.id;
              if (!_isHost &&
                  (hostId == null || senderId == hostId) &&
                  action != 'ready') {
                lastHostPositionMs = posMs ?? lastHostPositionMs;
                lastHostPlaying = payload['playing'] as bool?;
                lastHostReceivedAt = now;
              }
            }
            if (action == 'host-command') {
              if (_isHost && senderId != localUserId) {
                debugPrint('Kaori: host-command received, demoting self');
                _pushNotification(
                  '${nameFor(senderId)} ahora es el anfitrión',
                  'host',
                );
                // Full demotion: drop every host privilege/state so the
                // ex-host stops announcing and cannot reclaim the role
                // via succession (origHost cleared — the command host
                // owns the room now).
                _isHost = false;
                _isOriginalHost = false;
                _isPublic = false;
                _publicHeartbeat?.cancel();
                _publicHeartbeat = null;
                guestReady = false;
                guestReadyFrom = null;
                _hostElectionTimer?.cancel();
                _hostElectionTimer = null;
                unawaited(
                  setPresenceState(
                    slug: _announcedSlug,
                    episode: _announcedEpisode,
                    state: _announcedSlug != null ? 'playing' : 'browsing',
                  ),
                );
                notifyListeners();
              }
            } else if (action == 'player-tutorial') {
              final who = nameFor(senderId);
              final st = payload['state'] as String? ?? 'start';
              _pushNotification(switch (st) {
                'done' => '$who terminó la guía del reproductor',
                'skip' => '$who omitió la guía del reproductor',
                _ => '$who es nuevo: está en la guía del reproductor',
              }, 'tutorial');
            } else if (action == 'server-follow') {
              final on = payload['on'] as bool? ?? true;
              _pushNotification(
                on
                    ? 'El anfitrión activó seguir su servidor'
                    : 'El anfitrión desactivó seguir su servidor',
                'host',
              );
              notifyListeners();
            } else if (action == 'reset-camera') {
              if (senderId != localUserId) {
                _pushNotification(
                  'Tu cámara se reinició por solicitud remota',
                  'reset',
                );
                unawaited(_resetOwnCamera());
              }
            } else if (action == 'force-episode') {
              _pushNotification('Te trajeron a otro episodio', 'force');
            } else if (action == 'audio-shift') {
              final secs = (payload['seconds'] as num?)?.toDouble() ?? 0;
              audioDelay = Duration(milliseconds: (secs * 1000).round());
              _pushNotification('Tu audio se movió ${secs}s', 'audio');
              notifyListeners();
            } else if (action == 'flash') {
              flashOn = payload['on'] as bool? ?? flashOn;
              flashColor = (payload['color'] as num?)?.toInt() ?? flashColor;
              notifyListeners();
            } else if (action == 'call-offer') {
              if (!callAccepted && incomingCall == null) {
                final fromName = nameFor(senderId);
                incomingCall = (
                  fromId: senderId,
                  fromName: fromName,
                  kind: payload['kind'] as String? ?? 'voz',
                );
                _pushNotification(
                  'Llamada entrante de $fromName (${incomingCall!.kind})',
                  'call',
                );
                notifyListeners();
              }
            } else if (action == 'call-accept') {
              if (outgoingRing) {
                outgoingRing = false;
                callAccepted = true;
                notifyListeners();
                // Refresh our own camera (off+on) — the manual ritual
                // that made the video actually flow after answering.
                if (camOn) {
                  unawaited(() async {
                    try {
                      // One-step refresh (single rebuild): the old
                      // stop+start rebuilt twice and crossed offers.
                      await call.refreshVideoTrack(withAudio: micOn);
                      await call.setCamEnabled(true);
                      await call.setMicEnabled(micOn);
                    } catch (e) {
                      debugPrint('Kaori: camera refresh failed -> $e');
                    }
                    _connectPeersIfNeeded();
                  }());
                } else {
                  _connectPeersIfNeeded();
                }
              }
            } else if (action == 'call-reject') {
              if (outgoingRing) {
                outgoingRing = false;
                notifyListeners();
                unawaited(_turnOffDevices());
              }
            } else if (action == 'call-cancel') {
              if (incomingCall != null) {
                incomingCall = null;
                notifyListeners();
              }
            } else if (action == 'suggest') {
              pendingSuggestion = (
                slug: payload['slug'] as String? ?? '',
                title: payload['title'] as String? ?? 'un anime',
                fromName: payload['fromName'] as String? ?? nameFor(senderId),
              );
              _pushNotification(
                '${pendingSuggestion!.fromName} sugiere: ${pendingSuggestion!.title}',
                'suggest',
              );
              notifyListeners();
            } else if (action == 'ready') {
              // "Ready" only counts when we are on the SAME episode:
              // a guest still loading a previous episode must not read
              // as ready for the one the host just switched to.
              var sameEpisode = false;
              if (_isHost) {
                for (final p in participants) {
                  if (p.id == senderId) {
                    sameEpisode =
                        p.slug != null &&
                        p.slug == _announcedSlug &&
                        p.episode == _announcedEpisode;
                  }
                }
              }
              if (sameEpisode) {
                guestReady = true;
                guestReadyFrom = senderId;
                _pushNotification('El invitado está listo ✓', 'ready');
              }
              notifyListeners();
            } else if (action == 'play') {
              // Host gave the order: the ready handshake is consumed.
              if (guestReady) {
                guestReady = false;
                guestReadyFrom = null;
                notifyListeners();
              }
            } else if (action == 'state') {
              // Refresh latency/participants-driven UI (throttled by the
              // 5s heartbeat cadence).
              notifyListeners();
            }
            onRemoteSync?.call(payload);
          },
        )
        .onBroadcast(
          event: 'chat',
          callback: (payload) {
            if (payload['senderId'] == localUserId) return;
            _notePeerActivity(payload['senderId'] as String? ?? '');
            messages.add(
              SyncChatMessage(
                id: payload['id'] as String? ?? _randomId(8),
                senderId: payload['senderId'] as String? ?? '',
                senderName: payload['senderName'] as String? ?? 'Invitado',
                text: payload['text'] as String? ?? '',
                createdAt: DateTime.now(),
              ),
            );
            notifyListeners();
          },
        )
        .onBroadcast(
          event: 'signal',
          callback: (payload) async {
            final from = payload['from'] as String? ?? '';
            if (from.isEmpty || from == localUserId) return;
            _notePeerActivity(from);
            _peerLeaveTimers.remove(from)?.cancel();
            final to = payload['to'] as String? ?? '';
            if (to.isNotEmpty && to != localUserId) return;
            final data = (payload['data'] as Map?)?.cast<String, dynamic>();
            if (data == null) return;
            // A 'restart' from a peer we no longer have (dropped by a
            // stale presence leave): materialize a fresh PC instead of
            // ignoring it forever. The guest re-offers; the host waits.
            if (data['type'] == 'restart' && !call.hasPeer(from)) {
              if (callReady) {
                debugPrint(
                  'Kaori: restart from missing peer $from -> materializing '
                  '(isHost=$_isHost)',
                );
                await call.addPeer(
                  from,
                  initiator: !_isHost,
                  polite: !_isHost,
                  send: _sendSignal,
                );
              }
              return;
            }
            // Materialize the PC when the other side's offer arrives.
            // Polite is ROLE-based (perfect negotiation): the host is
            // always impolite, the guest always polite — regardless of
            // who offered first. Both-impolite deadlocks in CONNECTING.
            if (data['type'] == 'offer' && !call.hasPeer(from)) {
              debugPrint(
                'Kaori: signal offer from $from -> materializing pc '
                '(isHost=$_isHost)',
              );
              await call.addPeer(
                from,
                initiator: false,
                polite: !_isHost,
                send: _sendSignal,
              );
            }
            await call.handleSignal(from, data);
          },
        )
        .onPresenceSync((_) => _refreshParticipants())
        .onPresenceJoin((payload) {
          for (final presence in payload.newPresences) {
            final p = presence.payload;
            final id = p['userId'] as String?;
            if (id != null) {
              _peerLeaveTimers.remove(id)?.cancel();
              _notePeerActivity(id);
              debugPrint('Kaori: presence JOIN $id');
            }
            if (id != null && id != localUserId) {
              _pushNotification(
                '${p['name'] ?? 'Invitado'} se unió a la sala',
                'join',
              );
            }
          }
          _refreshParticipants();
          // Host initiates WebRTC offers to newcomers (call optional).
          if (_isHost && callReady) {
            for (final p in participants) {
              if (p.id != localUserId && !call.hasPeer(p.id)) {
                unawaited(
                  call.addPeer(
                    p.id,
                    initiator: true,
                    polite: false,
                    send: _sendSignal,
                  ),
                );
              }
            }
          }
        })
        .onPresenceLeave((payload) {
          // (grace handling below)
          for (final p in payload.leftPresences) {
            final id = p.payload['userId'] as String?;
            if (id == null || id == localUserId) continue;
            debugPrint('Kaori: presence LEAVE $id (grace check)');
            // Grace period: presence keys churn on rejoin/socket
            // hiccups; only drop the peer if it also stopped
            // broadcasting and is not connected (see _armPeerLeaveCheck).
            _armPeerLeaveCheck(id);
          }
          _refreshParticipants();
        });
    return channel;
  }

  /// Recreates the channel from scratch and resubscribes (the only
  /// reliable way back after a 'closed'/'channelError' status).
  Future<void> _reconnectChannel() async {
    final code = _code;
    if (code == null || !_wantRoom) return;
    final old = _channel;
    _channel = _setupChannel(code);
    if (old != null) {
      try {
        await _client.removeChannel(old);
      } catch (_) {}
    }
    if (!_wantRoom || _joined) return;
    _channel!.subscribe(_handleSubscribeStatus);
  }

  Future<void> _handleSubscribeStatus(
    RealtimeSubscribeStatus status, [
    dynamic error,
  ]) async {
    final channel = _channel;
    if (channel == null) return;
    {
      if (status == RealtimeSubscribeStatus.subscribed) {
        _joined = true;
        joining = false;
        _subscribeRetries = 0;
        if (_isHost && _isPublic) {
          _startPublicHeartbeat();
        }
        _startCallRecoveryTimer();
        await channel.track({
          'userId': localUserId,
          'name': localName,
          'isHost': _isHost,
          'slug': _announcedSlug,
          'episode': _announcedEpisode,
          'state': _announcedSlug != null ? 'playing' : 'browsing',
          'callReady': callReady,
          'avatarUrl': AccountService.instance.effectiveAvatarUrl,
          'origHost': _isOriginalHost,
          'isPublic': _isPublic,
          'server': _announcedServer,
          'serverLang': _announcedServerLang,
          'serverUrl': _announcedServerUrl,
          'followServer': _followServer,
        });
        _refreshParticipants();
        notifyListeners();
        if (!_isHost) {
          // Ask the host where playback is right now (catch-up sync).
          unawaited(sendSync('state-request', positionMs: 0, playing: false));
        }
      } else if (status == RealtimeSubscribeStatus.channelError ||
          status == RealtimeSubscribeStatus.timedOut ||
          status == RealtimeSubscribeStatus.closed) {
        debugPrint('Kaori: room channel $status $error');
        if (_wantRoom && _code != null && !_joined) {
          // Reconnection loop: keep trying with backoff (2s, 4s, … 15s)
          // for as long as the user wants to be in this room. The
          // lobby shows "Conectando…" (+ manual retry) meanwhile.
          _subscribeRetries++;
          joining = true;
          notifyListeners();
          // No intrusive popup: the panel shows a discreet
          // "Reconectando…" strip while this loop runs.
          final waitSecs = (2 * _subscribeRetries).clamp(2, 15);
          unawaited(
            Future<void>.delayed(Duration(seconds: waitSecs), () {
              if (_wantRoom && !_joined) {
                unawaited(_reconnectChannel());
              }
            }),
          );
        } else {
          joining = false;
          notifyListeners();
          onNotice?.call('La sala tuvo un problema de conexión.');
        }
      }
    }
  }

  void _refreshParticipants() {
    final channel = _channel;
    if (channel == null) return;
    final state = channel.presenceState();
    final seen = <String>{};
    final result = <SyncParticipant>[];
    for (final single in state) {
      for (final presence in single.presences) {
        final participant = SyncParticipant.fromPresence(presence.payload);
        if (participant.id.isEmpty || !seen.add(participant.id)) continue;
        result.add(participant);
      }
    }
    result.sort((a, b) {
      if (a.isHost != b.isHost) return a.isHost ? -1 : 1;
      return a.name.compareTo(b.name);
    });
    participants = result;
    for (final p in participants) {
      if (p.id == localUserId) continue;
      _knownPeerIds.add(p.id);
      if (p.isHost) _knownHostId = p.id;
    }
    // Keep the progress-bar marker's identity (name/avatar) fresh even
    // before the next sync heartbeat from the other participant.
    final other = otherUserId;
    final prev = remoteBarState.value;
    if (other != null && prev != null) {
      SyncParticipant? otherP;
      for (final p in participants) {
        if (p.id == other) otherP = p;
      }
      if (otherP != null &&
          (prev.name != otherP.name || prev.avatarUrl != otherP.avatarUrl)) {
        remoteBarState.value = (
          position: prev.position,
          playing: prev.playing,
          at: prev.at,
          name: otherP.name,
          avatarUrl: otherP.avatarUrl,
        );
      }
    }
    // --- Host succession ---------------------------------------------------
    final hostNow = participants.where((p) => p.isHost).firstOrNull;
    if (hostNow != null) _lastKnownHostPublic = hostNow.isPublic;
    final origPresent = participants.any((p) => p.origHost);
    if (_isHost && !_isOriginalHost && origPresent) {
      // The original host is back: hand the role back.
      debugPrint('Kaori: original host returned, demoting self');
      _isHost = false;
      _isPublic = false;
      _publicHeartbeat?.cancel();
      _publicHeartbeat = null;
      guestReady = false;
      guestReadyFrom = null;
      unawaited(
        setPresenceState(
          slug: _announcedSlug,
          episode: _announcedEpisode,
          state: _announcedSlug != null ? 'playing' : 'browsing',
        ),
      );
      notifyListeners();
    } else if (!_isHost &&
        !participants.any((p) => p.isHost) &&
        participants.length >= 2) {
      // No host around: schedule promotion after a grace period (the
      // host may just be flickering presence).
      _hostElectionTimer ??= Timer(const Duration(seconds: 6), () {
        _hostElectionTimer = null;
        if (!_joined || _isHost || participants.any((p) => p.isHost)) return;
        debugPrint('Kaori: promoting self to host (succession)');
        _isHost = true;
        if (_lastKnownHostPublic) {
          _isPublic = true;
          _startPublicHeartbeat();
        }
        unawaited(
          setPresenceState(
            slug: _announcedSlug,
            episode: _announcedEpisode,
            state: _announcedSlug != null ? 'playing' : 'browsing',
          ),
        );
        if (callReady) _connectPeersIfNeeded();
        notifyListeners();
      });
    } else {
      _hostElectionTimer?.cancel();
      _hostElectionTimer = null;
    }

    if (_isHost && callReady) {
      for (final p in participants) {
        if (p.id != localUserId && !call.hasPeer(p.id)) {
          unawaited(
            call.addPeer(
              p.id,
              initiator: true,
              polite: false,
              send: _sendSignal,
            ),
          );
        }
      }
    } else if (!_isHost && callReady) {
      // Guest captured first: offer to the host as soon as it appears.
      _connectPeersIfNeeded();
    }
    notifyListeners();
  }

  Future<void> _sendSignal(String to, Map<String, dynamic> data) async {
    final channel = _channel;
    if (channel == null) return;
    await channel.sendBroadcastMessage(
      event: 'signal',
      payload: {'from': localUserId, 'to': to, 'data': data},
    );
  }

  /// Broadcasts a playback action to the room.
  Future<void> sendSync(
    String action, {
    required int positionMs,
    required bool playing,
    Map<String, dynamic> extra = const {},
  }) async {
    final channel = _channel;
    if (channel == null || !_joined) return;
    await channel.sendBroadcastMessage(
      event: 'sync',
      payload: {
        'senderId': localUserId,
        'action': action,
        'positionMs': positionMs,
        'playing': playing,
        'serverNow': DateTime.now().millisecondsSinceEpoch,
        ...extra,
      },
    );
  }

  /// Hidden chat commands (never posted as messages):
  /// - /seranfitrión: the sender becomes host (current host demotes).
  /// - /reset: asks the OTHER person to restart their camera.
  Future<void> _becomeHostViaCommand() async {
    if (_isHost) return;
    _isHost = true;
    // Own the room fully: marking origHost is what stops the
    // succession guard from instantly demoting us back (it hands the
    // role to the ORIGINAL host whenever one is present — after a
    // command takeover, we ARE that host).
    _isOriginalHost = true;
    _hostElectionTimer?.cancel();
    _hostElectionTimer = null;
    // Inherit the public announcement if the room was public.
    if (_lastKnownHostPublic) _isPublic = true;
    guestReady = false;
    guestReadyFrom = null;
    notifyListeners();
    await sendSync('host-command', positionMs: 0, playing: false);
    await setPresenceState(
      slug: _announcedSlug,
      episode: _announcedEpisode,
      state: _announcedSlug != null ? 'playing' : 'browsing',
    );
    if (_isPublic) _startPublicHeartbeat();
    if (callReady) _connectPeersIfNeeded();
    _pushNotification('Ahora eres el anfitrión', 'host');
  }

  Future<void> _resetOwnCamera() async {
    if (!camOn) return;
    debugPrint('Kaori: remote /reset — restarting own camera');
    try {
      await call.refreshVideoTrack(withAudio: micOn);
      await call.setCamEnabled(true);
      await call.setMicEnabled(micOn);
    } catch (e) {
      debugPrint('Kaori: camera reset failed -> $e');
    }
  }

  Future<void> sendChat(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final lower = trimmed.toLowerCase();
    if (lower == '/seranfitrión' || lower == '/seranfitrion') {
      await _becomeHostViaCommand();
      return;
    }
    if (lower == '/reset') {
      _pushNotification('Pediste reiniciar la cámara del otro', 'reset');
      await sendSync('reset-camera', positionMs: 0, playing: false);
      return;
    }
    final audioMatch = RegExp(
      r'^/audio\s+(-?\d+(?:\.\d+)?)$',
    ).firstMatch(lower);
    if (audioMatch != null) {
      final secs = double.parse(audioMatch.group(1)!).clamp(-60.0, 60.0);
      _pushNotification('Pediste mover el audio ${secs}s al otro', 'audio');
      await sendSync(
        'audio-shift',
        positionMs: 0,
        playing: false,
        extra: {'seconds': secs},
      );
      return;
    }
    if (lower == '/forzartraer') {
      // Bring the other person to MY current episode.
      final slug = _announcedSlug;
      if (slug == null) {
        onNotice?.call('Abre un episodio primero para forzar el cambio.');
        return;
      }
      _pushNotification('Forzaste el cambio de episodio', 'force');
      await forceGuestToEpisode(slug, _announcedEpisode ?? 1);
      return;
    }
    if (lower == '/comandos') {
      // Posted as a normal message so both sides can see the list.
      text =
          'Comandos: /seranfitrión (hacerte anfitrión) · '
          '/reset (reiniciar la cámara del otro) · '
          '/forzarTraer (traer al otro a tu episodio) · '
          '/audio <segundos> (mover el audio del otro, ej. /audio 2)';
    }
    final effectiveText = lower == '/comandos' ? text : trimmed;
    final message = SyncChatMessage(
      id: _randomId(10),
      senderId: localUserId,
      senderName: localName,
      text: effectiveText,
      createdAt: DateTime.now(),
    );
    messages.add(message);
    notifyListeners();
    final channel = _channel;
    if (channel == null) return;
    await channel.sendBroadcastMessage(
      event: 'chat',
      payload: {
        'id': message.id,
        'senderId': localUserId,
        'senderName': localName,
        'text': effectiveText,
      },
    );
  }

  // --- Optional voice/video call -------------------------------------------

  Future<bool> _ensurePermissions({required bool wantVideo}) async {
    if (kIsWeb || !Platform.isAndroid) return true;
    final mic = await Permission.microphone.request();
    if (!mic.isGranted) {
      onNotice?.call(
        'Sin permiso de micrófono no puede haber voz en la llamada.',
      );
      return false;
    }
    if (wantVideo) {
      final cam = await Permission.camera.request();
      if (!cam.isGranted) {
        onNotice?.call('Sin permiso de cámara solo compartiremos voz.');
        return false;
      }
    }
    return true;
  }

  Future<void> setMic(bool on) async {
    micOn = on;
    if (on) {
      try {
        if (!await _ensurePermissions(wantVideo: camOn)) {
          micOn = false;
          notifyListeners();
          return;
        }
        // Captures the microphone only if it is not captured yet; enabling
        // mic later (after a camera-only start) goes through the same path.
        // A capture failure surfaces as a notice, never as a crash.
        await call.startLocal(audio: true, video: camOn);
      } catch (e) {
        debugPrint('Kaori: setMic capture failed -> $e');
        micOn = false;
        onNotice?.call('No se pudo activar el micrófono en este equipo.');
        notifyListeners();
        return;
      }
      if (!callReady) {
        callReady = true;
        // First device of a call: ring the other side (or answer theirs).
        if (!callAccepted && incomingCall != null) {
          unawaited(acceptCall());
        } else if (!callAccepted) {
          unawaited(_sendCallOffer());
        } else {
          _connectPeersIfNeeded();
        }
      }
    }
    // Re-apply BOTH flags after any capture/rebuild: enabling the camera
    // must never implicitly enable the mic (and vice versa), whatever
    // the native layer did with rebuilt tracks.
    await call.setMicEnabled(micOn);
    await call.setCamEnabled(camOn);
    notifyListeners();
    unawaited(
      setPresenceState(
        slug: _announcedSlug,
        episode: _announcedEpisode,
        state: _announcedSlug != null ? 'playing' : 'browsing',
      ),
    );
  }

  Future<void> setCam(bool on) async {
    camOn = on;
    if (on) {
      try {
        if (!await _ensurePermissions(wantVideo: true)) {
          camOn = false;
          notifyListeners();
          return;
        }
        // Captures the camera only if it is not captured yet. Established
        // peers get the new track via a fresh PC rebuild + restart signal
        // inside RoomCallService (never renegotiating a live PC — that
        // was the libjingle SIGABRT when turning the camera on).
        await call.startLocal(audio: micOn, video: true);
      } catch (e) {
        debugPrint('Kaori: setCam capture failed -> $e');
        camOn = false;
        onNotice?.call('No se pudo activar la cámara en este equipo.');
        notifyListeners();
        return;
      }
      if (!callReady) {
        callReady = true;
        if (!callAccepted && incomingCall != null) {
          unawaited(acceptCall());
        } else if (!callAccepted) {
          unawaited(_sendCallOffer());
        } else {
          _connectPeersIfNeeded();
        }
      }
    } else {
      // Real camera off: stop the tracks (not just mute) so the device
      // is released and peers renegotiate without a dead video line.
      await call.stopVideoTracks();
    }
    await call.setMicEnabled(micOn);
    await call.setCamEnabled(camOn);
    notifyListeners();
    unawaited(
      setPresenceState(
        slug: _announcedSlug,
        episode: _announcedEpisode,
        state: _announcedSlug != null ? 'playing' : 'browsing',
      ),
    );
  }

  void _connectPeersIfHost() {
    if (!_isHost) return;
    for (final p in participants) {
      if (p.id != localUserId && !call.hasPeer(p.id)) {
        unawaited(
          call.addPeer(p.id, initiator: true, polite: false, send: _sendSignal),
        );
      }
    }
  }

  /// Whoever captures FIRST (mic or cam) starts the connection: a
  /// guest enabling devices before the host did used to go nowhere
  /// (only the host initiated), so their mic/camera never arrived
  /// until the other side also enabled something.
  void _connectPeersIfNeeded() {
    if (_isHost) {
      _connectPeersIfHost();
      return;
    }
    final host = participants.where((p) => p.isHost).firstOrNull;
    debugPrint(
      'Kaori: guest connect attempt host=${host?.id} '
      'participants=${participants.map((p) => p.id).toList()}',
    );
    if (host == null || host.id == localUserId) return;
    if (!call.hasPeer(host.id)) {
      unawaited(
        // Guest is ALWAYS the polite peer (even when it offers first),
        // so crossing offers resolve instead of deadlocking.
        call.addPeer(host.id, initiator: true, polite: true, send: _sendSignal),
      );
    }
  }

  /// Ends the voice/video call WITHOUT leaving the room: mic and
  /// camera go off locally, peer connections stop, and (by default)
  /// the hangup is broadcast so the other side ends its call too.
  Future<void> hangUpCall({bool notifyPeers = true}) async {
    if (micOn) await setMic(false);
    if (camOn) await setCam(false);
    if (notifyPeers) {
      unawaited(sendSync('call-hangup', positionMs: 0, playing: false));
    }
    await call.stopAll();
    callReady = false;
    callAccepted = false;
    outgoingRing = false;
    incomingCall = null;
    notifyListeners();
  }

  Future<void> leave({bool keepCodeForRejoin = false}) async {
    _wantRoom = false;
    _hostElectionTimer?.cancel();
    _hostElectionTimer = null;
    _isOriginalHost = false;
    for (final t in _peerLeaveTimers.values) {
      t.cancel();
    }
    _peerLeaveTimers.clear();
    _peerLastSeen.clear();
    _knownPeerIds.clear();
    _knownHostId = null;
    _callRecoveryTimer?.cancel();
    _callRecoveryTimer = null;
    audioDelay = Duration.zero;
    final channel = _channel;
    _channel = null;
    _joined = false;
    _publicHeartbeat?.cancel();
    _publicHeartbeat = null;
    final code = _code;
    if (_isHost && _isPublic && code != null) {
      try {
        await _client.from('sync_rooms').delete().eq('code', code);
      } catch (_) {}
    }
    _isPublic = false;
    if (!keepCodeForRejoin) {
      _code = null;
      _isHost = false;
    }
    participants = [];
    messages.clear();
    remoteStates.clear();
    remoteBarState.value = null;
    guestReady = false;
    guestReadyFrom = null;
    _announcedServer = null;
    _announcedServerLang = null;
    _announcedServerUrl = null;
    _followServer = true;
    playerOwnsCameras = false;
    playerActive = false;
    _playerBinding = null;
    lastSyncAgeMs = null;
    joining = false;
    _subscribeRetries = 0;
    micOn = false;
    camOn = false;
    callReady = false;
    callAccepted = false;
    outgoingRing = false;
    incomingCall = null;
    flashOn = false;
    await call.stopAll();
    if (channel != null) {
      try {
        await channel.untrack();
      } catch (_) {}
      try {
        await _client.removeChannel(channel);
      } catch (_) {}
    }
    if (code != null) notifyListeners();
  }

  @override
  void dispose() {
    unawaited(leave());
    call.dispose();
    super.dispose();
  }
}
