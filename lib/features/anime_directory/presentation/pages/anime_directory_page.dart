import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:aniku/app/route_observer.dart';
import 'package:aniku/core/networking/api_client.dart';
import 'package:aniku/core/account/account_service.dart';
import 'package:aniku/shared/widgets/adsterra_banner_tile.dart';
import 'package:aniku/shared/widgets/anime_card.dart';
import 'package:aniku/shared/widgets/focusable_card.dart';
import 'package:aniku/shared/widgets/focusable_search_field.dart';
import 'package:aniku/shared/widgets/kaori_icon.dart';
import 'package:aniku/shared/widgets/kaori_image.dart';
import 'package:aniku/shared/widgets/sao_labels.dart';
import 'package:aniku/features/settings/data/settings_repository.dart';
import 'package:aniku/shared/widgets/sao_panel.dart';
import 'package:api_animeav1_scrapper/api_animeav1_scrapper.dart';

/// Catalog with search + filters.
///
/// Everything (search, filter bar, results and pagination) lives inside one
/// scroll view: no fixed bars. The filter menus apply immediately; there is
/// no "Filtrar" button.
class AnimeDirectoryPage extends StatefulWidget {
  /// Search query to apply when the page opens (used by the home search).
  final String? initialSearch;

  /// When incremented (by the nav rail search action), the page focuses its
  /// search field and scrolls to the top.
  final ValueNotifier<int>? focusSearchSignal;

  /// Bumped by the shell on every visit to this tab so the in-feed
  /// ad moves to a new random position.
  final ValueNotifier<int>? visitSignal;

  const AnimeDirectoryPage({
    super.key,
    this.initialSearch,
    this.focusSearchSignal,
    this.visitSignal,
  });

  @override
  State<AnimeDirectoryPage> createState() => _AnimeDirectoryPageState();
}

