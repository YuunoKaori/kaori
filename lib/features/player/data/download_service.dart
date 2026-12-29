import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'package:aniku/core/account/account_service.dart';
import 'package:aniku/core/account/profile_service.dart';
import 'package:aniku/core/networking/api_client.dart';
import 'package:aniku/features/settings/data/settings_repository.dart';

import 'offline_anime_cache.dart';
import 'package:aniku/shared/domain/entities/video_source.dart';

const _kDownloadUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

enum DownloadStatus { queued, downloading, paused, completed, failed }

/// One queued download (Ukiku-style queue, persisted per profile).
class DownloadItem {
  final String id;
  final String slug;
  final String title;
  final int episode;
  String serverName;
  String languageType;
  DownloadStatus status;
  double progress;
  int downloadedBytes;
  int totalBytes;
  String? filePath;
  String? error;
  String? coverUrl;

  /// EMA of transfer speed (bytes/sec) while downloading; UI-only.
  double speedBytesPerSec = 0;

  /// Profile that queued this item (own items: current profile;
  /// shared entries loaded from other profiles' queue files).
  String? ownerProfileId;
  final int createdAtMs;

  DownloadItem({
    required this.id,
    required this.slug,
    required this.title,
    required this.episode,
    required this.serverName,
    required this.languageType,
    this.status = DownloadStatus.queued,
    this.progress = 0,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.filePath,
    this.error,
    this.coverUrl,
    this.ownerProfileId,
    required this.createdAtMs,
  });

  bool get isHls => kind == 'hls';
  String kind = 'mp4';

  Map<String, dynamic> toJson() => {
    'id': id,
    'slug': slug,
    'title': title,
    'episode': episode,
    'serverName': serverName,
    'languageType': languageType,
    'kind': kind,
    'status': status.name,
    'progress': progress,
    'downloadedBytes': downloadedBytes,
    'totalBytes': totalBytes,
    'filePath': filePath,
    'error': error,
    'coverUrl': coverUrl,
    'ownerProfileId': ownerProfileId,
    'createdAtMs': createdAtMs,
  };

  factory DownloadItem.fromJson(Map<String, dynamic> j) {
    final item = DownloadItem(
      id: j['id'] as String,
      slug: j['slug'] as String? ?? '',
      title: j['title'] as String? ?? '',
      episode: (j['episode'] as num?)?.toInt() ?? 0,
      serverName: j['serverName'] as String? ?? '',
      languageType: j['languageType'] as String? ?? 'SUB',
      status: DownloadStatus.values.firstWhere(
        (s) => s.name == j['status'],
        orElse: () => DownloadStatus.queued,
      ),
      progress: (j['progress'] as num?)?.toDouble() ?? 0,
      downloadedBytes: (j['downloadedBytes'] as num?)?.toInt() ?? 0,
      totalBytes: (j['totalBytes'] as num?)?.toInt() ?? 0,
      filePath: j['filePath'] as String?,
      error: j['error'] as String?,
      coverUrl: j['coverUrl'] as String?,
      ownerProfileId: j['ownerProfileId'] as String?,
      createdAtMs: (j['createdAtMs'] as num?)?.toInt() ?? 0,
    );
    item.kind = j['kind'] as String? ?? 'mp4';
    return item;
  }
}

/// Sequential download queue (Ukiku-style):
/// - MP4/direct files: streamed download in Dart with real
///   pause/resume (HTTP Range from the kept `.part` file).
/// - HLS playlists: native Media3 Transformer muxes to MP4
///   (Kotlin side, like Ukiku's DownloadHlsWorker); pause =
///   cancel + restart on resume (Transformer has no pause).
/// The queue persists per profile and survives restarts; items
/// land in `Kaori/Cuenta(<id>)/descargas/<Anime>/…`.
class DownloadService extends ChangeNotifier {
  DownloadService._();
  static final DownloadService instance = DownloadService._();

  static const _methodChannel = MethodChannel('com.kaori.yd/downloads');
  static const _eventChannel = EventChannel('com.kaori.yd/downloads/events');

  final List<DownloadItem> _items = [];
  List<DownloadItem> get items => List.unmodifiable(_items);

