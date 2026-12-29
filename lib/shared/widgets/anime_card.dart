import 'package:flutter/material.dart';

import 'package:aniku/core/account/account_service.dart';
import 'package:aniku/shared/widgets/focusable_card.dart';
import 'package:aniku/shared/widgets/kaori_icon.dart';
import 'package:aniku/shared/widgets/kaori_image.dart';
import 'package:aniku/shared/widgets/sao_labels.dart';

/// Catalog-style anime card (game-menu style).
///
/// - The cover fills the whole card at its natural portrait proportion
///   (grids size the card so the poster shows complete, not zoomed).
/// - Chamfered corners (cut top-right/bottom-left), like cinematic game
///   menus — no rounded corners, no plain rectangle.
/// - NO full border: only a hairline along the BOTTOM edge in the type
///   color (Película red, TV cyan, Especial orange, OVA pink, ONA purple).
/// - The title lives INSIDE the cover (bottom, over a gradient, above the
///   corner tags) — the compact look.
/// - Type tag flush with the bottom-left corner; status tag flush with
///   the bottom-right corner (Emisión lime, Finalizado light grey).
/// - User-list marks (favorite / watchlist / watched) are small angular
///   chips at the top-right, drawn with [KaoriIcon].
/// - On focus/hover (desktop/TV), a dark overlay shows the synopsis.
class AnimeCard extends StatefulWidget {
  final String? imageUrl;
  final String title;
  final String? type;

  /// Airing status text/slug ("En emisión", "emision", "Finalizado"...).
  /// Null hides the status corner tag.
  final String? status;

  /// Synopsis shown in the focus/hover overlay (optional).
  final String? synopsis;

  /// Lists the current user has this anime in (null/empty = no badges).
  final Set<UserListType>? lists;

  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// Fired when the card gains/loses focus (hover counts as focus).
  final ValueChanged<bool>? onFocusChanged;

  const AnimeCard({
    super.key,
    required this.imageUrl,
    required this.title,
    this.type,
    this.status,
    this.synopsis,
    this.lists,
    required this.onTap,
    this.onLongPress,
    this.onFocusChanged,
  });

  @override
  State<AnimeCard> createState() => _AnimeCardState();
}

class _AnimeCardState extends State<AnimeCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final hasOverlay = widget.synopsis != null && widget.synopsis!.isNotEmpty;
    final accent = SaoColors.typeColor(widget.type);
    return FocusableCard(
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      chamfer: 16,
      onFocusChanged: (focused) {
        setState(() => _focused = focused);
        widget.onFocusChanged?.call(focused);
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          KaoriImage(url: widget.imageUrl),
          if (!(_focused && hasOverlay))
            _buildCompactLayout(accent)
          else
            _buildHoverOverlay(context),
          // Bottom hairline in the type color (the ONLY border line).
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 2,
            child: Container(color: accent),
          ),
        ],
      ),
    );
  }

  /// Title inside the cover: gradient + title above the corner tags.
  Widget _buildCompactLayout(Color accent) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.transparent, Color(0xBF000000)],
              stops: [0.42, 1],
            ),
          ),
        ),
        // Type: flush bottom-left. Status: flush TOP-right (under the
        // user-list badges when there are any).
        Positioned(
          left: 0,
          bottom: 0,
          child: TypeCornerLabel(type: widget.type),
        ),
        Positioned(
          top: 0,
          right: 0,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (widget.lists != null && widget.lists!.isNotEmpty) _badges(),
              StatusCornerLabel(status: widget.status),
            ],
          ),
        ),
        // Title inside the cover, just above the corner tags.
        Positioned(
          left: 6,
          right: 6,
          bottom: 19,
          child: Text(
            widget.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontFamily: 'Rajdhani',
              color: Colors.white,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              height: 1.15,
              shadows: [Shadow(color: Colors.black, blurRadius: 6)],
            ),
          ),
        ),
      ],
    );
  }

  /// Focus/hover overlay: dark veil with type, title and synopsis.
  Widget _buildHoverOverlay(BuildContext context) {
    final typeInfo = SaoColors.typeInfo(widget.type);
    return Container(
      color: Colors.black.withValues(alpha: 0.86),
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          CornerLabel(
            text: typeInfo.label,
            color: typeInfo.color,
            onColor: typeInfo.onColor,
          ),
          const SizedBox(height: 5),
          Text(
            widget.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontFamily: 'Rajdhani',
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w700,
              height: 1.2,
            ),
          ),
          if (widget.synopsis != null && widget.synopsis!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              widget.synopsis!,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.88),
                fontSize: 10.5,
                height: 1.35,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _badges() {
    void add(
      List<Widget> widgets,
      UserListType type,
      KaoriIconKind kind,
      Color color,
    ) {
      if (widget.lists!.contains(type)) {
        widgets.add(
          Container(
            width: 18,
            height: 18,
            color: Colors.black.withValues(alpha: 0.68),
            alignment: Alignment.center,
            child: KaoriIcon(kind, size: 11, color: color),
          ),
        );
        widgets.add(const SizedBox(width: 3));
      }
    }

    final widgets = <Widget>[];
    add(
      widgets,
      UserListType.favorite,
      KaoriIconKind.heart,
      const Color(0xFFFF5DA2),
    );
    add(
      widgets,
      UserListType.watchlist,
      KaoriIconKind.star,
      const Color(0xFFFFC400),
    );
    add(
      widgets,
      UserListType.watched,
      KaoriIconKind.checkCircle,
      SaoColors.lime,
    );
    // Drop the trailing gap: the last chip sits flush on the corner.
    if (widgets.isNotEmpty) widgets.removeLast();
    return Row(mainAxisSize: MainAxisSize.min, children: widgets);
  }
}
