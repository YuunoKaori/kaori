import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:aniku/features/settings/data/settings_repository.dart';
import 'package:aniku/shared/widgets/kaori_icon.dart';
import 'package:aniku/shared/widgets/sao_labels.dart';
import 'package:aniku/shared/widgets/sao_panel.dart';

/// Paint the strip's WebView box translucent red (build 2083
/// diagnostic). Off since build 2084 (strip sizes to the iframe).
const bool _kDebugStripBox = false;

/// True while the hero carousel's CURRENT slide is an ad: the strip
/// (and grid tiles) pause their WebViews then, so at most ONE ad
/// WebView is ever animating — the single-active-surface rule that
/// keeps ad cost near zero while browsing.
final ValueNotifier<bool> kaoriCarouselAdActive = ValueNotifier(false);

/// Ads are OFF everywhere now (user decision, 2026-12-30): every ad
/// surface collapses on all platforms and grids don't reserve ad
/// slots. The widgets stay in the tree dormant so they can be
/// re-enabled with a single change here.
const bool kaoriAdsEnabled = SettingsRepository.adsFeatureEnabled;

bool get _adsAllowedHere => kaoriAdsEnabled;

const String _kWindowsUA =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

/// Remote ad pages hosted on the project's own site (approved domain).
/// Windows WebView2 loads initialData as about:blank (no referrer),
/// which Adsterra refuses; loading the real pages fixes the fill.
const String _kAd300Url = 'https://yuunokaori.github.io/kaori/ad300x250.html';
const String _kAd320Url = 'https://yuunokaori.github.io/kaori/ad320x50.html';
const String _kAd728Url = 'https://yuunokaori.github.io/kaori/ad728x90.html';
const Map<String, String> _kAdReferer = {
  'Referer': 'https://yuunokaori.github.io/kaori/',
};

/// 300x250 banner + Social Bar page stretched to fill any frame
/// exactly: the WebView renders at 300x250 and Dart's Transform
/// scales it to the frame size (wide viewport so CSS px == dp).
class _CarouselAdView extends StatefulWidget {
  final double frameWidth;
  final double frameHeight;

  /// Hero slides use Dart Transform (verified filling in 2057);
  /// tiles use the frame-sized WebView + JS fit (verified in 2055).
  final bool transformMode;

  /// When true the WebView stays MOUNTED (no reload on return) but
  /// paused: JS timers/media/compositing stop, so an offscreen ad
  /// costs ~nothing instead of running its animations forever.
  final bool paused;

  const _CarouselAdView({
    required this.frameWidth,
    required this.frameHeight,
    this.transformMode = false,
    this.paused = false,
  });

  @override
  State<_CarouselAdView> createState() => _CarouselAdViewState();
}

class _CarouselAdViewState extends State<_CarouselAdView> {
  InAppWebViewController? _controller;

  bool get _effectivelyPaused =>
      widget.paused || (!widget.transformMode && kaoriCarouselAdActive.value);

  void _applyPaused() {
    final c = _controller;
    if (c == null) return;
    if (_effectivelyPaused) {
      c.pause();
      c.pauseTimers();
    } else {
      c.resumeTimers();
      c.resume();
    }
  }

  @override
  void initState() {
    super.initState();
    kaoriCarouselAdActive.addListener(_applyPaused);
  }

