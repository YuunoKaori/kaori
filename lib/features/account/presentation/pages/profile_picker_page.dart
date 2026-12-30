import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:aniku/core/account/account_service.dart';
import 'package:aniku/core/account/profile_service.dart';
import 'package:aniku/shared/widgets/focusable_card.dart';
import 'package:aniku/features/auth/presentation/widgets/sign_in_view.dart';
import 'package:aniku/shared/widgets/kaori_icon.dart';

import '../widgets/profile_face.dart';

/// Netflix-style "¿Quién está viendo ahora?" picker for the (up to 5)
/// local profiles. Tapping a profile asks for its 4-digit PIN when it
/// has one; the + tile adds a guest or a signed-in profile; manage
/// mode edits name/face/PIN/photo/default and deletes profiles.
class ProfilePickerPage extends StatefulWidget {
  final ValueChanged<String> onSelected;

  const ProfilePickerPage({super.key, required this.onSelected});

  @override
  State<ProfilePickerPage> createState() => _ProfilePickerPageState();
}

class _ProfilePickerPageState extends State<ProfilePickerPage> {
  final ProfileService _svc = ProfileService.instance;
  bool _manage = false;

  @override
  void initState() {
    super.initState();
    _svc.addListener(_onSvcChanged);
  }

  @override
  void dispose() {
    _svc.removeListener(_onSvcChanged);
    super.dispose();
  }

