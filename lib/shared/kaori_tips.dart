import 'package:flutter/material.dart';

import 'widgets/kaori_icon.dart';
import 'widgets/sao_panel.dart';

/// One user-facing suggestion ("consejo") shown in the welcome wizard,
/// re-readable from Ajustes → Ayuda y sugerencias.
class KaoriTip {
  final KaoriIconKind icon;
  final String title;
  final String body;

  const KaoriTip(this.icon, this.title, this.body);
}

/// The essential tips every Kaori user should know from day one.
const List<KaoriTip> kaoriTips = [
  KaoriTip(
    KaoriIconKind.heart,
    'Apoya a Kaori',
    'Deja los anuncios activados: son la única forma de sostener el '
        'servidor y el desarrollo de la app. Puedes cambiarlo cuando quieras '
        'en Ajustes → Anuncios.',
  ),
  KaoriTip(
    KaoriIconKind.screenPlay,
    '¿Audio desincronizado?',
    'Si el audio va adelantado o atrasado respecto al video, cambia de '
        'servidor: toca el botón ⇄ en la barra del reproductor y pasarás '
        'al siguiente servidor en el mismo minuto.',
  ),
  KaoriTip(
    KaoriIconKind.play,
    'Guía del reproductor',
    'La primera vez que entres al reproductor verás una guía rápida de '
        'sus opciones. Puedes omitirla y repetirla cuando quieras desde '
        'Ajustes → Ayuda y sugerencias.',
  ),
  KaoriTip(
    KaoriIconKind.server,
    'Servidores recomendados',
    'TransferIt y MP4Upload son los más estables (nunca han fallado en '
        'nuestras pruebas) y van primero en la lista. Zilla va al final.',
  ),
  KaoriTip(
    KaoriIconKind.people,
    'Salas con amigos',
    'En una sala, el anfitrión decide si los invitados usan su mismo '
        'servidor y puede llevarlos a su episodio. Si eres nuevo, el '
        'anfitrión verá un aviso mientras haces la guía del reproductor.',
  ),
  KaoriTip(
    KaoriIconKind.download,
    'Tus listas, siempre contigo',
    'Tus listas se respaldan en la nube (Supabase) y también puedes '
        'exportarlas a una carpeta visible desde Ajustes → Datos, por si '
        'algún día cambias de teléfono.',
  ),
];

/// Chamfered tip card used by the welcome wizard, the Ajustes tips
/// reader and anywhere else a suggestion needs to be shown.
class KaoriTipCard extends StatelessWidget {
  final KaoriTip tip;

  const KaoriTipCard({super.key, required this.tip});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ClipPath(
      clipper: const ChamferClipper(tr: 12, bl: 10),
      child: Container(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            KaoriIcon(tip.icon, size: 24, color: scheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    tip.title,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    tip.body,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.35,
                      color: scheme.onSurfaceVariant,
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