  @override
  void dispose() {
    kaoriCarouselAdActive.removeListener(_applyPaused);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _CarouselAdView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.paused != widget.paused) _applyPaused();
  }

  String _htmlForMode() {
    const base = '''
<!doctype html>
<html>
<head>
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>
  html, body {
    height:100%; margin:0; padding:0; background:#000000; overflow:hidden;
    display:flex; align-items:center; justify-content:center;
  }
  #kaori-banner { width:300px; height:250px; flex:none; transform-origin:center center; }
</style>
</head>
<body>
<div id="kaori-banner">
<script>
  atOptions = {
    'key' : '72c834477258db9aa92eb1977b5c2df8',
    'format' : 'iframe',
    'height' : 250,
    'width' : 300,
    'params' : {}
  };
</script>
<script data-cfasync="false" src="https://bauval.org/22/72c834477258db9aa92eb1977b5c2df8"></script>
</div>
<script data-cfasync="false" src="https://bauval.org/14/b768e70a2063ad00a8f15993fda65a8e"></script>
''';
    const fit = '''
<script>
(function () {
  function fit() {
    var el = document.getElementById('kaori-banner');
    if (!el || !el.offsetWidth || !el.offsetHeight) return;
    var sx = window.innerWidth / el.offsetWidth;
    var sy = window.innerHeight / el.offsetHeight;
    el.style.transform = 'scale(' + sx + ',' + sy + ')';
  }
  setInterval(fit, 2000);
  window.addEventListener('load', fit);
  window.addEventListener('resize', fit);
  fit();
})();
</script>
''';
    return widget.transformMode
        ? base + '\n</body>\n</html>\n'
        : base + fit + '\n</body>\n</html>\n';
  }

  Future<void> _open(String? url) async {
    if (url == null || url.isEmpty) return;
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) return;
    if (uri.scheme != 'http' && uri.scheme != 'https') return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final webView = InAppWebView(
      onReceivedError: (controller, request, error) {
        debugPrint(
          'Kaori: carousel ad error ${request.url} -> ${error.description}',
        );
      },
      onLoadHttpError: (controller, url, statusCode, description) {
        debugPrint('Kaori: carousel ad http $statusCode $url');
      },
      onWebViewCreated: (controller) {
        _controller = controller;
        if (_effectivelyPaused) {
          // Defer one frame so the platform view exists first.
          WidgetsBinding.instance.addPostFrameCallback((_) => _applyPaused());
        }
      },
      initialUrlRequest: defaultTargetPlatform == TargetPlatform.windows
          ? URLRequest(url: WebUri(_kAd300Url), headers: _kAdReferer)
          : null,
      initialData: defaultTargetPlatform == TargetPlatform.windows
          ? null
          : InAppWebViewInitialData(
              data: _htmlForMode(),
              mimeType: 'text/html',
              encoding: 'utf-8',
              baseUrl: WebUri('https://yuunokaori.github.io/'),
            ),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        userAgent: defaultTargetPlatform == TargetPlatform.windows
            ? _kWindowsUA
            : null,
        // Opaque surface: transparent AndroidViews force software
        // compositing every frame. Ads don't scroll themselves.
        transparentBackground: false,
        disableHorizontalScroll: true,
        disableVerticalScroll: true,
        mediaPlaybackRequiresUserGesture: false,
        allowsInlineMediaPlayback: true,
        useShouldOverrideUrlLoading: true,
        cacheEnabled: false,
        useWideViewPort: true,
        loadWithOverviewMode: false,
      ),
      shouldOverrideUrlLoading: (controller, navigationAction) async {
        await _open(navigationAction.request.url?.toString());
        return NavigationActionPolicy.CANCEL;
      },
      onCreateWindow: (controller, createWindowAction) async {
        await _open(createWindowAction.request.url?.toString());
        return true;
      },
    );
    if (widget.transformMode) {
      return ClipRect(
        child: Center(
          child: Transform(
            transform: Matrix4.identity()
              ..scale(
                (widget.frameWidth / 300) * 1.55,
                widget.frameHeight / 250,
              ),
            alignment: Alignment.center,
            child: SizedBox(width: 300, height: 250, child: webView),
          ),
        ),
      );
    }
    return SizedBox(
      width: widget.frameWidth,
      height: widget.frameHeight,
      child: webView,
    );
  }
}

/// Adsterra leaderboard strip (320×50 phones / 728×90 desktop) in
/// two presentations, both gated by Ajustes → Anuncios → Banner:
/// - strip mode: plain full-width strip anchored above the tab
///   bar (Ukiku-style), visible without scrolling;
/// - tile mode (default): the strip embedded in a cover-style
///   chamfered card inside the Home/Catalog grids, reading as one
///   more cover instead of a band breaking the layout.
/// Both collapse when the script reports no fill (height 0).
class AdsterraBannerTile extends StatefulWidget {
  final bool strip;

