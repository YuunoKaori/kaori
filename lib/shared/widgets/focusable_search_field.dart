import 'package:flutter/material.dart';

import 'focusable_card.dart';
import 'kaori_icon.dart';

/// Search input designed for D-pad / TV remotes: a focused search box must
/// NEVER trap the remote.
///
/// The field renders as a dormant focusable box (like any other card) until
/// the user ACTIVATES it — tap, gamepad A, Enter or Space. Only then does it
/// become a real [TextField] and consume keyboard input. Leaving it (B /
/// Escape / submitting / losing focus) returns it to the dormant state, so
/// arrow/D-pad navigation can always move past it.
class FocusableSearchField extends StatefulWidget {
  const FocusableSearchField({
    super.key,
    required this.controller,
    required this.hintText,
    this.onSubmitted,
    this.onChanged,
    this.focusSignal,
    this.suffixIcon,
    this.keyboardType,
  });

  final TextEditingController controller;
  final String hintText;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;

  /// Keyboard type while editing (episode search = numbers only).
  final TextInputType? keyboardType;

  /// When incremented, the field activates editing and requests focus
  /// (used by the nav-rail "Buscar" action).
  final ValueNotifier<int>? focusSignal;

  /// Icon shown on the right while editing (e.g. a submit arrow).
  final Widget? suffixIcon;

  @override
  State<FocusableSearchField> createState() => _FocusableSearchFieldState();
}

class _FocusableSearchFieldState extends State<FocusableSearchField> {
  final FocusNode _focusNode = FocusNode();
  bool _editing = false;
  int _lastSignal = 0;

  @override
  void initState() {
    super.initState();
    _lastSignal = widget.focusSignal?.value ?? 0;
    widget.focusSignal?.addListener(_onSignal);
    _focusNode.addListener(_onFocusChanged);
  }

  @override
  void dispose() {
    widget.focusSignal?.removeListener(_onSignal);
    _focusNode.dispose();
    super.dispose();
  }

  void _onSignal() {
    final signal = widget.focusSignal?.value ?? _lastSignal;
    if (signal == _lastSignal) return;
    _lastSignal = signal;
    if (mounted) _startEditing();
  }

  /// Leaving the field (B / Escape / submit) switches it back to the dormant
  /// box so it never keeps swallowing keyboard input.
  void _onFocusChanged() {
    if (!_focusNode.hasFocus && _editing && mounted) {
      setState(() => _editing = false);
    }
  }

  void _startEditing() {
    if (_editing) return;
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  void _submit() {
    _focusNode.unfocus();
    widget.onSubmitted?.call(widget.controller.text);
  }

  @override
  Widget build(BuildContext context) {
    if (_editing) {
      return TextField(
        controller: widget.controller,
        focusNode: _focusNode,
        autofocus: true,
        keyboardType: widget.keyboardType,
        textInputAction: TextInputAction.search,
        onSubmitted: (_) => _submit(),
        onChanged: widget.onChanged,
        decoration: InputDecoration(
          hintText: widget.hintText,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 12,
          ),
          hintStyle: const TextStyle(fontSize: 13.5, height: 1.2),
          prefixIcon: const KaoriIcon(KaoriIconKind.search, size: 18),
          prefixIconConstraints: const BoxConstraints(
            minWidth: 36,
            minHeight: 36,
          ),
          suffixIcon: widget.suffixIcon,
        ),
      );
    }

    final scheme = Theme.of(context).colorScheme;
    return FocusableCard(
      onTap: _startEditing,
      borderRadius: BorderRadius.circular(2),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(2),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Row(
          children: [
            KaoriIcon(
              KaoriIconKind.search,
              size: 18,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                widget.hintText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.2,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