class _AnimeDirectoryPageState extends State<AnimeDirectoryPage>
    with RouteAware {
  final ApiClient _apiClient = ApiClient.shared;
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  CatalogPageDto? _data;

  /// In-feed ad position, re-rolled on every page load so the ad
  /// does not always sit in the same place (5..12).
  int _adIndex = 8;

  /// Live mirror of Ajustes → Anuncios → Banner: while off, the grid
  /// has NO ad slot at all (no empty hole) and re-enables instantly.
  bool _adsEnabled = false;
  bool _loading = true;
  String? _error;
  int _page = 1;

  // Filters sent to the server; menus edit them and reload immediately.
  final Set<String> _genres = {};
  final Set<String> _categories = {};
  final Set<String> _statuses = {};
  final Set<String> _years = {};
  String? _order;

  /// The filter bar is hidden behind a filter icon next to the search field.
  bool _filtersVisible = false;

  /// List badges (♥★✓) for the anime currently on screen.
  Map<String, Set<UserListType>> _listBadges = {};
  StreamSubscription<AppUser?>? _authSub;

  int _lastFocusSignal = 0;

  /// Real-time search suggestions (like the site's live dropdown).
  List<CatalogAnimeDto> _suggestions = [];
  bool _suggestionsLoading = false;
  Timer? _suggestionDebounce;
  int _suggestionSeq = 0;

  @override
  void initState() {
    super.initState();
    if (widget.initialSearch != null && widget.initialSearch!.isNotEmpty) {
      _searchController.text = widget.initialSearch!;
    }
    _lastFocusSignal = widget.focusSearchSignal?.value ?? 0;
    widget.focusSearchSignal?.addListener(_onFocusSearchSignal);
    // Logging in/out changes the list badges of the visible cards.
    _authSub = AccountService.instance.onAuthStateChanged.listen((_) {
      if (mounted) _loadListBadges();
    });
    _adIndex = 5 + math.Random().nextInt(8);
    SettingsRepository.adBannerNotifier.addListener(_onAdBannerChanged);
    SettingsRepository().getAdBanner().then((v) {
      if (mounted) setState(() => _adsEnabled = v);
    });
    widget.visitSignal?.addListener(_onVisit);
    _loadCatalog();
  }

  void _onAdBannerChanged() {
    if (!mounted) return;
    final v = SettingsRepository.adBannerNotifier.value;
    if (v != _adsEnabled) setState(() => _adsEnabled = v);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) {
      appRouteObserver.subscribe(this, route);
    }
  }

  bool _offlineNotice = false;

  void _onVisit() {
    if (!mounted) return;
    setState(() => _adIndex = 5 + math.Random().nextInt(8));
    unawaited(_checkOfflineOnVisit());
  }

  /// On every tab visit: if there's no connection, show the offline
  /// notice (even over previously loaded data) instead of silently
  /// serving stale results with no explanation.
  Future<void> _checkOfflineOnVisit() async {
    var online = true;
    try {
      online = await _apiClient.urlExists('https://animeav1.com/');
    } catch (_) {
      online = false;
    }
    if (!mounted) return;
    if (!online) {
      if (!_offlineNotice) setState(() => _offlineNotice = true);
    } else {
      if (_offlineNotice) setState(() => _offlineNotice = false);
      if (_data == null) _loadCatalog();
    }
  }

  @override
  void dispose() {
    appRouteObserver.unsubscribe(this);
    SettingsRepository.adBannerNotifier.removeListener(_onAdBannerChanged);
    widget.visitSignal?.removeListener(_onVisit);
    _authSub?.cancel();
    widget.focusSearchSignal?.removeListener(_onFocusSearchSignal);
    _suggestionDebounce?.cancel();
    _searchController.dispose();
    _scrollController.dispose();
    _apiClient.dispose();
    super.dispose();
  }

  /// Badges refresh when the user comes back from an anime detail page.
  @override
  void didPopNext() {
    if (!mounted) return;
    // Move the in-feed ad somewhere else for the new visit.
    setState(() => _adIndex = 5 + math.Random().nextInt(8));
    _loadListBadges();
  }

  void _onFocusSearchSignal() {
    final signal = widget.focusSearchSignal?.value ?? _lastFocusSignal;
    if (signal == _lastFocusSignal) return;
    _lastFocusSignal = signal;
    if (!mounted) return;
    // The FocusableSearchField itself listens to the same signal and turns
    // itself into editing mode; here we only bring the field into view.
    if (_scrollController.hasClients) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Data loading
  // ---------------------------------------------------------------------------

  Future<void> _loadCatalog() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await _fetchPage(_page);
      if (mounted) {
        setState(() {
          _data = data;
          _adIndex = 5 + math.Random().nextInt(8);
          _loading = false;
        });
        _loadListBadges();
        _scrollToTopOnPageChange();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  /// Fetches the list badges (♥★✓) for the anime visible on this page.
  Future<void> _loadListBadges() async {
    final data = _data;
    if (data == null) return;
    final badges = await AccountService.instance.listsForSlugs(
      data.animes.map((a) => a.slug).toList(),
    );
    if (mounted) setState(() => _listBadges = badges);
  }

  void _scrollToTopOnPageChange() {
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  Future<CatalogPageDto> _fetchPage(int page) async {
    final query = _searchController.text.trim();
    final years = _years.map(int.parse).toList();
    final minYear = years.isEmpty ? null : years.reduce(math.min);
    final maxYear = years.isEmpty ? null : years.reduce(math.max);

    if (_statuses.length <= 1) {
      return _apiClient.getCatalog(
        search: query.isEmpty ? null : query,
        genres: _genres.isEmpty ? null : _genres.toList(),
        categories: _categories.isEmpty ? null : _categories.toList(),
        statuses: _statuses.isEmpty ? null : _statuses.toList(),
        order: _order,
        minYear: minYear,
        maxYear: maxYear,
        page: page,
      );
    }

    // The server only honors the first `status` value, so when several
    // statuses are selected fetch each one and merge the union for this
    // page (deduplicated by slug).
    final pages = await Future.wait([
      for (final status in _statuses)
        _apiClient.getCatalog(
          search: query.isEmpty ? null : query,
          genres: _genres.isEmpty ? null : _genres.toList(),
          categories: _categories.isEmpty ? null : _categories.toList(),
          statuses: [status],
          order: _order,
          minYear: minYear,
          maxYear: maxYear,
          page: page,
        ),
    ]);
    final seen = <String>{};
    final merged = <CatalogAnimeDto>[];
    var total = 0;
    for (final p in pages) {
      total += p.totalResults;
      for (final anime in p.animes) {
        if (seen.add(anime.slug)) merged.add(anime);
      }
    }
    return CatalogPageDto(
      animes: merged,
      totalResults: total,
      currentPage: page,
      hasNextPage: pages.any((p) => p.hasNextPage),
    );
  }

  /// Reloads from page 1 (used by search submit and every filter change).
  void _reloadFromTop() {
    setState(() => _page = 1);
    _loadCatalog();
  }

  void _resetFilters() {
    setState(() {
      _genres.clear();
      _categories.clear();
      _statuses.clear();
      _years.clear();
      _order = null;
      _searchController.clear();
      _page = 1;
    });
    _loadCatalog();
  }

  void _goToNextPage() {
    setState(() => _page++);
    _loadCatalog();
  }

  void _goToPreviousPage() {
    setState(() => _page--);
    _loadCatalog();
  }

  bool get _hasActiveFilters =>
      _genres.isNotEmpty ||
      _categories.isNotEmpty ||
      _statuses.isNotEmpty ||
      _years.isNotEmpty ||
      _order != null ||
      _searchController.text.trim().isNotEmpty;

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(body: _buildBody());
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              KaoriIcon(
                KaoriIconKind.error,
                size: 48,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(height: 12),
              const Text(
                'No disponible · Solo modo online',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              const Text(
                'Conéctate a una red para explorar el catálogo.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _loadCatalog,
                icon: const KaoriIcon(KaoriIconKind.refresh, size: 18),
                label: const Text('Reintentar'),
              ),
            ],
          ),
        ),
      );
    }

    final data = _data;
    if (data == null || data.animes.isEmpty) {
      return const Center(child: Text('No se encontraron resultados'));
    }

    return CustomScrollView(
      controller: _scrollController,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            16,
            MediaQuery.paddingOf(context).top + 12,
            16,
            12,
          ),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (Navigator.of(context).canPop())
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: BackButton(
                        onPressed: () => Navigator.pop(context),
                      ),
                    ),
                  ),
                _buildSearchField(),
              ],
            ),
          ),
        ),
        if (_filtersVisible) SliverToBoxAdapter(child: _buildFilterBar()),
        if (_offlineNotice)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
              child: Row(
                children: [
                  const Icon(Icons.wifi_off, size: 18, color: Colors.white70),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Modo sin conexión · No disponible · Solo modo online',
                      style: TextStyle(fontSize: 13.5),
                    ),
                  ),
                  TextButton(
                    onPressed: () => unawaited(_checkOfflineOnVisit()),
                    child: const Text('Reintentar'),
                  ),
                ],
              ),
            ),
          ),
        SliverToBoxAdapter(child: _buildResultsHeader()),
        _buildGridSliver(data.animes),
        SliverToBoxAdapter(
          child: _PaginationBar(
            currentPage: _page,
            hasNextPage: data.hasNextPage,
            onPrevious: _page > 1 ? _goToPreviousPage : null,
            onNext: data.hasNextPage ? _goToNextPage : null,
          ),
        ),
        SliverToBoxAdapter(
          child: SizedBox(height: MediaQuery.paddingOf(context).bottom),
        ),
      ],
    );
  }

  /// Debounced live search: as the user types, fetch suggestions from the
  /// site search endpoint and show them in a dropdown under the field.
  void _onSearchChanged(String value) {
    _suggestionDebounce?.cancel();
    final query = value.trim();
    if (query.length < 2) {
      if (_suggestions.isNotEmpty || _suggestionsLoading) {
        setState(() {
          _suggestions = [];
          _suggestionsLoading = false;
        });
      }
      return;
    }
    setState(() => _suggestionsLoading = true);
    _suggestionDebounce = Timer(const Duration(milliseconds: 350), () {
      _fetchSuggestions(query);
    });
  }

  Future<void> _fetchSuggestions(String query) async {
    final seq = ++_suggestionSeq;
    try {
      final data = await _apiClient.searchAnime(query);
      if (!mounted || seq != _suggestionSeq) return;
      setState(() {
        _suggestions = data.animes.take(8).toList();
        _suggestionsLoading = false;
      });
    } catch (_) {
      if (!mounted || seq != _suggestionSeq) return;
      setState(() {
        _suggestions = [];
        _suggestionsLoading = false;
      });
    }
  }

  void _submitSearch() {
    _suggestionSeq++;
    _suggestionDebounce?.cancel();
    setState(() {
      _suggestions = [];
      _suggestionsLoading = false;
    });
    _reloadFromTop();
  }

  Widget _buildSearchField() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: FocusableSearchField(
                controller: _searchController,
                hintText: 'Buscar anime...',
                focusSignal: widget.focusSearchSignal,
                onChanged: _onSearchChanged,
                onSubmitted: (_) => _submitSearch(),
                suffixIcon: IconButton(
                  tooltip: 'Buscar',
                  icon: const KaoriIcon(KaoriIconKind.chevronRight, size: 20),
                  onPressed: _submitSearch,
                ),
              ),
            ),
            const SizedBox(width: 6),
            // Filter toggle: the filter bar stays hidden until requested.
            IconButton.filledTonal(
              tooltip: _filtersVisible ? 'Ocultar filtros' : 'Mostrar filtros',
              isSelected: _filtersVisible || _hasActiveFilters,
              selectedIcon: const KaoriIcon(KaoriIconKind.layers, size: 20),
              icon: const KaoriIcon(KaoriIconKind.layers, size: 20),
              onPressed: () =>
                  setState(() => _filtersVisible = !_filtersVisible),
            ),
          ],
        ),
        if (_suggestionsLoading || _suggestions.isNotEmpty)
          _buildSuggestionsPanel(),
      ],
    );
  }

  Widget _buildSuggestionsPanel() {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: ClipPath(
        clipper: const ChamferClipper(tr: 10, bl: 8),
        child: Container(
          color: const Color(0xFF0D1428),
          child: Column(
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 330),
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.all(6),
                  itemCount: _suggestionsLoading && _suggestions.isEmpty
                      ? 1
                      : _suggestions.length,
                  itemBuilder: (context, index) {
                    if (_suggestionsLoading && _suggestions.isEmpty) {
                      return const Padding(
                        padding: EdgeInsets.symmetric(vertical: 14),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            SizedBox(width: 10),
                            Text('Buscando…'),
                          ],
                        ),
                      );
                    }
                    final anime = _suggestions[index];
                    final typeInfo = SaoColors.typeInfo(anime.type);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: FocusableCard(
                        chamfer: 8,
                        onTap: () {
                          _suggestionSeq++;
                          setState(() {
                            _suggestions = [];
                            _suggestionsLoading = false;
                          });
                          _apiClient.prefetchDetail(anime.slug);
                          Navigator.pushNamed(context, '/anime/${anime.slug}');
                        },
                        child: SizedBox(
                          height: 64,
                          child: Row(
                            children: [
                              ClipPath(
                                clipper: const ChamferClipper(tr: 6, bl: 5),
                                child: SizedBox(
                                  width: 46,
                                  height: 64,
                                  child: KaoriImage(url: anime.coverUrl),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      anime.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontFamily: 'Rajdhani',
                                        fontSize: 15,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white,
                                      ),
                                    ),
                                    if (anime.type != null &&
                                        anime.type!.isNotEmpty)
                                      Text(
                                        typeInfo.label,
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: 0.5,
                                          color: typeInfo.color,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              const KaoriIcon(
                                KaoriIconKind.chevronRight,
                                size: 20,
                                color: Colors.white54,
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              Container(height: 2, color: SaoColors.cyan),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Filter bar (5 columns: Tipo, Género, Año, Estado, Orden)
  // ---------------------------------------------------------------------------

  Widget _buildFilterBar() {
    final nowYear = DateTime.now().year;
    final yearOptions = [
      for (var y = nowYear; y >= kCatalogMinYear; y--)
        CatalogFilterOption('$y', '$y'),
    ];
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: Theme.of(context).dividerColor),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final columns = <Widget>[
            _FilterBarButton(
              icon: KaoriIconKind.layers,
              label: 'Tipo',
              subtitle: _summary(kCatalogCategories, _categories),
              active: _categories.isNotEmpty,
              onTap: () => _openMultiMenu(
                title: 'Tipo',
                icon: KaoriIconKind.layers,
                options: kCatalogCategories,
                selected: _categories,
              ),
            ),
            _FilterBarButton(
              icon: KaoriIconKind.sparkle,
              label: 'Género',
              subtitle: _summary(kCatalogGenres, _genres),
              active: _genres.isNotEmpty,
              onTap: () => _openMultiMenu(
                title: 'Género',
                icon: KaoriIconKind.sparkle,
                options: kCatalogGenres,
                selected: _genres,
              ),
            ),
            _FilterBarButton(
              icon: KaoriIconKind.calendar,
              label: 'Año',
              subtitle: _yearSummary(_years),
              active: _years.isNotEmpty,
              onTap: () => _openMultiMenu(
                title: 'Año',
                icon: KaoriIconKind.calendar,
                options: yearOptions,
                selected: _years,
              ),
            ),
            _FilterBarButton(
              icon: KaoriIconKind.schedule,
              label: 'Estado',
              subtitle: _summary(kCatalogStatuses, _statuses),
              active: _statuses.isNotEmpty,
              onTap: () => _openMultiMenu(
                title: 'Estado',
                icon: KaoriIconKind.schedule,
                options: kCatalogStatuses,
                selected: _statuses,
              ),
            ),
            _FilterBarButton(
              icon: KaoriIconKind.sortDown,
              label: 'Orden',
              subtitle: _order == null
                  ? 'Predeterminado'
                  : _labelFor(kCatalogOrders, _order!),
              active: _order != null,
              onTap: _openOrderMenu,
            ),
          ];

          if (constraints.maxWidth < 700) {
            return Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in columns)
                  SizedBox(width: (constraints.maxWidth - 8) / 2, child: c),
              ],
            );
          }
          return Row(
            children: [
              for (final c in columns)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: c,
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  String _summary(List<CatalogFilterOption> options, Set<String> selected) {
    if (selected.isEmpty) return 'Todos';
    if (selected.length == 1) return _labelFor(options, selected.first);
    return '${selected.length} seleccionados';
  }

  String _yearSummary(Set<String> selected) {
    if (selected.isEmpty) return 'Todos';
    if (selected.length == 1) return selected.first;
    final years = selected.map(int.parse).toList();
    final min = years.reduce(math.min);
    final max = years.reduce(math.max);
    return '$min – $max';
  }

  String _labelFor(List<CatalogFilterOption> options, String value) {
    for (final o in options) {
      if (o.value == value) return o.label;
    }
    return value;
  }

  // ---------------------------------------------------------------------------
  // Filter menus (centered dialogs with a fixed footer)
  // ---------------------------------------------------------------------------

  Future<void> _openMultiMenu({
    required String title,
    required KaoriIconKind icon,
    required List<CatalogFilterOption> options,
    required Set<String> selected,
  }) async {
    final result = await showDialog<Set<String>>(
      context: context,
      builder: (_) => _FilterDialog<Set<String>>(
        title: title,
        icon: icon,
        child: _CheckboxPanel(options: options, initial: selected),
      ),
    );
    if (result == null) return;
    setState(() {
      selected
        ..clear()
        ..addAll(result);
    });
    _reloadFromTop();
  }

  Future<void> _openOrderMenu() async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _FilterDialog<String>(
        title: 'Orden',
        icon: KaoriIconKind.sortDown,
        child: _RadioPanel(options: kCatalogOrders, initial: _order),
      ),
    );
    if (result == null) return;
    setState(() => _order = result == 'default' ? null : result);
    _reloadFromTop();
  }

  // ---------------------------------------------------------------------------
  // Results
  // ---------------------------------------------------------------------------

  Widget _buildResultsHeader() {
    final data = _data;
    if (data == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 2),
      child: Row(
        children: [
          Text(
            '${data.totalResults} resultados',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const Spacer(),
          if (_hasActiveFilters)
            TextButton.icon(
              onPressed: _resetFilters,
              icon: const KaoriIcon(KaoriIconKind.refresh, size: 16),
              label: const Text('Limpiar todos'),
            ),
          if (_hasActiveFilters)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(
                'Página $_page',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildGridSliver(List<CatalogAnimeDto> animes) {
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final columns = (constraints.crossAxisExtent / 200).floor().clamp(
          2,
          10,
        );
        return SliverPadding(
          padding: const EdgeInsets.all(16),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              // Cover-only card (title inside the poster): natural portrait
              // ratio so the poster shows complete, not zoomed/cropped.
              childAspectRatio: 0.70,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, index) {
                // Ad tile embedded as one more cover (after the 8th).
                final hasAd =
                    _adsEnabled &&
                    kaoriAdsEnabled &&
                    animes.length > _adIndex + 2;
                if (hasAd && index == _adIndex)
                  return const AdsterraBannerTile();
                final anime =
                    animes[index < _adIndex || !hasAd ? index : index - 1];
                return AnimeCard(
                  imageUrl: anime.coverUrl,
                  title: anime.title,
                  type: anime.type,
                  status: anime.status,
                  synopsis: anime.synopsis,
                  lists: _listBadges[anime.slug],
                  // Warm the detail cache while hovering/focusing a card so
                  // opening it navigates almost instantly.
                  onFocusChanged: (focused) {
                    if (focused) _apiClient.prefetchDetail(anime.slug);
                  },
                  onTap: () =>
                      Navigator.pushNamed(context, '/anime/${anime.slug}'),
                );
              },
              childCount:
                  animes.length +
                  (_adsEnabled &&
                          kaoriAdsEnabled &&
                          animes.length > _adIndex + 2
                      ? 1
                      : 0),
              addAutomaticKeepAlives: false,
            ),
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Filter bar buttons
// ---------------------------------------------------------------------------

class _FilterBarButton extends StatelessWidget {
  final KaoriIconKind icon;
  final String label;
  final String subtitle;
  final bool active;
  final VoidCallback onTap;

  const _FilterBarButton({
    required this.icon,
    required this.label,
    required this.subtitle,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return FocusableCard(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          color: active
              ? scheme.primaryContainer.withValues(alpha: 0.45)
              : scheme.surfaceContainerHighest,
          border: Border.all(
            color: active ? scheme.primary : scheme.outlineVariant,
          ),
        ),
        child: Row(
          children: [
            KaoriIcon(icon, size: 20, color: scheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: active ? scheme.primary : scheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const KaoriIcon(KaoriIconKind.sortDown, size: 18),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Filter dialog: centered, with a fixed footer so "Aplicar" is always
// reachable without scrolling to the end of long lists.
// ---------------------------------------------------------------------------

class _FilterDialog<T> extends StatelessWidget {
  final String title;
  final KaoriIconKind icon;
  final Widget child;

  const _FilterDialog({
    required this.title,
    required this.icon,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: Container(
        width: 420,
        constraints: const BoxConstraints(maxHeight: 540),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 8, 4),
              child: Row(
                children: [
                  KaoriIcon(
                    icon,
                    size: 20,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Cerrar',
                    icon: const KaoriIcon(KaoriIconKind.close, size: 20),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(child: child),
          ],
        ),
      ),
    );
  }
}

/// Shared footer: [onClear] clears the pending selection, [onApply] closes
/// the dialog returning the selection built by [collector].
class _FilterFooter extends StatelessWidget {
  final VoidCallback onClear;
  final VoidCallback onApply;

  const _FilterFooter({required this.onClear, required this.onApply});

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
          child: Row(
            children: [
              TextButton.icon(
                onPressed: onClear,
                icon: const KaoriIcon(KaoriIconKind.refresh, size: 18),
                label: const Text('Limpiar'),
              ),
              const Spacer(),
              SizedBox(
                width: 160,
                height: 44,
                child: FilledButton.icon(
                  onPressed: onApply,
                  icon: const KaoriIcon(KaoriIconKind.check, size: 18),
                  label: const Text('Aplicar'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CheckboxPanel extends StatefulWidget {
  final List<CatalogFilterOption> options;
  final Set<String> initial;

  const _CheckboxPanel({required this.options, required this.initial});

  @override
  State<_CheckboxPanel> createState() => _CheckboxPanelState();
}

class _CheckboxPanelState extends State<_CheckboxPanel> {
  late final Set<String> _selected = {...widget.initial};

  void _toggle(String value, bool checked) {
    setState(() {
      if (checked) {
        _selected.add(value);
      } else {
        _selected.remove(value);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 4),
            children: [
              for (final option in widget.options)
                CheckboxListTile(
                  controlAffinity: ListTileControlAffinity.leading,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                  title: Text(
                    option.label,
                    style: const TextStyle(fontSize: 14),
                  ),
                  value: _selected.contains(option.value),
                  onChanged: (checked) =>
                      _toggle(option.value, checked ?? false),
                ),
            ],
          ),
        ),
        _FilterFooter(
          onClear: () => setState(() => _selected.clear()),
          onApply: () => Navigator.pop(context, _selected),
        ),
      ],
    );
  }
}

class _RadioPanel extends StatefulWidget {
  final List<CatalogFilterOption> options;
  final String? initial;

  const _RadioPanel({required this.options, required this.initial});

  @override
  State<_RadioPanel> createState() => _RadioPanelState();
}

class _RadioPanelState extends State<_RadioPanel> {
  late String _selected = widget.initial ?? 'default';

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 4),
            children: [
              for (final option in widget.options)
                RadioListTile<String>(
                  value: option.value,
                  groupValue: _selected,
                  onChanged: (value) =>
                      setState(() => _selected = value ?? 'default'),
                  title: Text(
                    option.label,
                    style: const TextStyle(fontSize: 14),
                  ),
                ),
            ],
          ),
        ),
        _FilterFooter(
          onClear: () => setState(() => _selected = 'default'),
          onApply: () => Navigator.pop(context, _selected),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Catalog card
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// Pagination (last item of the scroll content)
// ---------------------------------------------------------------------------

class _PaginationBar extends StatelessWidget {
  final int currentPage;
  final bool hasNextPage;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;

  const _PaginationBar({
    required this.currentPage,
    required this.hasNextPage,
    required this.onPrevious,
    required this.onNext,
  });

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            FocusableCard(
              borderRadius: BorderRadius.circular(10),
              onTap: onPrevious,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    KaoriIcon(KaoriIconKind.chevronLeft, size: 18),
                    SizedBox(width: 4),
                    Text('Anterior'),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                'Página $currentPage',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
            FocusableCard(
              borderRadius: BorderRadius.circular(10),
              onTap: hasNextPage ? onNext : null,
              child: Card(
                margin: EdgeInsets.zero,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Siguiente'),
                      const SizedBox(width: 4),
                      const KaoriIcon(KaoriIconKind.chevronRight, size: 18),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
