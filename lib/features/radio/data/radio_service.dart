import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Japanese radio (listen.moe — the same stream as the Kaori website).
///
/// Playback is a plain audio [Player] opened on `https://listen.moe/stream`.
/// Rich "now playing" data (song, artists, album + cover art on
/// cdn.listen.moe, sources/anime, listeners, who requested it and the
/// previous tracks) comes from the public gateway socket
/// `wss://listen.moe/gateway_v2`: send `{op:0,d:{auth:""}}`, answer the
/// heartbeat with `{op:9}` every `heartbeat` seconds, and track updates
/// arrive as `{op:1, t:"TRACK_UPDATE", d:{...}}`.
///
/// Everything is opt-in: the radio only connects/plays after the user
/// enables it in Ajustes → Radio japonesa. Reopening the app with the
/// radio left enabled restores the metadata feed but waits for an
/// explicit play press (no surprise audio at launch); playing an
/// episode pauses the stream automatically.
class RadioService extends ChangeNotifier {
  RadioService._();

  static final RadioService instance = RadioService._();

  static const _kEnabled = 'radio_enabled';
  static const _kVolume = 'radio_volume';
  static const streamUrl = 'https://listen.moe/stream';
  static const gatewayUrl = 'wss://listen.moe/gateway_v2';
  static const siteUrl = 'https://listen.moe/';

  bool _enabled = false;
  bool _playing = false;
  bool _loaded = false;
  double _volume = 0.35; // 0..1, sent to mpv as 0..100
  RadioNowPlaying? _nowPlaying;
  bool _connecting = false;

  Player? _player;
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _wsSub;
  Timer? _heartbeat;
  Timer? _reconnect;

  bool get enabled => _enabled;
  bool get playing => _playing;
  double get volume => _volume;
  RadioNowPlaying? get nowPlaying => _nowPlaying;

