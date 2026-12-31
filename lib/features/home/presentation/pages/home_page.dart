import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:aniku/app/route_observer.dart';
import 'package:aniku/core/networking/api_client.dart';
import 'package:aniku/core/account/account_service.dart';
import 'package:aniku/features/settings/data/settings_repository.dart';
import 'package:aniku/features/history/data/history_repository.dart';
import 'package:aniku/features/player/data/download_service.dart';
import 'package:aniku/features/player/data/offline_anime_cache.dart';
import 'package:aniku/shared/widgets/anime_card.dart';
import 'package:aniku/features/player/presentation/pages/offline_player_page.dart';
import 'package:aniku/features/player/presentation/pages/player_page.dart';
import 'package:aniku/features/player/presentation/pages/ver_juntos_page.dart';
import 'package:aniku/features/radio/data/radio_service.dart';
import 'package:aniku/shared/widgets/adsterra_banner_tile.dart';
import 'package:aniku/shared/widgets/focusable_card.dart';
import 'package:aniku/shared/widgets/kaori_icon.dart';
import 'package:aniku/shared/widgets/kaori_image.dart';
import 'package:aniku/shared/widgets/sao_labels.dart';
import 'package:aniku/shared/widgets/sao_panel.dart';
import 'package:api_animeav1_scrapper/api_animeav1_scrapper.dart';

/// An anime in the home featured carousel.
class _BannerItem {
  final String slug;
  final String title;
  final String? type;
  final String? status;
  final String? synopsis;
  final String? coverUrl;
  final String? backdropUrl;

  /// Shown when [backdropUrl] fails (403: anime without an uploaded
  /// banner) — the screenshot of its latest episode.
  final String? fallbackUrl;
  final List<String> genres;

  const _BannerItem({
    required this.slug,
    required this.title,
    this.type,
    this.status,
    this.synopsis,
    this.coverUrl,
    this.backdropUrl,
    this.fallbackUrl,
    this.genres = const [],
  });
}

/// View modes for the "Últimos Episodios" section.
enum _LatestView { grid, compact, list }

class HomePage extends StatefulWidget {
  /// Bumped by the shell on every visit to this tab so in-feed and
  /// carousel ads move to new random positions.
  final ValueNotifier<int>? visitSignal;

  /// True only while the Inicio tab is selected (pauses the hero
  /// carousel's auto-advance while hidden in the IndexedStack).
  final ValueNotifier<bool>? visibleSignal;

  const HomePage({super.key, this.visitSignal, this.visibleSignal});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with RouteAware {
  final ApiClient _apiClient = ApiClient.shared;

  HomePageDto? _data;
  List<_BannerItem> _banners = [];

  /// In-feed ad position, re-rolled on every data load/visit so the
  /// ad does not always sit in the same place (5..12).
  int _adIndex = 8;

  /// Carousel ad insertion slots (before banner index), random per
  /// load/visit.
  int _adSlotA = 5;
  int _adSlotB = 10;
  bool _adsEnabled = false;

  void _rollAds() {
    _adIndex = 5 + math.Random().nextInt(8);
    final count = _banners.length;
    if (count >= 4) {
      final slots = List<int>.generate(count, (i) => i + 1)..shuffle();
      _adSlotA = slots[0];
      _adSlotB = slots[1];
    }
  }

  List<_BannerItem> _carouselItems() {
    // Carousel ad slides: WINDOWS ONLY (build 2101). On Android they
    // cost the most jank (animating WebViews inside the PageView);
    // on desktop the cost is negligible and the slot earns there.
    if (!Platform.isWindows || !_adsEnabled) return _banners;
    const ad = _BannerItem(slug: '__ad__', title: '');
    final items = <_BannerItem>[];
    for (var i = 0; i < _banners.length; i++) {
      if (i == _adSlotA || i == _adSlotB) items.add(ad);
      items.add(_banners[i]);
    }
    if (_adSlotA >= _banners.length || _adSlotB >= _banners.length) {
      items.add(ad);
    }
    return items;
  }

  bool _loading = true;
  String? _error;

  /// Last load failed (no network): Inicio switches to offline mode
  /// showing the downloaded episodes instead of a bare error.
  bool _offline = false;

  /// List badges (â™¥â˜…âœ“) for the anime in the carousel.
  Map<String, Set<UserListType>> _listBadges = {};
  StreamSubscription<AppUser?>? _authSub;

  _LatestView _latestView = _LatestView.compact;

  /// Inicio visibility: tab selected (visibleSignal) AND no route
  /// pushed on top (RouteAware). Pauses the carousel while hidden.
  bool _tabVisible = true;
  bool _routeVisible = true;
  bool get _homeVisible => _tabVisible && _routeVisible;

  void _onTabVisibility() {
    final v = widget.visibleSignal?.value ?? true;
    if (v == _tabVisible || !mounted) return;
    setState(() => _tabVisible = v);
  }

  @override
  void initState() {
    super.initState();
    widget.visibleSignal?.addListener(_onTabVisibility);
    unawaited(HistoryRepository.instance.ensureLoaded());
    unawaited(DownloadService.instance.load());
    _authSub = AccountService.instance.onAuthStateChanged.listen((_) {
      if (mounted) _loadListBadges();
    });
    // The Social Bar ad slide joins the hero rotation only while
    // Ajustes → Anuncios → Banner is enabled. The notifier makes the
    // switch apply LIVE (no restart) and lets the feed drop the ad
    // slot entirely instead of leaving an empty hole.
    SettingsRepository.adBannerNotifier.addListener(_onAdBannerChanged);
    SettingsRepository().getAdBanner().then((v) {
      if (mounted) setState(() => _adsEnabled = v);
    });
    _rollAds();
    widget.visitSignal?.addListener(_onVisit);
    _loadData();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) {
      appRouteObserver.subscribe(this, route);
    }
  }