  /// Pauses the underlying WebView (mounted, no reload, ~zero cost)
  /// while its placement is offscreen: tab switch, covered route…
  final bool paused;

  const AdsterraBannerTile({
    super.key,
    this.strip = false,
    this.paused = false,
  });

  @override
  State<AdsterraBannerTile> createState() => _AdsterraBannerTileState();
}

class _AdsterraBannerTileState extends State<AdsterraBannerTile> {
  static const _mobileKey = 'ab6d15fa11da0ffce71a9f13a4ea62f1';
  static const _desktopKey = '49f1332a6017bf5b6c97caf90a6a962f';

  bool? _enabled;
  double? _stripHeight;
  InAppWebViewController? _stripController;

  void _applyStripPaused() {
    final c = _stripController;
    if (c == null) return;
    // Single-active-surface rule: while a carousel ad slide is the
    // current hero page, the strip (and grid tiles) stay paused.
    final effectivelyPaused =
        widget.paused || (widget.strip && kaoriCarouselAdActive.value);
    if (effectivelyPaused) {
      c.pause();
      c.pauseTimers();
    } else {
      c.resumeTimers();
      c.resume();
    }
  }

  @override
  void didUpdateWidget(covariant AdsterraBannerTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.paused != widget.paused) _applyStripPaused();
  }

  void _onAdBannerChanged() {
    if (!mounted) return;
    setState(() => _enabled = SettingsRepository.adBannerNotifier.value);
  }

  @override
  void initState() {
    super.initState();
    // Live: flipping Ajustes → Anuncios collapses/shows this tile
    // immediately (the notifier is seeded by the first getAdBanner()).
    SettingsRepository.adBannerNotifier.addListener(_onAdBannerChanged);
    kaoriCarouselAdActive.addListener(_applyStripPaused);
    SettingsRepository().getAdBanner().then((v) {
      if (mounted) setState(() => _enabled = v);
    });
  }

  @override
  @override
  void dispose() {
    SettingsRepository.adBannerNotifier.removeListener(_onAdBannerChanged);
    kaoriCarouselAdActive.removeListener(_applyStripPaused);
    super.dispose();
  }

  String _htmlFor(int width, int height, String key, double scale) =>
      '''
<!doctype html>
<html>
<head>
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>
  html, body { margin:0; padding:0; background:#000000; overflow:hidden; }
  #kaori-ad {
    width:${width}px; height:auto; margin:0 auto;
    transform:scale($scale); transform-origin:top center;
  }
</style>
</head>
<body>
<div id="kaori-ad">
<script>
  atOptions = {
    'key' : '$key',
    'format' : 'iframe',
    'height' : $height,
    'width' : $width,
    'params' : {}
  };
</script>
<script data-cfasync="false" src="https://bauval.org/22/$key"></script>
</div>
<script>
(function () {
  var last = 0;
  function report() {
    var el = document.querySelector('#kaori-ad iframe') || document.getElementById('kaori-ad');
    if (!el) return;
    var h = Math.round(el.getBoundingClientRect().height);
    if (Math.abs(h - last) > 1) {
      last = h;
      if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
        window.flutter_inappwebview.callHandler('kaoriAdHeight', h);
      }
    }
  }
  setInterval(report, 2500);
  window.addEventListener('load', report);
})();
</script>
</body>
</html>
''';

  Future<void> _openExternal(String? url) async {
    if (url == null || url.isEmpty) return;
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) return;
    if (uri.scheme != 'http' && uri.scheme != 'https') return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  Widget _stripWebView(double w) {
    final desktop = w >= 600;
    final codeW = desktop ? 728 : 320;
    final codeH = desktop ? 90 : 50;
    // Fill the full frame width even if that means upscaling the
    // 320×50 creative on wider phones (no side gaps).
    final scale = (w / codeW).clamp(0.15, 2.0);
    // Exact frame height (no reporter drift): the box is precisely
    // the scaled creative, so no blank band sits under the ad.
    // (A 0 report right at load is ignored: shrinking here would
    // destroy the WebView and it could never recover.)
    final fullH = codeH * scale;
    // Exact fit, measured pixel-by-pixel on the Moto screenshot
    // (build 2083 guides): strip box 176px, creative ends at ~126px
    // (72%), lime guide touches the cyan bar line. The bauval iframe
    // element IS the full 50px box, but the creative inside it only
    // fills ~75% of its height — the rest is a transparent band that
    // read as a gap above the tab bar. Calibrate the box to the
    // creative (mobile slot only; desktop keeps the full box).
    final stripH = desktop ? fullH : fullH * 0.75;
    if (_kDebugStripBox) {
      debugPrint(
        'Kaori: strip box w=$w code=${codeW}x$codeH scale=$scale '
        'boxH=$stripH reported=$_stripHeight',
      );
    }
    return SizedBox(
      width: w,
      height: stripH,
      child: Stack(
        children: [
          if (_kDebugStripBox)
            const Positioned.fill(child: ColoredBox(color: Color(0x66FF0000))),
          Positioned.fill(
            child: InAppWebView(
              key: ValueKey(desktop ? 'ad728' : 'ad320'),
              initialUrlRequest: defaultTargetPlatform == TargetPlatform.windows
                  ? URLRequest(
                      url: WebUri(desktop ? _kAd728Url : _kAd320Url),
                      headers: _kAdReferer,
                    )
                  : null,
              initialData: defaultTargetPlatform == TargetPlatform.windows
                  ? null
                  : InAppWebViewInitialData(
                      data: _htmlFor(
                        codeW,
                        codeH,
                        desktop ? _desktopKey : _mobileKey,
                        scale,
                      ),
                      mimeType: 'text/html',
                      encoding: 'utf-8',
                      baseUrl: WebUri('https://yuunokaori.github.io/'),
                    ),
              initialSettings: InAppWebViewSettings(
                javaScriptEnabled: true,
                userAgent: defaultTargetPlatform == TargetPlatform.windows
                    ? _kWindowsUA
                    : null,
                transparentBackground: false,
                disableHorizontalScroll: true,
                disableVerticalScroll: true,
                mediaPlaybackRequiresUserGesture: false,
                allowsInlineMediaPlayback: true,
                useShouldOverrideUrlLoading: true,
                cacheEnabled: false,
                useWideViewPort: true,
                loadWithOverviewMode: false,
              ),
              onReceivedError: (controller, request, error) {
                debugPrint(
                  'Kaori: ad error ${request.url} -> ${error.description}',
                );
              },
              onWebViewCreated: (controller) {
                _stripController = controller;
                if (widget.paused) {
                  WidgetsBinding.instance.addPostFrameCallback(
                    (_) => _applyStripPaused(),
                  );
                }
                controller.addJavaScriptHandler(
                  handlerName: 'kaoriAdHeight',
                  callback: (args) {
                    if (args.isEmpty || args.first is! num || !mounted) return;
                    final h = (args.first as num).toDouble().clamp(0.0, 200.0);
                    debugPrint('Kaori: ad strip height $h');
                    if (h > 0 &&
                        (_stripHeight == null ||
                            (h - _stripHeight!).abs() > 1)) {
                      setState(() => _stripHeight = h);
                    }
                  },
                );
              },
              shouldOverrideUrlLoading: (controller, navigationAction) async {
                await _openExternal(navigationAction.request.url?.toString());
                return NavigationActionPolicy.CANCEL;
              },
              onCreateWindow: (controller, createWindowAction) async {
                await _openExternal(createWindowAction.request.url?.toString());
                return true;
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Carousel ad (300x250 + Social Bar) stretched to fill the
  /// whole tile frame (see _CarouselAdView).
  Widget _nativeWebView(double w, double h) {
    return _CarouselAdView(
      frameWidth: w,
      frameHeight: h,
      paused: widget.paused,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_adsAllowedHere) return const SizedBox.shrink();
    if (_enabled != true) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth.isFinite ? constraints.maxWidth : 320.0;
        if (widget.strip) {
          return _stripWebView(w);
        }
        return ClipPath(
          clipper: const ChamferClipper(tr: 16, bl: 11),
          child: Container(
            color: dark
                ? const Color(0xFF0D1428)
                : scheme.surfaceContainerHighest,
            child: Stack(
              children: [
                // Watermark behind the strip so the tile reads as
                // cover art while the ad loads / if fill is late.
                Positioned.fill(
                  child: Center(
                    child: KaoriIcon(
                      KaoriIconKind.sparkle,
                      size: 56,
                      color: scheme.primary.withValues(alpha: 0.16),
                    ),
                  ),
                ),
                Positioned.fill(
                  child: _nativeWebView(
                    w,
                    constraints.maxHeight.isFinite
                        ? constraints.maxHeight
                        : 250,
                  ),
                ),
                // Type-tag style label, flush with the bottom-left
                // corner like the covers' own tags.
                Positioned(
                  left: 0,
                  bottom: 0,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    color: SaoColors.cyan,
                    child: const Text(
                      'PUBLICIDAD',
                      style: TextStyle(
                        fontFamily: 'Rajdhani',
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.2,
                        color: Color(0xFF06222B),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Extra hero-carousel slide: Adsterra Social Bar (bauval.org/14)
/// plus the 300x250 banner, both created together by the developer.
/// The Social Bar script draws its floating widgets inside this
/// slide's WebView, so they appear over the carousel slide itself.
class AdsterraSocialSlide extends StatelessWidget {
  /// Pauses the slide's WebView while another slide is current.
  final bool paused;

  const AdsterraSocialSlide({super.key, this.paused = false});

  @override
  Widget build(BuildContext context) {
    if (!_adsAllowedHere) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        return ClipPath(
          clipper: const ChamferClipper(tr: 18, bl: 12),
          child: Container(
            color: SaoColors.navyPanel,
            child: Stack(
              fit: StackFit.expand,
              children: [
                _CarouselAdView(
                  frameWidth: constraints.maxWidth,
                  frameHeight: constraints.maxHeight,
                  transformMode: true,
                  paused: paused,
                ),
                // Same scrims as the anime hero slides so the text block
                // reads like theirs (visual only: ignores touches so
                // the ad underneath stays tappable).
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: [
                        Color(0xE6070B1A),
                        Color(0x99070B1A),
                        Colors.transparent,
                      ],
                      stops: [0, 0.55, 1],
                    ),
                  ),
                ),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Color(0xB3070B1A)],
                      stops: [0.55, 1],
                    ),
                  ),
                ),
                // Invented title/synopsis/genres mirroring the anime
                // slides' content block.
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 34,
                  child: IgnorePointer(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 560),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'Espacio patrocinado',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 24,
                              fontWeight: FontWeight.w800,
                              height: 1.15,
                              shadows: [
                                Shadow(color: Colors.black, blurRadius: 8),
                              ],
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Este anuncio mantiene a Kaori gratis. '
                            'Déjalo activado en Ajustes → Anuncios para '
                            'apoyar el desarrollo de la app.',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.88),
                              fontSize: 12.5,
                              height: 1.35,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 5,
                            runSpacing: 5,
                            children: [
                              for (final g in const [
                                'Promociones',
                                'Novedades',
                                'Apoya a Kaori',
                              ])
                                ClipPath(
                                  clipper: const ChamferClipper(tr: 5, bl: 4),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    color: SaoColors.cyan,
                                    child: Text(
                                      g,
                                      style: const TextStyle(
                                        color: Color(0xFF00222B),
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                // Bottom hairline (hero-tag cyan).
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 3,
                  child: Container(color: SaoColors.cyan),
                ),
                // Hero-tag style label, top-right like "DESTACADO".
                Positioned(
                  top: 0,
                  right: 0,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    color: SaoColors.cyan,
                    child: const Text(
                      'PUBLICIDAD',
                      style: TextStyle(
                        fontFamily: 'Rajdhani',
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.4,
                        color: Color(0xFF06222B),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