  void _onSvcChanged() {
    if (mounted) setState(() {});
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openProfile(LocalProfile p) async {
    if (_manage) {
      await _editProfile(p);
      return;
    }
    if (p.hasPin) {
      final ok = await _askPin(p);
      if (!mounted || !ok) return;
    }
    widget.onSelected(p.id);
  }

  Future<bool> _askPin(LocalProfile p) async {
    var pin = '';
    var error = '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('PIN de ${p.name}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                obscureText: true,
                autofocus: true,
                keyboardType: TextInputType.number,
                maxLength: 4,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 26, letterSpacing: 12),
                decoration: const InputDecoration(
                  counterText: '',
                  hintText: '••••',
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) {
                  pin = v;
                  // Auto-submit: the 4th correct digit opens the
                  // profile without pressing any button.
                  if (v.length == 4) {
                    if (_svc.verifyPin(p, v)) {
                      Navigator.pop(ctx, true);
                    } else {
                      setS(() => error = 'PIN incorrecto');
                    }
                  }
                },
              ),
              if (error.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(error, style: const TextStyle(color: Colors.redAccent)),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar'),
            ),
          ],
        ),
      ),
    );
    return ok ?? false;
  }

  Future<void> _pickFace(int current, void Function(int) onPick) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Elige tu cara'),
        content: SizedBox(
          width: 340,
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (var i = 0; i < profileFacePresets.length; i++)
                InkWell(
                  onTap: () {
                    onPick(i);
                    Navigator.pop(ctx);
                  },
                  child: Stack(
                    children: [
                      ProfileFaceAvatar(faceIndex: i, size: 62),
                      if (i == current)
                        Positioned.fill(
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: Colors.white, width: 3),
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
    );
  }

  /// Creates a profile: guest directly, or linked after sign-in (with
  /// the Google-photo choice when a photo exists).
  Future<void> _addProfile() async {
    var name = '';
    // Random face pre-selected for every new profile.
    var face = math.Random().nextInt(profileFacePresets.length);
    final mode = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Agregar perfil'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Nombre',
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) => name = v,
              ),
              const SizedBox(height: 14),
              const Text(
                'Tu cara:',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              InkWell(
                onTap: () async {
                  await _pickFace(face, (i) => setS(() => face = i));
                },
                child: ProfileFaceAvatar(faceIndex: face, size: 62),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'guest'),
              child: const Text('Continuar como invitado'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'login'),
              child: const Text('Iniciar sesión'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || mode == null) return;
    final trimmed = name.trim();
    if (mode == 'guest') {
      await _svc.addProfile(
        name: trimmed.isEmpty ? 'Invitado' : trimmed,
        faceIndex: face,
        isGuest: true,
      );
      return;
    }
    // Linked account: sign in first (skip = aborted here). A global
    // session may ALREADY exist (e.g. Cuenta0's Google login): a
    // cancel/skip must never silently clone that account into a new
    // profile, so track which session existed before this flow.
    final account = AccountService.instance;
    final sessionBeforeId = account.currentUser?.id;
    final signedIn = await Navigator.push<bool>(
      context,
      MaterialPageRoute<bool>(
        builder: (ctx) => Scaffold(
          appBar: AppBar(title: const Text('Iniciar sesión')),
          body: SignInView(onFinished: () => Navigator.pop(ctx, true)),
        ),
      ),
    );
    if (!mounted || signedIn != true) return;
    final user = account.currentUser;
    if (user == null) return;
    // That account may already own a profile: never duplicate it.
    LocalProfile? duplicate;
    for (final p in _svc.profiles) {
      if (p.linkedEmail != null &&
          p.linkedEmail!.toLowerCase() == user.email.toLowerCase()) {
        duplicate = p;
        break;
      }
    }
    if (duplicate != null) {
      _snack(
        'Esa cuenta ya tiene el perfil ${duplicate.name} '
        '(Cuenta${duplicate.slot}).',
      );
      return;
    }
    final isNewSession = sessionBeforeId == null || user.id != sessionBeforeId;
    if (!isNewSession) {
      // Same pre-existing session (skip / back / failed attempt):
      // only create after an explicit confirmation.
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Sesión ya iniciada'),
          content: Text(
            'Ya tienes sesión como ${user.email}. '
            '¿Crear el perfil con esta cuenta?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Crear perfil'),
            ),
          ],
        ),
      );
      if (!mounted || confirm != true) return;
    }
    final photo = account.googleAvatarUrl;
    var usePhoto = false;
    if (photo != null && photo.isNotEmpty) {
      final choice = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Tu foto'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  InkWell(
                    onTap: () => Navigator.pop(ctx, true),
                    child: ProfileFaceAvatar(
                      faceIndex: face,
                      photoUrl: photo,
                      size: 84,
                    ),
                  ),
                  const SizedBox(width: 18),
                  InkWell(
                    onTap: () => Navigator.pop(ctx, false),
                    child: ProfileFaceAvatar(faceIndex: face, size: 84),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              const Text('¿Usar tu foto de Google o la cara de Kaori?'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cara de Kaori'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Foto de Google'),
            ),
          ],
        ),
      );
      usePhoto = choice ?? false;
    }
    await _svc.addProfile(
      name: trimmed.isEmpty ? (account.sessionUsername ?? user.email) : trimmed,
      faceIndex: face,
      isGuest: false,
      linkedEmail: user.email,
      linkedUserId: user.id,
      googleAvatarUrl: photo,
      useGooglePhoto: usePhoto,
    );
  }

  Future<void> _editPin(LocalProfile p) async {
    var first = '';
    var second = '';
    var error = '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(p.hasPin ? 'Cambiar PIN' : 'Crear PIN (4 dígitos)'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                obscureText: true,
                autofocus: true,
                keyboardType: TextInputType.number,
                maxLength: 4,
                decoration: const InputDecoration(
                  labelText: 'PIN',
                  counterText: '',
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) => first = v,
              ),
              const SizedBox(height: 10),
              TextField(
                obscureText: true,
                keyboardType: TextInputType.number,
                maxLength: 4,
                decoration: const InputDecoration(
                  labelText: 'Confirma el PIN',
                  counterText: '',
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) => second = v,
              ),
              if (error.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(error, style: const TextStyle(color: Colors.redAccent)),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () {
                if (first.length != 4) {
                  setS(() => error = 'El PIN debe tener 4 dígitos');
                } else if (first != second) {
                  setS(() => error = 'Los PIN no coinciden');
                } else {
                  Navigator.pop(ctx, true);
                }
              },
              child: const Text('Guardar PIN'),
            ),
          ],
        ),
      ),
    );
    if (ok == true) await _svc.setPin(p.id, first);
  }

  Future<void> _editProfile(LocalProfile p) async {
    final nameCtrl = TextEditingController(text: p.name);
    var face = p.faceIndex;
    var usePhoto = p.useGooglePhoto;
    var isDefault = _svc.defaultProfileId == p.id;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('Editar ${p.name}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Nombre',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                InkWell(
                  onTap: () async {
                    await _pickFace(face, (i) => setS(() => face = i));
                  },
                  child: ProfileFaceAvatar(
                    faceIndex: face,
                    photoUrl: usePhoto ? p.photoUrl : null,
                    size: 62,
                  ),
                ),
                const SizedBox(height: 4),
                const Text('Toca para cambiar la cara'),
                if (p.googleAvatarUrl != null &&
                    p.googleAvatarUrl!.isNotEmpty) ...[
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Usar mi foto de Google'),
                    value: usePhoto,
                    onChanged: (v) => setS(() => usePhoto = v),
                  ),
                ],
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Iniciar siempre con este perfil'),
                  subtitle: const Text(
                    'Apágalo para elegir perfil al abrir la app',
                  ),
                  value: isDefault,
                  onChanged: (v) => setS(() => isDefault = v),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await _editPin(p);
                      },
                      child: Text(p.hasPin ? 'Cambiar PIN' : 'Agregar PIN'),
                    ),
                    if (p.hasPin)
                      OutlinedButton(
                        onPressed: () async {
                          await _svc.setPin(p.id, null);
                          if (ctx.mounted) Navigator.pop(ctx);
                        },
                        child: const Text('Quitar PIN'),
                      ),
                  ],
                ),
                if (p.linkedEmail != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      'Cuenta vinculada: ${p.linkedEmail}',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                final confirm = await showDialog<bool>(
                  context: ctx,
                  builder: (c2) => AlertDialog(
                    title: Text('¿Eliminar a ${p.name}?'),
                    content: const Text(
                      'Se quitará de este dispositivo (su Cuenta en la '
                      'carpeta Kaori también). Tu cuenta en la nube no '
                      'se borra.',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(c2, false),
                        child: const Text('Cancelar'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(c2, true),
                        child: const Text('Eliminar'),
                      ),
                    ],
                  ),
                );
                if (confirm == true) {
                  await _svc.removeProfile(p.id);
                  if (ctx.mounted) Navigator.pop(ctx);
                }
              },
              style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
              child: const Text('Eliminar perfil'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () async {
                p.name = nameCtrl.text.trim().isEmpty
                    ? p.name
                    : nameCtrl.text.trim();
                p.faceIndex = face;
                p.useGooglePhoto = usePhoto;
                await _svc.updateProfile(p);
                await _svc.setDefaultProfile(isDefault ? p.id : null);
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Guardar'),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
  }

  List<LocalProfile> get _profiles => _svc.profiles;

  @override
  Widget build(BuildContext context) {
    final profiles = _profiles;
    return Scaffold(
      backgroundColor: const Color(0xFF0A0A0E),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 860),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'KAORI',
                    style: TextStyle(
                      fontFamily: 'Rajdhani',
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 6,
                      color: Color(0xFF22D3EE),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    _manage
                        ? 'Administrar perfiles'
                        : '¿Quién está viendo ahora?',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 28),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 26,
                    runSpacing: 22,
                    children: [
                      for (final p in profiles)
                        SizedBox(
                          width: 128,
                          child: FocusableCard(
                            autofocus:
                                profiles.indexOf(p) == 0 &&
                                MediaQuery.sizeOf(context).width >= 1280,
                            onTap: () => unawaited(_openProfile(p)),
                            borderRadius: BorderRadius.circular(8),
                            child: Column(
                              children: [
                                Stack(
                                  children: [
                                    ProfileFaceAvatar(
                                      faceIndex: p.faceIndex,
                                      photoUrl: p.photoUrl,
                                      size: 118,
                                    ),
                                    if (_manage)
                                      Positioned(
                                        right: 6,
                                        top: 6,
                                        child: Container(
                                          padding: const EdgeInsets.all(6),
                                          decoration: const BoxDecoration(
                                            color: Colors.black54,
                                            shape: BoxShape.circle,
                                          ),
                                          child: const Icon(
                                            Icons.edit,
                                            size: 16,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    if (p.hasPin && !_manage)
                                      const Positioned(
                                        right: 6,
                                        top: 6,
                                        child: Icon(
                                          Icons.lock,
                                          size: 18,
                                          color: Colors.white70,
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  p.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    color: Colors.white,
                                  ),
                                ),
                                if (p.isGuest)
                                  const Text(
                                    'Invitado',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: Colors.white54,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      if (profiles.length < ProfileService.maxProfiles)
                        SizedBox(
                          width: 128,
                          child: FocusableCard(
                            onTap: () => unawaited(_addProfile()),
                            borderRadius: BorderRadius.circular(8),
                            child: Column(
                              children: [
                                Container(
                                  width: 118,
                                  height: 118,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: Colors.white24,
                                      width: 2,
                                    ),
                                  ),
                                  child: const Center(
                                    child: KaoriIcon(
                                      KaoriIconKind.plus,
                                      size: 44,
                                      color: Colors.white54,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                const Text(
                                  'Agregar perfil',
                                  style: TextStyle(
                                    fontSize: 16,
                                    color: Colors.white70,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 34),
                  OutlinedButton(
                    onPressed: () => setState(() => _manage = !_manage),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white70,
                      side: const BorderSide(color: Colors.white38),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 26,
                        vertical: 12,
                      ),
                    ),
                    child: Text(
                      _manage ? 'LISTO' : 'ADMINISTRAR PERFILES',
                      style: const TextStyle(letterSpacing: 2, fontSize: 12.5),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