  void _onVisit() {
    if (mounted) setState(_rollAds);
  }

  void _onAdBannerChanged() {
    if (!mounted) return;
    final v = SettingsRepository.adBannerNotifier.value;
    if (v != _adsEnabled) setState(() => _adsEnabled = v);
  }

  @override
  void didPushNext() {
    if (_routeVisible) setState(() => _routeVisible = false);
  }

  @override
  void dispose() {
    appRouteObserver.unsubscribe(this);
    widget.visitSignal?.removeListener(_onVisit);
    widget.visibleSignal?.removeListener(_onTabVisibility);
    SettingsRepository.adBannerNotifier.removeListener(_onAdBannerChanged);
    _authSub?.cancel();
    super.dispose();
  }

  /// Badges refresh when the user comes back from an anime detail page.
  @override
  void didPopNext() {
    if (!mounted) return;
    // Move the in-feed and carousel ads for the new visit.
    setState(() {
      _routeVisible = true;
      _rollAds();
    });
    _loadListBadges();
  }

  Future<void> _loadData() async {
    setState(() {
      _loading = true;
      _error = null;
      _offline = false;
    });
    try {
      final home = await _apiClient.getHomePage();
      // The homepage payload already carries the featured carousel
      // (backdrop, type, status, synopsis, genres). The old code ignored
      // it and fired a catalog request + up to 12 detail scrapes just to
      // build the carousel — the main reason the home (and the first
      // navigation into an anime) felt slow.
      var banners = home.featured
          .map(
            (f) => _BannerItem(
              slug: f.slug,
              title: f.title,
              type: f.type,
              status: f.status,
              synopsis: f.synopsis,
              backdropUrl: f.backdropUrl,
              genres: f.genres,
            ),
          )
          .toList();
      // Fill with the BEST-RATED airing titles so the carousel shows
      // more than the 2 featured the homepage payload carries
      // (deduplicated).
      try {
        final seen = banners.map((b) => b.slug).toSet();
        final extras = await _loadPopularBanners(exclude: seen, limit: 12);
        banners = [...banners, ...extras];
      } catch (_) {
        // Keep just the payload featured ones.
      }
      // Carousel only shows animes with a REAL banner image: the
      // constructed backdrops/$id.jpg URL answers 403 when an anime
      // has none, and substituting episode screenshots made the hero
      // feel patched together. No banner → not in the carousel.
      final withBackdrop = banners
          .where((b) => b.backdropUrl != null && b.backdropUrl!.isNotEmpty)
          .toList();
      final exists = await Future.wait(
        withBackdrop.map((b) => _apiClient.urlExists(b.backdropUrl!)),
      );
      banners = [
        for (var i = 0; i < withBackdrop.length; i++)
          if (exists[i]) withBackdrop[i],
      ].take(10).toList();
      if (mounted) {
        setState(() {
          _data = home;
          _banners = banners;
          _rollAds();
          _loading = false;
        });
        _loadListBadges();
        // Preload every hero image (banner, its screenshot fallback
        // and cover) at the hero's decode width: slides must never
        // pop in when the carousel reaches them, nor reload when it
        // comes back around.
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final heroWidth = (MediaQuery.sizeOf(context).width - 12) * dpr;
        final memWidth = heroWidth.round().clamp(48, 1600);
        for (final b in banners) {
          for (final u in [b.backdropUrl, b.fallbackUrl, b.coverUrl]) {
            if (u != null && u.isNotEmpty) {
              unawaited(
                precacheKaoriImage(context, u, memCacheWidth: memWidth),
              );
            }
          }
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _offline = true;
          _loading = false;
        });
      }
    }
  }

  /// Best-rated airing titles from the catalog (details via the shared
  /// cache), used to fill the carousel beyond the payload's featured.
  Future<List<_BannerItem>> _loadPopularBanners({
    Set<String> exclude = const {},
    int limit = 8,
  }) async {
    try {
      final popular = await _apiClient.getCatalog(
        statuses: ['emision'],
        order: 'score',
      );
      final top = popular.animes
          .where((a) => !exclude.contains(a.slug))
          .take(limit)
          .toList();
      return await Future.wait(
        top.map((anime) async {
          var cover = anime.coverUrl;
          String? backdrop;
          // The CDN answers 403 for backdrops/$id.jpg when an anime has
          // no uploaded banner (the URL is always constructed, so its
          // mere presence proves nothing). The screenshot of the LAST
          // episode always exists — that's the carousel fallback.
          String? fallback;
          var synopsis = anime.synopsis;
          var title = anime.title;
          try {
            final details = await _apiClient.getAnimeDetails(anime.slug);
            if (details != null) {
              if (details.coverUrl.isNotEmpty) cover = details.coverUrl;
              if (details.backdropUrl.isNotEmpty) {
                backdrop = details.backdropUrl;
              }
              if (details.episodesCount > 0) {
                fallback =
                    'https://cdn.animeav1.com/screenshots/'
                    '${details.id}/${details.episodesCount}.jpg';
              }
              synopsis = details.synopsis ?? synopsis;
              title = details.title;
            }
          } catch (_) {
            // Fall back to the catalog data (backdrop stays null).
          }
          return _BannerItem(
            slug: anime.slug,
            title: title,
            type: anime.type,
            status: anime.status ?? 'En emisión',
            synopsis: synopsis,
            coverUrl: cover,
            backdropUrl: backdrop,
            fallbackUrl: fallback,
          );
        }),
      );
    } catch (_) {
      return [];
    }
  }

  /// Badges for the carousel slugs.
  Future<void> _loadListBadges() async {
    final badges = await AccountService.instance.listsForSlugs(
      _banners.map((b) => b.slug).toList(),
    );
    if (mounted) setState(() => _listBadges = badges);
  }

  /// Long-press on the Radio JP button: ask before searching the
  /// currently playing song on YouTube (Morphe/ReVanced/official app
  /// on Android, browser on Windows).
  Future<void> _confirmYoutubeSearch() async {
    final now = RadioService.instance.nowPlaying;
    if (!mounted) return;
    if (now == null || now.title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Aún no hay una canción sonando en la radio.'),
        ),
      );
      return;
    }
    final songLabel = now.artistsLabel.isEmpty
        ? now.title
        : '${now.title} — ${now.artistsLabel}';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Buscar en YouTube'),
        content: Text('¿Deseas buscar esta canción en YouTube?\n\n$songLabel'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Buscar'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await RadioService.instance.openSongSearch();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(body: _buildBody());
  }

  Widget _buildErrorBody() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const KaoriIcon(KaoriIconKind.error, size: 48),
          const SizedBox(height: 16),
          Text(_error!, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _loadData,
            icon: const KaoriIcon(KaoriIconKind.refresh, size: 18),
            label: const Text('Reintentar'),
          ),
        ],
      ),
    );
  }

  /// Offline mode: downloaded animes as catalog-style portrait cards
  /// (cover + title + downloaded-episode count). Tapping a card
  /// opens its cached detail sheet (downloaded episodes only);
  /// ▶ plays the first downloaded episode in the normal player.
  Widget _buildOfflineBody() {
    return ListenableBuilder(
      listenable: DownloadService.instance,
      builder: (context, _) {
        final completed = DownloadService.instance.allCompleted.toList()
          ..sort((a, b) {
            final byTitle = a.title.compareTo(b.title);
            return byTitle != 0 ? byTitle : a.episode.compareTo(b.episode);
          });
        final groups = <String, List<DownloadItem>>{};
        for (final item in completed) {
          groups.putIfAbsent(item.slug, () => []).add(item);
        }
        final slugs = groups.keys.toList()
          ..sort(
            (a, b) => groups[a]!.first.title.compareTo(groups[b]!.first.title),
          );
        final cache = OfflineAnimeCache.instance;

        Future<void> playItem(DownloadItem item) async {
          if (item.filePath == null ||
              !await downloadedFileExists(item.filePath)) {
            if (!mounted) return;
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(
                const SnackBar(
                  content: Text(
                    'El archivo ya no está en la carpeta de descargas.',
                  ),
                ),
              );
            return;
          }
          if (!mounted) return;
          unawaited(
            Navigator.push<void>(
              context,
              MaterialPageRoute<void>(
                builder: (_) => PlayerPage(
                  slug: item.slug,
                  episodeNumber: item.episode,
                  filePath: item.filePath,
                  offlineTitle: item.title,
                  offlineCoverUrl: item.coverUrl,
                  offlineLanguage: item.languageType,
                ),
              ),
            ),
          );
        }

        return CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
                child: Row(
                  children: [
                    const Icon(Icons.wifi_off, color: Colors.white70, size: 20),
                    const SizedBox(width: 8),
                    const Text(
                      'Modo sin conexión',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: _loadData,
                      icon: const KaoriIcon(KaoriIconKind.refresh, size: 16),
                      label: const Text('Reintentar'),
                    ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  completed.isEmpty
                      ? 'No tienes episodios descargados todavía. '
                            'Descarga algunos con conexión y míralos '
                            'aquí sin internet.'
                      : 'Tus animes descargados, listos para ver:',
                  style: TextStyle(
                    fontSize: 13.5,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            if (slugs.isNotEmpty)
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    childAspectRatio: 0.70,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 12,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final slug = slugs[index];
                      final items = groups[slug]!;
                      final first = items.first;
                      final data = cache[slug];
                      final cover =
                          data?.coverUrl ??
                          (first.coverUrl?.isNotEmpty == true
                              ? first.coverUrl!
                              : '');
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          AnimeCard(
                            imageUrl: cover,
                            title: data?.title ?? first.title,
                            type: data?.typeLabel,
                            status: data?.statusLabel,
                            synopsis: data?.synopsis,
                            onTap: () =>
                                Navigator.pushNamed(context, '/anime/$slug'),
                          ),
                        ],
                      );
                    },
                    childCount: slugs.length,
                    addAutomaticKeepAlives: false,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null) {
      return _offline ? _buildOfflineBody() : _buildErrorBody();
    }

    final data = _data;
    if (data == null) {
      return const Center(child: Text('Sin datos'));
    }

    return RefreshIndicator(
      onRefresh: _loadData,
      child: CustomScrollView(
        slivers: [
          if (_banners.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Padding(
                // Keep the hero below the Android status bar: the image
                // must not slide under the clock/notifications. The
                // "DESTACADO" tag lives INSIDE each hero panel instead
                // of this old external section title.
                padding: EdgeInsets.fromLTRB(
                  0,
                  MediaQuery.viewPaddingOf(context).top + 10,
                  0,
                  0,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1600),
                    child: _HeroCarousel(
                      visible: _homeVisible,
                      // Social Bar ad slides at random positions in
                      // the rotation while ads are enabled.
                      items: _carouselItems(),
                      listBadges: _listBadges,
                      onOpen: (slug) {
                        if (slug == '__ad__') return;
                        _apiClient.prefetchDetail(slug);
                        _navigateToDetail(slug);
                      },
                      onFocusSlug: (slug) {
                        if (slug != '__ad__') _apiClient.prefetchDetail(slug);
                      },
                    ),
                  ),
                ),
              ),
            ),
          ],
          // Radio JP toggle + public rooms entry point (outside the
          // player). The radio button always reads "Radio JP" plus the
          // live listener count; enabling it adds an equalizer
          // animation instead of changing the name. Long-press asks
          // about searching the current song on YouTube. Both buttons
          // are filled.
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 2),
              child: Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      onLongPress: _confirmYoutubeSearch,
                      child: ListenableBuilder(
                        listenable: RadioService.instance,
                        builder: (context, _) {
                          final radio = RadioService.instance;
                          final listeners = radio.nowPlaying?.listeners ?? 0;
                          return FilledButton.icon(
                            onPressed: () => radio.setEnabled(!radio.enabled),
                            icon: const KaoriIcon(
                              KaoriIconKind.radio,
                              size: 19,
                            ),
                            label: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  listeners > 0
                                      ? 'Radio JP · $listeners'
                                      : 'Radio JP',
                                ),
                                if (radio.enabled) ...[
                                  const SizedBox(width: 8),
                                  _EqBars(active: radio.playing),
                                ],
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => const VerJuntosPage(),
                        ),
                      ),
                      icon: const KaoriIcon(KaoriIconKind.layers, size: 18),
                      label: const Text('Salas públicas'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (data.latestEpisodes.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 8, 8),
                child: Row(
                  children: [
                    const _SectionHeader('Últimos Episodios', inline: true),
                    const Spacer(),
                    _LatestViewSelector(
                      view: _latestView,
                      onChanged: (v) => setState(() => _latestView = v),
                    ),
                  ],
                ),
              ),
            ),
            // Watched state comes from the local history (same source the
            // detail page uses) — the home grid never showed it before.
            ListenableBuilder(
              listenable: HistoryRepository.instance,
              builder: (context, _) => SliverConstrainedCrossAxis(
                maxExtent: 1600,
                sliver: SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: _buildLatestSliver(data.latestEpisodes),
                ),
              ),
            ),
          ],
          SliverToBoxAdapter(
            child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 24),
          ),
        ],
      ),
    );
  }

  Widget _buildLatestSliver(List<LatestEpisodeDto> episodes) {
    if (_latestView == _LatestView.list) {
      // No slot at all while ads are off (an empty tile = a hole).
      final hasAd =
          _adsEnabled && kaoriAdsEnabled && episodes.length > _adIndex + 2;
      return SliverList.separated(
        itemCount: episodes.length + (hasAd ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          // Ad tile embedded as one more episode row (after the 8th).
          if (hasAd && index == _adIndex) {
            return const SizedBox(height: 170, child: AdsterraBannerTile());
          }
          final episode = episodes[index < _adIndex ? index : index - 1];
          return _LatestEpisodeRow(
            episode: episode,
            watched: HistoryRepository.instance.isWatched(
              episode.animeSlug,
              episode.episodeNumber,
            ),
            onTap: () =>
                _navigateToEpisode(episode.animeSlug, episode.episodeNumber),
          );
        },
      );
    }
    final compact = _latestView == _LatestView.compact;
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final columns = compact
            ? (constraints.crossAxisExtent / 170).floor().clamp(2, 10)
            : (constraints.crossAxisExtent / 260).floor().clamp(2, 8);
        final cardWidth =
            (constraints.crossAxisExtent -
                (compact ? 3.0 : 12.0) * (columns - 1)) /
            columns;
        final imageHeight = cardWidth * 9 / 16;
        return SliverGrid(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisExtent: compact ? imageHeight : imageHeight + 30,
            crossAxisSpacing: compact ? 3.0 : 12.0,
            mainAxisSpacing: compact ? 3.0 : 12.0,
          ),
          delegate: SliverChildBuilderDelegate(
            (context, index) {
              // Ad tile embedded as one more cover (after the 8th).
              final hasAd =
                  _adsEnabled &&
                  kaoriAdsEnabled &&
                  episodes.length > _adIndex + 2;
              if (hasAd && index == _adIndex) return const AdsterraBannerTile();
              final episode =
                  episodes[index < _adIndex || !hasAd ? index : index - 1];
              final watched = HistoryRepository.instance.isWatched(
                episode.animeSlug,
                episode.episodeNumber,
              );
              final onTap = () =>
                  _navigateToEpisode(episode.animeSlug, episode.episodeNumber);
              return compact
                  ? _CompactEpisodeCard(
                      episode: episode,
                      watched: watched,
                      onTap: onTap,
                    )
                  : _LatestEpisodeCard(
                      episode: episode,
                      watched: watched,
                      onTap: onTap,
                    );
            },
            childCount:
                episodes.length +
                (_adsEnabled &&
                        kaoriAdsEnabled &&
                        episodes.length > _adIndex + 2
                    ? 1
                    : 0),
            // Cards carry no state worth keeping alive while scrolling.
            addAutomaticKeepAlives: false,
          ),
        );
      },
    );
  }

  void _navigateToDetail(String slug) {
    Navigator.pushNamed(context, '/anime/$slug');
  }

  void _navigateToEpisode(String animeSlug, int episodeNumber) {
    if (animeSlug.isEmpty) return;
    Navigator.pushNamed(context, '/anime/$animeSlug/episode/$episodeNumber');
  }
}