  /// Completed downloads queued by OTHER profiles on this device:
  /// the files live in the shared Descargas folder, so every
  /// profile can watch them (read-only queue entries).
  final List<DownloadItem> _sharedCompleted = [];

  /// Own completed + other profiles' completed (deduped by path).
  List<DownloadItem> get allCompleted {
    final own = _items
        .where((i) => i.status == DownloadStatus.completed)
        .toList();
    final keys = own.map((i) => i.filePath ?? '${i.slug}:${i.episode}').toSet();
    return [
      ...own,
      ..._sharedCompleted.where(
        (i) => !keys.contains(i.filePath ?? '${i.slug}:${i.episode}'),
      ),
    ];
  }

  bool _loaded = false;
  Future<void>? _loadFuture;
  String? _loadedProfileId;

  bool _processing = false;
  String? _activeId;
  StreamSubscription<List<int>>? _mp4Sub;
  IOSink? _mp4Sink;
  Timer? _hlsPoll;
  StreamSubscription<dynamic>? _hlsEvents;

  String get _profileId {
    final svc = ProfileService.instance;
    if (!svc.loaded) return 'cuenta0';
    return svc.activeProfile?.id ?? 'cuenta0';
  }

  Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    final name = _profileId == 'cuenta0'
        ? 'kaori_downloads.json'
        : 'kaori_downloads_$_profileId.json';
    return File('${dir.path}/$name');
  }

  Future<void> load() => _loadFuture ??= _doLoad();

  Future<void> _doLoad() async {
    _loadedProfileId = _profileId;
    try {
      final file = await _file();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is List) {
          _items.clear();
          for (final e in decoded.whereType<Map>()) {
            final item = DownloadItem.fromJson(e.cast<String, dynamic>());
            // Mid-download states don't survive a restart as-is.
            if (item.status == DownloadStatus.downloading) {
              item.status = DownloadStatus.paused;
            }
            _items.add(item);
          }
        }
      }
    } catch (_) {}
    // Merge other profiles' completed downloads (shared folder).
    _sharedCompleted.clear();
    try {
      final dir = await getApplicationSupportDirectory();
      final ownPath = (await _file()).path;
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        if (!name.startsWith('kaori_downloads') ||
            !name.endsWith('.json') ||
            entity.path == ownPath) {
          continue;
        }
        final owner = name == 'kaori_downloads.json'
            ? 'cuenta0'
            : name.substring(
                'kaori_downloads_'.length,
                name.length - '.json'.length,
              );
        try {
          final decoded = jsonDecode(await entity.readAsString());
          if (decoded is! List) continue;
          for (final e in decoded.whereType<Map>()) {
            final item = DownloadItem.fromJson(e.cast<String, dynamic>());
            if (item.status == DownloadStatus.completed) {
              item.ownerProfileId = owner;
              _sharedCompleted.add(item);
            }
          }
        } catch (_) {}
      }
    } catch (_) {}
    _loaded = true;
    notifyListeners();
    unawaited(_backfillAnimeCache());
    unawaited(_pump());
  }

  /// One-time catch-up: animes downloaded before the offline cache
  /// existed get their full sheet cached now (when online).
  Future<void> _backfillAnimeCache() async {
    try {
      final cache = OfflineAnimeCache.instance;
      await cache.load();
      final slugs = allCompleted.map((i) => i.slug).toSet();
      for (final slug in slugs) {
        if (cache.contains(slug)) continue;
        try {
          final anime = await ApiClient.shared.getAnimeDetails(slug);
          if (anime != null) {
            await cache.put(anime);
            debugPrint('Kaori: offline backfill cached $slug');
          }
        } catch (e) {
          debugPrint('Kaori: offline backfill failed $slug -> $e');
        }
      }
    } catch (_) {}
  }

  Future<void> reloadForActiveProfile() async {
    _loaded = false;
    _loadFuture = null;
    _items.clear();
    _sharedCompleted.clear();
    await load();
  }

  Future<void> _save() async {
    try {
      final file = await _file();
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode(_items.map((e) => e.toJson()).toList()),
        flush: true,
      );
    } catch (_) {}
  }

  void _notify() => notifyListeners();

  /// Adds [episode] of [slug] to the queue (server/language from the
  /// account's preferences). Re-uses an existing active entry.
  Future<DownloadItem?> enqueue({
    required String slug,
    required String title,
    required int episode,
    String? coverUrl,
    String? languageType,
  }) async {
    await load();
    final existing = _items.where(
      (i) =>
          i.slug == slug &&
          i.episode == episode &&
          (i.status == DownloadStatus.queued ||
              i.status == DownloadStatus.downloading ||
              i.status == DownloadStatus.paused),
    );
    if (existing.isNotEmpty) return existing.first;
    final repo = SettingsRepository();
    final item = DownloadItem(
      id:
          '${DateTime.now().millisecondsSinceEpoch}'
          '_${slug}_$episode',
      slug: slug,
      title: title,
      episode: episode,
      serverName: await repo.getPreferredServer(),
      languageType: languageType ?? await repo.getPreferredLanguage(),
      coverUrl: coverUrl,
      ownerProfileId: _profileId,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    _items.add(item);
    await _save();
    _notify();
    unawaited(_pump());
    return item;
  }

  Future<void> _pump() async {
    if (_processing) return;
    _processing = true;
    try {
      while (true) {
        DownloadItem? next;
        for (final i in _items) {
          if (i.status == DownloadStatus.queued) {
            next = i;
            break;
          }
        }
        if (next == null) break;
        await _run(next);
      }
    } finally {
      _processing = false;
    }
  }

  String _sanitize(String s) =>
      s.replaceAll(RegExp(r'[\\/:*?"<>|]'), '-').trim();

  /// Visible downloads folder: `Kaori/Descargas/` holding one flat
  /// file per episode named `<Anime> - Episodio <n>.<ext>` — the
  /// anime is identifiable from the filename alone (offline mode
  /// scans this folder's queue metadata). Falls back to app-support
  /// when the visible storage isn't writable.
  Future<Directory> _destDir(DownloadItem item) async {
    final base = ProfileService.visibleKaoriBaseDir();
    if (base != null) {
      try {
        await AccountService.instance.requestAllFilesAccessIfNeeded();
        final dir = Directory('${base.path}${Platform.pathSeparator}Descargas');
        await dir.create(recursive: true);
        return dir;
      } catch (_) {}
    }
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}/descargas');
    await dir.create(recursive: true);
    return dir;
  }

  Future<void> _run(DownloadItem item) async {
    _activeId = item.id;
    item.status = DownloadStatus.downloading;
    item.error = null;
    _notify();
    await _save();
    try {
      final servers = await ApiClient.shared.getEpisodeSources(
        item.slug,
        item.episode,
      );
      String norm(String n) {
        final v = n.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
        return v == 'HLS' ? 'ZILLA' : v;
      }

      VideoSource? pick;
      VideoSource? firstWhere(bool Function(VideoSource) test) {
        for (final s in servers) {
          if (test(s)) return s;
        }
        return null;
      }

      pick =
          firstWhere(
            (s) =>
                norm(s.name) == norm(item.serverName) &&
                s.languageType == item.languageType,
          ) ??
          firstWhere((s) => norm(s.name) == norm(item.serverName)) ??
          firstWhere((s) => s.languageType == item.languageType) ??
          (servers.isEmpty ? null : servers.first);
      if (pick == null) {
        throw 'Este episodio no tiene servidores disponibles.';
      }
      item.serverName = pick.name;
      item.languageType = pick.languageType;

      final direct = await ApiClient.shared
          .extractVideoUrl(pick.playerUrl, pick.name)
          .timeout(const Duration(seconds: 30));
      if (direct == null || direct.isEmpty) {
        throw 'No se pudo obtener el enlace de ${pick.name}.';
      }
      final lower = direct.toLowerCase();
      item.kind =
          (lower.contains('.mp4') ||
              lower.contains('api.mega') ||
              lower.contains('mp4upload'))
          ? 'mp4'
          : 'hls';

      final refererUri = Uri.tryParse(
        pick.playerUrl,
      )?.replace(fragment: '', query: '');
      var referer = refererUri?.toString() ?? 'https://animeav1.com/';
      if (!referer.endsWith('/')) referer += '/';
      final headers = {'User-Agent': _kDownloadUserAgent, 'Referer': referer};

      final dir = await _destDir(item);
      final langTag = item.languageType == 'DUB'
          ? 'Español latino'
          : 'Japonés subtitulado';
      final outPath =
          '${dir.path}${Platform.pathSeparator}'
          '${_sanitize(item.title)} - Episodio ${item.episode} '
          '($langTag).mp4';
      item.filePath = outPath;

      if (item.kind == 'mp4') {
        await _runMp4(item, direct, headers, outPath);
      } else {
        await _runHls(item, direct, headers, outPath);
      }
      if (item.status == DownloadStatus.downloading) {
        item.status = DownloadStatus.completed;
        item.progress = 1;
        item.speedBytesPerSec = 0;
        // First completed episode of this anime: cache its full
        // sheet for the offline detail page.
        await _cacheAnimeOnce(item);
      }
    } catch (e) {
      if (item.status == DownloadStatus.downloading) {
        item.status = DownloadStatus.failed;
        item.error = e.toString();
      }
    } finally {
      _activeId = null;
      _mp4Sub = null;
      _mp4Sink = null;
      _hlsPoll?.cancel();
      _hlsPoll = null;
      _notify();
      await _save();
    }
  }

  /// Caches the anime's full sheet the first time one of its
  /// episodes finishes (offline detail page data).
  Future<void> _cacheAnimeOnce(DownloadItem item) async {
    try {
      final cache = OfflineAnimeCache.instance;
      await cache.load();
      if (cache.contains(item.slug)) {
        debugPrint('Kaori: offline cache already has ${item.slug}');
        return;
      }
      final anime = await ApiClient.shared.getAnimeDetails(item.slug);
      if (anime != null) {
        await cache.put(anime);
        debugPrint('Kaori: offline anime cached ${item.slug}');
      } else {
        debugPrint('Kaori: offline cache: no details for ${item.slug}');
      }
    } catch (e) {
      debugPrint('Kaori: offline cache failed for ${item.slug} -> $e');
    }
  }

  Future<void> _runMp4(
    DownloadItem item,
    String url,
    Map<String, String> headers,
    String outPath,
  ) async {
    final partFile = File('$outPath.part');
    var existing = 0;
    if (await partFile.exists()) existing = await partFile.length();
    final reqHeaders = {...headers};
    if (existing > 0) reqHeaders['Range'] = 'bytes=$existing-';

    final client = http.Client();
    try {
      final request = http.Request('GET', Uri.parse(url))
        ..headers.addAll(reqHeaders);
      final streamed = await client
          .send(request)
          .timeout(const Duration(seconds: 30));
      if (streamed.statusCode != 200 && streamed.statusCode != 206) {
        throw 'Servidor respondió ${streamed.statusCode}.';
      }
      final resumed = streamed.statusCode == 206 && existing > 0;
      final contentLen = streamed.contentLength ?? 0;
      final total =
          (resumed ? existing : 0) + (contentLen > 0 ? contentLen : 0);
      item.totalBytes = total;
      item.downloadedBytes = resumed ? existing : 0;
      item.progress = total > 0 ? item.downloadedBytes / total : 0;

      final sink = partFile.openWrite(
        mode: resumed ? FileMode.append : FileMode.write,
      );
      _mp4Sink = sink;
      final done = Completer<void>();
      var lastNotifyPct = -1;
      var lastSpeedBytes = item.downloadedBytes;
      var lastSpeedAt = DateTime.now();
      _mp4Sub = streamed.stream.listen(
        (chunk) {
          if (item.status != DownloadStatus.downloading || _mp4Sink == null) {
            return;
          }
          sink.add(chunk);
          item.downloadedBytes += chunk.length;
          // Speed (EMA) sampled a few times per second.
          final now = DateTime.now();
          final dtMs = now.difference(lastSpeedAt).inMilliseconds;
          if (dtMs >= 250) {
            final inst = (item.downloadedBytes - lastSpeedBytes) * 1000 / dtMs;
            item.speedBytesPerSec = item.speedBytesPerSec == 0
                ? inst
                : item.speedBytesPerSec * 0.7 + inst * 0.3;
            lastSpeedBytes = item.downloadedBytes;
            lastSpeedAt = now;
          }
          if (total > 0) {
            item.progress = item.downloadedBytes / total;
            final pct = (item.progress * 100).floor();
            if (pct != lastNotifyPct) {
              lastNotifyPct = pct;
              _notify();
            }
          }
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        onError: (Object e) {
          if (!done.isCompleted) done.completeError(e);
        },
        cancelOnError: true,
      );
      await done.future;
      await _mp4Sub?.cancel();
      _mp4Sub = null;
      await sink.flush();
      await sink.close();
      _mp4Sink = null;
      if (item.status != DownloadStatus.downloading) return;
      await partFile.rename(outPath);
      item.downloadedBytes = total;
      item.progress = 1;
      _notify();
      await _save();
    } finally {
      client.close();
    }
  }

  HttpServer? _hlsProxy;

  /// Localhost proxy that serves the HLS tree with the upstream
  /// headers (Referer/UA) the CDN demands — the native Transformer
  /// has no custom-source hook in Media3 1.8, so it downloads from
  /// 127.0.0.1 and this server forwards every playlist/segment.
  Future<String> _startHlsProxy(
    String upstreamUrl,
    Map<String, String> headers,
  ) async {
    final base = Uri.parse(upstreamUrl);
    final dirPath = base.path.contains('/')
        ? base.path.substring(0, base.path.lastIndexOf('/') + 1)
        : '/';
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _hlsProxy = server;
    final client = http.Client();
    server.listen((request) async {
      try {
        final rel = request.uri.path.startsWith('/')
            ? request.uri.path.substring(1)
            : request.uri.path;
        final target = Uri(
          scheme: base.scheme,
          host: base.host,
          port: base.hasPort ? base.port : null,
          path: '$dirPath$rel',
          queryParameters: request.uri.queryParameters.isEmpty
              ? null
              : request.uri.queryParameters,
        );
        final upstream = await client.get(target, headers: headers);
        request.response.statusCode = upstream.statusCode;
        final ct = upstream.headers['content-type'];
        if (ct != null)
          request.response.headers.contentType = ContentType.parse(ct);
        request.response.add(upstream.bodyBytes);
        await request.response.close();
      } catch (_) {
        try {
          request.response.statusCode = 502;
          await request.response.close();
        } catch (_) {}
      }
    });
    return 'http://127.0.0.1:${server.port}/master.txt';
  }

  Future<void> _runHls(
    DownloadItem item,
    String url,
    Map<String, String> headers,
    String outPath,
  ) async {
    final done = Completer<void>();
    _hlsEvents?.cancel();
    _hlsEvents = const EventChannel('com.kaori.yd/downloads/events')
        .receiveBroadcastStream()
        .listen((event) {
          if (event is Map && event['id'] == item.id) {
            final state = event['state'] as String? ?? '';
            if (state == 'completed') {
              if (!done.isCompleted) done.complete();
            } else if (state == 'error') {
              if (!done.isCompleted) {
                done.completeError(
                  event['error']?.toString() ?? 'Error al descargar (HLS).',
                );
              }
            }
          }
        }, onError: (_) {});
    final localUrl = await _startHlsProxy(url, headers);
    await _methodChannel.invokeMethod<bool>('startHlsDownload', {
      'id': item.id,
      'url': localUrl,
      'outputPath': outPath,
      'headers': headers,
      'userAgent': _kDownloadUserAgent,
    });
    var lastHlsBytes = 0;
    var lastHlsAt = DateTime.now();
    _hlsPoll = Timer.periodic(const Duration(milliseconds: 800), (_) async {
      try {
        final pct = await _methodChannel.invokeMethod<double>(
          'getHlsProgress',
          {'id': item.id},
        );
        if (pct != null &&
            pct >= 0 &&
            item.status == DownloadStatus.downloading) {
          final newPct = (pct / 100).clamp(0, 1).toDouble();
          // Speed from the output file growth between polls.
          try {
            final len = await File(outPath).length();
            final now = DateTime.now();
            final dtMs = now.difference(lastHlsAt).inMilliseconds;
            if (dtMs >= 250 && len > lastHlsBytes) {
              final inst = (len - lastHlsBytes) * 1000 / dtMs;
              item.speedBytesPerSec = item.speedBytesPerSec == 0
                  ? inst
                  : item.speedBytesPerSec * 0.7 + inst * 0.3;
              item.downloadedBytes = len;
            }
            lastHlsBytes = len;
            lastHlsAt = now;
          } catch (_) {}
          if ((newPct * 100).floor() != (item.progress * 100).floor()) {
            item.progress = newPct;
            _notify();
          }
        }
      } catch (_) {}
    });
    try {
      await done.future;
    } finally {
      _hlsPoll?.cancel();
      _hlsPoll = null;
      await _hlsEvents?.cancel();
      _hlsEvents = null;
      try {
        await _hlsProxy?.close(force: true);
      } catch (_) {}
      _hlsProxy = null;
    }
  }

  /// Pauses [item]: MP4 keeps its `.part` for Range resume; HLS is
  /// cancelled (Transformer restarts on resume).
  Future<void> pause(String id) async {
    final item = _byId(id);
    if (item == null) return;
    if (item.status == DownloadStatus.downloading && _activeId == id) {
      item.status = DownloadStatus.paused;
      if (item.isHls) {
        try {
          await _methodChannel.invokeMethod<void>('cancelHlsDownload', {
            'id': id,
          });
        } catch (_) {}
        try {
          await _hlsProxy?.close(force: true);
        } catch (_) {}
        _hlsProxy = null;
      } else {
        try {
          await _mp4Sub?.cancel();
        } catch (_) {}
        _mp4Sub = null;
        try {
          await _mp4Sink?.close();
        } catch (_) {}
        _mp4Sink = null;
      }
      _notify();
      await _save();
    }
  }

  Future<void> resume(String id) async {
    final item = _byId(id);
    if (item == null || item.status != DownloadStatus.paused) return;
    item.status = DownloadStatus.queued;
    if (item.isHls) item.progress = 0;
    _notify();
    await _save();
    unawaited(_pump());
  }

  /// Cancels and removes [item] from the queue (deletes partials;
  /// completed files stay on disk unless [deleteFile] is true).
  String get currentProfileIdForDisplay => _profileId;

  Future<void> remove(String id, {bool deleteFile = false}) async {
    final item = _byId(id);
    if (item == null) {
      // Shared entry from another profile: drop it from the shared
      // list (and delete the file only when explicitly asked).
      final shared = _sharedCompleted.where((i) => i.id == id).toList();
      if (shared.isEmpty) return;
      final s = shared.first;
      _sharedCompleted.remove(s);
      if (deleteFile && s.filePath != null) {
        try {
          await File(s.filePath!).delete();
        } catch (_) {}
      }
      _notify();
      return;
    }
    if (_activeId == id) {
      if (item.isHls) {
        try {
          await _methodChannel.invokeMethod<void>('cancelHlsDownload', {
            'id': id,
          });
        } catch (_) {}
        try {
          await _hlsProxy?.close(force: true);
        } catch (_) {}
        _hlsProxy = null;
      }
      try {
        await _mp4Sink?.close();
      } catch (_) {}
      _mp4Sink = null;
    }
    _items.remove(item);
    if (deleteFile && item.filePath != null) {
      try {
        await File(item.filePath!).delete();
      } catch (_) {}
      try {
        await File('${item.filePath}.part').delete();
      } catch (_) {}
    } else if (item.filePath != null) {
      try {
        final part = File('${item.filePath}.part');
        if (await part.exists()) await part.delete();
      } catch (_) {}
    }
    _notify();
    await _save();
  }

  Future<void> clearFinished() async {
    _items.removeWhere(
      (i) =>
          i.status == DownloadStatus.completed ||
          i.status == DownloadStatus.failed,
    );
    _notify();
    await _save();
  }

  DownloadItem? _byId(String id) {
    for (final i in _items) {
      if (i.id == id) return i;
    }
    return null;
  }

  int get activeCount => _items
      .where(
        (i) =>
            i.status == DownloadStatus.queued ||
            i.status == DownloadStatus.downloading,
      )
      .length;
  int get completedCount =>
      _items.where((i) => i.status == DownloadStatus.completed).length;
}
