import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:aniku/core/networking/api_client.dart';
import 'package:aniku/core/account/account_service.dart';
import 'package:aniku/features/anime_details/presentation/widgets/trailer_dialog.dart';
import 'package:aniku/features/auth/presentation/pages/sign_in_page.dart';
import 'package:aniku/features/history/data/history_repository.dart';
import 'package:aniku/features/player/data/download_service.dart';
import 'package:aniku/features/settings/data/settings_repository.dart';
import 'package:aniku/features/player/data/offline_anime_cache.dart';
import 'package:aniku/features/player/presentation/pages/player_page.dart';
import 'package:aniku/shared/domain/entities/anime.dart';
import 'package:aniku/shared/domain/entities/episode.dart';
import 'package:aniku/shared/widgets/focusable_card.dart';
import 'package:aniku/shared/widgets/focusable_search_field.dart';
import 'package:aniku/shared/widgets/kaori_icon.dart';
import 'package:aniku/shared/widgets/kaori_image.dart';
import 'package:aniku/shared/widgets/sao_labels.dart';
import 'package:aniku/shared/widgets/sao_panel.dart';
import 'package:api_animeav1_scrapper/api_animeav1_scrapper.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum _EpisodeView { grid, compact, list }

/// Anime detail page (SAO style, compact).
///
/// Layout, top to bottom:
/// 1. FIXED backdrop background (banner, or the cover when there is none)
///    that stays behind the whole scroll — it never scrolls away.
/// 2. Compact header: one toolbar row (back + trailer + list toggles,
///    reusing the space that used to be an empty navbar), a small cover
///    with flush corner tags, colored meta pills/genres and a 3-line
///    collapsible synopsis.
/// 3. Related anime.
/// 4. Sticky episode toolbar: search + sort + view in ONE line.
/// 5. Episodes.
class AnimeDetailPage extends StatefulWidget {
  final String slug;

  const AnimeDetailPage({super.key, required this.slug});

  @override
  State<AnimeDetailPage> createState() => _AnimeDetailPageState();
}

class _AnimeDetailPageState extends State<AnimeDetailPage> {
  final ApiClient _apiClient = ApiClient.shared;
  final HistoryRepository _history = HistoryRepository.instance;
  final TextEditingController _episodeSearchController =
      TextEditingController();

  Anime? _anime;
  List<Episode> _episodes = [];
  List<RelatedAnimeDto> _related = [];
  bool _loading = true;
  String? _error;

  /// True when this sheet came from the offline cache: lists are
  /// blocked (cloud feature), only downloaded data/episodes show.
  bool _offlineDetail = false;
  // Desktop screens have room for the full synopsis; phones collapse it.
  bool _synopsisExpanded = (kIsWeb || !Platform.isAndroid);
  bool _sortDesc = true;
  bool _hideWatched = false;
  // Desktop (Windows etc.) starts in list mode; Android keeps the grid.
  _EpisodeView _view = (kIsWeb || !Platform.isAndroid)
      ? _EpisodeView.list
      : _EpisodeView.grid;

  /// Cloud list state (favorite / watchlist / watched) for this anime.
  final Map<UserListType, bool> _listStates = {};
  StreamSubscription<AppUser?>? _authSub;

  @override
  void initState() {
    super.initState();
    _history.ensureLoaded();
    unawaited(_loadHideWatched());
    // Refresh the list icons when the user logs in / out.
    _authSub = AccountService.instance.onAuthStateChanged.listen((_) {
      if (mounted) {
        setState(() => _listStates.clear());
        _loadListStates();
      }
    });
    _loadData();
  }

  @override
  void dispose() {
    _authSub?.cancel();
    _episodeSearchController.dispose();
    super.dispose();
  }

  Future<void> _loadListStates() async {
    final service = AccountService.instance;
    if (!service.isReady || service.currentUser == null) return;
    for (final type in UserListType.values) {
      final active = await service.inList(widget.slug, type);
      if (mounted) setState(() => _listStates[type] = active);
    }
  }