  /// Restores the saved preference. If the radio was left enabled, the
  /// metadata socket reconnects so Ajustes shows what is playing, but
  /// the stream itself only starts on an explicit play press.
  Future<void> init() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      _enabled = prefs.getBool(_kEnabled) ?? false;
      _volume = (prefs.getDouble(_kVolume) ?? 0.35).clamp(0.0, 1.0);
    } catch (_) {}
    notifyListeners();
    // Metadata always connects (even with the radio off) so the home
    // button can show the live listener count; the audio stream only
    // starts when the user enables playback.
    _connectWs();
  }

  Future<void> setEnabled(bool value) async {
    _enabled = value;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kEnabled, value);
    } catch (_) {}
    if (value) {
      _connectWs();
      await play();
    } else {
      // Stream stops, but the metadata feed (and the home listener
      // count) stays alive for the rest of the session.
      await pausePlayback();
      notifyListeners();
    }
  }

  Player get _audio => _player ??= Player()..setVolume(_volume * 100);

  Future<void> play() async {
    try {
      await _audio.open(Media(streamUrl), play: true);
      _playing = true;
    } catch (e) {
      debugPrint('Kaori radio: play failed: $e');
      _playing = false;
    }
    notifyListeners();
  }

  Future<void> togglePlay() => _playing ? pausePlayback() : play();

  /// Pauses the stream without disabling the radio (metadata stays up).
  /// Also called automatically when an episode starts playing.
  Future<void> pausePlayback() async {
    if (!_playing) return;
    _playing = false;
    try {
      await _player?.pause();
    } catch (_) {}
    notifyListeners();
  }

  Future<void> setVolume(double value) async {
    _volume = value.clamp(0.0, 1.0);
    notifyListeners();
    try {
      await _audio.setVolume(_volume * 100);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_kVolume, _volume);
    } catch (_) {}
  }

  /// Opens a YouTube search for the currently playing song.
  /// Android: pinned to Morphe / ReVanced / Vanced when installed
  /// (native channel), else the official YouTube app, else the
  /// browser. Windows: the default browser.
  Future<void> openSongSearch() async {
    final now = _nowPlaying;
    if (now == null) return;
    final query = '${now.artistsLabel} ${now.title}'.trim();
    if (query.isEmpty) return;
    final uri = Uri.parse(
      'https://www.youtube.com/results?search_query='
      '${Uri.encodeQueryComponent(query)}',
    );
    if (!kIsWeb && Platform.isAndroid) {
      try {
        const channel = MethodChannel('com.kaori.yd/youtube');
        final ok = await channel.invokeMethod<bool>('openSearch', {
          'query': query,
        });
        debugPrint('Kaori radio: youtube search opened=$ok');
        if (ok == true) return;
      } catch (e) {
        debugPrint('Kaori radio: youtube channel failed: $e');
      }
    }
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  // -- Gateway socket ----------------------------------------------------

  void _connectWs() {
    if (_channel != null || _connecting) return;
    _connecting = true;
    try {
      final channel = WebSocketChannel.connect(Uri.parse(gatewayUrl));
      _channel = channel;
      channel.sink.add(
        jsonEncode({
          'op': 0,
          'd': {'auth': ''},
        }),
      );
      _wsSub = channel.stream.listen(
        _onWsMessage,
        onError: (_) => _onWsClosed(),
        onDone: _onWsClosed,
        cancelOnError: true,
      );
    } catch (e) {
      debugPrint('Kaori radio: gateway connect failed: $e');
      _channel = null;
      _scheduleReconnect();
    } finally {
      _connecting = false;
    }
  }

  void _disconnectWs() {
    _reconnect?.cancel();
    _heartbeat?.cancel();
    _heartbeat = null;
    unawaited(_wsSub?.cancel() ?? Future.value());
    _wsSub = null;
    try {
      _channel?.sink.close();
    } catch (_) {}
    _channel = null;
  }

  void _onWsClosed() {
    _heartbeat?.cancel();
    _heartbeat = null;
    _channel = null;
    _wsSub = null;
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    _reconnect?.cancel();
    _reconnect = Timer(const Duration(seconds: 5), _connectWs);
  }

  void _onWsMessage(dynamic raw) {
    try {
      final msg = jsonDecode(raw as String) as Map<String, dynamic>;
      final op = msg['op'];
      if (op == 0) {
        final d = msg['d'] as Map<String, dynamic>? ?? const {};
        final secs = (d['heartbeat'] as num?)?.toInt() ?? 35;
        _heartbeat?.cancel();
        _heartbeat = Timer.periodic(Duration(seconds: secs), (_) {
          try {
            _channel?.sink.add(jsonEncode({'op': 9}));
          } catch (_) {}
        });
      } else if (op == 1) {
        final d = msg['d'] as Map<String, dynamic>?;
        if (d != null) {
          _nowPlaying = RadioNowPlaying.fromGateway(d);
          notifyListeners();
        }
      }
    } catch (e) {
      debugPrint('Kaori radio: bad gateway message: $e');
    }
  }
}

/// One track as reported by the gateway (also used for last-played).
class RadioNowPlaying {
  final int songId;
  final String title;
  final String? titleRomaji;
  final List<RadioEntity> artists;
  final List<RadioEntity> albums;
  final List<RadioEntity> sources;
  final int durationSecs;
  final DateTime? startedAt;
  final int listeners;
  final String? requester;
  final String? eventName;
  final List<RadioNowPlaying> lastPlayed;

  const RadioNowPlaying({
    required this.songId,
    required this.title,
    this.titleRomaji,
    this.artists = const [],
    this.albums = const [],
    this.sources = const [],
    this.durationSecs = 0,
    this.startedAt,
    this.listeners = 0,
    this.requester,
    this.eventName,
    this.lastPlayed = const [],
  });

  String get artistsLabel =>
      artists.map((a) => a.name).where((s) => s.isNotEmpty).join(' · ');

  String? get albumName => albums.isEmpty ? null : albums.first.name;
  String? get albumImageUrl => albums.isEmpty ? null : albums.first.imageUrl;
  String? get artistImageUrl => artists.isEmpty ? null : artists.first.imageUrl;
  String? get sourceLabel => sources.isEmpty
      ? null
      : sources.map((s) => s.name).where((s) => s.isNotEmpty).join(' · ');

