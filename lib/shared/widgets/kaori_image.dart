import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import 'kaori_icon.dart';

/// Cached cover/thumbnail image used across the whole app.
///
/// Replaces the scattered `Image.network` calls (which re-download on every
/// rebuild, decode at full resolution and jank scrolling) with:
/// - disk + memory caching via [CachedNetworkImage],
/// - decoding capped to the widget size × device pixel ratio
///   ([memCacheWidth]), so a 120px-wide card never decodes a 1200px poster,
/// - a short fade-in and an angular SAO placeholder.
class KaoriImage extends StatelessWidget {
  final String? url;
  final BoxFit fit;

  /// Optional explicit width used to cap the decode size. When null the
  /// size is measured from the layout constraints.
  final double? width;
  final double? height;

  /// Placeholder icon kind (covers use [KaoriIconKind.image]).
  final KaoriIconKind placeholderIcon;

  /// Image shown when [url] fails to load (e.g. a backdrop the CDN
  /// answers 403 for — anime without an uploaded banner). Falls back
  /// to the placeholder only if this one fails too.
  final String? fallbackUrl;

  /// Fade-in after load. Zero (hero carousel) makes precached images
  /// paint on the first frame instead of flashing the placeholder.
  final Duration fadeInDuration;

  const KaoriImage({
    super.key,
    required this.url,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.placeholderIcon = KaoriIconKind.image,
    this.fallbackUrl,
    this.fadeInDuration = const Duration(milliseconds: 140),
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = Container(
      color: scheme.surfaceContainerHighest,
      alignment: Alignment.center,
      child: KaoriIcon(
        placeholderIcon,
        size: 28,
        color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
      ),
    );
    if (url == null || url!.isEmpty) return fallback;

    return LayoutBuilder(
      builder: (context, constraints) {
        final boxWidth =
            width ??
            (constraints.maxWidth.isFinite ? constraints.maxWidth : null);
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final memWidth = boxWidth == null
            ? null
            : (boxWidth * dpr).round().clamp(48, 1600);
        return CachedNetworkImage(
          imageUrl: url!,
          fit: fit,
          width: width,
          height: height,
          memCacheWidth: memWidth,
          fadeInDuration: fadeInDuration,
          fadeOutDuration: const Duration(milliseconds: 80),
          placeholder: (_, _) => fallback,
          errorWidget: (_, _, _) {
            final fb = fallbackUrl;
            if (fb != null && fb.isNotEmpty && fb != url) {
              return KaoriImage(
                url: fb,
                fit: fit,
                width: width,
                height: height,
                placeholderIcon: placeholderIcon,
              );
            }
            return fallback;
          },
        );
      },
    );
  }
}

/// Context-free preload into the painting image cache (used at app
/// start so the home carousel images are already there when it first
/// shows). Errors are swallowed (a 403 backdrop simply never caches;
/// its screenshot fallback is preloaded separately).
void preloadKaoriImage(String url, {int memCacheWidth = 1200}) {
  if (url.isEmpty) return;
  try {
    final provider = CachedNetworkImageProvider(url, maxWidth: memCacheWidth);
    final stream = provider.resolve(const ImageConfiguration());
    stream.addListener(ImageStreamListener((_, _) {}, onError: (_, _) {}));
  } catch (_) {}
}

/// Precaches [url] at a capped decode size (used after a detail load so the
/// header/backdrop paint instantly when the page is pushed).
Future<void> precacheKaoriImage(
  BuildContext context,
  String? url, {
  int memCacheWidth = 800,
}) async {
  if (url == null || url.isEmpty) return;
  try {
    await precacheImage(
      CachedNetworkImageProvider(url, maxWidth: memCacheWidth),
      context,
    );
  } catch (_) {
    // Best-effort warm-up only.
  }
}