// ---------------------------------------------------------------------------
// Section header (SAO: cyan bar + uppercase label)
// ---------------------------------------------------------------------------

/// Tiny equalizer animation shown inside the Radio JP button while
/// the radio is enabled (animating while playing, static when the
/// stream is paused by an episode). The button label never changes.
class _EqBars extends StatefulWidget {
  final bool active;

  const _EqBars({required this.active});

  @override
  State<_EqBars> createState() => _EqBarsState();
}

class _EqBarsState extends State<_EqBars> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  );

  @override
  void initState() {
    super.initState();
    if (widget.active) _ctrl.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(_EqBars old) {
    super.didUpdateWidget(old);
    if (widget.active && !_ctrl.isAnimating) {
      _ctrl.repeat(reverse: true);
    } else if (!widget.active && _ctrl.isAnimating) {
      _ctrl.stop();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(
      context,
    ).colorScheme.onPrimary.withValues(alpha: 0.9);
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        const heights = [0.45, 0.85, 0.6, 1.0];
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (var i = 0; i < 4; i++) ...[
              if (i > 0) const SizedBox(width: 2.5),
              Container(
                width: 3,
                height: widget.active
                    ? 4 + 9 * heights[i] * (0.35 + 0.65 * _ctrl.value)
                    : 4 + 9 * heights[i] * 0.5,
                color: color,
              ),
            ],
          ],
        );
      },
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  final bool inline;

  const _SectionHeader(this.title, {this.inline = false});

  @override
  Widget build(BuildContext context) {
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 4, height: 20, color: SaoColors.cyan),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            title.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
            ),
          ),
        ),
      ],
    );
    if (inline) return content;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 10),
      child: content,
    );
  }
}

