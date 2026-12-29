// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:api_animeav1_scrapper/api_animeav1_scrapper.dart';
import 'package:pointycastle/api.dart';
import 'package:pointycastle/block/aes.dart';
import 'package:pointycastle/block/modes/cbc.dart';
import 'package:pointycastle/padded_block_cipher/padded_block_cipher_impl.dart';
import 'package:pointycastle/paddings/pkcs7.dart';

/// Diagnostic: dumps the FULL decrypted UPNShare JSON and times fetching
/// the master playlist through every candidate URL the API exposes.
/// Run with: dart run tool/diag_upnshare.dart
Future<void> main() async {
  final api = AnimeAV1Api();

  const slug = 'hell-mode-yarikomizuki-no-gamer-wa-hai-settei-no-isekai-de-musou-suru-2nd-season';
  const episode = 6;

  final result = await api.getEpisodeServers(slug, episode);
  final upn = result.servers.firstWhere(
    (s) => s.name.toUpperCase() == 'UPNSHARE',
    orElse: () => result.servers.first,
  );
  print('UPN embed: ${upn.playerUrl}');

  final url = await api.extractUpnShareUrl(upn.playerUrl);
  print('Extractor result: $url\n');

  final raw = await _fetch(upn.playerUrl, null);
  print('--- RAW /api/v1/video body (first 400 chars) ---');
  print(raw == null ? '(null)' : raw.substring(0, raw.length.clamp(0, 400)));
  print('');

  // Re-decrypt by hand to see every field.
  final videoId = Uri.tryParse(upn.playerUrl)?.fragment.split('&').first;
  if (videoId == null) {
    print('no videoId');
    return;
  }
  final host = Uri.parse(upn.playerUrl).host;
  final apiUrl = 'https://$host/api/v1/video?id=$videoId&w=1920&h=1080&r=$host';
  final hex = await _fetch(apiUrl, 'https://$host/');
  final json = _decrypt(hex!);
  if (json == null) {
    print('decrypt failed');
    return;
  }
  print('--- FULL JSON ---');
  _printJson(json);
  print('');

  // Time each candidate URL.
  const referer = 'https://animeav1.uns.bio/';
  final candidates = <String, String?>{
    'cfNative': json['cfNative']?.toString(),
    'source': json['source']?.toString(),
    'hlsVideoTiktok': json['hlsVideoTiktok']?.toString(),
    'cf': json['cf']?.toString(),
    'pk.k': (json['pk'] as Map?)?.values.firstOrNull?.toString(),
  };
  for (final e in candidates.entries) {
    if (e.value == null || e.value!.isEmpty) {
      print('${e.key}: (absent)');
      continue;
    }
    await _timeFetch('${e.key} (${_short(e.value!)})', _abs(e.value!, host), referer);
  }

  // Segment-level latency: fetch the media playlist of each master and time
  // the first few segments through each path.
  for (final e in candidates.entries) {
    final v = e.value;
    if (v == null || v.isEmpty) continue;
    var mediaUrl = _abs(v, host);
    var master = await _fetch(mediaUrl, referer);
    if (master == null) continue;
    // Masters with variants carry #EXT-X-STREAM-INF; resolve the first
    // variant. Direct-media playlists are already the media playlist.
    final streamInf = master.contains('#EXT-X-STREAM-INF');
    if (streamInf) {
      final m = RegExp(r'(https?://\S+)').firstMatch(master);
      if (m == null) continue;
      mediaUrl = m.group(1)!;
      master = await _fetch(mediaUrl, referer);
      if (master == null) continue;
    }
    final segs = RegExp(r'(https?://\S+)')
        .allMatches(master)
        .map((m) => m.group(1)!)
        .toSet()
        .take(3)
        .toList();
    print('\n=== segment timing: ${e.key} (${segs.length} segs) ===');
    for (final s in segs) {
      await _timeFetch('seg ${s.split('/').last}', s, referer, download: true);
    }
  }

  // zilla direct m3u8 timing
  final zilla = result.servers.firstWhere(
    (s) => s.name.toUpperCase() == 'HLS',
    orElse: () => result.servers.first,
  );
  final zillaUrl = await api.extractHlsUrl(zilla.playerUrl);
  if (zillaUrl != null) {
    await _timeFetch('zilla m3u8', zillaUrl, 'https://player.zilla-networks.com/');
    await _timeFetch('zilla m3u8 (same-origin)', zillaUrl,
        'https://player.zilla-networks.com/',
        extra: {'Sec-Fetch-Site': 'same-origin'});
  }

  api.dispose();
  print('\nDone.');
}

