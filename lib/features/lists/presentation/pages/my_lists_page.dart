import 'dart:async';

import 'package:flutter/material.dart';

import 'package:aniku/app/route_observer.dart';
import 'package:aniku/core/account/account_service.dart';
import 'package:aniku/features/auth/presentation/pages/sign_in_page.dart';
import 'package:aniku/shared/widgets/anime_card.dart';
import 'package:aniku/shared/widgets/kaori_icon.dart';


/// Screen showing the signed-in user's cloud lists:
/// Favoritos (heart), Deseados (star) and Vistos (check).
class MyListsPage extends StatefulWidget {
  const MyListsPage({super.key});

  @override
  State<MyListsPage> createState() => _MyListsPageState();
}

class _MyListsPageState extends State<MyListsPage>
    with RouteAware, WidgetsBindingObserver {
  UserListType _tab = UserListType.favorite;

  /// Cache per tab: loaded lazily, kept across tab switches.
  final Map<UserListType, List<Map<String, dynamic>>?> _cache = {};
  final Map<UserListType, bool> _loading = {};

  StreamSubscription<AppUser?>? _authSub;

  @override
  void initState() {
    super.initState();
    _authSub = AccountService.instance.onAuthStateChanged.listen((_) {
      if (!mounted) return;
      setState(() => _cache.clear());
      _load(_tab);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) {
      appRouteObserver.subscribe(this, route);
    }
  }

  @override
  void dispose() {
    appRouteObserver.unsubscribe(this);
    _authSub?.cancel();
    super.dispose();
  }

  /// Refresh when the user comes back from an anime detail page.
  @override
  void didPopNext() {
    if (mounted) _load(_tab);
  }

  Future<void> _load(UserListType type) async {
    if (_loading[type] == true) return;
    _loading[type] = true;
    final items = await AccountService.instance.getUserList(type);
    if (!mounted) return;
    _loading[type] = false;
    setState(() => _cache[type] = items);
  }

  void _selectTab(UserListType type) {
    setState(() => _tab = type);
    if (_cache[type] == null) _load(type);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Mis listas')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: SegmentedButton<UserListType>(
              segments: [
                for (final tab in _tabs)
                  ButtonSegment(
                    value: tab.type,
                    icon: KaoriIcon(tab.icon, size: 18, color: tab.color),
                    label: Text(tab.label),
                  ),
              ],
              selected: {_tab},
              onSelectionChanged: (selection) => _selectTab(selection.first),
              showSelectedIcon: false,
            ),
          ),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
    final service = AccountService.instance;
    if (!service.isReady || service.currentUser == null) {
      return _CenteredState(
        icon: KaoriIconKind.login,
        title: 'Inicia sesión para ver tus listas',
        subtitle: 'Tus favoritos, deseados y vistos se guardan en tu cuenta.',
        actionLabel: 'Iniciar sesión / Registrarse',
        onAction: () async {
          await Navigator.push(
            context,
            MaterialPageRoute<void>(builder: (_) => const SignInPage()),
          );
          if (mounted) _load(_tab);
        },
      );
    }

    final items = _cache[_tab];
    if (items == null) {
      // First load.
      WidgetsBinding.instance.addPostFrameCallback((_) => _load(_tab));
      return const Center(child: CircularProgressIndicator());
    }
    if (items.isEmpty) {
      final tab = _tabData(_tab);
      return _CenteredState(
        icon: tab.icon,
        title: 'Aún no tienes ${tab.label.toLowerCase()}',
        subtitle:
            'Toca el ${tab.iconHint} en la ficha de un anime para '
            'guardarlo aquí.',
      );
    }
    return _buildGrid(items);
  }

  Widget _buildGrid(List<Map<String, dynamic>> items) {
    return RefreshIndicator(
      onRefresh: () => _load(_tab),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final columns = (constraints.maxWidth / 200).floor().clamp(2, 10);
          return GridView.builder(
            padding: const EdgeInsets.all(16),
            physics: const AlwaysScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              childAspectRatio: 0.70,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
            ),
            itemCount: items.length,
            itemBuilder: (context, index) {
              final row = items[index];
              final slug = row['anime_slug'] as String? ?? '';
              final title = row['anime_title'] as String? ?? '';
              final image = row['anime_image'] as String?;
              return AnimeCard(
                imageUrl: image,
                title: title,
                onTap: () => Navigator.pushNamed(context, '/anime/$slug'),
              );
            },
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Tab metadata
// ---------------------------------------------------------------------------

class _TabData {
  final UserListType type;
  final String label;
  final KaoriIconKind icon;
  final Color color;
  final String iconHint;

  const _TabData(this.type, this.label, this.icon, this.color, this.iconHint);
}

const List<_TabData> _tabs = [
  _TabData(
    UserListType.favorite,
    'Favoritos',
    KaoriIconKind.heart,
    Colors.redAccent,
    'corazón',
  ),
  _TabData(
    UserListType.watchlist,
    'Deseados',
    KaoriIconKind.star,
    Colors.amber,
    'estrella',
  ),
  _TabData(
    UserListType.watched,
    'Vistos',
    KaoriIconKind.checkCircle,
    Colors.lightBlueAccent,
    'visto',
  ),
];

_TabData _tabData(UserListType type) => _tabs.firstWhere((t) => t.type == type);

// ---------------------------------------------------------------------------
// Small widgets
// ---------------------------------------------------------------------------

class _CenteredState extends StatelessWidget {
  final KaoriIconKind icon;
  final String title;
  final String subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  const _CenteredState({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            KaoriIcon(icon, size: 64, color: scheme.primary),
            const SizedBox(height: 16),
            Text(
              title,
              style: Theme.of(context).textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              subtitle,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
            if (actionLabel != null) ...[
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: onAction,
                icon: const KaoriIcon(KaoriIconKind.login, size: 16),
                label: Text(actionLabel!),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