// ---------------------------------------------------------------------------
// Featured hero carousel (rebuilt from scratch)
//
// - Finite data with virtual looping pages (no 1000x page count, no timer
//   restart on every page change: the timer lives here, isolated from the
//   page rebuilds).
// - Auto-advance every 5.5s, pauses on hover/focus/touch/drag and resumes
//   4s after the interaction ends.
// - Parallax + scale transition driven by the live page offset.
// - Angular progress segments instead of round dots.
// ---------------------------------------------------------------------------

class _HeroCarousel extends StatefulWidget {
  final List<_BannerItem> items;
  final Map<String, Set<UserListType>> listBadges;
  final ValueChanged<String> onOpen;
  final ValueChanged<String> onFocusSlug;

  /// False while Inicio is hidden (other tab / pushed route): the
  /// auto-advance timer pauses instead of animating offscreen.
  final bool visible;

  const _HeroCarousel({
    required this.items,
    required this.listBadges,
    required this.onOpen,
    required this.onFocusSlug,
    this.visible = true,
  });

  @override
  State<_HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<_HeroCarousel> {
  late final PageController _controller;
  final ValueNotifier<int> _index = ValueNotifier<int>(0);
  Timer? _timer;
  bool _paused = false;

  /// Virtual loop: start in the middle of 250 loops so swipes work in both
  /// directions for hours without ever reaching an edge.
  static const int _loops = 250;
  late final int _basePage;

  int get _count => widget.items.length;

  @override
  void initState() {
    super.initState();
    _basePage = _count * (_loops ~/ 2);
    _controller = PageController(initialPage: _basePage);
    _index.value = 0;
    kaoriCarouselAdActive.value =
        widget.items.isNotEmpty && widget.items[0].slug == '__ad__';
    _schedule();
  }

  @override
  void dispose() {
    _timer?.cancel();
    kaoriCarouselAdActive.value = false;
    _controller.dispose();
    _index.dispose();
    super.dispose();
  }

  void _schedule() {
    _timer?.cancel();
    if (_count < 2 || _paused || !widget.visible) return;
    _timer = Timer(const Duration(milliseconds: 5500), _advance);
  }

  @override
  void didUpdateWidget(covariant _HeroCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible) {
      if (widget.visible) {
        _resumeSoon();
      } else {
        _pause();
      }
    }
  }