  /// Elapsed position estimated from the track start (0 when unknown).
  Duration get elapsed {
    final start = startedAt;
    if (start == null) return Duration.zero;
    final diff = DateTime.now().toUtc().difference(start);
    return diff.isNegative ? Duration.zero : diff;
  }

  factory RadioNowPlaying.fromGateway(Map<String, dynamic> d) {
    final song = _songOf(d);
    final started = DateTime.tryParse('${d['startTime'] ?? ''}');
    final req = d['requester'];
    String? requester;
    if (req is Map) {
      requester = (req['displayName'] ?? req['username'])?.toString();
    }
    final ev = d['event'];
    final lastRaw = d['lastPlayed'];
    return RadioNowPlaying(
      songId: song.id,
      title: song.title,
      titleRomaji: song.titleRomaji,
      artists: song.artists,
      albums: song.albums,
      sources: song.sources,
      durationSecs: song.durationSecs,
      startedAt: started,
      listeners: _intOf(d['listeners']),
      requester: requester,
      eventName: ev is Map ? ev['name']?.toString() : null,
      lastPlayed: lastRaw is List
          ? lastRaw
                .whereType<Map<String, dynamic>>()
                .map((m) => _fromSongMap(m))
                .toList()
          : const [],
    );
  }

  static _SongData _songOf(Map<String, dynamic> d) =>
      _parseSong(d['song'] as Map<String, dynamic>?);

  static RadioNowPlaying _fromSongMap(Map<String, dynamic> m) {
    final s = _parseSong(m);
    return RadioNowPlaying(
      songId: s.id,
      title: s.title,
      titleRomaji: s.titleRomaji,
      artists: s.artists,
      albums: s.albums,
      sources: s.sources,
      durationSecs: s.durationSecs,
    );
  }

  static _SongData _parseSong(Map<String, dynamic>? m) {
    if (m == null) return const _SongData(id: 0, title: '');
    List<RadioEntity> entities(dynamic v, String cdnDir) {
      if (v is! List) return const [];
      return v
          .whereType<Map<String, dynamic>>()
          .map((e) => RadioEntity.fromMap(e, cdnDir))
          .toList();
    }

    return _SongData(
      id: _intOf(m['id']),
      title: '${m['title'] ?? ''}',
      titleRomaji: (m['titleRomaji'] as String?)?.nullIfEmpty,
      artists: entities(m['artists'], 'artists'),
      albums: entities(m['albums'], 'covers'),
      sources: entities(m['sources'], 'sources'),
      durationSecs: _intOf(m['duration']),
    );
  }
}

class _SongData {
  final int id;
  final String title;
  final String? titleRomaji;
  final List<RadioEntity> artists;
  final List<RadioEntity> albums;
  final List<RadioEntity> sources;
  final int durationSecs;

  const _SongData({
    required this.id,
    required this.title,
    this.titleRomaji,
    this.artists = const [],
    this.albums = const [],
    this.sources = const [],
    this.durationSecs = 0,
  });
}

/// An artist, album or source (anime/game) entry from the gateway.
/// [image] is a bare filename on cdn.listen.moe (covers/artists/sources).
class RadioEntity {
  final int id;
  final String name;
  final String? nameRomaji;
  final String? imageUrl;

  const RadioEntity({
    required this.id,
    required this.name,
    this.nameRomaji,
    this.imageUrl,
  });

  factory RadioEntity.fromMap(Map<String, dynamic> m, String cdnDir) {
    final image = m['image']?.toString();
    return RadioEntity(
      id: _intOf(m['id']),
      name: '${m['name'] ?? m['title'] ?? ''}',
      nameRomaji: (m['nameRomaji'] as String?)?.nullIfEmpty,
      imageUrl: image == null || image.isEmpty
          ? null
          : image.startsWith('http')
          ? image
          : 'https://cdn.listen.moe/$cdnDir/$image',
    );
  }
}

int _intOf(dynamic v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

extension _NullIfEmpty on String? {
  String? get nullIfEmpty => (this == null || this!.isEmpty) ? null : this;
}
