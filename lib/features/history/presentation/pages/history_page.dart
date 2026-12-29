import 'package:flutter/material.dart';

import 'package:aniku/features/history/data/history_repository.dart';
import 'package:aniku/shared/widgets/focusable_card.dart';
import 'package:aniku/shared/widgets/kaori_icon.dart';
import 'package:aniku/shared/widgets/kaori_image.dart';
import 'package:aniku/shared/widgets/sao_labels.dart';

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  final HistoryRepository _history = HistoryRepository.instance;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _history.ensureLoaded().then((_) {
      if (mounted) setState(() => _ready = true);
    });
  }

  void _openAnime(String slug) {
    Navigator.pushNamed(context, '/anime/$slug');
  }

  void _openEpisode(String slug, int number) {
    Navigator.pushNamed(context, '/anime/$slug/episode/$number');
  }

  Future<void> _confirmRemoveAnime(String slug) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Eliminar historial del anime'),
        content: const Text(
          'Se borrarán todos los episodios vistos de este anime del historial. '
          'Esta acción no se puede deshacer.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _history.removeAnime(slug);
    }
  }

  Future<void> _confirmClearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Borrar historial'),
        content: const Text(
          'Se eliminarán todos los episodios vistos. Esta acción no se puede deshacer.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Borrar todo'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _history.clearAll();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Historial'),
        actions: [
          if (_ready && _history.entries.isNotEmpty)
            IconButton(
              tooltip: 'Borrar todo',
              icon: const KaoriIcon(KaoriIconKind.trash, size: 22),
              onPressed: _confirmClearAll,
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: ListenableBuilder(
        listenable: _history,
        builder: (context, _) {
          if (!_ready) {
            return const Center(child: CircularProgressIndicator());
          }
          final groups = _history.groupedByAnime;
          if (groups.isEmpty) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  KaoriIcon(
                    KaoriIconKind.historyClock,
                    size: 56,
                    color: Theme.of(context).colorScheme.outline,
                  ),
                  const SizedBox(height: 12),
                  const Text('Aún no has visto ningún episodio'),
                ],
              ),
            );
          }
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1000),
              child: ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: groups.length,
                itemBuilder: (context, index) {
                  final group = groups[index];
                  return _HistoryAnimeTile(
                    title: group.title,
                    coverUrl: group.coverUrl,
                    episodes: group.episodes,
                    onOpenAnime: () => _openAnime(group.slug),
                    onOpenEpisode: (number) => _openEpisode(group.slug, number),
                    onRemoveEpisode: (number) =>
                        _history.removeEpisode(group.slug, number),
                    onRemoveAnime: () => _confirmRemoveAnime(group.slug),
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }
}

class _HistoryAnimeTile extends StatelessWidget {
  final String title;
  final String? coverUrl;
  final List<HistoryEntry> episodes;
  final VoidCallback onOpenAnime;
  final ValueChanged<int> onOpenEpisode;
  final ValueChanged<int> onRemoveEpisode;
  final VoidCallback onRemoveAnime;

  const _HistoryAnimeTile({
    required this.title,
    required this.coverUrl,
    required this.episodes,
    required this.onOpenAnime,
    required this.onOpenEpisode,
    required this.onRemoveEpisode,
    required this.onRemoveAnime,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final newest = episodes.first.watchedAt;
    final dateLabel = 'Última vez: ${_formatDate(newest)}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: FocusableCard(
                  borderRadius: BorderRadius.circular(2),
                  onTap: onOpenAnime,
                  child: Container(
                    decoration: const BoxDecoration(
                      color: Color(0xFF0D1428),
                      border: Border(
                        left: BorderSide(color: SaoColors.cyan, width: 2),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 48,
                            height: 68,
                            child: KaoriImage(url: coverUrl),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  title,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '${episodes.length} '
                                  '${episodes.length == 1 ? 'episodio visto' : 'episodios vistos'}'
                                  ' · $dateLabel',
                                  style: theme.textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                          const KaoriIcon(KaoriIconKind.chevronRight, size: 22),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              FocusableCard(
                onTap: onRemoveAnime,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
                  child: Tooltip(
                    message: 'Eliminar historial del anime',
                    child: KaoriIcon(
                      KaoriIconKind.trash,
                      size: 22,
                      color: theme.colorScheme.error,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final episode in episodes)
                FocusableCard(
                  borderRadius: BorderRadius.circular(2),
                  onTap: () => onOpenEpisode(episode.episodeNumber),
                  onLongPress: () => onRemoveEpisode(episode.episodeNumber),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    color: const Color(0xFF0D1428),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const KaoriIcon(
                          KaoriIconKind.checkCircle,
                          size: 14,
                          color: SaoColors.lime,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Ep. ${episode.episodeNumber}',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: SaoColors.lime,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: onRemoveAnime,
              icon: const KaoriIcon(KaoriIconKind.trash, size: 16),
              label: const Text('Eliminar historial del anime'),
            ),
          ),
        ],
      ),
    );
  }

  String _formatDate(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(date.year, date.month, date.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) {
      final h = date.hour.toString().padLeft(2, '0');
      final m = date.minute.toString().padLeft(2, '0');
      return 'hoy $h:$m';
    }
    if (diff == 1) return 'ayer';
    return '${date.day}/${date.month}/${date.year}';
  }
}