  void _advance() {
    if (!mounted || !_controller.hasClients || _paused || !widget.visible) {
      return;
    }
    final page = _controller.page?.round() ?? _basePage;
    _controller.animateToPage(
      page + 1,
      duration: const Duration(milliseconds: 650),
      curve: Curves.easeInOutCubic,
    );
    _schedule();
  }

  void _pause() {
    _paused = true;
    _timer?.cancel();
  }

  void _resumeSoon() {
    _paused = false;
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 4), _advance);
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final height = width >= 900 ? 340.0 : (width >= 600 ? 290.0 : 250.0);
    return MouseRegion(
      onEnter: (_) => _pause(),
      onExit: (_) => _resumeSoon(),
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n is ScrollStartNotification) {
            _pause();
          } else if (n is ScrollEndNotification) {
            _resumeSoon();
          }
          return false;
        },
        child: Column(
          children: [
            SizedBox(
              height: height,
              child: PageView.builder(
                controller: _controller,
                padEnds: false,
                onPageChanged: (page) {
                  _index.value = page % _count;
                  kaoriCarouselAdActive.value =
                      widget.items[_index.value].slug == '__ad__';
                  widget.onFocusSlug(widget.items[_index.value].slug);
                },
                itemBuilder: (context, virtualPage) {
                  final item = widget.items[virtualPage % _count];
                  final heroPanel = _HeroPanel(
                    item: item,
                    lists: widget.listBadges[item.slug],
                    onTap: () => widget.onOpen(item.slug),
                    onFocus: () {
                      _pause();
                      widget.onFocusSlug(item.slug);
                    },
                    onBlur: _resumeSoon,
                  );
                  return _KeepAliveHero(
                    child: AnimatedBuilder(
                      animation: _controller,
                      builder: (context, child) {
                        final page = _controller.hasClients
                            ? (_controller.page ?? virtualPage.toDouble())
                            : virtualPage.toDouble();
                        final offset = (page - virtualPage).clamp(-1.0, 1.0);
                        // Single-active-ad rule: a slide's WebView
                        // only mounts within one page of current (and
                        // stays PAUSED until it becomes current), so
                        // at most one carousel ad WebView runs at a
                        // time; farther away a placeholder stands in.
                        final isAd = item.slug == '__ad__';
                        return Transform.translate(
                          offset: Offset(-offset * 26, 0),
                          child: Transform.scale(
                            scale: 1 - 0.045 * offset.abs(),
                            child: isAd
                                ? (offset.abs() <= 1.05
                                      ? AdsterraSocialSlide(
                                          paused: offset.abs() > 0.6,
                                        )
                                      : const _AdSlidePlaceholder())
                                : child,
                          ),
                        );
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        child: heroPanel,
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
            // Angular progress segments.
            ValueListenableBuilder<int>(
              valueListenable: _index,
              builder: (context, active, _) => Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < _count; i++)
                    GestureDetector(
                      onTap: () {
                        final current = _controller.page?.round() ?? _basePage;
                        final currentReal = current % _count;
                        var delta = i - currentReal;
                        if (delta > _count / 2) delta -= _count;
                        if (delta < -_count / 2) delta += _count;
                        _controller.animateToPage(
                          current + delta,
                          duration: const Duration(milliseconds: 450),
                          curve: Curves.easeInOutCubic,
                        );
                        _schedule();
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 240),
                        curve: Curves.easeOutCubic,
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        width: i == active ? 26 : 10,
                        height: 5,
                        color: i == active
                            ? SaoColors.cyan
                            : SaoColors.cyan.withValues(alpha: 0.25),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Placeholder for ad slides farther than one page away (their
/// WebView only mounts near the current slide: one active ad
/// WebView at a time, without runtime reloads of the current ad).
class _AdSlidePlaceholder extends StatelessWidget {
  const _AdSlidePlaceholder();

  @override
  Widget build(BuildContext context) {
    return ClipPath(
      clipper: const ChamferClipper(tr: 18, bl: 12),
      child: Container(
        color: SaoColors.navyPanel,
        alignment: Alignment.center,
        child: const Text(
          'PUBLICIDAD',
          style: TextStyle(
            fontFamily: 'Rajdhani',
            fontSize: 12,
            fontWeight: FontWeight.w700,
            letterSpacing: 2,
            color: Colors.white38,
          ),
        ),
      ),
    );
  }
}

/// Keeps a hero slide's element (and its already-decoded image)
/// alive while the PageView recycles it, so returning to a slide
/// never repaints from the placeholder.
class _KeepAliveHero extends StatefulWidget {
  final Widget child;

  const _KeepAliveHero({required this.child});

  @override
  State<_KeepAliveHero> createState() => _KeepAliveHeroState();
}

class _KeepAliveHeroState extends State<_KeepAliveHero>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

class _HeroPanel extends StatelessWidget {
  final _BannerItem item;
  final Set<UserListType>? lists;
  final VoidCallback onTap;
  final VoidCallback onFocus;
  final VoidCallback onBlur;

  const _HeroPanel({
    required this.item,
    required this.lists,
    required this.onTap,
    required this.onFocus,
    required this.onBlur,
  });

  @override
  Widget build(BuildContext context) {
    // Ad slide (Social Bar + 300×250) inside the hero rotation.
    if (item.slug == '__ad__') return const AdsterraSocialSlide();
    final typeInfo = SaoColors.typeInfo(item.type);
    final imageUrl = (item.backdropUrl != null && item.backdropUrl!.isNotEmpty)
        ? item.backdropUrl
        : item.coverUrl;
    return FocusableCard(
      onTap: onTap,
      chamfer: 18,
      onFocusChanged: (focused) => focused ? onFocus() : onBlur(),
      child: Container(
        color: SaoColors.navyPanel,
        child: Stack(
          fit: StackFit.expand,
          children: [
            KaoriImage(
              url: imageUrl,
              // Banner 403 (no uploaded backdrop) → latest-episode
              // screenshot; cover only as a last resort.
              fallbackUrl:
                  item.fallbackUrl ??
                  (item.coverUrl != imageUrl ? item.coverUrl : null),
              // Precached at load: paint instantly, never flash.
              fadeInDuration: Duration.zero,
              placeholderIcon: KaoriIconKind.play,
            ),
            // Left-to-right scrim so the text block stays readable.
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
            // Content block.
            Positioned(
              left: 16,
              right: 16,
              bottom: 34,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        height: 1.15,
                        shadows: [Shadow(color: Colors.black, blurRadius: 8)],
                      ),
                    ),
                    if (item.synopsis != null && item.synopsis!.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        item.synopsis!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.88),
                          fontSize: 12.5,
                          height: 1.35,
                        ),
                      ),
                    ],
                    if (item.genres.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 5,
                        runSpacing: 5,
                        children: [
                          for (final g in item.genres.take(4))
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
                  ],
                ),
              ),
            ),
            // Bottom hairline in the type color (only border line).
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 3,
              child: Container(color: typeInfo.color),
            ),
            // Flush corner tags (no margin). Type sits bottom-left;
            // DESTACADO + status stack at the top-right INSIDE the image.
            Positioned(
              left: 0,
              bottom: 0,
              child: TypeCornerLabel(type: item.type, fontSize: 10),
            ),
            Positioned(
              top: 0,
              right: 0,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  const CornerLabel(
                    text: 'DESTACADO',
                    color: SaoColors.cyan,
                    onColor: Color(0xFF00222B),
                    fontSize: 10,
                  ),
                  StatusCornerLabel(status: item.status, fontSize: 10),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Últimos episodios: view selector + cards (grid / compact / list)
// ---------------------------------------------------------------------------

class _LatestViewSelector extends StatelessWidget {
  final _LatestView view;
  final ValueChanged<_LatestView> onChanged;

  const _LatestViewSelector({required this.view, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    const options = [
      (_LatestView.grid, KaoriIconKind.grid, 'Cuadrícula'),
      (_LatestView.compact, KaoriIconKind.compactGrid, 'Compacto'),
      (_LatestView.list, KaoriIconKind.list, 'Lista'),
    ];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (mode, kind, tooltip) in options)
          Tooltip(
            message: tooltip,
            child: FocusableCard(
              borderRadius: BorderRadius.circular(2),
              onTap: () => onChanged(mode),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(2),
                  color: view == mode
                      ? SaoColors.cyan
                      : const Color(0xFF131B33),
                  border: Border.all(
                    color: view == mode
                        ? SaoColors.cyan
                        : Colors.white.withValues(alpha: 0.18),
                  ),
                ),
                child: KaoriIcon(
                  kind,
                  size: 17,
                  color: view == mode
                      ? const Color(0xFF00222B)
                      : Colors.white70,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Shared thumbnail stack for latest-episode cards: episode label flush
/// bottom-left (cyan, lime when watched) and "VISTO" text tag flush
/// top-right when watched (no icon).
class _EpisodeThumbStack extends StatelessWidget {
  final LatestEpisodeDto episode;
  final bool watched;
  final bool showTitleOverlay;

  const _EpisodeThumbStack({
    required this.episode,
    required this.watched,
    this.showTitleOverlay = false,
  });

  @override
  Widget build(BuildContext context) {
    final epColor = watched ? SaoColors.lime : SaoColors.cyan;
    return Stack(
      fit: StackFit.expand,
      children: [
        KaoriImage(
          url: episode.thumbnailUrl,
          placeholderIcon: KaoriIconKind.play,
        ),
        if (showTitleOverlay) ...[
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Color(0xCC000000)],
                stops: [0.4, 1],
              ),
            ),
          ),
          Positioned(
            left: 6,
            right: 6,
            bottom: 17,
            child: Text(
              episode.animeTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
        Positioned(
          left: 0,
          bottom: 0,
          child: CornerLabel(
            text: 'EP. ${episode.episodeNumber}',
            color: epColor,
            onColor: const Color(0xFF06222B),
            fontSize: 10,
          ),
        ),
        if (watched)
          const Positioned(
            top: 0,
            right: 0,
            child: WatchedCornerLabel(fontSize: 10),
          ),
      ],
    );
  }
}

class _LatestEpisodeCard extends StatelessWidget {
  final LatestEpisodeDto episode;
  final bool watched;
  final VoidCallback onTap;

  const _LatestEpisodeCard({
    required this.episode,
    required this.watched,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return FocusableCard(
      onTap: onTap,
      chamfer: 10,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: _EpisodeThumbStack(episode: episode, watched: watched),
          ),
          const SizedBox(height: 5),
          Text(
            episode.animeTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }
}

/// Compact variant: anime title inside the image; EP label flush
/// bottom-left, VISTO tag flush top-right when watched.
class _CompactEpisodeCard extends StatelessWidget {
  final LatestEpisodeDto episode;
  final bool watched;
  final VoidCallback onTap;

  const _CompactEpisodeCard({
    required this.episode,
    required this.watched,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return FocusableCard(
      onTap: onTap,
      chamfer: 10,
      child: _EpisodeThumbStack(
        episode: episode,
        watched: watched,
        showTitleOverlay: true,
      ),
    );
  }
}

/// List variant: thumbnail with corner labels, title + EP/VISTO chips.
class _LatestEpisodeRow extends StatelessWidget {
  final LatestEpisodeDto episode;
  final bool watched;
  final VoidCallback onTap;

  const _LatestEpisodeRow({
    required this.episode,
    required this.watched,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final epColor = watched ? SaoColors.lime : SaoColors.cyan;
    return FocusableCard(
      onTap: onTap,
      borderRadius: BorderRadius.circular(2),
      child: Container(
        decoration: const BoxDecoration(
          color: Color(0xFF0D1428),
          border: Border(left: BorderSide(color: SaoColors.cyan, width: 2)),
        ),
        padding: const EdgeInsets.all(8),
        child: Row(
          children: [
            SizedBox(
              width: 170,
              height: 96,
              child: _EpisodeThumbStack(episode: episode, watched: watched),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    episode.animeTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        color: epColor,
                        child: Text(
                          'EP. ${episode.episodeNumber}',
                          style: const TextStyle(
                            color: Color(0xFF06222B),
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      if (watched)
                        const CornerLabel(
                          text: 'VISTO',
                          color: SaoColors.lime,
                          onColor: Color(0xFF1E3300),
                          fontSize: 11,
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const KaoriIcon(KaoriIconKind.chevronRight, size: 20),
          ],
        ),
      ),
    );
  }
}
