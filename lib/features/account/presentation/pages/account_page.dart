import 'package:flutter/material.dart';

import '../../../../core/account/account_service.dart';
import '../../../../features/player/data/anime_language_store.dart';
import '../../../../features/settings/data/settings_repository.dart';
import '../../../../core/account/profile_service.dart';
import '../../../../features/auth/presentation/pages/sign_in_page.dart';
import '../../../../features/history/data/history_repository.dart';
import '../../../../shared/widgets/kaori_icon.dart';
import '../../../../shared/widgets/kaori_image.dart';
import '../widgets/profile_face.dart';
import '../widgets/set_password_dialog.dart';
import 'profile_picker_page.dart';

/// Account management: the signed-in Google profile and where the data
/// lives. There is no password and no account of ours: sign-in is Google,
/// and the lists live in the user's own Google Drive.
class AccountPage extends StatefulWidget {
  const AccountPage({super.key});

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final service = AccountService.instance;
    final user = service.currentUser;
    final scheme = Theme.of(context).colorScheme;
    final username = service.currentUsername;
    final avatarUrl = service.currentAvatarUrl;

    // Guest / separate persona: show THIS profile only — never the
    // signed-in session's email, Drive or sign-out actions.
    final profiles = ProfileService.instance;
    final persona = profiles.loaded ? profiles.activeProfile : null;
    if (persona != null && profiles.activeIsSeparatePersona) {
      final folder = ProfileService.folderNameForId(persona.id);
      return Scaffold(
        appBar: AppBar(title: const Text('Cuenta')),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                const SizedBox(height: 12),
                Center(
                  child: ProfileFaceAvatar(
                    faceIndex: persona.faceIndex,
                    photoUrl: persona.photoUrl,
                    size: 110,
                  ),
                ),
                const SizedBox(height: 12),
                Center(
                  child: Text(
                    persona.name,
                    style: const TextStyle(
                      fontFamily: 'Rajdhani',
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Center(
                  child: Text(
                    persona.isGuest
                        ? 'Invitado · $folder'
                        : (persona.linkedEmail ?? folder),
                    style: TextStyle(
                      fontSize: 14,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const KaoriIcon(KaoriIconKind.info, size: 24),
                  title: Text(
                    persona.isGuest
                        ? 'Cuenta de invitado en este dispositivo'
                        : 'Perfil separado de la sesión actual',
                  ),
                  subtitle: Text(
                    persona.isGuest
                        ? 'Tus listas, historial, ajustes e idioma por '
                              'anime de esta cuenta se guardan solo aquí, '
                              'en su carpeta $folder.'
                        : 'Los datos en la nube de esta sesión no se '
                              'mezclan con los de este perfil.',
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => const SignInPage(),
                      ),
                    );
                    final linked = service.currentUser;
                    if (!mounted || linked == null) return;
                    if (persona.isGuest) {
                      // Convert/merge this guest into the signed-in
                      // account (folder renamed to Cuenta(<uid>),
                      // data merged if the account had a profile).
                      final err = await service
                          .linkGuestProfileToCurrentSession(persona);
                      await service.reloadListsForActiveProfile();
                      await HistoryRepository.instance.reloadForActiveProfile();
                      await SettingsRepository().reloadForActiveProfile();
                      await AnimeLanguageStore.instance
                          .reloadForActiveProfile();
                      if (!mounted) return;
                      if (err != null) {
                        ScaffoldMessenger.of(context)
                          ..hideCurrentSnackBar()
                          ..showSnackBar(SnackBar(content: Text(err)));
                      }
                    }
                    if (mounted) setState(() {});
                  },
                  icon: const KaoriIcon(KaoriIconKind.login, size: 18),
                  label: const Text('Iniciar sesión'),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () async {
                    await Navigator.push<void>(
                      context,
                      MaterialPageRoute<void>(
                        builder: (ctx) => ProfilePickerPage(
                          onSelected: (id) async {
                            await profiles.setActive(id);
                            await service.reloadListsForActiveProfile();
                            await HistoryRepository.instance
                                .reloadForActiveProfile();
                            if (ctx.mounted) Navigator.pop(ctx);
                          },
                        ),
                      ),
                    );
                    if (mounted) setState(() {});
                  },
                  icon: const KaoriIcon(KaoriIconKind.people, size: 18),
                  label: const Text('Cambiar de cuenta'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Cuenta')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: user == null
              ? Center(
                  child: Text(
                    'No has iniciado sesión.',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        _avatar(avatarUrl, username, 72),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                username ?? 'Usuario',
                                style: const TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                user.email,
                                style: TextStyle(
                                  fontSize: 14,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 8),
                              const Chip(
                                avatar: KaoriIcon(
                                  KaoriIconKind.google,
                                  size: 18,
                                ),
                                label: Text('Google'),
                                visualDensity: VisualDensity.compact,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const KaoriIcon(KaoriIconKind.user, size: 24),
                      title: const Text('Nombre de usuario'),
                      subtitle: Text(service.sessionUsername ?? ''),
                      trailing: const Icon(Icons.edit, size: 18),
                      onTap: _busy
                          ? null
                          : () async {
                              final ctrl = TextEditingController(
                                text: service.sessionUsername ?? '',
                              );
                              final name = await showDialog<String>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text('Nombre de usuario'),
                                  content: TextField(
                                    controller: ctrl,
                                    autofocus: true,
                                    decoration: const InputDecoration(
                                      labelText: 'Nombre visible',
                                      border: OutlineInputBorder(),
                                    ),
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.pop(ctx),
                                      child: const Text('Cancelar'),
                                    ),
                                    FilledButton(
                                      onPressed: () =>
                                          Navigator.pop(ctx, ctrl.text.trim()),
                                      child: const Text('Guardar'),
                                    ),
                                  ],
                                ),
                              );
                              ctrl.dispose();
                              if (name == null || !mounted) return;
                              setState(() => _busy = true);
                              final err = await service.updateUsername(name);
                              if (!mounted) return;
                              setState(() => _busy = false);
                              ScaffoldMessenger.of(context)
                                ..hideCurrentSnackBar()
                                ..showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      err ?? 'Nombre actualizado ✓',
                                    ),
                                  ),
                                );
                            },
                    ),
                    if (service.needsPassword)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const KaoriIcon(
                          KaoriIconKind.checkCircle,
                          size: 24,
                        ),
                        title: const Text('Agregar contraseña'),
                        subtitle: const Text(
                          'Protege tu cuenta de Google con una '
                          'contraseña propia',
                        ),
                        trailing: const Icon(Icons.chevron_right, size: 20),
                        onTap: () async {
                          await showSetPasswordDialog(context, forced: false);
                          if (mounted) setState(() {});
                        },
                      ),
                    const SizedBox(height: 12),
                    const Text(
                      'Tus datos',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: KaoriIcon(KaoriIconKind.layers, size: 24),
                      title: Text('Tu nube personal'),
                      subtitle: Text(
                        'Tus listas se guardan en tu cuenta (base de datos '
                        'privada con tus datos, invisibles para otros '
                        'usuarios).',
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (service.driveMirrorActive)
                      const ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: KaoriIcon(
                          KaoriIconKind.checkCircle,
                          size: 24,
                          color: Color(0xFF00E5FF),
                        ),
                        title: Text('Copia en Google Drive activada'),
                        subtitle: Text(
                          'Tus listas también se respaldan en un archivo '
                          'privado de tu Drive (kaori_lists_v1.json).',
                        ),
                      )
                    else
                      OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () async {
                                setState(() => _busy = true);
                                final ok = await service.enableDriveMirror();
                                if (!context.mounted) return;
                                setState(() => _busy = false);
                                ScaffoldMessenger.of(context)
                                  ..hideCurrentSnackBar()
                                  ..showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        ok
                                            ? 'Copia en Google Drive activada.'
                                            : 'No se pudo activar Drive. '
                                                  'Tus listas siguen a salvo '
                                                  'en la nube y este dispositivo.',
                                      ),
                                    ),
                                  );
                              },
                        icon: const KaoriIcon(KaoriIconKind.layers, size: 18),
                        label: const Text('Activar copia en Google Drive'),
                      ),
                    const SizedBox(height: 24),
                    OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () async {
                              setState(() => _busy = true);
                              await service.signOut();
                              if (!context.mounted) return;
                              setState(() => _busy = false);
                              Navigator.pop(context);
                            },
                      icon: const KaoriIcon(KaoriIconKind.login, size: 18),
                      label: const Text('Cerrar sesión'),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _avatar(String? url, String? username, double size) {
    final letter = (username ?? '?').substring(0, 1).toUpperCase();
    final fallback = CircleAvatar(
      radius: size / 2,
      backgroundColor: Theme.of(context).colorScheme.primaryContainer,
      child: Text(
        letter,
        style: const TextStyle(fontSize: 30, fontWeight: FontWeight.bold),
      ),
    );
    if (url == null || url.isEmpty) return fallback;
    return ClipOval(
      child: SizedBox(
        width: size,
        height: size,
        child: KaoriImage(url: url, placeholderIcon: KaoriIconKind.user),
      ),
    );
  }
}
