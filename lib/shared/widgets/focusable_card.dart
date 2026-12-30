import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'sao_panel.dart';

/// Cards and tiles that must be reachable with a D-pad/arrow keys (TV) and
/// show a clear focus ring when selected.
///
/// [FocusableCard] makes any child focusable + clickable and draws a
/// border ring around it while it has focus. It replaces `GestureDetector`
/// wrappers (which are not focusable) so Android TV / Google TV navigation
/// works out of the box.
class FocusableCard extends StatefulWidget {
  const FocusableCard({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.borderRadius,
    this.focusable = true,
    this.onFocusChanged,
    this.chamfer = 0,
    this.autofocus = false,
  });

  final Widget child;
  final VoidCallback? onTap;

  /// Held activation (touch long-press, or holding the controller's confirm
  /// button until key repeat kicks in). Used e.g. to un-mark a watched
  /// episode without opening it.
  final VoidCallback? onLongPress;

  /// Corner radius of the ring and of the tap highlight.
  final BorderRadius? borderRadius;

  /// Disabled cards (e.g. "no next episode") stay non-focusable.
  final bool focusable;

  /// Fired whenever the card gains or loses focus (keyboard/TV navigation,
  /// or mouse hover, which also grants focus). Lets parents pause timers or
  /// show overlays while a card is selected.
  final ValueChanged<bool>? onFocusChanged;

  /// When > 0, the card is clipped with chamfered top-right/bottom-left
  /// corners (game-menu panels) and the focus ring follows the chamfer
  /// instead of a rectangle.
  final double chamfer;

  /// Grab focus as soon as the card is mounted (TV entry points: first
  /// profile, primary actions) so the D-pad works from the first press.
  final bool autofocus;

  @override
  State<FocusableCard> createState() => _FocusableCardState();
}

class _FocusableCardState extends State<FocusableCard> {
  final FocusNode _node = FocusNode(debugLabel: 'focusable-card');

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  /// Controller face buttons (and D-pad center / Enter) activate the card,
  /// like tapping it. This is deterministic even when the platform does not
  /// map gamepad keys to button activation on its own.
  ///
  /// Holding the button (key repeat) triggers [onLongPress], mirroring a
  /// touch long-press so TV remotes can reach it too.
  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final isActionKey =
        key == LogicalKeyboardKey.gameButtonA ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.space;
    if (!isActionKey) return KeyEventResult.ignored;
    if (event is KeyRepeatEvent) {
      widget.onLongPress?.call();
    } else {
      widget.onTap?.call();
    }
    return KeyEventResult.handled;
  }

  void _setFocused(bool focused) {
    widget.onFocusChanged?.call(focused);
  }

  /// True while the focus was granted by the mouse hovering the card. When
  /// the mouse leaves, that focus is released again; D-pad/arrow focus (which
  /// arrives from focus traversal, not from [onEnter]) is never taken away.
  bool _focusedByHover = false;

  /// Every radius in the app is clamped to the sharp SAO maximum (3px):
  /// legacy call sites pass 8–12px bubbly radii, the interface is square.
  static BorderRadius sharp(BorderRadius? r) {
    final x = (r?.topLeft.x ?? 2).clamp(0.0, 3.0);
    return BorderRadius.circular(x);
  }

  @override
  Widget build(BuildContext context) {
    final radius = sharp(widget.borderRadius);
    final ringColor = Theme.of(context).colorScheme.primary;
    return MouseRegion(
      // Hovering = selecting on desktop: the card grabs focus (ring + any
      // parent overlay) while the pointer stays over it, and releases it on
      // exit so the ring never sticks after the mouse leaves.
      onEnter: (_) {
        if (!_node.hasFocus && widget.focusable) {
          _focusedByHover = true;
          _node.requestFocus();
        }
      },
      onExit: (_) {
        if (_focusedByHover) {
          _focusedByHover = false;
          if (_node.hasFocus) _node.unfocus();
        }
      },
      cursor: SystemMouseCursors.click,
      child: Focus(
        focusNode: _node,
        autofocus: widget.autofocus,
        canRequestFocus:
            widget.focusable &&
            (widget.onTap != null || widget.onLongPress != null),
        onKeyEvent: _onKeyEvent,
        onFocusChange: (focused) {
          if (!focused) _focusedByHover = false;
          setState(() {});
          _setFocused(focused);
        },
        child: widget.chamfer > 0
            ? CustomPaint(
                foregroundPainter: ChamferRingPainter(
                  tr: widget.chamfer,
                  bl: widget.chamfer * 0.7,
                  color: _node.hasFocus ? ringColor : Colors.transparent,
                  width: 2,
                ),
                child: ClipPath(
                  clipper: ChamferClipper(
                    tr: widget.chamfer,
                    bl: widget.chamfer * 0.7,
                  ),
                  child: InkWell(
                    onTap: widget.onTap,
                    onLongPress: widget.onLongPress,
                    customBorder: ChamferBorder(
                      tr: widget.chamfer,
                      bl: widget.chamfer * 0.7,
                    ),
                    mouseCursor: SystemMouseCursors.click,
                    child: widget.child,
                  ),
                ),
              )
            : AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                padding: const EdgeInsets.all(1),
                decoration: BoxDecoration(
                  borderRadius: radius,
                  // Constant border width: the ring appears/disappears by
                  // changing only the color, so focused cards never shift
                  // the layout.
                  border: Border.all(
                    color: _node.hasFocus ? ringColor : Colors.transparent,
                    width: 2,
                  ),
                ),
                child: InkWell(
                  onTap: widget.onTap,
                  onLongPress: widget.onLongPress,
                  borderRadius: radius,
                  mouseCursor: SystemMouseCursors.click,
                  child: widget.child,
                ),
              ),
      ),
    );
  }
}