  /// Episode picker for the (upcoming) downloads: choose episodes,
  /// they will download in order starting from the earliest ones.
  /// UI only for now — the download engine arrives in a later build.
  Future<void> _showDownloadDialog() async {
    final numbers = _episodes.map((e) => e.number).toList()..sort();
    if (numbers.isEmpty) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('Cargando episodios… inténtalo de nuevo.'),
          ),
        );
      return;
    }
    final selected = <int>{if (numbers.isNotEmpty) numbers.first};
    var dialogLang = await SettingsRepository().getPreferredLanguage();
    if (!mounted) return;
    final picked = await showDialog<Set<int>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Descargar episodios'),
          content: SizedBox(
            width: 400,
            height: 380,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Se descargarán en orden, empezando por los '
                  'primeros episodios.',
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    ChoiceChip(
                      label: const Text('Español latino'),
                      selected: dialogLang == 'DUB',
                      onSelected: (_) => setS(() => dialogLang = 'DUB'),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      label: const Text('Japonés subtitulado'),
                      selected: dialogLang == 'SUB',
                      onSelected: (_) => setS(() => dialogLang = 'SUB'),
                    ),
                  ],
                ),
                Row(
                  children: [
                    TextButton(
                      onPressed: () => setS(() => selected.addAll(numbers)),
                      child: const Text('Seleccionar todos'),
                    ),
                    TextButton(
                      onPressed: () => setS(selected.clear),
                      child: const Text('Limpiar'),
                    ),
                  ],
                ),
                Expanded(
                  child: ListView(
                    children: [
                      for (final n in numbers)
                        CheckboxListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text('Episodio $n'),
                          value: selected.contains(n),
                          onChanged: (v) => setS(() {
                            if (v ?? false) {
                              selected.add(n);
                            } else {
                              selected.remove(n);
                            }
                          }),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.pop(ctx, {...selected}),
              child: Text(
                selected.isEmpty
                    ? 'Descargar'
                    : 'Descargar (${selected.length})',
              ),
            ),
          ],
        ),
      ),
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    final sorted = picked.toList()..sort();
    final anime = _anime;
    for (final n in sorted) {
      await DownloadService.instance.enqueue(
        slug: widget.slug,
        title: anime?.title ?? widget.slug,
        episode: n,
        coverUrl: anime?.coverUrl,
        languageType: dialogLang,
      );
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            '${sorted.length} episodio(s) en la cola de descarga '
            '(Ajustes → Descargas).',
          ),
        ),
      );
  }

  /// Toggles one of the user lists. Asks the user to log in first when
  /// there is no session; after a successful login the toggle applies.
  Future<void> _toggleList(UserListType type) async {
    if (_offlineDetail) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('Modo sin conexión: las listas necesitan conexión.'),
          ),
        );
      return;
    }
    final service = AccountService.instance;
    if (!service.isReady || service.currentUser == null) {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => const SignInPage()),
      );
      if (!mounted || service.currentUser == null) return;
    }
    final anime = _anime;
    if (anime == null) return;
    // One-time consent before creating the visible local folders.
    if (await service.localExportConsent() == null) {
      if (!mounted) return;
      final allow = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Guardar copia local'),
          content: Text(
            'Además de tu cuenta, ¿quieres que tus listas se guarden '
            'también en carpetas visibles de este dispositivo?\n\n'
            '${AccountService.localListsPathLabel()}\n'
            'Archivos: Favoritos.json, Vistos.json y Deseados.json. '
            'Puedes borrarlos cuando quieras desde tu explorador de '
            'archivos.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Solo en la nube'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Sí, guardar aquí'),
            ),
          ],
        ),
      );
      await service.setLocalExportConsent(allow ?? false);
      if (!mounted) return;
    }
    // Optimistic UI.
    final target = !(_listStates[type] ?? false);
    setState(() => _listStates[type] = target);
    final newState = await service.toggleInList(
      widget.slug,
      type,
      animeTitle: anime.title,
      animeImage: anime.coverUrl,
    );
    if (mounted) setState(() => _listStates[type] = newState);
    // Honest per-backend notice: if something failed, say where the data
    // DID land and that it will sync everywhere when it recovers.
    final report = service.lastSyncReport;
    if (mounted && report != null && report.hasFailure) {
      final saved = report.savedBackends;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 5),
            content: Text(
              'No se pudo guardar en ${report.failedBackends.join(', ')}. '
              'Tus listas quedaron a salvo en '
              '${saved.isEmpty ? 'este dispositivo' : saved.join(', ')} y '
              'se sincronizarán solas cuando vuelva la conexión.',
            ),
          ),
        );
    }
  }

  Future<void> _loadHideWatched() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getBool('kaori_hide_watched') ?? false;
      if (mounted && v != _hideWatched) setState(() => _hideWatched = v);
    } catch (_) {}
  }

  Future<void> _setHideWatched(bool v) async {
    setState(() => _hideWatched = v);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('kaori_hide_watched', v);
    } catch (_) {}
  }

  List<Episode> get _visibleEpisodes {
    final query = _episodeSearchController.text.trim().toLowerCase();
    final filtered = _episodes.where((e) {
      if (_hideWatched && _history.isWatched(widget.slug, e.number)) {
        return false;
      }
      if (query.isEmpty) return true;
      return '${e.number}'.contains(query);
    }).toList();
    if (_sortDesc) return filtered;
    return filtered.reversed.toList();
  }

  Future<void> _loadData() async {
    setState(() {
      _loading = true;
      _error = null;
      _offlineDetail = false;
    });
    try {
      // One shared detail fetch feeds anime + episodes + related (cached
      // across pages), so opening a prefocused/hovered anime is instant.
      final results = await Future.wait([
        _apiClient.getAnimeDetails(widget.slug),
        _apiClient.getAnimeEpisodes(widget.slug),
        _apiClient.getRelatedAnime(widget.slug),
      ]);
      if (!mounted) return;
      setState(() {
        _anime = results[0] as Anime?;
        _episodes = results[1] as List<Episode>;
        _related = results[2] as List<RelatedAnimeDto>;
        _loading = false;
      });
      final anime = _anime;
      if (anime != null) {
        // Warm the backdrop/cover decodes so the header paints complete.
        unawaited(
          precacheKaoriImage(
            context,
            anime.backdropUrl.isNotEmpty ? anime.backdropUrl : anime.coverUrl,
            memCacheWidth: 1200,
          ),
        );
        unawaited(precacheKaoriImage(context, anime.coverUrl));
      }
      _loadListStates();
    } catch (e) {
      if (!mounted) return;
      // Offline: restore the cached sheet + downloaded episodes.
      final restored = await _tryOfflineFallback();
      if (!mounted || restored) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  /// Builds the detail page from the offline cache (full anime data
  /// captured when its first episode finished downloading) showing
  /// only the downloaded episodes. Returns false when unavailable.
  Future<bool> _tryOfflineFallback() async {
    try {
      await DownloadService.instance.load();
      final cache = OfflineAnimeCache.instance;
      await cache.load();
      final data = cache[widget.slug];
      if (data == null) return false;
      final downloaded =
          DownloadService.instance.allCompleted
              .where((i) => i.slug == widget.slug)
              .map((i) => i.episode)
              .toSet()
              .toList()
            ..sort();
      if (downloaded.isEmpty) return false;
      if (!mounted) return false;
      setState(() {
        _offlineDetail = true;
        _anime = data.toAnime();
        _episodes = downloaded
            .map(
              (n) => Episode(
                id: 0,
                number: n,
                screenshotUrl: data.animeId > 0
                    ? 'https://cdn.animeav1.com/screenshots/'
                          '${data.animeId}/$n.jpg'
                    : null,
              ),
            )
            .toList();
        _related = const [];
        _loading = false;
        _error = null;
      });
      return true;
    } catch (_) {
      return false;
    }
  }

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

    final anime = _anime;
    if (anime == null) {
      return const Center(child: Text('Anime no encontrado'));
    }

    final bgUrl = anime.backdropUrl.isNotEmpty
        ? anime.backdropUrl
        : anime.coverUrl;

    return ListenableBuilder(
      listenable: _history,
      builder: (context, _) => FocusTraversalGroup(
        // Row-major traversal: entering from the toolbar lands on the FIRST
        // episode (top-left), not on the nearest column of the grid.
        policy: OrderedTraversalPolicy(),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // ── Fixed background: banner (or cover) behind EVERYTHING ──
            Positioned.fill(
              child: KaoriImage(
                url: bgUrl,
                placeholderIcon: KaoriIconKind.image,
              ),
            ),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      const Color(0xFF070B1A).withValues(alpha: 0.55),
                      const Color(0xFF070B1A).withValues(alpha: 0.72),
                      const Color(0xFF070B1A).withValues(alpha: 0.94),
                    ],
                    stops: const [0, 0.45, 1],
                  ),
                ),
              ),
            ),
            CustomScrollView(
              slivers: [
                SliverToBoxAdapter(child: _buildHeader(anime)),
                if (_related.isNotEmpty)
                  SliverToBoxAdapter(child: _buildRelatedSection()),
                if (_episodes.isNotEmpty)
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: _StickyToolbarDelegate(
                      child: _buildEpisodeToolbar(),
                    ),
                  ),
                ..._buildEpisodeSlivers(),
                const SliverToBoxAdapter(child: SizedBox(height: 48)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Compact header
  // -------------------------------------------------------------------------

  Widget _buildHeader(Anime anime) {
    final typeInfo = SaoColors.typeInfo(anime.category?.name);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        MediaQuery.paddingOf(context).top + 8,
        16,
        14,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 700;
          final wide900 = constraints.maxWidth >= 900;
          final coverW = wide900
              ? 168.0
              : wide
              ? 140.0
              : 112.0;
          final coverH = wide900
              ? 238.0
              : wide
              ? 198.0
              : 158.0;
          final cover = ClipPath(
            clipper: const ChamferClipper(tr: 10, bl: 8),
            child: SizedBox(
              width: coverW,
              height: coverH,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  KaoriImage(url: anime.coverUrl),
                  Positioned(
                    left: 0,
                    bottom: 0,
                    child: TypeCornerLabel(
                      type: anime.category?.name,
                      fontSize: 8,
                    ),
                  ),
                  Positioned(
                    top: 0,
                    right: 0,
                    child: StatusCornerLabel(
                      status: anime.status.displayName,
                      fontSize: 8,
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 2,
                    child: Container(color: typeInfo.color),
                  ),
                ],
              ),
            ),
          );

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // One toolbar row: back on the left, trailer + list toggles on
              // the right. (The old navbar held only the back icon and
              // wasted the whole row.)
              Row(
                children: [
                  if (Navigator.canPop(context))
                    _SquareIconButton(
                      tooltip: 'Volver',
                      kind: KaoriIconKind.back,
                      onPressed: () => Navigator.pop(context),
                    ),
                  const Spacer(),
                  if (anime.trailer != null && anime.trailer!.isNotEmpty)
                    FilledButton.icon(
                      onPressed: () =>
                          showTrailerDialog(context, anime.trailer!),
                      icon: const KaoriIcon(KaoriIconKind.play, size: 16),
                      label: const Text('Tráiler'),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                      ),
                    ),
                  const SizedBox(width: 6),
                  FilledButton.icon(
                    onPressed: _showDownloadDialog,
                    icon: const Icon(Icons.download, size: 16),
                    label: const Text('Descargar'),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _ListActionButton(
                    kind: KaoriIconKind.heart,
                    color: const Color(0xFFFF5DA2),
                    tooltip: 'Favorito',
                    active: _listStates[UserListType.favorite] ?? false,
                    onPressed: () => _toggleList(UserListType.favorite),
                    dimmed: _offlineDetail,
                  ),
                  const SizedBox(width: 6),
                  _ListActionButton(
                    kind: KaoriIconKind.star,
                    color: const Color(0xFFFFC400),
                    tooltip: 'Deseado (ver más tarde)',
                    active: _listStates[UserListType.watchlist] ?? false,
                    onPressed: () => _toggleList(UserListType.watchlist),
                    dimmed: _offlineDetail,
                  ),
                  const SizedBox(width: 6),
                  _ListActionButton(
                    kind: KaoriIconKind.checkCircle,
                    color: SaoColors.lime,
                    tooltip: 'Visto',
                    active: _listStates[UserListType.watched] ?? false,
                    onPressed: () => _toggleList(UserListType.watched),
                    dimmed: _offlineDetail,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (wide900)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    cover,
                    const SizedBox(width: 18),
                    Expanded(
                      flex: 3,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            anime.title,
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              fontSize: 28,
                              height: 1.15,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 8),
                          _buildMetaPills(anime),
                          const SizedBox(height: 10),
                          _buildSynopsis(anime),
                        ],
                      ),
                    ),
                    const SizedBox(width: 18),
                    Expanded(flex: 2, child: _buildDataColumn(anime)),
                  ],
                )
              else ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    cover,
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            anime.title,
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              fontSize: wide ? 26 : 20,
                              height: 1.15,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 8),
                          _buildMetaPills(anime),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _buildSynopsis(anime),
                if (anime.genres.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  _buildGenresWrap(anime),
                ],
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _buildSynopsis(Anime anime) {
    final synopsis = anime.synopsis;
    if (synopsis == null || synopsis.isEmpty) {
      return const Text(
        'Sin sinopsis disponible',
        style: TextStyle(fontStyle: FontStyle.italic, color: Colors.white70),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          synopsis,
          maxLines: _synopsisExpanded ? null : 3,
          overflow: _synopsisExpanded ? null : TextOverflow.ellipsis,
          style: const TextStyle(
            color: Color(0xE6FFFFFF),
            height: 1.4,
            fontSize: 13.5,
          ),
        ),
        if (synopsis.length > 180)
          GestureDetector(
            onTap: () => setState(() => _synopsisExpanded = !_synopsisExpanded),
            child: Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                _synopsisExpanded ? 'Ver menos' : 'Leer más',
                style: const TextStyle(
                  color: SaoColors.cyan,
                  fontWeight: FontWeight.bold,
                  fontSize: 13.5,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildGenresWrap(Anime anime) {
    return Wrap(
      spacing: 5,
      runSpacing: 5,
      children: [
        for (final genre in anime.genres)
          ClipPath(
            clipper: const ChamferClipper(tr: 6, bl: 5),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              // Genres: cyan background, dark text.
              color: SaoColors.cyan,
              child: Text(
                genre.name,
                style: const TextStyle(
                  fontFamily: 'Rajdhani',
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF00222B),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// Wide-screen right column: anime data + genres, sharing the header
  /// row height with the cover + synopsis columns.
  Widget _buildDataColumn(Anime anime) {
    Widget row(String label, String? value) {
      if (value == null || value.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 7),
        child: RichText(
          text: TextSpan(
            children: [
              TextSpan(
                text: '$label:  ',
                style: TextStyle(
                  color: SaoColors.cyan,
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
              TextSpan(
                text: value,
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SaoSectionHeader('Datos'),
        row('Tipo', anime.category?.name),
        row('Estado', anime.status.displayName),
        row('Año', anime.year),
        row('Temporada', anime.season),
        row(
          'Episodios',
          anime.episodesCount > 0 ? '${anime.episodesCount}' : null,
        ),
        row(
          'Puntuación',
          anime.score != null
              ? '${anime.score!.toStringAsFixed(2)}${anime.votes != null ? " (${anime.votes})" : ""}'
              : null,
        ),
        if (anime.genres.isNotEmpty) ...[
          const SizedBox(height: 6),
          const _SaoSectionHeader('Géneros'),
          _buildGenresWrap(anime),
        ],
      ],
    );
  }

  Widget _buildMetaPills(Anime anime) {
    final statusInfo = SaoColors.statusInfo(anime.status.displayName);
    final typeInfo = SaoColors.typeInfo(anime.category?.name);
    final seasonColor = SaoColors.seasonColor(anime.season);
    final seasonOnColor = anime.season?.toLowerCase() == 'invierno'
        ? Colors.white
        : const Color(0xFF1A1400);
    return Wrap(
      spacing: 5,
      runSpacing: 5,
      children: [
        if (anime.score != null)
          _ColorPill(
            leading: const KaoriIcon(
              KaoriIconKind.star,
              size: 13,
              color: Color(0xFFFFC400),
            ),
            text:
                '${anime.score!.toStringAsFixed(2)}'
                '${anime.votes != null ? " (${anime.votes})" : ""}',
            background: const Color(0xFF131B33),
            onColor: Colors.white,
          ),
        _ColorPill(
          text: anime.status.displayName,
          background: statusInfo.color,
          onColor: statusInfo.onColor,
        ),
        if (anime.category != null)
          _ColorPill(
            text: anime.category!.name,
            background: typeInfo.color,
            onColor: typeInfo.onColor,
          ),
        if (anime.year != null)
          _ColorPill(
            text: anime.year!,
            background: const Color(0xFF131B33),
            onColor: Colors.white,
          ),
        if (anime.season != null)
          _ColorPill(
            text: 'Temporada ${anime.season}',
            background: seasonColor,
            onColor: seasonOnColor,
          ),
        _ColorPill(
          text: '${anime.episodesCount} episodios',
          background: const Color(0xFF131B33),
          onColor: Colors.white,
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Related (now ABOVE the episodes, compact horizontal cards)
  // -------------------------------------------------------------------------

  Widget _buildRelatedSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SaoSectionHeader('Relacionados'),
        SizedBox(
          height: 146,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: _related.length,
            itemBuilder: (context, index) {
              final item = _related[index];
              return _RelatedTimelineCard(
                data: item,
                showLine: index < _related.length - 1,
                onFocus: () => _apiClient.prefetchDetail(item.slug),
                onTap: () =>
                    Navigator.pushNamed(context, '/anime/${item.slug}'),
              );
            },
          ),
        ),
        const SizedBox(height: 6),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Episodes: sticky one-line toolbar + content per view mode
  // -------------------------------------------------------------------------

  Widget _buildEpisodeToolbar() {
    return Row(
      children: [
        Expanded(
          child: FocusableSearchField(
            controller: _episodeSearchController,
            hintText: 'N.º de episodio…',
            keyboardType: TextInputType.number,
            onChanged: (_) => setState(() {}),
            suffixIcon: _episodeSearchController.text.isEmpty
                ? null
                : IconButton(
                    icon: const KaoriIcon(KaoriIconKind.close, size: 16),
                    onPressed: () {
                      _episodeSearchController.clear();
                      setState(() {});
                    },
                  ),
          ),
        ),
        const SizedBox(width: 6),
        _SquareIconButton(
          tooltip: _hideWatched ? 'Mostrar vistos' : 'Ocultar vistos',
          kind: KaoriIconKind.eye,
          active: _hideWatched,
          onPressed: () => unawaited(_setHideWatched(!_hideWatched)),
        ),
        const SizedBox(width: 6),
        _SquareIconButton(
          tooltip: _sortDesc ? 'Más recientes primero' : 'Más antiguos primero',
          kind: _sortDesc ? KaoriIconKind.sortDown : KaoriIconKind.sortUp,
          onPressed: () => setState(() => _sortDesc = !_sortDesc),
        ),
        const SizedBox(width: 6),
        _EpisodeViewSelector(
          view: _view,
          onChanged: (v) => setState(() => _view = v),
        ),
      ],
    );
  }

  List<Widget> _buildEpisodeSlivers() {
    final episodes = _visibleEpisodes;
    if (episodes.isEmpty) {
      return const [
        SliverToBoxAdapter(
          child: Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text('No se encontraron episodios'),
            ),
          ),
        ),
      ];
    }

    return [
      SliverConstrainedCrossAxis(
        maxExtent: 1600,
        sliver: SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: _buildEpisodeList(episodes),
        ),
      ),
    ];
  }

  /// When this episode was downloaded in BOTH languages, ask which
  /// one to play; with a single version, return it directly.
  Future<DownloadItem?> _pickDownloadedVersion(int episodeNumber) async {
    final byLang = <String, DownloadItem>{};
    for (final i in DownloadService.instance.allCompleted) {
      if (i.slug == widget.slug && i.episode == episodeNumber) {
        byLang.putIfAbsent(i.languageType, () => i);
      }
    }
    if (byLang.isEmpty) return null;
    if (byLang.length == 1) return byLang.values.first;
    if (!mounted) return byLang.values.first;
    return showDialog<DownloadItem>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Episodio $episodeNumber · Elige el idioma'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final item in byLang.values)
              ListTile(
                leading: const Icon(Icons.download_done),
                title: Text(
                  item.languageType == 'DUB'
                      ? 'Español latino'
                      : 'Japonés subtitulado',
                ),
                subtitle: Text(item.filePath?.split('/').last ?? ''),
                onTap: () => Navigator.pop(ctx, item),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
        ],
      ),
    );
  }

  Future<void> _openEpisode(Episode episode) async {
    final anime = _anime;
    if (anime != null) {
      _history.markWatched(
        animeSlug: widget.slug,
        animeTitle: anime.title,
        coverUrl: anime.coverUrl,
        episodeNumber: episode.number,
      );
    }
    // Downloaded episode: play the local file in the SAME player
    // (same orientation/fullscreen rules as streamed playback).
    final downloaded = await _pickDownloadedVersion(episode.number);
    if (!mounted) return;
    if (downloaded?.filePath != null) {
      unawaited(
        Navigator.push<void>(
          context,
          MaterialPageRoute<void>(
            builder: (_) => PlayerPage(
              slug: widget.slug,
              episodeNumber: episode.number,
              filePath: downloaded!.filePath,
              offlineTitle: anime?.title ?? widget.slug,
              offlineCoverUrl: anime?.coverUrl ?? downloaded.coverUrl,
              offlineLanguage: downloaded.languageType,
            ),
          ),
        ),
      );
      return;
    }
    Navigator.pushNamed(
      context,
      '/anime/${widget.slug}/episode/${episode.number}',
    );
  }

  /// Long-press toggle: adds the episode to the history if absent, removes it
  /// if already watched (mirrors how the history page behaves).
  void _toggleHistoryEpisode(Episode episode) {
    if (_history.isWatched(widget.slug, episode.number)) {
      _history.removeEpisode(widget.slug, episode.number);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('Episodio eliminado del historial'),
            duration: Duration(seconds: 2),
          ),
        );
    } else {
      final anime = _anime;
      if (anime != null) {
        _history.markWatched(
          animeSlug: widget.slug,
          animeTitle: anime.title,
          coverUrl: anime.coverUrl,
          episodeNumber: episode.number,
        );
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('Episodio agregado al historial'),
            duration: Duration(seconds: 2),
          ),
        );
    }
  }

  Widget _buildEpisodeList(List<Episode> episodes) {
    if (_view == _EpisodeView.list) {
      return SliverList.separated(
        itemCount: episodes.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, index) => _EpisodeRow(
          episode: episodes[index],
          watched: _history.isWatched(widget.slug, episodes[index].number),
          onTap: () => _openEpisode(episodes[index]),
          onLongPress: () => _toggleHistoryEpisode(episodes[index]),
        ),
      );
    }

    final compact = _view == _EpisodeView.compact;
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final columns = compact
            ? (constraints.crossAxisExtent / 150).floor().clamp(3, 12)
            : (constraints.crossAxisExtent / 240).floor().clamp(2, 8);
        return SliverGrid(
          delegate: SliverChildBuilderDelegate((context, index) {
            final episode = episodes[index];
            final watched = _history.isWatched(widget.slug, episode.number);
            return compact
                ? _CompactEpisodeCard(
                    episode: episode,
                    watched: watched,
                    onTap: () => _openEpisode(episode),
                    onLongPress: () => _toggleHistoryEpisode(episode),
                  )
                : _EpisodeCard(
                    episode: episode,
                    watched: watched,
                    onTap: () => _openEpisode(episode),
                    onLongPress: () => _toggleHistoryEpisode(episode),
                  );
          }, childCount: episodes.length),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            childAspectRatio: 16 / 9,
            crossAxisSpacing: 8,
            mainAxisSpacing: 8,
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Small SAO widgets
// ---------------------------------------------------------------------------

class _SaoSectionHeader extends StatelessWidget {
  final String title;

  const _SaoSectionHeader(this.title);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 4, height: 18, color: SaoColors.cyan),
          const SizedBox(width: 8),
          Text(
            title.toUpperCase(),
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

/// Angular square icon button used across the detail toolbar.
class _SquareIconButton extends StatelessWidget {
  final KaoriIconKind kind;
  final String tooltip;
  final VoidCallback onPressed;
  final bool active;

  const _SquareIconButton({
    required this.kind,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: FocusableCard(
        borderRadius: BorderRadius.circular(2),
        onTap: onPressed,
        child: Container(
          width: 34,
          height: 34,
          color: Colors.black.withValues(alpha: 0.45),
          alignment: Alignment.center,
          child: KaoriIcon(
            kind,
            size: 19,
            color: active ? SaoColors.cyan : Colors.white,
          ),
        ),
      ),
    );
  }
}

/// Colored meta pill (status/type/season get their SAO color; year/score
/// stay neutral dark).
class _ColorPill extends StatelessWidget {
  final String text;
  final Color background;
  final Color onColor;
  final Widget? leading;

  const _ColorPill({
    required this.text,
    required this.background,
    required this.onColor,
    this.leading,
  });

  @override
  Widget build(BuildContext context) {
    // Chamfered pill, same cut-corner language as the cover tags.
    return ClipPath(
      clipper: const ChamferClipper(tr: 6, bl: 5),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        color: background,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: 4)],
            Text(
              text,
              style: TextStyle(
                fontFamily: 'Rajdhani',
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.3,
                color: onColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StickyToolbarDelegate extends SliverPersistentHeaderDelegate {
  final Widget child;

  _StickyToolbarDelegate({required this.child});

  @override
  double get minExtent => 58;

  @override
  double get maxExtent => 58;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    // No background band: only the search field and buttons show.
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 7, 16, 7),
      child: child,
    );
  }

  @override
  bool shouldRebuild(covariant _StickyToolbarDelegate old) =>
      old.child != child;
}

// ---------------------------------------------------------------------------
// Episode view selector
// ---------------------------------------------------------------------------

class _EpisodeViewSelector extends StatelessWidget {
  final _EpisodeView view;
  final ValueChanged<_EpisodeView> onChanged;

  const _EpisodeViewSelector({required this.view, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final views = [
      (_EpisodeView.grid, KaoriIconKind.grid),
      (_EpisodeView.compact, KaoriIconKind.compactGrid),
      (_EpisodeView.list, KaoriIconKind.list),
    ];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (mode, kind) in views)
          FocusableCard(
            borderRadius: BorderRadius.circular(2),
            onTap: () => onChanged(mode),
            child: Container(
              width: 34,
              height: 34,
              color: view == mode ? SaoColors.cyan : const Color(0xFF131B33),
              alignment: Alignment.center,
              child: KaoriIcon(
                kind,
                size: 18,
                color: view == mode ? const Color(0xFF00222B) : Colors.white70,
              ),
            ),
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Episode cards: EP label flush bottom-left (cyan → lime when watched) and
// a lime "VISTO" text tag flush top-right (no icon).
// ---------------------------------------------------------------------------

class _ThumbStack extends StatelessWidget {
  final Episode episode;
  final bool watched;
  final double fontSize;

  const _ThumbStack({
    required this.episode,
    required this.watched,
    this.fontSize = 10,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        KaoriImage(
          url: episode.screenshotUrl,
          placeholderIcon: KaoriIconKind.play,
        ),
        Positioned(
          left: 0,
          bottom: 0,
          child: CornerLabel(
            text: 'EP. ${episode.number}',
            color: watched ? SaoColors.lime : SaoColors.cyan,
            onColor: const Color(0xFF06222B),
            fontSize: fontSize,
          ),
        ),
        if (watched)
          Positioned(
            top: 0,
            right: 0,
            child: WatchedCornerLabel(fontSize: fontSize),
          ),
      ],
    );
  }
}

class _EpisodeCard extends StatelessWidget {
  final Episode episode;
  final bool watched;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _EpisodeCard({
    required this.episode,
    required this.watched,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    return FocusableCard(
      onTap: onTap,
      onLongPress: onLongPress,
      chamfer: 10,
      child: _ThumbStack(episode: episode, watched: watched),
    );
  }
}

class _CompactEpisodeCard extends StatelessWidget {
  final Episode episode;
  final bool watched;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _CompactEpisodeCard({
    required this.episode,
    required this.watched,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    return FocusableCard(
      onTap: onTap,
      onLongPress: onLongPress,
      chamfer: 10,
      child: _ThumbStack(episode: episode, watched: watched, fontSize: 9),
    );
  }
}

class _EpisodeRow extends StatelessWidget {
  final Episode episode;
  final bool watched;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _EpisodeRow({
    required this.episode,
    required this.watched,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    return FocusableCard(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(2),
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xE60D1428),
          border: Border(
            left: BorderSide(
              color: watched ? SaoColors.lime : SaoColors.cyan,
              width: 2,
            ),
          ),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 150,
              height: 84,
              child: _ThumbStack(episode: episode, watched: watched),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    'Episodio ${episode.number}',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      if (watched) ...[
                        const KaoriIcon(
                          KaoriIconKind.checkCircle,
                          size: 14,
                          color: SaoColors.lime,
                        ),
                        const SizedBox(width: 4),
                      ],
                      Text(
                        watched ? 'Visto' : 'Ver episodio',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: watched ? SaoColors.lime : SaoColors.cyan,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.only(right: 10),
              child: KaoriIcon(KaoriIconKind.chevronRight, size: 20),
            ),
          ],
        ),
      ),
    );
  }
}

/// Related-anime timeline card (the classic layout): the year badge sits
/// ON a horizontal timeline line, and the card hangs below it.
class _RelatedTimelineCard extends StatelessWidget {
  final RelatedAnimeDto data;
  final bool showLine;
  final VoidCallback onTap;
  final VoidCallback onFocus;

  const _RelatedTimelineCard({
    required this.data,
    required this.showLine,
    required this.onTap,
    required this.onFocus,
  });

  @override
  Widget build(BuildContext context) {
    final typeInfo = SaoColors.typeInfo(data.type);
    return SizedBox(
      width: 260,
      child: Padding(
        padding: const EdgeInsets.only(right: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Timeline: year badge on a horizontal line (hidden on last).
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0D1428),
                    border: Border.all(
                      color: SaoColors.cyan.withValues(alpha: 0.6),
                    ),
                  ),
                  child: Text(
                    data.year ?? '—',
                    style: const TextStyle(
                      fontFamily: 'Rajdhani',
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: SaoColors.cyan,
                    ),
                  ),
                ),
                if (showLine)
                  Expanded(
                    child: Container(
                      height: 1,
                      color: SaoColors.cyan.withValues(alpha: 0.35),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            FocusableCard(
              chamfer: 10,
              onTap: onTap,
              onFocusChanged: (focused) {
                if (focused) onFocus();
              },
              child: Container(
                color: const Color(0xFF0D1428),
                padding: const EdgeInsets.all(8),
                child: Row(
                  children: [
                    ClipPath(
                      clipper: const ChamferClipper(tr: 6, bl: 5),
                      child: SizedBox(
                        width: 54,
                        height: 76,
                        child: KaoriImage(url: data.coverUrl),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            data.title,
                            style: const TextStyle(
                              fontFamily: 'Rajdhani',
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (data.type != null && data.type!.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 3),
                              child: Text(
                                typeInfo.label,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.5,
                                  color: typeInfo.color,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Angular square toggle for the user lists (favorite / watchlist /
/// watched). Fills with its color when active.
class _ListActionButton extends StatelessWidget {
  final KaoriIconKind kind;
  final Color color;
  final String tooltip;
  final bool active;
  final VoidCallback onPressed;

  /// Offline detail: lists are cloud-only, so the button dims.
  final bool dimmed;

  const _ListActionButton({
    required this.kind,
    required this.color,
    required this.tooltip,
    required this.active,
    required this.onPressed,
    this.dimmed = false,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Opacity(
        opacity: dimmed ? 0.4 : 1,
        child: FocusableCard(
          borderRadius: BorderRadius.circular(2),
          onTap: onPressed,
          child: Container(
            width: 34,
            height: 34,
            color: active
                ? color.withValues(alpha: 0.28)
                : Colors.black.withValues(alpha: 0.45),
            alignment: Alignment.center,
            child: KaoriIcon(
              kind,
              size: 20,
              color: active ? color : Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}
