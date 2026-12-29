import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/api.dart';
import 'package:pointycastle/block/aes.dart';
import 'package:pointycastle/block/modes/cbc.dart';
import 'package:pointycastle/padded_block_cipher/padded_block_cipher_impl.dart';
import 'package:pointycastle/paddings/pkcs7.dart';

import '../client/animeav1_client.dart';

/// Extracts the direct HLS playlist URL from UPNShare embeds.
///
/// UPNShare embeds look like `https://animeav1.uns.bio/#c1pnjv` where the
/// fragment is the videoId. The current flow (reverse-engineered from
/// the TurboEmbed/Turbovio player bundle) is pure HTTP:
///
/// 1. `GET {host}/api/public/resolve?file1={id}&host={host}` (with an
///    `X-Forwarded-Host` header) → `{"url": "https://turboembed.com/<slug>"}`
/// 2. The slug is AES-128-CBC-encrypted with the player's static
///    key/IV derivation (`Xt.encrypt(slug, hostname)`, hex output).
/// 3. `GET https://turboembed.com/api/stream/tracking?c={hex}&transport=body`
///    answers 204 with the stream payload AES-encrypted in the
///    `x-tracking` response header.
/// 4. Decrypting it (`Xt.decrypt`) yields JSON whose `stream` object
///    carries the playlist URLs (`hls`, `tiktok`, `tiktok_alt`,
///    `direct` — served as `master.txt` but with an HLS content type).
///
/// The legacy uns.bio `/api/v1/video` AES API is kept only as a
/// last-resort fallback for older embeds.
class UpnShareExtractor {
  final AnimeAV1Client _client;

  /// AES-128-CBC key/IV of the legacy uns.bio player bundle.
  static const String _aesKey = 'kiemtienmua911ca';
  static const String _aesIv = '1234567890oiuytr';

  /// Codepoints of the TurboEmbed player's `Xt.keyChars`
  /// (mathematical alphanumeric glyphs spelling the key phrase).
  static const List<int> _keyCodePoints = [
    0x1D54A,
    0x1D53C,
    0x1D56E,
    0x1D681,
    0x1D53C,
    0x1D683,
    0x1D4DA,
    0x1D4D4,
    0x1D4E8,
    0x1D7D9,
    0x1D7DA,
    0x1D7DB,
  ];

  /// Codepoints of `Xt.saltChars` (emoji prefix of the derived IV).
  static const List<int> _saltCodePoints = [
    0x1F510,
    0x1F5DD,
    0x1F511,
    0x1F6AA,
    0x1F6E1,
    0x26A1,
  ];

  UpnShareExtractor(this._client);

  /// Extracts the playlist URL (HLS `master.txt`) from a UPNShare embed.
  Future<String?> extract(String embedUrl) async {
    final turboUrl = await _extractViaTurboEmbed(embedUrl);
    if (turboUrl != null) return turboUrl;
    return _extractLegacy(embedUrl);
  }