Future<String?> _fetch(String url, String? referer,
    {Map<String, String> extra = const {}}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final up = await client.getUrl(Uri.parse(url));
    up.headers.set('User-Agent',
        'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/116.0.0.0 Mobile Safari/537.36');
    if (referer != null) up.headers.set('Referer', referer);
    for (final e in extra.entries) {
      up.headers.set(e.key, e.value);
    }
    final resp = await up.close();
    final body = await resp.transform(utf8.decoder).join();
    if (resp.statusCode != 200) return null;
    return body;
  } catch (e) {
    print('  fetch error: $e');
    return null;
  } finally {
    client.close(force: true);
  }
}

Future<void> _timeFetch(String label, String url, String referer,
    {Map<String, String> extra = const {}, bool download = false}) async {
  final sw = Stopwatch()..start();
  try {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    final up = await client.getUrl(Uri.parse(url));
    up.headers.set('User-Agent',
        'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/116.0.0.0 Mobile Safari/537.36');
    up.headers.set('Referer', referer);
    for (final e in extra.entries) {
      up.headers.set(e.key, e.value);
    }
    final resp = await up.close();
    final ttl = sw.elapsedMilliseconds;
    var total = 0;
    if (download) {
      await resp.forEach((c) => total += c.length);
    } else {
      total = await resp.fold<int>(0, (a, c) => a + c.length);
    }
    print('$label: HTTP ${resp.statusCode} $total bytes '
        'first-byte=${ttl}ms total=${sw.elapsedMilliseconds}ms '
        'type=${resp.headers.contentType?.mimeType}');
    client.close(force: true);
  } catch (e) {
    print('$label: ERROR after ${sw.elapsedMilliseconds}ms: $e');
  }
}

String _short(String s) =>
    s.length > 110 ? '${s.substring(0, 60)}...${s.substring(s.length - 45)}' : s;

String _abs(String v, String host) {
  if (v.startsWith('//')) return 'https:$v';
  if (v.startsWith('/')) return 'https://$host$v';
  return v;
}

void _printJson(Object? o, [String indent = '']) {
  if (o is Map) {
    for (final k in o.keys) {
      final v = o[k];
      if (v is Map || v is List) {
        print('$indent$k: ${v is List ? '[list ${v.length}]' : '{...}'}');
        if (v is Map) _printJson(v, '$indent  ');
      } else {
        final s = v?.toString() ?? 'null';
        print('$indent$k: ${_short(s)}');
      }
    }
  } else if (o is List) {
    for (var i = 0; i < o.length; i++) {
      _printJson(o[i], '$indent[$i] ');
    }
  }
}

Map<String, dynamic>? _decrypt(String hexBody) {
  const aesKey = 'kiemtienmua911ca';
  const aesIv = '1234567890oiuytr';
  final body = hexBody.trim();
  var plain = body;
  if (RegExp(r'^[0-9a-fA-F]+$').hasMatch(body)) {
    try {
      final cipherBytes = Uint8List.fromList(_hexToBytes(body));
      final padded = PaddedBlockCipherImpl(
        PKCS7Padding(),
        CBCBlockCipher(AESEngine()),
      );
      padded.init(
        false,
        PaddedBlockCipherParameters<CipherParameters, CipherParameters>(
          ParametersWithIV<KeyParameter>(
            KeyParameter(utf8.encode(aesKey)),
            utf8.encode(aesIv),
          ),
          null,
        ),
      );
      plain = utf8.decode(padded.process(cipherBytes), allowMalformed: true);
    } catch (_) {
      return null;
    }
  }
  try {
    final d = jsonDecode(plain);
    return d is Map ? d.map((k, v) => MapEntry(k.toString(), v)) : null;
  } catch (_) {
    return null;
  }
}

List<int> _hexToBytes(String hex) {
  final bytes = <int>[];
  for (var i = 0; i < hex.length; i += 2) {
    bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
  }
  return bytes;
}
