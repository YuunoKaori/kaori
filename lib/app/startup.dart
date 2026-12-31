import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:aniku/core/account/account_service.dart';

import 'package:aniku/features/auth/presentation/widgets/sign_in_view.dart';
import 'package:aniku/features/settings/data/settings_repository.dart';
import 'package:aniku/shared/kaori_tips.dart';
import 'package:aniku/shared/widgets/animated_background.dart';
import 'package:aniku/shared/widgets/kaori_icon.dart';

/// Branded splash shown while the account finishes restoring (session restore,
/// token refresh) so the user never stares at a black/blank screen.
class SplashPage extends StatefulWidget {
  const SplashPage({super.key});

  @override
  State<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends State<SplashPage> with TickerProviderStateMixin {
  late final AnimationController _entry;
  late final AnimationController _ring;

  @override
  void initState() {
    super.initState();
    _entry = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..forward();
    _ring = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    )..repeat();
  }

  @override
  void dispose() {
    _entry.dispose();
    _ring.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Phased entry: icon pops first (easeOutBack), then the wordmark's
    // letters spread open, then the tagline rises. A chamfer-sweep ring
    // keeps rotating around the icon and a soft halo breathes behind it
    // for as long as the splash stays up — the scene never sits still.
    final logoIn = CurvedAnimation(
      parent: _entry,
      curve: const Interval(0.0, 0.45, curve: Curves.easeOutBack),
    );
    final textIn = CurvedAnimation(
      parent: _entry,
      curve: const Interval(0.3, 0.7, curve: Curves.easeOut),
    );
    final tagIn = CurvedAnimation(
      parent: _entry,
      curve: const Interval(0.5, 0.9, curve: Curves.easeOut),
    );
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          const AnimatedBackground(),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FadeTransition(
                  opacity: logoIn,
                  child: ScaleTransition(
                    scale: Tween<double>(begin: 0.65, end: 1).animate(logoIn),
                    child: AnimatedBuilder(
                      animation: Listenable.merge([_entry, _ring]),
                      builder: (context, _) {
                        final t = _entry.value;
                        final glow =
                            0.35 +
                            0.3 *
                                (0.5 -
                                    0.5 * math.cos(_ring.value * 2 * math.pi));
                        return SizedBox(
                          width: 168,
                          height: 168,
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              // Breathing halo behind the icon.
                              Container(
                                width: 132,
                                height: 132,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  boxShadow: [
                                    BoxShadow(
                                      color: scheme.primary.withValues(
                                        alpha: glow * t,
                                      ),
                                      blurRadius: 46,
                                      spreadRadius: 8,
                                    ),
                                  ],
                                ),
                              ),
                              // Rotating sweep ring around the icon.
                              CustomPaint(
                                size: const Size(158, 158),
                                painter: _SplashRingPainter(
                                  sweep: _ring.value * 6.28318,
                                  color: scheme.primary,
                                  opacity: t,
                                ),
                              ),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: Image.asset(
                                  'assets/app_icono.png',
                                  width: 104,
                                  height: 104,
                                  fit: BoxFit.cover,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 22),
                FadeTransition(
                  opacity: textIn,
                  child: AnimatedBuilder(
                    animation: textIn,
                    builder: (context, _) => Text(
                      'KAORI',
                      style: TextStyle(
                        fontFamily: 'Rajdhani',
                        fontSize: 40,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 2 + 10 * textIn.value,
                        color: Colors.white,
                        shadows: const [
                          Shadow(color: Colors.black54, blurRadius: 12),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                FadeTransition(
                  opacity: tagIn,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0, 0.35),
                      end: Offset.zero,
                    ).animate(tagIn),
                    child: Text(
                      'ANIME Y VIDEO',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 4,
                        color: Colors.white.withValues(alpha: 0.75),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 30),
                // Loading dots chase each other while the session restores.
                FadeTransition(
                  opacity: tagIn,
                  child: AnimatedBuilder(
                    animation: _ring,
                    builder: (context, _) {
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var i = 0; i < 3; i++) ...[
                            if (i > 0) const SizedBox(width: 8),
                            Opacity(
                              opacity:
                                  0.25 +
                                  0.75 *
                                      ((0.5 -
                                                  0.5 *
                                                      math.cos(
                                                        (2 * _ring.value -
                                                                i / 3) *
                                                            2 *
                                                            math.pi,
                                                      )) *
                                              0.5 +
                                          0.25),
                              child: Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: scheme.primary,
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Rotating two-arc sweep drawn around the splash icon.
class _SplashRingPainter extends CustomPainter {
  final double sweep;
  final Color color;
  final double opacity;

  const _SplashRingPainter({
    required this.sweep,
    required this.color,
    required this.opacity,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..color = color.withValues(alpha: 0.85 * opacity);
    canvas.drawArc(rect.deflate(4), sweep, 1.9, false, paint);
    paint.color = color.withValues(alpha: 0.35 * opacity);
    canvas.drawArc(rect.deflate(4), sweep + 3.14159, 1.2, false, paint);
  }

  @override
  bool shouldRepaint(covariant _SplashRingPainter oldDelegate) =>
      oldDelegate.sweep != sweep || oldDelegate.opacity != opacity;
}

/// First-launch wizard: preferences → sign in.
///
/// The user picks how the app should look and play (animated background,
/// aspect ratio, preferred language) and can then log in or skip. [onFinished]
/// is called when the user completes or skips it; the caller stores the flag
/// and swaps to the main shell.
class WelcomeWizardPage extends StatefulWidget {
  final VoidCallback onFinished;

  const WelcomeWizardPage({super.key, required this.onFinished});

  @override
  State<WelcomeWizardPage> createState() => _WelcomeWizardPageState();
}

class _WelcomeWizardPageState extends State<WelcomeWizardPage> {
  final PageController _controller = PageController();
  int _step = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _next() {
    _controller.nextPage(
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: Focus(
          autofocus: MediaQuery.sizeOf(context).width >= 1280,
          child: Column(
            children: [
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < 3; i++)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      width: i == _step ? 26 : 10,
                      height: 6,
                      decoration: BoxDecoration(
                        color: i == _step
                            ? scheme.primary
                            : scheme.outlineVariant,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                ],
              ),
              Expanded(
                child: PageView(
                  controller: _controller,
                  physics: const NeverScrollableScrollPhysics(),
                  onPageChanged: (i) => setState(() => _step = i),
                  children: [
                    _PreferencesStep(onContinue: _next),
                    _TipsStep(onContinue: _next),
                    _SignInStep(onFinished: widget.onFinished),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Step 1: preferences
// ---------------------------------------------------------------------------

class _PreferencesStep extends StatefulWidget {
  final VoidCallback onContinue;

  const _PreferencesStep({required this.onContinue});

  @override
  State<_PreferencesStep> createState() => _PreferencesStepState();
}

class _PreferencesStepState extends State<_PreferencesStep> {
  String _aspectRatio = SettingsRepository.defaultAspectRatio;
  String _language = SettingsRepository.defaultLang;
  String _server = SettingsRepository.defaultServer;
  bool _saving = false;

  Future<void> _save() async {
    setState(() => _saving = true);
    await SettingsRepository().setAspectRatio(_aspectRatio);
    await SettingsRepository().setPreferredLanguage(_language);
    await SettingsRepository().setPreferredServer(_server);
    if (!mounted) return;
    widget.onContinue();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width >= 1280 ? 860 : 460,
          ),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Hero: app icon with a soft halo, step caption, big title.
                Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    boxShadow: [
                      BoxShadow(
                        color: scheme.primary.withValues(alpha: 0.45),
                        blurRadius: 36,
                        spreadRadius: 4,
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Image.asset(
                      'assets/app_icono.png',
                      width: 104,
                      height: 104,
                      fit: BoxFit.cover,
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  'PASO 1 DE 3 · TU ESTILO',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 2.4,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  '¡Bienvenido a Kaori!',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Rajdhani',
                    fontSize: 32,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Cuéntanos cómo te gusta ver anime. Puedes cambiarlo '
                  'cuando quieras desde Ajustes.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 15,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 24),
                _optionCard(
                  scheme: scheme,
                  icon: KaoriIconKind.server,
                  title: 'Servidor preferido',
                  subtitle:
                      'TransferIt y MP4Upload son los más estables: nunca '
                      'han fallado en nuestras pruebas.',
                  child: Column(
                    children: [
                      _choiceRow([
                        _choice(
                          label: 'TransferIt',
                          badge: 'RECOMENDADO',
                          selected: _server == 'TransferIt',
                          onTap: () => setState(() => _server = 'TransferIt'),
                        ),
                        _choice(
                          label: 'MP4Upload',
                          badge: 'RECOMENDADO',
                          selected: _server == 'MP4Upload',
                          onTap: () => setState(() => _server = 'MP4Upload'),
                        ),
                      ]),
                      const SizedBox(height: 10),
                      _choiceRow([
                        _choice(
                          label: 'UPNShare',
                          selected: _server == 'UPNShare',
                          onTap: () => setState(() => _server = 'UPNShare'),
                        ),
                        _choice(
                          label: 'Zilla',
                          selected: _server == 'Zilla',
                          onTap: () => setState(() => _server = 'Zilla'),
                        ),
                      ]),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                _optionCard(
                  scheme: scheme,
                  icon: KaoriIconKind.sparkle,
                  title: 'Estilo visual SAO',
                  subtitle:
                      'Fondo decorativo suave y estático: no consume '
                      'batería ni ralentiza la navegación.',
                  child: const Text(
                    'Neón suave con cuadrícula de interfaz de juego.',
                  ),
                ),
                const SizedBox(height: 12),
                _optionCard(
                  scheme: scheme,
                  icon: KaoriIconKind.expand,
                  title: 'Relación de aspecto del reproductor',
                  subtitle: 'Cómo se ajusta el video a la pantalla',
                  child: _choiceRow([
                    _choice(
                      label: 'Rellenar',
                      selected:
                          _aspectRatio == SettingsRepository.aspectRatioFill,
                      onTap: () => setState(
                        () => _aspectRatio = SettingsRepository.aspectRatioFill,
                      ),
                    ),
                    _choice(
                      label: 'Original',
                      selected:
                          _aspectRatio ==
                          SettingsRepository.aspectRatioOriginal,
                      onTap: () => setState(
                        () => _aspectRatio =
                            SettingsRepository.aspectRatioOriginal,
                      ),
                    ),
                  ]),
                ),
                const SizedBox(height: 12),
                _optionCard(
                  scheme: scheme,
                  icon: KaoriIconKind.list,
                  title: 'Idioma preferido',
                  subtitle: 'Se usa cuando el anime tenga las dos opciones',
                  child: _choiceRow([
                    _choice(
                      label: 'Subtitulado',
                      selected: _language == 'SUB',
                      onTap: () => setState(() => _language = 'SUB'),
                    ),
                    _choice(
                      label: 'Doblado',
                      selected: _language == 'DUB',
                      onTap: () => setState(() => _language = 'DUB'),
                    ),
                  ]),
                ),
                const SizedBox(height: 28),
                FilledButton(
                  autofocus: MediaQuery.sizeOf(context).width >= 1280,
                  onPressed: _saving ? null : _save,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                  ),
                  child: _saving
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Continuar'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _optionCard({
    required ColorScheme scheme,
    required KaoriIconKind icon,
    required String title,
    required String subtitle,
    required Widget child,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              KaoriIcon(icon, size: 22, color: scheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }

  Widget _choiceRow(List<Widget> choices) {
    return Row(
      children: [
        for (var i = 0; i < choices.length; i++) ...[
          if (i > 0) const SizedBox(width: 10),
          Expanded(child: choices[i]),
        ],
      ],
    );
  }

  Widget _choice({
    required String label,
    required bool selected,
    required VoidCallback onTap,
    String? badge,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.22)
              : Theme.of(context).colorScheme.surface.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected
                ? Theme.of(context).colorScheme.primary
                : Theme.of(context).colorScheme.outlineVariant,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected
                    ? Theme.of(context).colorScheme.primary
                    : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            if (badge != null)
              Text(
                badge,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.2,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Step 2: essential tips (the same list Ajustes → Ayuda can reopen).
// ---------------------------------------------------------------------------

class _TipsStep extends StatelessWidget {
  final VoidCallback onContinue;

  const _TipsStep({required this.onContinue});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width >= 1280 ? 860 : 460,
          ),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'PASO 2 DE 3 · SUGERENCIAS',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 2.4,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Lo esencial desde el primer día',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Rajdhani',
                    fontSize: 28,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Estas sugerencias quedan guardadas: podrás releerlas '
                  'cuando quieras en Ajustes → Ayuda y sugerencias.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                for (var i = 0; i < kaoriTips.length && i < 3; i++) ...[
                  if (i > 0) const SizedBox(height: 10),
                  KaoriTipCard(tip: kaoriTips[i]),
                ],
                const SizedBox(height: 24),
                FilledButton(
                  autofocus: MediaQuery.sizeOf(context).width >= 1280,
                  onPressed: onContinue,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                  ),
                  child: const Text('Continuar'),
                ),
                TextButton(
                  onPressed: onContinue,
                  child: const Text('Omitir por ahora'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Step 3: sign in (the same SignInView Settings uses — one login flow).
// ---------------------------------------------------------------------------

class _SignInStep extends StatefulWidget {
  final VoidCallback onFinished;

  const _SignInStep({required this.onFinished});

  @override
  State<_SignInStep> createState() => _SignInStepState();
}

class _SignInStepState extends State<_SignInStep> {
  bool _showForm = false;
  StreamSubscription<AppUser?>? _authSub;

  @override
  void initState() {
    super.initState();
    _authSub = AccountService.instance.onAuthStateChanged.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final user = AccountService.instance.currentUser;
    // Already signed in (e.g. the profile was just created with a
    // login, or a session exists): don't show the login form again.
    if (!_showForm && user != null) {
      final scheme = Theme.of(context).colorScheme;
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width >= 1280 ? 860 : 460,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const KaoriIcon(
                  KaoriIconKind.checkCircle,
                  size: 56,
                  color: Color(0xFF69F0AE),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Ya iniciaste sesión',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                Text(
                  user.email,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 8),
                Text(
                  'Como ${user.displayName ?? user.email.split('@').first}. '
                  'Puedes continuar o usar otra cuenta.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: widget.onFinished,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 32,
                      vertical: 14,
                    ),
                  ),
                  child: const Text('Continuar'),
                ),
                TextButton(
                  onPressed: () => setState(() => _showForm = true),
                  child: const Text('Usar otra cuenta'),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return SignInView(onFinished: widget.onFinished);
  }
}