  /// Current TurboEmbed flow described in the class doc.
  Future<String?> _extractViaTurboEmbed(String embedUrl) async {
    try {
      final videoId = _extractVideoId(embedUrl);
      if (videoId == null) return null;

      final host = _extractHost(embedUrl);
      final hostName = Uri.parse(host).host;
      final resolveUrl =
          '$host/api/public/resolve'
          '?file1=${Uri.encodeQueryComponent(videoId)}'
          '&host=${Uri.encodeQueryComponent(hostName)}';
      final resolved = await _client.fetchUrlWithHeaders(
        resolveUrl,
        referer: '$host/',
        extraHeaders: {'X-Forwarded-Host': hostName},
      );
      if (resolved.statusCode != 200) return null;

      final turboUrl = _findTurboUrl(jsonDecode(resolved.body));
      if (turboUrl == null) return null;
      final turboUri = Uri.tryParse(turboUrl);
      if (turboUri == null || turboUri.host.isEmpty) return null;
      final slug = turboUri.pathSegments.where((s) => s.isNotEmpty).lastOrNull;
      if (slug == null || slug.isEmpty) return null;
      final hostname = turboUri.host;
      final pv = turboUri.queryParameters['pv'];

      final c = _turboEncrypt(slug, hostname);
      final trackingUrl =
          'https://$hostname/api/stream/tracking?c=$c'
          '${pv != null && pv.isNotEmpty ? '&pv=${Uri.encodeQueryComponent(pv)}' : ''}'
          '&transport=body';
      final trackingRes = await _client.fetchUrlWithHeaders(
        trackingUrl,
        referer: 'https://$hostname/$slug',
      );
      var tracking = trackingRes.headers['x-tracking'];
      if (tracking == null || tracking.isEmpty) {
        // Fallback: some transports put it in the JSON body instead.
        try {
          final decoded = jsonDecode(trackingRes.body);
          if (decoded is Map) {
            final data = decoded['data'];
            if (data is Map) tracking = data['tracking']?.toString();
          }
        } catch (_) {}
      }
      if (tracking == null || tracking.isEmpty) return null;

      final plain = _turboDecrypt(tracking, hostname);
      final payload = jsonDecode(plain);
      if (payload is! Map) return null;
      final stream = payload['stream'];
      if (stream is! Map) return null;

      // Prefer the plain CDN HLS (stable path); the tokenised
      // turboembed.com routes work too but rotate per request.
      for (final key in ['hls', 'tiktok', 'tiktok_alt', 'direct', 'hls_alt']) {
        final value = stream[key]?.toString();
        if (value != null && value.isNotEmpty) return value;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Pulls the TurboEmbed URL out of the resolve response (top-level
  /// `url`, or nested under `data`).
  String? _findTurboUrl(dynamic decoded) {
    if (decoded is! Map) return null;
    final direct = decoded['url']?.toString();
    if (direct != null && direct.isNotEmpty) return direct;
    final data = decoded['data'];
    if (data is Map) {
      final nested = data['url']?.toString();
      if (nested != null && nested.isNotEmpty) return nested;
    }
    return null;
  }

  /// Legacy uns.bio AES API fallback for old embeds.
  Future<String?> _extractLegacy(String embedUrl) async {
    try {
      final videoId = _extractVideoId(embedUrl);
      if (videoId == null) return null;

      final host = _extractHost(embedUrl);
      final apiUrl =
          '$host/api/v1/video?id=$videoId'
          '&w=1920&h=1080&r=${Uri.encodeComponent(_referrerHost(host))}';

      final hexBody = await _client.fetchUrl(apiUrl, referer: '$host/');
      final json = _decryptResponse(hexBody);
      if (json == null) return null;

      return _pickBestSource(json, host);
    } catch (_) {
      return null;
    }
  }

  /// `Xt.generateKey()`: hex of the key codepoints + day count,
  /// truncated/padded to 32 hex chars (16 bytes).
  String _generateKeyHex() {
    var hex = _keyCodePoints.map((c) => c.toRadixString(16)).join();
    final days = DateTime.now().millisecondsSinceEpoch ~/ 86400000;
    hex += days.toRadixString(16);
    return _fitHex32(hex);
  }

  /// `Xt.generateIV(host)`: hex of the salt codepoints + the UTF-8 hex
  /// of [host], truncated/padded to 32 hex chars (16 bytes).
  String _generateIvHex(String host) {
    var hex = _saltCodePoints.map((c) => c.toRadixString(16)).join();
    if (host.isNotEmpty) {
      hex += utf8
          .encode(host)
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
    }
    return _fitHex32(hex);
  }

  String _fitHex32(String hex) {
    if (hex.length > 32) return hex.substring(0, 32);
    return hex.padRight(32, '0');
  }

  PaddedBlockCipherImpl _turboCipher(bool encrypt, String host) {
    final cipher = PaddedBlockCipherImpl(
      PKCS7Padding(),
      CBCBlockCipher(AESEngine()),
    );
    cipher.init(
      encrypt,
      PaddedBlockCipherParameters<CipherParameters, CipherParameters>(
        ParametersWithIV<KeyParameter>(
          KeyParameter(Uint8List.fromList(_hexToBytes(_generateKeyHex()))),
          Uint8List.fromList(_hexToBytes(_generateIvHex(host))),
        ),
        null,
      ),
    );
    return cipher;
  }

  /// `Xt.encrypt(slug, host)` → lowercase hex ciphertext.
  String _turboEncrypt(String plain, String host) {
    final out = _turboCipher(true, host).process(utf8.encode(plain));
    return out.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  /// `Xt.decrypt(hex, host)` → UTF-8 plaintext.
  String _turboDecrypt(String hex, String host) {
    final out = _turboCipher(
      false,
      host,
    ).process(Uint8List.fromList(_hexToBytes(hex.trim())));
    return utf8.decode(out);
  }

  /// Picks the most reliable stream URL from the resolved video payload.
  ///
  /// Preference: Cloudflare native (served from the same host as the
  /// embed — reachable where the player already works) → direct source
  /// (random CDN IP, may be slow from some networks) → TikTok HLS →
  /// Cloudflare (needs token, last resort).
  String? _pickBestSource(Map<String, dynamic> json, String host) {
    String? resolve(String? value) {
      if (value == null || value.isEmpty) return null;
      if (value.startsWith('//')) return 'https:$value';
      if (value.startsWith('/')) return '$host$value';
      return value;
    }

    final pk = json['pk'] as Map<String, dynamic>?;
    final k = pk?['k'] as String?;
    final kx = pk?['kx']?.toString();

    final cfNative = resolve(json['cfNative'] as String?);
    if (cfNative != null) return cfNative;

    final source = resolve(json['source'] as String?);
    if (source != null) return source;

    final tiktok = resolve(json['hlsVideoTiktok'] as String?);
    if (tiktok != null) return tiktok;

    final cf = resolve(json['cf'] as String?);
    if (cf != null) return _applyToken(cf, k, kx);

    return null;
  }

  /// Appends the k/kx playback token to /v4/ stream URLs, as the
  /// player does before requesting them.
  String? _applyToken(String url, String? k, String? kx) {
    if (k == null || kx == null) return url;
    if (!url.contains('/v4/')) return url;
    final separator = url.contains('?') ? '&' : '?';
    return '$url${separator}k=$k&kx=$kx';
  }

  /// Extracts the videoId from the embed URL fragment (`#c1pnjv`).
  String? _extractVideoId(String embedUrl) {
    final hash = Uri.tryParse(embedUrl)?.fragment;
    if (hash == null || hash.isEmpty) return null;
    return hash.split('&').first;
  }

  /// Returns `https://animeav1.uns.bio` from the embed URL.
  String _extractHost(String embedUrl) {
    final uri = Uri.tryParse(embedUrl);
    if (uri != null && uri.host.isNotEmpty) {
      return '${uri.scheme}://${uri.host}';
    }
    return 'https://animeav1.uns.bio';
  }

  String _referrerHost(String host) {
    final uri = Uri.tryParse(host);
    return uri?.host ?? 'animeav1.com';
  }

  /// Decrypts a hex-encoded AES-128-CBC response body into JSON.
  Map<String, dynamic>? _decryptResponse(String hexBody) {
    final body = hexBody.trim();
    if (body.isEmpty) return null;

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
              KeyParameter(utf8.encode(_aesKey)),
              utf8.encode(_aesIv),
            ),
            null,
          ),
        );

        final decrypted = padded.process(cipherBytes);
        plain = utf8.decode(decrypted, allowMalformed: true);
      } catch (_) {
        return null;
      }
    }

    try {
      final decoded = jsonDecode(plain);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v));
      }
      return null;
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
}
